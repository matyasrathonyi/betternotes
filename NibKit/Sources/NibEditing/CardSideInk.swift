import NibInkFile

/// One study card side's stored handwriting in the side editor, from the sheet's open to Done: whether the side's ink
/// file is still being read, was read, or could not be read, and what Done does with the side's ink file.
public struct CardSideInk: Sendable, Equatable {
    public enum Phase: String, Sendable, Equatable {
        /// The side has no ink file (or Clear Side removed it).
        case none
        /// The side's ink file is being read.
        case loading
        /// The side's ink file was read and is shown.
        case ready
        /// The side's ink file could not be read (an old `.pkdrawing` side, a damaged file, a newer writer's).
        case unreadable
    }

    /// What Done does with the side's ink file.
    public enum Save: Equatable, Sendable {
        /// The side keeps the ink file it has.
        case keep
        /// The side has no ink.
        case remove
        /// The side's ink is stored as a new file.
        case store(NibDrawing)
    }

    public private(set) var phase: Phase
    /// Bumped when a read starts and when the side is cleared: a read that finishes with an older number is dropped.
    private var read = 0

    public init(hasStoredInk: Bool) {
        phase = hasStoredInk ? .loading : .none
    }

    /// Whether the pen and the eraser may change the side's ink: only once the stored ink was read (or the side has
    /// none). A stroke drawn before the read ends could neither be kept with a file that turns out unreadable nor stand
    /// in for one not read yet.
    public var takesInk: Bool { phase == .none || phase == .ready }

    /// Starts reading the side's ink file; the number to hand to `finishRead`.
    public mutating func startRead() -> Int {
        read &+= 1
        phase = .loading
        return read
    }

    /// The read numbered `number` ended (`readable` false: the file could not be read). False when the result is
    /// stale (the side was cleared since) and must be dropped.
    public mutating func finishRead(_ number: Int, readable: Bool) -> Bool {
        guard number == read, phase == .loading else { return false }
        phase = readable ? .ready : .unreadable
        return true
    }

    /// Clear Side: the side has no ink, and a read still going is dropped.
    public mutating func clear() {
        read &+= 1
        phase = .none
    }

    /// What Done does with the side's ink file, given the ink the side shows. A file not read (still loading, or
    /// unreadable) is always kept: nothing shown can replace what Nib did not read.
    public func save(_ drawing: NibDrawing) -> Save {
        guard takesInk else { return .keep }
        return drawing.isEmpty ? .remove : .store(drawing)
    }
}
