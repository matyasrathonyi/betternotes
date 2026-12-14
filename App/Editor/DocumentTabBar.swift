import UIKit
import NibEditing
import NibTips

/// One window's tab row scroll position. Every tab switch builds a new editor with a new row (the
/// editor owns its chrome); the new row starts where the old one was, so a row wider than the screen
/// does not slide back to its start and over to the tapped tab.
@MainActor
final class TabRowMemory {
    var offset: CGFloat?
    /// Where the window's row last laid out each tab (by tab id, x in the row's content), so the next editor's row
    /// slides its tabs from there when the list changed under the switch (the open tab closed, a notebook opened).
    fileprivate var layout: [String: CGFloat] = [:]
    fileprivate var ids: [String] = []
    /// The row that writes `layout` (the newest one), and when that row last left its window.
    fileprivate weak var row: DocumentTabBar?
    fileprivate var rowLeftAt: CFTimeInterval = 0
    /// A picture of the open tab whose close X was tapped (it closes after its editor saved, in the next editor's
    /// row): that row fades it out where it was.
    fileprivate var closing: (id: String, picture: UIView, at: CFTimeInterval)?
}

/// Notes the touch-down time of every touch on the tab row (`TabSwitchClock.touchBegan`) and never recognizes: it
/// cannot delay, cancel or win against the buttons, the reorder hold or the row's scroll. It sees the touch-down at
/// once: the row's scroll view holds touches back from the tab buttons (`delaysContentTouches`), so a quick tap reaches
/// a button's touch-down only at the lift.
final class TabRowTouchWitness: UIGestureRecognizer, UIGestureRecognizerDelegate {
    /// The touch-down, in the recognizer's view.
    var onBegan: ((CGPoint) -> Void)?
    /// That touch ended or was cancelled.
    var onEnded: (() -> Void)?

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if let t = touches.first {
            TabSwitchClock.touchBegan(at: t.timestamp)
            onBegan?(t.location(in: view))
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if let t = touches.first { TabSwitchClock.touchEnded(at: t.timestamp) }
        state = .failed
        onEnded?()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        if let t = touches.first { TabSwitchClock.touchEnded(at: t.timestamp) }
        state = .failed
        onEnded?()
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

/// The document tab row: Home, then one tab per notebook open in this
/// window, each with a close X. The active tab is lighter, has a chevron that opens the tab menu,
/// and carries the save badge next to its title.
final class DocumentTabBar: UIView, UIScrollViewDelegate {
    static let tabWidth: CGFloat = 226
    /// Narrower tabs in portrait and narrow windows.
    private var tabWidth: CGFloat = DocumentTabBar.tabWidth

    let homeButton: UIButton
    let saveBadge: SaveBadgeView
    var onHome: (() -> Void)?
    var onSelect: ((String) -> Void)?
    /// A finger came down on the title of a tab that is not active (its tap's action comes at the lift): the switch's
    /// head start.
    var onPress: ((String) -> Void)?
    /// That touch ended (`headStartGrace` later, so a tap's switch has taken the head start by then).
    var onPressEnded: ((String) -> Void)?
    /// The tab under the touch that is down (`onPress`).
    private var pressedID: String?
    static let headStartGrace: TimeInterval = 0.3
    /// Tips (onboarding L3, tip 6): the tab ids seen in this app run, so a notebook newly opened as a second tab is
    /// told from a switch (every switch builds a new row).
    private static var seenTabIDs: Set<String> = []
    /// A second notebook just opened as a tab: its editor asks for the tabs tip once it is on screen.
    static var newTabOpened = false
    /// The tabs tip hangs from the new tab, which is the active one (its title button).
    static let newestTabID = "editor.tabMenu"
    var onClose: ((String) -> Void)?
    /// A tab was dragged to another place: `DocumentTabs.move(from:to:)` indices.
    var onMove: ((Int, Int) -> Void)?
    /// Items of the active tab's menu, built when it opens (used when `onMenu` is nil).
    var menuProvider: (() -> [UIMenuElement])?
    /// The active tab's chevron opens the tab popover anchored at this view.
    var onMenu: ((UIView) -> Void)? {
        didSet {
            shown = nil
            rebuildAll = true
        }
    }
    /// The active tab's title action depends on `onMenu`: the next update builds every tab anew.
    private var rebuildAll = false
    /// A tab was dragged down out of the row and let go there: open it in a new window.
    var onTearOff: ((String) -> Void)?
    /// The row behind the tabs (the bar's opaque colour); a lifted tab's fill is a shade off it.
    var rowColor = EditorPalette.barSolid
    /// The open tab's raised segment (`EditorPalette.tabActive`).
    var activeColor = EditorPalette.tabActive { didSet { cells.forEach { $0.applyColors(active: activeColor) } } }
    /// False while the editor closes (a tab switch saves first): taps are ignored. The row
    /// no longer dims for those 60 to
    /// 130 ms; disabling every button flashed all tabs grey but the tapped one, which read as the row
    /// jumping.
    var isEnabled = true {
        didSet { isUserInteractionEnabled = isEnabled }
    }

    private let scroll = UIScrollView()
    /// iPhone (`PhoneChrome`): the row shows one tab, the open one, across its width; the switcher beside it lists
    /// every tab of the window (open one checked), from two tabs on. No reordering by holding a tab.
    private let compact = PhoneLayout.isOn
    /// The phone companion's title menu (`PhoneCompanion.titleMenu`): a back chevron, then the open document's title
    /// without a tab's segment or close X; the title opens a menu with the window's open documents, the tab menu's
    /// actions and Close. The switcher stays hidden (its list is in that menu).
    private let titleMenu = PhoneCompanion.titleMenu
    /// Every tab of the window, for the switcher (the row itself shows only the open one on iPhone).
    private var windowTabs: [DocumentTab] = []
    private var windowActiveID: String?
    private(set) lazy var switcher: UIButton = {
        let b = ChromeButton.make(symbol: "square.on.square", id: "editor.tabSwitcher", label: "Open Notebooks",
                                  pointSize: 18)
        b.showsMenuAsPrimaryAction = true
        b.menu = UIMenu(children: [UIDeferredMenuElement.nibUncached { [weak self] done in
            done(self?.switcherItems() ?? [])
        }])
        b.isHidden = true
        return b
    }()
    /// A hairline after Home (x 60, 28 pt tall), like the ones between tabs.
    private let homeDivider = UIView()
    private let stack = UIStackView()
    private var cells: [TabCell] = []
    private var shown: (ids: [String], titles: [String], active: String?)?
    private struct Drag {
        var cell: TabCell
        var from: Int
        var to: Int
        var startX: CGFloat
        /// The tab's x offset where it showed when it was picked up (a tab grabbed while it still slides).
        var startShift: CGFloat
        var startCenter: CGFloat
        var tornOff = false
    }
    /// How far below the row a tab must be pulled to open in a new window.
    static let tearOffDistance: CGFloat = 70
    private var drag: Drag?

    /// The row width the active tab was last revealed for.
    private var revealedWidth: CGFloat = 0
    /// Where tabs continue past an edge of the scrolled row, they fade out over this width.
    static let edgeFade: CGFloat = 24
    private let fade = ScrollEdgeFade(width: DocumentTabBar.edgeFade)
    /// The window's row position, shared with the rows of the editors before and after this one.
    weak var memory: TabRowMemory? {
        didSet {
            guard memory !== oldValue, let memory else { return }
            needsRestore = memory.offset != nil
            // The row this one takes over from is still on screen (a tab switch, the open tab closed) or just left
            // it: this row's tabs start where that row showed them.
            let handOver = memory.row !== self
                && (memory.row?.window != nil || CACurrentMediaTime() - memory.rowLeftAt < Self.handOverTime)
            inherited = handOver && !memory.ids.isEmpty ? (memory.ids, memory.layout) : nil
            memory.row = self
        }
    }
    private var needsRestore = false
    /// A row that replaced another one less than this long ago takes over its tab places.
    static let handOverTime: CFTimeInterval = 0.5
    /// The tab places of the row this one replaced, until this row first lays out its tabs.
    private var inherited: (ids: [String], x: [String: CGFloat])?
    /// This row's tabs sit at the replaced row's places, waiting for the row to be in a window to slide home.
    private var entrancePending = false
    /// A dropped tab sliding into its place: it keeps its lifted fill until it is there.
    private weak var landingCell: TabCell?
    /// Fading pictures of closed tabs.
    private var ghosts: [UIView] = []

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0 else { return }
        updateTitleBarInset()
        let w = compact ? max(120, scroll.bounds.width - 2 * TabCell.flareRadius)
            : CGFloat(TabInfo.tabWidth(barWidth: Double(bounds.width)))
        if w != tabWidth {
            tabWidth = w
            cells.forEach { $0.setWidth(w) }
        }
        fitLastTab()
        // After a rotation or the first layout (the row was 0 wide when the tabs were
        // built, so the reveal did nothing) the active tab is brought fully into view again.
        if abs(scroll.bounds.width - revealedWidth) > 0.5 { revealActive() }
        updateFade()
        prepareEntrance()
        rememberLayout()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            if memory?.row === self { memory?.rowLeftAt = CACurrentMediaTime() }
        } else {
            startEntrance()
            MacTitleBar.hideSystemBar(in: window?.windowScene)
            updateTitleBarInset()
        }
    }

    /// With five tabs on the 11 inch, the tabs
    /// keep their 226 pt pitch and the last one runs on to 8 pt from the screen edge (972 to 1202, 230
    /// wide). The last tab takes a remainder smaller than `lastTabStretch`; a larger one stays empty row.
    static let lastTabStretch: CGFloat = 24

    private func fitLastTab() {
        guard let last = cells.last, scroll.bounds.width > 0 else { return }
        let room = scroll.bounds.width - 2 * TabCell.flareRadius - tabWidth * CGFloat(cells.count)
        let extra = room > 0.5 && room < Self.lastTabStretch ? room : 0
        for cell in cells { cell.setWidth(cell === last ? tabWidth + extra : tabWidth) }
    }

    /// Scrolls the row so the active tab sits fully inside it, clear of the edge fades.
    private func revealActive() {
        guard scroll.bounds.width > 0 else { return }
        revealedWidth = scroll.bounds.width
        stack.layoutIfNeeded()
        scroll.layoutIfNeeded()
        if needsRestore, let saved = memory?.offset {
            // The first sized layout of a new row: start where the last row was (clamped, the window
            // may have turned), then reveal the active tab from there.
            needsRestore = false
            let maxOffset = max(0, scroll.contentSize.width - scroll.bounds.width)
            scroll.contentOffset.x = min(max(0, saved), maxOffset)
        }
        guard let active = cells.first(where: \.isActive) else { return }
        let frame = active.convert(active.bounds, to: scroll)
        let maxOffset = max(0, scroll.contentSize.width - scroll.bounds.width)
        let pad = Self.edgeFade + 4
        var x = scroll.contentOffset.x
        if frame.minX - pad < x { x = frame.minX - pad }
        if frame.maxX + pad > x + scroll.bounds.width { x = frame.maxX + pad - scroll.bounds.width }
        x = min(max(0, x), maxOffset)
        if abs(x - scroll.contentOffset.x) > 0.5 { scroll.contentOffset.x = x }
        updateFade()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateFade()
        // A new row reads the window's position before it writes its own. Not only on screen: a new
        // row first lays out (and reveals its active tab) before it joins the window.
        if !needsRestore, scroll.bounds.width > 0 { memory?.offset = scroll.contentOffset.x }
    }

    private func updateFade() { fade.update(scroll) }

    init(saveBadge: SaveBadgeView) {
        self.saveBadge = saveBadge
        // The Home glyph is 13 x 13.5 centred at x 34 (it was 16.5 at 29.75).
        homeButton = PhoneCompanion.titleMenu
            ? ChromeButton.make(symbol: "chevron.backward", id: "editor.close", label: "Documents", pointSize: 17)
            : ChromeButton.make(symbol: "home", id: "editor.close", label: "Home", pointSize: 13.4, canvas: true)
        super.init(frame: .zero)
        homeButton.addAction(UIAction { [weak self] _ in
            TabSwitchClock.rowButtonFired()
            self?.onHome?()
        }, for: .primaryActionTriggered)
        // Home is drawn like the inactive tabs' titles. The title menu's back chevron: the open title's
        // colour, centred in its 44 pt target.
        let titleMenu = titleMenu
        homeButton.configurationUpdateHandler = { b in
            var c = b.configuration
            c?.baseForegroundColor = titleMenu ? (b.isHighlighted ? EditorPalette.tabTextPressed : EditorPalette.tabTextActive)
                : b.isHighlighted ? EditorPalette.tabTextPressed : EditorPalette.tabText
            c?.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: titleMenu ? 0 : 8.5, bottom: 0, trailing: 0)
            b.configuration = c
        }
        // Hover (the Mac): a rounded square on the glyph, as tall as the open tab's pill and on its band, not the
        // button's whole 60 x 36 target.
        let side = HoverShape.Size.tabRowIcon
        PointerChrome.setShape(.centered(width: side, height: side, corner: HoverShape.Size.iconCorner), on: homeButton)
        homeDivider.backgroundColor = EditorPalette.tabSeparator
        homeDivider.isHidden = titleMenu
        homeDivider.translatesAutoresizingMaskIntoConstraints = false
        scroll.showsHorizontalScrollIndicator = false
        // With Reduce Transparency iOS 26 draws the hard scroll edge effect, a 1 px line
        // across the tab row under the status bar that split the one bar; the row needs no edge effect.
        for edge in [scroll.topEdgeEffect, scroll.leftEdgeEffect, scroll.rightEdgeEffect, scroll.bottomEdgeEffect] {
            edge.isHidden = true
        }
        scroll.alwaysBounceHorizontal = false
        // Mac title row (`MacTitleBar`): the hidden title bar's band is top safe area, and a row a hair shorter than its
        // content once rounded to pixels (37.5 pt at 77 %) scrolls vertically, so the system inset the tabs by that band
        // and they left the row. The row is a horizontal strip: no safe area insets.
        if MacTitleBar.isOn { scroll.contentInsetAdjustmentBehavior = .never }
        scroll.delegate = self
        stack.axis = .horizontal
        stack.alignment = .bottom
        stack.spacing = 0
        for v in [homeButton, scroll, homeDivider] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        // The tab switch's field event starts at the finger's touch-down, not at the button's touch-up action.
        let witness = TabRowTouchWitness()
        witness.onBegan = { [weak self] p in self?.pressBegan(at: p) }
        witness.onEnded = { [weak self] in self?.pressEnded() }
        addGestureRecognizer(witness)
        // Home is 60 x 36 at the left edge, the first tab starts 8 pt after it. The title menu's back
        // chevron is a 44 pt target.
        if titleMenu { ChromeButton.size(homeButton, 44, 44) } else { ChromeButton.size(homeButton, 60, 36) }
        NSLayoutConstraint.activate([
            homeLeading,
            homeButton.bottomAnchor.constraint(equalTo: bottomAnchor),
            // The scroll view starts a flare's width early (and its content as much later), so
            // the active tab's outward bottom corners (`TabCell.flareRadius`) were not clipped. The
            // current segment has no flares; the padding stays so the tabs stay where they were.
            scroll.leadingAnchor.constraint(equalTo: homeButton.trailingAnchor, constant: 8 - TabCell.flareRadius),
            homeDivider.leadingAnchor.constraint(equalTo: homeButton.trailingAnchor),
            homeDivider.widthAnchor.constraint(equalToConstant: TabCell.dividerWidth),
            homeDivider.heightAnchor.constraint(equalToConstant: TabCell.dividerHeight),
            homeDivider.centerYAnchor.constraint(equalTo: bottomAnchor, constant: -18),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: TabCell.flareRadius),
            // The last tab's outward corner needs the flare's width after it: the tabs end 8 pt from
            // the screen edge.
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -TabCell.flareRadius),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
        ])
        if compact {
            switcher.translatesAutoresizingMaskIntoConstraints = false
            addSubview(switcher)
            ChromeButton.size(switcher, 44, 36)
            NSLayoutConstraint.activate([
                switcher.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -4),
                switcher.bottomAnchor.constraint(equalTo: bottomAnchor),
                // With one tab the switcher is hidden and the tab runs on to the row's end.
                scroll.trailingAnchor.constraint(equalTo: switcher.leadingAnchor).withPriority(.defaultHigh),
                scroll.trailingAnchor.constraint(lessThanOrEqualTo: safeAreaLayoutGuide.trailingAnchor),
            ])
            switcherCollapsed = scroll.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor)
        } else {
            scroll.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor).isActive = true
        }
    }

    /// iPhone, one tab: the tab runs to the row's end (the hidden switcher gives up its room).
    private var switcherCollapsed: NSLayoutConstraint?

    // MARK: Mac title bar mode (`MacTitleBar`)

    /// Home's place: the row's leading edge, after the window buttons in title bar mode.
    private lazy var homeLeading = homeButton.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor)
    private func updateTitleBarInset() {
        let inset = MacTitleBar.windowButtonsInset(for: self)
        if homeLeading.constant != inset { homeLeading.constant = inset }
    }


    /// The switcher's menu: every open notebook of the window; a tap on another one switches to it.
    private func switcherItems() -> [UIMenuElement] {
        let items: [UIMenuElement] = windowTabs.enumerated().map { i, tab in
            let active = tab.id == windowActiveID
            let a = UIAction(title: tab.title, image: NibIcon.image("notebook"), state: active ? .on : .off) { [weak self] _ in
                guard let self, isEnabled, !active else { return }
                TabSwitchClock.rowButtonFired()
                onSelect?(tab.id)
            }
            a.accessibilityIdentifier = "editor.tabSwitcher.\(i)"
            return a
        }
        return [UIMenu(title: "Open Notebooks", options: .displayInline, children: items)]
    }

    /// The phone companion's title menu: the window's open documents (the open one checked; from two on), Close, then
    /// the tab menu's own actions.
    private func titleMenuItems(activeID: String) -> [UIMenuElement] {
        var out: [UIMenuElement] = []
        if windowTabs.count >= 2 {
            let docs: [UIMenuElement] = windowTabs.enumerated().map { i, tab in
                let active = tab.id == activeID
                let a = UIAction(title: tab.title, image: NibIcon.image("notebook"), state: active ? .on : .off) { [weak self] _ in
                    guard let self, isEnabled, !active else { return }
                    TabSwitchClock.rowButtonFired()
                    onSelect?(tab.id)
                }
                a.accessibilityIdentifier = "editor.tabSwitcher.\(i)"
                return a
            }
            out.append(UIMenu(title: "Open Documents", options: .displayInline, children: docs))
        }
        let title = windowTabs.first { $0.id == activeID }?.title ?? ""
        let close = UIAction(title: "Close", image: NibIcon.image("xmark")) { [weak self] _ in
            guard let self, isEnabled else { return }
            TabSwitchClock.rowButtonFired()
            noteClosing(activeID)
            onClose?(activeID)
        }
        close.accessibilityIdentifier = "editor.tabClose"
        close.accessibilityLabel = "Close \(title)"
        // Close sits with the open documents, above the tab menu's own rows (whose order stays the iPad's), so it is
        // in sight in a short landscape menu.
        out.append(UIMenu(options: .displayInline, children: [close]))
        out.append(contentsOf: menuProvider?() ?? [])
        return out
    }

    /// iPhone: the tabs the row shows (the open one) and the switcher's state for the window's `tabs`.
    private func phoneTabs(_ tabs: [DocumentTab], activeID: String?) -> [DocumentTab] {
        windowTabs = tabs
        windowActiveID = activeID
        let shows = PhoneChrome.switcherShown(tabCount: tabs.count) && !titleMenu
        switcher.isHidden = !shows
        switcherCollapsed?.isActive = !shows
        switcher.accessibilityValue = "\(tabs.count) open"
        let open = tabs.filter { $0.id == activeID }
        return open.isEmpty ? Array(tabs.prefix(1)) : open
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var lastTabs: [DocumentTab] = []

    /// Head start: the touch-down on an inactive tab's title (from the row's witness, not the button, which sees it
    /// only at the lift). Its notebook starts opening now; nothing on screen changes until the lift
    /// (`EditorTabsController.editorMayLeave`).
    private func pressBegan(at p: CGPoint) {
        pressedID = nil
        guard isEnabled, cells.count == lastTabs.count else { return }
        for (i, cell) in cells.enumerated() where !cell.isActive {
            let b = cell.titleButton
            guard b.bounds.contains(b.convert(p, from: self)) else { continue }
            pressedID = lastTabs[i].id
            onPress?(lastTabs[i].id)
            return
        }
    }

    private func pressEnded() {
        guard let id = pressedID else { return }
        pressedID = nil
        // A newer touch down on a tab by then keeps what it opened (the same tab's notebook is reused, not reopened);
        // its own end decides.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.headStartGrace) { [weak self] in
            guard let self, pressedID == nil else { return }
            onPressEnded?(id)
        }
    }

    /// Shows `id` as the active tab at once (a tab tap, before the editor behind it changes).
    private func showActive(_ id: String) {
        guard lastTabs.contains(where: { $0.id == id }), shown?.active != id else { return }
        update(tabs: lastTabs, activeID: id)
    }

    /// Brings the row to the list, titles and active tab given. A tab whose title and state did not change keeps its
    /// view; on a row on screen every tab slides from where it shows now to its new place, a new tab fades in and a
    /// closed one fades out where it was (before, the row was rebuilt and every change snapped).
    func update(tabs all: [DocumentTab], activeID: String?) {
        let tabs = compact ? phoneTabs(all, activeID: activeID) : all
        lastTabs = tabs
        let next = (tabs.map(\.id), tabs.map(\.title), activeID)
        if let shown, shown.ids == next.0, shown.titles == next.1, shown.active == next.2 { return }
        let previous = shown
        shown = next
        let animates = previous != nil && window != nil && scroll.bounds.width > 0
        // Where every tab shows now (mid-slide included), in the row's content.
        var shownAt: [String: CGRect] = [:]
        for cell in cells {
            shownAt[cell.tabID] = cell.layer.presentation()?.frame ?? cell.frame
            cell.layer.removeAllAnimations()
            // Laid out without the offsets (a held tab's, the room made for it): `frame` is then its place.
            cell.transform = .identity
        }
        // A list change under a held tab ends the hold (its indices no longer apply).
        if let d = drag {
            drag = nil
            land(d.cell)
        }
        let old = Dictionary(cells.map { ($0.tabID, $0) }, uniquingKeysWith: { a, _ in a })
        let ids = Set(next.0)
        for cell in cells where !ids.contains(cell.tabID) {
            if animates, let frame = shownAt[cell.tabID] { fadeOut(cell, from: frame) }
            stack.removeArrangedSubview(cell)
            cell.removeFromSuperview()
        }
        let rebuild = rebuildAll
        rebuildAll = false
        var nextCells: [TabCell] = []
        for (i, tab) in tabs.enumerated() {
            let isActive = tab.id == activeID
            if !rebuild, let cell = old[tab.id], cell.title == tab.title, cell.isActive == isActive {
                nextCells.append(cell)
            } else {
                if let cell = old[tab.id] {
                    stack.removeArrangedSubview(cell)
                    cell.removeFromSuperview()
                }
                if isActive { saveBadge.removeFromSuperview() }
                nextCells.append(makeCell(tab, index: i, active: isActive))
            }
        }
        for cell in nextCells where cell.superview === stack { stack.removeArrangedSubview(cell) }
        for (i, cell) in nextCells.enumerated() {
            stack.insertArrangedSubview(cell, at: i)
            let nextIsActive = i + 1 < tabs.count && tabs[i + 1].id == activeID
            // Separators only between tabs, none after the last one.
            cell.place(index: i, divider: !cell.isActive && !nextIsActive && i != tabs.count - 1)
        }
        cells = nextCells
        if let landing = landingCell, cells.contains(where: { $0 === landing }) { stack.bringSubviewToFront(landing) }
        homeDivider.isHidden = tabs.first?.id == activeID
        if let activeID, tabs.count >= 2, !Self.seenTabIDs.isEmpty, !Self.seenTabIDs.contains(activeID) {
            Self.newTabOpened = true
        }
        Self.seenTabIDs.formUnion(tabs.map(\.id))
        fitLastTab()
        layoutIfNeeded()
        revealActive()
        if animates {
            for cell in cells {
                if let frame = shownAt[cell.tabID] {
                    cell.transform = Self.shift(from: frame, to: cell.frame)
                } else {
                    cell.transform = .identity
                    cell.alpha = 0
                }
            }
            #if DEBUG
            if let landing = landingCell { traceLanding(landing) }
            #endif
            settle()
        } else {
            for cell in cells {
                cell.transform = .identity
                cell.alpha = 1
            }
            landingDone()
        }
        prepareEntrance()
        rememberLayout()
    }

    /// The offset that shows a tab laid out at `to` where it showed at `from` (no offset under half a point).
    private static func shift(from: CGRect, to: CGRect) -> CGAffineTransform {
        let dx = from.minX - to.minX, dy = from.minY - to.minY
        return abs(dx) < 0.5 && abs(dy) < 0.5 ? .identity : CGAffineTransform(translationX: dx, y: dy)
    }

    /// Every tab slides home (`NibMotion.panel`, as the tabs that make room for a dragged one) and fades in
    /// (`NibMotion.control`). Reduce Motion: they are home at once and only the fade animates. Interruptible: the next
    /// change starts from where the tabs show.
    private func settle() {
        if UIAccessibility.isReduceMotionEnabled {
            cells.forEach { $0.transform = .identity }
        }
        NibMotion.animate(NibMotion.panel) {
            self.cells.forEach { $0.transform = .identity }
        } completion: { [weak self] finished in
            if finished { self?.landingDone() }
        }
        NibMotion.animate(NibMotion.control) {
            self.cells.forEach { $0.alpha = 1 }
        }
    }

    /// A closed tab fades out where it showed (`NibMotion.control`) while its neighbours close the gap over it.
    private func fadeOut(_ cell: TabCell, from frame: CGRect) {
        guard let picture = cell.snapshotView(afterScreenUpdates: false) else { return }
        picture.frame = frame
        picture.alpha = CGFloat(cell.layer.presentation()?.opacity ?? Float(cell.alpha))
        picture.isUserInteractionEnabled = false
        picture.accessibilityElementsHidden = true
        stack.insertSubview(picture, at: 0)
        ghosts.append(picture)
        NibMotion.animate(NibMotion.control) {
            picture.alpha = 0
        } completion: { [weak self] _ in
            picture.removeFromSuperview()
            self?.ghosts.removeAll { $0 === picture }
        }
    }

    /// The row of an editor that replaced another starts its tabs where that row showed them, when the list changed
    /// (a tab closed or opened under the switch); a plain switch moves nothing.
    private func prepareEntrance() {
        guard let from = inherited, !cells.isEmpty, scroll.bounds.width > 0 else { return }
        inherited = nil
        guard from.ids != cells.map(\.tabID) else { return }
        stack.layoutIfNeeded()
        for cell in cells {
            if let x = from.x[cell.tabID] {
                let dx = x - cell.frame.minX
                cell.transform = abs(dx) < 0.5 ? .identity : CGAffineTransform(translationX: dx, y: 0)
            } else {
                cell.alpha = 0
            }
        }
        // The open tab that closed under the switch fades out where it was.
        if let closing = memory?.closing, !from.x.isEmpty, CACurrentMediaTime() - closing.at < Self.closingPictureLife,
           let x = from.x[closing.id], !cells.contains(where: { $0.tabID == closing.id }), let first = cells.first {
            memory?.closing = nil
            let picture = closing.picture
            picture.frame = CGRect(x: x, y: first.frame.minY, width: picture.bounds.width, height: first.frame.height)
            picture.isUserInteractionEnabled = false
            picture.accessibilityElementsHidden = true
            stack.insertSubview(picture, at: 0)
            ghosts.append(picture)
            entranceGhosts.append(picture)
        }
        entrancePending = true
        startEntrance()
    }

    /// How long a closing tab's picture waits for the next row (its editor saves first).
    static let closingPictureLife: CFTimeInterval = 5
    /// Closed tabs' pictures that fade out when the entrance starts.
    private var entranceGhosts: [UIView] = []

    /// The open tab's close X was tapped: keep a picture of it for the row that takes over.
    private func noteClosing(_ id: String) {
        guard let cell = cells.first(where: { $0.tabID == id }), cell.isActive, window != nil,
              let picture = cell.snapshotView(afterScreenUpdates: false) else { return }
        picture.bounds = CGRect(origin: .zero, size: cell.bounds.size)
        memory?.closing = (id, picture, CACurrentMediaTime())
    }

    private func startEntrance() {
        guard entrancePending, window != nil, !entranceWaits else { return }
        // From the next frame: the new editor's first frame comes after the rest of its build, and a motion started
        // now would show from half way (in a recording, a new tab's fade was half done on its first frame).
        entranceWaits = true
        NextFrame.run { [weak self] in
            guard let self else { return }
            entranceWaits = false
            runEntrance()
        }
    }

    private var entranceWaits = false

    private func runEntrance() {
        guard entrancePending, window != nil else { return }
        entrancePending = false
        settle()
        let pictures = entranceGhosts
        entranceGhosts = []
        for picture in pictures {
            NibMotion.animate(NibMotion.control) {
                picture.alpha = 0
            } completion: { [weak self] _ in
                picture.removeFromSuperview()
                self?.ghosts.removeAll { $0 === picture }
            }
        }
    }

    /// Writes this row's tab places to the window's memory (only the newest row writes).
    private func rememberLayout() {
        guard let memory, memory.row === self, scroll.bounds.width > 0, !cells.isEmpty else { return }
        memory.ids = cells.map(\.tabID)
        memory.layout = Dictionary(cells.map { ($0.tabID, $0.center.x - $0.bounds.width / 2) }, uniquingKeysWith: { a, _ in a })
    }

    /// The dropped tab is in its place: it loses its lifted fill and shows its divider again.
    private func landingDone() {
        guard let cell = landingCell else { return }
        landingCell = nil
        // Its lifted fill fades (a one-frame change read as a flicker).
        NibMotion.crossFade(cell, duration: NibMotion.control) {
            cell.lift(nil)
            cell.applyColors(active: activeColor)
            cell.showsDivider = true
        }
    }

    /// Lets go of a held tab: it slides back or on to its place (`settle`), keeping its lifted fill until it is there.
    private func land(_ cell: TabCell) {
        if landingCell !== cell { landingDone() }
        landingCell = cell
    }

    private func makeCell(_ tab: DocumentTab, index i: Int, active isActive: Bool) -> TabCell {
        let cell = TabCell(tab: tab, index: i, width: tabWidth, active: isActive, divider: false,
                           badge: isActive ? saveBadge : nil, titleMenu: titleMenu)
        cell.applyColors(active: activeColor)
        if titleMenu {
            // The phone companion: the title opens the menu; nothing to reorder, no close X.
            cell.titleButton.showsMenuAsPrimaryAction = true
            cell.titleButton.menu = UIMenu(children: [UIDeferredMenuElement.nibUncached { [weak self] done in
                done(self?.titleMenuItems(activeID: tab.id) ?? [])
            }])
            return cell
        }
        cell.closeButton.addAction(UIAction { [weak self] _ in
            TabSwitchClock.rowButtonFired()
            self?.noteClosing(tab.id)
            self?.onClose?(tab.id)
        }, for: .primaryActionTriggered)
        if isActive, onMenu != nil {
            cell.titleButton.addAction(UIAction { [weak self, weak cell] _ in
                guard let self, let cell else { return }
                onMenu?(cell.titleButton)
            }, for: .primaryActionTriggered)
        } else if isActive {
            cell.titleButton.showsMenuAsPrimaryAction = true
            cell.titleButton.menu = UIMenu(children: [UIDeferredMenuElement.nibUncached { [weak self] done in
                done(self?.menuProvider?() ?? [])
            }])
        } else {
            cell.titleButton.addAction(UIAction { [weak self] _ in
                guard let self, isEnabled else { return }
                TabSwitchClock.rowButtonFired()
                AppTips.center.used(.tabs)
                onSelect?(tab.id)
                // The tapped tab is the active one from this frame on; the next
                // editor builds the same row, so nothing changes when it takes
                // over. A switch that fails (the save did not finish) reloads the real active tab.
                DispatchQueue.main.async { [weak self] in self?.showActive(tab.id) }
            }, for: .primaryActionTriggered)
        }
        // Pointer first (the Mac): a right click on a tab moves or closes it from a menu, so reordering is not
        // only a held drag.
        if InputStyleMode.isPointerFirst { cell.addInteraction(UIContextMenuInteraction(delegate: self)) }
        // A hovered tab's pill hides the separators on both its sides, as the open tab's does (Safari).
        cell.onHover = { [weak self, weak cell] on in
            guard let self, let cell, let i = cells.firstIndex(where: { $0 === cell }) else { return }
            cell.hoverHidesDivider(on)
            if i > 0 { cells[i - 1].hoverHidesDivider(on) } else { PointerChrome.fade(homeDivider, in: !on) }
        }
        // Hold and drag to reorder. A hold so that a quick swipe still
        // scrolls a long tab row on iPad. iPhone: one tab in the row, nothing to reorder.
        if compact { return cell }
        // Mac (`MacTitleBar`): the row is the window's title bar, whose band moves the window when
        // a press is held and then dragged; a tab moves as soon as it is dragged instead (as in Safari), which the
        // band leaves to the tab. A click still selects (a pan begins only on movement).
        if MacTitleBar.isOn {
            let pan = UIPanGestureRecognizer(target: self, action: #selector(reorder(_:)))
            scroll.panGestureRecognizer.require(toFail: pan)
            cell.titleButton.addGestureRecognizer(pan)
            return cell
        }
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(reorder(_:)))
        hold.minimumPressDuration = 0.3
        hold.allowableMovement = 10
        // On the title button: a recognizer on the cell lost to the button's own tracking (and on
        // Mac the bare tab row drags the window).
        cell.titleButton.addGestureRecognizer(hold)
        return cell
    }

    @objc private func reorder(_ g: UIGestureRecognizer) {
        var view = g.view
        while let v = view, !(v is TabCell) { view = v.superview }
        guard let cell = view as? TabCell, let from = cells.firstIndex(where: { $0 === cell }) else { return }
        let x = g.location(in: stack).x
        // Pulled well below the tab row, the tab lifts off to become its own window.
        let tornOff = g.location(in: self).y > bounds.height + Self.tearOffDistance && onTearOff != nil
            && WindowOpener.supportsMultipleWindows
        switch g.state {
        case .began:
            guard isEnabled, cells.count > 1 || onTearOff != nil else {
                g.state = .cancelled
                return
            }
            // A tab picked up while it still slides is held where it shows.
            let shownShift = cell.layer.presentation()?.affineTransform().tx ?? cell.transform.tx
            cell.layer.removeAllAnimations()
            cell.transform = CGAffineTransform(translationX: shownShift, y: 0)
            cell.alpha = 1
            if landingCell !== cell { landingDone() }
            landingCell = nil
            drag = Drag(cell: cell, from: from, to: from, startX: x, startShift: shownShift,
                        startCenter: cell.center.x + shownShift)
            stack.bringSubviewToFront(cell)
            // A lifted tab gets an opaque segment a shade off the row, so its title does not run into
            // the tabs it passes. No box shadow: the dark blurred rectangle spilled over the
            // neighbours and the tool row.
            if !cell.isActive { cell.lift(Self.liftedColor(over: rowColor, traits: traitCollection)) }
            cell.showsDivider = false
            UISelectionFeedbackGenerator().selectionChanged()
        case .changed:
            guard var d = drag, d.cell === cell else { return }
            let dx = x - d.startX
            let dy = max(0, g.location(in: self).y - bounds.height)
            cell.transform = CGAffineTransform(translationX: d.startShift + dx, y: min(dy, Self.tearOffDistance + 12))
            cell.alpha = tornOff ? 0.6 : 1
            if tornOff != d.tornOff {
                d.tornOff = tornOff
                drag = d
                UISelectionFeedbackGenerator().selectionChanged()
            }
            let to = DocumentTabs.dropIndex(widths: cells.map { Double($0.frame.width) }, dragging: d.from,
                                            midX: Double(d.startCenter + dx))
            guard to != d.to else { return }
            d.to = to
            drag = d
            let width = Double(cell.frame.width)
            NibMotion.animate(NibMotion.panel) {
                for (i, other) in self.cells.enumerated() where other !== cell {
                    let shift = DocumentTabs.dragShift(of: i, dragging: d.from, to: to, width: width)
                    other.transform = CGAffineTransform(translationX: CGFloat(shift), y: 0)
                }
            }
        case .ended, .cancelled, .failed:
            guard let d = drag, d.cell === cell else { return }
            drag = nil
            let move = g.state == .ended && d.to != d.from && !tornOff
            let tearOff = g.state == .ended && tornOff
            land(cell)
            let before = shown?.ids
            if move {
                // The row takes the new order at once and every tab slides from where it shows: the dropped one from
                // where the finger left it into its place, the others on from where they made room.
                onMove?(d.from, d.to)
            } else if tearOff, let id = before?[safe: d.from] {
                onTearOff?(id)
            }
            // Not moved, or the editor did not take the move (busy): every tab slides back.
            if shown?.ids == before { settle() }
        default:
            break
        }
    }

    #if DEBUG
    /// UI test probe (`-NibTestHooks`): `editor.tabLanding`'s value is the last dropped tab's landing,
    /// `start=<x offset from its place when the row took the drop>;trace=<offset at each frame after>`.
    private lazy var landingProbe: UILabel = {
        let probe = UILabel(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        probe.alpha = 0.02
        probe.isUserInteractionEnabled = false
        probe.isAccessibilityElement = true
        probe.accessibilityIdentifier = "editor.tabLanding"
        probe.accessibilityValue = "none"
        addSubview(probe)
        return probe
    }()

    private func traceLanding(_ cell: TabCell) {
        guard EditorTestHooks.isEnabled else { return }
        let probe = landingProbe
        let start = cell.transform.tx
        probe.accessibilityValue = "pending"
        TabLandingTrace.run(cell) { trace in
            probe.accessibilityValue = String(format: "start=%.1f;trace=", start)
                + trace.map { String(format: "%.1f", $0) }.joined(separator: ",")
        }
    }
    #endif

    /// The lifted tab's fill, opaque and neutral like the bar: the row colour 8% towards white in dark
    /// mode, 6% towards black in light (white would read as the open tab's segment).
    static func liftedColor(over row: UIColor, traits: UITraitCollection) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        row.resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a)
        if traits.userInterfaceStyle == .light {
            let k: CGFloat = 0.94
            return UIColor(red: r * k, green: g * k, blue: b * k, alpha: 1)
        }
        let k: CGFloat = 0.08
        return UIColor(red: r + (1 - r) * k, green: g + (1 - g) * k, blue: b + (1 - b) * k, alpha: 1)
    }

    /// The active tab's title button (the anchor of the tab menu).
    var activeTitleButton: UIButton? { cells.first(where: \.isActive)?.titleButton }
}

/// One tab: title (with a chevron when active), the save badge when active, and a close X.
private final class TabCell: UIView {
    /// The row's padding before the first and after the last tab. It was sized for 8 pt
    /// outward flares at the active tab's foot; the current segment has none, but the padding stays
    /// so no tab moves.
    static let flareRadius: CGFloat = 8
    /// The open tab is a raised
    /// rounded segment like a segmented control's, drawn inside the cell (the cell's 36 pt frame and
    /// width never change): 2 pt in from each side, 32 pt tall, radius 10.
    static let segmentInset: CGFloat = 2
    static let segmentRadius: CGFloat = 10
    /// The close X is 6.5 x 6.5 pt; `xmark` light at 12 pt drew
    /// 11.5, so 6.8 pt draws 6.5.
    static let closePointSize: CGFloat = 6.8
    /// The active tab's close: an 18 pt round soft fill behind the X, centred in the 40 x 42 target.
    static let closeFillSide: CGFloat = 18
    /// The tab title: 10 pt cap height (15 pt text had 10.5 to 11), so 14 pt.
    static let titleFont: CGFloat = 14
    /// The active tab chevron: 8 x 4 pt, 9.5 pt after the title (it was 10 x 6, 6.5 after).
    static let chevronPointSize: CGFloat = 8
    static let chevronPadding: CGFloat = 7
    /// 1 pt separators (`EditorPalette.tabSeparator`) between inactive tabs, centred on the
    /// titles, hidden next to the open tab. The segment no longer reaches the tool
    /// row, so they are shorter than the tab.
    static let dividerWidth: CGFloat = 1
    static let dividerHeight: CGFloat = 20
    var showsDivider = true { didSet { divider.alpha = showsDivider ? 1 : 0 } }
    let titleButton: UIButton
    let closeButton: UIButton
    let isActive: Bool
    /// The tab this cell shows (a cell keeps its tab; a new title or state builds a new cell).
    let tabID: String
    let title: String
    private let divider = UIView()
    /// The raised segment: the open tab's, or a lifted tab's while it is dragged.
    private let segment = UIView()
    /// Hover on an inactive tab (the Mac): the segment's shape in the hover tint, faded in and out (`HoverShape`). The
    /// open tab shows none, as Safari's; its close button and menu have their own.
    private let hoverPill = UIView()
    private var activeColor = EditorPalette.tabActive
    private var liftedColor: UIColor?
    var buttons: [UIButton] { [titleButton, closeButton] }

    private var widthConstraints: [NSLayoutConstraint] = []

    func setWidth(_ w: CGFloat) { widthConstraints.forEach { if $0.constant != w { $0.constant = w } } }

    /// The phone companion's title menu (`PhoneCompanion.titleMenu`): the title alone, larger, no segment or close X.
    private let plainTitle: Bool

    init(tab: DocumentTab, index: Int, width: CGFloat, active: Bool, divider showDivider: Bool, badge: SaveBadgeView?,
         titleMenu: Bool = false) {
        isActive = active
        plainTitle = titleMenu
        // The title menu lets the editor's focus go while it is open, or the keyboard comes up over it (`MenuFocus`).
        if titleMenu {
            let b = MenuFocusButton(type: .system)
            b.endsEditing = true
            titleButton = b
        } else {
            titleButton = UIButton(type: .system)
        }
        tabID = tab.id
        title = tab.title
        closeButton = ChromeButton.make(symbol: "xmark", id: active ? "editor.tabClose" : "editor.tabClose.\(index)",
                                        label: "Close \(tab.title)", pointSize: Self.closePointSize)
        super.init(frame: .zero)
        accessibilityIdentifier = "editor.tab.\(index)"
        segment.isUserInteractionEnabled = false
        segment.layer.cornerRadius = Self.segmentRadius
        segment.layer.cornerCurve = .continuous
        // Light mode's 1 pt soft shadow under the white segment (none in dark, where the segment is a
        // lighter grey on the bar).
        segment.layer.shadowColor = UIColor.black.cgColor
        segment.layer.shadowOffset = CGSize(width: 0, height: 0.5)
        segment.layer.shadowRadius = 1
        addSubview(segment)
        hoverPill.isUserInteractionEnabled = false
        // Softer than the other hover tints: a hovered tab never looks as raised as the open one (in dark mode the
        // full tint came out lighter than the open tab's pill).
        hoverPill.backgroundColor = PointerChrome.hoverFillSoft
        hoverPill.layer.cornerRadius = Self.segmentRadius
        hoverPill.layer.cornerCurve = .continuous
        hoverPill.alpha = 0
        if InputStyleMode.isPointerFirst, !active, !titleMenu {
            addSubview(hoverPill)
            addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:))))
        }
        // The iPad (pointer or Pencil): the system's highlight in the pill's own shape (2 pt in, corner 10).
        if !InputStyleMode.isPointerFirst, !active, !titleMenu {
            PointerChrome.installSystemHover(on: self, shape: .inset(dx: Self.segmentInset, dy: Self.segmentInset,
                                                                    corner: Self.segmentRadius))
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _: UITraitCollection) in
            self.applySegment()
        }

        var config = UIButton.Configuration.plain()
        var title = AttributedString(tab.title)
        // 15 pt titles, 12 pt in from the tab's left edge; inactive ones dimmer. The mockup's
        // open title is semibold; that would widen the open tab's title button (its frame follows the
        // title), so it keeps the regular weight.
        title.font = titleMenu ? .preferredFont(forTextStyle: .headline) : .systemFont(ofSize: Self.titleFont, weight: .regular)
        config.attributedTitle = title
        config.titleLineBreakMode = .byTruncatingTail
        config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0)
        if active {
            config.image = NibIcon.native("chevron.down")
            config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: titleMenu ? 11 : Self.chevronPointSize,
                                                                                      weight: titleMenu ? .semibold : .light)
            config.imagePlacement = .trailing
            config.imagePadding = Self.chevronPadding
        }
        config.baseForegroundColor = active ? EditorPalette.tabTextActive : EditorPalette.tabText
        titleButton.configuration = config
        titleButton.contentHorizontalAlignment = .leading
        titleButton.accessibilityIdentifier = active ? "editor.tabMenu" : "editor.tabTitle.\(index)"
        titleButton.accessibilityLabel = active ? (titleMenu ? "\(tab.title), document menu" : "\(tab.title), tab menu") : "Tab \(tab.title)"
        titleButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let content = UIStackView(arrangedSubviews: [titleButton] + (badge.map { [$0] } ?? []))
        content.axis = .horizontal
        content.alignment = .center
        content.spacing = 6
        divider.backgroundColor = EditorPalette.tabSeparator
        divider.isHidden = !showDivider
        for v in [content, closeButton, divider] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        // Close: a 40 x 42 target flush with the tab's right edge, a small cross; on the open tab the
        // cross sits on a round soft fill (the fill is the button's background, inset, so the target
        // keeps its size).
        ChromeButton.size(closeButton, 40, 42)
        closeButton.isHidden = titleMenu
        // Hover (the Mac): the open tab's 18 pt circle, on every tab, inside the pill; on the open tab it deepens the
        // circle already there (one shape), not a 40 x 42 square around it.
        PointerChrome.setShape(.circle(diameter: HoverShape.Size.closeCircle), on: closeButton)
        if active { PointerChrome.setColor(PointerChrome.hoverFillOverRest, on: closeButton) }
        // The open tab's title opens its menu: on hover its chevron gets the same 18 pt circle as the close X, so the
        // two things the open tab does read alike, inside its pill.
        if active, !titleMenu {
            PointerChrome.install(on: titleButton, tooltip: "Tab Menu", shape: .circle(diameter: HoverShape.Size.closeCircle))
        }
        closeButton.configurationUpdateHandler = { b in
            var c = b.configuration
            c?.baseForegroundColor = !b.isEnabled ? EditorPalette.tabCloseDisabled
                : active ? EditorPalette.tabCloseActive : EditorPalette.tabClose
            if active {
                let dx = (40 - Self.closeFillSide) / 2, dy = (42 - Self.closeFillSide) / 2
                c?.background.backgroundInsets = NSDirectionalEdgeInsets(top: dy, leading: dx, bottom: dy, trailing: dx)
                c?.background.cornerRadius = Self.closeFillSide / 2
                c?.background.backgroundColor = EditorPalette.tabCloseFill
            }
            b.configuration = c
        }
        // The width is exact, whatever the title. It was a
        // priority 249 wish over a `>=` minimum, which lost to the title's compression resistance (250):
        // a title over about 170 pt widened its tab, by a different amount when active (chevron, save
        // badge) than when not, so every switch moved the tabs after it. Long titles truncate instead.
        let exact = widthAnchor.constraint(equalToConstant: width)
        widthConstraints = [exact]
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: titleMenu ? 44 : 36),
            exact,
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: titleMenu ? 0 : 12),
            content.centerYAnchor.constraint(equalTo: centerYAnchor),
            content.trailingAnchor.constraint(lessThanOrEqualTo: closeButton.leadingAnchor, constant: -4),
            titleButton.heightAnchor.constraint(equalToConstant: titleMenu ? 44 : 36),
            titleButton.widthAnchor.constraint(lessThanOrEqualToConstant: titleMenu ? 600 : 200),
            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            divider.trailingAnchor.constraint(equalTo: trailingAnchor),
            divider.centerYAnchor.constraint(equalTo: centerYAnchor),
            divider.widthAnchor.constraint(equalToConstant: Self.dividerWidth),
            divider.heightAnchor.constraint(equalToConstant: Self.dividerHeight),
        ])
        if !active {
            // The whole title area selects the tab.
            titleButton.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -4).isActive = true
        }
        applySegment()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The tab's place in the row: its index in the accessibility ids, and the separator after it.
    func place(index: Int, divider showDivider: Bool) {
        accessibilityIdentifier = "editor.tab.\(index)"
        if !isActive {
            closeButton.accessibilityIdentifier = "editor.tabClose.\(index)"
            titleButton.accessibilityIdentifier = "editor.tabTitle.\(index)"
        }
        divider.isHidden = !showDivider
    }

    func applyColors(active color: UIColor) {
        activeColor = color
        applySegment()
    }

    /// A dragged inactive tab shows the segment in `fill`; nil puts it back.
    func lift(_ fill: UIColor?) {
        liftedColor = fill
        applySegment()
    }

    @objc private func hovered(_ g: UIHoverGestureRecognizer) {
        let on = g.state == .began || g.state == .changed
        guard on != isHovered else { return }
        isHovered = on
        PointerChrome.fade(hoverPill, in: on && liftedColor == nil)
        onHover?(on && liftedColor == nil)
    }

    /// The pointer entered (true) or left this inactive tab (the Mac).
    var onHover: ((Bool) -> Void)?

    /// Hides this tab's separator while it or the tab after it is hovered; shows it again as it was.
    func hoverHidesDivider(_ hide: Bool) {
        UIView.animate(withDuration: hide ? HoverShape.fadeIn : HoverShape.fadeOut, delay: 0,
                       options: [.beginFromCurrentState, .allowUserInteraction]) { [self] in
            divider.alpha = hide || !showsDivider ? 0 : 1
        }
    }

    private var isHovered = false

    private func applySegment() {
        let fill: UIColor? = plainTitle ? nil : isActive ? activeColor : liftedColor
        if liftedColor != nil { hoverPill.alpha = 0 }
        segment.isHidden = fill == nil
        segment.backgroundColor = fill
        segment.layer.shadowOpacity = isActive && traitCollection.userInterfaceStyle == .light ? 0.12 : 0
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let frame = bounds.insetBy(dx: Self.segmentInset, dy: MacTitleBar.isOn ? MacTitleBar.segmentInsetY : Self.segmentInset)
        guard segment.frame != frame else { return }
        segment.frame = frame
        hoverPill.frame = frame
        segment.layer.shadowPath = UIBezierPath(roundedRect: segment.bounds, cornerRadius: Self.segmentRadius).cgPath
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

/// Runs `action` once, at the next display frame.
@MainActor
private final class NextFrame: NSObject {
    private let action: () -> Void
    private var link: CADisplayLink?

    private init(_ action: @escaping () -> Void) { self.action = action }

    static func run(_ action: @escaping () -> Void) {
        let f = NextFrame(action)
        let link = CADisplayLink(target: f, selector: #selector(tick))
        f.link = link
        link.add(to: .main, forMode: .common)
    }

    @objc private func tick() {
        link?.invalidate()
        link = nil
        action()
    }
}

#if DEBUG
/// Samples a landing tab's shown x offset from its place once per frame for 0.4 s (`editor.tabLanding`).
@MainActor
private final class TabLandingTrace: NSObject {
    private weak var cell: UIView?
    private var trace: [CGFloat] = []
    private let began = CACurrentMediaTime()
    private let done: ([CGFloat]) -> Void
    private var link: CADisplayLink?

    private init(cell: UIView, done: @escaping ([CGFloat]) -> Void) {
        self.cell = cell
        self.done = done
    }

    static func run(_ cell: UIView, done: @escaping ([CGFloat]) -> Void) {
        let t = TabLandingTrace(cell: cell, done: done)
        let link = CADisplayLink(target: t, selector: #selector(tick))
        t.link = link
        link.add(to: .main, forMode: .common)
    }

    @objc private func tick() {
        guard let cell, CACurrentMediaTime() - began < 0.4 else {
            link?.invalidate()
            link = nil
            done(trace)
            return
        }
        let shown = cell.layer.presentation()?.frame.minX ?? cell.frame.minX
        trace.append(shown - cell.frame.minX)
    }
}
#endif

extension DocumentTabBar: UIContextMenuInteractionDelegate {
    /// The Mac: Move Left, Move Right and Close Tab for the right-clicked tab (Safari's tab menu).
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard isEnabled, let cell = interaction.view as? TabCell, let i = cells.firstIndex(where: { $0 === cell }) else { return nil }
        let id = cell.tabID, count = cells.count
        return UIContextMenuConfiguration.nib(from: interaction.view, at: location, actionProvider: { [weak self] _ in
            var moves: [UIMenuElement] = []
            if i > 0 { moves.append(UIAction(title: "Move Tab Left") { _ in self?.onMove?(i, i - 1) }) }
            if i < count - 1 { moves.append(UIAction(title: "Move Tab Right") { _ in self?.onMove?(i, i + 1) }) }
            let close = UIAction(title: "Close Tab") { _ in
                self?.noteClosing(id)
                self?.onClose?(id)
            }
            return UIMenu(children: [UIMenu(options: .displayInline, children: moves), close])
        })
    }
}
