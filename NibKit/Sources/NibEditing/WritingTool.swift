import Foundation

/// The `Writing` tool's sub-tools in the options capsule (`Pen`, `Pencil`,
/// `Highlighter`, `Tape`, `Draw Shape`).
///
/// `EditorPreferences.swift` adds `Codable`, `Identifiable` and `symbol` for Toolbar
/// Customization; `EditorToolbar.swift` adds the `ToolState` mapping.
public enum WritingTool: String, CaseIterable, Sendable {
    case pen, pencil, highlighter, tape, drawShape

    /// The writing tools a new toolbar shows: Draw Shape (the shape pen) waits in `More Writing Tools`
    /// until added. Draw and Hold still turns a held stroke into a shape.
    public static let defaultVisible: [WritingTool] = [.pen, .pencil, .highlighter, .tape]

    public var title: String {
        switch self {
        case .pen: "Pen"
        case .pencil: "Pencil"
        case .highlighter: "Highlighter"
        case .tape: "Tape"
        case .drawShape: "Draw Shape"
        }
    }
}
