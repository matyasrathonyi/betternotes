import UIKit
import PhotosUI
import UniformTypeIdentifiers
import NibStore
import NibEditing
#if canImport(VisionKit) && !targetEnvironment(macCatalyst)
import VisionKit
#endif

/// The Add Page panel's `Image`, `Scan Documents` and `Take Photo` rows. Each source
/// ends as a small PDF (one page per image or scanned sheet, `ImageImport`) that goes through the
/// notebook's PDF insert, so the new pages sit at the panel's placement and undo like any import.
@MainActor
final class AddPageSources: NSObject, PHPickerViewControllerDelegate, UIImagePickerControllerDelegate,
                            UINavigationControllerDelegate {
    /// Gets the finished PDF and a name for it.
    private let onPDF: (Data, String) -> Void
    private let onError: (String) -> Void

    /// Called when the pages start being made and before `onPDF` or `onError`, when that takes a while (scanned
    /// sheets are read for their text first): the caller shows that it is working.
    var onStart: (() -> Void)?

    init(onPDF: @escaping (Data, String) -> Void, onError: @escaping (String) -> Void) {
        self.onPDF = onPDF
        self.onError = onError
    }

    /// The document camera Scan Document uses: VisionKit's, or in DEBUG `-NibFakeScan <pages>` (the simulator has no
    /// camera) a scanner that hands back that many drawn sheets at once, so UI tests run the import half.
    static var scanner: any DocumentScanning = {
        #if DEBUG
        if let fake = FakeDocumentScanner.fromArguments() { return fake }
        #endif
        return VisionDocumentScanner()
    }()

    static var canScan: Bool { scanner.isAvailable }

    static var canTakePhoto: Bool {
        #if targetEnvironment(macCatalyst)
        false
        #else
        UIImagePickerController.isSourceTypeAvailable(.camera)
        #endif
    }

    // MARK: Image (Photos)

    func pickImages(from host: UIViewController) {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 20
        config.selection = .ordered
        config.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        host.present(picker, animated: true)
    }

    nonisolated func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        MainActor.assumeIsolated { picker.dismiss(animated: true) }
        guard !results.isEmpty else { return }
        // Read every file here (each is deleted when its callback returns), then hand plain data over.
        let group = DispatchGroup()
        let lock = NSLock()
        nonisolated(unsafe) var loaded: [Int: (data: Data, name: String)] = [:]
        for (k, result) in results.enumerated() {
            let provider = result.itemProvider
            guard provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) else { continue }
            let name = provider.suggestedName ?? "Image \(k + 1)"
            group.enter()
            provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, _ in
                if let data = url.flatMap({ try? Data(contentsOf: $0) }) {
                    lock.lock()
                    loaded[k] = (data, name)
                    lock.unlock()
                }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            let items = loaded.keys.sorted().compactMap { loaded[$0] }.map { SendableItem(data: $0.data, name: $0.name) }
            MainActor.assumeIsolated {
                guard !items.isEmpty else { return self.onError("Betternotes could not read those images.") }
                Task { await self.makePDF(items.map { ($0.data, $0.name) }, name: items.count == 1 ? items[0].name : "Images") }
            }
        }
    }

    // MARK: Take Photo

    func takePhoto(from host: UIViewController) {
        guard Self.canTakePhoto else { return onError("No camera is available on this device.") }
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.delegate = self
        host.present(picker, animated: true)
    }

    nonisolated func imagePickerController(_ picker: UIImagePickerController,
                                           didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        let image = info[.originalImage] as? UIImage
        MainActor.assumeIsolated {
            picker.dismiss(animated: true)
            guard let data = image?.jpegData(compressionQuality: 0.9) else { return onError("Betternotes could not read that photo.") }
            Task { await self.makePDF([(data, "Photo")], name: "Photo") }
        }
    }

    nonisolated func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        MainActor.assumeIsolated { picker.dismiss(animated: true) }
    }

    // MARK: Scan Documents

    func scan(from host: UIViewController) {
        let scanner = Self.scanner
        guard scanner.isAvailable else { return onError("Scanning documents is not available on this device.") }
        // Held until the sheets are in (not weakly): a second scan started while the first one's sheets are still
        // read must not lose its sheets when the caller lets go of these sources after the first.
        scanner.scan(from: host) { images in
            let items = Self.scanItems(images)
            guard !items.isEmpty else { return }
            Task { await self.makePDF(items, name: "Scan", readsText: true) }
        }
    }

    /// The scanned sheets as JPEG files, in order: one notebook page each (`ImageImport`).
    static func scanItems(_ images: [UIImage]) -> [(data: Data, name: String)] {
        images.enumerated().compactMap { k, image in
            image.jpegData(compressionQuality: 0.85).map { (data: $0, name: "Scan \(k + 1)") }
        }
    }

    // MARK: PDF

    /// `readsText`: scanned sheets get the text read on them as an invisible layer, so search finds them
    /// (`ImageImport.scannedPDF`, on the device); not when Settings > Index PDF and Handwritten Notes is off.
    private func makePDF(_ items: [(data: Data, name: String)], name: String, readsText: Bool = false) async {
        let sendable = items.map { SendableItem(data: $0.data, name: $0.name) }
        let reads = readsText && EditorPreferences.current.indexHandwriting
        if reads { onStart?() }
        let start = ContinuousClock.now
        let result: Result<Data, any Error> = await Task.detached(priority: .userInitiated) {
            let pairs = sendable.map { (data: $0.data, name: $0.name) }
            do { return .success(try await ImageImport.scannedPDF(fromImageData: pairs, readsText: reads)) } catch { return .failure(error) }
        }.value
        if reads {
            // The read happens before the create event starts (`FieldPerf.beginCreate` in `onPDF`): its own line.
            FieldPerf.emit("scanText", ["ms": LibraryPerf.milliseconds(since: start), "sheets": items.count])
        }
        switch result {
        case .success(let pdf): onPDF(pdf, name)
        case .failure(let error):
            if case ImageImport.Failure.unreadable(let file) = error {
                onError("Betternotes could not read “\(file)”.")
            } else {
                onError("Betternotes could not add those pages: \(error.localizedDescription)")
            }
        }
    }

    private struct SendableItem: Sendable {
        var data: Data
        var name: String
    }
}

/// A document camera: shows itself over `host` and hands back the scanned sheets in order (nothing on cancel).
@MainActor protocol DocumentScanning {
    var isAvailable: Bool { get }
    func scan(from host: UIViewController, done: @escaping @MainActor ([UIImage]) -> Void)
}

/// VisionKit's document camera (none on the Mac or the simulator).
@MainActor final class VisionDocumentScanner: DocumentScanning {
    #if canImport(VisionKit) && !targetEnvironment(macCatalyst)
    /// The camera's delegate, kept while it is up.
    private var delegate: ScanDelegate?
    #endif

    var isAvailable: Bool {
        #if canImport(VisionKit) && !targetEnvironment(macCatalyst)
        VNDocumentCameraViewController.isSupported
        #else
        false
        #endif
    }

    func scan(from host: UIViewController, done: @escaping @MainActor ([UIImage]) -> Void) {
        #if canImport(VisionKit) && !targetEnvironment(macCatalyst)
        let delegate = ScanDelegate { [weak self] images in
            self?.delegate = nil
            done(images)
        }
        self.delegate = delegate
        let camera = VNDocumentCameraViewController()
        camera.delegate = delegate
        host.present(camera, animated: true)
        #endif
    }
}

#if DEBUG
/// `-NibFakeScan <pages>`: a document camera for the simulator. Hands back that many sheets drawn as a phone scan
/// looks (white paper, a few dark text lines, a page number), letter-shaped, after a short delay as if the camera
/// had been up.
@MainActor final class FakeDocumentScanner: DocumentScanning {
    let pages: Int

    init(pages: Int) { self.pages = pages }

    static func fromArguments() -> FakeDocumentScanner? {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-NibFakeScan"), i + 1 < a.count, let n = Int(a[i + 1]), n > 0 else { return nil }
        return FakeDocumentScanner(pages: n)
    }

    var isAvailable: Bool { true }

    func scan(from host: UIViewController, done: @escaping @MainActor ([UIImage]) -> Void) {
        let images = (0..<pages).map(Self.sheet)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            done(images)
        }
    }

    static func sheet(_ index: Int) -> UIImage {
        let size = CGSize(width: 1275, height: 1650)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor(white: 0.97, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor(white: 0.15, alpha: 1).setFill()
            for line in 0..<14 {
                let width = 900 - CGFloat((line * 37 + index * 53) % 300)
                ctx.fill(CGRect(x: 140, y: 220 + CGFloat(line) * 80, width: width, height: 22))
            }
            let label = "Scan page \(index + 1)" as NSString
            label.draw(at: CGPoint(x: 140, y: 110), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 64),
                                                                    .foregroundColor: UIColor.black])
            // A printed word for search on the scanned page (PhoneScanUITests, scanned text).
            ("Kestrel receipt" as NSString).draw(at: CGPoint(x: 140, y: 1400),
                                                 withAttributes: [.font: UIFont.systemFont(ofSize: 56),
                                                                  .foregroundColor: UIColor.black])
        }
    }
}
#endif

#if canImport(VisionKit) && !targetEnvironment(macCatalyst)
/// VisionKit's document camera: every scanned sheet becomes one page, in order.
final class ScanDelegate: NSObject, VNDocumentCameraViewControllerDelegate {
    private let onImages: @MainActor ([UIImage]) -> Void

    init(onImages: @escaping @MainActor ([UIImage]) -> Void) {
        self.onImages = onImages
    }

    func documentCameraViewController(_ controller: VNDocumentCameraViewController,
                                      didFinishWith scan: VNDocumentCameraScan) {
        let images = (0..<scan.pageCount).map { scan.imageOfPage(at: $0) }
        MainActor.assumeIsolated {
            controller.dismiss(animated: true)
            onImages(images)
        }
    }

    // Cancel and failure hand back no sheets, so the scanner lets go of its delegate and the sources it holds.
    func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
        MainActor.assumeIsolated {
            controller.dismiss(animated: true)
            onImages([])
        }
    }

    func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: any Error) {
        MainActor.assumeIsolated {
            controller.dismiss(animated: true)
            onImages([])
        }
    }
}
#endif
