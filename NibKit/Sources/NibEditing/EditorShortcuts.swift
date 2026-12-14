import Foundation

/// The editor's keyboard shortcuts (hardware keyboard on iPad, Mac Catalyst). Pure data so the table is host
/// tested; the app turns each entry into a `UIKeyCommand`.
public struct EditorShortcut: Sendable, Equatable {
    public enum Action: String, Sendable, CaseIterable {
        case lasso, pen, pencil, highlighter, eraser
        /// Tape A, Draw Shape D; Writing Tools W goes back to the Writing sub-tool used last.
        case tape, drawShape, writingTools
        /// The Text tool (Text mode) and the Image tool (Photos picker); not `ToolState` tools.
        case text, image
        /// The object tools and text commands (Sticky Note N, Shapes S, Underline Cmd-U, Link Cmd-K).
        case stickyNote, shapes, underline, link
        case undo, redo, newPage, zoomIn, zoomOut, actualSize, zoomToFit, closeNotebook, toggleSidebar
        /// Cmd-1 to Cmd-8: the window's first to eighth document tab. Cmd-9 is Zoom to Fit, so tabs stop at Cmd-8.
        case tab1, tab2, tab3, tab4, tab5, tab6, tab7, tab8
        /// Close All Tabs (Opt+Cmd+W), Next and Previous Tab (the system's Ctrl-Tab and Shift-Ctrl-Tab).
        case closeAllTabs, nextTab, previousTab
        /// First, Last, Next and Previous Page (Home, End, Page Down and Page Up). Jump to Page
        /// (Opt+Cmd+G) is the Go menu item (`AppMenu`), which the editor answers with `askJumpToPage()` once its
        /// window publishes a `NibMenuTarget`.
        case firstPage, lastPage, nextPage, previousPage

        /// 0 for `tab1` up to 7 for `tab8`; nil for every other action.
        public var tabIndex: Int? {
            let tabs: [Action] = [.tab1, .tab2, .tab3, .tab4, .tab5, .tab6, .tab7, .tab8]
            return tabs.firstIndex(of: self)
        }

        /// The tool this action selects, for the single-key tool shortcuts.
        public var tool: ToolState.Tool? {
            switch self {
            case .lasso: .lasso
            case .pen: .pen
            case .pencil: .pencil
            case .highlighter: .highlighter
            case .eraser: .eraser
            case .tape: .tape
            case .drawShape: .drawShape
            default: nil
            }
        }
    }

    public struct Modifiers: OptionSet, Sendable, Hashable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let command = Modifiers(rawValue: 1)
        public static let shift = Modifiers(rawValue: 2)
        public static let option = Modifiers(rawValue: 4)
        public static let control = Modifiers(rawValue: 8)
    }

    public let action: Action
    /// The key, lowercase for letters.
    public let input: String
    public let modifiers: Modifiers
    public let title: String
    /// A second key for the same action (Cmd-= next to Cmd-+); left out of the shortcut overlay.
    public let isAlternate: Bool

    public init(_ action: Action, _ input: String, _ modifiers: Modifiers = [], _ title: String,
                alternate: Bool = false) {
        self.action = action
        self.input = input
        self.modifiers = modifiers
        self.title = title
        self.isAlternate = alternate
    }

    /// Lasso V, Pen P, Pencil 2, Highlighter H, Tape A, Draw Shape D, Writing Tools W, Eraser E, Text T, Image I (single keys); Undo Cmd-Z,
    /// Redo Shift-Cmd-Z; Zoom In Cmd-+, Zoom Out Cmd--, Actual Size Cmd-0, Zoom to Fit Cmd-9;
    /// Close tab Cmd-W; Show/Hide Sidebar Ctrl-Cmd-S; New Page
    /// Shift-Cmd-N.
    public static let all: [EditorShortcut] = [
        EditorShortcut(.lasso, "v", [], "Lasso"),
        EditorShortcut(.pen, "p", [], "Pen"),
        EditorShortcut(.pencil, "2", [], "Pencil"),
        EditorShortcut(.highlighter, "h", [], "Highlighter"),
        EditorShortcut(.eraser, "e", [], "Eraser"),
        EditorShortcut(.tape, "a", [], "Tape"),
        EditorShortcut(.drawShape, "d", [], "Draw Shape"),
        EditorShortcut(.writingTools, "w", [], "Writing Tools"),
        EditorShortcut(.text, "t", [], "Text"),
        EditorShortcut(.image, "i", [], "Image"),
        EditorShortcut(.stickyNote, "n", [], "Sticky Note"),
        EditorShortcut(.shapes, "s", [], "Shapes"),
        EditorShortcut(.underline, "u", [.command], "Underline"),
        EditorShortcut(.link, "k", [.command], "Link"),
        EditorShortcut(.undo, "z", [.command], "Undo"),
        EditorShortcut(.redo, "z", [.command, .shift], "Redo"),
        EditorShortcut(.newPage, "n", [.command, .shift], "New Page"),
        EditorShortcut(.zoomIn, "+", [.command], "Zoom In"),
        EditorShortcut(.zoomIn, "=", [.command], "Zoom In", alternate: true),
        EditorShortcut(.zoomOut, "-", [.command], "Zoom Out"),
        EditorShortcut(.actualSize, "0", [.command], "Actual Size"),
        EditorShortcut(.zoomToFit, "9", [.command], "Zoom to Fit"),
        EditorShortcut(.closeNotebook, "w", [.command], "Close Notebook"),
        EditorShortcut(.toggleSidebar, "s", [.command, .control], "Show or Hide Sidebar"),
        EditorShortcut(.tab1, "1", [.command], "Tab 1"),
        EditorShortcut(.tab2, "2", [.command], "Tab 2"),
        EditorShortcut(.tab3, "3", [.command], "Tab 3"),
        EditorShortcut(.tab4, "4", [.command], "Tab 4"),
        EditorShortcut(.tab5, "5", [.command], "Tab 5"),
        EditorShortcut(.tab6, "6", [.command], "Tab 6"),
        EditorShortcut(.tab7, "7", [.command], "Tab 7"),
        EditorShortcut(.tab8, "8", [.command], "Tab 8"),
        EditorShortcut(.closeAllTabs, "w", [.command, .option], "Close All Tabs"),
        EditorShortcut(.nextTab, "\t", [.control], "Show Next Tab"),
        EditorShortcut(.previousTab, "\t", [.control, .shift], "Show Previous Tab"),
        EditorShortcut(.firstPage, Key.home, [], "First Page"),
        EditorShortcut(.lastPage, Key.end, [], "Last Page"),
        EditorShortcut(.nextPage, Key.pageDown, [], "Next Page"),
        EditorShortcut(.previousPage, Key.pageUp, [], "Previous Page"),
    ]

    /// Special keys, with the same strings as UIKit's `UIKeyCommand.inputHome` and friends.
    public enum Key {
        public static let home = "UIKeyInputHome"
        public static let end = "UIKeyInputEnd"
        public static let pageUp = "UIKeyInputPageUp"
        public static let pageDown = "UIKeyInputPageDown"
        public static let left = "UIKeyInputLeftArrow"
        public static let right = "UIKeyInputRightArrow"
        public static let up = "UIKeyInputUpArrow"
        public static let down = "UIKeyInputDownArrow"
        /// The Delete key (backspace), as UIKit reports it.
        public static let delete = "\u{8}"
    }

    public static func shortcut(for action: Action) -> EditorShortcut? {
        all.first { $0.action == action && !$0.isAlternate }
    }

    /// A button's pointer tooltip with its key, in the "Pen (P)" form:
    /// single keys in capitals, modifiers as the Mac symbols. Just the name when the action has no key.
    public static func tooltip(_ name: String, for action: Action?) -> String {
        guard let action, let s = shortcut(for: action) else { return name }
        return "\(name) (\(s.keyLabel))"
    }

    /// The key as people read it: "P", "⌘Z", "⇧⌘N", "⌃⌘S".
    public var keyLabel: String {
        var label = ""
        if modifiers.contains(.control) { label += "\u{2303}" }
        if modifiers.contains(.option) { label += "\u{2325}" }
        if modifiers.contains(.shift) { label += "\u{21E7}" }
        if modifiers.contains(.command) { label += "\u{2318}" }
        let key: String = switch input {
        case "\t": "\u{21E5}"
        case Key.home: "\u{2196}"
        case Key.end: "\u{2198}"
        case Key.pageUp: "\u{21DE}"
        case Key.pageDown: "\u{21DF}"
        case Key.left: "\u{2190}"
        case Key.right: "\u{2192}"
        case Key.up: "\u{2191}"
        case Key.down: "\u{2193}"
        case Key.delete: "\u{232B}"
        default: input.uppercased()
        }
        return label + key
    }

    /// Zoom steps for Cmd-+ and Cmd--, as factors of the fitted zoom.
    public static func zoomedIn(from factor: Double, max: Double) -> Double {
        Swift.min(max, factor * 1.25)
    }

    public static func zoomedOut(from factor: Double, min: Double = 1) -> Double {
        Swift.max(min, factor / 1.25)
    }
}
