import UIKit
import ImagePlayground
import ObjectiveC

/// `Add to Image Playground` in the object More menus, after Writing Tools (shapes, sticky notes,
/// text boxes) and first in the lasso's handwriting group. Image Playground is Apple Intelligence on
/// the device, like Writing Tools (Nib leaves out only cloud chatbot AI), so Nib offers it where the system has it and hides
/// the row everywhere else (`ImagePlaygroundViewController.isAvailable`: devices without Apple
/// Intelligence, the simulator, a Mac that does not offer it). The selection goes in as the source
/// image, its typed text as a concept; the image Image Playground makes lands on the page beside it.
extension ObjectsController {
    /// True where the system offers Image Playground. DEBUG `-NibImagePlayground on|off` decides for
    /// showcase scenes (the simulator has no Apple Intelligence).
    static var imagePlaygroundAvailable: Bool {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-NibImagePlayground"), i + 1 < args.count { return args[i + 1] == "on" }
        #endif
        return ImagePlaygroundViewController.isAvailable
    }

    /// The menu row, or nothing where Image Playground is not available.
    func imagePlaygroundRow() -> [UIMenuElement] {
        guard Self.imagePlaygroundAvailable else { return [] }
        return [UIAction(title: "Add to Image Playground", image: NibIcon.image("apple.image.playground")) { [weak self] _ in
            self?.openImagePlayground()
        }]
    }

    func openImagePlayground() {
        guard ImagePlaygroundViewController.isAvailable, let sel = selection, let session,
              let i = session.index(of: sel.pageID) else { return }
        let page = session.pages[i]
        let vc = ImagePlaygroundViewController()
        vc.sourceImage = selectionImage(sel, page: page)
        let text = selectedItems().compactMap { item -> String? in
            switch item {
            case .text(let t): t.text
            case .shape(let s): s.label?.text
            default: nil
            }
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { vc.concepts = [.extracted(from: text, title: nil)] }
        // The new image goes right of the selection, its centre level with the selection's.
        let b = sel.bounds
        let pageID = sel.pageID
        let bridge = ImagePlaygroundBridge { [weak self] data, ext in
            guard let self else { return }
            guard let data else { return host.showError("Betternotes could not read the image.") }
            insertImage(data: data, ext: ext, at: CGPoint(x: b.maxX + 24 + 100, y: b.midY), pageID: pageID,
                        size: CGSize(width: 200, height: 200), actionName: "Add Image")
        }
        vc.delegate = bridge
        objc_setAssociatedObject(vc, &ImagePlaygroundBridge.key, bridge, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        editMenu?.dismissMenu()
        host.present(vc)
    }
}

/// Holds the completion for one Image Playground sheet (its delegate is weak, so the sheet keeps this).
private final class ImagePlaygroundBridge: NSObject, ImagePlaygroundViewController.Delegate {
    nonisolated(unsafe) static var key: UInt8 = 0
    private let created: (Data?, String) -> Void

    init(created: @escaping (Data?, String) -> Void) {
        self.created = created
    }

    func imagePlaygroundViewController(_ controller: ImagePlaygroundViewController, didCreateImageAt imageURL: URL) {
        // Read now: the file is Image Playground's and may go with the sheet.
        let ext = imageURL.pathExtension.isEmpty ? "png" : imageURL.pathExtension.lowercased()
        created(try? Data(contentsOf: imageURL), ext)
        controller.dismiss(animated: true)
    }

    func imagePlaygroundViewControllerDidCancel(_ controller: ImagePlaygroundViewController) {
        controller.dismiss(animated: true)
    }
}
