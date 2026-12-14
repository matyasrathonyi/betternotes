import UIKit
import Photos
import PhotosUI
import ImageIO
import UniformTypeIdentifiers
import NibFormat
import NibStore
import NibEditing
import NibPerf

/// Images: the `Images` popover with recent photos, the camera, `Insert
/// from...` (Files, Photos), and putting an image on a page (downscaled and decoded off the main
/// thread, content-addressed, placed and selected).
extension ObjectsController {
    /// The Image tool button: the `Images` popover under it.
    /// A second tap on the button closes it (`PopoverToggle`), as with the other tools.
    func showImages(from anchor: UIView) {
        guard !isBlocked, !isSuspended, !PopoverToggle.closesInstead(from: anchor) else { return }
        let vc = ImagesPopover(
            pick: { [weak self] data, ext in self?.insertImage(data: data, ext: ext) },
            camera: { [weak self] in self?.takePhoto() },
            insertFrom: { [weak self] in self?.insertFromMenu() ?? [] },
            failed: { [weak self] message in self?.host.showError(message) })
        imagesPopover = vc
        // The Image button shows selected and the pen options give way while
        // the popover is up, as with Elements.
        vc.onClose = { [weak self] in self?.imagesShown?(false) }
        // Like Elements, Image has no sub-bar; the Text, Shapes or Sticky Note sub-bar goes.
        let retracts = [textSubBar, shapeSubBar, stickySubBar].contains { !$0.isHidden }
        leaveTextMode()
        imagesShown?(true)
        // The old sub-bar slides away first, then the card grows.
        if retracts, !UIAccessibility.isReduceMotionEnabled {
            DispatchQueue.main.asyncAfter(deadline: .now() + SubBarDock.outDuration) { [weak self, weak anchor] in
                guard let self, let anchor, anchor.window != nil else { return }
                popover(vc, from: anchor, arrow: .up)
            }
        } else {
            popover(vc, from: anchor, arrow: .up)
        }
    }

    /// `Insert from...`: Files and Photos (Image Playground is Apple Intelligence, not in Nib).
    func insertFromMenu() -> [UIMenuElement] {
        [
            UIAction(title: "Files", image: NibIcon.image("folder")) { [weak self] _ in self?.dismissThen("images.files") { self?.pickFile() } },
            UIAction(title: "Photos", image: NibIcon.image("image")) { [weak self] _ in self?.dismissThen("images.photos") { self?.pickPhotoLibrary() } },
        ]
    }

    /// Files, Photos and the camera: the popover goes at once (no closing slide) and the picker comes up from that
    /// non-animated dismissal's completion, so it is never presented while the popover is still closing (act before
    /// dismiss). Before, the picker waited for UIKit's animated close. DEBUG `-NibActAfterDismiss` brings
    /// that back for paired numbers.
    private func dismissThen(_ place: String, _ next: @escaping () -> Void) {
        // A second tap while the popover closes would bring up a second picker.
        if let presented = imagesPopover, presented.isBeingDismissed { return }
        ActTiming.tap(place)
        if let presented = imagesPopover, presented.presentingViewController != nil {
            if ActTiming.oldLogic {
                presented.dismiss(animated: true) {
                    ActTiming.acted(place)
                    next()
                }
                return
            }
            ActTiming.dismissAtOnce(presented, place: place,
                                    using: { presented.dismiss(animated: false, completion: $0) }, then: next)
        } else {
            ActTiming.acted(place)
            next()
        }
    }

    /// The I key: the Images popover under the Image button, or the Photos picker without one.
    func pickPhoto() {
        if let anchor = toolAnchor?(.image) { showImages(from: anchor) } else { pickPhotoLibrary() }
    }

    /// Photos picker (no library permission needed: the system picker hands over only the chosen photo).
    func pickPhotoLibrary() {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 10
        config.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        host.present(picker)
    }

    func pickFile() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.image], asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = true
        host.present(picker)
    }

    /// The popover's camera button.
    func takePhoto() {
        dismissThen("images.camera") { [weak self] in
            guard let self else { return }
            guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
                return host.showError("No camera is available on this device.")
            }
            let picker = UIImagePickerController()
            picker.sourceType = .camera
            picker.cameraCaptureMode = .photo
            picker.delegate = cameraDelegate
            host.present(picker)
        }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        for (k, url) in urls.prefix(10).enumerated() { insertImage(from: url, offset: CGFloat(k) * 20) }
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        for (k, result) in results.enumerated() {
            let provider = result.itemProvider
            guard provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) else { continue }
            provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { [weak self] url, _ in
                // The file is deleted when this returns: copy the bytes now.
                let data = url.flatMap { try? Data(contentsOf: $0) }
                let ext = url?.pathExtension.lowercased() ?? "jpg"
                Task { @MainActor in
                    guard let self else { return }
                    guard let data else { return self.host.showError("Betternotes could not read that photo.") }
                    self.insertImage(data: data, ext: ext.isEmpty ? "jpg" : ext, offset: CGFloat(k) * 20)
                }
            }
        }
    }

    func insertImage(from url: URL, offset: CGFloat = 0) {
        Task {
            let data = await Task.detached { () -> Data? in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                return try? Data(contentsOf: url)
            }.value
            guard let data else { return host.showError("Betternotes could not read that image.") }
            insertImage(data: data, ext: url.pathExtension.isEmpty ? "png" : url.pathExtension.lowercased(), offset: offset)
        }
    }

    /// Stores the image as a content-addressed asset (re-encoded once when huge or carrying a
    /// location, spec 4.2), places it below the ink (centred on `point`, else in the middle of the
    /// visible part of the page), and selects it.
    func insertImage(data: Data, ext: String, at point: CGPoint? = nil, pageID target: PageID? = nil, offset: CGFloat = 0,
                     size: CGSize? = nil, actionName: String = "Add Image") {
        guard !isBlocked, let session, !session.pages.isEmpty else { return }
        let index = target.flatMap { session.index(of: $0) } ?? min(stack.currentIndex, session.pages.count - 1)
        let pageID = session.pages[index].id
        Task {
            // The page may still be loading (just opened, or scrolled to): wait for its ink and objects.
            if session.pages[index].objects == nil { _ = await session.loadedInk(index) }
            guard !isBlocked else { return }
            guard let i = session.index(of: pageID), session.pages[i].objectsWritable else {
                return host.showError("Images cannot be added to this page.")
            }
            guard let prepared = await Task.detached(priority: .userInitiated, operation: { Self.prepare(data, ext: ext) }).value else {
                return host.showError("That file is not an image Betternotes can read.")
            }
            do {
                let asset = try await session.importAsset(prepared.data, ext: prepared.ext)
                guard let i = session.index(of: pageID), var objects = session.pages[i].objects else { return }
                let page = session.pages[i]
                let pageSize = CGSize(width: page.size.w, height: page.size.h)
                var frame = ImagePlacement.frame(pixelSize: prepared.pixelSize, pageSize: pageSize, visible: stack.visiblePageRect(i))
                if let size {
                    // Elements keep their own size, centred where the image would go.
                    frame = CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2, width: size.width, height: size.height)
                }
                if let point {
                    frame.origin = CGPoint(x: point.x - frame.width / 2, y: point.y - frame.height / 2)
                }
                frame = frame.offsetBy(dx: offset, dy: offset)
                let image = ImageObject(header: ObjectHeader(z: "a0", frame: Rect(frame)), asset: asset,
                                        pixelSize: Size(w: prepared.pixelSize.width, h: prepared.pixelSize.height))
                try PageObjectEditing.insert(.image(image), into: &objects)
                guard commit(page.id, ink: nil, objects: objects, actionName: actionName),
                      let j = session.index(of: page.id) else { return }
                finishOneShot()
                toolDidChange(.lasso)
                if mode != .lasso { setMode(.lasso) }
                setSelection(singleSelection(image.header.id, kind: .image, page: session.pages[j], session: session))
            } catch {
                host.showError("Betternotes could not add the image: \(NotebookSession.describe(error))")
            }
        }
    }

    struct PreparedImage: Sendable {
        var data: Data
        var ext: String
        var pixelSize: CGSize
    }

    /// Oriented pixel size; images over 4096 px or 12 MB, and photos that carry a location, are
    /// re-encoded once to HEIC (JPEG when HEIC is not available) at most 4096 px, which drops GPS
    /// and other metadata.
    nonisolated static func prepare(_ data: Data, ext: String) -> PreparedImage? {
        // A vector sticker (PDF) is kept as it is; its "pixel" size is its page size in points.
        if VectorImage.isVector(ext: ext) {
            guard let size = VectorImage.size(of: data) else { return nil }
            return PreparedImage(data: data, ext: "pdf", pixelSize: size)
        }
        guard let src = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(src) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              var w = props[kCGImagePropertyPixelWidth] as? Int, var h = props[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        if let o = props[kCGImagePropertyOrientation] as? Int, (5...8).contains(o) { swap(&w, &h) }
        let size = CGSize(width: w, height: h)
        let located = props[kCGImagePropertyGPSDictionary] != nil
        guard located || ImagePlacement.needsDownscale(pixelSize: size, bytes: data.count) else {
            return PreparedImage(data: data, ext: ext, pixelSize: size)
        }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(ImagePlacement.maxPixels, max(w, h)),
        ]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        for (type, e) in [(UTType.heic, "heic"), (UTType.jpeg, "jpg")] {
            let out = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil) else { continue }
            CGImageDestinationAddImage(dest, thumb, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
            if CGImageDestinationFinalize(dest), out.length > 0 {
                return PreparedImage(data: out as Data, ext: e, pixelSize: CGSize(width: thumb.width, height: thumb.height))
            }
        }
        return nil
    }
}

/// The camera's delegate (UIImagePickerController wants an NSObject that is also a navigation
/// controller delegate); hands the photo back as JPEG data.
final class CameraDelegate: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    var onImage: ((Data) -> Void)?

    func imagePickerController(_ picker: UIImagePickerController,
                               didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        picker.dismiss(animated: true)
        guard let image = info[.originalImage] as? UIImage else { return }
        Task { [weak self] in
            let data = await Task.detached(priority: .userInitiated) { image.jpegData(compressionQuality: 0.85) }.value
            if let data { self?.onImage?(data) }
        }
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { picker.dismiss(animated: true) }
}

/// The `Images` popover, 380 x 590 (at rest: x 405..785, y 127..717): title, round
/// camera button, the latest photos in a grid (Photos access, limited is enough), and an
/// `Insert from...` pill at the bottom. Without access it shows `Cannot Display Your Photos` with
/// where to allow it.
final class ImagesPopover: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate {
    private let pick: (Data, String) -> Void
    private let camera: () -> Void
    private let insertFrom: () -> [UIMenuElement]
    private let failed: (String) -> Void
    private var assets: PHFetchResult<PHAsset>?
    private let images = PHCachingImageManager()
    private lazy var grid = UICollectionView(frame: .zero, collectionViewLayout: Self.layout())
    private let empty = UIStackView()
    private let limitedButton = UIButton(type: .system)
    /// Registered with the photo library on `fetchQueue`; nil until the first allowed refresh.
    private var observer: LibraryObserver?
    /// Bumped by every refresh; a fetch that lands after a newer one started is dropped.
    private var fetchGeneration = 0
    /// Empty tiles shown while the first fetch runs, so the grid is there at once and the photos fill the same tiles.
    private var placeholders = 0

    /// The Photos fetch and observer registration (a field log: the first `fetchAssets` of a launch waits on
    /// the photos daemon over XPC, 862 and 1111 ms on the main thread). Serial: refreshes land in order.
    private static let fetchQueue = DispatchQueue(label: "nib.images.fetch", qos: .userInitiated)
    /// Photos the last fetch found (capped at `fetchLimit`): the next popover's placeholder count. Before any fetch:
    /// the tiles a full popover shows.
    private static var lastCount = 15
    /// The popover went away (the Image button stops showing selected, the pen options come back).
    var onClose: (() -> Void)?

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil { onClose?() }
    }

    /// The newest photos only: the grid is for "the photo I just took".
    static let fetchLimit = 120

    init(pick: @escaping (Data, String) -> Void, camera: @escaping () -> Void,
         insertFrom: @escaping () -> [UIMenuElement], failed: @escaping (String) -> Void) {
        self.pick = pick
        self.camera = camera
        self.insertFrom = insertFrom
        self.failed = failed
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = CGSize(width: 380, height: 590)
        images.allowsCachingHighQualityImages = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit {
        if let observer { Self.fetchQueue.async { PHPhotoLibrary.shared().unregisterChangeObserver(observer) } }
    }

    /// The photo library's change observer, apart from the popover so the popover is never retained or released on
    /// `fetchQueue`.
    nonisolated private final class LibraryObserver: NSObject, PHPhotoLibraryChangeObserver, @unchecked Sendable {
        weak var popover: ImagesPopover?
        func photoLibraryDidChange(_ changeInstance: PHChange) {
            Task { @MainActor [weak self] in
                self?.popover?.refresh(status: PHPhotoLibrary.authorizationStatus(for: .readWrite))
            }
        }
    }

    /// A fetch result handed from `fetchQueue` to the main thread (PHFetchResult is immutable and thread-safe).
    nonisolated private struct Fetched: @unchecked Sendable {
        let result: PHFetchResult<PHAsset>
    }

    static func layout() -> UICollectionViewLayout {
        let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1 / 3), heightDimension: .fractionalWidth(1 / 3)))
        item.contentInsets = NSDirectionalEdgeInsets(top: 1, leading: 1, bottom: 1, trailing: 1)
        let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1),
                                                                         heightDimension: .fractionalWidth(1 / 3)),
                                                       repeatingSubitem: item, count: 3)
        return UICollectionViewCompositionalLayout(section: NSCollectionLayoutSection(group: group))
    }

    override func viewDidLoad() {
        let loadStart = CACurrentMediaTime()
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.11, green: 0.12, blue: 0.13, alpha: 1)
        view.accessibilityIdentifier = "images.popover"
        let title = UILabel()
        title.text = "Images"
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        title.textColor = .white
        let cameraButton = UIButton(type: .system)
        var cc = UIButton.Configuration.filled()
        cc.image = NibIcon.image("camera", configuration: UIImage.SymbolConfiguration(pointSize: 15))
        cc.baseBackgroundColor = UIColor(white: 1, alpha: 0.12)
        cc.baseForegroundColor = .white
        cc.cornerStyle = .capsule
        cameraButton.configuration = cc
        cameraButton.accessibilityLabel = "Camera"
        cameraButton.accessibilityIdentifier = "images.camera"
        cameraButton.addAction(UIAction { [weak self] _ in self?.camera() }, for: .primaryActionTriggered)

        grid.backgroundColor = .clear
        grid.dataSource = self
        grid.delegate = self
        grid.register(PhotoCell.self, forCellWithReuseIdentifier: "photo")
        grid.accessibilityIdentifier = "images.grid"

        let insert = UIButton(type: .system)
        var ic = UIButton.Configuration.filled()
        var t = AttributedString("Insert from...")
        t.font = .systemFont(ofSize: 15, weight: .medium)
        ic.attributedTitle = t
        ic.baseBackgroundColor = UIColor(white: 1, alpha: 0.14)
        ic.baseForegroundColor = .white
        ic.cornerStyle = .capsule
        insert.configuration = ic
        insert.accessibilityIdentifier = "images.insertFrom"
        insert.menu = UIMenu(children: [UIDeferredMenuElement.nibUncached { [weak self] done in done(self?.insertFrom() ?? []) }])
        insert.showsMenuAsPrimaryAction = true

        var lc = UIButton.Configuration.plain()
        var lt = AttributedString("Select More Photos...")
        lt.font = .systemFont(ofSize: 13)
        lc.attributedTitle = lt
        limitedButton.configuration = lc
        limitedButton.isHidden = true
        limitedButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: self)
        }, for: .primaryActionTriggered)

        buildEmpty()
        for v in [title, cameraButton, grid, empty, insert, limitedButton] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        let g = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            title.centerXAnchor.constraint(equalTo: g.centerXAnchor),
            title.topAnchor.constraint(equalTo: g.topAnchor, constant: 15),
            cameraButton.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -14),
            cameraButton.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            cameraButton.widthAnchor.constraint(equalToConstant: 36),
            cameraButton.heightAnchor.constraint(equalToConstant: PopoverMetrics.isDense ? 28 : 36),
            limitedButton.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 10),
            limitedButton.centerXAnchor.constraint(equalTo: g.centerXAnchor),
            grid.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 22),
            grid.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 8),
            grid.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -8),
            grid.bottomAnchor.constraint(equalTo: insert.topAnchor, constant: -12),
            empty.centerXAnchor.constraint(equalTo: g.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: g.centerYAnchor, constant: -10),
            empty.widthAnchor.constraint(equalToConstant: 356),
            insert.centerXAnchor.constraint(equalTo: g.centerXAnchor),
            insert.bottomAnchor.constraint(equalTo: g.bottomAnchor, constant: -14),
            insert.heightAnchor.constraint(equalToConstant: PopoverMetrics.isDense ? 28 : 36),
        ])
        refresh(status: PHPhotoLibrary.authorizationStatus(for: .readWrite))
        // `imagesPopover`: the main thread's time building the popover (the photo fetch included when it ran there).
        FieldPerf.emit("imagesPopover", ["loadMs": ActionTimeline.json((CACurrentMediaTime() - loadStart) * 1000)])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Ask on first use: Select Photos (limited) is enough for the grid.
        if PHPhotoLibrary.authorizationStatus(for: .readWrite) == .notDetermined {
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
                Task { @MainActor [weak self] in self?.refresh(status: status) }
            }
        }
    }

    /// No Photos access: a Line and wash drawing (a photo print under a closed padlock), the heading and the way to
    /// allow access. The panel is always dark, so the drawing is too. Decorative: the heading says it.
    private func buildEmpty() {
        let art = InkStillView(asset: "editor-photos-locked", accessibilityLabel: "")
        art.overrideUserInterfaceStyle = .dark
        art.accessibilityIdentifier = "images.noAccess.art"
        art.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            art.widthAnchor.constraint(equalToConstant: 190), art.heightAnchor.constraint(equalToConstant: 152),
        ])
        let heading = UILabel()
        heading.text = "Cannot Display Your Photos"
        heading.font = .systemFont(ofSize: 16, weight: .semibold)
        heading.textColor = .white
        let body = UILabel()
        body.text = "To see your latest photos here, allow Betternotes to access your Photos library. Allow access by navigating to Settings > Privacy & Security > Photos and selecting Betternotes."
        body.font = .systemFont(ofSize: 13)
        body.textColor = UIColor(white: 1, alpha: 0.6)
        body.numberOfLines = 0
        body.textAlignment = .center
        empty.axis = .vertical
        empty.alignment = .center
        empty.spacing = 12
        empty.setCustomSpacing(24, after: art)
        [art, heading, body].forEach(empty.addArrangedSubview)
        empty.accessibilityIdentifier = "images.noAccess"
        empty.isHidden = true
    }

    /// Shows the grid, the empty state or the limited-access button for `status`, and fetches the newest photos on
    /// `fetchQueue`. The first time the grid shows `lastCount` empty tiles at once; the photos fill them when the
    /// fetch lands (same layout, no jump). DEBUG `-NibImagesFetchOnMain` fetches on the main thread as before, for
    /// paired numbers.
    private func refresh(status: PHAuthorizationStatus) {
        let allowed = status == .authorized || status == .limited
        empty.isHidden = allowed || status == .notDetermined
        grid.isHidden = !allowed
        limitedButton.isHidden = status != .limited
        guard allowed else { return }
        fetchGeneration += 1
        let generation = fetchGeneration
        let register: LibraryObserver?
        if observer == nil {
            let o = LibraryObserver()
            o.popover = self
            observer = o
            register = o
        } else {
            register = nil
        }
        if assets == nil, placeholders == 0 {
            placeholders = Self.lastCount
            grid.reloadData()
        }
        let first = assets == nil
        let start = CACurrentMediaTime()
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "NibImagesFetchOnMain") {
            if let register { PHPhotoLibrary.shared().register(register) }
            land(Fetched(result: Self.fetch()), generation: generation, first: first, start: start, fetchedAt: CACurrentMediaTime(),
                 onMain: true)
            return
        }
        #endif
        Self.fetchQueue.async { [weak self] in
            if let register { PHPhotoLibrary.shared().register(register) }
            let fetched = Fetched(result: Self.fetch())
            let fetchedAt = CACurrentMediaTime()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.land(fetched, generation: generation, first: first, start: start, fetchedAt: fetchedAt, onMain: false)
                }
            }
        }
    }

    /// The newest `fetchLimit` images, with the first screen of assets read in (`object(at:)` reads in batches).
    nonisolated private static func fetch() -> PHFetchResult<PHAsset> {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = fetchLimit
        let result = PHAsset.fetchAssets(with: .image, options: options)
        if result.count > 0 { _ = result.objects(at: IndexSet(integersIn: 0..<min(result.count, 24))) }
        return result
    }

    private func land(_ fetched: Fetched, generation: Int, first: Bool, start: CFTimeInterval, fetchedAt: CFTimeInterval,
                      onMain: Bool) {
        guard generation == fetchGeneration else { return }
        assets = fetched.result
        placeholders = 0
        Self.lastCount = min(fetched.result.count, Self.fetchLimit)
        grid.reloadData()
        // `imagesFetch`: how long the photos took to come, and how much of it the
        // main thread waited (`onMain` 1: all of it).
        FieldPerf.emit("imagesFetch", ["ms": ActionTimeline.json((fetchedAt - start) * 1000),
                                       "landMs": ActionTimeline.json((CACurrentMediaTime() - start) * 1000),
                                       "count": fetched.result.count, "first": first ? 1 : 0, "onMain": onMain ? 1 : 0])
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        assets?.count ?? placeholders
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "photo", for: indexPath) as! PhotoCell
        guard let assets, indexPath.item < assets.count else {
            cell.accessibilityIdentifier = "images.placeholder.\(indexPath.item)"
            return cell
        }
        let asset = assets.object(at: indexPath.item)
        cell.assetID = asset.localIdentifier
        cell.accessibilityIdentifier = "images.photo.\(indexPath.item)"
        let side = 120 * (view.window?.screen.scale ?? 2)
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = false
        images.requestImage(for: asset, targetSize: CGSize(width: side, height: side), contentMode: .aspectFill,
                            options: options) { [weak cell] image, _ in
            guard let cell, cell.assetID == asset.localIdentifier else { return }
            cell.image.image = image
        }
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let assets, indexPath.item < assets.count else { return }
        let asset = assets.object(at: indexPath.item)
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.version = .current
        // A photo kept only in iCloud Photos is downloaded by the system, as the Photos picker does.
        options.isNetworkAccessAllowed = true
        let pick = pick, failed = failed
        PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, uti, _, _ in
            Task { @MainActor in
                guard let data else { return failed("Betternotes could not read that photo.") }
                let ext = uti.flatMap { UTType($0)?.preferredFilenameExtension } ?? "jpg"
                pick(data, ext)
            }
        }
        dismiss(animated: true)
    }

    private final class PhotoCell: UICollectionViewCell {
        let image = UIImageView()
        var assetID: String?

        override init(frame: CGRect) {
            super.init(frame: frame)
            image.contentMode = .scaleAspectFill
            image.clipsToBounds = true
            image.backgroundColor = UIColor(white: 1, alpha: 0.06)
            image.frame = contentView.bounds
            image.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            contentView.addSubview(image)
            isAccessibilityElement = true
            accessibilityLabel = "Photo"
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func prepareForReuse() {
            super.prepareForReuse()
            image.image = nil
            assetID = nil
        }
    }
}
