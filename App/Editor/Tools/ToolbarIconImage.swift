import SwiftUI
import NibEditing

/// The editor toolbar's own icon for a Settings row, so Toolbar Customization and Writing Tools show
/// the icons the toolbar shows (they used a different symbol set).
/// `symbol` is the row's `ToolbarTool.symbol`, or `writing.<WritingTool raw value>` for a writing
/// sub-tool; anything else is a Nib icon (an accessory's) or a keep-native SF Symbol name.
struct ToolbarIconImage: View {
    let symbol: String

    init(symbol: String) { self.symbol = symbol }
    init(tool: ToolbarTool) { self.symbol = tool.symbol }
    init(writing: WritingTool) { self.symbol = "writing.\(writing.rawValue)" }

    var body: some View {
        Group {
            if let image = Self.image(for: symbol) {
                // The 26 pt glyph box draws past a 20 pt layout height, so rows keep their 54 pt.
                Image(uiImage: image).renderingMode(.template).frame(height: 20)
            } else {
                Image(nib: symbol).font(.system(size: Self.pointSize, weight: .light))
            }
        }
        // White like the toolbar (Writing Tools rows are not tinted with the accent).
        .foregroundStyle(.primary)
    }

    /// Row icons should
    /// fill a 20 x 20 pt box. At 17 pt they drew 13 to 18 pt with half the ink, and the accessory
    /// rows followed the body font (smaller at the Small Text Size). At 21 they draw 18 to 22 pt.
    static let pointSize: CGFloat = 21

    /// The toolbar's icons on the fixed square box (`NibIcon.glyph`), so every row's icon has the same
    /// box and centre whatever the Text Size.
    static func image(for symbol: String) -> UIImage? {
        if symbol.hasPrefix("writing."), let sub = WritingTool(rawValue: String(symbol.dropFirst(8))) {
            return NibIcon.glyph(ToolOptionsBar.symbol(sub), pointSize: pointSize)
        }
        if let tool = ToolbarTool.allCases.first(where: { $0.symbol == symbol }) {
            return NibIcon.glyph(EditorTopBar.symbol(tool), pointSize: pointSize)
        }
        return NibIcon.isIcon(symbol) ? NibIcon.glyph(symbol, pointSize: pointSize) : nil
    }
}
