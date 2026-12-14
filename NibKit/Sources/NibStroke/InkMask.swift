import CoreGraphics
import Foundation

/// A Nib Ink stroke's mask (FORMAT.md section 14): the part of the stroke left
/// visible, with PencilKit's `PKStroke.mask` meaning (a region in stroke space, non-zero fill). Every point of the
/// stroke stays stored; the mask only hides ink. `path` is kept exactly as read, so writing the stroke again stores
/// the same region; `region` is its flattened form for drawing and hit tests.
public struct InkMaskPath: @unchecked Sendable, Equatable {
    /// The region as stored (stroke space). Immutable (a copy of what was passed in).
    public let path: CGPath
    /// `path` flattened to line edges (stroke space).
    public let region: InkMask

    public init(_ path: CGPath) {
        self.path = path.copy() ?? path
        region = InkMask(path: self.path)
    }

    public static func == (a: InkMaskPath, b: InkMaskPath) -> Bool { a.path == b.path }
}

/// A region as line edges (non-zero fill), page or stroke space. Built from a path flattened at
/// `flatness` (0.01 pt, PencilKit's mask grid); each subpath is closed, as a fill closes it.
public struct InkMask: Sendable, Equatable {
    public struct Edge: Sendable, Equatable {
        public var a: CGPoint
        public var b: CGPoint
        public init(a: CGPoint, b: CGPoint) { self.a = a; self.b = b }
    }

    /// Flattening tolerance, page points.
    public static let flatness: CGFloat = 0.01

    public private(set) var edges: [Edge]
    /// Bounds of the edges (null without edges: an empty region).
    public private(set) var bounds: CGRect
    /// Edge indices by row of `cell` page points (every edge whose y range meets the row: the winding's candidates) and
    /// by cell (every cell the edge passes through: the distance's and `local`'s; not
    /// every cell of the edge's box, which made a long diagonal edge cost its box's area, 22 ms for a rotated page-size
    /// mask).
    private var rows: [Int: [Int32]] = [:]
    private var cells: [Int64: [Int32]] = [:]
    static let cell: CGFloat = 4

    public init(edges: [Edge]) {
        // Zero-length edges add nothing; non-finite ones (a damaged file) are dropped rather than trusted.
        self.edges = edges.filter { $0.a != $0.b && $0.a.x.isFinite && $0.a.y.isFinite && $0.b.x.isFinite && $0.b.y.isFinite }
        bounds = Self.bounds(of: self.edges)
        for (i, e) in self.edges.enumerated() {
            let y0 = Self.index(min(e.a.y, e.b.y)), y1 = Self.index(max(e.a.y, e.b.y))
            for y in y0...y1 { rows[y, default: []].append(Int32(i)) }
            for k in Self.cellsCrossed(e) { cells[k, default: []].append(Int32(i)) }
        }
    }

    /// The cells an edge passes through, each once: the edge in pieces of at most half a cell, each piece's box (at
    /// most 2 x 2 cells; a superset of the cells the line touches, so no cell it meets is missed).
    static func cellsCrossed(_ e: Edge) -> [Int64] {
        let len = hypot(Double(e.b.x - e.a.x), Double(e.b.y - e.a.y))
        let n = max(1, Int((len / Double(cell / 2)).rounded(.up)))
        var out: [Int64] = []
        var seen = Set<Int64>()
        var p = e.a
        for k in 1...n {
            let u = CGFloat(k) / CGFloat(n)
            let q = k == n ? e.b : CGPoint(x: e.a.x + (e.b.x - e.a.x) * u, y: e.a.y + (e.b.y - e.a.y) * u)
            for y in index(min(p.y, q.y))...index(max(p.y, q.y)) {
                for x in index(min(p.x, q.x))...index(max(p.x, q.x)) where seen.insert(key(x, y)).inserted {
                    out.append(key(x, y))
                }
            }
            p = q
        }
        return out
    }

    /// Cell list entries (tests: the index grows with the edges' length, not their boxes' area).
    var cellEntries: Int { cells.values.reduce(0) { $0 + $1.count } }

    public static func == (a: InkMask, b: InkMask) -> Bool { a.edges == b.edges }

    static func index(_ v: CGFloat) -> Int { Int((v / cell).rounded(.down)) }

    static func key(_ x: Int, _ y: Int) -> Int64 { Int64(x) << 32 | Int64(UInt32(truncatingIfNeeded: y)) }

    public init(path: CGPath) {
        var out: [Edge] = []
        var start: CGPoint?, last: CGPoint?
        func close() {
            if let s = start, let l = last, s != l { out.append(Edge(a: l, b: s)) }
        }
        path.flattened(threshold: Self.flatness).applyWithBlock { e in
            let el = e.pointee
            switch el.type {
            case .moveToPoint:
                close()
                start = el.points[0]; last = el.points[0]
            case .addLineToPoint:
                let p = el.points[0]
                if let l = last { out.append(Edge(a: l, b: p)) } else { start = p }
                last = p
            case .closeSubpath:
                close()
                last = start
            case .addQuadCurveToPoint, .addCurveToPoint:
                // Not produced by `flattened`; taken as a line to the end point.
                let n = el.type == .addQuadCurveToPoint ? 1 : 2
                let p = el.points[n]
                if let l = last { out.append(Edge(a: l, b: p)) }
                last = p
            @unknown default:
                break
            }
        }
        close()
        self.init(edges: out)
    }

    private static func bounds(of edges: [Edge]) -> CGRect {
        guard !edges.isEmpty else { return .null }
        var minX = CGFloat.infinity, minY = CGFloat.infinity, maxX = -CGFloat.infinity, maxY = -CGFloat.infinity
        for e in edges {
            minX = min(minX, e.a.x, e.b.x); maxX = max(maxX, e.a.x, e.b.x)
            minY = min(minY, e.a.y, e.b.y); maxY = max(maxY, e.a.y, e.b.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// The same region through `t`.
    public func transformed(_ t: CGAffineTransform) -> InkMask {
        if t == .identity { return self }
        return InkMask(edges: edges.map { Edge(a: $0.a.applying(t), b: $0.b.applying(t)) })
    }

    /// Cross product of `u` and `v`.
    @inlinable
    static func cross(_ u: CGPoint, _ v: CGPoint) -> CGFloat { u.x * v.y - u.y * v.x }

    /// Which side of edge `e` `p` is on: positive left of a to b (in y-down page space, visually right).
    @inlinable
    static func side(_ e: Edge, _ p: CGPoint) -> CGFloat {
        cross(CGPoint(x: e.b.x - e.a.x, y: e.b.y - e.a.y), CGPoint(x: p.x - e.a.x, y: p.y - e.a.y))
    }

    /// Winding number of the edges around `p` (Dan Sunday's crossing rule along +x; an upward edge with `p` on its
    /// positive side counts +1, a downward one with `p` on its negative side -1).
    public func winding(at p: CGPoint) -> Int {
        guard bounds.insetBy(dx: -1, dy: -1).contains(p), let row = rows[Self.index(p.y)] else { return 0 }
        var w = 0
        for i in row {
            let e = edges[Int(i)]
            if e.a.y <= p.y {
                if e.b.y > p.y, Self.side(e, p) > 0 { w += 1 }
            } else if e.b.y <= p.y, Self.side(e, p) < 0 {
                w -= 1
            }
        }
        return w
    }

    /// Inside the region (non-zero winding).
    public func contains(_ p: CGPoint) -> Bool { winding(at: p) != 0 }

    /// Distance from `p` to the nearest edge (infinity without edges).
    public func distance(to p: CGPoint) -> Double { distance(to: p, limit: .infinity) }

    /// The same, exact up to `limit`; beyond it, some value of at least `limit`. Searches the cells in rings around
    /// `p`'s cell: every cell of the next ring is at least `ring x cell` away.
    public func distance(to p: CGPoint, limit: Double) -> Double {
        guard !edges.isEmpty else { return .infinity }
        let far = bounds.insetBy(dx: -2 * Self.cell, dy: -2 * Self.cell)
        if !far.contains(p) {
            // Outside the edges' box: plain scan (no ring search through empty cells).
            var best = Double.infinity
            for e in edges { best = min(best, Self.distance(p, e)) }
            return best
        }
        let cx = Self.index(p.x), cy = Self.index(p.y)
        let reach = max(abs(Self.index(bounds.minX) - cx), abs(Self.index(bounds.maxX) - cx),
                        abs(Self.index(bounds.minY) - cy), abs(Self.index(bounds.maxY) - cy)) + 1
        var best = Double.infinity
        var r = 0
        while r <= reach {
            for y in (cy - r)...(cy + r) {
                let edge = y == cy - r || y == cy + r
                var x = cx - r
                while x <= cx + r {
                    if let list = cells[Self.key(x, y)] {
                        for i in list { best = min(best, Self.distance(p, edges[Int(i)])) }
                    }
                    x += edge || r == 0 ? 1 : 2 * r
                }
            }
            let cleared = Double(r) * Double(Self.cell)
            if best <= cleared || cleared >= limit { break }
            r += 1
        }
        return best
    }

    static func distance(_ p: CGPoint, _ e: Edge) -> Double {
        let abx = Double(e.b.x - e.a.x), aby = Double(e.b.y - e.a.y)
        let apx = Double(p.x - e.a.x), apy = Double(p.y - e.a.y)
        let l2 = abx * abx + aby * aby
        let t = l2 > 0 ? min(max((apx * abx + apy * aby) / l2, 0), 1) : 0
        return hypot(apx - t * abx, apy - t * aby)
    }

    /// Signed distance to the region's boundary: negative inside.
    public func signedDistance(to p: CGPoint) -> Double {
        let d = distance(to: p)
        return contains(p) ? -d : d
    }

    /// The mask's coverage at a pixel centre `p` with `pixel` page points per pixel: the ink edge's ramp
    /// (`InkEdge.coverage`) across the region's boundary, 1 well inside, 0 well outside. Ink coverage times this
    /// is what the GPU draws (NibInk.metal `inkMaskCoverage`).
    public func coverage(at p: CGPoint, pixel: Double, ramp: Double = InkEdge.rampPixels) -> Double {
        // Past half the ramp the coverage is 0 or 1 whatever the exact distance.
        let d = distance(to: p, limit: ramp * pixel)
        return InkEdge.coverage(pixelsOutside: (contains(p) ? -d : d) / pixel, ramp: ramp)
    }

    /// Whether ink of radius `r` centred at `p` shows anywhere: `p` inside, or the region within `r` of it.
    public func visible(_ p: CGPoint, radius r: Double) -> Bool {
        if contains(p) { return true }
        return distance(to: p, limit: r) < r
    }

    /// What the GPU needs to evaluate the mask anywhere inside `box` (convex, page space): the edges that meet it,
    /// and a reference point inside it with its winding. The winding at any point of the box is the reference's
    /// plus the signed crossings of the segment from that point to the reference with those edges (the segment
    /// stays in the box, so every edge it crosses is listed).
    public struct Local: Sendable, Equatable {
        public var edges: [Edge]
        public var reference: CGPoint
        public var winding: Int
    }

    public func local(in box: CGRect) -> Local {
        var near: [Edge] = []
        // Candidates from the cells the box meets (each once), then the exact overlap.
        var seen = Set<Int32>()
        if !edges.isEmpty, box.minX.isFinite, box.minY.isFinite, box.maxX.isFinite, box.maxY.isFinite {
            for y in Self.index(box.minY)...Self.index(box.maxY) {
                for x in Self.index(box.minX)...Self.index(box.maxX) {
                    if let list = cells[Self.key(x, y)] { seen.formUnion(list) }
                }
            }
        }
        for i in seen.sorted() {
            let e = edges[Int(i)]
            // Overlap of the edge's box with `box`, by intervals (CGRect.intersects is false for a flat box, which
            // every horizontal or vertical edge has).
            if min(e.a.x, e.b.x) <= box.maxX, max(e.a.x, e.b.x) >= box.minX,
               min(e.a.y, e.b.y) <= box.maxY, max(e.a.y, e.b.y) >= box.minY { near.append(e) }
        }
        // The box's centre, moved off any edge it lies on (the crossing count needs a point on one side).
        var ref = CGPoint(x: box.midX, y: box.midY)
        var k = 0
        while k < 8, near.contains(where: { Self.distance(ref, $0) < 1e-3 }) {
            k += 1
            ref = CGPoint(x: box.midX + box.width * 0.0371 * CGFloat(k), y: box.midY + box.height * 0.0293 * CGFloat(k))
        }
        return Local(edges: near, reference: ref, winding: winding(at: ref))
    }

    /// The winding at `p` from a `Local` (the GPU's rule, NibInk.metal `inkMaskCoverage`): the reference's winding
    /// plus, for each listed edge the segment from `p` to the reference crosses, +1 when `p` is on its positive side,
    /// else -1. Equal to `winding(at:)` for every `p` in the box (tests).
    public static func winding(at p: CGPoint, _ l: Local) -> Int {
        var w = l.winding
        let d = CGPoint(x: l.reference.x - p.x, y: l.reference.y - p.y)
        for e in l.edges {
            let sp = side(e, p), sr = side(e, l.reference)
            let sa = cross(d, CGPoint(x: e.a.x - p.x, y: e.a.y - p.y))
            let sb = cross(d, CGPoint(x: e.b.x - p.x, y: e.b.y - p.y))
            if (sp > 0) != (sr > 0), (sa >= 0) != (sb >= 0) { w += sp > 0 ? 1 : -1 }
        }
        return w
    }
}
