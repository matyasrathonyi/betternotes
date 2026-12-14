import Foundation
import CoreGraphics

/// The Mac's own popup and context menus (pointer-friendly menus with icons): one
/// level of a menu as pure state. Rows, submenu rows, section headers and separators; one selected row that the
/// pointer and the keys move; type to select. The app draws it (`PointerMenu`); submenus are further levels.
public struct PointerMenuLevel: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case row, submenu, header, separator }

    public struct Entry: Sendable, Equatable {
        public let kind: Kind
        public let title: String
        public let enabled: Bool

        public init(_ kind: Kind, title: String = "", enabled: Bool = true) {
            self.kind = kind
            self.title = title
            self.enabled = enabled
        }
    }

    public let entries: [Entry]
    /// The selected entry (always a selectable one), nil when none is.
    public private(set) var selected: Int?

    public init(entries: [Entry]) {
        self.entries = entries
    }

    /// Rows and submenu rows that are enabled can be selected; headers, separators and dimmed rows cannot.
    public func isSelectable(_ i: Int) -> Bool {
        guard entries.indices.contains(i) else { return false }
        let e = entries[i]
        return (e.kind == .row || e.kind == .submenu) && e.enabled
    }

    private var selectable: [Int] { entries.indices.filter(isSelectable) }

    /// Down (`step` 1) and Up (-1). Nothing selected: Down takes the first row, Up the last. At an end it wraps, as
    /// macOS menus do.
    public mutating func move(_ step: Int) {
        let rows = selectable
        guard !rows.isEmpty else { selected = nil; return }
        guard let current = selected, let i = rows.firstIndex(of: current) else {
            selected = step >= 0 ? rows.first : rows.last
            return
        }
        let n = rows.count
        selected = rows[((i + step) % n + n) % n]
    }

    /// Home and Page Up.
    public mutating func first() { selected = selectable.first }

    /// End and Page Down.
    public mutating func last() { selected = selectable.last }

    /// The pointer over entry `i` (nil: over no row of this level). A header, separator or dimmed row clears the
    /// selection, as in a macOS menu, so a click there does nothing.
    public mutating func hover(_ i: Int?) {
        guard let i, isSelectable(i) else { selected = nil; return }
        selected = i
    }

    /// Sets the selection directly (an opened submenu keeps its parent row selected).
    public mutating func select(_ i: Int?) {
        guard let i else { selected = nil; return }
        if isSelectable(i) { selected = i }
    }

    /// Type to select: the first selectable row whose title starts with `prefix` (case and accents ignored), searched
    /// from the top. Returns false and keeps the selection when none does.
    @discardableResult
    public mutating func typeSelect(_ prefix: String) -> Bool {
        let p = Self.fold(prefix)
        guard !p.isEmpty, let hit = selectable.first(where: { Self.fold(entries[$0].title).hasPrefix(p) }) else { return false }
        selected = hit
        return true
    }

    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).trimmingCharacters(in: .whitespaces)
    }
}

/// Typed letters build one prefix while they come less than `timeout` seconds apart, as in a macOS menu.
public struct TypeSelectBuffer: Sendable, Equatable {
    public static let timeout: Double = 1.0
    public private(set) var text = ""
    private var last: Double = -.infinity

    public init() {}

    /// Adds `characters` typed at `time` (seconds) and returns the prefix to look for.
    public mutating func add(_ characters: String, at time: Double) -> String {
        if time - last > Self.timeout { text = "" }
        last = time
        text += characters
        return text
    }
}

/// Where a menu goes: never partly off `bounds` (the window, inset); a menu taller than `bounds` gets its height
/// and scrolls.
public enum PointerMenuPlacement {
    /// Under `anchor` (a button), its leading edge on the button's; over it when there is not room below and more
    /// room above; the larger side, scrolling, when neither fits.
    public static func below(anchor: CGRect, size: CGSize, in bounds: CGRect, gap: CGFloat = 4) -> CGRect {
        let below = bounds.maxY - (anchor.maxY + gap)
        let above = (anchor.minY - gap) - bounds.minY
        let height: CGFloat
        let y: CGFloat
        if size.height <= below || below >= above {
            height = min(size.height, max(0, below))
            y = anchor.maxY + gap
        } else {
            height = min(size.height, max(0, above))
            y = anchor.minY - gap - height
        }
        return CGRect(x: clampX(anchor.minX, width: size.width, in: bounds), y: y, width: min(size.width, bounds.width),
                      height: height)
    }

    /// A context menu: its top left at the pointer; to the left of the pointer when it would run past the right edge;
    /// moved up when it would run past the bottom; the window's height, scrolling, when taller.
    public static func atPoint(_ p: CGPoint, size: CGSize, in bounds: CGRect) -> CGRect {
        var x = p.x
        if x + size.width > bounds.maxX { x = p.x - size.width }
        let height = min(size.height, bounds.height)
        var y = p.y
        if y + height > bounds.maxY { y = bounds.maxY - height }
        return CGRect(x: clampX(x, width: size.width, in: bounds), y: max(bounds.minY, y), width: min(size.width, bounds.width),
                      height: height)
    }

    /// A submenu beside its row (`row`, the row's frame; `parent`, the parent menu's frame): its first row level with
    /// the parent row (`inset` is the menu's top inset), to the right of the parent, to the left when there is no room
    /// on the right; moved up when it would run past the bottom.
    public static func submenu(row: CGRect, parent: CGRect, size: CGSize, in bounds: CGRect, inset: CGFloat,
                               overlap: CGFloat = 2) -> CGRect {
        var x = parent.maxX - overlap
        if x + size.width > bounds.maxX, parent.minX - size.width + overlap >= bounds.minX {
            x = parent.minX - size.width + overlap
        }
        let height = min(size.height, bounds.height)
        var y = row.minY - inset
        if y + height > bounds.maxY { y = bounds.maxY - height }
        return CGRect(x: clampX(x, width: size.width, in: bounds), y: max(bounds.minY, y), width: min(size.width, bounds.width),
                      height: height)
    }

    static func clampX(_ x: CGFloat, width: CGFloat, in bounds: CGRect) -> CGFloat {
        max(bounds.minX, min(x, bounds.maxX - width))
    }
}

/// Press on a menu button, drag to a row, release: picks that row, as in a macOS menu. A release over no row closes
/// the menu after a drag or a long press, and leaves it open after a click (the menu then waits for a second click).
public enum PointerMenuRelease {
    /// Pointer travel (points) from the press that counts as a drag.
    public static let dragDistance: CGFloat = 5
    /// Press length (seconds) that counts as a press and hold.
    public static let holdTime: Double = 0.4

    public enum Outcome: Sendable, Equatable { case pick, close, stayOpen }

    public static func outcome(overRow: Bool, travelled: CGFloat, held: Double) -> Outcome {
        let dragged = travelled >= dragDistance || held >= holdTime
        if overRow && dragged { return .pick }
        return dragged ? .close : .stayOpen
    }
}

/// The one switch: pointer-first devices use the app's own menus unless launched with
/// `-NibMacNativeMenus YES`, which brings the system menus back.
public enum PointerMenuChoice {
    public static let nativeArgument = "-NibMacNativeMenus"

    public static func usesOwnMenus(style: InputStyle, arguments: [String]) -> Bool {
        guard style.isPointerFirst else { return false }
        guard let i = arguments.firstIndex(of: nativeArgument), i + 1 < arguments.count else { return true }
        return !["yes", "1", "true"].contains(arguments[i + 1].lowercased())
    }
}

extension MenuMetrics {
    /// The Mac's popup and context menus (`PointerMenu`), in iPad points (77 % on the Mac): 30 pt rows (23 Mac
    /// points; macOS's own are 22, the slash menu's 21.5), 17 pt titles (13 Mac points, macOS menu text), 24 pt section
    /// headers, 6 pt insets, 10 pt corners.
    public static let pointerMenu = MenuMetrics(rowHeight: 30, headerHeight: 24, titleSize: 17, headerSize: 13, inset: 6,
                                                corner: 10, selectionCorner: 4)
}

/// The editor panels' density (More, Add Page, the board panels): touch-sized on the iPad and the iPhone, pointer
/// density on the Mac (the Mac is keyboard and trackpad first; a finger-sized popover is wrong there).
/// `-NibMacTouchPanels YES` keeps the touch sizes on the Mac.
public enum PanelDensityChoice {
    public static let touchArgument = "-NibMacTouchPanels"

    public static func isDense(style: InputStyle, arguments: [String]) -> Bool {
        guard style.isPointerFirst else { return false }
        guard let i = arguments.firstIndex(of: touchArgument), i + 1 < arguments.count else { return true }
        return !["yes", "1", "true"].contains(arguments[i + 1].lowercased())
    }
}

/// The Nib-look panel's spacing and sizes, in iPad points (77 % on the Mac). `touch` is the approved iPad panel;
/// `pointer` the same panel at the Mac menus' density: 32 pt rows (25 Mac points), the
/// spacing steps two thirds, the same type. The corners still nest: card = panel - inset, control = card - inset.
public struct PanelDensityMetrics: Sendable, Equatable {
    public var width: CGFloat
    public var panelRadius: CGFloat
    public var tight: CGFloat
    public var gap: CGFloat
    public var inset: CGFloat
    public var lead: CGFloat
    public var iconBox: CGFloat
    public var labelBaseline: CGFloat
    /// A section label's line box (12 pt caps).
    public var labelLine: CGFloat
    public var backHeader: CGFloat
    public var backRowCentre: CGFloat
    public var rowHeight: CGFloat
    public var tileHeight: CGFloat
    public var iconPoint: CGFloat
    public var tileIconBox: CGFloat
    public var titlePoint: CGFloat
    public var tilePoint: CGFloat
    public var valuePoint: CGFloat
    public var labelPoint: CGFloat
    public var buttonSize: CGSize
    public var fieldSize: CGSize
    /// The space over and under a row's content when it grows past one line.
    public var rowPad: CGFloat
    /// A switch's scale in a row (UIKit's switch is 31 pt tall).
    public var switchScale: CGFloat

    public var cardRadius: CGFloat { panelRadius - inset }
    public var controlRadius: CGFloat { cardRadius - inset }
    public var titleLead: CGFloat { lead + iconBox + inset }
    public var labelLead: CGFloat { inset + tight }
    public var sectionGap: CGFloat { inset + labelLine + tight }
    public var firstLabelBlock: CGFloat { inset + 2 + labelLine + tight }

    public static let touch = PanelDensityMetrics(
        width: 340, panelRadius: 34, tight: 6, gap: 8, inset: 12, lead: 14, iconBox: 20, labelBaseline: 9, labelLine: 15,
        backHeader: 49, backRowCentre: 30, rowHeight: 44, tileHeight: 62, iconPoint: 18, tileIconBox: 22, titlePoint: 15,
        tilePoint: 11.5, valuePoint: 14, labelPoint: 12, buttonSize: CGSize(width: 36, height: 30),
        fieldSize: CGSize(width: 64, height: 30), rowPad: 7, switchScale: 1)

    public static let pointer = PanelDensityMetrics(
        width: 320, panelRadius: 20, tight: 4, gap: 6, inset: 8, lead: 10, iconBox: 18, labelBaseline: 6, labelLine: 14,
        backHeader: 36, backRowCentre: 21, rowHeight: 32, tileHeight: 54, iconPoint: 16, tileIconBox: 18, titlePoint: 15,
        tilePoint: 11, valuePoint: 14, labelPoint: 11, buttonSize: CGSize(width: 30, height: 24),
        fieldSize: CGSize(width: 56, height: 24), rowPad: 4, switchScale: 0.75)

    /// A panel page's measure (Add Page, the board panels) at this density: rows, gaps and insets scale with the
    /// rows (44 to 32), never under `minimum`.
    public func scaled(_ touchValue: CGFloat, minimum: CGFloat = 0) -> CGFloat {
        guard self != .touch else { return touchValue }
        return max(minimum, (touchValue * rowHeight / PanelDensityMetrics.touch.rowHeight).rounded())
    }
}
