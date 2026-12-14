import UIKit
import NibFormat
import NibEditing

/// Add Comment and Zoom: a comment is a local note on the object, kept in its `meta.comment`
/// (FORMAT.md section 4); it stays on the device with the notebook. Zoom brings the selected object
/// up to a readable size.
extension ObjectsController {
    /// The first selected object's comment.
    var selectedComment: String? {
        selectedItems().lazy.compactMap { PageObjectEditing.header(of: $0)?.comment }.first
    }

    var hasComment: Bool { selectedComment != nil }

    /// The More menus' row: Add Comment, or Edit Comment when the object has one.
    func commentAction() -> UIAction {
        UIAction(title: hasComment ? "Edit Comment" : "Add Comment", image: NibIcon.image("text.bubble")) { [weak self] _ in
            self?.askForComment()
        }
    }

    /// An alert with the comment's text; Save writes it (one undo step), Delete Comment removes it.
    func askForComment() {
        guard let sel = selection, !sel.objectIDs.isEmpty else { return }
        let existing = selectedComment
        let alert = UIAlertController(title: existing == nil ? "Add Comment" : "Comment",
                                      message: "A note on this object. It stays with the notebook on this device.",
                                      preferredStyle: .alert)
        alert.addTextField { f in
            f.text = existing
            f.placeholder = "Comment"
            f.autocapitalizationType = .sentences
            f.clearButtonMode = .whileEditing
            f.accessibilityIdentifier = "comment.field"
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        if existing != nil {
            alert.addAction(UIAlertAction(title: "Delete Comment", style: .destructive) { [weak self] _ in
                self?.setComment(nil)
            })
        }
        alert.addAction(UIAlertAction(title: "Save", style: .default) { [weak self, weak alert] _ in
            self?.setComment(alert?.textFields?.first?.text)
        })
        host.present(alert)
    }

    // MARK: Comment marks

    /// A comment mark was tapped: the comment in a popover by the mark, to read, edit, resolve or
    /// delete. Works with every tool and in Read Only (reading only).
    func overlay(_ overlay: SelectionOverlayView, commentTapped objectID: String, from mark: UIView) {
        guard let pageID = overlay.pageID, let session, let i = session.index(of: pageID),
              let objects = session.pages[i].objects, let item = PageObjectEditing.item(objectID, in: objects),
              let h = PageObjectEditing.header(of: item), let text = h.comment else { return }
        let editable = !isBlocked && !isSuspended && session.pages[i].objectsWritable
        let page = CommentPopover(text: text, resolved: h.commentResolved, editable: editable)
        page.onDone = { [weak self] newText, resolved in
            self?.changeComment(objectID, pageID: pageID, text: newText, resolved: resolved)
        }
        // An opaque card (the system popover's glass let the page show through).
        page.modalPresentationStyle = .popover
        page.popoverPresentationController?.backgroundColor = PopoverPage.background
        popover(page, from: mark, arrow: markPopoverArrow(from: mark, size: page.preferredContentSize))
    }

    /// The side of a comment mark where its popover covers none of the bars (the
    /// tool's sub-bar, the object bars) and stays above the keyboard: under the mark, over it, right
    /// of it, left of it. UIKit's own choice put the card over the Shapes sub-bar and the object bar.
    func markPopoverArrow(from mark: UIView, size: CGSize) -> UIPopoverArrowDirection {
        guard mark.window != nil else { return [.up, .down, .left, .right] }
        let m = mark.convert(mark.bounds, to: hostView)
        let arrow: CGFloat = 13, margin: CGFloat = 8
        var bars = [actionBar, formatBar, styleBar, textSubBar, shapeSubBar, stickySubBar]
            .filter { !$0.isHidden && $0.alpha > 0.01 && $0.superview != nil }
            .map { $0.convert($0.bounds, to: hostView) }
        if let sub = SubBarClearance.visibleBar(near: hostView) { bars.append(sub.convert(sub.bounds, to: hostView)) }
        let top = chromeBottom() + margin
        let bottom = min(hostView.bounds.maxY - hostView.safeAreaInsets.bottom,
                         hostView.keyboardLayoutGuide.layoutFrame.minY) - margin
        let area = CGRect(x: margin, y: top, width: hostView.bounds.width - 2 * margin, height: max(0, bottom - top))
        func clampX(_ x: CGFloat) -> CGFloat { min(max(x, area.minX), area.maxX - size.width) }
        func clampY(_ y: CGFloat) -> CGFloat { min(max(y, area.minY), area.maxY - size.height) }
        let candidates: [(UIPopoverArrowDirection, CGRect)] = [
            (.up, CGRect(x: clampX(m.midX - size.width / 2), y: m.maxY + arrow, width: size.width, height: size.height)),
            (.down, CGRect(x: clampX(m.midX - size.width / 2), y: m.minY - arrow - size.height, width: size.width, height: size.height)),
            (.left, CGRect(x: m.maxX + arrow, y: clampY(m.midY - size.height / 2), width: size.width, height: size.height)),
            (.right, CGRect(x: m.minX - arrow - size.width, y: clampY(m.midY - size.height / 2), width: size.width, height: size.height)),
        ]
        for (direction, r) in candidates where area.contains(r) && !bars.contains(where: { $0.intersects(r) }) {
            return direction
        }
        return [.up, .down, .left, .right]
    }

    /// Writes one object's comment and resolved state as one undo step (nothing when unchanged).
    func changeComment(_ id: String, pageID: PageID, text: String?, resolved: Bool) {
        guard !isBlocked, let session, let i = session.index(of: pageID), var o = session.pages[i].objects,
              session.pages[i].objectsWritable else { return }
        let before = o
        PageObjectEditing.setComment([id], text, in: &o)
        PageObjectEditing.setCommentResolved([id], resolved, in: &o)
        guard o != before else { return }
        let name = text?.isEmpty == false ? (resolved ? "Resolve Comment" : "Comment") : "Delete Comment"
        guard commit(pageID, ink: nil, objects: o, actionName: name) else { return }
        if var sel = selection, sel.pageID == pageID {
            sel.revision = session.revision(of: pageID)
            selection = sel
            showSelection()
        }
    }

    func setComment(_ text: String?) {
        guard var sel = selection, let session, let i = session.index(of: sel.pageID), var o = session.pages[i].objects else { return }
        PageObjectEditing.setComment(Set(sel.objectIDs), text, in: &o)
        guard o != session.pages[i].objects else { return }
        guard commit(sel.pageID, ink: nil, objects: o, actionName: text?.isEmpty == false ? "Comment" : "Delete Comment") else {
            return clearSelection()
        }
        sel.revision = session.revision(of: sel.pageID)
        selection = sel
        showSelection()
    }

    /// Zoom opens the zoom window on the object.
    /// Without it (a test host), the page zooms in around the object until it fills about 45% of
    /// the width (at most the editor's 5x).
    func zoomToSelection() {
        guard let sel = selection, stack.objectsSlot(for: sel.pageID) != nil else { return }
        if let accessories = AccessoriesController.controller(for: hostView) {
            let target = (sel.pageID, CGPoint(x: sel.bounds.midX, y: sel.bounds.midY))
            clearSelection()
            return accessories.openZoomWindow(at: target)
        }
        stack.zoomIn(on: sel.bounds, pageID: sel.pageID)
    }
}

/// The comment of an object, from its mark: a comment card with what works offline
/// (one note, no thread): the text (editable), Resolve and Delete. Changes are written when it closes.
final class CommentPopover: UIViewController, UITextViewDelegate {
    private let initial: String
    private var resolved: Bool
    private let editable: Bool
    private let textView = UITextView()
    private let resolveButton = UIButton(type: .system)
    private var deleted = false
    var onDone: ((String?, Bool) -> Void)?

    init(text: String, resolved: Bool, editable: Bool) {
        initial = text
        self.resolved = resolved
        self.editable = editable
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = CGSize(width: 320, height: 190)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PopoverPage.background
        view.accessibilityIdentifier = "comment.popover"
        let title = UILabel()
        title.text = "Comment"
        title.font = .preferredFont(forTextStyle: .headline)
        resolveButton.accessibilityIdentifier = "comment.resolve"
        resolveButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            resolved.toggle()
            styleResolve()
        }, for: .primaryActionTriggered)
        styleResolve()
        let delete = UIButton(type: .system)
        delete.setImage(NibIcon.image("trash"), for: .normal)
        delete.tintColor = .systemRed
        delete.accessibilityLabel = "Delete Comment"
        delete.accessibilityIdentifier = "comment.delete"
        delete.addAction(UIAction { [weak self] _ in
            self?.deleted = true
            if let self { PopoverMotion.dismiss(self) }
        }, for: .primaryActionTriggered)
        // Standard 44 pt targets with 20 pt glyphs (212: the check and the trash were tiny).
        for b in [resolveButton, delete] {
            b.setPreferredSymbolConfiguration(UIImage.SymbolConfiguration(pointSize: 20), forImageIn: .normal)
            b.widthAnchor.constraint(equalToConstant: 44).isActive = true
            b.heightAnchor.constraint(equalToConstant: 44).isActive = true
        }
        let spacer = UIView()
        let head = UIStackView(arrangedSubviews: [title, spacer, resolveButton, delete])
        head.spacing = 2
        head.alignment = .center
        resolveButton.isHidden = !editable
        delete.isHidden = !editable
        textView.text = initial
        textView.font = .preferredFont(forTextStyle: .body)
        textView.isEditable = editable
        textView.backgroundColor = PopoverPage.cardColor
        textView.layer.cornerRadius = 8
        textView.textContainerInset = UIEdgeInsets(top: 8, left: 6, bottom: 8, right: 6)
        textView.accessibilityIdentifier = "comment.text"
        let stack = UIStackView(arrangedSubviews: [head, textView])
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -14),
        ])
    }

    private func styleResolve() {
        resolveButton.setImage(NibIcon.image(resolved ? "checkmark.circle.fill" : "checkmark.circle"), for: .normal)
        resolveButton.accessibilityLabel = resolved ? "Reopen Comment" : "Resolve Comment"
        resolveButton.accessibilityValue = resolved ? "1" : "0"
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        guard editable else { return }
        if deleted {
            onDone?(nil, false)
        } else {
            onDone?(textView.text, resolved)
        }
    }
}
