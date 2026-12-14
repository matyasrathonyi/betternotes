import Foundation

/// The notebook viewer's bar on iPhone: one bottom tool row, as Apple's Notes and Files lay out a
/// document on a phone. The row keeps what the phone can use without ink input (Sidebar for pages, outline and
/// bookmarks; Search; Lasso; Text; Image; Share for export; More for page operations and Read Only); every other tool,
/// Record and the accessories sit in `More Tools`, and Add Page and Editing Mode in More. Undo and Redo stay in their
/// floating capsule over the page. The iPad's row, a narrow iPad window included, does not use this.
public enum PhoneChrome {
    /// The tools that stay in the row after the Lasso, in this order (shown even when Toolbar Customization hid them:
    /// on a phone they are the only ways to add content).
    public static let rowTools: [EditorToolbar.Item] = [.text, .image]

    /// The bar's buttons that live in `More Tools` (Record, the accessories) and the More panel (Add Page).
    public static let barFolds: Set<EditorToolbar.BarItem> = [.accessories, .record, .addPage]

    /// The page's side margin in the viewer: none, so the page runs edge to edge as in Files (iPad: 27 pt).
    public static let pageSideMargin: Double = 0

    /// The layout the phone's row shows for the user's `layout`: `rowTools` first, then the rest of the user's tools
    /// in their order (they fold into `More Tools`, `overflow`), the row docked at the bottom, no accessories in the row
    /// (they are in `More Tools` with the Accessories rows).
    public static func row(_ layout: ChromeLayout) -> ChromeLayout {
        var out = layout
        out.tools = rowTools + layout.tools.filter { !rowTools.contains($0) }
        out.accessories = []
        out.toolsAtBottom = true
        return out
    }

    /// How many of `layout`'s last tools fold into `More Tools` so only `rowTools` stay beside the Lasso.
    public static func overflow(_ layout: ChromeLayout) -> Int {
        max(0, layout.tools.count - layout.tools.prefix { rowTools.contains($0) }.count)
    }

    /// The tools `More Tools` offers on the phone for `layout` (after `row`).
    public static func moreTools(_ layout: ChromeLayout) -> [EditorToolbar.Item] {
        EditorToolbar.overflowed(layout: layout, overflow: overflow(layout))
    }

    /// The document tab row on a phone shows one tab, the open one, across the row; a switcher button beside it lists
    /// every tab of the window. It shows once there is another tab to switch to.
    public static func switcherShown(tabCount: Int) -> Bool { tabCount >= 2 }
}
