import Foundation

/// The editor's centre tool group in its set and order (`Lasso Selection`,
/// divider, `Writing`, `Eraser`, `Text`, `Element`, `Image`, `Shapes`, `Sticky Note`,
/// `Laser Pointer`, divider, `Record`, `Accessories`). Host-testable rules for which
/// tools stay selected after one use, which ones move into `More Tools` in a narrow window, and
/// what the overflow shows. The UIKit buttons live in the app (`EditorTopBar`).
public enum EditorToolbar {
    public enum Item: String, CaseIterable, Sendable, Codable {
        case lasso, writing, eraser, text, element, image, shapes, stickyNote, laser, record, accessories

        /// The accessibility label and tooltip text.
        public var title: String {
            switch self {
            case .lasso: "Lasso Selection"
            case .writing: "Writing"
            case .eraser: "Eraser"
            case .text: "Text"
            case .element: "Element"
            case .image: "Image"
            case .shapes: "Shapes"
            case .stickyNote: "Sticky Note"
            case .laser: "Laser Pointer"
            case .record: "Record"
            case .accessories: "Accessories"
            }
        }

        /// The title in the `More Tools` popover (plural there).
        public var overflowTitle: String {
            self == .stickyNote ? "Sticky Notes" : title
        }

        /// The accessibility identifier of the top-row button. `tool.lasso` and `tool.eraser` keep
        /// their old names so UI tests and showcase scenes still find them.
        public var identifier: String {
            switch self {
            case .stickyNote: "tool.stickyNote"
            default: "tool.\(rawValue)"
            }
        }

        /// A tool the page works with (selected tile) rather than an action that opens something.
        public var isTool: Bool { self != .record && self != .accessories }

        /// Lasso, Writing, Eraser and Laser stay selected; Text, Element, Image,
        /// Shapes and Sticky Note go back to Lasso after one use.
        public var isSticky: Bool {
            switch self {
            case .lasso, .writing, .eraser, .laser: true
            case .text, .element, .image, .shapes, .stickyNote: false
            case .record, .accessories: true
            }
        }

        /// Shows a chevron when selected and opens its options on a second tap (Lasso, Laser).
        public var hasOptionsChevron: Bool { self == .lasso || self == .laser }

        /// Has no options capsule under the tool row, so the navy strip shows there.
        public var showsEmptyStrip: Bool { self == .lasso || self == .laser }
    }

    /// The group left of the second divider, in order.
    public static let tools: [Item] = [.lasso, .writing, .eraser, .text, .element, .image, .shapes, .stickyNote, .laser]
    /// Right of the second divider.
    public static let actions: [Item] = [.record, .accessories]
    /// What moves into `More Tools` when the row is narrow (portrait).
    public static let overflowItems: [Item] = [.stickyNote, .laser]

    /// The row metrics in points.
    public static let toolWidth: Double = 46
    public static let toolPitch: Double = 50
    public static let compactToolWidth: Double = 34

    /// The centre group's width with every tool in the row, and with the overflow folded.
    public static func groupWidth(compact: Bool, overflow: Bool, lastOverflow: Item?) -> Double {
        let w = compact ? compactToolWidth + 4 : toolPitch
        var count = Double(tools.count)
        if overflow {
            count -= Double(overflowItems.count)
            count += 1 // More Tools
            if lastOverflow != nil { count += 1 }
        }
        // Two dividers (9 each) plus Record (41) and Accessories (57).
        return count * w + 18 + 41 + 57
    }

    /// Whether Sticky Note and Laser Pointer fold into `More Tools` for a centre group that may be
    /// `available` points wide. Portrait iPad Pro 11 (834 pt) folds; landscape (1210 pt) does not.
    public static func shouldFold(available: Double) -> Bool {
        overflowCount(available: available, layout: standardRow, lastOverflow: nil) > 0
    }

    /// The full row (every tool shown), which `slots(folded:)` and `shouldFold` describe. Nib's
    /// default leaves Elements and Laser Pointer out (`ChromeLayout.defaultTools`).
    public static let standardRow = ChromeLayout(tools: EditorToolbar.Item.customizable, writingTools: WritingTool.allCases)

    /// The top-row items in order for a folded or full row (`moreTools` marks the overflow button).
    /// The overflow tool used last sits in the row next to `More Tools`, so a student who
    /// switches between Lasso and the laser does not open the popover each time.
    public enum Slot: Equatable, Sendable {
        case item(Item)
        case divider
        case moreTools
        /// An accessory the user put in the toolbar, between Record and Accessories.
        case accessory(ChromeLayout.Accessory)
    }

    public static func slots(folded: Bool, lastOverflow: Item?) -> [Slot] {
        slots(layout: standardRow, overflow: folded ? overflowItems.count : 0, lastOverflow: lastOverflow)
    }

    /// The row for a customised toolbar: Lasso, divider (neither in the Mac's reader, `ChromeLayout.showsLasso`),
    /// the visible tools in the user's order
    /// with the last `overflow` of them folded into `More Tools` (the one used last stays in the row),
    /// divider, Record, the accessories put in the toolbar, Accessories.
    /// `bar`: what left the bar because even the fully folded row did not fit (`barFolds`). Record and Accessories
    /// (with the accessories put in the toolbar) then sit in `More Tools` too; with neither left, the second divider
    /// goes as well.
    public static func slots(layout: ChromeLayout, overflow: Int, lastOverflow: Item?, bar: Set<BarItem> = []) -> [Slot] {
        let visible = layout.tools
        let folded = Array(visible.suffix(max(0, min(overflow, visible.count - 1))))
        var out: [Slot] = layout.showsLasso ? [.item(.lasso), .divider] : []
        for item in visible where !folded.contains(item) { out.append(.item(item)) }
        if let last = lastOverflow, folded.contains(last) { out.append(.item(last)) }
        if !folded.isEmpty || foldsRowItems(layout: layout, bar: bar) { out.append(.moreTools) }
        var after: [Slot] = []
        if layout.showsRecord, !bar.contains(.record) { after.append(.item(.record)) }
        if !bar.contains(.accessories) {
            after += layout.accessories.map { .accessory($0) }
            after.append(.item(.accessories))
        }
        if !after.isEmpty {
            if !out.isEmpty { out.append(.divider) }
            out += after
        }
        return out
    }

    /// Record or Accessories left the row for `More Tools` (`barFolds`).
    public static func foldsRowItems(layout: ChromeLayout, bar: Set<BarItem>) -> Bool {
        bar.contains(.accessories) || (layout.showsRecord && bar.contains(.record))
    }

    // MARK: The narrow bar

    /// The bar's buttons that leave it when even the fully folded tool row would not fit between the left and right
    /// groups (a 320 pt Split View column: the groups took 248 pt and left 42 for a row that needs about 200, so the
    /// buttons drew over each other). Record and Accessories go into `More Tools`; Search, Share and Add Page go into
    /// the More panel. Sidebar, Editing Mode, Lasso, the first tool, `More Tools` and More always stay.
    public enum BarItem: String, CaseIterable, Sendable {
        case accessories, search, share, addPage, record

        /// Search, Share and Add Page: buttons of the left and right groups.
        public var isPageAction: Bool { self == .search || self == .share || self == .addPage }
    }

    /// The order they leave in: Accessories first, Record last (its button turns red while recording).
    public static let barFoldOrder: [BarItem] = [.accessories, .search, .share, .addPage, .record]

    /// The bar's metrics in points (`EditorTopBar.build`): 36 pt page buttons 8 apart in each group; 4 pt from the
    /// row's edges, 8 from each group to the tool row and 10 more slack (`EditorTopBar.layoutSubviews`).
    public static let pageButtonWidth: Double = 36
    public static let groupSpacing: Double = 8
    public static let rowInsets: Double = 4 + 10 + 16

    /// What leaves the bar in a row `row` points wide (safe area taken off). Nothing when the tool row fits at its
    /// narrowest (34 pt buttons, every foldable tool folded, the overflow tool used last in the row as well, so a tap
    /// in `More Tools` never changes this); otherwise the fewest of `barFoldOrder` that make it fit, or all of them.
    /// Rows wide enough today (each one down to the narrowest Split View that did not overlap) keep every button.
    /// `pageActions` false (a host with no More panel rows for them) keeps Search, Share and Add Page in the bar.
    public static func barFolds(row: Double, layout: ChromeLayout, pageActions: Bool) -> Set<BarItem> {
        let order = barFoldOrder.filter { pageActions || !$0.isPageAction }
        for k in 0...order.count {
            let bar = Set(order.prefix(k))
            if narrowestRowWidth(layout: layout, bar: bar) <= available(row: row, bar: bar) { return bar }
        }
        return Set(order)
    }

    /// Room for the tool row between the left group (Sidebar, Search, Editing Mode) and the right one (Add Page,
    /// Share, More) once `bar` left.
    public static func available(row: Double, bar: Set<BarItem>) -> Double {
        func group(_ n: Int) -> Double { Double(n) * pageButtonWidth + Double(max(0, n - 1)) * groupSpacing }
        let left = group(3 - (bar.contains(.search) ? 1 : 0))
        let right = group(3 - (bar.contains(.share) ? 1 : 0) - (bar.contains(.addPage) ? 1 : 0))
        return row - rowInsets - left - right
    }

    /// The tool row at its narrowest: every tool but the first folded, the overflow tool used last beside
    /// `More Tools`, each button at its 34 pt floor (More Tools 37), the gaps of `EditorTopBar.rebuildCenter`.
    public static func narrowestRowWidth(layout: ChromeLayout, bar: Set<BarItem>) -> Double {
        let n = max(0, layout.tools.count - 1)
        let last = overflowed(layout: layout, overflow: n).first
        return rowWidth(slots(layout: layout, overflow: n, lastOverflow: last, bar: bar))
    }

    /// The width of `slots` with 34 pt buttons: 3.5 pt each side of the divider after the Lasso, 7.5 of the one before
    /// Record, 13 after Record, 4 elsewhere.
    public static func rowWidth(_ slots: [Slot]) -> Double {
        var width = 0.0
        var dividers = 0
        for (i, slot) in slots.enumerated() {
            let isLast = i == slots.count - 1
            switch slot {
            case .divider:
                let half = dividerHalfGap(index: dividers, in: slots)
                width += half + 1 + half
                dividers += 1
                continue
            case .moreTools: width += 37
            case .item, .accessory: width += compactToolWidth
            }
            if isLast || slots[i + 1] == .divider { continue }
            width += slot == .item(.record) ? 13 : 4
        }
        return width
    }

    /// The gap each side of the row's `index`-th divider: 3.5 pt after the Lasso, 7.5 before Record.
    public static func dividerHalfGap(index: Int, in slots: [Slot]) -> Double {
        index == 0 && slots.first == .item(.lasso) ? 3.5 : 7.5
    }

    /// The tools in `More Tools` for this layout and overflow count.
    public static func overflowed(layout: ChromeLayout, overflow: Int) -> [Item] {
        Array(layout.tools.suffix(max(0, min(overflow, layout.tools.count - 1))))
    }

    /// How many tools fold into `More Tools` so the group fits in `available` points: none when all fit,
    /// otherwise enough of the last ones (two at least, so Sticky Note and Laser
    /// Pointer fold together in portrait).
    /// `bar`: Record and Accessories in `More Tools` (`barFolds`) take no room in the row.
    public static func overflowCount(available: Double, layout: ChromeLayout, lastOverflow: Item?,
                                     bar: Set<BarItem> = []) -> Int {
        let record = layout.showsRecord && !bar.contains(.record)
        let accessories = !bar.contains(.accessories)
        let rowFolds = foldsRowItems(layout: layout, bar: bar)
        func width(_ n: Int) -> Double {
            var count = Double(layout.tools.count + (layout.showsLasso ? 1 : 0) - n)
            if n > 0 || rowFolds { count += 1 }
            if n > 0, lastOverflow.map({ overflowed(layout: layout, overflow: n).contains($0) }) == true { count += 1 }
            if accessories { count += Double(layout.accessories.count) }
            let after = (record ? 41.0 : 0) + (accessories ? 57 : 0)
            let lasso = layout.showsLasso ? 9.0 : 0 // the divider after it
            return count * toolPitch + lasso + (after > 0 ? 9 + after : 0)
        }
        if width(0) <= available { return 0 }
        var n = min(2, max(0, layout.tools.count - 1))
        while n < layout.tools.count - 1, width(n) > available { n += 1 }
        return n
    }
}

/// What the editor chrome shows, from the user's Settings (`EditorPreferences`: `toolbar`,
/// `toolPosition`, `undoRedoPosition`). Decoded here from the same stored JSON. Unknown names are skipped, an empty list falls back to the default.
public struct ChromeLayout: Sendable, Equatable {
    public enum Accessory: String, Sendable, CaseIterable {
        case showRecordings, zoomWindow, ruler, timeKeeper

        public var title: String {
            switch self {
            case .showRecordings: "Show Recordings"
            case .zoomWindow: "Zoom Window"
            case .ruler: "Ruler"
            case .timeKeeper: "Time Keeper"
            }
        }
    }

    /// Visible tools after Lasso, in order (`Writing Tools` ... `Laser Pointer`).
    public var tools: [EditorToolbar.Item]
    /// Visible Writing sub-tools, in order.
    public var writingTools: [WritingTool]
    /// Accessories shown in the toolbar.
    public var accessories: [Accessory]
    /// `Tool Position` Bottom: the tool row docks at the bottom of the window.
    public var toolsAtBottom: Bool
    /// `Undo and Redo Position` Right.
    public var undoOnRight: Bool
    /// Record removed in Toolbar Customization > Accessories.
    public var showsRecord = true

    /// Settings' default (`ToolbarTool.defaultVisible`): no Elements and no Laser Pointer.
    public static let defaultTools: [EditorToolbar.Item] = EditorToolbar.Item.defaultVisible

    /// True when the Laser Pointer is in the row only because the iPad mirrors or presents (`presenting`).
    public internal(set) var showsPresentingLaser = false
    /// The Lasso and its divider lead the row; not in the Mac's reader (`InkInputPolicy.isReader`), where the page is
    /// always under the Lasso and the button only showed that.
    public internal(set) var showsLasso = true

    public init(tools: [EditorToolbar.Item] = ChromeLayout.defaultTools, writingTools: [WritingTool] = WritingTool.defaultVisible,
                accessories: [Accessory] = [], toolsAtBottom: Bool = false, undoOnRight: Bool = false) {
        self.tools = tools
        self.writingTools = writingTools
        self.accessories = accessories
        self.toolsAtBottom = toolsAtBottom
        self.undoOnRight = undoOnRight
    }

    /// The chrome's part of Settings (`EditorPreferences`).
    public init(_ p: EditorPreferences) {
        let t = p.toolbar.normalized()
        self.init(tools: t.tools, writingTools: t.writingTools,
                  accessories: t.accessories.compactMap { Accessory(rawValue: $0.rawValue) },
                  toolsAtBottom: p.toolPosition == .bottom, undoOnRight: p.undoRedoPosition == .right)
        showsRecord = t.showsRecord
    }

    /// The row while an external display, AirPlay mirroring or Nib's presentation is on (the laser
    /// shows only while mirroring): the Laser Pointer joins in the last slot of the tools unless the
    /// user already put it in the toolbar, and leaves again when `on` turns false. The tools before it keep
    /// their places, so with the row's leading end held (`EditorTopBar`) nothing else moves.
    public func presenting(_ on: Bool) -> ChromeLayout {
        guard on, !tools.contains(.laser) else { return self }
        var out = self
        out.tools.append(.laser)
        out.showsPresentingLaser = true
        return out
    }

    /// The UserDefaults key and change notification of `EditorPreferences`.
    public static let defaultsKey = EditorPreferences.defaultsKey
    public static let didChange = EditorPreferences.didChange

    /// Reads stored Settings JSON; the default layout when absent or unreadable.
    public static func decode(_ data: Data?) -> ChromeLayout {
        ChromeLayout(data.flatMap { try? JSONDecoder().decode(EditorPreferences.self, from: $0) } ?? EditorPreferences())
    }

    /// The current Settings (cached by `EditorPreferences`).
    public static func load() -> ChromeLayout { ChromeLayout(EditorPreferences.current) }
}

extension WritingTool {
    /// The `ToolState` tool behind it.
    public var tool: ToolState.Tool {
        switch self {
        case .pen: .pen
        case .pencil: .pencil
        case .highlighter: .highlighter
        case .tape: .tape
        case .drawShape: .drawShape
        }
    }

    public init?(_ tool: ToolState.Tool) {
        switch tool {
        case .pen: self = .pen
        case .pencil: self = .pencil
        case .highlighter: self = .highlighter
        case .tape: self = .tape
        case .drawShape: self = .drawShape
        case .lasso, .eraser: return nil
        }
    }

    public var identifier: String { "tool.\(rawValue)" }
}

extension ToolState {
    /// The top-row item the current tool belongs to.
    public var toolbarItem: EditorToolbar.Item { tool.toolbarItem }
}

extension ToolState.Tool {
    /// The top-row item this tool belongs to: Pen, Pencil and Highlighter are `Writing`.
    public var toolbarItem: EditorToolbar.Item {
        switch self {
        case .lasso: .lasso
        case .pen, .pencil, .highlighter, .tape, .drawShape: .writing
        case .eraser: .eraser
        }
    }
}
