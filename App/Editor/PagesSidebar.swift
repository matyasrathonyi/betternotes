import UIKit
import PDFKit
import NibFormat
import NibStore
import NibEditing

/// What the page sidebar needs from the editor.
@MainActor
protocol PagesSidebarDelegate: AnyObject {
    var pages: [EditorPage] { get }
    var currentPageIndex: Int { get }
    var canEditPages: Bool { get }
    /// The notebook package folder, for PDF paper.
    var assetRoot: URL? { get }
    func thumbnailRevision(of page: PageID) -> UInt64
    /// The sidebar shows page `index`; load its ink if needed.
    func sidebarNeedsPage(_ index: Int)
    func sidebarSelect(page index: Int)
    func sidebarMove(page from: Int, to: Int)
    func sidebarAddPageAtEnd()
    func sidebarMenu(forPage index: Int) -> UIMenu
    /// The chevron's page options card.
    func sidebarShowPageOptions(_ index: Int, from source: UIView)
    func sidebarClose()
    /// Select Pages mode: the action row's buttons, with page indexes in order.
    func sidebarCopy(pages: [Int])
    func sidebarRotate(pages: [Int])
    func sidebarExport(pages: [Int])
    func sidebarMoveToTrash(pages: [Int])
    /// Select Pages > More: Convert to Whiteboard and Move.
    func sidebarConvertToWhiteboard(pages: [Int])
    func sidebarMoveTo(pages: [Int])
    /// `...` > Show As > Sidebar or Window.
    func sidebarShowAs(window: Bool)
    /// Record on the Audio tab while this build has no recorder.
    func sidebarAudioUnavailable()
}

/// The document sidebar: a 375 pt panel beside the pages.
/// Layout: a header with the title
/// leading, a glass capsule with the filter and the `...` menu and a violet Done capsule trailing; a text
/// segmented control (Pages, Outline, Audio); on the Pages tab one column of rows (thumbnail, title,
/// "Page n", bookmark toggle, `...`) and a bottom bar with a violet Add Page capsule. Drag a row to
/// reorder. The Outline tab is `OutlineListView`, the Audio tab `AudioSidebarView`.
final class PagesSidebar: UIView, UICollectionViewDataSource, UICollectionViewDelegate,
                          UICollectionViewDragDelegate, UICollectionViewDropDelegate {
    static let width: CGFloat = 375

    weak var delegate: PagesSidebarDelegate?
    let thumbnails = PageThumbnailCache()
    /// Outline and bookmarks of the open notebook; set once it has opened.
    var marks: NotebookMarks? {
        didSet {
            outlineView.marks = marks
            reload()
        }
    }
    let outlineView = OutlineListView()
    private let audioView = AudioSidebarView()
    private enum Tab: Int { case pages, outline, audio }
    private static let titles = ["Pages", "Outline", "Audio"]
    /// `...` > Show As > Window: the sidebar floats over the pages as a rounded panel.
    var isWindowed = false { didSet { applyWindowStyle() } }
    private var tab: Tab { Tab(rawValue: tabs.selectedSegmentIndex) ?? .pages }
    /// The Pages tab's filter (header filter button): All Pages or Bookmarks Only.
    private var bookmarksOnly = false
    /// Page indexes shown in the list: all pages, or only bookmarked ones.
    private var shown: [Int] = []
    private var isFiltered: Bool { tab == .pages && bookmarksOnly }

    /// The header's vertical centre under the panel's top (the old 45 pt buttons at y 10).
    private static let headerCenter: CGFloat = 32.5
    /// Header controls' height: the glass capsule, Done and Select All.
    private static let headerHeight: CGFloat = 40

    private let titleLabel = UILabel()
    /// Done closes the sidebar (it replaced the X; the bar's sidebar button still closes it too).
    private lazy var closeButton: UIButton = {
        let b = Self.doneCapsule()
        b.accessibilityIdentifier = "sidebar.close"
        b.accessibilityHint = "Closes the sidebar"
        b.addAction(UIAction { [weak self] _ in self?.delegate?.sidebarClose() }, for: .primaryActionTriggered)
        return b
    }()
    /// Pages: Select Pages, Show As. Outline: Select Outlines, Add Page to Outline..., View Options, Sort by
    /// Page Number, Show As. Audio: Show As.
    private lazy var dotsButton: UIButton = {
        let b = ChromeButton.make(symbol: "ellipsis", id: "sidebar.more", label: "More", pointSize: 17)
        // Inside the header's glass capsule: a circle, so the highlight nests in the capsule's round ends.
        PointerChrome.setShape(.circle(diameter: HoverShape.Size.icon), on: b)
        b.showsMenuAsPrimaryAction = true
        (b as? ChromeIconButton)?.menuHangsBelow = true  // Menu hangs under the header, not over Done
        b.menu = UIMenu(children: [UIDeferredMenuElement.nibUncached { [weak self] done in
            done(self?.dotsMenuItems() ?? [])
        }])
        return b
    }()
    /// All Pages or Bookmarks Only, on the Pages tab only.
    private lazy var filterButton: UIButton = {
        let b = ChromeButton.make(symbol: "line.3.horizontal.decrease", id: "sidebar.filter", label: "Filter",
                                  pointSize: 17)
        PointerChrome.setShape(.circle(diameter: HoverShape.Size.icon), on: b)
        b.showsMenuAsPrimaryAction = true
        (b as? ChromeIconButton)?.menuHangsBelow = true  // Menu hangs under the header, not over Done
        return b
    }()
    /// The glass capsule that holds the filter and `...`.
    private let headerGlass: UIVisualEffectView = {
        let v = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
        v.cornerConfiguration = .capsule()
        return v
    }()
    private let headerButtons = UIStackView()

    /// The violet Done capsule with white text (white on the accent is 4.56:1), for the header and Select mode.
    static func doneCapsule() -> UIButton {
        var c = UIButton.Configuration.filled()
        c.cornerStyle = .capsule
        c.baseBackgroundColor = NibPalette.accent
        c.baseForegroundColor = .white
        var title = AttributedString("Done")
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        c.attributedTitle = title
        c.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 14)
        let b = UIButton(configuration: c)
        b.configurationUpdateHandler = { b in
            var c = b.configuration
            c?.background.backgroundColor = b.isHighlighted ? NibPalette.accent.withAlphaComponent(0.8) : NibPalette.accent
            b.configuration = c
        }
        PointerChrome.install(on: b, shape: .capsule(), deepen: true)
        return b
    }

    /// The violet capsule of the bottom bar (Add Page) and the Audio tab (Record): white text, 49.5 pt tall.
    static func barCapsule(title: String, symbol: String) -> UIButton.Configuration {
        var c = UIButton.Configuration.filled()
        c.cornerStyle = .capsule
        c.baseBackgroundColor = NibPalette.accent
        c.baseForegroundColor = .white
        c.image = NibIcon.image(symbol)
        c.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 17)
        c.imagePadding = 6
        var t = AttributedString(title)
        t.font = .systemFont(ofSize: 17, weight: .semibold)
        c.attributedTitle = t
        c.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 22, bottom: 0, trailing: 22)
        return c
    }

    private func dotsMenuItems() -> [UIMenuElement] {
        let sidebar = UIAction(title: "Sidebar", image: NibIcon.image("sidebar"), state: isWindowed ? .off : .on) {
            [weak self] _ in self?.delegate?.sidebarShowAs(window: false)
        }
        sidebar.accessibilityIdentifier = "sidebar.showAs.sidebar"
        let window = UIAction(title: "Window", image: NibIcon.image("macwindow"), state: isWindowed ? .on : .off) {
            [weak self] _ in self?.delegate?.sidebarShowAs(window: true)
        }
        window.accessibilityIdentifier = "sidebar.showAs.window"
        let showAs = UIMenu(title: "Show As", image: NibIcon.image("sidebar"), children: [sidebar, window])
        // iPhone: the list is always a full-width cover, so Show As has nothing to choose.
        let showAsGroup: [UIMenuElement] = PhoneLayout.isOn ? [] : [UIMenu(options: .displayInline, children: [showAs])]
        switch tab {
        case .pages:
            let hasPages = !(delegate?.pages.isEmpty ?? true)
            let select = UIAction(title: "Select Pages", image: NibIcon.image("checkmark.circle"),
                                  attributes: hasPages ? [] : .disabled) { [weak self] _ in self?.setSelecting(true) }
            select.accessibilityIdentifier = "sidebar.selectPages"
            return [UIMenu(options: .displayInline, children: [select])] + showAsGroup
        case .audio:
            // One submenu alone read as a single glass row ("Show As >") with the panel
            // title showing through; its two choices open directly under a "Show As" heading.
            return PhoneLayout.isOn ? [] : [UIMenu(title: "Show As", options: .displayInline, children: [sidebar, window])]
        case .outline:
            break
        }
        let current: PageID? = delegate.flatMap { d in d.pages.indices.contains(d.currentPageIndex) ? d.pages[d.currentPageIndex].id : nil }
        let canAdd = (marks?.isEditable ?? false) && current != nil
        let options = outlineView.options
        func toggle(_ title: String, _ id: String, _ on: Bool, _ set: @escaping (inout OutlineViewOptions) -> Void) -> UIAction {
            let a = UIAction(title: title, state: on ? .on : .off) { [weak self] _ in
                guard let self else { return }
                var o = outlineView.options
                set(&o)
                outlineView.options = o
            }
            a.accessibilityIdentifier = "sidebar.outlineView.\(id)"
            return a
        }
        let viewOptions = UIMenu(title: "View Options", children: [
            toggle("Show Thumbnail", "thumbnail", options.showThumbnail) { $0.showThumbnail.toggle() },
            toggle("Show PDF Outline", "pdf", options.showPDFOutline) { $0.showPDFOutline.toggle() },
            toggle("Show Custom Outlines", "custom", options.showCustomOutlines) { $0.showCustomOutlines.toggle() },
        ])
        let canSelect = (marks?.isEditable ?? false) && !outlineView.selectableIDs.isEmpty
        let select = UIAction(title: "Select Outlines", image: NibIcon.image("checkmark.circle"),
                              attributes: canSelect ? [] : .disabled) { [weak self] _ in self?.setSelecting(true) }
        select.accessibilityIdentifier = "sidebar.selectOutlines"
        let add = UIAction(title: "Add Page to Outline...", image: NibIcon.image("list.bullet.indent"),
                           attributes: canAdd ? [] : .disabled) { [weak self] _ in
            if let current { self?.marks?.promptAddToOutline(page: current) }
        }
        add.accessibilityIdentifier = "sidebar.addToOutline"
        let sort = UIAction(title: "Sort by Page Number", image: NibIcon.image("list.number"),
                            state: options.sortByPageNumber ? .on : .off) { [weak self] _ in
            guard let self else { return }
            outlineView.options.sortByPageNumber.toggle()
        }
        sort.accessibilityIdentifier = "sidebar.outlineSort"
        return [
            UIMenu(options: .displayInline, children: [select, add]),
            UIMenu(options: .displayInline, children: [viewOptions, sort]),
        ] + showAsGroup
    }
    // MARK: Select Pages mode

    /// Select Pages: the header becomes `Select All`, `Select pages` / `N Selected` and Done; the segments
    /// give way to Copy, Rotate, Export, Mark as Seen and More; rows show a selection disc instead of the
    /// bookmark and `...`, and the Add Page bar goes.
    private(set) var isSelecting = false
    private(set) var selectedPages = Set<PageID>()
    private let selectAllButton = UIButton(type: .system)
    private lazy var doneButton = Self.doneCapsule()
    private let actionRow = UIStackView()
    private var actionButtons: [String: UIButton] = [:]

    /// Page indexes of the selection, in page order.
    var selectedIndices: [Int] {
        guard let delegate else { return [] }
        return delegate.pages.indices.filter { selectedPages.contains(delegate.pages[$0].id) }
    }

    func setSelecting(_ on: Bool) {
        guard on != isSelecting else { return }
        if on, tab == .audio { select(tab: 0) }
        isSelecting = on
        selectedPages.removeAll()
        if tab == .outline {
            outlineView.setSelecting(on)
        } else {
            collection.dragInteractionEnabled = !on && !isFiltered
        }
        updateSelectionChrome()
        reload()
    }

    private func toggleSelection(_ index: Int) {
        guard let delegate, delegate.pages.indices.contains(index) else { return }
        let id = delegate.pages[index].id
        if selectedPages.contains(id) { selectedPages.remove(id) } else { selectedPages.insert(id) }
        for case let cell as PageThumbnailCell in collection.visibleCells where cell.pageID == id {
            cell.isChosen = selectedPages.contains(id)
        }
        updateSelectionChrome()
    }

    private func selectAllTapped() {
        if tab == .outline {
            let ids = outlineView.selectableIDs
            outlineView.selectAll(!(Set(ids).isSubset(of: outlineView.selected) && !ids.isEmpty))
            return
        }
        guard let delegate else { return }
        let ids = shown.filter { delegate.pages.indices.contains($0) }.map { delegate.pages[$0].id }
        if !ids.isEmpty, Set(ids).isSubset(of: selectedPages) {
            selectedPages.removeAll()
        } else {
            selectedPages.formUnion(ids)
        }
        for case let cell as PageThumbnailCell in collection.visibleCells {
            cell.isChosen = cell.pageID.map(selectedPages.contains) ?? false
        }
        updateSelectionChrome()
    }

    private func updateSelectionChrome() {
        let outline = tab == .outline
        let count = outline ? outlineView.selected.count : selectedPages.count
        titleLabel.text = isSelecting ? (count == 0 ? (outline ? "Edit outlines" : "Select pages") : "\(count) Selected")
            : Self.titles[tab.rawValue]
        // The select title sits centred between Select All and Done at 15 pt; the panel title leads at 21 pt.
        titleLabel.font = isSelecting ? .systemFont(ofSize: 15, weight: .semibold) : .systemFont(ofSize: 21, weight: .bold)
        if isSelecting {
            NSLayoutConstraint.deactivate(titleLeading)
            NSLayoutConstraint.activate(titleCentered)
        } else {
            NSLayoutConstraint.deactivate(titleCentered)
            NSLayoutConstraint.activate(titleLeading)
        }
        headerGlass.isHidden = isSelecting
        closeButton.isHidden = isSelecting
        selectAllButton.isHidden = !isSelecting
        doneButton.isHidden = !isSelecting
        actionRow.isHidden = !isSelecting
        tabs.isHidden = isSelecting
        let total = outline ? outlineView.selectableIDs.count : shown.count
        let allSelected = total > 0 && total == count
        // Select Outlines has one action, Delete.
        for (id, b) in actionButtons { b.isHidden = outline ? id != "delete" : id == "delete" }
        actionButtons["delete"]?.isEnabled = count > 0 && (marks?.isEditable ?? false)
        var c = selectAllButton.configuration
        c?.title = allSelected ? "Deselect All" : "Select All"
        selectAllButton.configuration = c
        let editable = delegate?.canEditPages ?? false
        let canTrash = editable && count > 0 && count < (delegate?.pages.count ?? 0)
        actionButtons["copy"]?.isEnabled = count > 0
        actionButtons["rotate"]?.isEnabled = count > 0 && editable
        actionButtons["export"]?.isEnabled = count > 0
        // Mark as Seen belongs to shared documents (collaboration is out of scope): always dimmed.
        actionButtons["seen"]?.isEnabled = false
        actionButtons["more"]?.isEnabled = canTrash
        // Convert to Whiteboard, Move, Move to Trash in red.
        let convert = UIAction(title: "Convert to Whiteboard", image: NibIcon.image("rectangle.on.rectangle.angled"),
                               attributes: count > 0 ? [] : .disabled) { [weak self] _ in
            guard let self else { return }
            delegate?.sidebarConvertToWhiteboard(pages: selectedIndices)
        }
        convert.accessibilityIdentifier = "sidebar.select.convert"
        let move = UIAction(title: "Move", image: NibIcon.image("move"),
                            attributes: canTrash ? [] : .disabled) { [weak self] _ in
            guard let self else { return }
            delegate?.sidebarMoveTo(pages: selectedIndices)
        }
        move.accessibilityIdentifier = "sidebar.select.move"
        let trash = UIAction(title: "Move to Trash", image: NibIcon.image("trash"),
                             attributes: canTrash ? .destructive : [.destructive, .disabled]) { [weak self] _ in
            guard let self else { return }
            delegate?.sidebarMoveToTrash(pages: selectedIndices)
        }
        trash.accessibilityIdentifier = "sidebar.select.trash"
        // More stays enabled with nothing chosen; its rows are dimmed instead.
        actionButtons["more"]?.isEnabled = true
        actionButtons["more"]?.menu = UIMenu(children: [convert, move, trash])
        updateVisibility()
    }

    private func buildSelectionChrome() {
        var all = UIButton.Configuration.gray()
        all.cornerStyle = .capsule
        all.title = "Select All"
        all.baseForegroundColor = .label
        all.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 14)
        all.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { a in
            var a = a
            a.font = .systemFont(ofSize: 17)
            return a
        }
        selectAllButton.configuration = all
        selectAllButton.accessibilityIdentifier = "sidebar.selectAll"
        selectAllButton.addAction(UIAction { [weak self] _ in self?.selectAllTapped() }, for: .primaryActionTriggered)

        // One Done style everywhere: the same violet capsule as the header's Done.
        doneButton.accessibilityIdentifier = "sidebar.selectDone"
        doneButton.addAction(UIAction { [weak self] _ in self?.setSelecting(false) }, for: .primaryActionTriggered)
        outlineView.onSelectionChange = { [weak self] in self?.updateSelectionChrome() }

        actionRow.axis = .horizontal
        actionRow.distribution = .fillEqually
        actionRow.accessibilityIdentifier = "sidebar.selectActions"
        let items: [(String, String, String)] = [
            ("copy", "Copy", "doc.on.doc"), ("rotate", "Rotate", "rotate.right"),
            ("export", "Export", "arrow.up.doc"), ("seen", "Mark as Seen", "checkmark.circle"),
            ("more", "More", "ellipsis.circle"), ("delete", "Delete", "trash"),
        ]
        for (id, title, symbol) in items {
            var c = UIButton.Configuration.plain()
            c.image = NibIcon.image(symbol)
            c.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 20, weight: .regular)
            c.imagePlacement = .top
            c.imagePadding = 6
            c.baseForegroundColor = EditorPalette.currentPageRing
            c.contentInsets = .zero
            var t = AttributedString(title)
            // One line per label, `Mark as Seen` included (about 12 pt).
            t.font = .systemFont(ofSize: 12)
            c.attributedTitle = t
            c.titleLineBreakMode = .byClipping
            let b = UIButton(configuration: c)
            let tint = id == "delete" ? BookmarkRibbonButton.red : EditorPalette.currentPageRing
            b.configurationUpdateHandler = { button in
                button.configuration?.baseForegroundColor = button.isEnabled ? tint : EditorPalette.ink(0.35)
            }
            b.accessibilityIdentifier = "sidebar.select.\(id)"
            b.titleLabel?.adjustsFontSizeToFitWidth = true
            switch id {
            case "copy": b.addAction(UIAction { [weak self] _ in self?.runOnSelection { $0.sidebarCopy(pages: $1) } }, for: .primaryActionTriggered)
            case "rotate": b.addAction(UIAction { [weak self] _ in self?.runOnSelection { $0.sidebarRotate(pages: $1) } }, for: .primaryActionTriggered)
            case "export": b.addAction(UIAction { [weak self] _ in self?.runOnSelection { $0.sidebarExport(pages: $1) } }, for: .primaryActionTriggered)
            case "more": b.showsMenuAsPrimaryAction = true
            case "delete": b.addAction(UIAction { [weak self] _ in self?.outlineView.deleteSelected() }, for: .primaryActionTriggered)
            default: break
            }
            actionButtons[id] = b
            actionRow.addArrangedSubview(b)
        }
        for v in [selectAllButton, doneButton, actionRow] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            v.isHidden = true
            addSubview(v)
        }
        // Select All and Done on the header's line, as tall as the header controls; the action row where the
        // segments were, ending above the list's top (y 119) so no row moves when the mode starts.
        NSLayoutConstraint.activate([
            selectAllButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            selectAllButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            selectAllButton.heightAnchor.constraint(equalToConstant: Self.headerHeight),
            doneButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            doneButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            doneButton.heightAnchor.constraint(equalToConstant: Self.headerHeight),
            actionRow.topAnchor.constraint(equalTo: contentGuide.topAnchor, constant: 64),
            actionRow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            actionRow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            actionRow.heightAnchor.constraint(equalToConstant: 52),
        ])
        let centred = titleLabel.centerXAnchor.constraint(equalTo: centerXAnchor)
        centred.priority = .defaultHigh
        titleCentered = [centred,
                         titleLabel.leadingAnchor.constraint(greaterThanOrEqualTo: selectAllButton.trailingAnchor, constant: 6),
                         titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: doneButton.leadingAnchor, constant: -6)]
    }

    /// Runs an action row button on the selected pages and leaves the mode with the selection kept
    /// only for Copy.
    private func runOnSelection(_ body: (PagesSidebarDelegate, [Int]) -> Void) {
        guard let delegate else { return }
        let indices = selectedIndices
        guard !indices.isEmpty else { return }
        body(delegate, indices)
    }

    /// A standard segmented control with text (no icons).
    private let tabs = UISegmentedControl(items: PagesSidebar.titles)
    private let placeholder = UILabel()
    private(set) lazy var collection = UICollectionView(frame: .zero, collectionViewLayout: Self.makeLayout())
    private var isApplyingDrop = false
    private var shownCurrent = -1
    /// The bottom bar: panel colour, a hairline on top, the violet Add Page capsule on the Record button's
    /// anchor (its bottom 41.5 pt above the panel's bottom edge).
    private let addBar = UIView()
    private let addBarHairline = UIView()
    private let addButton = UIButton(configuration: PagesSidebar.barCapsule(title: "Add Page", symbol: "plus"))
    private var addBarHeight: NSLayoutConstraint!
    private static let capsuleHeight: CGFloat = 49.5
    private static let capsuleBottom: CGFloat = 41.5
    private static let addBarFullHeight: CGFloat = 16 + capsuleHeight + capsuleBottom
    /// The title leads in the header and is centred between Select All and Done in Select mode.
    private var titleLeading: [NSLayoutConstraint] = []
    private var titleCentered: [NSLayoutConstraint] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = EditorPalette.sidebarAdaptive
        accessibilityIdentifier = "sidebar"
        build()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private static func makeLayout() -> UICollectionViewFlowLayout {
        let layout = UICollectionViewFlowLayout()
        // One column: rows as wide as the panel, a row every 167 pt (the B mockup's pitch, 112 by 145
        // thumbnails 22 pt apart). The width follows the list's bounds in `layoutSubviews`.
        layout.itemSize = CGSize(width: PagesSidebar.width, height: PageThumbnailCell.rowHeight)
        layout.sectionInset = UIEdgeInsets(top: 0, left: 0, bottom: 8, right: 0)
        layout.minimumInteritemSpacing = 0
        layout.minimumLineSpacing = 0
        return layout
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let layout = collection.collectionViewLayout as? UICollectionViewFlowLayout,
           collection.bounds.width > 0, layout.itemSize.width != collection.bounds.width {
            layout.itemSize = CGSize(width: collection.bounds.width, height: PageThumbnailCell.rowHeight)
        }
    }

    private func build() {
        titleLabel.text = "Pages"
        titleLabel.font = .systemFont(ofSize: 21, weight: .bold)
        titleLabel.textColor = .label
        titleLabel.adjustsFontForContentSizeCategory = false
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.accessibilityTraits = .header
        titleLabel.accessibilityIdentifier = "sidebar.title"

        tabs.selectedSegmentIndex = 0
        tabs.accessibilityIdentifier = "sidebar.tabs"
        tabs.addAction(UIAction { [weak self] _ in self?.tabChanged() }, for: .valueChanged)

        headerButtons.axis = .horizontal
        headerButtons.spacing = 0
        headerButtons.isLayoutMarginsRelativeArrangement = true
        headerButtons.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 3, bottom: 0, trailing: 3)
        headerButtons.addArrangedSubview(filterButton)
        headerButtons.addArrangedSubview(dotsButton)
        headerButtons.translatesAutoresizingMaskIntoConstraints = false
        headerGlass.contentView.addSubview(headerButtons)
        ChromeButton.size(filterButton, 40, Self.headerHeight)
        ChromeButton.size(dotsButton, 40, Self.headerHeight)
        updateFilterButton()

        placeholder.textColor = EditorPalette.ink(0.6)
        placeholder.font = .preferredFont(forTextStyle: .subheadline)
        placeholder.numberOfLines = 0
        placeholder.textAlignment = .center
        placeholder.isHidden = true
        placeholder.accessibilityIdentifier = "sidebar.placeholder"

        collection.backgroundColor = .clear
        collection.contentInsetAdjustmentBehavior = .never
        collection.dataSource = self
        collection.delegate = self
        collection.dragDelegate = self
        collection.dropDelegate = self
        collection.dragInteractionEnabled = true
        collection.reorderingCadence = .fast
        collection.accessibilityIdentifier = "sidebar.pages"
        collection.register(PageThumbnailCell.self, forCellWithReuseIdentifier: "page")

        addBar.backgroundColor = EditorPalette.sidebarAdaptive
        addBar.clipsToBounds = true
        addBar.layer.cornerCurve = .continuous
        addBarHairline.backgroundColor = EditorPalette.ink(0.12)
        addButton.accessibilityIdentifier = "sidebar.newPage"
        PointerChrome.install(on: addButton, shape: .capsule(), deepen: true)
        addButton.accessibilityLabel = "Add Page"
        addButton.addAction(UIAction { [weak self] _ in self?.delegate?.sidebarAddPageAtEnd() }, for: .primaryActionTriggered)
        for v in [addBarHairline, addButton] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addBar.addSubview(v)
        }
        let hairline = 1 / max(traitCollection.displayScale, 1)
        NSLayoutConstraint.activate([
            addBarHairline.topAnchor.constraint(equalTo: addBar.topAnchor),
            addBarHairline.leadingAnchor.constraint(equalTo: addBar.leadingAnchor),
            addBarHairline.trailingAnchor.constraint(equalTo: addBar.trailingAnchor),
            addBarHairline.heightAnchor.constraint(equalToConstant: hairline),
            addButton.centerXAnchor.constraint(equalTo: addBar.centerXAnchor),
            addButton.bottomAnchor.constraint(equalTo: addBar.bottomAnchor, constant: -Self.capsuleBottom),
            addButton.heightAnchor.constraint(equalToConstant: Self.capsuleHeight),
        ])
        outlineView.isHidden = true
        outlineView.thumbnail = { [weak self] index, cell in self?.outlineThumbnail(index, cell) }
        outlineView.pageList = { [weak self] in self?.delegate?.pages.map { (id: $0.id, paper: $0.paper) } ?? [] }
        audioView.isHidden = true
        audioView.onUnavailable = { [weak self] in self?.delegate?.sidebarAudioUnavailable() }

        let divider = UIView()
        divider.backgroundColor = EditorPalette.ink(0.1)
        defer { buildSelectionChrome() }
        panel.isUserInteractionEnabled = false
        panel.isHidden = true
        self.divider = divider
        windowFade.isUserInteractionEnabled = false
        windowFade.isHidden = true
        for v in [panel, titleLabel, headerGlass, closeButton, tabs, collection, outlineView, audioView,
                  windowFade, addBar, placeholder, divider] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        // B mockup (2x frames, panel top at y 114): title at x 20, header controls 40 pt tall centred 32.5 pt
        // under the top, Done 16 pt from the edge; segments at (16, 71); the list from y 119; the Add Page bar
        // 107 pt tall at the bottom.
        dividerEdge = divider.trailingAnchor.constraint(equalTo: trailingAnchor)
        dividerEdge?.isActive = true
        collectionTop = collection.topAnchor.constraint(equalTo: contentGuide.topAnchor, constant: Self.listTop)
        titleLeading = [titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
                        titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: headerGlass.leadingAnchor, constant: -8)]
        NSLayoutConstraint.activate(titleLeading)
        addBarHeight = addBar.heightAnchor.constraint(equalToConstant: Self.addBarFullHeight)
        NSLayoutConstraint.activate([
            closeButton.centerYAnchor.constraint(equalTo: contentGuide.topAnchor, constant: Self.headerCenter),
            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            closeButton.heightAnchor.constraint(equalToConstant: Self.headerHeight),
            headerGlass.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            headerGlass.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -10),
            headerGlass.heightAnchor.constraint(equalToConstant: Self.headerHeight),
            headerButtons.topAnchor.constraint(equalTo: headerGlass.contentView.topAnchor),
            headerButtons.bottomAnchor.constraint(equalTo: headerGlass.contentView.bottomAnchor),
            headerButtons.leadingAnchor.constraint(equalTo: headerGlass.contentView.leadingAnchor),
            headerButtons.trailingAnchor.constraint(equalTo: headerGlass.contentView.trailingAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),

            tabs.topAnchor.constraint(equalTo: contentGuide.topAnchor, constant: 71),
            tabs.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            tabs.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            tabs.heightAnchor.constraint(equalToConstant: 32),

            collectionTop,
            collection.leadingAnchor.constraint(equalTo: leadingAnchor),
            collection.trailingAnchor.constraint(equalTo: trailingAnchor),
            collection.bottomAnchor.constraint(equalTo: contentBottom),

            addBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            addBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            addBar.bottomAnchor.constraint(equalTo: contentBottom),
            addBarHeight,

            // The first outline row starts 18 pt under the segments.
            outlineView.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 18),
            outlineView.leadingAnchor.constraint(equalTo: leadingAnchor),
            outlineView.trailingAnchor.constraint(equalTo: trailingAnchor),
            outlineView.bottomAnchor.constraint(equalTo: contentBottom),

            audioView.topAnchor.constraint(equalTo: tabs.bottomAnchor),
            audioView.leadingAnchor.constraint(equalTo: leadingAnchor),
            audioView.trailingAnchor.constraint(equalTo: trailingAnchor),
            audioView.bottomAnchor.constraint(equalTo: contentBottom),

            panel.topAnchor.constraint(equalTo: contentGuide.topAnchor),
            panel.leadingAnchor.constraint(equalTo: leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: trailingAnchor),
            panel.bottomAnchor.constraint(equalTo: contentBottom),
            windowFade.leadingAnchor.constraint(equalTo: leadingAnchor),
            windowFade.trailingAnchor.constraint(equalTo: trailingAnchor),
            windowFade.bottomAnchor.constraint(equalTo: contentBottom),
            windowFade.heightAnchor.constraint(equalToConstant: 28),

            placeholder.topAnchor.constraint(equalTo: contentGuide.topAnchor, constant: Self.listTop + 32),
            placeholder.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 32),
            placeholder.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -32),

            divider.topAnchor.constraint(equalTo: topAnchor),
            divider.bottomAnchor.constraint(equalTo: bottomAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),
        ])
    }

    /// The list starts 16 pt under the segments (mockup B: first thumbnail at y 130, 11 pt into its row).
    private static let listTop: CGFloat = 119
    private var collectionTop: NSLayoutConstraint!
    private var divider: UIView?
    /// Window form: the rounded panel behind the content, and the content's bottom edge.
    private let panel = UIView()
    /// The window's last thumbnail row fades out above its rounded bottom edge
    /// instead of being sliced by it.
    private let windowFade = SidebarBottomFade()
    private lazy var contentGuide: UILayoutGuide = {
        let g = UILayoutGuide()
        addLayoutGuide(g)
        windowBottom = g.bottomAnchor.constraint(equalTo: bottomAnchor)
        windowTop = g.topAnchor.constraint(equalTo: topAnchor)
        NSLayoutConstraint.activate([windowTop!, windowBottom!])
        return g
    }()
    private var contentBottom: NSLayoutYAxisAnchor { contentGuide.bottomAnchor }
    private var windowBottom: NSLayoutConstraint?
    private var windowTop: NSLayoutConstraint?
    /// The divider sits on the edge that faces the pages.
    var dividerOnLeft = false {
        didSet {
            dividerEdge?.isActive = false
            guard let divider else { return }
            dividerEdge = dividerOnLeft ? divider.leadingAnchor.constraint(equalTo: leadingAnchor)
                : divider.trailingAnchor.constraint(equalTo: trailingAnchor)
            dividerEdge?.isActive = true
        }
    }
    private var dividerEdge: NSLayoutConstraint?
    /// The window form stops this far above the bottom of the page area.
    static let windowInset: CGFloat = 12
    /// S4w4: the window's top inset; the editor lowers it under the undo capsule when both are on the
    /// same side, so the capsule never covers the window's `...` (it did at 12 pt).
    var windowTopInset: CGFloat = PagesSidebar.windowInset {
        didSet { if oldValue != windowTopInset { applyWindowStyle() } }
    }

    private func applyWindowStyle() {
        // The window form: a floating rounded panel with a shadow, the
        // same content, inset from the page area's edges.
        panel.isHidden = !isWindowed
        panel.backgroundColor = EditorPalette.sidebarAdaptive
        panel.layer.cornerRadius = 16
        panel.layer.cornerCurve = .continuous
        panel.layer.shadowColor = UIColor.black.cgColor
        panel.layer.shadowOpacity = isWindowed ? 0.35 : 0
        panel.layer.shadowRadius = 18
        panel.layer.shadowOffset = CGSize(width: 0, height: 6)
        backgroundColor = isWindowed ? .clear : EditorPalette.sidebarAdaptive
        divider?.isHidden = isWindowed
        windowFade.isHidden = !isWindowed
        // The Add Page bar ends at the window's rounded bottom edge.
        addBar.layer.cornerRadius = isWindowed ? 16 : 0
        addBar.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        windowFade.layer.cornerRadius = 16
        windowFade.layer.cornerCurve = .continuous
        windowFade.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        // The bottom inset equals the top and side ones (it was twice that, so the
        // window sat 24 pt above the screen bottom and 12 pt under the bar).
        windowBottom?.constant = isWindowed ? -Self.windowInset : 0
        windowTop?.constant = isWindowed ? windowTopInset : 0
        clipsToBounds = false
        accessibilityValue = isWindowed ? "window" : "sidebar"
        updateVisibility()
    }

    private func tabChanged() {
        titleLabel.text = Self.titles[tab.rawValue]
        if isSelecting {
            // Select mode belongs to the tab it started on.
            isSelecting = false
            selectedPages.removeAll()
            if outlineView.isSelecting { outlineView.setSelecting(false) }
            collection.dragInteractionEnabled = !isFiltered
            updateSelectionChrome()
        }
        if tab == .outline { loadPDFOutlines() }
        collection.dragInteractionEnabled = !isFiltered && !isSelecting
        reload()
        if tab != .outline { scrollToCurrent(animated: false) }
        NotificationCenter.default.post(name: AudioCenter.changed, object: nil) // the playing pill hides on the Audio tab
    }

    /// PDF assets whose outline was read (or is being read).
    private var pdfOutlineAssets = Set<String>()

    /// Reads the own outline of each imported PDF once, off the main thread, through the package's
    /// lock-aware reader (a locked notebook's assets are sealed).
    private func loadPDFOutlines() {
        guard let delegate, let root = delegate.assetRoot else { return }
        let assets = Set(delegate.pages.compactMap { $0.paper.kind == .pdf ? $0.paper.asset : nil }).subtracting(pdfOutlineAssets)
        guard !assets.isEmpty else { return }
        pdfOutlineAssets.formUnion(assets)
        Task { [weak self] in
            var found: [String: [PDFOutlineItem]] = [:]
            for asset in assets {
                guard let data = try? await NotebookPackage.readAsset(asset, inPackageAt: root) else { continue }
                let items = await Task.detached(priority: .utility) { PDFOutlineReader.items(data) }.value
                if !items.isEmpty { found[asset] = items }
            }
            guard let self, !found.isEmpty else { return }
            outlineView.pdfOutlines.merge(found) { $1 }
        }
    }

    /// Shows a tab: 0 Pages, 1 Outlines, 2 Audio.
    func select(tab index: Int) {
        tabs.selectedSegmentIndex = min(index, tabs.numberOfSegments - 1)
        tabChanged()
    }

    /// `All Pages` or `Bookmarks Only` (the header's filter menu).
    func setBookmarksOnly(_ on: Bool) {
        bookmarksOnly = on
        updateFilterButton()
        tabChanged()
    }

    private func updateFilterButton() {
        let all = UIAction(title: "All Pages", state: bookmarksOnly ? .off : .on) { [weak self] _ in self?.setBookmarksOnly(false) }
        all.accessibilityIdentifier = "sidebar.filter.all"
        let marked = UIAction(title: "Bookmarks Only", state: bookmarksOnly ? .on : .off) { [weak self] _ in self?.setBookmarksOnly(true) }
        marked.accessibilityIdentifier = "sidebar.filter.bookmarks"
        filterButton.menu = UIMenu(options: .singleSelection, children: [all, marked])
        filterButton.accessibilityValue = bookmarksOnly ? "Bookmarks Only" : "All Pages"
        // A filtered list shows the filter glyph in the accent, so the narrowed list does not pass for all pages.
        filterButton.configurationUpdateHandler = { [weak self] b in
            var c = b.configuration
            c?.baseForegroundColor = (self?.bookmarksOnly ?? false) ? NibPalette.accentText : EditorPalette.icon
            c?.background.backgroundColor = .clear
            b.configuration = c
        }
        filterButton.setNeedsUpdateConfiguration()
    }

    private func updateVisibility() {
        filterButton.isHidden = tab != .pages || isSelecting
        collection.isHidden = tab != .pages || (isFiltered && shown.isEmpty)
        outlineView.isHidden = tab != .outline
        audioView.isHidden = tab != .audio
        placeholder.isHidden = !(tab == .pages && isFiltered && shown.isEmpty)
        placeholder.text = "No bookmarked pages"
        // Add Page shows on the Pages tab of an editable notebook, outside Select mode and the Bookmarks
        // filter (a new page at the end would not show in a filtered list); the Audio tab has Record there.
        let showsAdd = tab == .pages && !isSelecting && !isFiltered && (delegate?.canEditPages ?? false)
        addBar.isHidden = !showsAdd
        let bottom = (showsAdd ? Self.addBarFullHeight : 0) + (isWindowed ? 20 : 0)
        if collection.contentInset.bottom != bottom {
            collection.contentInset.bottom = bottom
            collection.verticalScrollIndicatorInsets.bottom = bottom
        }
    }

    /// Outline or bookmarks changed.
    func marksChanged() {
        reload()
    }

    // MARK: Updates

    /// Page list changed (added, removed, moved, paper changed).
    func reload() {
        guard !isApplyingDrop else { return }
        let count = delegate?.pages.count ?? 0
        shown = isFiltered ? (marks?.bookmarkedIndices ?? []).filter { $0 < count } : Array(0..<count)
        if isSelecting, let delegate {
            // Pages that went away (undo, trash) leave the selection.
            let ids = Set(delegate.pages.map(\.id))
            selectedPages.formIntersection(ids)
            updateSelectionChrome()
        }
        collection.reloadData()
        if tab == .outline { outlineView.reload() }
        shownCurrent = delegate?.currentPageIndex ?? -1
        outlineView.updateCurrent(currentPageID)
        updateVisibility()
    }

    private var currentPageID: PageID? {
        guard let delegate, delegate.pages.indices.contains(delegate.currentPageIndex) else { return nil }
        return delegate.pages[delegate.currentPageIndex].id
    }

    /// One page's ink or state changed: refresh its thumbnail if visible.
    func reloadPage(_ index: Int) {
        guard !isApplyingDrop else { return }
        if let delegate, delegate.pages.indices.contains(index), !outlineView.isHidden {
            outlineView.reloadRows(forPage: delegate.pages[index].id)
        }
        guard let item = shown.firstIndex(of: index),
              let cell = collection.cellForItem(at: IndexPath(item: item, section: 0)) as? PageThumbnailCell else { return }
        configure(cell, at: index)
    }

    /// The editor scrolled: move the highlight ring.
    func updateCurrent() {
        let current = delegate?.currentPageIndex ?? -1
        guard current != shownCurrent else { return }
        shownCurrent = current
        for case let cell as PageThumbnailCell in collection.visibleCells {
            cell.isCurrent = cell.index == current
        }
        outlineView.updateCurrent(currentPageID)
        revealCurrentRow()
    }

    /// The list shows three rows: when the editor lands on a page whose row is out of view (Add Page at the
    /// end, Go to Page, scrolling the pages), the list scrolls just far enough to show it, unless the user is
    /// scrolling the list.
    private func revealCurrentRow() {
        guard tab == .pages, !collection.isHidden, !collection.isTracking, !collection.isDecelerating,
              let item = shown.firstIndex(of: shownCurrent), item < collection.numberOfItems(inSection: 0),
              let frame = collection.layoutAttributesForItem(at: IndexPath(item: item, section: 0))?.frame else { return }
        let inset = collection.adjustedContentInset
        let visible = CGRect(x: 0, y: collection.contentOffset.y + inset.top, width: collection.bounds.width,
                             height: collection.bounds.height - inset.top - inset.bottom)
        guard !visible.contains(frame) else { return }
        let maxY = max(-inset.top, collection.contentSize.height + inset.bottom - collection.bounds.height)
        let y = frame.minY < visible.minY ? frame.minY - inset.top : frame.maxY - collection.bounds.height + inset.bottom
        collection.setContentOffset(CGPoint(x: 0, y: min(max(y, -inset.top), maxY)), animated: true)
    }

    func scrollToCurrent(animated: Bool) {
        let current = delegate?.currentPageIndex ?? 0
        guard let item = shown.firstIndex(of: current),
              item < collection.numberOfItems(inSection: 0) else { return }
        collection.layoutIfNeeded()
        collection.scrollToItem(at: IndexPath(item: item, section: 0), at: .centeredVertically, animated: animated)
    }

    // MARK: Data source

    /// The page index shown at a list row.
    private func pageIndex(_ indexPath: IndexPath) -> Int { shown[indexPath.item] }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        delegate == nil ? 0 : shown.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "page", for: indexPath) as! PageThumbnailCell
        configure(cell, at: pageIndex(indexPath))
        return cell
    }

    private func configure(_ cell: PageThumbnailCell, at index: Int) {
        guard let delegate, index < delegate.pages.count else { return }
        let page = delegate.pages[index]
        cell.index = index
        cell.pageID = page.id
        cell.pageSize = page.size
        cell.isCurrent = index == delegate.currentPageIndex
        cell.isSelecting = isSelecting
        cell.isChosen = selectedPages.contains(page.id)
        let label = marks?.label(for: page.id)
        let title = marks?.outlineTitle(for: page.id)
        // Every row has the same two lines: the outline title (or "Untitled") and "Page n" (its label when set).
        cell.titleLabel.text = title ?? "Untitled"
        cell.numberLabel.text = "Page \(label ?? "\(index + 1)")"
        let bookmarked = marks?.isBookmarked(page.id) ?? false
        cell.bookmark.isOn = bookmarked
        cell.bookmark.isEnabled = marks?.isEditable ?? false
        cell.bookmark.accessibilityIdentifier = "sidebar.bookmark.\(index)"
        let bookmarkPage = page.id
        cell.bookmark.onToggle = { [weak self] in self?.marks?.toggleBookmark(bookmarkPage) }
        cell.accessibilityIdentifier = "sidebar.page.\(index)"
        var name = label.map { "Page \(index + 1), \($0)" } ?? "Page \(index + 1)"
        if let title { name += ", \(title)" }
        cell.accessibilityLabel = bookmarked ? "\(name), Bookmarked" : name
        cell.menuButton.accessibilityIdentifier = "sidebar.pageMenu.\(index)"
        cell.onMenu = { [weak self, weak cell] in
            guard let self, let cell else { return }
            self.delegate?.sidebarShowPageOptions(cell.index, from: cell.menuButton)
        }
        cell.menuButton.menu = UIMenu(children: [UIDeferredMenuElement.nibUncached { [weak self, weak cell] done in
            guard let self, let cell, let menu = self.delegate?.sidebarMenu(forPage: cell.index) else { return done([]) }
            done(menu.children)
        }])

        let key = ThumbnailKey(page: page.id, revision: delegate.thumbnailRevision(of: page.id),
                               pixelWidth: ThumbnailKey.pixelWidth(pointWidth: PageThumbnailCell.thumbBox.width,
                                                                   screenScale: traitCollection.displayScale))
        if let image = thumbnails.image(for: key) {
            cell.setImage(image)
            return
        }
        cell.setImage(thumbnails.placeholder(for: page.id))
        if page.ink == nil {
            // Ink first; the session reports the load and the cell is configured again.
            if page.state == .notLoaded { delegate.sidebarNeedsPage(index) }
            if page.state == .notLoaded || page.isLoading { return }
        }
        let id = page.id
        thumbnails.request(key, paper: page.paper, size: page.size, rotation: page.rotation, drawing: page.ink,
                           objects: page.objects, assetRoot: delegate.assetRoot, stillWanted: { [weak cell] in
            // Not `visibleCells`: a cell being configured is not visible yet, and its job would be dropped.
            cell?.pageID == id
        }) { [weak self] key, image in
            guard let self else { return }
            for case let c as PageThumbnailCell in self.collection.visibleCells where c.pageID == key.page {
                c.setImage(image)
            }
        }
    }

    /// The small thumbnail of an outline row, from the same cache as the grid.
    private func outlineThumbnail(_ index: Int, _ cell: OutlineCell) {
        guard let delegate, delegate.pages.indices.contains(index) else { return }
        let page = delegate.pages[index]
        cell.pageSize = page.size
        cell.setNeedsLayout()
        let key = ThumbnailKey(page: page.id, revision: delegate.thumbnailRevision(of: page.id),
                               pixelWidth: ThumbnailKey.pixelWidth(pointWidth: OutlineCell.thumbBox.width,
                                                                   screenScale: traitCollection.displayScale))
        if let image = thumbnails.image(for: key) { return cell.setThumbnail(image) }
        cell.setThumbnail(thumbnails.placeholder(for: page.id))
        if page.ink == nil {
            if page.state == .notLoaded { delegate.sidebarNeedsPage(index) }
            if page.state == .notLoaded || page.isLoading { return }
        }
        thumbnails.request(key, paper: page.paper, size: page.size, rotation: page.rotation, drawing: page.ink,
                           objects: page.objects, assetRoot: delegate.assetRoot) { [weak cell] key, image in
            guard let cell, cell.pageID == key.page else { return }
            cell.setThumbnail(image)
        }
    }

    // MARK: Delegate

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        if isSelecting {
            toggleSelection(pageIndex(indexPath))
        } else {
            delegate?.sidebarSelect(page: pageIndex(indexPath))
        }
    }

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
                        point: CGPoint) -> UIContextMenuConfiguration? {
        guard !isSelecting, indexPaths.count == 1, let ip = indexPaths.first else { return nil }
        let index = pageIndex(ip)
        return UIContextMenuConfiguration.nib(from: collectionView, at: point, identifier: nil, previewProvider: nil) { [weak self] _ in
            self?.delegate?.sidebarMenu(forPage: index)
        }
    }

    // MARK: Drag to reorder

    func collectionView(_ collectionView: UICollectionView, itemsForBeginning session: UIDragSession,
                        at indexPath: IndexPath) -> [UIDragItem] {
        guard tab == .pages, !isFiltered, !isSelecting,
              delegate?.canEditPages == true else { return [] }
        let item = UIDragItem(itemProvider: NSItemProvider())
        item.localObject = indexPath.item
        return [item]
    }

    func collectionView(_ collectionView: UICollectionView, dragPreviewParametersForItemAt indexPath: IndexPath)
        -> UIDragPreviewParameters? {
        guard let cell = collectionView.cellForItem(at: indexPath) as? PageThumbnailCell else { return nil }
        // The whole row lifts, on the panel colour, with the row's corners.
        let p = UIDragPreviewParameters()
        p.visiblePath = UIBezierPath(roundedRect: cell.bounds.insetBy(dx: 6, dy: 2), cornerRadius: 14)
        p.backgroundColor = EditorPalette.sidebarAdaptive
        return p
    }

    func collectionView(_ collectionView: UICollectionView, dropSessionDidUpdate session: UIDropSession,
                        withDestinationIndexPath destinationIndexPath: IndexPath?) -> UICollectionViewDropProposal {
        guard tab == .pages, !isFiltered, session.localDragSession != nil, collectionView.hasActiveDrag else {
            return UICollectionViewDropProposal(operation: .forbidden)
        }
        return UICollectionViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)
    }

    func collectionView(_ collectionView: UICollectionView, performDropWith coordinator: UICollectionViewDropCoordinator) {
        guard tab == .pages, !isFiltered, let item = coordinator.items.first, let source = item.sourceIndexPath,
              let delegate else { return }
        let count = delegate.pages.count
        var dest = coordinator.destinationIndexPath ?? IndexPath(item: count - 1, section: 0)
        // Dropping below the last row means "last page".
        dest.item = min(max(dest.item, 0), count - 1)
        guard dest.item != source.item else { return }
        isApplyingDrop = true
        delegate.sidebarMove(page: source.item, to: dest.item)
        collectionView.performBatchUpdates {
            collectionView.moveItem(at: source, to: dest)
        } completion: { [weak self] _ in
            self?.isApplyingDrop = false
            self?.reload()
        }
        coordinator.drop(item.dragItem, toItemAt: dest)
    }
}

/// One page row of the sidebar list: a 112 by 145 thumbnail (the page's aspect kept)
/// with a violet ring when current, the outline title (or "Untitled") and "Page n" beside it, and a bookmark
/// toggle and the `...` page menu trailing.
final class PageThumbnailCell: UICollectionViewCell {
    static let rowHeight: CGFloat = 167
    static let thumbBox = CGSize(width: 112, height: 145)
    /// The thumbnail box's origin in the row.
    private static let thumbOrigin = CGPoint(x: 18, y: 11)
    /// Thumbnail corners; the ring sits 1.5 pt outside it, 2.5 pt wide, so its inner edge is concentric.
    private static let thumbRadius: CGFloat = 4
    private static let ringOutset: CGFloat = 4
    private static let ringWidth: CGFloat = 2.5

    let imageView = UIImageView()
    let ring = UIView()
    /// The page's outline title, or "Untitled".
    let titleLabel = UILabel()
    /// "Page n" (or the page's label).
    let numberLabel = UILabel()
    /// `...`: a tap opens the page options card, a long press the same options as a menu.
    let menuButton = UIButton(type: .system)
    var onMenu: (() -> Void)?
    let bookmark = SidebarBookmarkButton()
    var index = -1
    var pageID: PageID?
    var pageSize = Size.letter { didSet { setNeedsLayout() } }
    var isCurrent = false {
        didSet {
            ring.isHidden = !isCurrent
            updateAccessibilityValue()
        }
    }
    /// Select Pages mode: a disc in the trailing place instead of the bookmark and `...`.
    let disc = UIImageView()
    var isSelecting = false { didSet { updateSelectionLook() } }
    var isChosen = false { didSet { updateSelectionLook() } }

    private func updateSelectionLook() {
        disc.isHidden = !isSelecting
        menuButton.isHidden = isSelecting
        bookmark.isHidden = isSelecting
        disc.image = NibIcon.image(isChosen ? "checkmark.circle.fill" : "circle")
        disc.tintColor = isChosen ? NibPalette.accent : EditorPalette.ink(0.5)
        disc.backgroundColor = isChosen ? .white : .clear
        updateAccessibilityValue()
    }

    private func updateAccessibilityValue() {
        accessibilityValue = [isCurrent ? "current" : nil, isSelecting && isChosen ? "selected" : nil]
            .compactMap { $0 }.joined(separator: ", ").nilIfEmpty
    }

    var imageFrame: CGRect { imageView.frame }

    override init(frame: CGRect) {
        super.init(frame: frame)
        imageView.contentMode = .scaleToFill
        imageView.backgroundColor = .white
        imageView.layer.cornerRadius = Self.thumbRadius
        imageView.layer.cornerCurve = .continuous
        imageView.clipsToBounds = true
        imageView.layer.borderWidth = 0.5
        ring.layer.borderWidth = Self.ringWidth
        ring.layer.cornerRadius = Self.thumbRadius + Self.ringOutset
        ring.layer.cornerCurve = .continuous
        ring.isHidden = true
        ring.isUserInteractionEnabled = false
        applyColors()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _: UITraitCollection) in self.applyColors() }
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textColor = .label
        titleLabel.lineBreakMode = .byTruncatingTail
        // Secondary text: 5.6:1 on the light panel, 6.0:1 on the dark one.
        numberLabel.font = .systemFont(ofSize: 15)
        numberLabel.textColor = EditorPalette.ink(0.6)
        numberLabel.lineBreakMode = .byTruncatingTail
        var config = UIButton.Configuration.plain()
        config.image = NibIcon.image("ellipsis")
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 17)
        config.baseForegroundColor = EditorPalette.icon
        config.contentInsets = .zero
        menuButton.configuration = config
        // Pointer first (the Mac): the page's options open as a native menu, the right click's, not the touch panel.
        menuButton.showsMenuAsPrimaryAction = InputStyleMode.isPointerFirst
        menuButton.addAction(UIAction { [weak self] _ in
            guard let self, !menuButton.showsMenuAsPrimaryAction else { return }
            onMenu?()
        }, for: .primaryActionTriggered)
        menuButton.accessibilityLabel = "Page Options"
        let icon = HoverShape.Size.icon
        PointerChrome.install(on: menuButton, tooltip: "Page Options",
                              shape: .centered(width: icon, height: icon, corner: HoverShape.Size.iconCorner))
        disc.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 24, weight: .light)
        disc.contentMode = .center
        disc.isHidden = true
        disc.layer.cornerRadius = 13
        disc.clipsToBounds = true
        for v in [imageView, ring, titleLabel, numberLabel, bookmark, menuButton, disc] { contentView.addSubview(v) }
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func applyColors() {
        imageView.layer.borderColor = EditorPalette.ink(0.18).resolvedColor(with: traitCollection).cgColor
        ring.layer.borderColor = NibPalette.accent.cgColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let box = Self.thumbBox, o = Self.thumbOrigin
        let fit = ThumbnailGeometry.frame(page: pageSize, in: box)
        imageView.frame = fit.offsetBy(dx: o.x, dy: o.y)
        let thumb = imageView.frame
        ring.frame = thumb.insetBy(dx: -Self.ringOutset, dy: -Self.ringOutset)
        let midY = o.y + box.height / 2
        // Trailing: `...` 13 pt from the edge, the bookmark before it, both 40 by 44 and centred on the thumbnail.
        menuButton.frame = CGRect(x: bounds.width - 13 - 40, y: midY - 22, width: 40, height: 44)
        bookmark.frame = CGRect(x: menuButton.frame.minX - 40, y: midY - 22, width: 40, height: 44)
        disc.frame = CGRect(x: menuButton.frame.midX - 13, y: midY - 13, width: 26, height: 26)
        // Title and "Page n" as one block centred on the thumbnail, truncating before the bookmark.
        let textX = o.x + box.width + 16
        let textW = max(0, bookmark.frame.minX - 4 - textX)
        let titleH = ceil(titleLabel.font.lineHeight), numberH = ceil(numberLabel.font.lineHeight)
        let top = (midY - (titleH + 2 + numberH) / 2).rounded()
        titleLabel.frame = CGRect(x: textX, y: top, width: textW, height: titleH)
        numberLabel.frame = CGRect(x: textX, y: top + titleH + 2, width: textW, height: numberH)
    }

    func setImage(_ image: UIImage?) {
        imageView.image = image
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        imageView.image = nil
        titleLabel.text = nil
        pageID = nil
        index = -1
        isSelecting = false
        isChosen = false
    }
}

/// A row's bookmark toggle: Nib's bookmark icon, solid violet when the page is bookmarked, an outline in
/// grey when not (3.9:1 on the light panel, 4.7:1 on the dark one). One tap toggles. VoiceOver reads it as
/// a selected button with the value "bookmarked" or "not bookmarked".
final class SidebarBookmarkButton: UIButton {
    var onToggle: (() -> Void)?
    var isOn = false { didSet { if isOn != oldValue { setNeedsUpdateConfiguration() } ; updateAccessibility() } }

    init() {
        super.init(frame: .zero)
        var c = UIButton.Configuration.plain()
        c.contentInsets = .zero
        c.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 20)
        c.automaticallyUpdateForSelection = false
        configuration = c
        configurationUpdateHandler = { [weak self] b in
            guard let self else { return }
            var c = b.configuration
            c?.image = NibIcon.image(isOn ? "bookmark.fill" : "bookmark")
            c?.baseForegroundColor = isOn ? NibPalette.accent : EditorPalette.ink(0.5)
            c?.background.backgroundColor = .clear
            b.configuration = c
            b.alpha = b.isEnabled ? 1 : 0.45
        }
        addAction(UIAction { [weak self] _ in self?.onToggle?() }, for: .primaryActionTriggered)
        accessibilityLabel = "Bookmark"
        let icon = HoverShape.Size.icon
        PointerChrome.install(on: self, tooltip: "Bookmark", shape: .centered(width: icon, height: icon, corner: HoverShape.Size.iconCorner))
        updateAccessibility()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func updateAccessibility() {
        accessibilityValue = isOn ? "bookmarked" : "not bookmarked"
        accessibilityTraits = isOn ? [.button, .selected] : .button
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

/// An imported PDF's own outline (its bookmarks), flattened with levels.
enum PDFOutlineReader {
    nonisolated static func items(_ data: Data) -> [PDFOutlineItem] {
        guard let doc = PDFDocument(data: data), let root = doc.outlineRoot else { return [] }
        var out: [PDFOutlineItem] = []
        func walk(_ node: PDFOutline, level: Int) {
            for i in 0..<node.numberOfChildren {
                guard let child = node.child(at: i), out.count < 2000 else { continue }
                let page = child.destination?.page.map { doc.index(for: $0) }
                out.append(PDFOutlineItem(title: child.label ?? "", level: min(level, 2), pdfPage: page))
                walk(child, level: level + 1)
            }
        }
        walk(root, level: 0)
        return out
    }
}

/// The sidebar colour fading in from clear, over the bottom of the window form's scrolling content.
/// Its colours follow the trait collection.
final class SidebarBottomFade: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }

    override init(frame: CGRect) {
        super.init(frame: frame)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _: UITraitCollection) in self.applyColors() }
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func applyColors() {
        let color = EditorPalette.sidebarAdaptive.resolvedColor(with: traitCollection)
        guard let g = layer as? CAGradientLayer else { return }
        g.colors = [color.withAlphaComponent(0).cgColor, color.cgColor]
        g.locations = [0, 0.85]
    }
}
