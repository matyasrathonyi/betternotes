import UIKit
import NibFormat
import NibStore
import NibEditing
import NibRender
import NibShapes
import NibInk
import UniformTypeIdentifiers

extension EditorViewController {
    // MARK: Pages

    var pages: [EditorPage] { session?.pages ?? [] }

    func pageWillAppear(_ index: Int) {
        session?.ensureLoaded(index)
    }

    var currentPageIndex: Int { stack.currentIndex }
    var canEditPages: Bool { session?.isEditable ?? false }
    var assetRoot: URL? { stack.assetRoot }

    /// Adds a page next to `anchor` (the current page when nil) with that page's paper, or with
    /// `style` in that page's paper colour, then shows it. `tapped`: when the tap that asked for it went down (the
    /// Add Page panel's template card), for the field event; nil: now.
    func addPage(_ placement: PagePlacement, style: PaperCatalog.Style?, anchor: Int? = nil,
                 tapped: CFTimeInterval? = nil) {
        guard let session, session.isEditable else { return }
        let a = anchor ?? stack.currentIndex
        let reference = session.pages.indices.contains(a) ? session.pages[a] : session.pages.last
        // Next to an imported PDF page, a new page gets the notebook's default paper.
        // Next to the cover page too (a new page is paper, not a second cover).
        var paper = reference.map { $0.paper.kind == .pdf || $0.paper.isCover ? session.defaultPaper : $0.paper }
            ?? session.defaultPaper
        let size = reference?.size ?? .letter
        if let style { paper = Self.paper(style, keepingColorsOf: paper) }
        let index = PagePlanning.insertionIndex(placement, anchor: a, count: session.pages.count)
        // Field log (add page): from the tap going down to the new page at rest on screen (`landed`) with
        // its final paper, an ink layer and a canvas that takes the pen. `action`: the tap's action ran (its lift);
        // `added`: the page is in the model and the stack's layout; `shown`: the move to it started.
        FieldPerf.begin("create", kind: style == nil ? "page" : "pageStyle", ends: Self.addPageEnds, target: index,
                        start: tapped ?? CACurrentMediaTime())
        FieldPerf.mark("action")
        guard let i = session.addPage(at: index, paper: paper, size: size) else { return }
        FieldPerf.mark("added")
        show(page: i, animated: true, landing: Self.addPageLanding)
        FieldPerf.mark("shown")
    }

    /// The end marks of adding a page (`addPage`, a template from the sheet).
    static let addPageEnds = ["landed", "paper", "ink", "drawable"]

    /// How long the column moves to a page just added (`NibMotion.addPageLand`; DEBUG `-NibAddPageOld`: the
    /// earlier landing, `NibMotion.pageLand`).
    static var addPageLanding: TimeInterval {
        #if DEBUG
        if AddPageTiming.oldLogic { return NibMotion.pageLand }
        #endif
        return NibMotion.addPageLand
    }

    /// `animated` lands on the page on the landing curve (Add Page, Pull to
    /// Add Page); jumps stay instant (Go to Page, delete, undo). `landing`: that move's length.
    func show(page index: Int, animated: Bool = false, landing: TimeInterval = NibMotion.pageLand) {
        FieldPerf.pageShown(index, kind: animated ? "land" : "jump")
        view.layoutIfNeeded()
        // The page is at rest where it goes: at once for a jump, at the end of a landing.
        stack.scrollTo(page: index, animated: animated, duration: landing) { FieldPerf.markCreate("landed") }
        // The hidden sidebar reloads when it is shown (`setSidebar`).
        if isSidebarShown {
            sidebar.reload()
            sidebar.scrollToCurrent(animated: true)
        }
        refresh()
    }

    func duplicatePage(_ index: Int) {
        guard let session else { return }
        Task {
            if let i = await session.duplicatePage(index) { show(page: i) }
        }
    }

    /// Move Page to Trash. The page's ink and objects go to the package's `removed/` folder and Undo
    /// brings it back. Kept behind a confirmation until a page Trash can recover it later.
    func confirmMoveToTrash(_ index: Int) {
        guard let session, PagePlanning.canRemove(count: session.pages.count) else { return }
        let alert = UIAlertController(title: "Move Page \(index + 1) to Trash?",
                                      message: "You can bring it back with Undo.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Move to Trash", style: .destructive) { [weak self] _ in
            self?.deletePage(index)
        })
        presentOnTop(alert)
    }

    private func deletePage(_ index: Int) {
        guard let session else { return }
        let countBefore = session.pages.count
        let current = stack.currentIndex
        Task {
            await session.deletePage(index)
            guard session.pages.count < countBefore else { return }
            show(page: PagePlanning.currentAfterRemoving(index, current: current, countBefore: countBefore))
        }
    }

    // MARK: Page actions (Clear Page API for the eraser, copy, rotate, go to)

    /// Clear Page on page `index` (the current page when nil): every stroke, text box and image goes,
    /// in one undo step. The eraser's `Clear Page` calls this.
    func clearPage(_ index: Int? = nil) {
        guard let session else { return }
        let i = index ?? min(stack.currentIndex, max(session.pages.count - 1, 0))
        objects.clearSelection()
        Task {
            await session.clearPage(i)
            refresh()
        }
    }

    func copyPage(_ index: Int) {
        guard let session else { return }
        Task {
            if let copied = await session.copyPage(index) { PageClipboard.pages = [copied] }
        }
    }

    /// Paste Page: the copied page goes after `index`.
    func pastePage(after index: Int) {
        guard let session, !PageClipboard.pages.isEmpty else { return }
        let copied = PageClipboard.pages
        Task {
            if let i = await session.pastePages(copied, at: index + 1) { show(page: i) }
        }
    }

    func rotatePage(_ index: Int, turns: Int) {
        guard let session else { return }
        objects.clearSelection()
        Task {
            if await session.rotatePage(index, turns: turns) { show(page: index) }
        }
    }

    /// Go to Page: a page number typed by the user (1 based); out of range numbers are clamped.
    func goToPage(_ text: String) {
        let count = pages.count
        guard count > 0, let n = Int(text.trimmingCharacters(in: .whitespaces)) else { return }
        show(page: min(max(n, 1), count) - 1)
    }

    #if DEBUG
    /// The old Go to Page alert (DEBUG `-NibSystemMoreMenu`; the More panel has an inline field).
    func promptGoToPage() {
        let count = pages.count
        let alert = UIAlertController(title: "Go to Page", message: nil, preferredStyle: .alert)
        alert.addTextField { f in
            f.placeholder = "(1 – \(count))"
            f.keyboardType = .numberPad
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Go", style: .default) { [weak self, weak alert] _ in
            self?.goToPage(alert?.textFields?.first?.text ?? "")
        })
        presentOnTop(alert)
    }
    #endif

    // MARK: Page menus

    /// The page options for the sidebar chevron and the thumbnail's context menu,
    /// one flat list in this order: Add Page Before, Add Page After, Copy, (Paste with a copied page),
    /// Duplicate, Rotate, Move to..., Add Page to Outline, Export, Open in New Window, then Clear Page
    /// and Move to Trash in red.
    func pageOptionItems(_ index: Int, includeAdd: Bool) -> [PageOption] {
        guard let session, session.pages.indices.contains(index) else { return [] }
        let editable = session.isEditable
        func action(_ title: String, _ symbol: String, _ id: String, enabled: Bool = true, destructive: Bool = false,
                    _ run: @escaping (EditorViewController) -> Void) -> PageOption {
            PageOption(title: title, symbol: symbol, id: id, isEnabled: enabled, isDestructive: destructive) { [weak self] in
                if let self { run(self) }
            }
        }
        let id = session.pages[index].id
        var items: [PageOption] = []
        if includeAdd {
            items.append(action("Add Page Before", "arrow.up.doc", "addBefore", enabled: editable) { $0.showAddPagePanel(.before, nextTo: index) })
            items.append(action("Add Page After", "addPage", "addAfter", enabled: editable) { $0.showAddPagePanel(.after, nextTo: index) })
        }
        items.append(action("Copy", "doc.on.doc", "copy") { $0.copyPage(index) })
        if !PageClipboard.pages.isEmpty {
            items.append(action("Paste", "doc.on.clipboard", "paste", enabled: editable) { $0.pastePage(after: index) })
        }
        items.append(action("Duplicate", "duplicate", "duplicate", enabled: editable) { $0.duplicatePage(index) })
        // The page menu rotates 90 degrees clockwise at once; the More
        // panel's Rotate Page has the three choices.
        items.append(action("Rotate", "rotate.left", "rotate", enabled: editable) { $0.rotatePage(index, turns: 1) })
        let canMove = editable && libraryStore != nil && session.pages.count > 1
        items.append(action("Move to...", "move", "moveTo", enabled: canMove) {
            $0.showMoveSheet(pages: [index])
        })
        // Pointer first (the Mac): the sidebar's drag, as menu items, so a page moves without dragging.
        if InputStyleMode.isPointerFirst {
            items.append(action("Move Up", "arrow.up", "moveUp", enabled: editable && index > 0) {
                $0.sidebarMove(page: index, to: index - 1)
            })
            items.append(action("Move Down", "arrow.down", "moveDown", enabled: editable && index < session.pages.count - 1) {
                $0.sidebarMove(page: index, to: index + 1)
            })
        }
        items.append(action("Add Page to Outline", "list.bullet.indent", "addToOutline", enabled: marks?.isEditable ?? false) {
            $0.marks?.promptAddToOutline(page: id)
        })
        // Import phase 4a: the page's label (imported page labels, PDF page labels).
        items.append(action("Page Label...", "tag", "label", enabled: marks?.isEditable ?? false) {
            $0.marks?.promptLabel(page: id)
        })
        items.append(action("Export", "square.and.arrow.up", "export") {
            $0.showExportSheet(.page(index), from: nil, title: "Export Selected Page", formats: [.pdf, .image, .nib])
        })
        items.append(action("Open in New Window", "macwindow.badge.plus", "newWindow",
                            enabled: WindowOpener.supportsMultipleWindows && !isClosing) { $0.openPageInNewWindow(index) })
        items.append(action("Clear Page", "xmark.rectangle.portrait", "clear", enabled: editable, destructive: true) {
            $0.clearPage(index)
        })
        let canDelete = editable && PagePlanning.canRemove(count: session.pages.count)
        items.append(action("Move to Trash", "trash", "trash", enabled: canDelete, destructive: true) {
            $0.confirmMoveToTrash(index)
        })
        return items
    }

    /// One page option, shown as a menu action (long press, Catalyst) or a panel row (the chevron card).
    struct PageOption {
        var title: String
        var symbol: String
        var id: String
        var isEnabled = true
        var isDestructive = false
        var run: () -> Void
    }

    func pageActions(_ index: Int, includeAdd: Bool) -> [UIMenuElement] {
        pageOptionItems(index, includeAdd: includeAdd).map { o in
            var a: UIMenuElement.Attributes = o.isEnabled ? [] : .disabled
            if o.isDestructive { a.insert(.destructive) }
            let item = UIAction(title: o.title, image: NibIcon.image(o.symbol), attributes: a) { _ in o.run() }
            item.accessibilityIdentifier = "pageMenu.\(o.id)"
            return item
        }
    }

    /// The sidebar row's `...` opens the page options card (popover
    /// 294 x 583 pt with a left arrow at the button, no title, rows 50 pt from 16 pt under its top, icons 25 pt, red Clear Page and Move to Trash), not a compact system menu.
    func pageOptionsPanelPage(_ index: Int) -> PanelPage {
        let rows = pageOptionItems(index, includeAdd: true).map { o in
            PanelRow(id: "pageMenu.\(o.id)", title: o.title, image: NibIcon.image(o.symbol),
                     isDestructive: o.isDestructive, isEnabled: o.isEnabled, action: o.run,
                     accessibilityID: "pageMenu.\(o.id)")
        }
        var page = PanelPage(title: "", sections: [PanelSection(rows: rows)], size: Self.pageOptionsSize, fitsContent: true)
        page.hidesBar = true
        // Measured at 2x: rows card 18.5 pt under the popover's top and 19 over its bottom.
        page.topGap = 15
        page.bottomGap = 19
        return page
    }

    /// 294 pt wide with its 13 pt arrow, 583 tall for the eleven rows.
    static let pageOptionsSize = CGSize(width: 281, height: 640)

    func sidebarShowPageOptions(_ index: Int, from source: UIView) {
        guard !isClosing, session?.pages.indices.contains(index) == true else { return }
        let nav = PanelController.present(pageOptionsPanelPage(index), from: source, in: self, arrow: .left)
        // The arrow points at the right end of the row's `...` glyph, centred in its button.
        nav.popoverPresentationController?.sourceRect = CGRect(x: source.bounds.midX - 10, y: source.bounds.minY,
                                                               width: 20, height: source.bounds.height)
    }

    /// Long press (or a secondary click) on Add Page: the Add Page panel as a native menu.
    func addPageMenus(anchor: Int?) -> [UIMenuElement] {
        guard let session, session.isEditable else { return [] }
        let a = anchor ?? stack.currentIndex
        return PagePlacement.allCases.map { placement in
            var children: [UIMenuElement] = [UIAction(title: "Current Template", image: NibIcon.image("template")) {
                [weak self] _ in self?.addPage(placement, style: nil, anchor: a)
            }]
            children.append(UIMenu(options: .displayInline, children: PaperCatalog.styles.map { style in
                UIAction(title: style.name, image: Self.templateIcon(style)) { [weak self] _ in
                    self?.addPage(placement, style: style, anchor: a)
                }
            }))
            return UIMenu(title: "Add Page \(placement.menuTitle)", children: children)
        } + [UIAction(title: "Import", image: NibIcon.image("square.and.arrow.down")) { [weak self] _ in
            self?.pickPDF(placement: .after, anchor: a)
        }]
    }

    // MARK: Import (PDF into this notebook)

    /// Import from the Add Page panel: the PDF's pages go before or after `anchor`, or at the end.
    func pickPDF(placement: PagePlacement, anchor: Int) {
        pdfInsertAnchor = PagePlanning.insertionIndex(placement, anchor: anchor, count: pages.count)
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.pdf], asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        presentOnTop(picker)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        let index = pdfInsertAnchor
        Task {
            let data = await Task.detached { () -> Data? in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                return try? Data(contentsOf: url)
            }.value
            guard let data else { return showError("Betternotes could not read that PDF.") }
            insertPDFFile(data, name: url.deletingPathExtension().lastPathComponent, at: index)
        }
    }

    /// A PDF file's pages into this notebook at `index` (the picker above, a PDF dropped from Finder): its password
    /// first when it has one.
    func insertPDFFile(_ data: Data, name: String, at index: Int?) {
        if PDFInspector.needsPassword(data) {
            askPDFPassword(data, name: name, at: index, wrong: false)
        } else {
            Task { await insertPDF(data, name: name, at: index) }
        }
    }

    func insertPDF(_ data: Data, name: String, at index: Int?) async {
        guard let session else { return }
        spinner.startAnimating()
        defer { spinner.stopAnimating() }
        if let i = await session.insertPDF(data, at: index, name: name) { show(page: i) }
    }

    /// A password-protected PDF asks for its password once; the notebook keeps a copy
    /// without the password, so it never asks again.
    private func askPDFPassword(_ data: Data, name: String, at index: Int?, wrong: Bool) {
        let alert = UIAlertController(
            title: wrong ? "Wrong Password" : "Password Required",
            message: "“\(name)” is protected with a password. Enter it to import the PDF.", preferredStyle: .alert)
        alert.addTextField { f in
            f.placeholder = "Password"
            f.isSecureTextEntry = true
            f.textContentType = .password
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Import", style: .default) { [weak self, weak alert] _ in
            let password = alert?.textFields?.first?.text ?? ""
            Task { [weak self] in
                let copy = await Task.detached { try? PDFInspector.unlockedCopy(of: data, password: password, name: name) }.value
                guard let self else { return }
                if let copy {
                    await insertPDF(copy, name: name, at: index)
                } else {
                    askPDFPassword(data, name: name, at: index, wrong: true)
                }
            }
        })
        presentOnTop(alert)
    }

    /// Change Template: built-in styles in the page's colour, and the paper colours in its style.
    func templateMenu(forPage index: Int) -> UIMenu {
        let title = "Change Template"
        let image = NibIcon.image("template")
        guard let session, session.pages.indices.contains(index) else { return UIMenu(title: title, image: image) }
        let paper = session.pages[index].paper
        let color = Self.paperColor(of: paper)
        let current = Self.style(of: paper)
        let styles = PaperCatalog.styles.map { style in
            UIAction(title: style.name, image: Self.templateIcon(style), state: style == current ? .on : .off) {
                [weak self] _ in
                self?.session?.setPaper(Self.paper(style, keepingColorsOf: paper), forPage: index)
            }
        }
        let colors = PaperCatalog.colors.map { c in
            UIAction(title: c.name, image: Self.swatch(c.paper),
                     state: c == color && paper.rgba == c.paper ? .on : .off) { [weak self] _ in
                self?.session?.setPaper(PaperCatalog.paper(current ?? PaperCatalog.blank, color: c), forPage: index)
            }
        }
        return UIMenu(title: title, image: image, children: [
            UIMenu(title: "Template", options: .displayInline, children: styles),
            UIMenu(title: "Paper Colour", options: .displayInline, children: colors),
        ])
    }

    /// `style` in the colours of `current`: a catalog colour maps to its own line colour, any other
    /// colour (a custom or older paper) is kept as it is, so a template change never recolours a page.
    static func paper(_ style: PaperCatalog.Style, keepingColorsOf current: Paper) -> Paper {
        var paper = PaperCatalog.paper(style, color: paperColor(of: current))
        let isCatalogColor = PaperCatalog.colors.contains { $0.paper == current.rgba }
        if !isCatalogColor, current.kind != .pdf, let rgba = current.rgba {
            paper.rgba = rgba
            if style.template != .blank, let line = current.lineRGBA { paper.lineRGBA = line }
        }
        return paper
    }

    static func paperColor(of paper: Paper) -> PaperCatalog.PaperColor {
        PaperCatalog.colors.first { $0.paper == paper.rgba } ?? PaperCatalog.white
    }

    static func style(of paper: Paper) -> PaperCatalog.Style? {
        if paper.kind == .blank || paper.template == .blank { return PaperCatalog.blank }
        guard paper.kind == .template else { return nil }
        return PaperCatalog.styles.first { $0.template == paper.template && $0.spacing == paper.spacing }
            ?? PaperCatalog.styles.first { $0.template == paper.template }
    }

    static func templateIcon(_ style: PaperCatalog.Style) -> UIImage? {
        let symbol = switch style.template {
        case .lined: "template"
        case .grid: "template.grid"
        case .dotted: "template.dotted"
        case .cornell: "template.cornell"
        default: "page"
        }
        return NibIcon.image(symbol)
    }

    static func swatch(_ rgba: RGBA) -> UIImage {
        let size = CGSize(width: 18, height: 18)
        return UIGraphicsImageRenderer(size: size).image { _ in
            let r = CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1)
            rgba.uiColor.setFill()
            UIColor.gray.setStroke()
            let path = UIBezierPath(ovalIn: r)
            path.fill()
            path.lineWidth = 0.5
            path.stroke()
        }.withRenderingMode(.alwaysOriginal)
    }

    // MARK: Sidebar

    func toggleSidebar() {
        // The search panel covers the column: the sidebar button brings the pages back.
        if let search = installedSearch, search.isPanelShown { return search.yieldColumn() }
        setSidebar(shown: !isSidebarShown)
        if InkInputMode.policy.isReader { Self.readerColumnShown = isSidebarShown }
    }

    /// The Mac's reader (`InkInputPolicy.isReader`): notebooks open with the pages column shown, until it is closed;
    /// then they open without it until it is shown again (for this run of the app).
    static var readerColumnShown = true

    /// A notebook just opened in the Mac's reader: the pages column is there from the first frame, no slide.
    func showReaderColumnAtOpen() {
        guard InkInputMode.policy.isReader, Self.readerColumnShown, !isSidebarShown, !PhoneLayout.isOn,
              topBar.sidebarButton.isEnabled else { return }
        isSidebarShown = true
        topBar.sidebarButton.isSelected = true
        sidebar.isHidden = false
        sidebar.reload()
        applySidebarLayout(animated: false)
        sidebar.scrollToCurrent(animated: false)
    }

    /// The Mac's reader turns pages with the keys a reader expects (PROPOSAL Mac row 6): Right Arrow and Space go to
    /// the next page, Left Arrow and Shift-Space to the previous one. Not while text is edited anywhere in the window
    /// (a text box, a sticky note, a shape's text, the search field: the press reaches the editor before the text view
    /// moves its caret, so the editor has to leave it alone) or a selection is held (the arrows move it).
    func readerPageKey(_ key: UIKey) -> EditorShortcut.Action? {
        guard InkInputMode.policy.isReader, key.modifierFlags.intersection([.command, .control, .alternate]).isEmpty,
              !isClosing, session != nil, pageFeatures.pageGrid == nil, !objects.hasSelection, objects.mode != .text, objects.editing == nil,
              let window = view.window, !Self.editsText(in: window) else { return nil }
        let shift = key.modifierFlags.contains(.shift)
        switch key.keyCode {
        case .keyboardRightArrow where !shift: return .nextPage
        case .keyboardLeftArrow where !shift: return .previousPage
        case .keyboardSpacebar: return shift ? .previousPage : .nextPage
        default: return nil
        }
    }

    /// A text field or text view in `view` holds the keyboard.
    private static func editsText(in view: UIView) -> Bool {
        if view.isFirstResponder, view is UITextInput { return true }
        return view.subviews.contains { editsText(in: $0) }
    }

    func setSidebar(shown: Bool) {
        guard shown != isSidebarShown else { return }
        isSidebarShown = shown
        topBar.sidebarButton.isSelected = shown
        if shown {
            sidebar.isHidden = false
            sidebar.reload()
        }
        view.layoutIfNeeded()
        // Two layers. The layout jumps to its end
        // at once (the page column re-fits once, no per-frame relayout) and transforms carry the
        // views from where they were: the page on a quick ease-out (`sidebarPage`), the panel and
        // the undo capsule on its edge on a slower S-curve (`sidebarPanel`). The page leads.
        // The sub-bar and page pill follow the page; one that is mid-animation of its own (a docked or
        // moving sub-bar) is left alone.
        let followers: [UIView] = [options, pagePill].filter { $0.transform.isIdentity }
        let old = (sidebar: sidebar.frame, page: currentPageFrameInView(), capsule: undoCapsule.frame,
                   followers: followers.map(\.frame))
        applySidebarLayout(animated: false)
        let new = (sidebar: sidebar.frame, page: currentPageFrameInView(), capsule: undoCapsule.frame,
                   followers: followers.map(\.frame))
        stack.transform = Self.transform(mapping: new.page, onto: old.page, viewCenter: stack.center)
        for (v, (o, n)) in zip(followers, zip(old.followers, new.followers)) {
            v.transform = CGAffineTransform(translationX: o.midX - n.midX, y: o.midY - n.midY)
        }
        sidebar.transform = CGAffineTransform(translationX: old.sidebar.minX - new.sidebar.minX, y: 0)
        undoCapsule.transform = CGAffineTransform(translationX: old.capsule.minX - new.capsule.minX, y: 0)
        // Closing: the panel's content blanks to a flat block at once, then the block slides out.
        var blank: UIView?
        if !shown {
            let b = UIView(frame: sidebar.bounds)
            b.backgroundColor = EditorPalette.sidebarAdaptive
            b.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            sidebar.addSubview(b)
            blank = b
        }
        NibMotion.animate(NibMotion.sidebarPage, curve: NibMotion.pageShift) { [self] in
            stack.transform = .identity
            followers.forEach { $0.transform = .identity }
        }
        NibMotion.animate(NibMotion.sidebarPanel, curve: NibMotion.panelSlide) { [self] in
            sidebar.transform = .identity
            undoCapsule.transform = .identity
        } completion: { [weak self] _ in
            guard let self else { return }
            blank?.removeFromSuperview()
            if !isSidebarShown { sidebar.isHidden = true }
            if shown { sidebar.scrollToCurrent(animated: false) }
            refresh()
            audio.refresh()
        }
    }

    /// The current page's frame in the editor view (the stack's frame when no page is live).
    private func currentPageFrameInView() -> CGRect {
        guard let session, session.pages.indices.contains(stack.currentIndex),
              let slot = stack.slot(for: session.pages[stack.currentIndex].id) else { return stack.frame }
        return slot.convert(slot.bounds, to: view)
    }

    /// The transform (about `viewCenter`) that draws `new` where `old` was.
    private static func transform(mapping new: CGRect, onto old: CGRect, viewCenter c: CGPoint) -> CGAffineTransform {
        guard new.width > 0 else { return .identity }
        let k = old.width / new.width
        let tx = old.midX - c.x - k * (new.midX - c.x)
        let ty = old.midY - c.y - k * (new.midY - c.y)
        return CGAffineTransform(a: k, b: 0, c: 0, d: k, tx: tx, ty: ty)
    }

    func thumbnailRevision(of page: PageID) -> UInt64 { session?.revision(of: page) ?? 0 }

    func sidebarNeedsPage(_ index: Int) { session?.ensureLoaded(index) }

    func sidebarSelect(page index: Int) {
        FieldPerf.pageShown(index, kind: "sidebar")
        stack.scrollTo(page: index, animated: false)
        sidebar.updateCurrent()
        refresh()
        // iPhone: the list covers the page, so picking a page (or an outline entry) closes it, as Files does.
        if PhoneLayout.isOn { setSidebar(shown: false) }
    }

    func sidebarMove(page from: Int, to: Int) {
        session?.movePage(from: from, to: to)
    }

    func sidebarAddPageAtEnd() {
        addPage(.end, style: nil, anchor: (session?.pages.count ?? 1) - 1)
    }

    func sidebarMenu(forPage index: Int) -> UIMenu {
        UIMenu(children: pageActions(index, includeAdd: true))
    }

    func sidebarClose() {
        setSidebar(shown: false)
        if InkInputMode.policy.isReader { Self.readerColumnShown = false }
    }

    // MARK: Select Pages actions

    /// Copy: the selected pages go on the page clipboard in page order (Paste puts them all back).
    func sidebarCopy(pages indices: [Int]) {
        guard let session else { return }
        Task {
            var copied: [CopiedPage] = []
            for i in indices { if let c = await session.copyPage(i) { copied.append(c) } }
            if !copied.isEmpty { PageClipboard.pages = copied }
        }
    }

    /// Rotate: each selected page turns 90 degrees clockwise, as the page menu's Rotate does.
    func sidebarRotate(pages indices: [Int]) {
        guard let session, session.isEditable else { return }
        let ids = indices.compactMap { session.pages.indices.contains($0) ? session.pages[$0].id : nil }
        objects.clearSelection()
        Task {
            for id in ids {
                if let i = session.index(of: id) { _ = await session.rotatePage(i, turns: 1) }
            }
            sidebar.reload()
            refresh()
        }
    }

    func sidebarExport(pages indices: [Int]) {
        let title = indices.count == 1 ? "Export Selected Page" : "Export Selected Pages"
        showExportSheet(indices.count == 1 ? .page(indices[0]) : .pages(indices), from: nil, title: title, formats: [.pdf, .image, .nib])
    }

    /// More > Move to Trash: every selected page, after one confirmation. At least one page stays.
    func sidebarMoveToTrash(pages indices: [Int]) {
        guard let session, session.isEditable, !indices.isEmpty, indices.count < session.pages.count else { return }
        let ids = indices.map { session.pages[$0].id }
        let title = ids.count == 1 ? "Move Page \(indices[0] + 1) to Trash?" : "Move \(ids.count) Pages to Trash?"
        let alert = UIAlertController(title: title, message: "You can bring them back with Undo.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Move to Trash", style: .destructive) { [weak self] _ in
            guard let self else { return }
            Task {
                for id in ids {
                    if let i = session.index(of: id) { await session.deletePage(i) }
                }
                self.show(page: min(self.stack.currentIndex, max(session.pages.count - 1, 0)))
            }
        })
        presentOnTop(alert)
    }

    /// Select Pages > More > Move: the Select a Location sheet for the selection.
    func sidebarMoveTo(pages indices: [Int]) { showMoveSheet(pages: indices) }

    /// Select Pages > More > Convert to Whiteboard: a new whiteboard next to the
    /// notebook with the selected pages side by side; the notebook does not change.
    func sidebarConvertToWhiteboard(pages indices: [Int]) {
        guard let session, let tabs = host as? EditorTabsController, let tab = tabs.seam.tabs.tab(tabID) else { return }
        let ids = Set(indices.compactMap { session.pages.indices.contains($0) ? session.pages[$0].id : nil })
        guard !ids.isEmpty else { return }
        session.flushBlocking(timeout: 2)
        let store = tabs.store
        spinner.startAnimating()
        Task {
            defer { spinner.stopAnimating() }
            do {
                let url = try await WhiteboardConvert.convert(url: store.url(of: tab), title: tab.title, store: store, only: ids)
                await store.reload()
                sidebar.setSelecting(false)
                topBar.saveBadge.show(notice: "Converted to Whiteboard",
                                      detail: "\u{201C}\(url.deletingPathExtension().lastPathComponent)\u{201D} is in the library next to this notebook.")
            } catch {
                showError("The pages could not be converted: \(error.localizedDescription)")
            }
        }
    }

    /// Record on the Audio tab before audio recording exists.
    func sidebarAudioUnavailable() {
        showError("Audio recording is not available in this version of Betternotes yet.")
    }

    /// Ink changed while drawing: refresh those thumbnails a moment after the pen stops.
    func scheduleThumbnailRefresh(_ id: PageID) {
        guard isSidebarShown else { return }
        pendingThumbnails.insert(id)
        thumbnailTask?.cancel()
        thumbnailTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, !Task.isCancelled, let session else { return }
            for id in pendingThumbnails {
                if let i = session.index(of: id) { sidebar.reloadPage(i) }
            }
            pendingThumbnails.removeAll()
        }
    }
}
