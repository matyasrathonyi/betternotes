import NibVault
import PhotosUI
import UIKit
import UniformTypeIdentifiers

/// One picture or file to put into a typed note, read off a picker, the camera, the scanner, a paste or a drop.
nonisolated enum IncomingAttachment: Sendable {
    /// A file with its own name (a Finder copy, a drop, a picked file or photo): stored under that name. The URL is a
    /// scratch copy the store removes; `source` is where the file came from, when it was a file on this device (a file
    /// already in the vault is linked, not copied again).
    case file(URL, name: String, source: URL?)
    /// Data without a name: stored as `<base>.<ext>` (`Pasted image <time>` when `base` is nil, Obsidian's name for
    /// pasted picture data).
    case data(Data, ext: String, base: String?)
}

/// The touch ways to add pictures and files to a typed note (Markdown notes and Documents): Photo Library, Take Photo,
/// Scan Document and Choose File, as one menu. Each hands its items to `onItems` in order. The Mac has paste, drop
/// and Edit > Insert Picture instead (no camera or scanner there).
@MainActor
final class AttachSources: NSObject, PHPickerViewControllerDelegate, UIImagePickerControllerDelegate,
                           UINavigationControllerDelegate, UIDocumentPickerDelegate {
    private let onItems: ([IncomingAttachment]) -> Void
    private weak var host: UIViewController?

    init(host: UIViewController, onItems: @escaping ([IncomingAttachment]) -> Void) {
        self.host = host
        self.onItems = onItems
    }

    /// The menu: Photo Library always; Take Photo and Scan Document where the device has a camera and the scanner;
    /// Choose File when `files` (any file; pictures only otherwise).
    func menu(files: Bool) -> UIMenu {
        var items: [UIMenuElement] = [
            UIAction(title: "Photo Library", image: UIImage(systemName: "photo.on.rectangle")) { [weak self] _ in self?.pickPhotos() },
        ]
        if AddPageSources.canTakePhoto {
            items.append(UIAction(title: "Take Photo", image: UIImage(systemName: "camera")) { [weak self] _ in self?.takePhoto() })
        }
        if AddPageSources.canScan {
            items.append(UIAction(title: "Scan Document", image: UIImage(systemName: "doc.viewfinder")) { [weak self] _ in self?.scan() })
        }
        items.append(UIAction(title: files ? "Choose File" : "Choose Picture", image: UIImage(systemName: "folder")) { [weak self] _ in
            self?.pickFiles(types: files ? [.item] : [.image])
        })
        return UIMenu(children: items)
    }

    // MARK: Photo Library

    func pickPhotos() {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 20
        config.selection = .ordered
        // JPEG rather than HEIC: a vault's pictures must open in Obsidian on any computer (Obsidian on a computer
        // does not draw HEIC).
        config.preferredAssetRepresentationMode = .compatible
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        host?.present(picker, animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        let providers = results.map(\.itemProvider)
        guard !providers.isEmpty else { return }
        Task {
            var items: [IncomingAttachment] = []
            for p in providers {
                if let a = await Self.read(p) { items.append(a) }
            }
            if !items.isEmpty { onItems(items) }
        }
    }

    // MARK: Take Photo

    func takePhoto() {
        guard AddPageSources.canTakePhoto else { return }
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.delegate = self
        host?.present(picker, animated: true)
    }

    nonisolated func imagePickerController(_ picker: UIImagePickerController,
                                           didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        let data = (info[.originalImage] as? UIImage)?.jpegData(compressionQuality: 0.9)
        MainActor.assumeIsolated {
            picker.dismiss(animated: true)
            if let data { onItems([.data(data, ext: "jpg", base: nil)]) }
        }
    }

    nonisolated func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        MainActor.assumeIsolated { picker.dismiss(animated: true) }
    }

    // MARK: Scan Document

    /// Each scanned sheet becomes one JPEG picture, in order (`Scan <time>.jpg`, then `Scan <time> 1.jpg` ...).
    func scan() {
        guard let host else { return }
        let base = "Scan " + Self.stamp(Date())
        AddPageSources.scanner.scan(from: host) { [weak self] images in
            let items: [IncomingAttachment] = images.compactMap { im in
                im.jpegData(compressionQuality: 0.85).map { .data($0, ext: "jpg", base: base) }
            }
            if !items.isEmpty { self?.onItems(items) }
        }
    }

    /// `20261210153012`, local time (Obsidian's stamp).
    nonisolated static func stamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMddHHmmss"
        return f.string(from: date)
    }

    // MARK: Choose File

    func pickFiles(types: [UTType]) {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = self
        host?.present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        // The picker's own copies (`asCopy`) move into scratch folders off the main thread; nothing is left behind.
        Task {
            let items: [IncomingAttachment] = await Task.detached(priority: .userInitiated) {
                urls.compactMap { u in Self.scratchCopy(of: u, name: u.lastPathComponent, move: true).map { .file($0, name: u.lastPathComponent, source: nil) } }
            }.value
            if !items.isEmpty { onItems(items) }
        }
    }

    // MARK: Reading item providers (paste, drop, Photos)

    /// Item providers that are attachments rather than text (`AttachmentTypes.isAttachment`).
    nonisolated static func isAttachment(_ p: NSItemProvider) -> Bool {
        AttachmentTypes.isAttachment(types: p.registeredContentTypes, suggestedName: p.suggestedName)
    }

    /// Whether these providers are attachments a note takes (all of them must be; mixed text goes to the text view).
    nonisolated static func takesAttachments(_ providers: [NSItemProvider]) -> Bool {
        !providers.isEmpty && providers.allSatisfy(isAttachment)
    }

    /// One provider as a file or picture data, nil when it cannot be read. Temporary copies live until the store
    /// copies them. The bytes are the item's own: a named file in the type its name says, picture data in the first
    /// kept type it lists (TIFF and HEIC data become PNG). The copy and the conversion run off the main thread (in this
    /// target a nonisolated async function runs on its caller's actor); the provider's own loads call back off it.
    nonisolated static func read(_ p: NSItemProvider) async -> IncomingAttachment? {
        let types = p.registeredContentTypes
        // A file URL (Finder's copy): that file, under its name, or nothing (never the icon Finder lists beside it).
        if types.contains(where: { $0.conforms(to: .fileURL) }) {
            guard p.canLoadObject(ofClass: URL.self) else { return nil }
            let url: URL? = await withCheckedContinuation { c in
                _ = p.loadObject(ofClass: URL.self) { u, _ in c.resume(returning: u) }
            }
            guard let url, url.isFileURL,
                  let copy = await Task.detached(priority: .userInitiated, operation: { scratchCopy(of: url, name: url.lastPathComponent) }).value
            else { return nil }
            return .file(copy, name: url.lastPathComponent, source: url)
        }
        // A named file (a drop from Finder or Photos, a photo picked in Photos).
        if let name = p.suggestedName, AttachmentTypes.isAttachment(types: types, suggestedName: name),
           let type = AttachmentTypes.fileType(types: types, name: name) {
            let ext = type.preferredFilenameExtension ?? "dat"
            let full = (name as NSString).pathExtension.isEmpty ? "\(name).\(ext)" : name
            guard let copy = await fileCopy(p, type: type, name: full) else { return nil }
            return .file(copy, name: full, source: nil)
        }
        // Picture data without a name: Obsidian's `Pasted image <time>`.
        guard let type = AttachmentTypes.pictureType(types: types) else { return nil }
        let data: Data? = await withCheckedContinuation { c in
            _ = p.loadDataRepresentation(for: type) { d, _ in c.resume(returning: d) }
        }
        guard let data else { return nil }
        if let ext = AttachmentTypes.keptImageExtension(type) { return .data(data, ext: ext, base: nil) }
        guard let png = await Task.detached(priority: .userInitiated, operation: { UIImage(data: data)?.pngData() }).value else { return nil }
        return .data(png, ext: "png", base: nil)
    }

    nonisolated static func fileCopy(_ p: NSItemProvider, type: UTType, name: String) async -> URL? {
        await withCheckedContinuation { c in
            _ = p.loadFileRepresentation(for: type, openInPlace: false) { url, _, _ in
                // The provider deletes its file when this returns: copy it first.
                c.resume(returning: url.flatMap { scratchCopy(of: $0, name: name) })
            }
        }
    }

    /// A copy of `url` (moved when `move`) in a scratch folder of its own, outside the vault and the package.
    nonisolated static func scratchCopy(of url: URL, name: String, move: Bool = false) -> URL? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else { return nil }
        let dir = FileManager.default.temporaryDirectory.appending(path: "nib-attach-\(UUID().uuidString)", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dst = dir.appending(path: "attachment.tmp", directoryHint: .notDirectory)
            if move { try FileManager.default.moveItem(at: url, to: dst) } else { try FileManager.default.copyItem(at: url, to: dst) }
            return dst
        } catch {
            try? FileManager.default.removeItem(at: dir)
            return nil
        }
    }

    /// Removes the scratch copies of items that were not stored.
    nonisolated static func discard(_ items: [IncomingAttachment]) {
        for case .file(let u, _, _) in items { try? FileManager.default.removeItem(at: u.deletingLastPathComponent()) }
    }
}
