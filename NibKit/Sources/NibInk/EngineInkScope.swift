import Synchronization

extension EngineInk {
    /// True inside a scope whose PencilKit conversions are counted on their own (`scopedConversions`): the whiteboard
    /// editor sets it around its open, save, pen, eraser, undo and redo paths (for tests), so
    /// conversions made elsewhere in the process (launch prewarm, notebooks) never count for the board.
    @TaskLocal public static var countsScope = false

    /// Strokes converted to or from the tagged PencilKit form (`encode`, `decode`) inside `countsScope`.
    public static let scopedConversions = Atomic<Int>(0)

    static func countConversion() {
        if countsScope { scopedConversions.wrappingAdd(1, ordering: .relaxed) }
    }
}
