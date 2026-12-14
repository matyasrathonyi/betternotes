import Foundation

/// Settings and the first run on a device without ink input. The one source is
/// `InkInputPolicy.allowsInk`: the iPhone, the Mac and an iPad launched with `-NibNoInkInput YES` hide what only
/// serves drawing; the iPad shows everything as before.
extension InkInputPolicy {
    /// A setting that only matters while drawing with ink.
    public enum InkSetting: String, CaseIterable, Sendable {
        /// Settings > Editor > Pencil and Fingers: Pencil Only (fingers scroll, only Apple Pencil draws).
        case pencilOnly
        /// Settings > Editor > Pencil and Fingers: Show Hover Shadow (the pen's shadow while Apple Pencil hovers).
        case hoverShadow
        /// Settings > Editor > Pencil and Fingers: the Pencil row, and Settings > Handwriting > Stylus: Smart Stylus and
        /// Disconnect Apple Pencil.
        case stylus
        /// Settings > Editor > Zoom Window: Auto Advance (the Zoom Window is a pane to write in).
        case zoomAutoAdvance
    }

    /// Whether Settings shows `setting`. Without ink none of them shows.
    public func shows(_ setting: InkSetting) -> Bool { allowsInk }

    // MARK: Toolbar Customization

    /// Whether Toolbar Customization lists a tool (Visible in Toolbar or More Tools). Without ink, Writing Tools and
    /// the Eraser go, as in the toolbar itself (`shows(_:)` for the tool row).
    public func lists(_ tool: EditorToolbar.Item) -> Bool { shows(tool) }

    /// Whether Toolbar Customization lists an accessory. Without ink the Zoom Window and the Ruler go.
    public func lists(_ accessory: ToolbarAccessory) -> Bool {
        guard let a = ChromeLayout.Accessory(rawValue: accessory.rawValue) else { return true }
        return shows(a)
    }

    /// A move in a list that shows only some of `all` (`shown`): the rows at `from` in the shown list go before the
    /// shown row at `to`, as `move(fromOffsets:toOffset:)` does; the rows not shown keep their places in `all`. With
    /// every row shown this is the plain move.
    public static func move<T: Equatable>(in all: [T], shown: (T) -> Bool, fromOffsets from: IndexSet, toOffset to: Int) -> [T] {
        let slots = all.indices.filter { shown(all[$0]) }
        var visible = slots.map { all[$0] }
        guard !from.isEmpty, from.allSatisfy({ visible.indices.contains($0) }), (0...visible.count).contains(to) else { return all }
        let moving = from.map { visible[$0] }
        let before = from.filter { $0 < to }.count
        for i in from.sorted(by: >) { visible.remove(at: i) }
        visible.insert(contentsOf: moving, at: to - before)
        var out = all
        for (slot, item) in zip(slots, visible) { out[slot] = item }
        return out
    }

    /// Whether a shown tool may be removed: at least one tool the toolbar can show stays (`At least one tool must be
    /// visible in the toolbar.`). Without ink the Writing Tools and Eraser left in the list do not count.
    public func canHide(_ tool: EditorToolbar.Item, in tools: [EditorToolbar.Item]) -> Bool {
        tools.contains(tool) && tools.filter { lists($0) }.count > 1
    }

    // MARK: First run

    /// The intro pages the first run shows, from `all` (in order). Without ink the page that teaches writing with
    /// Apple Pencil (`writing`) is skipped.
    public func introPages<P: Equatable>(_ all: [P], writing: P) -> [P] {
        allowsInk ? all : all.filter { $0 != writing }
    }
}
