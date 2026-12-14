import UIKit
import NibEditing

/// One row of a panel popover (More, Add Page, Rotate Page, Print): an icon, a title,
/// and what the row does. Rows are plain values; the panel is rebuilt from them each time it opens.
struct PanelRow {
    enum Accessory {
        case none
        /// Opens `page` inside the panel (a `>` row).
        case push(() -> PanelPage)
        /// Trailing grey text (`Vertical`, `(1 – 3)`).
        case detail(String)
        case toggle(Bool, (Bool) -> Void)
        /// An inline number field with `placeholder` (Go to Page); `onReturn` gets the text.
        case field(placeholder: String, onReturn: (String) -> Void)
        /// The page card's small thumbnail (More panel).
        case thumbnail(UIImage?, CGSize)
        case checkmark(Bool)
        /// Trailing grey value with an up-down chevron that opens a menu (Scrolling Direction, Sidebar).
        case popup(String, () -> UIMenu)
        /// Small buttons in a row after the title (Rotate's three
        /// turns). At the accessibility text sizes they go on their own line under the title.
        case buttons([PanelButton])
        /// A segmented choice after the title (two-choice settings); it stacks under the title at the largest sizes.
        case segmented([String], selected: Int, (Int) -> Void)
        /// A trailing glyph that says what the row opens (Editor Settings' window).
        case glyph(UIImage?)
        /// A row of tiles instead of a card row (the More panel's Bookmark, Add to Outline, Copy Page, Paste Page).
        /// At the accessibility text sizes each tile becomes an ordinary row.
        case tiles([PanelTile])
    }

    var id: String
    var title: String
    var subtitle: String? = nil
    var image: UIImage? = nil
    var isDestructive = false
    var isEnabled = true
    var accessory: Accessory = .none
    /// Runs after the panel closed (unless `keepsOpen`), so a presented sheet or alert is not blocked.
    var action: (() -> Void)? = nil
    var keepsOpen = false
    /// Taller card row with a bold title (the page card).
    var isCard = false
    /// A centred, full-width button row (Delete Page Items).
    var isButton = false
    /// A row height other than the page's (the board More panel mixes 44 and 50 pt).
    var height: CGFloat? = nil
    /// A title colour other than the default (the blue `View all templates`).
    var textColor: UIColor? = nil
    /// An accessibility identifier other than `panel.<id>` (kept from earlier board panels).
    var accessibilityID: String? = nil
    /// A title size other than 15 pt (`Show Resolved Comments` is 12 pt: its text is 149 pt
    /// wide, as 12 pt system text).
    var fontSize: CGFloat? = nil
    /// The action presents nothing, so it runs in the tap's turn as the panel goes, not after the close (board Add,
    /// a template landed 240 to 420 ms after its row, against Add Page's cards that act at once).
    var actsAtOnce = false
    /// VoiceOver hint (`Can be undone`, `Opens a window`).
    var accessibilityHint: String? = nil
}

/// One tile of a `.tiles` row: an icon over a title. With `isOn` it is a toggle that fills with the accent tint
/// and reads `onTitle` while on (Bookmark / Bookmarked).
struct PanelTile {
    var id: String
    var title: String
    var image: UIImage?
    var isOn: Bool? = nil
    var onTitle: String? = nil
    var isEnabled = true
    /// The tile's VoiceOver name when not its title (a toggle keeps one name for both states).
    var accessibilityLabel: String? = nil
    var action: () -> Void
    /// Runs with the panel open (a toggle redraws in place); otherwise after the panel closed.
    var keepsOpen = false
}

/// One button of a `.buttons` accessory: a short title or an icon.
struct PanelButton {
    var id: String
    var title: String? = nil
    var image: UIImage? = nil
    var accessibilityLabel: String
    var isEnabled = true
    var action: () -> Void
    var keepsOpen = false
}

/// The two looks of a panel. `traced` keeps the measured metrics of the older panels (Add Page, board
/// More, Print); `nib` is Nib's own (the editor More panel): the popover's own 34 pt corner,
/// content inset 12, cards and tiles 22 (nested in the corner), 44 pt rows with 18 pt line icons, 12 pt caps section
/// labels, the popover and card colours of the tool popovers, red #D70015 / #FF6961 for destructive rows.
enum PanelLook { case traced, nib }

@MainActor
enum NibPanelMetrics {
    /// Pointer density on the Mac (`PanelDensityChoice`; `-NibMacTouchPanels YES` keeps the touch sizes), the approved
    /// touch panel on the iPad and the iPhone. The numbers and their reasons: NibKit `PanelDensityMetrics`.
    static let isDense = PanelDensityChoice.isDense(style: InputStyleMode.style, arguments: ProcessInfo.processInfo.arguments)
    static let m: PanelDensityMetrics = isDense ? .pointer : .touch

    static var width: CGFloat { m.width }
    /// The popover's corner as UIKit draws it on iPadOS 27 (a 34 pt continuous mask path on the popover view; read
    /// with lldb in the simulator). A 26 pt radius never reached the screen: `applyPanelRadius` finds no
    /// layer radius to change, so the 14 pt cards sat in a 34 pt corner.
    /// The Mac draws its own panel frame (`PointerPanel`) with the dense corner.
    static var panelRadius: CGFloat { m.panelRadius }
    /// The panel's corner minus its inset, so the corners nest.
    static var cardRadius: CGFloat { m.cardRadius }
    /// A card's corner minus the inset of the controls in its corners (Rotate's turns, the Go to Page field).
    static var controlRadius: CGFloat { m.controlRadius }
    // The spacing scale. Every distance
    // in a Nib-look panel is one of five steps, the values of the design mockup:
    /// 6: a section label in from its card's edge and its line box over the card; inline buttons apart.
    static var tight: CGFloat { m.tight }
    /// 8: tiles apart.
    static var gap: CGFloat { m.gap }
    /// 12: the panel's edge to its cards and tiles on all four sides (`inset`), a card's edge to its trailing control,
    /// a row's icon to its title, and card to card where no label sits between them.
    static var inset: CGFloat { m.inset }
    /// 14: a card's edge to its row icons.
    static var lead: CGFloat { m.lead }
    // Derived from the steps.
    /// The row icons' box (their 18 pt glyph centred in it) and the box of trailing glyphs (chevron, window).
    static var iconBox: CGFloat { m.iconBox }
    /// A card's edge to its row titles and separators: 14 + 20 + 12 = 46.
    static var titleLead: CGFloat { m.titleLead }
    /// Section labels: the panel's edge to the text (12 + 6), and the text's baseline over the card under it (the
    /// 15 pt line box ends 6 over the card, its baseline 3 pt above that).
    static var labelLead: CGFloat { m.labelLead }
    static var labelBaseline: CGFloat { m.labelBaseline }
    /// Card to card across a section label: 12 + 15 (the label's line) + 6.
    static var sectionGap: CGFloat { m.sectionGap }
    /// The panel's top to its first card across a label (12 + 2 + 15 + 6); inner pages the same under their header.
    static var firstLabelBlock: CGFloat { m.firstLabelBlock }
    /// The header of an inner page ("< More", its title in the middle), its row's centre 30 under the panel's top. 49 + the
    /// 35 pt label block puts the first card 84 under the top, as mockup A's Erase by Type page (measured from its source).
    static var backHeader: CGFloat { m.backHeader }
    static var backRowCentre: CGFloat { m.backRowCentre }
    static var rowHeight: CGFloat { m.rowHeight }
    static var tileHeight: CGFloat { m.tileHeight }
    static var tileGap: CGFloat { gap }
    static var iconPoint: CGFloat { m.iconPoint }
    static var tileIconBox: CGFloat { m.tileIconBox }
    /// Type: row titles 15, section labels 12 semibold caps, tile titles 11.5, inline values 14, "180°" 12 semibold.
    static var titlePoint: CGFloat { m.titlePoint }
    static var tilePoint: CGFloat { m.tilePoint }
    static var valuePoint: CGFloat { m.valuePoint }
    static var labelPoint: CGFloat { m.labelPoint }
    /// The inline buttons (Rotate) and the Go to Page field: drawn 36 x 30, tappable 44 x 44.
    static var buttonSize: CGSize { m.buttonSize }
    static var fieldSize: CGSize { m.fieldSize }
    /// Over and under a row's content when it grows past one line.
    static var rowPad: CGFloat { m.rowPad }
    static var switchScale: CGFloat { m.switchScale }
    static let destructive = UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0xFF / 255, green: 0x69 / 255, blue: 0x61 / 255, alpha: 1)
        : UIColor(red: 0xD7 / 255, green: 0x00 / 255, blue: 0x15 / 255, alpha: 1) }
    /// The Bookmarked tile: the accent at a low alpha over the card.
    static let tileOn = UIColor { $0.userInterfaceStyle == .dark
        ? NibPalette.accent.withAlphaComponent(0.28) : NibPalette.accent.withAlphaComponent(0.14) }
    /// The panel's width in `window`: 340, or the window less UIKit's 10 pt popover margin a side in a narrow Split
    /// View (300 at 320; the plan's "less 16" is not reachable, UIKit clamps a popover to 10 pt from each edge).
    static func width(in window: UIWindow?) -> CGFloat {
        guard let w = window?.bounds.width, w > 0 else { return width }
        return min(width, w - 20)
    }
}

struct PanelSection {
    var header: String? = nil
    var footer: String? = nil
    var rows: [PanelRow]
    /// The header's height when it is not the page's (a two-line caption).
    var headerHeight: CGFloat? = nil
    /// From the header's first baseline down to the card under it. Captions sit
    /// 13.5 pt over their card in every panel; the two-line board Add
    /// caption's first line 49.5 pt.
    var headerBaseline: CGFloat = PanelSectionHeader.baselineToCard
}

/// The content of one panel page: a title and sections, plus an optional custom view above them.
struct PanelPage {
    var title: String
    var sections: [PanelSection]
    var headerView: (() -> UIView)? = nil
    /// The largest size; with `fitsContent` the panel ends at its last row.
    var size: CGSize
    var fitsContent = false
    /// A text button at the right of the navigation bar (`Select all`).
    var trailingButton: (title: String, action: () -> Void)? = nil
    /// Plain rows: 50 pt in the More panel (separators 100 px apart at 2x), 55 pt in
    /// Add Page (110 px).
    var rowHeight: CGFloat = 50
    /// The row icons' point size when not the default (16; 18 with `largeIcons`). The
    /// More panel's.
    var iconPointSize: CGFloat? = nil
    /// Add Page's icons are larger and further in (21 pt, centred 31 pt from the card
    /// edge) than the More panel's (18.5 pt, centred 27.75 pt in).
    var largeIcons = false
    /// Space above the first card when the first section has no header. 17 pt in the More
    /// panel (its first card 81 pt under the top); 0 in Rotate Page (64 pt,
    /// the bar alone).
    var topGap: CGFloat = 17
    /// With `fitsContent`, the space under the last card (Add Page 10 pt; Rotate
    /// Page 33 pt).
    var bottomGap: CGFloat = 10
    /// When the first section has a header, from the bar to its card. Root panels 54 pt
    /// (the first card at 241 pt on screen, 54 under the bar); pushed pages 38 (225).
    var firstHeaderHeight: CGFloat = 54
    /// From one card to the next across a section header: 48 pt in More, 54 in
    /// Share and Export.
    var sectionGap: CGFloat = 48
    /// No navigation bar (the page options card has no title).
    var hidesBar = false
    /// From the panel's edge to its cards when not the system's 16 pt (the More
    /// card: 17.5 pt).
    var cardInset: CGFloat? = nil
    /// The cards' corner radius when not the grouped table's (about 26 pt on
    /// iPadOS 26), so it can be the panel's corner minus the card inset.
    var cardRadius: CGFloat? = nil
    /// How far the navigation bar sits lower than UIKit puts it (More: the
    /// title's centre 41 pt under the card's top, UIKit's 31.5).
    var barDrop: CGFloat = 0
    var look: PanelLook = .traced
    /// Already at the Mac's density (`dense`), so it is scaled once.
    var isDense = false
    /// What VoiceOver says when the panel opens (`More, page 1 of 4`).
    var accessibilityLabel: String? = nil
    /// The root view's accessibility identifier (UI tests, `MenuPerf`'s kind).
    var accessibilityID: String? = nil

    /// An older-look page at the Mac's pointer density (`PanelDensityMetrics.scaled`): its rows, gaps, insets and icons
    /// scale with the rows (44 to 32 pt); its type, content and order stay.
    var dense: PanelPage {
        let m = NibPanelMetrics.m
        guard NibPanelMetrics.isDense, look == .traced, !isDense else { return self }
        var page = self
        page.isDense = true
        page.rowHeight = m.scaled(rowHeight, minimum: m.rowHeight)
        page.topGap = m.scaled(topGap)
        page.bottomGap = m.scaled(bottomGap)
        page.firstHeaderHeight = m.scaled(firstHeaderHeight)
        page.sectionGap = m.scaled(sectionGap)
        page.cardInset = m.scaled(cardInset ?? 16)
        page.iconPointSize = iconPointSize.map { m.scaled($0, minimum: m.iconPoint) } ?? m.iconPoint
        page.sections = sections.map { section in
            var section = section
            section.headerHeight = section.headerHeight.map { m.scaled($0) }
            section.headerBaseline = m.scaled(section.headerBaseline)
            section.rows = section.rows.map { row in
                var row = row
                row.height = row.height.map { m.scaled($0, minimum: m.rowHeight) }
                return row
            }
            return section
        }
        return page
    }

    /// A page in Nib's look (`PanelLook.nib`), sized to its rows. `pushed`: a page that slides in under a bar.
    static func nib(title: String, sections: [PanelSection], width: CGFloat = NibPanelMetrics.width,
                    maxHeight: CGFloat = 760, pushed: Bool = false) -> PanelPage {
        var page = PanelPage(title: title, sections: sections, size: CGSize(width: width, height: maxHeight), fitsContent: true)
        page.look = .nib
        page.rowHeight = NibPanelMetrics.rowHeight
        page.iconPointSize = NibPanelMetrics.iconPoint
        page.cardInset = NibPanelMetrics.inset
        page.cardRadius = NibPanelMetrics.cardRadius
        // No system bar on any page: a page that slides in draws its own "< More" header (`PanelController.backTitle`),
        // so the panel's height is always its page's (a bar shown on one page and hidden on the other made UIKit size
        // the panel with the bar on the way back, and move it up over its button).
        page.hidesBar = true
        page.topGap = NibPanelMetrics.inset
        // The same label block on the root and on an inner page (under its header), so a page that slides in starts its
        // first card where the root's would be under the same label.
        page.firstHeaderHeight = NibPanelMetrics.firstLabelBlock
        page.sectionGap = NibPanelMetrics.sectionGap
        page.bottomGap = NibPanelMetrics.inset
        return page
    }
}

/// Dark rounded popovers with grouped rows, built from the system's
/// inset grouped table so it scrolls, reads with VoiceOver and opens in one frame. Pushed pages
/// (`>` rows) slide in with a back button.
final class PanelController: UITableViewController {
    private var page: PanelPage
    /// `page.sections` as shown: at the accessibility text sizes a Nib-look tile row becomes ordinary rows.
    private var shown: [PanelSection]
    weak var presenter: UIViewController?
    /// Nib look: a page that slid in goes back with this title ("< More"), drawn in its own header.
    var backTitle: String?

    init(page: PanelPage) {
        // The Mac: the older-look pages at pointer density too; the Nib look reads its dense metrics itself.
        let page = page.dense
        self.page = page
        self.shown = page.sections
        super.init(style: .insetGrouped)
        title = page.title
        preferredContentSize = page.size
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// What an arrowless panel draws above its page's height (its navigation bar).
    static let arrowlessBar: CGFloat = 63
    /// From an arrowless panel's button to the card's top edge (Share's arrow tip sits about
    /// as close; the More card starts right under the toolbar).
    static let attachedGap: CGFloat = 4

    /// The arrow for a panel from `source`: downward-opening panels from a button in the window's lower half open
    /// upward instead. An `.up` arrow points down at the button; an arrowless panel stays arrowless and stands on its
    /// button (`opensAbove`) at its fitted height, so it keeps its look and no arrow lands on its corner (More sits at
    /// the window's trailing edge).
    static func direction(arrow: UIPopoverArrowDirection, arrowless: Bool,
                          source: UIView) -> (arrow: UIPopoverArrowDirection, arrowless: Bool, opensAbove: Bool) {
        guard arrow == .up || arrowless, let window = source.window,
              source.convert(source.bounds, to: window).midY > window.bounds.midY else { return (arrow, arrowless, false) }
        return arrowless ? (arrow, true, true) : (.down, false, false)
    }

    /// Presents `page` as a popover from `source` (a bar button) over `host`.
    @discardableResult
    static func present(_ page: PanelPage, from source: UIView, in host: UIViewController,
                        arrow: UIPopoverArrowDirection = .up, style: UIUserInterfaceStyle? = nil,
                        arrowless: Bool = false, compactPopover: Bool = false) -> UINavigationController {
        var page = page
        // Settings > Editor > Tool Position: Bottom puts the bar buttons in the window's lower half. A panel that
        // opens downward from there (an up arrow, or arrowless hanging under its button) lands below the window
        // (Add Page's cards at y 924 in an 834 pt window). There it opens upward instead.
        let (arrow, arrowless, opensAbove) = Self.direction(arrow: arrow, arrowless: arrowless, source: source)
        // The page's own width (`PanelPage.nib(width:)`, 340 by default; the library menu 270), never wider than the
        // window allows.
        if page.look == .nib { page.size.width = min(page.size.width, NibPanelMetrics.width(in: source.window)) }
        // An arrowless panel hangs from its button like Share (it may cover the
        // sub-bar), its top edge `attachedGap` under the button. It ends above the window's bottom
        // margin, so UIKit never moves it up over its own button (it scrolls instead).
        // `opensAbove` (`direction`: the editor's More with Tool Position Bottom): the same panel stands on its button
        // instead, its bottom edge `attachedGap` over it, and the room is the room above the button.
        let drop: CGFloat = 0
        if arrowless, let window = source.window {
            let frame = source.convert(source.bounds, to: window)
            // The navigation bar adds about 56 pt above the rows (measured: a 682 pt page drew 745).
            let bar = page.look == .nib && page.hidesBar ? 0 : Self.arrowlessBar
            let room = opensAbove
                ? frame.minY - drop - Self.attachedGap - max(window.safeAreaInsets.top, 10) - 10 - bar
                : window.bounds.height - (frame.maxY + drop + Self.attachedGap) - max(window.safeAreaInsets.bottom, 10) - 10 - bar
            // Never under `PanelFit.minimumHeight`: a button too low for any room gave the page a negative height, and the
            // fit and the shrink to the room fought over it inside one layout (a crash in a full test run).
            page.size.height = PanelFit.maxHeight(page: page.size.height, room: room)
        }
        let root = Self.takePrepared(for: page) ?? PanelController(page: page)
        root.presenter = host
        let nav = PanelNavigationController(rootViewController: root)
        if page.barDrop > 0 { nav.additionalSafeAreaInsets.top = page.barDrop }
        nav.overrideUserInterfaceStyle = style ?? (host as? EditorViewController)?.chromeStyle ?? .dark
        nav.modalPresentationStyle = .popover
        nav.preferredContentSize = page.size
        nav.navigationBar.titleTextAttributes = [.font: UIFont.systemFont(ofSize: 17, weight: .semibold)]
        // The Mac (pointer first): an arrowless panel at the same place; an arrowless one hangs from (or stands on) its
        // button's trailing edge.
        let delegate: UIAdaptivePresentationControllerDelegate = page.look == .nib || compactPopover
            ? PopoverAdaptivity.shared : PopoverInstantDismiss.instant
        var panel = false
        if InputStyleMode.isPointerFirst {
            if arrowless {
                PointerPanel.configure(nav, from: source, edge: .trailing, side: opensAbove ? .above : .below,
                                       gap: drop + Self.attachedGap, delegate: delegate)
                panel = true
            } else {
                panel = PointerPanel.adopt(nav, source: source, arrows: arrow, delegate: delegate)
            }
        }
        if page.look == .nib {
            nav.view.backgroundColor = EditorPalette.popover
            nav.navigationBar.tintColor = NibPalette.accentText
            nav.closesOnEscape = true
            nav.panelRadius = NibPanelMetrics.panelRadius
            if !panel { nav.popoverPresentationController?.backgroundColor = EditorPalette.popover }
            // The whole panel is one group: VoiceOver names it (`More, page 1 of 4`), UI tests find it by its id on
            // the root page and on the pages that slide in.
            nav.view.accessibilityContainerType = .semanticGroup
            if let label = page.accessibilityLabel { nav.view.accessibilityLabel = label }
            if let id = page.accessibilityID { nav.view.accessibilityIdentifier = id }
        }
        if !panel, let pop = nav.popoverPresentationController {
            pop.sourceView = source
            pop.sourceRect = source.bounds
            pop.permittedArrowDirections = arrow
            // An outside tap closes at once. The Nib look also stays a popover in a compact
            // width (a narrow Split View), where UIKit would otherwise show it as a sheet over its button.
            // `compactPopover`: a page of the older look that asks for the same (the board's Add and More:
            // at 320 pt they became a sheet over the whole bar with no way to close it).
            pop.delegate = page.look == .nib || compactPopover ? PopoverAdaptivity.shared : PopoverInstantDismiss.instant
            // A button at the window's trailing edge (More) put the arrow on the
            // popover's rounded corner, a malformed wedge (iPadOS 27 ignores `popoverLayoutMargins`,
            // so the card cannot run past the arrow). There the panel has no
            // arrow: an arrowless popover is centred on its source point, so the point sits half the
            // panel below the button, and its top is 8 pt under it; the window margin keeps it inside.
            if arrowless {
                pop.permittedArrowDirections = []
                let half = (page.size.height + Self.arrowlessBar) / 2
                pop.sourceRect = CGRect(x: source.bounds.maxX - page.size.width / 2,
                                        y: opensAbove ? source.bounds.minY - drop - Self.attachedGap - half
                                                      : source.bounds.maxY + drop + Self.attachedGap + half,
                                        width: 1, height: 1)
                // The card keeps this top edge (its bottom edge when it opens above) while pages
                // push and pop in it.
                nav.anchor = source
                nav.anchorGap = drop + Self.attachedGap
                nav.opensAbove = opensAbove
                // Study set More: a bar-less panel that fits its rows is centred on its fitted
                // height once that is known (on the page's largest size it opened 140 pt low).
                if page.hidesBar && page.fitsContent { root.arrowlessSource = source }
            }
        }
        var top = host
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        PopoverMotion.present(nav, on: top)
        return nav
    }

    /// Popover first frame (the field log: More took 73 ms from presenting to laid out): a root page built
    /// and laid out at idle (`MenuWarmup`, the More panel), which the next `present` of a page with the same id takes
    /// instead of building its table and cells at the tap. It is filled with the page as it is at the tap (`reload`).
    /// DEBUG `-NibPanelPrepareOff`: never (paired timings).
    private static var prepared: PanelController?
    #if DEBUG
    static let prepareOff = ProcessInfo.processInfo.arguments.contains("-NibPanelPrepareOff")
    #else
    static let prepareOff = false
    #endif

    /// Builds and lays out `page` (a Nib-look root page with an id) out of sight for its next `present`.
    static func prepare(_ page: PanelPage, style: UIUserInterfaceStyle, in window: UIWindow?) {
        guard !prepareOff, page.look == .nib, page.accessibilityID != nil else { return }
        var page = page
        page.size.width = min(page.size.width, NibPanelMetrics.width(in: window))
        let panel = PanelController(page: page)
        panel.overrideUserInterfaceStyle = style
        panel.view.frame = CGRect(origin: .zero, size: page.size)
        panel.view.layoutIfNeeded()
        prepared = panel
    }

    /// The prepared page for `page` (same id and width), filled with `page`; it is taken once.
    private static func takePrepared(for page: PanelPage) -> PanelController? {
        guard let panel = prepared, let id = page.accessibilityID, panel.page.accessibilityID == id,
              abs(panel.page.size.width - page.size.width) < 0.5 else { return nil }
        prepared = nil
        panel.overrideUserInterfaceStyle = .unspecified
        panel.preferredContentSize = page.size
        panel.reload(page)
        return panel
    }

    /// Rebuilds the rows (a toggle or the page changed while open).
    func reload(_ page: PanelPage) {
        let page = page.dense
        self.page = page
        shown = Self.shownSections(page, traits: traitCollection)
        title = page.title
        installHeader()
        installTrailingButton()
        tableView.reloadData()
    }

    private func installTrailingButton() {
        guard let button = page.trailingButton else { navigationItem.rightBarButtonItem = nil; return }
        let item = UIBarButtonItem(title: button.title, primaryAction: UIAction { _ in button.action() })
        item.accessibilityIdentifier = "panel.trailing"
        navigationItem.rightBarButtonItem = item
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = page.look == .nib ? EditorPalette.popover : EditorPalette.panel
        tableView.register(PanelCardCell.self, forCellReuseIdentifier: "row")
        tableView.register(PanelTilesCell.self, forCellReuseIdentifier: PanelTilesCell.reuseID)
        tableView.register(PanelInlineCell.self, forCellReuseIdentifier: PanelInlineCell.reuseID)
        if page.look == .nib {
            shown = Self.shownSections(page, traits: traitCollection)
            tableView.estimatedRowHeight = NibPanelMetrics.rowHeight
            // No footer room under a card: the grouped table's own 17.5 pt between sections made a gap without a label
            // 18.5 pt instead of the scale's 12. Every gap is the header's height alone.
            tableView.sectionFooterHeight = 0
            tableView.estimatedSectionFooterHeight = 0
            // Keyboard: Tab moves between the tiles row and each card (focus groups), the arrows inside one.
            tableView.allowsFocus = true
            tableView.remembersLastFocusedIndexPath = true
            // A root page's id is the whole panel's (`present`); a page that slides in keeps its own.
            if let id = page.accessibilityID, backTitle != nil { view.accessibilityIdentifier = id }
            registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (panel: PanelController, _: UITraitCollection) in
                panel.reload(panel.page)
            }
        }
        tableView.register(PanelSectionHeader.self, forHeaderFooterViewReuseIdentifier: PanelSectionHeader.reuseID)
        tableView.keyboardDismissMode = .onDrag
        tableView.sectionHeaderTopPadding = 0
        if let inset = page.cardInset {
            viewRespectsSystemMinimumLayoutMargins = false
            tableView.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: inset, bottom: 0, trailing: inset)
        }
        installHeader()
        installTrailingButton()
        if NibPanelMetrics.isDense {
            tableView.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hoverRow(_:))))
        }
    }

    // MARK: Hover (the Mac's dense panels)

    /// The row under the pointer that can be chosen; it shows the toolbar's hover fill, as a row in the app's own menus.
    private var hoveredRow: IndexPath?

    @objc private func hoverRow(_ g: UIHoverGestureRecognizer) {
        var hit: IndexPath?
        if g.state == .began || g.state == .changed, let ip = tableView.indexPathForRow(at: g.location(in: tableView)),
           tableView(tableView, shouldHighlightRowAt: ip) {
            hit = ip
        }
        guard hit != hoveredRow else { return }
        if let old = hoveredRow, let cell = tableView.cellForRow(at: old) { Self.showHover(false, in: cell) }
        hoveredRow = hit
        if let hit, let cell = tableView.cellForRow(at: hit) { Self.showHover(true, in: cell) }
    }

    override func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        guard NibPanelMetrics.isDense else { return }
        Self.showHover(indexPath == hoveredRow, in: cell)
    }

    private static let hoverTag = 0x4E_4248

    /// The fill sits over the row's background and under its content (the card's corners clip it).
    private static func showHover(_ on: Bool, in cell: UITableViewCell) {
        var fill = cell.subviews.first { $0.tag == hoverTag }
        if fill == nil, on {
            let v = UIView(frame: cell.bounds)
            v.tag = hoverTag
            v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            v.isUserInteractionEnabled = false
            v.isAccessibilityElement = false
            v.backgroundColor = PointerChrome.hoverFill
            cell.insertSubview(v, belowSubview: cell.contentView)
            fill = v
        }
        fill?.isHidden = !on
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(page.hidesBar, animated: false)
        applyFittedSize()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        defer { lockScrollWhenEverythingShows() }
        guard page.fitsContent, view.window != nil, transitionCoordinator == nil,
              navigationController?.transitionCoordinator == nil else { return }
        applyFittedSize()
    }

    /// A panel sized to its content scrolled by the grouped table's footer margin
    /// (Share and Export moved 28 pt, with a scroll indicator, for nothing). While the last row (or the
    /// last footer) shows in full, the table does not scroll; a panel the screen cut short still does.
    private func lockScrollWhenEverythingShows() {
        guard page.fitsContent, let last = shown.indices.last, !shown[last].rows.isEmpty else { return }
        let rect = shown[last].footer == nil
            ? tableView.rectForRow(at: IndexPath(row: shown[last].rows.count - 1, section: last))
            : tableView.rectForFooter(inSection: last)
        if page.look == .nib {
            // Scrolled to the end, the last card ends `inset` over the panel's bottom like every other edge (the table's own
            // space under its last row left 20).
            let under = tableView.contentSize.height - rect.maxY
            let system = tableView.adjustedContentInset.bottom - tableView.contentInset.bottom
            let want = NibPanelMetrics.inset - under - system
            if abs(tableView.contentInset.bottom - want) > 0.5 { tableView.contentInset.bottom = want }
        }
        let inset = tableView.adjustedContentInset
        let visible = page.look == .nib
            ? tableView.bounds.height - inset.top - NibPanelMetrics.inset
            : tableView.bounds.height - inset.top - inset.bottom
        let fits = rect.maxY <= visible + 0.5
        if tableView.isScrollEnabled == fits {
            tableView.isScrollEnabled = !fits
            tableView.showsVerticalScrollIndicator = !fits
        }
        if fits, abs(tableView.contentOffset.y + inset.top) > 0.5 {
            tableView.contentOffset.y = -inset.top
        }
    }

    /// The navigation controller sizes the popover from its own preferred size, and on a push or a
    /// child change from the child's preferred size plus its bar (64 pt on iPadOS 26). Giving the
    /// child the target minus the bar and the navigation controller the target keeps both rules on
    /// the same height (measured: Share and Export 262, Print 191, as fitted).
    /// The button of an arrowless, bar-less panel whose anchor follows its fitted height.
    weak var arrowlessSource: UIView?
    /// The Mac's dense panels: how much more than the bar the navigation controller adds to a root page (`applyFittedSize`).
    private var macNavExtra: CGFloat = 0

    private func applyFittedSize() {
        let size = fittedSize()
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-NibPanelLog") {
            NSLog("[NibPanel] fit %@ %.1f root %d nav %.1f self %.1f room %.1f", page.title, size.height,
                  navigationController?.viewControllers.first === self ? 1 : 0,
                  navigationController?.preferredContentSize.height ?? -1, preferredContentSize.height,
                  (navigationController as? PanelNavigationController)?.roomAtAnchor ?? -1)
        }
        #endif
        if let source = arrowlessSource, page.fitsContent, let pop = navigationController?.popoverPresentationController {
            let drop: CGFloat = 0
            let above = (navigationController as? PanelNavigationController)?.opensAbove == true
            let rect = CGRect(x: source.bounds.maxX - size.width / 2,
                              y: above ? source.bounds.minY - drop - Self.attachedGap - size.height / 2
                                       : source.bounds.maxY + drop + Self.attachedGap + size.height / 2,
                              width: 1, height: 1)
            if abs(pop.sourceRect.midY - rect.midY) > 0.5 {
                pop.sourceRect = rect
                pop.containerView?.setNeedsLayout()
            }
        }
        guard page.fitsContent else {
            navigationController?.preferredContentSize = size
            preferredContentSize = size
            return
        }
        let bar = page.hidesBar ? 0 : navigationController?.navigationBar.frame.maxY ?? 0
        guard let nav = navigationController, nav.viewControllers.first !== self else {
            // The Mac's dense panels (a root page with its bar): the navigation controller reads back a set height plus
            // 54 pt (measured, Add Page), and the popover takes that, so the card ended 54 pt over the panel's
            // bottom. Measured at the first set, both then get that much less. The touch panels fit once, before the bar
            // is laid out, and stay as they were; on the iPad the read-back matches and nothing changes.
            let measures = NibPanelMetrics.isDense && page.look == .traced && bar > 0
            var target = CGSize(width: size.width, height: max(60 + bar, size.height - macNavExtra))
            var child = CGSize(width: size.width, height: max(60, target.height - bar))
            if abs(child.height - preferredContentSize.height) > 0.5 { preferredContentSize = child }
            if let nav = navigationController, abs(nav.preferredContentSize.height - size.height) > 0.5 {
                nav.preferredContentSize = target
                let extra = nav.preferredContentSize.height - target.height
                if measures, macNavExtra == 0, extra > 0.5 {
                    macNavExtra = extra
                    target.height = max(60 + bar, size.height - extra)
                    child.height = max(60, target.height - bar)
                    preferredContentSize = child
                    nav.preferredContentSize = target
                }
            }
            return
        }
        // A pushed page. Here the navigation controller reports (and the popover takes) the
        // value set on it plus the bar (measured on iPadOS 27: 282 set read back as 346, 247 as
        // 311), so both get the target minus the bar.
        let child = CGSize(width: size.width, height: max(60, size.height - bar))
        if abs(child.height - preferredContentSize.height) > 0.5 { preferredContentSize = child }
        if abs(nav.preferredContentSize.height - size.height) > 0.5 { nav.preferredContentSize = child }
    }

    /// `PanelSlide`: the page that slides in fits its rows now, laid out at `frame` (its place in the card), so the card
    /// takes its new height as the slide starts instead of after it (a pushed page's later layouts skip the fit while
    /// the transition runs, and the card then jumped at the slide's end).
    func fitBeforeSlide(in frame: CGRect) {
        guard page.fitsContent else { return }
        view.frame = frame
        view.layoutIfNeeded()
        applyFittedSize()
    }

    /// `page.size`, or as tall as the rows plus the navigation bar when the page fits its content.
    private func fittedSize() -> CGSize {
        guard page.fitsContent, isViewLoaded else { return page.size }
        tableView.layoutIfNeeded()
        let bar = page.hidesBar ? 0 : navigationController?.navigationBar.frame.height ?? 50
        // The panel ends 10 pt under the last card (20 px at 2x), not after the grouped
        // table's footer margin; a section footer text still shows in full.
        var height = tableView.contentSize.height + bar + 12
        if let nav = navigationController?.view, let last = shown.indices.last,
           !shown[last].rows.isEmpty {
            // Measured from the popover's own top, so bar heights and safe areas need no guessing.
            let rect = shown[last].footer == nil
                ? tableView.rectForRow(at: IndexPath(row: shown[last].rows.count - 1, section: last))
                : tableView.rectForFooter(inSection: last)
            let scrolled = tableView.contentOffset.y + tableView.adjustedContentInset.top
            height = tableView.convert(rect, to: nav).maxY + scrolled + page.bottomGap
            // A pushed page is sized in `viewWillAppear`, before its rows sit under the bar
            // (Rotate Page came out 63 pt too tall): the bar plus the rows' own content position.
            if let navController = navigationController, navController.viewControllers.first !== self {
                height = (page.hidesBar ? 0 : navController.navigationBar.frame.maxY) + rect.maxY + page.bottomGap
            }
        }
        // One rule with the shrink in `keepTop` (`PanelFit`), so the two never undo each other.
        let panel = navigationController as? PanelNavigationController
        return CGSize(width: page.size.width,
                      height: PanelFit.height(content: height, maxHeight: page.size.height, room: panel?.roomAtAnchor, cap: panel?.fitCap))
    }

    private func installHeader() {
        guard isViewLoaded else { return }
        if page.look == .nib, let back = backTitle {
            tableView.tableHeaderView = nibBackHeader(back: back, width: page.size.width)
            return
        }
        guard let make = page.headerView else {
            // The first card starts 81 pt under the popover's top edge; the grouped table
            // alone puts it at 64 pt.
            let width = page.size.width
            tableView.tableHeaderView = shown.first?.header == nil && page.topGap > 0
                ? UIView(frame: CGRect(x: 0, y: 0, width: width, height: page.topGap)) : nil
            return
        }
        let v = make()
        let width = page.size.width
        let size = v.systemLayoutSizeFitting(CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                                             withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        v.frame = CGRect(x: 0, y: 0, width: width, height: size.height)
        tableView.tableHeaderView = v
    }

    /// A Nib-look section label's widest line: the table less the label's inset on both sides.
    static func nibLabelWidth(tableWidth: CGFloat) -> CGFloat { max(40, tableWidth - 2 * NibPanelMetrics.labelLead) }

    // MARK: Table

    override func numberOfSections(in tableView: UITableView) -> Int { shown.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        shown[section].rows.count
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        shown[section].footer
    }

    /// Nib's own header view, so the caption sits in the same place at every system
    /// Text Size. The system header placed its text by its own margins: 5 pt low with the bottom of
    /// the descenders cut at Small, 15 pt low for the board Add caption.
    override func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        let s = shown[section]
        guard let text = s.header else { return nil }
        let view = tableView.dequeueReusableHeaderFooterView(withIdentifier: PanelSectionHeader.reuseID) as? PanelSectionHeader
            ?? PanelSectionHeader(reuseIdentifier: PanelSectionHeader.reuseID)
        if page.look == .nib {
            let scale = UIFontMetrics(forTextStyle: .caption1).scaledValue(for: 100, compatibleWith: traitCollection) / 100
            view.configure(text: text, baselineToCard: NibPanelMetrics.labelBaseline * scale, nib: true)
        } else {
            view.configure(text: text, baselineToCard: s.headerBaseline)
        }
        return view
    }

    /// Section footers are 12 pt grey on one line (`These settings apply to all
    /// other documents.` is 250 pt wide, as 12 pt system text; the default 13 pt wrapped).
    override func tableView(_ tableView: UITableView, willDisplayFooterView view: UIView, forSection section: Int) {
        guard let footer = view as? UITableViewHeaderFooterView, let text = shown[section].footer else { return }
        var c = footer.defaultContentConfiguration()
        c.text = text
        c.textProperties.font = .systemFont(ofSize: 12)
        c.textProperties.color = .secondaryLabel
        footer.contentConfiguration = c
    }

    /// The header fills the space between two cards except what the inset grouped table
    /// adds of its own (`PanelSectionHeader.tableGap`, measured 17.5 at Small and Large).
    override func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        let s = shown[section]
        if let h = s.headerHeight { return h }
        if page.look == .nib {
            // Nib look: the label's size follows the text size, and so does the room for it.
            let scale = UIFontMetrics(forTextStyle: .caption1).scaledValue(for: 100, compatibleWith: traitCollection) / 100
            guard let header = s.header else {
                // No footer room in the Nib look (`sectionFooterHeight` 0), so the header is the whole gap.
                return section == 0 ? .leastNonzeroMagnitude : NibPanelMetrics.inset
            }
            // A label that wraps at the larger sizes ("QUICK / SETTINGS") gets the room of its lines, so its last line
            // keeps the label's distance over the card instead of running into it.
            let font = UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .systemFont(ofSize: NibPanelMetrics.labelPoint,
                                                                                         weight: .semibold),
                                                                         compatibleWith: traitCollection)
            let width = Self.nibLabelWidth(tableWidth: tableView.bounds.width)
            let text = NSAttributedString(string: header.uppercased(), attributes: [.font: font, .kern: 0.4])
            let lines = text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                          options: [.usesLineFragmentOrigin], context: nil).height
            let extra = max(0, ceil(lines - font.lineHeight))
            return section == 0 ? page.firstHeaderHeight * scale + extra
                : NibPanelMetrics.sectionGap * scale + extra
        }
        // Without a header: nothing over the first card (the custom header view made UIKit's
        // automatic height 18.5 pt there), 20 pt between cards after it (148: Delete Page Items).
        guard s.header != nil else { return section == 0 ? .leastNonzeroMagnitude : 20 - PanelSectionHeader.tableGap }
        return section == 0 ? page.firstHeaderHeight : page.sectionGap - PanelSectionHeader.tableGap
    }

    override func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat {
        // Nib look: no footer room under a card without footer text, so every gap is the scale's (a card without a label
        // under it ended 20 pt over the next card).
        if page.look == .nib, shown[section].footer == nil { return .leastNonzeroMagnitude }
        let next = section + 1
        let headed = next < shown.count && shown[next].header != nil
        return shown[section].footer == nil && headed ? .leastNonzeroMagnitude : UITableView.automaticDimension
    }

    override func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        if let h = row(indexPath).height { return h }
        if page.look == .nib {
            // Fixed at the standard sizes so nothing moves between opens; grows with the larger text sizes.
            let large = traitCollection.preferredContentSizeCategory > .extraExtraLarge
            if case .tiles = row(indexPath).accessory {
                return large ? UITableView.automaticDimension : NibPanelMetrics.tileHeight
            }
            return large ? UITableView.automaticDimension : NibPanelMetrics.rowHeight
        }
        return row(indexPath).isCard ? NibPanelMetrics.m.scaled(68) : row(indexPath).id.hasPrefix("presentation.mirror") ? UITableView.automaticDimension : page.rowHeight
    }

    private func row(_ ip: IndexPath) -> PanelRow { shown[ip.section].rows[ip.row] }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let r = row(indexPath)
        if page.look == .nib { return nibCell(r, at: indexPath) }
        let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
        var c = UIListContentConfiguration.subtitleCell()
        c.text = r.title
        c.secondaryText = r.subtitle
        c.image = r.image
        // At 2x: icons 37 px (18.5 pt) centred 55.5 px in from the card edge, row text
        // 15 pt (its widths are 0.90 of 17 pt text), starting 111 px in.
        let touchIcon: (point: CGFloat, box: CGFloat, gap: CGFloat) = page.largeIcons ? (18, 30, 8) : (16, 23.5, 15)
        let m = NibPanelMetrics.m
        // The Mac's dense rows: the icon box, the gap and the cell's own top and bottom margins shrink with the row, so
        // the list content view does not shrink the icon and the text to fit a 32 to 40 pt row.
        let icon = page.isDense ? (point: touchIcon.point, box: m.scaled(touchIcon.box, minimum: m.iconBox),
                                   gap: m.scaled(touchIcon.gap, minimum: m.inset)) : touchIcon
        if page.isDense {
            c.directionalLayoutMargins.top = m.rowPad
            c.directionalLayoutMargins.bottom = m.rowPad
        }
        // No weight here: a Nib icon keeps its hairline master, a keep-native symbol its light weight.
        c.imageProperties.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: page.iconPointSize ?? icon.point)
        // With `iconPointSize` the image may be larger than the box (it stays centred on the box), so the
        // box does not shrink it back.
        let cap = page.iconPointSize.map { max(icon.box, $0 * 1.5) } ?? icon.box
        c.imageProperties.maximumSize = CGSize(width: cap, height: cap)
        c.imageProperties.reservedLayoutSize = CGSize(width: icon.box, height: icon.box)
        c.imageToTextPadding = icon.gap
        c.textToSecondaryTextVerticalPadding = 5
        c.textProperties.font = r.isCard ? .systemFont(ofSize: 17, weight: .semibold) : .systemFont(ofSize: r.fontSize ?? 15)
        // A phone's panel (355 pt at 375): a long title beside a switch shrinks a little instead of ending in "..."
        // ("Show Resolved Comments"); titles that fit keep their size.
        c.textProperties.adjustsFontSizeToFitWidth = true
        c.textProperties.minimumScaleFactor = 0.78
        c.secondaryTextProperties.color = .secondaryLabel
        c.secondaryTextProperties.font = .systemFont(ofSize: 15)
        let red = UIColor.systemRed
        c.textProperties.color = r.isDestructive ? red : (r.isEnabled ? (r.textColor ?? .label) : .tertiaryLabel)
        c.imageProperties.tintColor = r.isDestructive ? red : (r.isEnabled ? .label : .tertiaryLabel)
        if r.isButton {
            c.textProperties.alignment = .center
            c.image = nil
        }
        cell.contentConfiguration = c
        cell.backgroundColor = EditorPalette.panelRow
        (cell as? PanelCardCell)?.cardRadius = page.cardRadius
        cell.accessoryView = nil
        cell.accessoryType = .none
        cell.selectionStyle = r.isEnabled ? .default : .none
        cell.accessibilityIdentifier = r.accessibilityID ?? "panel.\(r.id)"
        cell.accessibilityTraits = r.isEnabled ? .button : [.button, .notEnabled]
        switch r.accessory {
        case .none: break
        case .push: cell.accessoryType = .disclosureIndicator
        case .checkmark(let on): cell.accessoryType = on ? .checkmark : .none
        case .detail(let text):
            let label = UILabel()
            label.text = text
            label.textColor = .secondaryLabel
            label.font = .systemFont(ofSize: 15)
            label.sizeToFit()
            cell.accessoryView = label
        case .toggle(let on, let changed):
            let toggle = UISwitch()
            toggle.isOn = on
            toggle.isEnabled = r.isEnabled
            toggle.accessibilityIdentifier = "panel.\(r.id).switch"
            toggle.addAction(UIAction { [weak toggle] _ in changed(toggle?.isOn ?? false) }, for: .valueChanged)
            if NibPanelMetrics.switchScale == 1 {
                cell.accessoryView = toggle
            } else {
                let box = PanelSwitchBox(toggle)
                box.frame = CGRect(origin: .zero, size: box.intrinsicContentSize)
                cell.accessoryView = box
            }
            cell.selectionStyle = .none
        case .field(let placeholder, let onReturn):
            let field = PanelField(frame: CGRect(x: 0, y: 0, width: 96, height: 34))
            field.placeholder = placeholder
            field.textAlignment = .right
            field.keyboardType = .numbersAndPunctuation
            field.returnKeyType = .go
            field.textColor = .label
            field.isEnabled = r.isEnabled
            field.accessibilityIdentifier = "panel.\(r.id).field"
            // Return jumps behind the panel and keeps the panel and keyboard open.
            field.onReturn = { text in onReturn(text) }
            cell.accessoryView = field
            cell.selectionStyle = .none
        case .popup(let value, let menu):
            var c = UIButton.Configuration.plain()
            var t = AttributedString(value)
            t.font = .systemFont(ofSize: 15)
            c.attributedTitle = t
            c.image = NibIcon.image("chevron.up.chevron.down")
            c.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 11, weight: .light)
            c.imagePlacement = .trailing
            c.imagePadding = 5
            c.baseForegroundColor = .secondaryLabel
            c.contentInsets = .zero
            let b = UIButton(configuration: c)
            b.showsMenuAsPrimaryAction = true
            b.menu = UIMenu(children: [UIDeferredMenuElement.nibUncached { done in done(menu().children) }])
            b.isEnabled = r.isEnabled
            b.accessibilityIdentifier = "panel.\(r.id).popup"
            b.sizeToFit()
            cell.accessoryView = b
            cell.selectionStyle = .none
        case .buttons, .segmented, .glyph, .tiles:
            break  // Nib look only (`nibCell`)
        case .thumbnail(let image, let size):
            let v = UIImageView(image: image)
            v.frame = CGRect(origin: .zero, size: size)
            v.contentMode = .scaleAspectFit
            v.layer.cornerRadius = 3
            v.clipsToBounds = true
            v.backgroundColor = .white
            cell.accessoryView = v
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
        let r = row(indexPath)
        switch r.accessory {
        case .toggle: return page.look == .nib && r.isEnabled
        case .field, .popup, .buttons, .segmented, .tiles: return false
        default: return r.isEnabled && (r.action != nil || isPush(r))
        }
    }

    private func isPush(_ r: PanelRow) -> Bool {
        if case .push = r.accessory { true } else { false }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let r = row(indexPath)
        guard r.isEnabled else { return }
        // Nib look: the whole switch row flips its switch (a bigger target, and VoiceOver's double tap).
        if page.look == .nib, case .toggle = r.accessory {
            (tableView.cellForRow(at: indexPath) as? PanelInlineCell)?.flipSwitch()
            return
        }
        if case .push(let make) = r.accessory {
            var made = make()
            // A page that slides in keeps the panel's width (Share opened 26 pt narrower in a 320 pt window).
            if page.look == .nib, made.look == .nib { made.size.width = page.size.width }
            let next = PanelController(page: made)
            if page.look == .nib { next.backTitle = page.title }
            next.presenter = presenter
            navigationController?.pushViewController(next, animated: true)
            return
        }
        guard let action = r.action else { return }
        if r.keepsOpen {
            Self.noteRow(r.id, panel: page.title, since: CACurrentMediaTime(), outcome: "kept")
            return action()
        }
        dismissPanel(r, then: action)
    }

    /// Runs a tile's, button's or field's action (Nib look) with the panel open (`keepsOpen`) or as the panel closes,
    /// with the same field events as a row (`id` names it).
    func perform(_ action: @escaping () -> Void, keepsOpen: Bool, id: String) {
        if keepsOpen {
            Self.noteRow(id, panel: page.title, since: CACurrentMediaTime(), outcome: "kept")
            return action()
        }
        dismissPanel(PanelRow(id: id, title: ""), then: action)
    }

    #if DEBUG
    /// Board Add: ms from the last row tap that closes its panel to the row's action (-1: not run yet).
    static var probeActMs: Double = -1
    #endif

    /// Field log (board Add: the log had panel opens but no taps on their rows): one `panelRow` event per row
    /// whose action ran, with the panel's title and the row's id (fixed strings, never content) and the ms from the tap.
    static func noteRow(_ id: String, panel: String, since tapped: CFTimeInterval, outcome: String) {
        let ms = (CACurrentMediaTime() - tapped) * 1000
        #if DEBUG
        probeActMs = ms
        #endif
        FieldPerf.emit("panelRow", ["panel": panel, "row": id, "ms": (ms * 10).rounded() / 10, "outcome": outcome])
    }

    /// Closes the panel and runs the row's action: after the close (its completion, about 250 ms later: UIKit's tint
    /// animators hold the dismissal, and a sheet or alert presented before that is lost), or, for a row that presents
    /// nothing (`actsAtOnce`), in the same turn as the close, as Add Page's cards do (`AddPagePanel.closeThen`).
    private func dismissPanel(_ r: PanelRow, then action: @escaping () -> Void) {
        let tapped = CACurrentMediaTime()
        let title = page.title, id = r.id
        let act = { (outcome: String) in Self.noteRow(id, panel: title, since: tapped, outcome: outcome); action() }
        #if DEBUG
        Self.probeActMs = -1
        #endif
        guard let host = navigationController?.presentingViewController else { return act("closed") }
        // As the Add Page cards: after the non-animated close UIKit kept the popover on screen while a page landing that
        // the row started ran; its container goes now and only the 90 ms picture fades over the page (act before
        // dismiss). An animated close (DEBUG system motion) keeps it.
        let shown = host.presentedViewController
        let container = shown.flatMap { PopoverMotion.isNibPopover($0) && !PopoverMotion.systemMotion
            ? $0.presentationController?.containerView : nil }
        if r.actsAtOnce {
            PopoverMotion.dismiss(host)
            container?.isHidden = true
            act("atOnce")
        } else {
            PopoverMotion.dismiss(host) { act("closed") }
            container?.isHidden = true
        }
    }
}

/// The navigation stack of a panel. An arrowless panel is placed by UIKit centred
/// on a source point, so a push that changes the card's height moved its top edge up or down (Rotate
/// Page shrank the More card around its middle). Here the card keeps its top edge `anchorGap` under
/// its button: after every layout the source point moves by however far the top drifted, and the
/// height change animates downward only, in step with the push.
final class PanelNavigationController: UINavigationController, UINavigationControllerDelegate {
    weak var anchor: UIView?
    var anchorGap: CGFloat = 0
    /// The card stands on its button instead (the editor's More with Tool Position Bottom): it keeps its bottom edge
    /// `anchorGap` over the button, and its room is the room above it.
    var opensAbove = false
    /// Nib look: Esc and Cmd-period go back from an inner page, or close the panel.
    var closesOnEscape = false
    /// Runs once the panel has closed (the More panel prepares its next root page, `PanelController.prepare`).
    var onClosed: (() -> Void)?

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard isBeingDismissed || presentingViewController == nil, let closed = onClosed else { return }
        onClosed = nil
        closed()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // Every panel's pushes slide on Nib's timing (`PanelSlide`), not only the Nib look's.
        delegate = self
    }
    /// Nib look: the popover's corner radius (`NibPanelMetrics.panelRadius`, so the cards nest 12 pt in).
    var panelRadius: CGFloat?
    /// Nib look: the tallest the panel fitted under its button (learned when UIKit had to move it up); pages fit to it.
    var fitCap: CGFloat?

    override var canBecomeFirstResponder: Bool { closesOnEscape }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if closesOnEscape { becomeFirstResponder() }
        if let label = view.accessibilityLabel { UIAccessibility.post(notification: .screenChanged, argument: label) }
    }

    override var keyCommands: [UIKeyCommand]? {
        guard closesOnEscape else { return super.keyCommands }
        let escape = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(closeOrBack))
        escape.wantsPriorityOverSystemBehavior = true
        let period = UIKeyCommand(input: ".", modifierFlags: .command, action: #selector(closeOrBack))
        return (super.keyCommands ?? []) + [escape, period]
    }

    /// VoiceOver's escape gesture: back from an inner page, or close.
    override func accessibilityPerformEscape() -> Bool {
        guard closesOnEscape else { return super.accessibilityPerformEscape() }
        closeOrBack()
        return true
    }

    @objc func closeOrBack() {
        if viewControllers.count > 1 {
            popViewController(animated: true)
            return
        }
        guard let host = presentingViewController, !isBeingDismissed else { return }
        PopoverMotion.closing(self)
        host.dismiss(animated: false)
    }

    /// Inner pages slide on Nib's timing (`PanelSlide`); Reduce Motion: they cross-fade instead.
    func navigationController(_ navigationController: UINavigationController, animationControllerFor operation: UINavigationController.Operation,
                              from fromVC: UIViewController, to toVC: UIViewController) -> (any UIViewControllerAnimatedTransitioning)? {
        PanelSlide.animator(for: navigationController, operation: operation)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        applyPanelRadius()
        keepTop()
        #if DEBUG
        // UI tests read where the panel is and why (its sizes and the room under its button) without touching it.
        // `-NibPanelDrift` writes its reading once at 1.2 s; a later layout keeps it.
        if closesOnEscape, let w = view.window, !(view.accessibilityValue ?? "").hasPrefix("drift=") {
            let f = view.convert(view.bounds, to: w)
            view.accessibilityValue = String(format: "y=%.1f;h=%.1f;navPref=%.1f;topPref=%.1f;room=%.1f;pages=%d;src=%.1f",
                                             f.minY, f.height, preferredContentSize.height, topViewController?.preferredContentSize.height ?? -1,
                                             roomAtAnchor ?? -1, viewControllers.count, popoverPresentationController?.sourceRect.midY ?? -1)
        }
        #endif
    }

    /// The popover rounds its own container; its corner becomes `panelRadius`.
    private func applyPanelRadius() {
        guard let r = panelRadius else { return }
        var v: UIView? = view
        for _ in 0..<4 {
            guard let current = v else { break }
            if current.layer.cornerRadius > 0.5, abs(current.layer.cornerRadius - r) > 0.25 {
                current.layer.cornerRadius = r
                current.layer.cornerCurve = .continuous
            }
            v = current.superview
        }
    }

    /// The card's frame when an animated push or pop began, for `cardResize` (the page that comes in sets its fitted size
    /// in its `viewWillAppear`, before the slide starts).
    private var cardFrameAtTransition: CGRect?

    override func pushViewController(_ viewController: UIViewController, animated: Bool) {
        cardFrameAtTransition = animated ? card?.frame : nil
        super.pushViewController(viewController, animated: animated)
    }

    /// The popover's own view (its surface and this controller's view): the container's child that holds `view`.
    private var card: UIView? {
        guard let container = popoverPresentationController?.containerView else { return nil }
        var v: UIView = view
        while let parent = v.superview, parent !== container { v = parent }
        return v.superview === container ? v : nil
    }

    /// Panel jumps: the page that slides in sets the card's new height before the slide, and the card took
    /// it in one frame (back from Erase by Type, More grew to its full height before the page moved). Called by
    /// `PanelSlide` as the slide starts: the card goes to its new size and place now (its anchored edge kept, `keepTop`),
    /// is put back where it was, and the returned block, run inside the slide's animations, moves it there on the
    /// slide's own timing. Nil when the card keeps its size. `atFinalSize` runs while the card is at its new size (the
    /// slide reads the new page's final frame there).
    func cardResize(atFinalSize: () -> Void) -> (() -> Void)? {
        guard let old = cardFrameAtTransition, let card, let container = card.superview else { atFinalSize(); return nil }
        cardFrameAtTransition = nil
        // The popover takes a new preferred size only in a layout of its container (a pushed page's size waited for
        // the slide's end otherwise).
        container.setNeedsLayout()
        container.layoutIfNeeded()
        keepTop()
        container.layoutIfNeeded()
        atFinalSize()
        let new = card.frame
        guard abs(new.height - old.height) > 0.5 || abs(new.minY - old.minY) > 0.5 else { return nil }
        UIView.performWithoutAnimation {
            card.frame = old
            card.layoutIfNeeded()
        }
        return {
            card.frame = new
            card.layoutIfNeeded()
        }
    }

    /// The slide that resized the card (`cardResize`) has ended. UIKit takes the new preferred size only now and moves
    /// the card to it centred on where it was (about 120 pt down after a push into Erase by Type, the card's top over
    /// its button after the pop back), on its own slow animation. The card already stands where it belongs: it is laid
    /// out from its source point at once and UIKit's move is dropped.
    func settleAfterSlide() {
        guard let card, let container = card.superview else { return }
        UIView.performWithoutAnimation {
            container.setNeedsLayout()
            container.layoutIfNeeded()
            keepTop()
            container.layoutIfNeeded()
        }
        card.layer.removeAllAnimations()
    }

    #if DEBUG
    /// The card on screen during the last push and pop slides and just after (`debug.cmd panelcard?`):
    /// `push|pop top <spread of its top edge> step <largest height change between two frames> change <height change> frames <n>`.
    static var cardTraces: [String: String] = [:]

    /// Samples the card's on-screen frame (its presentation layer) on every display frame for `seconds`.
    func traceCard(push: Bool, for seconds: TimeInterval) {
        guard let card, let window = view.window else { return }
        var samples: [CGRect] = []
        let start = CACurrentMediaTime()
        let link = CADisplayLink(target: CardTraceTicker { [weak card] link in
            guard let card, CACurrentMediaTime() - start < seconds else {
                link.invalidate()
                let tops = samples.map(\.minY), heights = samples.map(\.height)
                let steps = zip(heights.dropFirst(), heights).map { abs($0 - $1) }
                Self.cardTraces[push ? "push" : "pop"] = String(format: "top %.1f step %.1f change %.1f frames %d",
                    (tops.max() ?? 0) - (tops.min() ?? 0), steps.max() ?? 0,
                    abs((heights.last ?? 0) - (heights.first ?? 0)), samples.count)
                return
            }
            let layer = card.layer.presentation() ?? card.layer
            samples.append(card.superview?.layer.convert(layer.frame, to: window.layer) ?? layer.frame)
        }, selector: #selector(CardTraceTicker.tick(_:)))
        link.add(to: .main, forMode: .common)
    }

    private final class CardTraceTicker: NSObject {
        let tick: (CADisplayLink) -> Void
        init(_ tick: @escaping (CADisplayLink) -> Void) { self.tick = tick }
        @objc func tick(_ link: CADisplayLink) { tick(link) }
    }
    #endif

    /// A pop resizes the card after its own layouts ran; put the top back once it has settled.
    override func popViewController(animated: Bool) -> UIViewController? {
        cardFrameAtTransition = animated ? card?.frame : nil
        let popped = super.popViewController(animated: animated)
        if let coordinator = transitionCoordinator {
            coordinator.animate(alongsideTransition: nil) { [weak self] _ in self?.settleTop() }
        } else {
            settleTop()
        }
        return popped
    }

    private func settleTop() {
        keepTop()
        DispatchQueue.main.async { [weak self] in self?.keepTop() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.keepTop() }
    }

    /// The height that fits between the card's top under its button and the window's bottom margin
    /// (UIKit keeps popovers 10 pt from the edges). A taller card is moved up by UIKit, over its own
    /// button: More came back from Rotate Page 82 pt higher on the simulator, where its rows run past
    /// the screen. `opensAbove`: between the window's top margin and the card's bottom over its button.
    var roomAtAnchor: CGFloat? {
        guard let anchor, let window = anchor.window else { return nil }
        let want = anchoredEdge(anchor, in: window)
        return opensAbove ? want - window.safeAreaInsets.top - 10 : window.bounds.maxY - window.safeAreaInsets.bottom - 10 - want
    }

    /// Where the card's anchored edge belongs: its top `anchorGap` under the button, or its bottom `anchorGap` over it.
    private func anchoredEdge(_ anchor: UIView, in window: UIWindow) -> CGFloat {
        let f = anchor.convert(anchor.bounds, to: window)
        return opensAbove ? f.minY - anchorGap : f.maxY + anchorGap
    }

    func keepTop() {
        guard let anchor, let window = view.window, let pop = popoverPresentationController,
              pop.permittedArrowDirections.isEmpty, !isBeingDismissed else { return }
        let want = anchoredEdge(anchor, in: window)
        let frame = view.convert(view.bounds, to: window)
        // The edge that stays on its button: the top under it, or the bottom over it.
        let top = opensAbove ? frame.maxY : frame.minY
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-NibPanelLog") {
            NSLog("[NibPanel] top %.1f want %.1f height %.1f pref %.1f", top, want, view.bounds.height, preferredContentSize.height)
        }
        #endif
        // Back from a pushed page, UIKit sizes the card from the root page's own fitted height again,
        // and a card taller than the room under the button is moved up over it (More on the iPad came
        // back 40 pt higher). Shrink it to the room; its rows scroll.
        // The same limit as the fit (`PanelFit`): with almost no room under the button the card keeps its minimum height.
        if let room = roomAtAnchor, let target = PanelFit.shrinkTarget(height: view.bounds.height, room: room) {
            let child = CGSize(width: view.bounds.width, height: target - (isNavigationBarHidden ? 0 : navigationBar.frame.maxY))
            topViewController?.preferredContentSize = child
            preferredContentSize = child
            DispatchQueue.main.async { [weak self] in self?.keepTop() }
        }
        // Nib look: UIKit moved the panel up over its button, so it did not fit under it (whatever the room said):
        // shrink it by that much (its rows scroll) before it goes back under the button. Opening above: moved down.
        let over = opensAbove ? top - want : want - top
        if closesOnEscape, over > 0.5, view.bounds.height - over > PanelFit.minimumHeight {
            let child = CGSize(width: view.bounds.width, height: floor(view.bounds.height - over))
            fitCap = min(fitCap ?? .greatestFiniteMagnitude, child.height)
            topViewController?.preferredContentSize = child
            preferredContentSize = child
            DispatchQueue.main.async { [weak self] in self?.keepTop() }
        }
        guard abs(top - want) > 0.5, let source = pop.sourceView else { return }
        // Absolute, not a correction of the last move: an arrowless popover is centred on its source
        // rect, so the centre goes half the current height under the wanted top. Repeated calls while
        // the height changes (a pop) then settle instead of adding up.
        let centre = source.convert(CGPoint(x: 0, y: opensAbove ? want - view.bounds.height / 2 : want + view.bounds.height / 2),
                                    from: window).y
        var r = pop.sourceRect
        guard abs(r.midY - centre) > 0.5 else { return }
        r.origin.y = centre - r.height / 2
        pop.sourceRect = r
        pop.containerView?.setNeedsLayout()
    }
}

/// A panel's section header: 15 pt semibold grey, its first baseline a fixed distance over
/// the card under it, two-line captions 20 pt apart (baselines 565.5 and 585.5).
final class PanelSectionHeader: UITableViewHeaderFooterView {
    static let reuseID = "panelHeader"
    static let baselineToCard: CGFloat = 13.5
    /// What the inset grouped table puts between two sections besides the header (30.5 pt
    /// headers gave 48 pt card to card).
    static let tableGap: CGFloat = 17.5
    private let label = UILabel()
    private var baseline: NSLayoutConstraint!
    private var leading: NSLayoutConstraint!
    private var marginLeading: NSLayoutConstraint!
    private var marginTrailing: NSLayoutConstraint!
    /// Nib look: the last line's baseline over the card (a label that wraps grows upward instead of into the card), and
    /// the text no wider than the table less the label's inset on both sides (`PanelController` sizes the header for it).
    private var lastBaseline: NSLayoutConstraint!
    private var nibWidth: NSLayoutConstraint!
    /// Nib look: the text's distance from the table's edge (`NibPanelMetrics.labelLead`), whatever margins UIKit gives
    /// the header (it put the text 29 pt in, 11 pt right of the design's 18).
    private var nibLead: CGFloat?

    override init(reuseIdentifier: String?) {
        super.init(reuseIdentifier: reuseIdentifier)
        var bg = UIBackgroundConfiguration.clear()
        bg.backgroundColor = .clear
        backgroundConfiguration = bg
        label.font = .systemFont(ofSize: 15, weight: .semibold)
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(label)
        baseline = label.firstBaselineAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -Self.baselineToCard)
        marginLeading = label.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor)
        leading = label.leadingAnchor.constraint(equalTo: contentView.leadingAnchor)
        marginTrailing = label.trailingAnchor.constraint(lessThanOrEqualTo: contentView.layoutMarginsGuide.trailingAnchor)
        lastBaseline = label.lastBaselineAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -Self.baselineToCard)
        nibWidth = label.widthAnchor.constraint(lessThanOrEqualToConstant: 300)
        NSLayoutConstraint.activate([
            marginLeading,
            marginTrailing,
            baseline,
        ])
        label.accessibilityTraits = .header
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let lead = nibLead else { return }
        var table = superview
        while table != nil, !(table is UITableView) { table = table?.superview }
        guard let table else { return }
        let x = lead - contentView.convert(CGPoint.zero, to: table).x
        if abs(leading.constant - x) > 0.25 { leading.constant = x }
        let w = PanelController.nibLabelWidth(tableWidth: table.bounds.width)
        if abs(nibWidth.constant - w) > 0.25 { nibWidth.constant = w }
    }

    func configure(text: String, baselineToCard: CGFloat, nib: Bool = false) {
        nibLead = nib ? NibPanelMetrics.labelLead : nil
        NSLayoutConstraint.deactivate([marginLeading, marginTrailing, baseline, leading, lastBaseline, nibWidth])
        NSLayoutConstraint.activate(nib ? [leading, lastBaseline, nibWidth] : [marginLeading, marginTrailing, baseline])
        // Nib look: 12 pt semibold caps in the 4.5:1 secondary grey, scaled with the text size.
        label.font = nib ? UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .systemFont(ofSize: NibPanelMetrics.labelPoint,
                                                                                         weight: .semibold))
                         : .systemFont(ofSize: 15, weight: .semibold)
        label.adjustsFontForContentSizeCategory = nib
        label.textColor = nib ? NibPalette.secondaryText : .secondaryLabel
        if nib {
            label.attributedText = NSAttributedString(string: text.uppercased(), attributes: [.kern: 0.4])
            lastBaseline.constant = -baselineToCard
            label.accessibilityLabel = text
            label.accessibilityIdentifier = "panel.header.\(text)"  // UI tests measure the label's place
            return
        }
        if text.contains("\n") {
            let style = NSMutableParagraphStyle()
            style.minimumLineHeight = 20
            style.maximumLineHeight = 20
            label.attributedText = NSAttributedString(string: text, attributes: [
                .font: label.font as Any, .foregroundColor: UIColor.secondaryLabel, .paragraphStyle: style,
            ])
        } else {
            label.text = text
        }
        baseline.constant = -baselineToCard
        label.accessibilityLabel = text.replacingOccurrences(of: "\n", with: " ")
    }
}

/// The Go to Page field: Return (or the Go button above the keyboard) runs `onReturn` with the text
/// and keeps the field focused.
final class PanelField: UITextField, UITextFieldDelegate {
    var onReturn: ((String) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        font = .systemFont(ofSize: 17)
        let bar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        bar.items = [UIBarButtonItem(systemItem: .flexibleSpace),
                     UIBarButtonItem(title: "Go", primaryAction: UIAction { [weak self] _ in self?.submit() })]
        inputAccessoryView = bar
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        submit()
        return false
    }

    private func submit() {
        onReturn?(self.text ?? "")
    }
}

extension EditorPalette {
    /// One colour per chrome style: the editor holds its views dark and switches some to light with
    /// the system appearance (`chromeStyle`).
    static func adaptive(dark: UIColor, light: UIColor) -> UIColor {
        UIColor { $0.userInterfaceStyle == .light ? light : dark }
    }

    /// Text and hairlines on the sidebar, search and panels: white in dark chrome, black in light.
    static func ink(_ alpha: CGFloat) -> UIColor {
        adaptive(dark: UIColor(white: 1, alpha: alpha), light: UIColor(white: 0, alpha: alpha))
    }

    /// The pages sidebar: #26292B in dark, #F4F4F4 in light.
    /// Also measured: #2A2D2E (42, 45, 46); the editor's older `sidebar` is #26292B.
    static let sidebarAdaptive = adaptive(dark: UIColor(red: 0x2A / 255, green: 0x2D / 255, blue: 0x2E / 255, alpha: 1),
                                          light: UIColor(white: 0.957, alpha: 1))

    /// The popover background and grouped row colour.
    static let panel = adaptive(dark: UIColor(red: 0x1A / 255, green: 0x1D / 255, blue: 0x1E / 255, alpha: 1),
                                light: UIColor(red: 0xF2 / 255, green: 0xF2 / 255, blue: 0xF7 / 255, alpha: 1))
    static let panelRow = adaptive(dark: UIColor(red: 0x2C / 255, green: 0x2C / 255, blue: 0x2E / 255, alpha: 1),
                                   light: .white)
}


/// A panel row whose card corners can be smaller than the inset grouped
/// table's. On iPadOS 26 the table rounds a section's first and last cells through the corner
/// configuration of the cell and its background views (26.6 pt fitted at 2x), and does so again on
/// layout, so after each layout every corner it rounded gets `cardRadius` instead.
class PanelCardCell: UITableViewCell {
    var cardRadius: CGFloat? {
        didSet { if cardRadius != oldValue { setNeedsLayout() } }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let r = cardRadius else { return }
        var views: [UIView] = [self]
        for v in subviews where v !== contentView {
            views.append(v)
            views.append(contentsOf: v.subviews)
        }
        for v in views { Self.round(v, to: r) }
    }

    private static func round(_ v: UIView, to r: CGFloat) {
        func corner(_ c: UIRectCorner) -> UICornerRadius? {
            v.effectiveRadius(corner: c) > 0.5 ? .fixed(Double(r)) : nil
        }
        let tl = corner(.topLeft), tr = corner(.topRight), bl = corner(.bottomLeft), br = corner(.bottomRight)
        if tl != nil || tr != nil || bl != nil || br != nil {
            let config = UICornerConfiguration.corners(topLeftRadius: tl ?? .fixed(0), topRightRadius: tr ?? .fixed(0),
                                                       bottomLeftRadius: bl ?? .fixed(0), bottomRightRadius: br ?? .fixed(0))
            if v.cornerConfiguration != config { v.cornerConfiguration = config }
        }
        if v.layer.cornerRadius > 0.5, v.layer.cornerRadius != r { v.layer.cornerRadius = r }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        cardRadius = nil
    }
}

// MARK: Nib look

extension PanelController {
    /// `page.sections` as shown: at the accessibility text sizes each tile of a tile row becomes an ordinary row (a
    /// toggle tile with a checkmark), so its title has room.
    static func shownSections(_ page: PanelPage, traits: UITraitCollection) -> [PanelSection] {
        guard page.look == .nib, traits.preferredContentSizeCategory.isAccessibilityCategory else { return page.sections }
        return page.sections.map { section in
            var section = section
            section.rows = section.rows.flatMap { r -> [PanelRow] in
                guard case .tiles(let tiles) = r.accessory else { return [r] }
                return tiles.map { t in
                    PanelRow(id: t.id, title: t.isOn == true ? (t.onTitle ?? t.title) : t.title, image: t.image,
                             isEnabled: t.isEnabled, accessory: t.isOn.map { .checkmark($0) } ?? .none,
                             action: t.action, keepsOpen: t.keepsOpen, accessibilityID: t.id)
                }
            }
            return section
        }
    }

    /// A page that slid in: "< More" at the leading edge, its title in the middle (a 52 pt header, no system bar).
    func nibBackHeader(back: String, width: CGFloat) -> UIView {
        let header = UIView(frame: CGRect(x: 0, y: 0, width: width, height: NibPanelMetrics.backHeader))
        var c = UIButton.Configuration.plain()
        c.image = UIImage(systemName: "chevron.left", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        c.imagePadding = 4
        var t = AttributedString(back)
        t.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: NibPanelMetrics.titlePoint), maximumPointSize: 20)
        c.attributedTitle = t
        c.baseForegroundColor = NibPalette.accentText
        c.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 6, bottom: 8, trailing: 8)
        let button = UIButton(configuration: c, primaryAction: UIAction { [weak self] _ in
            self?.navigationController?.popViewController(animated: true)
        })
        button.isPointerInteractionEnabled = true
        button.accessibilityIdentifier = "panel.back"
        button.accessibilityLabel = back
        button.accessibilityTraits = .button
        let title = UILabel()
        title.text = page.title
        title.font = UIFontMetrics(forTextStyle: .headline).scaledFont(for: .systemFont(ofSize: NibPanelMetrics.titlePoint, weight: .semibold),
                                                                        maximumPointSize: 20)
        title.textColor = .label
        title.textAlignment = .center
        title.accessibilityTraits = .header
        title.adjustsFontSizeToFitWidth = true
        title.minimumScaleFactor = 0.8
        for v in [button, title] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(v)
        }
        NSLayoutConstraint.activate([
            // The chevron's ink on the section labels' line (18 pt in): less the button's inset and the glyph's side bearing.
            button.leadingAnchor.constraint(equalTo: header.leadingAnchor,
                                            constant: NibPanelMetrics.labelLead - c.contentInsets.leading - 2),
            button.centerYAnchor.constraint(equalTo: header.topAnchor, constant: NibPanelMetrics.backRowCentre),
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            title.centerXAnchor.constraint(equalTo: header.centerXAnchor),
            title.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            title.leadingAnchor.constraint(greaterThanOrEqualTo: button.trailingAnchor, constant: 4),
            title.trailingAnchor.constraint(lessThanOrEqualTo: header.trailingAnchor, constant: -NibPanelMetrics.inset),
        ])
        return header
    }

    func nibCell(_ r: PanelRow, at indexPath: IndexPath) -> UITableViewCell {
        let group = "panel.section.\(indexPath.section)"
        if case .tiles(let tiles) = r.accessory,
           let cell = tableView.dequeueReusableCell(withIdentifier: PanelTilesCell.reuseID, for: indexPath) as? PanelTilesCell {
            cell.configure(tiles, focusGroup: group) { [weak self] tile in
                self?.perform(tile.action, keepsOpen: tile.keepsOpen, id: tile.id)
            }
            return cell
        }
        guard let cell = tableView.dequeueReusableCell(withIdentifier: PanelInlineCell.reuseID, for: indexPath) as? PanelInlineCell
        else { return UITableViewCell() }
        cell.cardRadius = NibPanelMetrics.cardRadius
        cell.focusGroupIdentifier = group
        cell.configure(r, large: traitCollection.preferredContentSizeCategory.isAccessibilityCategory) { [weak self] action, keepsOpen in
            self?.perform(action, keepsOpen: keepsOpen, id: r.id)
        }
        return cell
    }
}

/// A control that takes keyboard focus and acts on Return or Space (the panel's tiles and small buttons).
protocol PanelKeyActing: UIControl {}
extension PanelKeyActing {
    func handleKeyPress(_ presses: Set<UIPress>) -> Bool {
        guard isEnabled, presses.contains(where: { [.keyboardReturnOrEnter, .keyboardSpacebar].contains($0.key?.keyCode) }) else { return false }
        sendActions(for: .touchUpInside)
        return true
    }
}

/// One tile: an icon over a one- or two-line title on a card, the cards' radius.
final class PanelTileView: UIControl, PanelKeyActing {
    private let icon = UIImageView()
    private let label = UILabel()
    private var fill = EditorPalette.card

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = NibPanelMetrics.cardRadius
        layer.cornerCurve = .continuous
        icon.contentMode = .center
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 20)
        label.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .systemFont(ofSize: NibPanelMetrics.tilePoint),
                                                                       maximumPointSize: 13)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 2
        label.textAlignment = .center
        // A single long word (Bookmarked in a narrow window) shrinks a little instead of breaking.
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.7  // "Bookmarked" in a 63 pt tile (320 pt window) ended in "..." at 0.8
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        let stack = UIStackView(arrangedSubviews: [icon, label])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 5
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.sidePadding),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.sidePadding),
            stack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 4),
            icon.heightAnchor.constraint(equalToConstant: NibPanelMetrics.tileIconBox),
            label.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        isAccessibilityElement = true
        // Pencil hover and the pointer highlight the tile. The system's own effect grew it, and its row cut the grown tile
        // flat along the bottom (seen in a screen recording): a tint over the tile's own shape instead, at its size.
        addInteraction(UIPointerInteraction(delegate: self))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The title's room on each side (4: "Bookmarked" ran to 1.5 pt from the tile's edge at 2).
    static let sidePadding: CGFloat = 4
    private var title = ""

    /// Whether this tile's title is two or more words that do not fit on one line in a tile `width` wide.
    func wrapsAlone(inWidth width: CGFloat) -> Bool {
        guard title.contains(" "), let font = label.font else { return false }
        let need = (title as NSString).size(withAttributes: [.font: font]).width
        return need > width - 2 * Self.sidePadding
    }

    /// Two-word titles break at their last space when the row says so, so the tiles wrap alike ("Copy Page" stayed on one
    /// line beside a wrapped "Paste Page" at 320 pt).
    func setBreaks(_ breaks: Bool) {
        guard title.contains(" ") else { return }
        if breaks, let r = title.range(of: " ", options: .backwards) {
            label.text = title.replacingCharacters(in: r, with: "\n")
        } else {
            label.text = title
        }
    }

    func configure(_ tile: PanelTile) {
        let on = tile.isOn == true
        fill = on ? NibPanelMetrics.tileOn : EditorPalette.card
        backgroundColor = fill
        let tint: UIColor = !tile.isEnabled ? .tertiaryLabel : (on ? NibPalette.accentText : .label)
        icon.image = tile.image
        icon.tintColor = on ? NibPalette.accent : tint
        let text = on ? (tile.onTitle ?? tile.title) : tile.title
        title = text
        label.text = text
        // A one-word title stays on one line and shrinks a little (Bookmarked at 320 pt broke as "Bookmarke / d").
        label.numberOfLines = text.contains(" ") ? 2 : 1
        label.textColor = tint
        isEnabled = tile.isEnabled
        accessibilityIdentifier = tile.id
        accessibilityLabel = tile.accessibilityLabel ?? tile.title
        if let isOn = tile.isOn {
            accessibilityTraits = tile.isEnabled ? .toggleButton : [.toggleButton, .notEnabled]
            accessibilityValue = isOn ? "on" : "off"
        } else {
            accessibilityTraits = tile.isEnabled ? .button : [.button, .notEnabled]
            accessibilityValue = nil
        }
    }

    override var isHighlighted: Bool {
        didSet { backgroundColor = isHighlighted ? fill.withAlphaComponent(0.6) : fill }
    }

    override var canBecomeFocused: Bool { isEnabled }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !handleKeyPress(presses) { super.pressesEnded(presses, with: event) }
    }
}

extension PanelTileView: UIPointerInteractionDelegate {
    func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
        guard isEnabled else { return nil }
        let parameters = UIPreviewParameters()
        // Circular corners: `roundedRect(_:cornerRadius:)` stretches a 22 pt continuous corner over most of a 62 pt tile (a
        // near pill); the layer's continuous corner at this size is close to circular.
        let r = layer.cornerRadius
        parameters.visiblePath = UIBezierPath(roundedRect: bounds, byRoundingCorners: .allCorners, cornerRadii: CGSize(width: r, height: r))
        parameters.backgroundColor = .clear
        let preview = UITargetedPreview(view: self, parameters: parameters)
        return UIPointerStyle(effect: .hover(preview, preferredTintMode: .overlay, prefersShadow: false, prefersScaledContent: false))
    }
}

/// The tiles row: tiles side by side, 8 pt apart, filling the card width; no card behind them.
final class PanelTilesCell: UITableViewCell {
    static let reuseID = "panelTiles"
    private let stack = UIStackView()
    private var onTap: ((PanelTile) -> Void)?
    private var tiles: [PanelTile] = []

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundConfiguration = .clear()
        backgroundColor = .clear
        selectionStyle = .none
        stack.axis = .horizontal
        stack.distribution = .fillEqually
        stack.spacing = NibPanelMetrics.tileGap
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            stack.heightAnchor.constraint(greaterThanOrEqualToConstant: NibPanelMetrics.tileHeight),
        ])
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var canBecomeFocused: Bool { false }

    /// The inset grouped table rounds a section's only cell (26 pt) and clips to it: the outer tiles got a larger corner
    /// on their outer side (seen in a screen recording). The row has no card of its own, so it stays square; each tile
    /// rounds itself. The table keeps the row clipping (it sets it again after layout), so the tiles' hover does not grow
    /// (`PanelTileView`).
    override func layoutSubviews() {
        super.layoutSubviews()
        let square = UICornerConfiguration.corners(topLeftRadius: .fixed(0), topRightRadius: .fixed(0), bottomLeftRadius: .fixed(0),
                                                   bottomRightRadius: .fixed(0))
        for v in [self, contentView] as [UIView]
        where v.effectiveRadius(corner: .topLeft) > 0.5 || v.effectiveRadius(corner: .bottomRight) > 0.5 {
            v.cornerConfiguration = square
        }
        stack.layoutIfNeeded()
        alignWrapping()
    }

    func configure(_ tiles: [PanelTile], focusGroup: String, onTap: @escaping (PanelTile) -> Void) {
        self.tiles = tiles
        self.onTap = onTap
        stack.focusGroupIdentifier = focusGroup
        while stack.arrangedSubviews.count < tiles.count {
            let tile = PanelTileView()
            let index = stack.arrangedSubviews.count
            tile.addAction(UIAction { [weak self] _ in
                guard let self, self.tiles.indices.contains(index), self.tiles[index].isEnabled else { return }
                self.onTap?(self.tiles[index])
            }, for: .touchUpInside)
            stack.addArrangedSubview(tile)
        }
        for (i, v) in stack.arrangedSubviews.enumerated() {
            v.isHidden = i >= tiles.count
            if i < tiles.count { (v as? PanelTileView)?.configure(tiles[i]) }
        }
        setNeedsLayout()
    }

    /// When two or more multi-word titles need two lines, every multi-word title takes two (one long title, "Add to
    /// Outline", may wrap alone, as in mockup A at 340 pt).
    private func alignWrapping() {
        let views = stack.arrangedSubviews.compactMap { $0 as? PanelTileView }.filter { !$0.isHidden }
        guard let width = views.first?.bounds.width, width > 0 else { return }
        let wrapAll = views.filter { $0.wrapsAlone(inWidth: width) }.count >= 2
        for v in views { v.setBreaks(wrapAll) }
    }
}

/// A small filled button (Rotate's turns): drawn 36 x 30, it takes taps 44 x 44.
final class PanelSmallButton: UIButton, PanelKeyActing {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: min(0, (bounds.width - 44) / 2), dy: min(0, (bounds.height - 44) / 2)).contains(point)
    }

    override var canBecomeFocused: Bool { isEnabled }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !handleKeyPress(presses) { super.pressesEnded(presses, with: event) }
    }

    static func make(_ b: PanelButton, perform: @escaping (@escaping () -> Void, Bool) -> Void) -> PanelSmallButton {
        var c = UIButton.Configuration.filled()
        c.baseBackgroundColor = EditorPalette.pill
        c.baseForegroundColor = .label
        c.background.cornerRadius = NibPanelMetrics.controlRadius
        c.cornerStyle = .fixed
        c.contentInsets = .zero
        c.image = b.image
        c.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 17)
        if let title = b.title {
            var t = AttributedString(title)
            t.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 12, weight: .semibold),
                                                                          maximumPointSize: 20)
            c.attributedTitle = t
        }
        let button = PanelSmallButton(configuration: c)
        // All three the same width: the first took the row's spare room (53 pt beside 36).
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.isPointerInteractionEnabled = true
        button.isEnabled = b.isEnabled
        button.accessibilityIdentifier = b.id
        button.accessibilityLabel = b.accessibilityLabel
        button.addAction(UIAction { _ in perform(b.action, b.keepsOpen) }, for: .touchUpInside)
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: NibPanelMetrics.buttonSize.width),
            button.heightAnchor.constraint(equalToConstant: NibPanelMetrics.buttonSize.height),
        ])
        let exact = button.widthAnchor.constraint(equalToConstant: NibPanelMetrics.buttonSize.width)
        exact.priority = .defaultHigh  // grows only for a larger text size
        exact.isActive = true
        return button
    }
}

/// A Nib-look row: icon, title (and subtitle), then what the row holds (switch, field, buttons, segmented choice,
/// glyph or chevron). At the accessibility text sizes the buttons and the segmented choice go under the title.
final class PanelInlineCell: PanelCardCell {
    static let reuseID = "panelInline"
    private let icon = UIImageView()
    private let title = UILabel()
    private let subtitle = UILabel()
    private let trailing = UIStackView()
    private let line = UIStackView()
    private let outer = UIStackView()
    private var toggle: UISwitch?
    private var toggleChanged: ((Bool) -> Void)?
    private var iconWidth: NSLayoutConstraint!

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        icon.contentMode = .center
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: NibPanelMetrics.iconPoint)
        icon.setContentHuggingPriority(.required, for: .horizontal)
        title.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: NibPanelMetrics.titlePoint))
        title.adjustsFontForContentSizeCategory = true
        title.numberOfLines = 0
        subtitle.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .systemFont(ofSize: 12))
        subtitle.adjustsFontForContentSizeCategory = true
        subtitle.textColor = NibPalette.secondaryText
        subtitle.numberOfLines = 0
        let texts = UIStackView(arrangedSubviews: [title, subtitle])
        texts.axis = .vertical
        texts.spacing = 2
        trailing.axis = .horizontal
        trailing.spacing = NibPanelMetrics.tight
        trailing.alignment = .center
        trailing.setContentHuggingPriority(.required, for: .horizontal)
        trailing.setContentCompressionResistancePriority(.required, for: .horizontal)
        line.axis = .horizontal
        line.alignment = .center
        line.spacing = NibPanelMetrics.inset
        line.addArrangedSubview(icon)
        line.addArrangedSubview(texts)
        outer.axis = .vertical
        outer.spacing = 8
        outer.alignment = .fill
        outer.addArrangedSubview(line)
        outer.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(outer)
        iconWidth = icon.widthAnchor.constraint(equalToConstant: NibPanelMetrics.iconBox)
        NSLayoutConstraint.activate([
            iconWidth,
            outer.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: NibPanelMetrics.lead),
            outer.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -NibPanelMetrics.inset),
            outer.topAnchor.constraint(greaterThanOrEqualTo: contentView.topAnchor, constant: NibPanelMetrics.rowPad),
            outer.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
        let bottom = outer.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -NibPanelMetrics.rowPad)
        bottom.isActive = true
        // The separator starts under the title, as in the grouped lists.
        separatorInset = UIEdgeInsets(top: 0, left: NibPanelMetrics.titleLead, bottom: 0, right: 0)
        backgroundColor = EditorPalette.card
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func prepareForReuse() {
        super.prepareForReuse()
        trailing.arrangedSubviews.forEach { $0.removeFromSuperview() }
        trailing.removeFromSuperview()
        toggle = nil
        toggleChanged = nil
        accessoryType = .none
    }

    /// The row's tap on a switch row (`didSelect`): the switch flips as if tapped.
    func flipSwitch() {
        guard let toggle, toggle.isEnabled else { return }
        toggle.setOn(!toggle.isOn, animated: true)
        toggleChanged?(toggle.isOn)
        accessibilityValue = toggle.isOn ? "1" : "0"
    }

    func configure(_ r: PanelRow, large: Bool, perform: @escaping (@escaping () -> Void, Bool) -> Void) {
        backgroundColor = EditorPalette.card
        tintColor = NibPalette.accent
        // At the standard sizes a long title shrinks a little before it is cut; at the larger ones it wraps.
        title.adjustsFontSizeToFitWidth = !large
        // A row with a value beside its title (Present on a Display, Your View) may shrink a little more before it is cut:
        // at 320 pt both do not fit at 15 pt on one line.
        if case .popup = r.accessory { title.minimumScaleFactor = 0.75 } else { title.minimumScaleFactor = 0.85 }
        title.numberOfLines = large ? 0 : 1
        let red = NibPanelMetrics.destructive
        let color: UIColor = !r.isEnabled ? .tertiaryLabel : (r.isDestructive ? red : (r.textColor ?? .label))
        title.textColor = color
        if large {
            // A word wider than the row breaks with a hyphen, as the system's lists do ("Docu-ments"), instead of
            // between any two letters ("Goodnot es").
            let paragraph = NSMutableParagraphStyle()
            paragraph.hyphenationFactor = 1
            title.attributedText = NSAttributedString(string: r.title, attributes: [.font: title.font as Any,
                                                                                     .foregroundColor: color,
                                                                                     .paragraphStyle: paragraph])
        } else {
            title.attributedText = nil
            title.text = r.title
        }
        subtitle.text = r.subtitle
        subtitle.isHidden = r.subtitle == nil
        // The icon grows with the text (it stayed 18 pt beside 50 pt titles at the largest size), its box with it.
        let metrics = UIFontMetrics(forTextStyle: .body)
        let point = large ? min(32, metrics.scaledValue(for: NibPanelMetrics.iconPoint, compatibleWith: traitCollection)) : NibPanelMetrics.iconPoint
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: point)
        iconWidth.constant = large ? point + 2 : NibPanelMetrics.iconBox
        icon.image = r.image
        icon.tintColor = color
        icon.isHidden = r.image == nil
        accessibilityIdentifier = r.accessibilityID ?? "panel.\(r.id)"
        accessibilityLabel = [r.title, r.subtitle].compactMap { $0 }.joined(separator: ", ")
        accessibilityHint = r.accessibilityHint
        accessibilityValue = nil
        isAccessibilityElement = true
        accessibilityTraits = r.isEnabled ? .button : [.button, .notEnabled]
        selectionStyle = r.isEnabled && r.action != nil ? .default : .none
        var below = false
        let id = accessibilityIdentifier ?? r.id
        switch r.accessory {
        case .none, .tiles, .thumbnail:
            break
        case .push:
            trailing.addArrangedSubview(Self.chevron())
            selectionStyle = r.isEnabled ? .default : .none
        case .checkmark(let on):
            accessoryType = on ? .checkmark : .none
            if on { accessibilityTraits.insert(.selected) }
        case .detail(let text):
            let label = UILabel()
            label.text = text
            label.textColor = NibPalette.secondaryText
            label.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: NibPanelMetrics.titlePoint))
            trailing.addArrangedSubview(label)
        case .glyph(let image):
            if let image {
                let v = UIImageView(image: image)
                v.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: NibPanelMetrics.iconPoint)
                v.contentMode = .center
                v.tintColor = color
                trailing.addArrangedSubview(Self.box(v))
            } else {
                trailing.addArrangedSubview(Self.chevron())
            }
        case .toggle(let on, let changed):
            let s = UISwitch()
            s.isOn = on
            s.isEnabled = r.isEnabled
            s.onTintColor = NibPalette.switchOn
            s.isAccessibilityElement = false
            s.accessibilityIdentifier = "\(id).switch"
            s.addAction(UIAction { [weak self, weak s] _ in
                let isOn = s?.isOn ?? false
                self?.accessibilityValue = isOn ? "1" : "0"
                changed(isOn)
            }, for: .valueChanged)
            toggle = s
            toggleChanged = changed
            trailing.addArrangedSubview(PanelSwitchBox(s))
            // VoiceOver reads the row as the switch: title, "switch button", on or off.
            accessibilityTraits = UISwitch().accessibilityTraits.union(r.isEnabled ? [] : .notEnabled)
            accessibilityValue = on ? "1" : "0"
            selectionStyle = .none
        case .field(let placeholder, let onReturn):
            let field = PanelField(frame: CGRect(origin: .zero, size: NibPanelMetrics.fieldSize))
            field.attributedPlaceholder = NSAttributedString(string: placeholder, attributes: [.foregroundColor: NibPalette.secondaryText])
            field.textAlignment = .center
            field.keyboardType = .numberPad
            field.returnKeyType = .go
            field.textColor = .label
            field.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: NibPanelMetrics.valuePoint))
            field.adjustsFontForContentSizeCategory = true
            field.backgroundColor = EditorPalette.pill
            field.layer.cornerRadius = NibPanelMetrics.controlRadius
            field.layer.cornerCurve = .continuous
            field.isEnabled = r.isEnabled
            field.accessibilityIdentifier = "\(id).field"
            field.accessibilityLabel = r.title
            field.translatesAutoresizingMaskIntoConstraints = false
            // 64 pt wide as drawn (it grew into the title's room); wider only with the larger text sizes.
            let width = large ? field.widthAnchor.constraint(greaterThanOrEqualToConstant: NibPanelMetrics.fieldSize.width)
                              : field.widthAnchor.constraint(equalToConstant: NibPanelMetrics.fieldSize.width)
            NSLayoutConstraint.activate([
                width,
                field.heightAnchor.constraint(greaterThanOrEqualToConstant: NibPanelMetrics.fieldSize.height),
            ])
            field.onReturn = { text in perform({ onReturn(text) }, r.keepsOpen) }
            trailing.addArrangedSubview(field)
            // The field is its own element; the row's label only names it.
            isAccessibilityElement = false
            selectionStyle = .none
        case .buttons(let buttons):
            for b in buttons { trailing.addArrangedSubview(PanelSmallButton.make(b, perform: perform)) }
            trailing.focusGroupIdentifier = focusGroupIdentifier
            isAccessibilityElement = false
            title.accessibilityTraits = .staticText
            below = large
            selectionStyle = .none
        case .segmented(let titles, let selected, let changed):
            let control = UISegmentedControl(items: titles)
            control.selectedSegmentIndex = selected
            control.isEnabled = r.isEnabled
            control.accessibilityIdentifier = "\(id).segmented"
            control.addAction(UIAction { [weak control] _ in changed(control?.selectedSegmentIndex ?? 0) }, for: .valueChanged)
            trailing.addArrangedSubview(control)
            isAccessibilityElement = false
            below = large
            selectionStyle = .none
        case .popup(let value, let menu):
            var c = UIButton.Configuration.plain()
            var t = AttributedString(value)
            // The panel's 15 pt (the system's 17 made "Your View" larger than every row title).
            t.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: NibPanelMetrics.titlePoint))
            c.attributedTitle = t
            c.image = NibIcon.image("chevron.up.chevron.down")
            c.imagePlacement = .trailing
            c.baseForegroundColor = NibPalette.secondaryText
            c.contentInsets = .zero
            let b = UIButton(configuration: c)
            b.showsMenuAsPrimaryAction = true
            b.menu = UIMenu(children: [UIDeferredMenuElement.nibUncached { done in done(menu().children) }])
            b.isEnabled = r.isEnabled
            b.accessibilityIdentifier = "\(id).popup"
            trailing.addArrangedSubview(b)
            selectionStyle = .none
        }
        guard !trailing.arrangedSubviews.isEmpty else { return }
        if below {
            trailing.alignment = .center
            // The buttons keep their size and start under the title; the spare width goes to a spacer after them (the
            // first button took it all, a 180 pt wide turn at the largest size).
            let spacer = UIView()
            spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
            spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            trailing.addArrangedSubview(spacer)
            // ...and start on the title's column, not under the icon.
            let indent = UIView()
            indent.translatesAutoresizingMaskIntoConstraints = false
            indent.widthAnchor.constraint(equalToConstant: max(0, iconWidth.constant + line.spacing - trailing.spacing)).isActive = true
            trailing.insertArrangedSubview(indent, at: 0)
            outer.addArrangedSubview(trailing)
        } else {
            line.addArrangedSubview(trailing)
        }
    }

    /// A trailing glyph centred in a box the size of the row icons' (`iconBox`), so chevrons and the window glyph end on
    /// the same edge as the switches, buttons and field.
    private static func box(_ v: UIImageView) -> UIView {
        let box = UIView()
        box.isUserInteractionEnabled = false
        v.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(v)
        box.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            box.widthAnchor.constraint(equalToConstant: NibPanelMetrics.iconBox),
            box.heightAnchor.constraint(equalToConstant: NibPanelMetrics.iconBox),
            v.centerXAnchor.constraint(equalTo: box.centerXAnchor),
            v.centerYAnchor.constraint(equalTo: box.centerYAnchor),
        ])
        return box
    }

    private static func chevron() -> UIView {
        let v = UIImageView(image: UIImage(systemName: "chevron.right",
                                           withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)))
        v.tintColor = .label
        return box(v)
    }
}

/// A row's switch in a box that is exactly its drawn size, so its edge ends on the card's trailing inset like the other
/// controls (in the stack it drew 2 pt past the inset: UIKit lays a switch out by its alignment rect).
final class PanelSwitchBox: UIView {
    let toggle: UISwitch

    init(_ toggle: UISwitch) {
        self.toggle = toggle
        super.init(frame: .zero)
        addSubview(toggle)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The switch at the panel's density (`NibPanelMetrics.switchScale`, smaller on the Mac); the box is the scaled size.
    override var intrinsicContentSize: CGSize {
        let size = toggle.sizeThatFits(.zero)
        return CGSize(width: size.width * NibPanelMetrics.switchScale, height: size.height * NibPanelMetrics.switchScale)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = NibPanelMetrics.switchScale
        guard scale != 1 else { toggle.frame = bounds; return }
        toggle.transform = .identity
        toggle.bounds = CGRect(origin: .zero, size: toggle.sizeThatFits(.zero))
        toggle.center = CGPoint(x: bounds.midX, y: bounds.midY)
        toggle.transform = CGAffineTransform(scaleX: scale, y: scale)
    }
}

/// Reduce Motion: an inner page fades over the one under it instead of sliding in.
final class PanelCrossFade: NSObject, UIViewControllerAnimatedTransitioning {
    func transitionDuration(using context: (any UIViewControllerContextTransitioning)?) -> TimeInterval { NibMotion.dissolve }

    func animateTransition(using context: any UIViewControllerContextTransitioning) {
        guard let to = context.view(forKey: .to) else { return context.completeTransition(true) }
        let from = context.view(forKey: .from)
        to.frame = context.finalFrame(for: context.viewController(forKey: .to)!)
        to.alpha = 0
        context.containerView.addSubview(to)
        NibMotion.animate(transitionDuration(using: context), animations: {
            to.alpha = 1
            from?.alpha = 0
        }, completion: { _ in
            from?.alpha = 1
            context.completeTransition(!context.transitionWasCancelled)
        })
    }
}

/// A page pushed inside a panel or popover (More's inner pages, a tool's settings, Color
/// Sets, the board's settings pages) slides in on Nib's timing instead of UIKit's push (a spring about 0.5 s long whose
/// tail left a strip of the covered page at the edge): `NibMotion.sidebar` on `NibMotion.pageShift`, the same as a
/// sidebar. The new page comes in from the trailing edge over the old one, which moves a third of the width the other
/// way; a pop runs it backwards. An edge swipe back stays UIKit's (it follows the finger and can be cancelled).
/// Reduce Motion: `PanelCrossFade`.
final class PanelSlide: NSObject, UIViewControllerAnimatedTransitioning {
    let operation: UINavigationController.Operation

    init(_ operation: UINavigationController.Operation) {
        self.operation = operation
    }

    /// The animator for a push or pop in `nav`: nil (UIKit's own) for an edge swipe back, which follows the finger.
    @MainActor
    static func animator(for nav: UINavigationController,
                         operation: UINavigationController.Operation) -> (any UIViewControllerAnimatedTransitioning)? {
        guard operation != .none else { return nil }
        if UIAccessibility.isReduceMotionEnabled { return PanelCrossFade() }
        if let swipe = nav.interactivePopGestureRecognizer, [.began, .changed].contains(swipe.state) { return nil }
        return PanelSlide(operation)
    }

    func transitionDuration(using context: (any UIViewControllerContextTransitioning)?) -> TimeInterval { NibMotion.sidebar }

    func animateTransition(using context: any UIViewControllerContextTransitioning) {
        guard let to = context.view(forKey: .to), let toVC = context.viewController(forKey: .to) else {
            return context.completeTransition(true)
        }
        let from = context.view(forKey: .from)
        let container = context.containerView
        let push = operation == .push
        // The card grows or shrinks to the new page's height in step with the slide (`cardResize`); the new page gets
        // its frame at that height.
        var end = context.finalFrame(for: toVC)
        let panel = toVC.navigationController as? PanelNavigationController
        #if DEBUG
        panel?.traceCard(push: push, for: transitionDuration(using: context) + 0.35)
        #endif
        if panel != nil { (toVC as? PanelController)?.fitBeforeSlide(in: end) }
        let resize = panel?.cardResize { end = context.finalFrame(for: toVC) }
        let width = max(end.width, container.bounds.width)
        // Leading to trailing in the reading direction.
        let sign: CGFloat = container.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1
        let under = -width / 3 * sign, over = width * sign
        to.frame = end
        #if DEBUG
        let start = CACurrentMediaTime()
        #endif
        if push {
            container.addSubview(to)
            to.transform = CGAffineTransform(translationX: over, y: 0)
        } else {
            if let from { container.insertSubview(to, belowSubview: from) } else { container.addSubview(to) }
            to.transform = CGAffineTransform(translationX: under, y: 0)
        }
        NibMotion.animate(transitionDuration(using: context), curve: NibMotion.pageShift, animations: {
            to.transform = .identity
            from?.transform = CGAffineTransform(translationX: push ? under : over, y: 0)
            resize?()
        }, completion: { _ in
            from?.transform = .identity
            to.transform = .identity
            #if DEBUG
            let ms = String(format: "%.0f", (CACurrentMediaTime() - start) * 1000)
            if push { Self.lastPush = ms } else { Self.lastPop = ms }
            #endif
            let panel = toVC.navigationController as? PanelNavigationController
            context.completeTransition(!context.transitionWasCancelled)
            if resize != nil { panel?.settleAfterSlide() }
        })
    }

    #if DEBUG
    /// The last push and pop slides' lengths in ms (`debug.cmd panelslide?`), `-` before any.
    static var lastPush = "-", lastPop = "-"
    static var last: String { "push \(lastPush);pop \(lastPop)" }
    #endif
}

/// The navigation delegate of `PopoverPage.popover`'s navigation controllers: their pushes slide as `PanelSlide`.
@MainActor
final class PopoverPageNavigation: NSObject, UINavigationControllerDelegate {
    static let shared = PopoverPageNavigation()

    func navigationController(_ navigationController: UINavigationController, animationControllerFor operation: UINavigationController.Operation,
                              from fromVC: UIViewController, to toVC: UIViewController) -> (any UIViewControllerAnimatedTransitioning)? {
        PanelSlide.animator(for: navigationController, operation: operation)
    }
}
