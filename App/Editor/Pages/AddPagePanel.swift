import UIKit
import SwiftUI
import NibFormat
import NibEditing
import NibRender
import NibInkFile

/// Editor state for the page panels. One instance per editor (the core file's Hooks block).
@MainActor
final class PageFeaturesState {
    var memoryObserver: NSObjectProtocol?
    /// Add Page panel: Before, After (the default) or Last Page.
    var addPlacement: PagePlacement = .after
    /// The page the Add Page panel adds next to: the sidebar's page (Add Page Before / After) or nil
    /// for the current page (toolbar).
    var addAnchor: Int?
    /// Image, Scan Documents and Take Photo (kept alive while their picker is up).
    var sources: AddPageSources?
    /// The latest capture started (`addPagesFrom`): an older one finishing does not let go of a newer one's sources.
    var sourcesJob: UUID?
    /// Sidebar side and form (EditorViewController+SidebarLayout.swift).
    var sidebarLayout: SidebarLayoutState?
    /// The Mac page grid while it is open (EditorViewController+PageGrid.swift).
    var pageGrid: PageGridView?
    var preferencesObserver: NSObjectProtocol?
}

/// Settings from the editor. `show` is the deep link: the one Settings sheet,
/// opened on a page, Editor by default, with This Notebook's lock when `from` is in a notebook editor. The More
/// panel's Editor Settings row calls it; it is the one path into Settings from the editor.
@MainActor
enum EditorSettingsLinks {
    /// Presents Settings over `from`'s window, on `page`. Nothing happens when Settings is already up or there is
    /// no library (`StorageSession`).
    static func show(_ page: SettingsPage = .editor, from: UIViewController) {
        guard let storage = StorageSession.current, let store = storage.store, from.view.window != nil else { return }
        var top: UIViewController = from
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        if top is SettingsHostingController { return }
        let editor = from as? EditorViewController ?? from.ancestor(EditorViewController.self)
        let lock = editor.flatMap { OpenNotebookLock.settingsControl($0) }
        let view = SettingsView(store: store, storage: storage, page: page, notebookLock: lock)
            .settingsWindowSizing()
        let sheet = SettingsHostingController(rootView: AnyView(view))
        // iPhone: the full-width page sheet (`settingsWindowSizing`), not a 900 pt form sheet.
        sheet.modalPresentationStyle = PhoneLayout.isOn ? .pageSheet : .formSheet
        if !PhoneLayout.isOn {
            sheet.preferredContentSize = CGSize(width: SettingsMetrics.windowSize.width,
                                                height: SettingsMetrics.windowSize.height - 20)
        }
        top.present(sheet, animated: true)
    }
}

/// Recently used templates for the Add Page panel's `Recent templates` row, newest first.
@MainActor
enum RecentTemplates {
    private static let key = "nib.addPage.recentTemplates"
    static let limit = 2

    static var styles: [PaperCatalog.Style] {
        let ids = UserDefaults.standard.stringArray(forKey: key) ?? []
        return ids.compactMap { id in PaperCatalog.styles.first { $0.id == id } }
    }

    static func remember(_ style: PaperCatalog.Style) {
        var ids = styles.map(\.id).filter { $0 != style.id }
        ids.insert(style.id, at: 0)
        UserDefaults.standard.set(Array(ids.prefix(limit)), forKey: key)
    }
}

extension EditorViewController {
    func rememberTemplate(_ style: PaperCatalog.Style) { RecentTemplates.remember(style) }

    /// The Add Page popover, 390 by 664: `Before` / `After` / `Last Page`, three
    /// `Recent templates` cards that inherit the current page's colours, and the rows below.
    func showAddPagePanel() {
        guard let session, session.isEditable, !isClosing else { return }
        if PopoverToggle.closesInstead(from: topBar.anchor(for: topBar.addPageButton)) { return }
        MenuPerf.tap("addPage")
        pageFeatures.addPlacement = .after
        pageFeatures.addAnchor = nil
        PanelController.present(addPagePanelPage(), from: topBar.anchor(for: topBar.addPageButton), in: self)
        warmCardPapers()
    }

    /// The paper pictures of the pages the template cards would add, drawn off the main thread while the panel is
    /// up, so the new page's first frame has its paper from the cache (add page speed).
    private func warmCardPapers() {
        #if DEBUG
        if AddPageTiming.oldLogic { return }
        #endif
        guard let session, !session.pages.isEmpty else { return }
        let a = addAnchor
        let page = session.pages[a]
        let base = page.paper.kind == .pdf || page.paper.isCover ? session.defaultPaper : page.paper
        stack.warmPaperPicture(base, nextTo: a)
        for style in cardStyles(base: base) { stack.warmPaperPicture(Self.paper(style, keepingColorsOf: base), nextTo: a) }
    }

    /// The two styles after `Current Template`: the recent ones, filled up with built-ins.
    private func cardStyles(base: Paper) -> [PaperCatalog.Style] {
        var styles: [PaperCatalog.Style] = []
        let current = Self.style(of: base)
        for s in RecentTemplates.styles + PaperCatalog.styles where s != current && !styles.contains(s) {
            styles.append(s)
            if styles.count == 2 { break }
        }
        return styles
    }

    /// Sidebar page chevron > Add Page Before / After: the same panel without the
    /// placement control, pointing at that page's chevron.
    func showAddPagePanel(_ placement: PagePlacement, nextTo index: Int) {
        guard let session, session.isEditable, !isClosing, session.pages.indices.contains(index) else { return }
        pageFeatures.addPlacement = placement
        pageFeatures.addAnchor = index
        let id = session.pages[index].id
        let cell = sidebar.collection.visibleCells.lazy.compactMap { $0 as? PageThumbnailCell }.first { $0.pageID == id }
        if isSidebarShown, let source = cell?.menuButton {
            if PopoverToggle.closesInstead(from: source) { return }
            PanelController.present(addPagePanelPage(showsPlacement: false), from: source, in: self, arrow: .left)
        } else {
            PanelController.present(addPagePanelPage(showsPlacement: false), from: topBar.anchor(for: topBar.addPageButton), in: self)
        }
        warmCardPapers()
    }

    private var addAnchor: Int {
        min(pageFeatures.addAnchor ?? stack.currentIndex, max(pages.count - 1, 0))
    }

    func addPagePanelPage(showsPlacement: Bool = true) -> PanelPage {
        let rows = [
            // The first list row is 51 pt from the card's top to its separator, the
            // others 55; it came out 53.5, so the list ended 2.5 pt low.
            PanelRow(id: "moreTemplates", title: "More from Templates…", image: NibIcon.image("template"),
                     action: { [weak self] in self?.showMoreTemplates() }, height: 52.5),
            PanelRow(id: "image", title: "Image", image: NibIcon.image("image")) { [weak self] in
                self?.addPagesFrom { $0.pickImages(from: $1) }
            },
            PanelRow(id: "scan", title: "Scan Documents", image: NibIcon.image("doc.viewfinder"),
                     isEnabled: AddPageSources.canScan) { [weak self] in
                self?.addPagesFrom { $0.scan(from: $1) }
            },
            PanelRow(id: "takePhoto", title: "Take Photo", image: NibIcon.image("camera"),
                     isEnabled: AddPageSources.canTakePhoto) { [weak self] in
                self?.addPagesFrom { $0.takePhoto(from: $1) }
            },
            PanelRow(id: "import", title: "Import", image: NibIcon.image("square.and.arrow.down")) { [weak self] in
                guard let self else { return }
                pickPDF(placement: pageFeatures.addPlacement, anchor: addAnchor)
            },
        ]
        // The Mac has no camera: Scan Documents and Take Photo are left out there (as in the library's New menu).
        let shown = InputStyleMode.isPointerFirst ? rows.filter { $0.id != "scan" && $0.id != "takePhoto" } : rows
        // At 2x: the popover is 776 px (388 pt) wide, rows 110 px (55 pt) apart, and it
        // ends at its last row.
        return PanelPage(title: "Add Page", sections: [PanelSection(rows: shown)],
                         headerView: { [weak self] in self?.addPageHeader(showsPlacement: showsPlacement) ?? UIView() },
                         size: CGSize(width: 388, height: 760), fitsContent: true, rowHeight: 55, largeIcons: true)
    }

    /// Image, Scan Documents, Take Photo: the pages land at the panel's placement as one import.
    private func addPagesFrom(_ start: (AddPageSources, UIViewController) -> Void) {
        guard let session, session.isEditable else { return }
        let index = PagePlanning.insertionIndex(pageFeatures.addPlacement, anchor: addAnchor, count: pages.count)
        // Each job lets go of its sources only while they are still the latest (a capture started while this one's
        // sheets were read keeps its own).
        let job = UUID()
        pageFeatures.sourcesJob = job
        let sources = AddPageSources(onPDF: { [weak self] pdf, name in
            guard let self else { return }
            if pageFeatures.sourcesJob == job { pageFeatures.sources = nil }
            Task { await self.insertPDF(pdf, name: name, at: index) }
        }, onError: { [weak self] message in
            guard let self else { return }
            if pageFeatures.sourcesJob == job { pageFeatures.sources = nil }
            spinner.stopAnimating()
            showError(message)
        })
        // Scanned sheets are read for their text before the pages go in: the spinner shows meanwhile.
        sources.onStart = { [weak self] in self?.spinner.startAnimating() }
        pageFeatures.sources = sources
        start(sources, topPresenter)
    }

    /// The view controller to present a picker from (the panel has closed by now).
    private var topPresenter: UIViewController {
        var top: UIViewController = self
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    /// `More from Templates…`: the template sheet without the Cover tab. Done adds a
    /// page with the chosen paper and size at the placement picked in the panel.
    func showMoreTemplates() {
        guard let session, !session.pages.isEmpty else { return }
        let anchor = addAnchor
        let placement = pageFeatures.addPlacement
        let page = session.pages[anchor]
        let paper = page.paper.kind == .pdf || page.paper.isCover ? session.defaultPaper : page.paper
        let sheet = TemplateSheet.hostingController(paper: paper, size: page.size, cover: nil, showsCover: false,
                                                    assetRoot: assetRoot) { [weak self] selection in
            self?.addPage(placement, selection: selection, anchor: anchor)
        }
        present(sheet, animated: true)
    }

    /// Adds a page from a template sheet selection (an imported template is copied into the package first).
    func addPage(_ placement: PagePlacement, selection: TemplateSelection, anchor: Int) {
        guard let session, session.isEditable else { return }
        if case .builtIn(let style) = selection.paper { rememberTemplate(style) }
        let tapped = CACurrentMediaTime()
        Task { [weak self] in
            do {
                let paper = try await selection.makePaper(in: session.package)
                let made = CACurrentMediaTime()
                guard let self, self.session === session else { return }
                let index = PagePlanning.insertionIndex(placement, anchor: min(anchor, max(session.pages.count - 1, 0)),
                                                        count: session.pages.count)
                // Field log: from the tap to the new page at rest with its paper, the template's paper made first.
                FieldPerf.begin("create", kind: "pageTemplate", ends: Self.addPageEnds, target: index, start: tapped)
                FieldPerf.set("templateMs", (made - tapped) * 1000)
                FieldPerf.mark("action")
                if let i = session.addPage(at: index, paper: paper, size: selection.pageSize) {
                    FieldPerf.mark("added")
                    show(page: i, animated: true, landing: Self.addPageLanding)
                    FieldPerf.mark("shown")
                }
            } catch {
                self?.presentTemplateError(error)
            }
        }
    }

    /// Change Template (More panel): the template sheet for page `index`, with the Cover tab.
    func showChangeTemplate(_ index: Int) {
        guard let session, session.pages.indices.contains(index) else { return }
        let page = session.pages[index]
        let id = page.id
        Task { [weak self] in
            guard let self, self.session === session, presentedViewController == nil else { return }
            // On the cover page the sheet opens on its Cover tab.
            let sheet = TemplateSheet.hostingController(paper: page.paper, size: page.size, cover: session.cover,
                                                        startsOnCover: page.paper.isCover,
                                                        assetRoot: assetRoot) { [weak self] selection in
                self?.applyTemplate(selection, toPage: id)
            }
            present(sheet, animated: true)
        }
    }

    private func applyTemplate(_ selection: TemplateSelection, toPage id: PageID) {
        guard let session, session.isEditable else { return }
        if case .builtIn(let style) = selection.paper { rememberTemplate(style) }
        Task { [weak self] in
            do {
                let paper = try await selection.makePaper(in: session.package)
                guard let self, self.session === session,
                      session.pages.contains(where: { $0.id == id }) else { return }
                // No Cover on a cover page with writing asks first; a
                // blank cover goes at once. Undo brings it back either way.
                if selection.coverChanged, selection.cover == nil, await coverPageHasMarks(session),
                   await !confirmRemovingWrittenCover() { return }
                guard let i = session.pages.firstIndex(where: { $0.id == id }) else { return }
                let changed = await session.changeTemplate(i, paper: paper, size: selection.pageSize)
                // The cover is page 1, so a new cover look changes that page, a cover added
                // goes in front of page 1, and No Cover removes it (all undoable).
                if selection.coverChanged { await session.setCover(selection.cover) }
                if changed || selection.coverChanged { show(page: session.index(of: id) ?? 0) }
            } catch {
                self?.presentTemplateError(error)
            }
        }
    }

    /// Page 1 is a cover page with ink, text boxes, images or other objects on it.
    private func coverPageHasMarks(_ session: NotebookSession) async -> Bool {
        guard let first = session.pages.first, first.paper.isCover else { return false }
        if let drawing = await session.loadedInk(0), !drawing.isEmpty { return true }
        // Every page holds its default ink item, so only objects other than ink count (the ink is checked above).
        guard let objects = session.pages.first?.objects else { return false }
        return PageObjectEditing.hasObjects(objects)
    }

    /// "The cover has writing on it. Remove it?" Remove (destructive) or Cancel.
    private func confirmRemovingWrittenCover() async -> Bool {
        guard view.window != nil else { return false }
        return await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            let alert = UIAlertController(title: "The cover has writing on it. Remove it?",
                                          message: "You can bring it back with Undo.", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in done.resume(returning: false) })
            alert.addAction(UIAlertAction(title: "Remove", style: .destructive) { _ in done.resume(returning: true) })
            alert.view.accessibilityIdentifier = "cover.removeConfirm"
            presentOnTop(alert)
        }
    }

    private func presentTemplateError(_ error: any Error) {
        let alert = UIAlertController(title: "The template could not be used",
                                      message: NotebookSession.describe(error), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    private func addFromPanel(_ style: PaperCatalog.Style?) {
        let tapped = AddPageTiming.takeDown()
        if let style { rememberTemplate(style) }
        addPage(pageFeatures.addPlacement, style: style, anchor: addAnchor, tapped: tapped)
    }

    /// The segmented control, the `Recent templates` header and caption, and three cards.
    private func addPageHeader(showsPlacement: Bool) -> UIView {
        let segments = UISegmentedControl(items: PagePlacement.allCases.map(\.menuTitle))
        segments.selectedSegmentIndex = PagePlacement.allCases.firstIndex(of: pageFeatures.addPlacement) ?? 1
        segments.accessibilityIdentifier = "addPage.placement"
        segments.addAction(UIAction { [weak self, weak segments] _ in
            guard let self, let segments else { return }
            pageFeatures.addPlacement = PagePlacement.allCases[segments.selectedSegmentIndex]
        }, for: .valueChanged)

        let title = UILabel()
        title.text = "Recent templates"
        // Heading text 240 px wide (0.91 of 17 pt), caption 0.91 of 13 pt text.
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        let caption = UILabel()
        caption.text = "New pages here keep the size and colors of this page where they can."
        caption.font = .systemFont(ofSize: 12)
        caption.textColor = NibPalette.secondaryText // 4.5:1 (secondaryLabel was 3.29:1)
        caption.numberOfLines = 0

        let cards = UIStackView(arrangedSubviews: templateCards())
        cards.axis = .horizontal
        // Thumbnails 16.5 pt from the popover edge and 24.25 pt apart, not spread out.
        cards.distribution = .equalSpacing
        cards.alignment = .top
        cards.isLayoutMarginsRelativeArrangement = true
        cards.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 0.5, bottom: 0, trailing: 10)

        let text = UIStackView(arrangedSubviews: [title, caption])
        text.axis = .vertical
        text.spacing = 6
        // The heading and caption start 24 pt in, the thumbnails 16.5 pt.
        text.isLayoutMarginsRelativeArrangement = true
        text.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 0)
        let stack = UIStackView(arrangedSubviews: showsPlacement ? [segments, text, cards] : [text, cards])
        stack.axis = .vertical
        stack.spacing = 16
        // 18 and a 22 pt foot put the template cards 2 pt lower (305 pt, it was
        // 303) and keep the list where it was.
        stack.setCustomSpacing(18, after: text)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let container = UIView()
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            segments.heightAnchor.constraint(equalToConstant: 31),
            stack.topAnchor.constraint(equalTo: container.topAnchor, constant: showsPlacement ? 0 : 12),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -22),
        ])
        return container
    }

    /// `Current Template` and the recent ones, filled up with built-ins to three.
    private func templateCards() -> [UIView] {
        guard let session, !session.pages.isEmpty else { return [] }
        let page = session.pages[addAnchor]
        let base = page.paper.kind == .pdf || page.paper.isCover ? session.defaultPaper : page.paper
        let styles = cardStyles(base: base)
        var cards = [TemplateCard(title: "Current Template", paper: page.paper, size: page.size, rotation: page.rotation,
                                  assetRoot: assetRoot) { [weak self] in self?.closeThen { self?.addFromPanel(nil) } }]
        for style in styles {
            let paper = Self.paper(style, keepingColorsOf: base)
            cards.append(TemplateCard(title: style.name, paper: paper, size: page.size, rotation: 0, assetRoot: nil) {
                [weak self] in self?.closeThen { self?.addFromPanel(style) }
            })
        }
        return cards
    }

    /// Idle time (`MenuWarmup`): the template cards' thumbnails are rendered into `TemplateCard`'s cache, so the panel
    /// shows them in its first frame.
    func warmAddPageThumbnails() {
        guard let session, session.isEditable, !isClosing else { return }
        _ = templateCards()
    }

    /// A template card was tapped: the panel closes as a row's does (`PopoverMotion.dismiss`: gone at once, its
    /// picture fading out over the page for 90 ms) and the page is added in the same turn, so the new page moves in
    /// under the fading picture (add page speed). Before, the card waited for UIKit's animated close and
    /// added the page from its completion, about 200 to 550 ms after the lift on the iPad. DEBUG `-NibAddPageOld`
    /// brings that back for paired numbers.
    private func closeThen(_ action: @escaping () -> Void) {
        guard let shown = presentedViewController else { return action() }
        #if DEBUG
        if AddPageTiming.oldLogic {
            shown.dismiss(animated: true) { action() }
            return
        }
        #endif
        let container = shown.presentationController?.containerView
        PopoverMotion.dismiss(self)
        // UIKit takes the closed popover off the screen only some frames later, after the landing has run (simulator
        // look: the popover stayed under its fading picture for the whole landing). Its container goes now;
        // the picture fades alone, as on every other close.
        container?.isHidden = true
        action()
    }
}

/// When the Add Page panel's template card went down, for the add page field event (`addPage(tapped:)`).
@MainActor
enum AddPageTiming {
    private static var down: CFTimeInterval?

    static func noteDown(_ event: UIEvent?) {
        let now = CACurrentMediaTime()
        // A touch's timestamp shares `CACurrentMediaTime`'s clock (seconds since boot); a scripted tap has no touch.
        let t = event?.allTouches?.first?.timestamp ?? now
        down = t <= now && now - t < 1 ? t : now
    }

    /// The card's touch-down if it is recent (a held card counts up to 5 s), once.
    static func takeDown() -> CFTimeInterval? {
        defer { down = nil }
        guard let d = down, CACurrentMediaTime() - d < 5 else { return nil }
        return d
    }

    #if DEBUG
    /// `-NibAddPageOld`: the card adds the page after UIKit's animated close, and the column lands on it in
    /// `NibMotion.pageLand` (the older behaviour), for before and after numbers from one binary.
    static let oldLogic = ProcessInfo.processInfo.arguments.contains("-NibAddPageOld")
    #endif
}

/// One `Recent templates` card: a 99 by 128 page preview with its name under it.
final class TemplateCard: UIControl {
    static let box = CGSize(width: 99, height: 128)
    private let preview = UIImageView()
    private let label = UILabel()
    private let onTap: () -> Void

    init(title: String, paper: Paper, size: Size, rotation: Int, assetRoot: URL?, onTap: @escaping () -> Void) {
        self.onTap = onTap
        super.init(frame: .zero)
        let fit = ThumbnailGeometry.frame(page: size, in: Self.box)
        preview.frame = CGRect(x: (Self.box.width - fit.width) / 2, y: Self.box.height - fit.height,
                               width: fit.width, height: fit.height)
        preview.layer.cornerRadius = 6
        preview.clipsToBounds = true
        preview.backgroundColor = UIColor(cgColor: PaperRenderer.cgColor(paper.rgba ?? PaperRenderer.defaultPaperColor))
        preview.isUserInteractionEnabled = false
        label.text = title
        // Caption text 0.91 the width of 13 pt text, so 12 pt.
        label.font = .systemFont(ofSize: 12)
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.8
        addSubview(preview)
        addSubview(label)
        isAccessibilityElement = true
        accessibilityLabel = title
        accessibilityTraits = .button
        accessibilityIdentifier = "addPage.card.\(title)"
        addAction(UIAction { [weak self] _ in self?.onTap() }, for: .touchUpInside)
        addTarget(self, action: #selector(touchedDown(_:event:)), for: .touchDown)
        let pixelWidth = Int((fit.width * 2).rounded())
        // Menus with content ready: a thumbnail rendered before (an earlier show, or `MenuWarmup` at
        // idle) is in the first frame; otherwise the card shows its paper colour and the thumbnail fills in, in
        // the same frame size (nothing moves).
        let key = Key(paper: paper, size: size, rotation: rotation, pixelWidth: pixelWidth, assetRoot: assetRoot)
        if let hit = Self.cache.object(forKey: key.boxed) {
            preview.image = hit
            MenuPerf.filledAtOnce()
            return
        }
        MenuPerf.expectFill()
        let token = MenuPerf.token
        Task { [weak self] in
            let image = await PageThumbnailRenderer.render(paper: paper, size: size, rotation: rotation, drawing: nil,
                                                           pixelWidth: pixelWidth, assetRoot: assetRoot)
            if let image { Self.cache.setObject(image, forKey: key.boxed) }
            self?.preview.image = image
            MenuPerf.filled(token: token)
        }
    }

    /// What a card's thumbnail is drawn from.
    private nonisolated struct Key: Hashable {
        var paper: Paper
        var size: Size
        var rotation: Int
        var pixelWidth: Int
        var assetRoot: URL?
        var boxed: KeyBox { KeyBox(self) }
    }

    private nonisolated final class KeyBox: NSObject {
        let key: Key
        init(_ key: Key) { self.key = key }
        override var hash: Int { key.hashValue }
        override func isEqual(_ object: Any?) -> Bool { (object as? KeyBox)?.key == key }
    }

    private static let cache: NSCache<KeyBox, UIImage> = {
        let c = NSCache<KeyBox, UIImage>()
        c.countLimit = 24
        return c
    }()

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func touchedDown(_ sender: UIControl, event: UIEvent?) { AddPageTiming.noteDown(event) }

    override var intrinsicContentSize: CGSize { CGSize(width: Self.box.width, height: Self.box.height + 36) }

    override func layoutSubviews() {
        super.layoutSubviews()
        let dx = (bounds.width - Self.box.width) / 2
        preview.frame.origin.x = dx + (Self.box.width - preview.frame.width) / 2
        // The caption's cap top sits 19.5 pt under the thumbnail (39 px).
        label.frame = CGRect(x: -12, y: Self.box.height + 16, width: bounds.width + 24, height: 18)
    }

    override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.6 : 1 } }
}
