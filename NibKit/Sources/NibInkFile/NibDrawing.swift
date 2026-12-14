import Foundation
import CoreGraphics
import NibStroke

/// A page's ink as Nib holds it in memory: the engine strokes in drawing order, each with
/// the wall-clock time it was made. It replaces the editor's `PKDrawing` copy, and `.nibink` decodes straight into it
/// (`init(fileData:)`) and encodes straight from it (`fileData()`), with no PencilKit step.
///
/// A value: copies share both arrays until one is changed (copy on write), so an undo step that keeps the page as it
/// was costs two reference counts, not a copy of the points. `strokes` is the array the page's surface and eraser
/// hold, so they share its storage too.
///
/// `strokes` and `dates` are parallel; every mutation keeps them so. Pure value code: no PencilKit, no UIKit or AppKit,
/// safe on any thread.
public struct NibDrawing: Sendable, Equatable {
    /// The strokes in drawing order (the last drawn last).
    public private(set) var strokes: [EngineStroke]
    /// When each stroke was made (parallel to `strokes`): audio links read it (FORMAT.md section 12), and Draw Shape
    /// finds a shape's outline by it.
    public private(set) var dates: [Date]

    public init() {
        strokes = []
        dates = []
    }

    /// `strokes` with `dates`, which must be parallel (one date per stroke).
    public init(strokes: [EngineStroke], dates: [Date]) {
        precondition(dates.count == strokes.count, "NibDrawing: \(strokes.count) strokes, \(dates.count) dates")
        self.strokes = strokes
        self.dates = dates
    }

    /// `strokes`, all made at `createdAt`.
    public init(strokes: [EngineStroke], createdAt: Date = Date()) {
        self.strokes = strokes
        self.dates = Array(repeating: createdAt, count: strokes.count)
    }

    /// The strokes stored in a file (`NibInkFile.Stroke`), in order. Extension blocks are not kept (the editor shows a
    /// page whose file has them read-only and never rewrites it, FORMAT.md section 15).
    public init(stored: [NibInkFile.Stroke]) {
        strokes = stored.map(\.stroke)
        dates = stored.map(\.createdAt)
    }

    public var count: Int { strokes.count }
    public var isEmpty: Bool { strokes.isEmpty }

    /// Stroke `i` with its date.
    public subscript(i: Int) -> (stroke: EngineStroke, date: Date) { (strokes[i], dates[i]) }

    /// Page-space bounds of every stroke, radius included (null for an empty drawing).
    public var bounds: CGRect {
        strokes.reduce(CGRect.null) { $0.union($1.bounds) }
    }

    /// Total stored points (field events, memory accounting).
    public var pointCount: Int { strokes.reduce(0) { $0 + $1.points.count } }

    // MARK: Changes

    public mutating func append(_ stroke: EngineStroke, createdAt: Date = Date()) {
        strokes.append(stroke)
        dates.append(createdAt)
    }

    public mutating func append(contentsOf other: NibDrawing) {
        strokes += other.strokes
        dates += other.dates
    }

    public func appending(_ stroke: EngineStroke, createdAt: Date = Date()) -> NibDrawing {
        var d = self
        d.append(stroke, createdAt: createdAt)
        return d
    }

    /// Replaces stroke `i` (its date stays unless one is given).
    public mutating func replace(_ i: Int, with stroke: EngineStroke, createdAt: Date? = nil) {
        strokes[i] = stroke
        if let createdAt { dates[i] = createdAt }
    }

    /// Replaces stroke `i` with `pieces` (an eraser's cut), each keeping stroke `i`'s date.
    public mutating func splice(_ i: Int, with pieces: [EngineStroke]) {
        let date = dates[i]
        strokes.replaceSubrange(i...i, with: pieces)
        dates.replaceSubrange(i...i, with: repeatElement(date, count: pieces.count))
    }

    /// Replaces `range` with `other`'s strokes and dates.
    public mutating func replaceSubrange(_ range: Range<Int>, with other: NibDrawing) {
        strokes.replaceSubrange(range, with: other.strokes)
        dates.replaceSubrange(range, with: other.dates)
    }

    public mutating func remove(at i: Int) {
        strokes.remove(at: i)
        dates.remove(at: i)
    }

    public mutating func removeLast() {
        strokes.removeLast()
        dates.removeLast()
    }

    /// Removes the strokes at `indices`; the rest keep their order.
    public mutating func remove(_ indices: IndexSet) {
        guard !indices.isEmpty else { return }
        self = filtered { i, _, _ in !indices.contains(i) }
    }

    /// The strokes for which `keep` (index, stroke, date) holds, in order.
    public func filtered(_ keep: (Int, EngineStroke, Date) -> Bool) -> NibDrawing {
        var s: [EngineStroke] = [], d: [Date] = []
        s.reserveCapacity(strokes.count)
        d.reserveCapacity(strokes.count)
        for i in strokes.indices where keep(i, strokes[i], dates[i]) {
            s.append(strokes[i])
            d.append(dates[i])
        }
        return NibDrawing(strokes: s, dates: d)
    }

    /// The strokes at `indices`, in order.
    public func subset(_ indices: IndexSet) -> NibDrawing {
        filtered { i, _, _ in indices.contains(i) }
    }

    /// Every stroke with `t` applied after its own transform (Rotate Page, Change Template's move, lasso moves).
    public func transformed(using t: CGAffineTransform) -> NibDrawing {
        guard t != .identity else { return self }
        var d = self
        for i in d.strokes.indices { d.strokes[i].transform = d.strokes[i].transform.concatenating(t) }
        return d
    }

    /// The same strokes with `t` applied to those at `indices` only.
    public func transformed(_ indices: IndexSet, using t: CGAffineTransform) -> NibDrawing {
        guard t != .identity else { return self }
        var d = self
        for i in indices where d.strokes.indices.contains(i) {
            d.strokes[i].transform = d.strokes[i].transform.concatenating(t)
        }
        return d
    }

    /// Whether `other` holds the same arrays (no change was made since one was copied from the other): a check
    /// that never walks the points.
    public func sharesStorage(with other: NibDrawing) -> Bool {
        strokes.withUnsafeBufferPointer { a in other.strokes.withUnsafeBufferPointer { b in a.baseAddress == b.baseAddress } }
            && strokes.count == other.strokes.count
            && dates.withUnsafeBufferPointer { a in other.dates.withUnsafeBufferPointer { b in a.baseAddress == b.baseAddress } }
    }

    public static func == (a: NibDrawing, b: NibDrawing) -> Bool {
        if a.sharesStorage(with: b) { return true }
        return a.strokes == b.strokes && a.dates == b.dates
    }

    // MARK: The file

    /// The page in a `.nibink` file (FORMAT.md section 15). Strokes whose mask leaves nothing visible are left out
    /// (they show nowhere; `hidden` counts them); strokes with extension blocks are read without them (`extensions`
    /// counts them: a caller that would write the page back must refuse it instead).
    public init(fileData data: Data) throws(NibInkFile.Failure) {
        let r = try Self.read(data)
        self = r.drawing
    }

    /// `init(fileData:)` with what it left out.
    public static func read(_ data: Data) throws(NibInkFile.Failure)
        -> (drawing: NibDrawing, hidden: Int, extensions: Int) {
        try read(data, maximumPoints: Layout.maximumFilePoints)
    }

    /// `read` with at most `maximumPoints` points in the file (what is left of a board's budget, `BoardInkTiles`).
    static func read(_ data: Data, maximumPoints: Int) throws(NibInkFile.Failure)
        -> (drawing: NibDrawing, hidden: Int, extensions: Int) {
        let stored = try Decoder.decode(data, visibleIn: nil, limits: .init(filePoints: maximumPoints)).map(\.stroke)
        var strokes: [EngineStroke] = [], dates: [Date] = []
        strokes.reserveCapacity(stored.count)
        dates.reserveCapacity(stored.count)
        var hidden = 0, extensions = 0
        for s in stored {
            if !s.extensions.isEmpty { extensions += 1 }
            if let m = s.stroke.mask, m.path.isEmpty { hidden += 1; continue }
            strokes.append(s.stroke)
            dates.append(s.createdAt)
        }
        return (NibDrawing(strokes: strokes, dates: dates), hidden, extensions)
    }

    /// The `.nibink` file of this page: every stroke with points, its transform baked into its points and mask
    /// (`NibInkFile.encode`).
    public func fileData() -> Data {
        NibInkFile.encode(stored)
    }

    /// The strokes as the codec takes them (strokes without points left out, as the file leaves them out).
    public var stored: [NibInkFile.Stroke] {
        var out: [NibInkFile.Stroke] = []
        out.reserveCapacity(strokes.count)
        for i in strokes.indices where !strokes[i].points.isEmpty {
            out.append(NibInkFile.Stroke(stroke: strokes[i], createdAt: dates[i]))
        }
        return out
    }
}
