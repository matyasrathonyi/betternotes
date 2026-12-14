import UIKit
import NibFormat
import NibEditing

/// Link areas (`LinkObject`) over lasso selections. Add Link in a selection's
/// More menu puts a link over the selection; a finger tap on a link with a writing tool follows it; the lasso
/// selects it (Open Link and Edit Link in its More menu), as with a linked text box.
extension ObjectsController {
    /// The selected link items.
    func selectedLinks() -> [LinkObject] {
        selectedItems().compactMap { if case .link(let l) = $0 { l } else { nil } }
    }

    /// The selection is one link and nothing else.
    var selectionIsOneLink: Bool {
        guard let sel = selection, sel.strokes.isEmpty, sel.objectIDs.count == 1 else { return false }
        return selectedLinks().count == 1
    }

    /// Open Link and Edit Link for a selected link, Add Link for any other selection.
    func linkMenuRows() -> [UIMenuElement] {
        guard selection != nil else { return [] }
        if selectionIsOneLink, let link = selectedLinks().first {
            let open = UIAction(title: "Open Link", image: NibIcon.image("arrow.up.forward.square")) { [weak self] _ in
                self?.open(link.target)
            }
            open.accessibilityIdentifier = "selection.openLink"
            let edit = UIAction(title: "Edit Link", image: NibIcon.image("link")) { [weak self] _ in
                self?.askForLinkArea(editing: link)
            }
            edit.accessibilityIdentifier = "selection.editLink"
            return [UIMenu(options: .displayInline, children: [open, edit])]
        }
        let add = UIAction(title: "Add Link", image: NibIcon.image("link")) { [weak self] _ in
            self?.askForLinkArea(editing: nil)
        }
        add.accessibilityIdentifier = "selection.addLink"
        return [UIMenu(options: .displayInline, children: [add])]
    }

    /// Add Link (a new link over the selection) or Edit Link (`editing`): a website or a page of this notebook,
    /// in the same sheet as a text link.
    func askForLinkArea(editing: LinkObject?) {
        guard let sel = selection, let session, let pageIndex = session.index(of: sel.pageID) else { return }
        let count = session.pages.count
        let pageID = sel.pageID
        let presets: [(String, Int)] = [("First Page", 0), ("Last Page", count - 1), ("Next Page", pageIndex + 1),
                                        ("Previous Page", pageIndex - 1)]
        func pageTarget(_ index: Int) -> TextLink? {
            guard let session = self.session, session.pages.indices.contains(index) else { return nil }
            return TextLink(kind: .page, pageId: session.pages[index].id)
        }
        // Edit Link shows the current target: the address, or the number of the page it leads to.
        var current = ""
        if let target = editing?.target {
            switch target.kind {
            case .url: current = target.url ?? ""
            case .page: current = target.pageId.flatMap { session.index(of: $0) }.map { "\($0 + 1)" } ?? ""
            default: break
            }
        }
        let prompt = LinkPromptController(
            title: editing == nil ? "Add Link" : "Edit Link",
            message: "Link the selection to a website or to a page of this notebook.",
            pages: presets.filter { $0.1 >= 0 && $0.1 < count }.map { .init(title: $0.0, index: $0.1) },
            showsRemove: editing != nil, text: current, confirmTitle: editing == nil ? "Add" : "Save",
            onText: { [weak self] text in
                if let n = Int(text.trimmingCharacters(in: .whitespaces)) {
                    guard let t = pageTarget(n - 1) else {
                        self?.host.showError("This notebook has no page \(n).")
                        return
                    }
                    self?.applyLinkArea(t, editing: editing, pageID: pageID, bounds: sel.bounds)
                    return
                }
                guard let url = LinkEditing.urlText(text) else { return }
                self?.applyLinkArea(TextLink(kind: .url, url: url), editing: editing, pageID: pageID, bounds: sel.bounds)
            },
            onPage: { [weak self] index in
                if let t = pageTarget(index) { self?.applyLinkArea(t, editing: editing, pageID: pageID, bounds: sel.bounds) }
            },
            onRemove: { [weak self] in
                guard let self, let editing, selection?.objectIDs == [editing.header.id] else { return }
                deleteSelection()
            })
        host.present(prompt.wrapped())
    }

    /// Writes a new link over `bounds` (page points) or retargets `editing`, as one undo step.
    func applyLinkArea(_ target: TextLink, editing: LinkObject?, pageID: PageID, bounds: CGRect) {
        if target.kind == .url, target.webURL == nil {
            return host.showError("Links can lead to web pages, email addresses and pages of this notebook.")
        }
        guard let session, let i = session.index(of: pageID) else { return }
        let page = session.pages[i]
        guard page.objectsWritable else { return host.showError("A link cannot be added to this page.") }
        var o = page.objects ?? .empty(pageId: pageID, inkPath: Page.inkPath(for: pageID))
        if let editing {
            guard LinkEditing.retarget([editing.header.id], to: target, in: &o) else { return }
            _ = commit(pageID, ink: nil, objects: o, actionName: "Edit Link")
            showSelection()
            return
        }
        let link = LinkEditing.make(over: bounds, target: target)
        do {
            try LinkEditing.insert(link, into: &o)
        } catch {
            return host.showError("The link could not be added.")
        }
        guard commit(pageID, ink: nil, objects: o, actionName: "Add Link") else { return }
        clearSelection()
    }

    /// A finger tap with a writing tool on a link area follows it. True when it did.
    func followLinkArea(at p: CGPoint, pageID: PageID) -> Bool {
        guard let session, let i = session.index(of: pageID), let o = session.pages[i].objects,
              let link = LinkEditing.hit(o, at: p, slop: 4 / max(stack.bakedScale, 0.1)) else { return false }
        open(link.target)
        return true
    }
}

/// A link area on the page: a light tint with a thin edge in the link colour, so a link is seen without
/// covering the writing under it. Not drawn in thumbnails or exports (the PDF gets a link annotation).
final class LinkObjectView: UIView {
    private(set) var object: LinkObject

    init(_ object: LinkObject) {
        self.object = object
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        layer.cornerCurve = .continuous
        isAccessibilityElement = true
        accessibilityTraits = .link
        update(object, scale: 1)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func update(_ object: LinkObject, scale: CGFloat) {
        self.object = object
        backgroundColor = UIColor.systemBlue.withAlphaComponent(0.08)
        layer.borderColor = UIColor.systemBlue.withAlphaComponent(0.45).cgColor
        layer.borderWidth = 1
        layer.cornerRadius = min(4 * scale, min(bounds.width, bounds.height) / 2)
        accessibilityIdentifier = "link.\(object.header.id)"
        accessibilityLabel = "Link"
        switch object.target.kind {
        case .url: accessibilityValue = object.target.url
        case .page: accessibilityValue = "Page"
        case .notebook: accessibilityValue = "Notebook"
        default: accessibilityValue = nil
        }
    }
}
