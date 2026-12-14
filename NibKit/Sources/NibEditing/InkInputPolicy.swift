import Foundation

/// Whether this device takes ink input at all: the iPad draws; the Mac and the iPhone
/// show ink but do not draw. Without ink input the pen, pencil, highlighter, tape, Draw Shape and eraser are gone
/// (their toolbar entries hidden, their shortcuts ignored), and so are the accessories that only serve drawing (Zoom
/// Window, Ruler). Viewing, search, export, objects, page operations, undo and the lasso on existing ink stay.
///
/// Separate from the per-notebook Read Only (`ReadOnlyNotebooks`), which also stops objects, page operations and
/// undo, and which still wins where both apply. Decided once per launch; the app reads it as `InkInputMode.policy`.
public struct InkInputPolicy: Sendable, Equatable {
    /// The kind of device the app runs on.
    public enum Device: Sendable {
        case pad, phone, mac
    }

    /// The launch argument that turns ink input off on any device: `-NibNoInkInput YES` (so the mode can be tried in
    /// the iPad simulator and on the iPad). `NO` or any other value leaves the device's own choice.
    public static let launchArgument = "-NibNoInkInput"

    /// The launch argument that gives the Mac's notebooks and whiteboards today's tool row back (Lasso, Shapes, Laser
    /// Pointer and their keys and menu items): `-NibMacNotebookTools YES`.
    public static let macToolsArgument = "-NibMacNotebookTools"

    /// True when the device takes ink (pen, pencil, highlighter, tape, Draw Shape, eraser).
    public let allowsInk: Bool

    /// The Mac's notebooks and whiteboards are a reader and arranger: read, search, arrange and add
    /// pages, type text boxes and sticky notes, add images, record, export; nothing drawn with the pointer. So the
    /// tools that are drawn or only stood for a pen mode go as well: the Lasso button (without ink the page is
    /// always under the Lasso: a click still selects, a drag on the page still lassos existing ink), Shapes (drawn by
    /// dragging) and the Laser Pointer. Their keys and menu items go with them.
    public let isReader: Bool

    public init(allowsInk: Bool, isReader: Bool = false) {
        self.allowsInk = allowsInk
        self.isReader = isReader
    }

    /// The iPad takes ink unless the launch argument says otherwise; the Mac and the iPhone never do. The Mac is a
    /// reader unless `-NibMacNotebookTools YES`.
    public static func resolve(device: Device, arguments: [String]) -> InkInputPolicy {
        switch device {
        case .mac:
            return InkInputPolicy(allowsInk: false, isReader: !isYes(macToolsArgument, in: arguments))
        case .phone:
            return InkInputPolicy(allowsInk: false)
        case .pad:
            return InkInputPolicy(allowsInk: !forcedOff(arguments))
        }
    }

    /// `-NibNoInkInput YES` (also `1` or `true`) among the arguments.
    static func forcedOff(_ arguments: [String]) -> Bool { isYes(launchArgument, in: arguments) }

    /// `argument YES` (also `1` or `true`) among the arguments.
    static func isYes(_ argument: String, in arguments: [String]) -> Bool {
        guard let i = arguments.firstIndex(of: argument), i + 1 < arguments.count else { return false }
        return ["yes", "1", "true"].contains(arguments[i + 1].lowercased())
    }

    /// The tool row items the reader leaves out (`isReader`).
    public static let readerHides: Set<EditorToolbar.Item> = [.lasso, .shapes, .laser]

    // MARK: Tools

    /// Whether a tool may be the current one. Without ink only the Lasso may: every other tool lays down or erases ink.
    public func allows(_ tool: ToolState.Tool) -> Bool {
        allowsInk || tool == .lasso
    }

    /// The tool state the editor may use: without ink, a tool that draws or erases becomes the Lasso. The writing tool
    /// used last and the tool before it are kept.
    public func permitted(_ state: ToolState) -> ToolState {
        guard !allows(state.tool) else { return state }
        var out = state
        out.tool = .lasso
        return out
    }

    /// What to save for `state` when `stored` is what the store holds now. Without ink the current tool, the tool
    /// before it and the writing tool used last stay as stored (the Lasso the mode forces is not the user's choice),
    /// so trying the mode on an iPad leaves its tools as they were; colours, sizes and settings are saved as usual.
    public func toSave(_ state: ToolState, stored: ToolState) -> ToolState {
        guard !allowsInk else { return state }
        var out = state
        out.tool = stored.tool
        out.previousTool = stored.previousTool
        out.lastWritingTool = stored.lastWritingTool
        return out
    }

    /// Whether a keyboard shortcut (and its menu bar item) is offered. Without ink the drawing tools' keys and
    /// `Writing Tools` go; the Lasso's stays, except in the reader, which drops the Lasso's and Shapes' too.
    public func offers(_ action: EditorShortcut.Action) -> Bool {
        if isReader, action == .lasso || action == .shapes { return false }
        if action == .writingTools { return allowsInk }
        return action.tool.map { allows($0) } ?? true
    }

    // MARK: Toolbar

    /// Whether a tool row item shows. Without ink the Writing and Eraser buttons go (hidden, not dimmed); in the reader
    /// the Lasso, Shapes and Laser Pointer as well.
    public func shows(_ item: EditorToolbar.Item) -> Bool {
        if isReader, Self.readerHides.contains(item) { return false }
        return allowsInk || (item != .writing && item != .eraser)
    }

    /// Whether an accessory shows, in the toolbar and in the Accessories menu. Without ink the Zoom Window (a pane
    /// to write in) and the Ruler (a straight edge to draw along) go.
    public func shows(_ accessory: ChromeLayout.Accessory) -> Bool {
        allowsInk || (accessory != .zoomWindow && accessory != .ruler)
    }

    /// The toolbar layout without the items and accessories this device cannot use.
    public func filtered(_ layout: ChromeLayout) -> ChromeLayout {
        guard !allowsInk || isReader else { return layout }
        var out = layout
        out.tools = layout.tools.filter { shows($0) }
        out.accessories = layout.accessories.filter { shows($0) }
        if !out.tools.contains(.laser) { out.showsPresentingLaser = false }
        out.showsLasso = shows(.lasso)
        return out
    }

    /// The Mac menu bar's groups without the commands this device does not offer (`offers(_:)` for each command's
    /// editor action); a group left empty goes.
    public func offered(_ groups: [MacMenuBar.Group]) -> [MacMenuBar.Group] {
        groups.compactMap { group in
            // The page grid is for arranging pages with a pointer: not where there is ink input (the iPad).
            let items = group.items.filter {
                ($0.command.editorAction.map(offers) ?? true) && ($0.command != .pageGrid || !allowsInk)
            }
            guard !items.isEmpty else { return nil }
            return items.count == group.items.count ? group : MacMenuBar.Group(title: group.title, items: items)
        }
    }
}
