import UIKit
import NibFormat
import NibStore
import NibEditing

/// The open notebook's outline and bookmarks: the in-memory copy the sidebar and the page ribbons
/// show, saved through the session's chain of package calls (so a bookmark on a page that was just
/// added runs after the add). Not on the undo stack.
@MainActor
final class NotebookMarks {
    private weak var session: NotebookSession?
    private(set) var outline: [OutlineEntry]
    private(set) var bookmarked: Set<PageID>
    /// Page labels (import phase 4a, `page.label`), shown in place of the number in the Pages tab.
    private(set) var labels: [PageID: String]
    /// Page ids the outline and bookmarks were last checked against.
    private var knownPages: [PageID]
    /// Labels and bookmarks of pages removed in this session: Undo of Delete Page brings the page back under
    /// its own id, and the store restores both with it.
    private var removedMarks: [PageID: (label: String?, bookmarked: Bool)] = [:]
    /// Something changed: the sidebar and the ribbons redraw.
    var onChange: (() -> Void)?
    /// Show the page at this index (sidebar row tapped).
    var onShowPage: ((Int) -> Void)?
    /// Presents the title prompts.
    weak var host: UIViewController?

    init(session: NotebookSession, manifest: Manifest) {
        self.session = session
        outline = manifest.validOutline
        bookmarked = Set(manifest.bookmarkedPages.map(\.id))
        labels = Self.labels(of: manifest)
        knownPages = session.pages.map(\.id)
    }

    static func labels(of manifest: Manifest) -> [PageID: String] {
        Dictionary(manifest.pages.compactMap { p in p.label.map { (p.id, $0) } }, uniquingKeysWith: { a, _ in a })
    }

    func label(for page: PageID) -> String? { labels[page] }

    var isEditable: Bool { session?.isEditable ?? false }
    var rows: [OutlineRow] { OutlineEditing.rows(outline) }
    func isBookmarked(_ page: PageID) -> Bool { bookmarked.contains(page) }

    /// Indexes of bookmarked pages, in page order.
    var bookmarkedIndices: [Int] {
        (session?.pages ?? []).enumerated().filter { bookmarked.contains($0.element.id) }.map(\.offset)
    }

    func index(of page: PageID) -> Int? { session?.index(of: page) }

    /// The first outline title of a page, shown next to its number in the Pages tab.
    func outlineTitle(for page: PageID) -> String? { OutlineEditing.titles(for: page, in: outline).first }

    /// The page list changed: forget items and bookmarks of pages that are gone (the store drops
    /// them the same way when the page is removed).
    func pagesChanged() {
        guard let session else { return }
        let ids = session.pages.map(\.id)
        guard ids != knownPages else { return }
        let present = Set(ids)
        for id in knownPages where !present.contains(id) {
            removedMarks[id] = (labels[id], bookmarked.contains(id))
        }
        knownPages = ids
        let pruned = OutlineEntry.pruned(outline, keeping: present)
        var kept = bookmarked.intersection(present)
        var keptLabels = labels.filter { present.contains($0.key) }
        for id in ids {
            guard let marks = removedMarks.removeValue(forKey: id) else { continue }
            if let label = marks.label { keptLabels[id] = label }
            if marks.bookmarked { kept.insert(id) }
        }
        guard pruned != outline || kept != bookmarked || keptLabels != labels else { return }
        outline = pruned
        bookmarked = kept
        labels = keptLabels
        onChange?()
    }

    // MARK: Edits

    func setBookmark(_ on: Bool, for page: PageID) {
        guard isEditable, bookmarked.contains(page) != on else { return }
        if on { bookmarked.insert(page) } else { bookmarked.remove(page) }
        onChange?()
        save("save the bookmark") { try await $0.setBookmark(on, for: page) }
    }

    func toggleBookmark(_ page: PageID) { setBookmark(!isBookmarked(page), for: page) }

    /// Sets or (empty) removes a page's label.
    func setLabel(_ label: String?, for page: PageID) {
        let value = Page.normalizedLabel(label)
        guard isEditable, labels[page] != value else { return }
        labels[page] = value
        onChange?()
        save("save the page label") { try await $0.setLabel(value, for: page) }
    }

    /// Page Label... in the page menus: the label, or an empty field with the page number as placeholder.
    func promptLabel(page: PageID) {
        let number = index(of: page).map { "\($0 + 1)" } ?? ""
        prompt(title: "Page Label", message: "Shown instead of the page number. Leave it empty to show the number.",
               text: labels[page] ?? "", placeholder: number, confirm: "Save", allowsEmpty: true,
               fieldID: "pageLabel.field") { [weak self] text in
            self?.setLabel(text, for: page)
        }
    }

    func addToOutline(page: PageID, title: String) {
        commit(OutlineEditing.appending(OutlineEntry(title: title, pageId: page), to: outline))
    }

    func rename(_ id: String, to title: String) { commit(OutlineEditing.renaming(id, to: title, in: outline)) }
    func delete(_ id: String) { commit(OutlineEditing.deleting(id, in: outline)) }
    /// Select Outlines > Delete.
    func delete(ids: Set<String>) { commit(OutlineEditing.deleting(ids: ids, in: outline)) }
    func indent(_ id: String) { commit(OutlineEditing.indenting(id, in: outline)) }
    func outdent(_ id: String) { commit(OutlineEditing.outdenting(id, in: outline)) }
    func move(_ id: String, before target: String?) { commit(OutlineEditing.moving(id, before: target, in: outline)) }

    private func commit(_ new: [OutlineEntry]?) {
        guard isEditable, let new, new != outline else { return }
        outline = new
        onChange?()
        save("save the outline") { try await $0.setOutline(new) }
    }

    /// Runs the store call on the session chain. When it fails (read-only, closing), the in-memory
    /// copy goes back to what the store has, so the sidebar never shows unsaved marks as saved.
    private func save(_ what: String, _ op: @escaping @Sendable (NotebookPackage) async throws -> Void) {
        session?.enqueue(what) { [weak self] package in
            do {
                try await op(package)
            } catch {
                let manifest = await package.manifest
                await MainActor.run { self?.reset(to: manifest) }
                throw error
            }
        }
    }

    private func reset(to manifest: Manifest) {
        outline = manifest.validOutline
        bookmarked = Set(manifest.bookmarkedPages.map(\.id))
        labels = Self.labels(of: manifest)
        onChange?()
    }

    // MARK: Menus and prompts

    /// Bookmark and Add to Outline, for the page menus (sidebar chevron, context menu, More).
    func pageMenuItems(for page: PageID) -> [UIMenuElement] {
        let attrs: UIMenuElement.Attributes = isEditable ? [] : .disabled
        let on = isBookmarked(page)
        return [
            UIAction(title: on ? "Remove Bookmark" : "Bookmark Page",
                     image: NibIcon.image(on ? "bookmark.slash" : "bookmark"), attributes: attrs) { [weak self] _ in
                self?.toggleBookmark(page)
            },
            UIAction(title: "Add Page to Outline", image: NibIcon.image("list.bullet.indent"),
                     attributes: attrs) { [weak self] _ in
                self?.promptAddToOutline(page: page)
            },
        ]
    }

    /// The outline item menu: Rename... and Delete in red. Nesting comes
    /// from items of other writers and from dragging; Indent and Outdent stay as edits
    /// (`OutlineEditing`) without a menu entry.
    func itemMenu(_ id: String) -> UIMenu {
        let editable = isEditable
        let rename = UIAction(title: "Rename...", attributes: editable ? [] : .disabled) { [weak self] _ in
            self?.promptRename(id)
        }
        rename.accessibilityIdentifier = "outline.menu.rename"
        let delete = UIAction(title: "Delete", attributes: editable ? .destructive : [.destructive, .disabled]) {
            [weak self] _ in self?.delete(id)
        }
        delete.accessibilityIdentifier = "outline.menu.delete"
        return UIMenu(children: [rename, delete])
    }

    /// The Add Page to Outline alert: a title field, Cancel and Add.
    func promptAddToOutline(page: PageID) {
        // An empty field with the placeholder `Untitled`, and a plain Add button.
        prompt(title: "Add Page to Outline",
               message: "Enter a title for this outline item which will appear in the Outline tab.",
               text: "", placeholder: "Untitled", confirm: "Add", preferred: false) { [weak self] title in
            self?.addToOutline(page: page, title: title)
        }
    }

    func promptRename(_ id: String) {
        guard let entry = OutlineEditing.find(id, in: outline) else { return }
        prompt(title: "Rename Outline Item", message: nil, text: entry.title, confirm: "Rename") { [weak self] title in
            self?.rename(id, to: title)
        }
    }

    private func prompt(title: String, message: String?, text: String, placeholder: String? = nil, confirm: String,
                        preferred: Bool = true, allowsEmpty: Bool = false, fieldID: String = "outline.titleField",
                        done: @escaping (String) -> Void) {
        guard isEditable, let host, host.view.window != nil else { return }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = text
            field.placeholder = placeholder
            field.clearButtonMode = .whileEditing
            field.autocapitalizationType = .sentences
            field.accessibilityIdentifier = fieldID
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        let ok = UIAlertAction(title: confirm, style: .default) { [weak alert] _ in
            let raw = alert?.textFields?.first?.text ?? ""
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            done(trimmed.isEmpty && !allowsEmpty ? "Untitled" : trimmed)
        }
        alert.addAction(ok)
        if preferred { alert.preferredAction = ok }
        var top: UIViewController = host
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        top.present(alert, animated: true)
    }

    // MARK: Page ribbons

    /// Puts a bookmark ribbon in the top-right corner of every page on screen (it shows on the page
    /// and on its thumbnail). The ribbon is a subview of the page slot, so it scrolls and
    /// zooms with the page.
    func syncRibbons(in stack: PageStackView) {
        let editable = isEditable
        for (id, slot) in stack.live {
            let ribbon = slot.subviews.lazy.compactMap { $0 as? BookmarkRibbonButton }.first ?? {
                let b = BookmarkRibbonButton(style: .page)
                b.autoresizingMask = [.flexibleLeftMargin, .flexibleBottomMargin]
                slot.addSubview(b)
                return b
            }()
            ribbon.onToggle = { [weak self] page in self?.toggleBookmark(page) }
            ribbon.pageID = id
            ribbon.isOn = isBookmarked(id)
            ribbon.isEnabled = editable
            ribbon.accessibilityIdentifier = "page.bookmark.\(slot.index)"
            // The fold's cut shows the canvas behind the page (the stack's colour, set from the window's style).
            ribbon.canvasColor = stack.backgroundColor
            let size = BookmarkRibbonButton.pageSize
            let frame = CGRect(x: slot.bounds.width - size.width - BookmarkRibbonButton.pageTrailingInset, y: 0,
                               width: size.width, height: size.height)
            if ribbon.frame != frame { ribbon.frame = frame }
            // Objects added later (text boxes, images) must not cover it.
            if slot.subviews.last !== ribbon { slot.bringSubviewToFront(ribbon) }
        }
    }
}

/// A bookmark ribbon: an outline when off, filled red when on. The page style draws Nib's violet
/// corner fold instead, in the same button frame, so the tap target and behaviour stay.
final class BookmarkRibbonButton: UIButton {
    enum Style { case page, thumbnail }
    static let pageSize = CGSize(width: 40, height: 48)
    /// The page button's gap to the page's right edge (the fold reaches past it into the corner).
    static let pageTrailingInset: CGFloat = 10
    static let red = UIColor(red: 0xE5 / 255, green: 0x3E / 255, blue: 0x3E / 255, alpha: 1)

    var pageID: PageID?
    var onToggle: ((PageID) -> Void)?
    var isOn = false { didSet { if isOn != oldValue { refresh() } } }
    private let style: Style
    /// The page style's corner fold.
    private let fold = PageCornerFold()
    /// The canvas colour behind the page (page style): the fold's cut is painted in it.
    var canvasColor: UIColor? {
        get { fold.canvasColor }
        set { fold.canvasColor = newValue }
    }
    /// A pointer or Apple Pencil hovers over the corner (page style).
    private var isPointerOver = false { didSet { if isPointerOver != oldValue { refresh() } } }

    init(style: Style) {
        self.style = style
        super.init(frame: .zero)
        var config = UIButton.Configuration.plain()
        config.contentInsets = .zero
        configuration = config
        addAction(UIAction { [weak self] _ in
            guard let self, let id = pageID else { return }
            onToggle?(id)
        }, for: .primaryActionTriggered)
        if style == .page {
            // Nothing is drawn in the corner of a page that is not
            // bookmarked. The outline shows only under a hovering pointer or Pencil; the corner can
            // still be tapped, and the More panel's bookmark button works as before.
            addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
            // The fold sits in the page's top-right corner, past the button's right edge by the inset.
            fold.isUserInteractionEnabled = false
            fold.frame = CGRect(x: Self.pageSize.width + Self.pageTrailingInset - PageCornerFold.side, y: 0,
                                width: PageCornerFold.side, height: PageCornerFold.side)
            addSubview(fold)
        }
        refresh()
    }

    @objc private func hover(_ g: UIHoverGestureRecognizer) {
        isPointerOver = g.state == .began || g.state == .changed
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func refresh() {
        var config = configuration ?? .plain()
        if style == .thumbnail {
            // A ribbon in a 13.5 by 16.5 pt box, flush with the top of the thumbnail.
            config.image = Self.thumbnailRibbon(filled: isOn)
            config.contentInsets = .zero
            contentHorizontalAlignment = .right
            contentVerticalAlignment = .top
        } else {
            config.image = nil
            fold.state = isOn ? .on : isPointerOver ? .hover : .off
        }
        // Grey on the paper when off, a faint outline.
        config.baseForegroundColor = isOn ? Self.red : UIColor(white: 0.45, alpha: 0.8)
        configuration = config
        accessibilityLabel = isOn ? "Remove Bookmark" : "Bookmark Page"
        accessibilityValue = isOn ? "bookmarked" : nil
    }

    /// The thumbnail ribbon: Nib's bookmark icon (line, or solid when bookmarked) cut to the 13.5 by
    /// 16.5 pt box the drawn ribbon had, its top flush with the box's top.
    static func thumbnailRibbon(filled: Bool) -> UIImage {
        let size = CGSize(width: 13.5, height: 16.5)
        // Design/Icons bookmark: the contour spans y 2.375 to 21.625 and is centred on x 12 of the
        // 24 unit canvas, so 19.25 units fill the box's height.
        let unit = size.height / 19.25
        let side = 24 * unit
        let glyph = NibIcon.glyph("bookmark", pointSize: side / 1.26, selected: filled)
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            glyph?.draw(in: CGRect(x: size.width / 2 - 12 * unit, y: -2.375 * unit, width: side, height: side))
        }
        return image.withRenderingMode(.alwaysTemplate)
    }
}

/// The bookmark on a page: the page's top-right corner folded down, the flap in the violet accent
/// (36 pt, corner cut to the canvas, a shadow edge under the flap and a faint crease). The cut is painted in
/// the canvas colour inside the page only, so the page's own shadow stays continuous along its edges.
final class PageCornerFold: UIView {
    enum State { case off, hover, on }
    static let side: CGFloat = 36

    var state: State = .off { didSet { if state != oldValue { restyle() } } }
    /// The canvas behind the page. The page views force their own trait styles, so the fold cannot resolve the
    /// surround from its own traits; the stack hands it the colour it draws.
    var canvasColor: UIColor? { didSet { if canvasColor != oldValue { restyle() } } }

    private let cut = CAShapeLayer()
    private let flapShadow = CAShapeLayer()
    private let flap = CAShapeLayer()
    private let crease = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = false
        backgroundColor = .clear
        for l in [cut, flapShadow, flap, crease] { layer.addSublayer(l) }
        crease.lineWidth = 1
        crease.fillColor = nil
        restyle()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let f = Self.side
        // The cut: the triangle above the fold line, inside the page (a review found a cut reaching past the edge
        // notched the page shadow in light mode).
        // It overdraws the page's top and right edges by half a point (one device pixel), else the paper's
        // anti-aliased last pixel showed as a hairline around the cut in dark mode.
        let e: CGFloat = 0.5
        let cutPath = UIBezierPath()
        cutPath.move(to: .zero)
        cutPath.addLine(to: CGPoint(x: 0, y: -e))
        cutPath.addLine(to: CGPoint(x: f + e, y: -e))
        cutPath.addLine(to: CGPoint(x: f + e, y: f))
        cutPath.addLine(to: CGPoint(x: f, y: f))
        cutPath.close()
        // The flap: right angle at the bottom left, its diagonal the fold line.
        let flapPath = UIBezierPath()
        flapPath.move(to: .zero)
        flapPath.addLine(to: CGPoint(x: 0, y: f))
        flapPath.addLine(to: CGPoint(x: f, y: f))
        flapPath.close()
        let creasePath = UIBezierPath()
        creasePath.move(to: .zero)
        creasePath.addLine(to: CGPoint(x: f, y: f))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cut.path = cutPath.cgPath
        flapShadow.path = flapPath.cgPath
        flapShadow.setAffineTransform(CGAffineTransform(translationX: -1.5, y: 2))
        flap.path = flapPath.cgPath
        crease.path = creasePath.cgPath
        CATransaction.commit()
    }

    private func restyle() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cut.fillColor = (canvasColor ?? EditorPalette.surround).cgColor
        flapShadow.fillColor = UIColor(white: 0, alpha: 0.12).cgColor
        switch state {
        case .on:
            flap.fillColor = NibPalette.accent.cgColor
            flap.strokeColor = nil
            crease.strokeColor = UIColor(white: 0, alpha: 0.18).cgColor
        case .hover, .off:
            // Not bookmarked: a paper flap with a grey edge, shown only under a hovering pointer or Pencil.
            flap.fillColor = UIColor.white.cgColor
            flap.strokeColor = UIColor(red: 0x8A / 255, green: 0x8A / 255, blue: 0x8E / 255, alpha: 1).cgColor
            flap.lineWidth = 1.2
            crease.strokeColor = nil
        }
        alpha = state == .on ? 1 : state == .hover ? 0.6 : 0
        CATransaction.commit()
    }
}
