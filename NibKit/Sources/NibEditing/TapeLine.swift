import CoreGraphics
import Foundation

/// The centre line of a strip, built as the pen moves (previously the live strip re-simplified every point
/// at every event, so its corners jumped during drawing, and a curve became straight pieces with visible
/// corners).
///
/// - A point becomes a vertex for good when the line from the last vertex can no longer pass within
///   `tolerance` of every point drawn since (the sample before the one that broke it). Earlier
///   vertices never change.
/// - Each vertex's corner is rounded: from `corner` (at most half the leg) before it to as far after
///   it, a quadratic curve with the vertex as its control point, flattened to points no more than
///   `flatness` from the curve. So the strip turns smoothly and straight runs stay two points.
/// - `frozen` is the line up to the corner before the newest vertex: it only grows. Only the open
///   tail after it (the newest vertex's corner and the segment to the pen) changes as the pen moves.
/// - The strip made at the lift is `points` at the lift: the live strip is the strip.
public struct TapeLine: Sendable, Equatable {
    public let tolerance: Double
    public let corner: Double
    public let flatness: Double
    public private(set) var vertices: [CGPoint] = []
    /// The smoothed line drawn for good.
    public private(set) var frozen: [CGPoint] = []
    public private(set) var last: CGPoint?
    public private(set) var first: CGPoint?
    /// Length of the drawn path (page points).
    public private(set) var length = 0.0
    /// Points since the newest vertex (the last is `last`).
    private var run: [CGPoint] = []

    public init(width: Double, tolerance: Double = 1.5, flatness: Double = 0.1) {
        self.tolerance = tolerance
        self.corner = max(width, 2)
        self.flatness = flatness
    }

    public mutating func append(_ p: CGPoint) {
        guard let l = last else {
            first = p; last = p; vertices = [p]; frozen = [p]
            return
        }
        let d = Double(hypot(p.x - l.x, p.y - l.y))
        guard d > 0.01 else { return }
        length += d
        last = p
        run.append(p)
        guard run.count >= 2, let a = vertices.last else { return }
        for q in run.dropLast() where Self.distance(q, a, p) > tolerance {
            addVertex(run[run.count - 2])
            run = [p]
            return
        }
    }

    public mutating func append<S: Sequence>(contentsOf points: S) where S.Element == CGPoint {
        for p in points { append(p) }
    }

    /// The strip's centre line now: from the first to the newest point with Straight Tape, else `points`.
    /// Nil while the drawn path is shorter than `minimumLength` (page points).
    public func strip(straight: Bool, minimumLength: Double = 4) -> [CGPoint]? {
        guard let a = first, let b = last, length >= minimumLength else { return nil }
        if straight { return Double(hypot(b.x - a.x, b.y - a.y)) >= minimumLength ? [a, b] : nil }
        let p = points
        return p.count >= 2 ? p : nil
    }

    /// The line as drawn now: `frozen`, then the open tail.
    public var points: [CGPoint] {
        guard let t = last, let v = vertices.last else { return [] }
        var out = frozen
        if vertices.count >= 2, t != v {
            Self.add(corner(vertices[vertices.count - 2], v, t), to: &out)
        }
        Self.add([t], to: &out)
        return out
    }

    private mutating func addVertex(_ v: CGPoint) {
        vertices.append(v)
        let k = vertices.count - 1
        guard k >= 2 else { return }
        Self.add(corner(vertices[k - 2], vertices[k - 1], v), to: &frozen)
    }

    /// The rounded corner at `v` between the legs to `a` and `b`, flattened (from its start on the
    /// first leg to its end on the second).
    func corner(_ a: CGPoint, _ v: CGPoint, _ b: CGPoint) -> [CGPoint] {
        let l1 = Double(hypot(a.x - v.x, a.y - v.y)), l2 = Double(hypot(b.x - v.x, b.y - v.y))
        guard l1 > 1e-9, l2 > 1e-9 else { return [v] }
        let k1 = CGFloat(min(0.5, corner / l1)), k2 = CGFloat(min(0.5, corner / l2))
        let s = CGPoint(x: v.x + (a.x - v.x) * k1, y: v.y + (a.y - v.y) * k1)
        let e = CGPoint(x: v.x + (b.x - v.x) * k2, y: v.y + (b.y - v.y) * k2)
        // A quadratic's largest distance from its chord is a quarter of |s - 2v + e|.
        let dev = Double(hypot(s.x - 2 * v.x + e.x, s.y - 2 * v.y + e.y)) / 4
        let n = min(max(Int((dev / flatness).squareRoot().rounded(.up)), 1), 32)
        return (0...n).map { i in
            let t = CGFloat(i) / CGFloat(n), u = 1 - t
            return CGPoint(x: u * u * s.x + 2 * t * u * v.x + t * t * e.x, y: u * u * s.y + 2 * t * u * v.y + t * t * e.y)
        }
    }

    private static func add(_ points: [CGPoint], to out: inout [CGPoint]) {
        for p in points {
            if let l = out.last, abs(l.x - p.x) < 1e-9, abs(l.y - p.y) < 1e-9 { continue }
            out.append(p)
        }
    }

    static func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> Double { TapeStrip.distance(p, a, b) }
}
