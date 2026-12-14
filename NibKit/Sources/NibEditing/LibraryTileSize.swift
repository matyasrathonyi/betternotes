/// The size of the library grid's tiles: View > Zoom In
/// and Zoom Out (Command-plus, Command-minus) step the covers and folders bigger or smaller, Actual Size (Command-0)
/// goes back to the default, as Finder's icon view does. A view preference of this device (UserDefaults), never stored
/// in the library or synced. The titles keep their size; only the art and the cell around it scale.
public enum LibraryTileSize {
    /// The tile sizes, times the default (180 pt cells, 126 pt covers). The largest keeps the editor's cover
    /// thumbnails sharp enough; the smallest still shows a cover's design.
    public static let scales: [Double] = [0.75, 0.875, 1, 1.25, 1.5]
    /// The default: today's tiles.
    public static let defaultStep = 2
    /// Where the step is kept (`UserDefaults.standard`).
    public static let defaultsKey = "libraryTileSize"

    public enum Change: Sendable {
        case bigger, smaller, actualSize
    }

    /// A stored step, or the default when there is none or it is out of range.
    public static func step(stored: Int?) -> Int {
        guard let stored, scales.indices.contains(stored) else { return defaultStep }
        return stored
    }

    /// The scale of a step (the default for one out of range).
    public static func scale(_ step: Int) -> Double {
        scales.indices.contains(step) ? scales[step] : scales[defaultStep]
    }

    /// The step after `change`, or nil when it changes nothing (the largest made bigger, the default reset).
    public static func step(after change: Change, from step: Int) -> Int? {
        let next: Int
        switch change {
        case .bigger: next = min(step + 1, scales.count - 1)
        case .smaller: next = max(step - 1, 0)
        case .actualSize: next = defaultStep
        }
        return next == step ? nil : next
    }
}
