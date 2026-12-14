import Foundation
import CoreGraphics

/// Dashed, dotted and dash-dotted pen ink for the ball,
/// fountain and brush pens. A dashed stroke is the same stroke (one undo step, one lasso and eraser target) whose centre line is drawn only where the pattern is
/// on: its quadratic pieces are cut by arc length, and each kept piece keeps its radius and nib, so dash ends are
/// the nib's own round (or flat) ends and a dot is the nib pressed once.
public enum StrokeDash: UInt8, Sendable, CaseIterable {
    case dashed = 1
    case dotted = 2
    /// A dash, a dot, a dash, a dot. The lengths: the dashed pen's dash, the
    /// dotted pen's dot, and a gap of 2.5 widths of centre line between them
    /// (about 1.5 widths of paper between the round caps).
    case dashDotted = 3

    /// The pattern for a stroke `unit` page points wide: on and off lengths in turn along the centre line,
    /// measured from the stroke's first point (an even count, starting with on). Ball, fountain and brush alike: a
    /// dash shows 3.89 widths long with its round caps and 2.92 widths of gap, a period of 6.81 widths, so 2.89 widths of centre line on
    /// and 3.92 off; dots are round, one width across, every 1.95 widths. The first dash starts at the first point.
    public func pattern(unit: Double) -> [Double] {
        let w = max(unit.isFinite ? unit : 1, 0.1)
        switch self {
        case .dashed: return [2.89 * w, 3.92 * w]
        // A dot is a piece this short; the nib's round ends make it as wide as the line.
        case .dotted: return [0.01 * w, 1.94 * w]
        case .dashDotted: return [2.89 * w, 2.5 * w, 0.01 * w, 2.5 * w]
        }
    }

    /// A stroke's dash: the kind and the pattern's size, a width in page points rounded to one of 128 steps 5%
    /// apart (0.1 to 49 pt), so it fits the stroke's tag (`EngineInk`) and reads back exactly. The live stroke
    /// and the stored one use the same rounded size, so nothing moves at the lift or after a reload.
    public struct Pattern: Sendable, Equatable {
        public var kind: StrokeDash
        /// The step, 0...127: the size is `0.1 x 1.05^step`.
        public var step: UInt8
        /// Transform scale applied on top (a lasso resize); 1 as stored.
        public var scale: Double = 1

        public init(_ kind: StrokeDash, width: Double) {
            self.kind = kind
            let w = width.isFinite && width > 0 ? width : 1
            step = UInt8(min(max((log(w / 0.1) / log(1.05)).rounded(), 0), 127))
        }

        public init(_ kind: StrokeDash, step: UInt8) {
            self.kind = kind
            self.step = min(step, 127)
        }

        /// The pattern's size in page points.
        public var unit: Double { 0.1 * pow(1.05, Double(step)) * scale }

        /// On and off lengths in turn, in page points (`StrokeDash.pattern(unit:)`).
        public var lengths: [Double] { kind.pattern(unit: unit) }

        public func scaled(_ k: Double) -> Pattern {
            var p = self
            p.scale *= k.isFinite && k > 0 ? k : 1
            return p
        }
    }
}

public enum QuadDash {
    /// Arc length of `s` (page points), from `n` chords.
    public static func length(_ s: QuadSegment, chords n: Int = 8) -> Double {
        if s.isDot { return 0 }
        var total = 0.0, a = s.p0
        for i in 1...n {
            let b = s.point(at: Double(i) / Double(n))
            total += hypot(b.x - a.x, b.y - a.y)
            a = b
        }
        return total
    }

    /// The piece of `s` between parameters `a` and `b` (0 <= a <= b <= 1): the same curve, radii and nib.
    public static func piece(_ s: QuadSegment, from a: Double, to b: Double) -> QuadSegment {
        func blossom(_ x0: Double, _ x1: Double, _ x2: Double, _ u: Double, _ v: Double) -> Double {
            (1 - u) * (1 - v) * x0 + ((1 - u) * v + u * (1 - v)) * x1 + u * v * x2
        }
        func pt(_ u: Double, _ v: Double) -> CGPoint {
            CGPoint(x: blossom(s.p0.x, s.p1.x, s.p2.x, u, v), y: blossom(s.p0.y, s.p1.y, s.p2.y, u, v))
        }
        var out = QuadSegment(p0: pt(a, a), p1: pt(a, b), p2: pt(b, b),
                              r0: blossom(s.r0, s.r1, s.r2, a, a), r1: blossom(s.r0, s.r1, s.r2, a, b),
                              r2: blossom(s.r0, s.r1, s.r2, b, b))
        out.nibAngle = s.nibAngle
        out.nibRatio = s.nibRatio
        return out
    }

    /// Running state of a pattern along a stroke, so pieces given in several calls (the live stroke's frozen
    /// pieces as they freeze, then its open tail) are cut exactly as the whole stroke is at once.
    public struct Walker: Sendable, Equatable {
        /// The pattern's on and off lengths in turn (page points): on runs at least 0.001 long, off runs not
        /// negative.
        public let lengths: [Double]
        /// Where each run ends, from the period's start (running sums of `lengths`); the last is the period.
        private let ends: [Double]
        /// Arc length walked so far (page points).
        public private(set) var distance: Double = 0

        public init(_ pattern: StrokeDash.Pattern) {
            lengths = pattern.lengths.enumerated().map { $0.offset % 2 == 0 ? max($0.element, 0.001) : max($0.element, 0) }
            var sum = 0.0
            ends = lengths.map { sum += $0; return sum }
        }

        /// One whole pattern (page points).
        public var period: Double { ends[ends.count - 1] }

        /// The pattern's on runs as (start, end) from the period's start.
        public var onRuns: [(start: Double, end: Double)] {
            stride(from: 0, to: lengths.count, by: 2).map { ($0 == 0 ? 0 : ends[$0 - 1], ends[$0]) }
        }

        /// The same pattern from the start of a stroke.
        public func restarted() -> Walker {
            var w = self
            w.distance = 0
            return w
        }

        /// Whether the pattern is on at arc length `d`, and how far the current run goes on.
        private func run(at d: Double) -> (on: Bool, end: Double) {
            let period = self.period
            let k = (d / period).rounded(.down)
            let start = k * period
            let x = d - start
            for i in 0..<ends.count - 1 where x < ends[i] { return (i % 2 == 0, start + ends[i]) }
            return (false, start + period)
        }

        /// Appends the on parts of `segs` to `out` and walks past them.
        public mutating func cut(_ segs: some Collection<QuadSegment>, into out: inout [QuadSegment]) {
            for s in segs { cut(s, into: &out) }
        }

        public mutating func cut(_ s: QuadSegment, into out: inout [QuadSegment]) {
            let length = QuadDash.length(s)
            guard length > 1e-9 else {
                // A dot piece (a tap): drawn when the pattern is on there.
                if run(at: distance).on { out.append(s) }
                return
            }
            // Arc length to parameter by a small table (the curve's chords).
            let n = QuadDash.chords
            let table = QuadDash.table(s)
            func t(at l: Double) -> Double {
                if l <= 0 { return 0 }
                if l >= length { return 1 }
                var i = 1
                while i < n, table[i] < l { i += 1 }
                let span = table[i] - table[i - 1]
                let f = span > 0 ? (l - table[i - 1]) / span : 0
                return (Double(i - 1) + f) / Double(n)
            }
            var l = 0.0
            while l < length - 1e-9 {
                let r = run(at: distance + l)
                let end = min(r.end - distance, length)
                if r.on { out.append(QuadDash.piece(s, from: t(at: l), to: t(at: end))) }
                l = max(end, l + 1e-6)
            }
            distance += length
        }
    }

    /// Chords per piece for arc length (the walker's table).
    static let chords = 8

    /// Arc length from the piece's start at each of its `chords` + 1 chord ends.
    static func table(_ s: QuadSegment) -> [Double] {
        let n = chords
        var table = [0.0]
        table.reserveCapacity(n + 1)
        var a = s.p0
        for i in 1...n {
            let b = s.point(at: Double(i) / Double(n))
            table.append(table[i - 1] + hypot(b.x - a.x, b.y - a.y))
            a = b
        }
        return table
    }

    /// The pieces an eraser left of a dashed stroke (`StrokeErasing.cut`, `removeSegments`), redrawn so its dashes
    /// stay where they were. Every dashed stroke's pattern starts at its first point (the tag has no room
    /// for an offset), so each piece is made to start where a period of `stroke`'s pattern starts (on a dash): the
    /// ink between the piece's start and that place (the rest of a dash or dot it starts in, and a dash-dot
    /// pattern's dot after it) becomes solid strokes of their own (the same line, colour and width), one per on
    /// run, and the dashed piece starts at the next period (gaps have no ink). Where a piece starts is
    /// measured along `stroke`'s own drawn centre line, as its pattern is. Pieces left with no drawn ink go. Solid
    /// strokes' pieces come back as they are.
    public static func keepPlaces(of stroke: EngineStroke, _ pieces: [EngineStroke]) -> [EngineStroke] {
        guard let dash = stroke.dash, !pieces.isEmpty else { return pieces }
        let k = stroke.transform == .identity ? 1 : stroke.transform.meanScale
        let walker = Walker(dash.scaled(k))
        let period = walker.period
        let line = QuadFitter.segments(stroke.pagePoints, nibRatio: stroke.nibRatio)
        var from = 0, walked = 0.0
        var out: [EngineStroke] = []
        for piece in pieces {
            guard let first = piece.pagePoints.first,
                  let at = place(first.point, on: line, from: from, walked: walked) else { out.append(piece); continue }
            (from, walked) = (at.index, at.before)
            let phi = at.distance.truncatingRemainder(dividingBy: period)
            if phi < 1e-6 || period - phi < 1e-6 {
                if !piece.segments.isEmpty { out.append(piece) }
                continue
            }
            // The on runs from here to the period's end (the rest of the one the piece starts in, then whole
            // ones, a dash-dot pattern's dot), each a solid stroke of its own.
            for r in walker.onRuns where r.end > phi {
                let skip = max(r.start - phi, 0)
                guard let after = skip > 0 ? trimStart(piece, by: skip) : piece,
                      let head = prefix(after, length: r.end - max(r.start, phi)) else { continue }
                var solid = head
                solid.dash = nil
                out.append(solid)
            }
            if var rest = trimStart(piece, by: period - phi) {
                rest.dash = piece.dash
                if !rest.segments.isEmpty { out.append(rest) }
            }
        }
        return out
    }

    /// Where `p` lies along `line` (arc length from its start, as the walker measures it), searching from
    /// piece `from` (whose start is `walked` along) forward: the first close stretch of line, so a line that
    /// crosses itself later is not taken for an earlier place.
    private static func place(_ p: CGPoint, on line: [QuadSegment], from: Int, walked: Double)
        -> (distance: Double, index: Int, before: Double)? {
        guard from < line.count else { return nil }
        var best: (gap: Double, index: Int, t: Double, before: Double)? = nil
        var before = walked
        for j in from..<line.count {
            let s = line[j]
            // Coarse samples, then a narrowing search around the closest one.
            var bt = 0.0, bd = Double.infinity
            let n = 16
            for i in 0...n {
                let t = Double(i) / Double(n)
                let q = s.point(at: t)
                let d = hypot(q.x - p.x, q.y - p.y)
                if d < bd { bd = d; bt = t }
            }
            var lo = max(bt - 1.0 / Double(n), 0), hi = min(bt + 1.0 / Double(n), 1)
            for _ in 0..<40 {
                let m1 = lo + (hi - lo) / 3, m2 = hi - (hi - lo) / 3
                let q1 = s.point(at: m1), q2 = s.point(at: m2)
                if hypot(q1.x - p.x, q1.y - p.y) <= hypot(q2.x - p.x, q2.y - p.y) { hi = m2 } else { lo = m1 }
            }
            let t = 0.5 * (lo + hi)
            let q = s.point(at: t)
            let d = hypot(q.x - p.x, q.y - p.y)
            if best == nil || d < best!.gap { best = (d, j, t, before) }
            // The first close stretch: stop once the line has moved well away from it.
            if let b = best, b.gap < 0.25, d > b.gap + 1 { break }
            before += QuadDash.length(s)
        }
        guard let b = best else { return nil }
        // The walker's measure inside the piece: the chord table, linear between chord ends.
        let table = table(line[b.index])
        let x = b.t * Double(chords)
        let i = min(Int(x), chords - 1)
        return (b.before + table[i] + (table[i + 1] - table[i]) * (x - Double(i)), b.index, b.before)
    }

    /// The page-space arc length along `piece`'s points where `length` is reached: the point index after it
    /// and the fraction between it and the one before (nil when the line is shorter).
    private static func split(_ piece: EngineStroke, at length: Double) -> (index: Int, f: Double)? {
        let page = piece.pagePoints
        guard page.count >= 2 else { return nil }
        var walked = 0.0
        for i in 1..<page.count {
            let step = hypot(page[i].x - page[i - 1].x, page[i].y - page[i - 1].y)
            if step > 0, walked + step >= length { return (i, (length - walked) / step) }
            walked += step
        }
        return nil
    }

    /// `piece` without the first `length` page points of its centre line (nil when nothing is left).
    private static func trimStart(_ piece: EngineStroke, by length: Double) -> EngineStroke? {
        guard let (i, f) = split(piece, at: length) else { return nil }
        let pts = piece.points
        var kept = [StrokeErasing.lerp(pts[i - 1], pts[i], f)]
        kept.append(contentsOf: f < 1 - 1e-9 ? pts[i...] : pts[(i + 1)...])
        guard kept.count >= 2 else { return nil }
        var out = piece
        out.points = kept
        return out
    }

    /// The first `length` page points of `piece`'s centre line (all of it when shorter; nil when too short to draw).
    private static func prefix(_ piece: EngineStroke, length: Double) -> EngineStroke? {
        guard length > 1e-6 else { return nil }
        let pts = piece.points
        var kept: [StrokePoint]
        if let (i, f) = split(piece, at: length) {
            kept = Array(pts[..<i])
            if f > 1e-9 { kept.append(StrokeErasing.lerp(pts[i - 1], pts[i], f)) }
        } else {
            kept = pts
        }
        guard kept.count >= 2 else { return nil }
        var out = piece
        out.points = kept
        return out
    }

    /// The on parts of a whole stroke's pieces.
    public static func cut(_ segs: [QuadSegment], pattern: StrokeDash.Pattern) -> [QuadSegment] {
        var w = Walker(pattern)
        var out: [QuadSegment] = []
        out.reserveCapacity(segs.count)
        w.cut(segs, into: &out)
        return out
    }
}
