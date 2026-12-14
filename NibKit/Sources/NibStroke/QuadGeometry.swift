import Foundation
import CoreGraphics

/// A quadratic Bezier piece of a stroke's centre line with a radius at its start, control and end
/// point. The stroke is the area swept by a circle of radius `r(t)` moving along the curve, so ends and
/// joins are round.
public struct QuadSegment: Sendable, Equatable {
    public var p0: CGPoint
    public var p1: CGPoint
    public var p2: CGPoint
    public var r0: Double
    public var r1: Double
    public var r2: Double
    /// The nib's angle (radians, page coordinates, y down; `FlatNib.angle`) and its minor over major
    /// axis. Ratio 1 (every tool but the fountain pen): a round nib, the angle unused. Otherwise the swept
    /// shape is an ellipse with semi-axis r along angle + pi/2 and ratio x r along the angle.
    public var nibAngle: Float = 0
    public var nibRatio: Float = 1

    public init(p0: CGPoint, p1: CGPoint, p2: CGPoint, r0: Double, r1: Double, r2: Double) {
        self.p0 = p0; self.p1 = p1; self.p2 = p2; self.r0 = r0; self.r1 = r1; self.r2 = r2
    }

    /// The largest radius: for an elliptical nib its major semi-axis, so bounds hold either way.
    public var maxRadius: Double { max(r0, r1, r2) }

    /// Whether `p` lies in the box the GPU draws this piece in (NibInk.metal `inkStrokeVertex`): the control
    /// polygon's box along its chord (the axes for a dot or a closed piece), grown by the largest radius plus
    /// half the coverage ramp and one pixel (`pixel` page points per pixel, `ramp` in pixels). The swept nib
    /// never leaves it; for a flat nib the first-order distance (`signedDistance`) puts a faint halo past the
    /// tips that the GPU clips here, so the CPU twin clips there too.
    public func drawBoxContains(_ p: CGPoint, pixel: Double, ramp: Double = InkEdge.rampPixels) -> Bool {
        let q1 = (x: p1.x - p0.x, y: p1.y - p0.y), q2 = (x: p2.x - p0.x, y: p2.y - p0.y)
        let cl = hypot(q2.x, q2.y)
        let ax = cl > 1e-6 ? (x: q2.x / cl, y: q2.y / cl) : (x: 1.0, y: 0.0)
        let ay = (x: -ax.y, y: ax.x)
        let c1 = (x: q1.x * ax.x + q1.y * ax.y, y: q1.x * ay.x + q1.y * ay.y)
        let c2 = (x: cl > 1e-6 ? cl : q2.x * ax.x + q2.y * ax.y, y: q2.x * ay.x + q2.y * ay.y)
        let grow = maxRadius + (0.5 * ramp + 1) * pixel
        let v = (x: p.x - p0.x, y: p.y - p0.y)
        let u = (x: v.x * ax.x + v.y * ax.y, y: v.x * ay.x + v.y * ay.y)
        return u.x >= min(0, c1.x, c2.x) - grow && u.x <= max(0, c1.x, c2.x) + grow
            && u.y >= min(0, c1.y, c2.y) - grow && u.y <= max(0, c1.y, c2.y) + grow
    }

    /// True when all three points coincide: the segment draws a round dot.
    public var isDot: Bool { p0 == p1 && p1 == p2 }

    /// Bounds of the swept area (the control polygon's box contains the curve).
    public var bounds: CGRect {
        let minX = min(p0.x, p1.x, p2.x), maxX = max(p0.x, p1.x, p2.x)
        let minY = min(p0.y, p1.y, p2.y), maxY = max(p0.y, p1.y, p2.y)
        let m = maxRadius
        return CGRect(x: minX - m, y: minY - m, width: maxX - minX + 2 * m, height: maxY - minY + 2 * m)
    }

    public func point(at t: Double) -> CGPoint {
        let u = 1 - t
        return CGPoint(x: u * u * p0.x + 2 * u * t * p1.x + t * t * p2.x,
                       y: u * u * p0.y + 2 * u * t * p1.y + t * t * p2.y)
    }

    /// Derivative of the curve at `t` (not normalised; zero at a cusp or for a dot).
    public func derivative(at t: Double) -> CGVector {
        CGVector(dx: 2 * (1 - t) * (p1.x - p0.x) + 2 * t * (p2.x - p1.x),
                 dy: 2 * (1 - t) * (p1.y - p0.y) + 2 * t * (p2.y - p1.y))
    }

    public func radius(at t: Double) -> Double {
        let u = 1 - t
        return u * u * r0 + 2 * u * t * r1 + t * t * r2
    }

    /// The circle of the sweep that reaches furthest beside the centre-line point at `t`, a query `distance` from
    /// it (`tangent` the curve's derivative there; any space a circle stays a circle in): nil where the radius is
    /// constant. A radius changing by m per unit of length along a straight line is swept out to an edge tangent to
    /// the circle m d / sqrt(1 - m^2) of arc back towards the wider end, at d sqrt(1 - m^2) - r from the query; the
    /// circle there is taken (m capped at 0.9), so the edge is that of real circles of the sweep and never past it.
    /// Kept 0.001 of the piece inside its ends: a circle on the joint would tie exactly with the neighbour's own end
    /// circle, and the neighbour rule (`SDFRasterizer.owns`, the GPU's) must break ties the same way in Float.
    static func sweptCircle(t: Double, distance d: Double, tangent: (Double, Double),
                            r0: Double, r1: Double, r2: Double) -> Double? {
        let speed = hypot(tangent.0, tangent.1)
        guard speed > 1e-9, d > 0 else { return nil }
        let m = 2 * ((1 - t) * (r1 - r0) + t * (r2 - r1)) / speed
        guard abs(m) > 1e-3 else { return nil }
        let mm = min(abs(m), 0.9)
        let shift = mm * d / (1 - mm * mm).squareRoot()
        return min(max(t + (m > 0 ? shift : -shift) / speed, 1e-3), 1 - 1e-3)
    }

    /// Distance from `p` to the centre line and the curve parameter of the nearest point.
    public func nearest(to p: CGPoint) -> (distance: Double, t: Double) {
        QuadDistance.nearest(p0: p0, p1: p1, p2: p2, to: p)
    }

    /// Signed distance from `p` to the stroke's edge: negative inside, positive outside. The radius is
    /// the one at the nearest centre-line point, or the swept circle's below (exact for a constant radius, as
    /// the ball pen has).
    ///
    /// An elliptical nib (`nibRatio` < 1): the area an ellipse sweeps along the curve is the area a circle
    /// of radius r sweeps in the space mapped by the nib's inverse matrix (rotation, then 1 / ratio across
    /// the minor axis), so the distance is taken there and turned back into page points by the map's
    /// gradient (first order: exact at the edge, where the coverage ramp reads it). NibInk.metal does the
    /// same in float.
    ///
    /// Where the radius changes along the piece the edge beside the nearest centre-line point is swept by an
    /// earlier circle (`sweptCircle`), so that circle's distance is taken too: without it a fast thick-to-thin
    /// change drew the radius at the foot point, thinner than the sweep, and each piece's round end bulged out of
    /// it (visible wobbles after a quick pressure switch).
    public func signedDistance(to p: CGPoint) -> Double {
        guard nibRatio < 1 else {
            let n = nearest(to: p)
            var sd = n.distance - radius(at: n.t)
            let tg = derivative(at: n.t)
            if let t2 = Self.sweptCircle(t: n.t, distance: n.distance, tangent: (Double(tg.dx), Double(tg.dy)),
                                         r0: r0, r1: r1, r2: r2) {
                let c = point(at: t2)
                sd = min(sd, hypot(Double(p.x - c.x), Double(p.y - c.y)) - radius(at: t2))
            }
            return sd
        }
        let k = Double(max(nibRatio, 0.01)), ang = Double(nibAngle)
        let ma = (x: -sin(ang), y: cos(ang)), mi = (x: cos(ang), y: sin(ang))   // major, minor axis
        func map(_ v: CGPoint) -> CGPoint {
            let x = Double(v.x - p0.x), y = Double(v.y - p0.y)
            return CGPoint(x: x * ma.x + y * ma.y, y: (x * mi.x + y * mi.y) / k)
        }
        let q = map(p), m1 = map(p1), m2 = map(p2)
        let n = QuadDistance.nearest(p0: .zero, p1: m1, p2: m2, to: q)
        var sd = n.distance - radius(at: n.t)
        // The unit normal in the mapped space: across the curve where the nearest point is inside the piece
        // (the vector to it is perpendicular to the tangent there, and the tangent stays defined on the
        // centre line, where that vector's direction is rounding noise); else towards the query.
        let t = n.t, u = 1 - t
        let ax = Double(m1.x), ay = Double(m1.y), bx2 = Double(m2.x) - 2 * ax, by2 = Double(m2.y) - 2 * ay
        let tx = ax + t * bx2, ty = ay + t * by2, tl = (tx * tx + ty * ty).squareRoot()
        var nx: Double, ny: Double
        if t > 0, t < 1, tl > 1e-12 {
            nx = -ty / tl; ny = tx / tl
        } else if n.distance > 1e-12 {
            let bx = 2 * u * t * ax + t * t * Double(m2.x), by = 2 * u * t * ay + t * t * Double(m2.y)
            nx = (Double(q.x) - bx) / n.distance; ny = (Double(q.y) - by) / n.distance
        } else {
            return sd * k
        }
        // The swept circle (as the round nib), in the mapped space; its normal points from its centre to the query.
        if let t2 = Self.sweptCircle(t: t, distance: n.distance, tangent: (2 * tx, 2 * ty), r0: r0, r1: r1, r2: r2) {
            let cx = 2 * (1 - t2) * t2 * ax + t2 * t2 * Double(m2.x), cy = 2 * (1 - t2) * t2 * ay + t2 * t2 * Double(m2.y)
            let vx = Double(q.x) - cx, vy = Double(q.y) - cy, l = (vx * vx + vy * vy).squareRoot()
            let d2 = l - radius(at: t2)
            if d2 < sd, l > 1e-12 { sd = d2; nx = vx / l; ny = vy / l }
        }
        // Gradient of the mapped distance in page space: M^-T n.
        let gx = nx * ma.x + ny / k * mi.x, gy = nx * ma.y + ny / k * mi.y
        return sd / max((gx * gx + gy * gy).squareRoot(), 1e-9)
    }
}

/// Exact distance from a point to a quadratic Bezier curve.
///
/// With B(t) = P0 + 2t a + t^2 b (a = P1 - P0, b = P0 - 2 P1 + P2) and d = P0 - p, half the derivative
/// of the squared distance is the cubic g(t) = |b|^2 t^3 + 3 (a.b) t^2 + (2 |a|^2 + d.b) t + d.a. Its
/// minima in [0, 1] are where g crosses zero upwards. The roots of g' (a quadratic, solved in the stable
/// form) split [0, 1] into pieces on which g is monotonic, and each upward crossing is found by Newton
/// steps kept inside a shrinking bracket. Unlike a closed-form cubic (Cardano or trigonometric, as in
/// Inigo Quilez's shader version, MIT, shadertoy MlKcDD) nothing is divided by |b|^2, so nearly straight
/// segments, cusps, dots and huge or tiny scales stay exact to rounding. The Metal shader may use the
/// closed form in float; this is the reference that host tests measure against.
public enum QuadDistance {
    public static func nearest(p0: CGPoint, p1: CGPoint, p2: CGPoint, to p: CGPoint) -> (distance: Double, t: Double) {
        // Work relative to p0 so the numbers stay small.
        let q = Problem(ax: Double(p1.x - p0.x), ay: Double(p1.y - p0.y),
                        bx: Double(p0.x - 2 * p1.x + p2.x), by: Double(p0.y - 2 * p1.y + p2.y),
                        dx: Double(p0.x - p.x), dy: Double(p0.y - p.y))
        var bestD2 = q.d2(0), bestT = 0.0
        let end = q.d2(1)
        if end < bestD2 { bestD2 = end; bestT = 1 }

        // Breakpoints: the roots of g' inside (0, 1), in order.
        var k0 = 2.0, k1 = 2.0   // 2 means "none"
        let qa = 3 * q.c3, qb = 2 * q.c2, qc = q.c1
        if qa == 0 {
            if qb != 0 { k0 = -qc / qb }
        } else {
            let disc = qb * qb - 4 * qa * qc
            if disc >= 0 {
                let r = -0.5 * (qb + (qb >= 0 ? 1 : -1) * disc.squareRoot())
                k0 = r / qa
                k1 = r != 0 ? qc / r : k0
                if k1 < k0 { swap(&k0, &k1) }
            }
        }
        // Up to three intervals [0, e1], [e1, e2], [e2, 1] without an array (this runs per pixel in
        // the CPU rasterizer).
        var e1 = 1.0, e2 = 1.0
        if k0 > 0, k0 < 1 { e1 = k0 }
        if k1 > 0, k1 < 1, k1 != k0 { if e1 == 1 { e1 = k1 } else { e2 = k1 } }
        var lo = 0.0, glo = q.g(0)
        for i in 0..<3 {
            let hi = i == 0 ? e1 : (i == 1 ? e2 : 1.0)
            guard hi > lo else { continue }
            let ghi = q.g(hi)
            if hi < 1 {
                // An interior breakpoint can itself be a (degenerate) minimum where g only touches zero.
                let v = q.d2(hi)
                if v < bestD2 { bestD2 = v; bestT = hi }
            }
            if glo < 0, ghi > 0 {
                let t = q.root(lo, hi, glo, ghi)
                let v = q.d2(t)
                if v < bestD2 { bestD2 = v; bestT = t }
            }
            lo = hi; glo = ghi
        }
        return (bestD2.squareRoot(), bestT)
    }

    /// The point-to-curve problem in the frame of P0.
    private struct Problem {
        let ax, ay, bx, by, dx, dy: Double
        let c3, c2, c1, c0: Double

        init(ax: Double, ay: Double, bx: Double, by: Double, dx: Double, dy: Double) {
            self.ax = ax; self.ay = ay; self.bx = bx; self.by = by; self.dx = dx; self.dy = dy
            c3 = bx * bx + by * by
            c2 = 3 * (ax * bx + ay * by)
            c1 = 2 * (ax * ax + ay * ay) + (dx * bx + dy * by)
            c0 = ax * dx + ay * dy
        }

        @inline(__always) func d2(_ t: Double) -> Double {
            let x = dx + t * (2 * ax + t * bx), y = dy + t * (2 * ay + t * by)
            return x * x + y * y
        }

        @inline(__always) func g(_ t: Double) -> Double { ((c3 * t + c2) * t + c1) * t + c0 }

        @inline(__always) func gp(_ t: Double) -> Double { (3 * c3 * t + 2 * c2) * t + c1 }

        /// The zero of g on [lo, hi], where g rises from glo < 0 to ghi > 0: Newton steps kept inside
        /// the shrinking bracket, bisection when a step would leave it.
        func root(_ lo0: Double, _ hi0: Double, _ glo: Double, _ ghi: Double) -> Double {
            var lo = lo0, hi = hi0
            var t = lo - glo * (hi - lo) / (ghi - glo)
            if !(t > lo && t < hi) { t = 0.5 * (lo + hi) }
            for _ in 0..<80 {
                let gt = g(t)
                if gt == 0 { return t }
                if gt < 0 { lo = t } else { hi = t }
                let slope = gp(t)
                var next = slope > 0 ? t - gt / slope : .nan
                if !(next > lo && next < hi) { next = 0.5 * (lo + hi) }
                if abs(next - t) <= 1e-16 || hi - lo <= 1e-16 { return next }
                t = next
            }
            return t
        }
    }
}

/// Turns a stroke's points into quadratic pieces.
///
/// Greedy forward least-squares fit. A piece starts where the previous one ended (the first at the
/// first point) and is extended point by point while one quadratic still fits the points it spans:
/// root mean square distance within `tolerance`, every point within `maxDeviation`, radius within
/// `tolerance` (page points), at most `maxPoints` points and `maxLength` page points of chord. Its
/// control point and end point are the least-squares fit at chord-length parameters, so a piece
/// smooths the filtered samples' remaining noise instead of passing through each of them; the last
/// piece ends exactly at the last point, so the stroke starts and ends where the pen did. Pieces join
/// in position and radius; their directions at a join are each fitted to the same samples, so they
/// differ by little: on the synthetic corpus a join turns 1.1 degrees at the median and 4.6 at the 95th
/// percentile (tight wiggles turn more; the shape stays within the tolerance). No direction is forced
/// from one piece onto the next: a forced direction carries one piece's noise into the next and breaks
/// the stroke into many short pieces. One point gives a dot; consecutive points at the same place are
/// merged first (largest radius). Fewer, longer pieces than one per sample: about 8x fewer GPU quads
/// and 3 to 5x fewer fragments in handwriting.
///
/// Deterministic and incremental: whether a piece ends depends only on its points up to the first
/// point that does not fit and on where and how the previous piece ended; only the stroke's very last
/// point pins a piece's end. `Incremental` runs the same fit on settled points as they arrive and
/// freezes a piece once the point that ended it is settled; the open tail is fitted from where the
/// frozen pieces stop. So the frozen pieces plus the tail's fit of the final points are exactly (bit for
/// bit) `segments(_:)` of those points: nothing moves when the pen lifts and the finished layer fits the
/// stroke from scratch.
///
/// Format: the stored points do not change (FORMAT.md section 14). This derivation replaces version 1's
/// one-piece-per-point midpoint B-spline (the curve now stays within the tolerance of the points
/// instead of running through their chord midpoints); nothing has shipped with the old one.
public enum QuadFitter {
    /// Root mean square distance, page points, between a piece and the points it spans (about 0.13 px
    /// at fit on the iPad Pro 11, 0.66 px at 5x zoom); also the largest radius error.
    public static let tolerance = 0.05
    /// Largest distance of any one point from its piece, page points.
    public static let maxDeviation = 0.1
    /// At most this many points per piece. Bounds the cost per point.
    public static let maxPoints = 24
    /// Longest chord of a piece, page points: long pieces have large boxes on the GPU.
    public static let maxLength = 8.0
    /// The most one piece turns (radians, between its start and end directions). Without it, straight
    /// bits showed on curves: within the tolerance a piece spanned up to `maxLength` of a bend (on recorded
    /// curves 8.7 to 17 screen pt at the median, where the shaping's own quads are 1.3 to 3.3); a parabola that
    /// long flattens towards its ends and meets the next piece at a kink (joints 9.7 degrees at the
    /// median, 53 at p90).
    /// With pieces built along the points' directions (`Fitter.tangentPiece`) 60 degrees (a parabola's end
    /// curvature 0.65 of its middle): flat runs inside the bends p90 8.5 to 6.25 screen pt, as the
    /// bend's turn 65.7 to 49.1 degrees, joints on curves p90 24.7 to 0 degrees; pieces 689 to
    /// 888 on 31 recorded strokes (45 degrees: 986 pieces, the same flats).
    public static let maxTurn = 60.0 * .pi / 180

    /// Whether a piece turns 10 degrees or more (the tangent track binds there).
    static func bends(_ s: QuadSegment) -> Bool {
        let dx = Double(s.p1.x - s.p0.x), dy = Double(s.p1.y - s.p0.y), ex = Double(s.p2.x - s.p1.x), ey = Double(s.p2.y - s.p1.y)
        let a = (dx * dx + dy * dy).squareRoot(), b = (ex * ex + ey * ey).squareRoot()
        guard a > 1e-12, b > 1e-12 else { return false }
        return (dx * ex + dy * ey) / (a * b) < cos(10.0 * .pi / 180)
    }

    /// Whether a piece with D = P1 - P0 and C = P2 - P0 turns within `maxTurn`.
    @inline(__always) static func turnsWithin(_ dx: Double, _ dy: Double, _ cx: Double, _ cy: Double) -> Bool {
        let ex = cx - dx, ey = cy - dy
        let a = (dx * dx + dy * dy).squareRoot(), b = (ex * ex + ey * ey).squareRoot()
        guard a > 1e-12, b > 1e-12 else { return true }
        return (dx * ex + dy * ey) / (a * b) >= cos(maxTurn)
    }

    public static func segments(_ input: [StrokePoint], nibRatio: Double = 1) -> [QuadSegment] {
        var out: [QuadSegment] = [], scratch: [StrokePoint] = []
        segments(input, into: &out, scratch: &scratch, nibRatio: nibRatio)
        return out
    }

    /// Same as `segments(_:)`, writing into `out` and using `scratch`, both kept between calls so a
    /// caller that refits allocates nothing once they have grown.
    /// `nibRatio` < 1 (the fountain pen): every piece carries that ratio and the nib angle of the point it
    /// ends at (the points' `azimuth`), as the live fit does (`Incremental.nibRatio`).
    public static func segments(_ input: [StrokePoint], into out: inout [QuadSegment], scratch pts: inout [StrokePoint],
                                nibRatio: Double = 1) {
        out.removeAll(keepingCapacity: true)
        pts.removeAll(keepingCapacity: true)
        pts.reserveCapacity(input.count)
        for p in input { appendMerging(p, to: &pts) }
        guard !pts.isEmpty else { return }
        out.reserveCapacity(out.count + pts.count / 4 + 2)
        pts.withUnsafeBufferPointer { q in
            Fitter(q: q, base: 0, count: q.count, nibRatio: Float(nibRatio))
                .fit(from: 0, knownEnd: 0, sums: Sums(x0: 0, y0: 0), start: nil, into: &out)
        }
    }

    /// Appends `p`, or merges it into the last point when it is at the same place.
    @inline(__always)
    static func appendMerging(_ p: StrokePoint, to pts: inout [StrokePoint]) {
        if let l = pts.last, p.x == l.x, p.y == l.y {
            pts[pts.count - 1].r = max(l.r, p.r)
        } else {
            pts.append(p)
        }
    }

    /// Where the previous piece ended (its end point and radius): the next piece starts there.
    public struct Joint: Sendable, Equatable {
        public var x: Double, y: Double, r: Double
        /// The points' own direction at the point the previous piece ended on (`Fitter.direction`), taken while
        /// its neighbours were there: the live tail's fit starts after it and cannot see the point before.
        public var dx = 0.0, dy = 0.0

        init(after s: QuadSegment, direction: (x: Double, y: Double)?) {
            x = Double(s.p2.x); y = Double(s.p2.y); r = s.r2
            dx = direction?.x ?? 0; dy = direction?.y ?? 0
        }
    }

    // MARK: Incremental fit

    /// The fit run on a stroke's settled points as they arrive (the live stroke). `frozen` only grows;
    /// `beginTail(_:)` gives what is needed to fit the rest. Constant cost per point (the least-squares
    /// sums are updated, not recomputed), plus one check pass per piece.
    public struct Incremental: Sendable {
        /// Pieces that can no longer change, in order.
        public private(set) var frozen: [QuadSegment] = []
        /// Settled points after merging repeats (append only).
        public private(set) var points: [StrokePoint] = []
        /// The open piece covers points after this one.
        public private(set) var runStart = 0
        /// The open piece's sums cover its points up to this one (none when `runEnd <= runStart`).
        public private(set) var runEnd = 0
        /// Where the open piece starts (nil: at the first point).
        public private(set) var start: Joint?
        /// The nib ratio every piece carries (`segments(_:nibRatio:)`); set before the first point.
        public var nibRatio: Float = 1
        /// The open piece's least-squares sums up to `runEnd`.
        private var sums = Sums(x0: 0, y0: 0)

        public init(capacity: Int = 0) {
            frozen.reserveCapacity(capacity / 4)
            points.reserveCapacity(capacity)
        }

        /// A point that will never change again (its position and radius), in stroke order.
        public mutating func append(_ p: StrokePoint) {
            QuadFitter.appendMerging(p, to: &points)
            // A point is usable once settled and not the last settled one (a later repeat could still
            // raise its radius). A usable point is never the stroke's last, so no piece end is pinned.
            let usable = points.count - 2
            guard usable >= runStart + 1, runEnd < usable else { return }
            var out = frozen, s = runStart, e = runEnd, joint = start, acc = sums
            frozen = []
            points.withUnsafeBufferPointer { q in
                let f = Fitter(q: q, base: 0, count: .max, nibRatio: nibRatio)
                while true {
                    if e <= s {
                        guard s + 1 <= usable else { break }
                        acc = f.begin(s, joint)
                        e = s + 1
                        continue
                    }
                    let k = e + 1
                    guard k <= usable else { break }
                    var trial = acc
                    trial.add(q[k], data: true)
                    if f.accepts(s, k, joint, trial, pinned: false) {
                        acc = trial
                        e = k
                    } else {
                        let (seg, end) = f.close(s, e, joint, acc, pinned: false)
                        out.append(seg)
                        joint = Joint(after: seg, direction: f.direction(end))
                        s = end
                        e = s
                    }
                }
            }
            frozen = out
            runStart = s
            runEnd = e
            start = joint
            sums = acc
        }

        /// Fills `tail` with the open piece's settled points followed by `open` (the points that may
        /// still change, then the prediction), merged as `segments(_:)` merges them.
        public func tail<S: Sequence>(_ open: S, into tail: inout Tail) where S.Element == StrokePoint {
            beginTail(&tail)
            for p in open { tail.append(p) }
        }

        /// Starts `tail` with the open piece's settled points and state; append the open points with
        /// `Tail.append(_:)`.
        public func beginTail(_ tail: inout Tail) {
            tail.points.removeAll(keepingCapacity: true)
            tail.base = runStart
            tail.runEnd = runEnd
            tail.start = start
            tail.sums = sums
            tail.nibRatio = nibRatio
            if runStart < points.count { tail.points.append(contentsOf: points[runStart...]) }
        }
    }

    /// The input of the open tail's fit, copied out of the builder so the fit can run later (once per
    /// display refresh) without keeping the builder. Reuse one value: no allocation once grown.
    public struct Tail: Sendable {
        /// Points from global index `base` (the open piece's first point) on.
        public var points: [StrokePoint] = []
        public var base = 0
        public var runEnd = 0
        public var start: Joint?
        var sums = Sums(x0: 0, y0: 0)
        var nibRatio: Float = 1
        /// The builder's scratch for the open points it hands over (kept here, so no allocation per frame).
        var scratch: [StrokePoint] = []

        public init(capacity: Int = 64) { points.reserveCapacity(capacity); scratch.reserveCapacity(capacity) }

        public mutating func append(_ p: StrokePoint) { QuadFitter.appendMerging(p, to: &points) }

        public var isEmpty: Bool { points.isEmpty }

        /// The pieces after the frozen ones, into `out` (cleared first).
        public func fit(into out: inout [QuadSegment]) {
            out.removeAll(keepingCapacity: true)
            guard !points.isEmpty else { return }
            points.withUnsafeBufferPointer { q in
                Fitter(q: q, base: base, count: base + q.count, nibRatio: nibRatio)
                    .fit(from: base, knownEnd: runEnd, sums: sums, start: start, into: &out)
            }
        }
    }

    // MARK: The fit

    /// Least-squares sums of a piece's points: B(t) = P0 + w D + v C with w = 2t(1 - t), v = t^2,
    /// D = P1 - P0, C = P2 - P0, t_i = c_i / L (c_i the length along the points to point i, L the whole
    /// length). Kept as power sums of c (Sk = sum c^k u, Mk = sum c^k, U = sum |u|^2 with u = p - P0), so
    /// adding a point is constant work and the total length is not needed first.
    struct Sums: Sendable {
        let x0: Double, y0: Double
        var total = 0.0
        var px: Double, py: Double
        var s1x = 0.0, s1y = 0.0, s2x = 0.0, s2y = 0.0
        var m2 = 0.0, m3 = 0.0, m4 = 0.0, uu = 0.0
        var count = 0

        init(x0: Double, y0: Double) {
            self.x0 = x0; self.y0 = y0; px = x0; py = y0
        }

        /// The next point along the stroke; `data` when the piece must fit it (the pinned last point is
        /// only length).
        mutating func add(_ p: StrokePoint, data: Bool) {
            let dx = p.x - px, dy = p.y - py
            total += (dx * dx + dy * dy).squareRoot()
            px = p.x; py = p.y
            guard data else { return }
            let c = total, c2 = c * c
            let ux = p.x - x0, uy = p.y - y0
            s1x += c * ux; s1y += c * uy
            s2x += c2 * ux; s2y += c2 * uy
            m2 += c2; m3 += c2 * c; m4 += c2 * c2
            uu += ux * ux + uy * uy
            count += 1
        }
    }

    /// The greedy fit over merged points `q` (global index `base` at `q[0]`, `count` points in the
    /// stroke, `Int.max` while it is still growing).
    struct Fitter {
        let q: UnsafeBufferPointer<StrokePoint>
        let base: Int
        let count: Int
        var nibRatio: Float = 1

        @inline(__always) subscript(_ i: Int) -> StrokePoint { q[i - base] }

        /// The points' own direction at point `i` (unit): from its neighbours, one-sided at the first and the
        /// last point there is. Nil where they coincide.
        func direction(_ i: Int) -> (x: Double, y: Double)? {
            let a = self[i > base ? i - 1 : i], b = self[i + 1 < base + q.count ? i + 1 : i]
            let dx = b.x - a.x, dy = b.y - a.y, l = (dx * dx + dy * dy).squareRoot()
            return l > 1e-9 ? (dx / l, dy / l) : nil
        }

        /// The piece from the joint (or point `s`) to point `e` that leaves and arrives along the points' own
        /// directions there (`direction`): its control point is where those two lines meet. Nil when they do not
        /// meet ahead of both ends within the chord (an inflection, a turn back), it turns more than `maxTurn` or
        /// it leaves the points. Least-squares pieces spanned long stretches of a bend (straight bits on curves),
        /// flattened towards their ends and joined with kinks (on recorded strokes 2 degrees at the
        /// median, 25 at p90). Pieces built along the points'
        /// directions join smoothly; a joint's direction comes from the points, not from the piece before (a
        /// direction carried from piece to piece carries its error along: tried, 4 times the pieces).
        func tangentPiece(_ s: Int, _ e: Int, _ joint: Joint?) -> QuadSegment? {
            let start = joint.flatMap { $0.dx != 0 || $0.dy != 0 ? (x: $0.dx, y: $0.dy) : nil } ?? (joint == nil ? direction(s) : nil)
            guard e - s <= maxPoints, let t0 = start, let t2 = direction(e) else { return nil }
            let x0 = joint?.x ?? self[s].x, y0 = joint?.y ?? self[s].y
            let last = self[e]
            let cx = last.x - x0, cy = last.y - y0, chord = (cx * cx + cy * cy).squareRoot()
            guard chord > 1e-9, chord <= maxLength else { return nil }
            // P0 + a t0 = P2 - b t2.
            let det = t0.x * t2.y - t0.y * t2.x
            var px: Double, py: Double
            if abs(det) < 1e-9 {
                // Parallel directions: only a straight piece fits.
                guard abs(t0.x * cy - t0.y * cx) <= 1e-6 * chord, t0.x * cx + t0.y * cy > 0 else { return nil }
                px = x0 + cx / 2; py = y0 + cy / 2
            } else {
                let a = (cx * t2.y - cy * t2.x) / det, b = (t0.x * cy - t0.y * cx) / det
                guard a > 0, b > 0, a <= chord, b <= chord else { return nil }
                px = x0 + a * t0.x; py = y0 + a * t0.y
            }
            let r0 = joint?.r ?? self[s].r
            var seg = QuadSegment(p0: CGPoint(x: x0, y: y0), p1: CGPoint(x: px, y: py), p2: CGPoint(x: last.x, y: last.y),
                                  r0: r0, r1: (r0 + last.r) / 2, r2: last.r)
            if nibRatio < 1 { seg.nibRatio = nibRatio; seg.nibAngle = Float(last.azimuth) }
            guard turnsWithin(px - x0, py - y0, cx, cy), e == s + 1 || passes(seg, s, e, pinned: true) else { return nil }
            // Root mean square distance within `tolerance`, the least-squares pieces' own, measured to the piece
            // (an earlier fit measured it at chord-length parameters, which read high, and allowed twice the tolerance);
            // every point stays within `maxDeviation`.
            if e > s + 1 {
                var total = 0.0, px0 = x0, py0 = y0
                for i in (s + 1)...e { let p = self[i]; total += hypot(p.x - px0, p.y - py0); px0 = p.x; py0 = p.y }
                var cum = 0.0, sum2 = 0.0
                px0 = x0; py0 = y0
                let ddx = px - x0, ddy = py - y0, ex = cx - 2 * ddx, ey = cy - 2 * ddy
                for i in (s + 1)..<e {
                    let p = self[i]
                    cum += hypot(p.x - px0, p.y - py0); px0 = p.x; py0 = p.y
                    // From the chord-length parameter, two Newton steps to the nearest point on the piece
                    // (at the chord parameter alone the rms read high and rejected most of these pieces past 3
                    // points, so long least-squares pieces took the gentle bends and kinked where they met).
                    var t = total > 0 ? cum / total : 0
                    let ux = p.x - x0, uy = p.y - y0
                    var vx = 2 * t * ddx + t * t * ex - ux, vy = 2 * t * ddy + t * t * ey - uy
                    for _ in 0..<2 {
                        let bx = 2 * ddx + 2 * t * ex, by = 2 * ddy + 2 * t * ey
                        let g = vx * bx + vy * by, gp = bx * bx + by * by + 2 * (vx * ex + vy * ey)
                        guard gp > 0 else { break }
                        t = min(max(t - g / gp, 0), 1)
                        vx = 2 * t * ddx + t * t * ex - ux; vy = 2 * t * ddy + t * t * ey - uy
                    }
                    sum2 += vx * vx + vy * vy
                }
                guard sum2 <= tolerance * tolerance * Double(e - s) else { return nil }
            }
            return seg
        }

        /// Sums for the piece after point `s` holding its first point.
        func begin(_ s: Int, _ joint: Joint?) -> Sums {
            var sums = Sums(x0: joint?.x ?? self[s].x, y0: joint?.y ?? self[s].y)
            sums.add(self[s + 1], data: true)
            return sums
        }

        /// The fit from point `first` to the end. The open piece's sums up to `knownEnd` may be given
        /// (the incremental state); the result is the same as fitting from `first` without them.
        func fit(from first: Int, knownEnd: Int, sums known: Sums, start: Joint?, into out: inout [QuadSegment]) {
            let n = count
            if n == 1 {
                let f = self[0]
                var dot = QuadSegment(p0: f.point, p1: f.point, p2: f.point, r0: f.r, r1: f.r, r2: f.r)
                if nibRatio < 1 { dot.nibRatio = nibRatio; dot.nibAngle = Float(f.azimuth) }
                out.append(dot)
                return
            }
            var s = first, joint = start
            var e = knownEnd, acc = known
            while s < n - 1 {
                if e <= s {
                    if s + 1 == n - 1 {
                        // Only the last point is left: the piece ends there.
                        var pin = Sums(x0: joint?.x ?? self[s].x, y0: joint?.y ?? self[s].y)
                        pin.add(self[s + 1], data: false)
                        out.append(close(s, s + 1, joint, pin, pinned: true).segment)
                        return
                    }
                    acc = begin(s, joint)
                    e = s + 1
                }
                var pinnedEnd = false
                while e + 1 < n {
                    let k = e + 1
                    var trial = acc
                    let pinned = k == n - 1
                    trial.add(self[k], data: !pinned)
                    guard accepts(s, k, joint, trial, pinned: pinned) else { break }
                    acc = trial
                    e = k
                    pinnedEnd = pinned
                }
                let (seg, end) = close(s, e, joint, acc, pinned: pinnedEnd)
                out.append(seg)
                joint = Joint(after: seg, direction: direction(end))
                s = end
                e = s
            }
        }

        /// The least-squares piece for `sums` ending at point `e` (exactly there when `pinned`).
        func solve(_ e: Int, _ sums: Sums, pinned: Bool, r0: Double) -> QuadSegment {
            let k = coefficients(e, sums, pinned: pinned)
            let x0 = sums.x0, y0 = sums.y0, r2 = self[e].r
            var seg = QuadSegment(p0: CGPoint(x: x0, y: y0), p1: CGPoint(x: x0 + k.dx, y: y0 + k.dy),
                                  p2: CGPoint(x: x0 + k.cx, y: y0 + k.cy), r0: r0, r1: (r0 + r2) / 2, r2: r2)
            if nibRatio < 1 { seg.nibRatio = nibRatio; seg.nibAngle = Float(self[e].azimuth) }
            return seg
        }

        /// D = P1 - P0 and C = P2 - P0 of the least-squares piece, and its squared distances summed over
        /// the points (at their chord-length parameters).
        func coefficients(_ e: Int, _ sums: Sums, pinned: Bool) -> (dx: Double, dy: Double, cx: Double, cy: Double, sse: Double) {
            let last = self[e]
            let x0 = sums.x0, y0 = sums.y0
            let l = sums.total > 0 ? sums.total : 1, l2 = l * l
            let ww = 4 * (sums.m2 - 2 * sums.m3 / l + sums.m4 / l2) / l2
            let wv = 2 * (sums.m3 - sums.m4 / l) / (l2 * l)
            let vv = sums.m4 / (l2 * l2)
            let wux = 2 * sums.s1x / l - 2 * sums.s2x / l2, wuy = 2 * sums.s1y / l - 2 * sums.s2y / l2
            let vux = sums.s2x / l2, vuy = sums.s2y / l2
            var cx: Double, cy: Double, dx: Double, dy: Double
            if pinned {
                // Unknown D (C is the last point).
                cx = last.x - x0; cy = last.y - y0
                if ww > 1e-12 {
                    dx = (wux - cx * wv) / ww; dy = (wuy - cy * wv) / ww
                } else {
                    dx = cx / 2; dy = cy / 2
                }
            } else {
                // Unknowns D and C, per axis: [ww wv; wv vv] [D; C] = [wu; vu].
                let det = ww * vv - wv * wv
                if det > 1e-12 * ww * vv, det > 0 {
                    dx = (wux * vv - wv * vux) / det; cx = (ww * vux - wv * wux) / det
                    dy = (wuy * vv - wv * vuy) / det; cy = (ww * vuy - wv * wuy) / det
                } else {
                    cx = vux / vv; cy = vuy / vv
                    dx = cx / 2; dy = cy / 2
                }
            }
            // sum |u - w D - v C|^2, expanded.
            let sse = sums.uu - 2 * (dx * wux + dy * wuy + cx * vux + cy * vuy)
                + (dx * dx + dy * dy) * ww + 2 * (dx * cx + dy * cy) * wv + (cx * cx + cy * cy) * vv
            return (dx, dy, cx, cy, sse)
        }

        /// Whether the piece after point `s` may grow to point `k` (`sums` include `k`): within the
        /// caps, root mean square distance within `tolerance`.
        func accepts(_ s: Int, _ k: Int, _ joint: Joint?, _ sums: Sums, pinned: Bool) -> Bool {
            guard k - s <= maxPoints else { return false }
            if tangentPiece(s, k, joint) != nil { return true }
            // Once a piece along the points' directions fits, the piece ends with it rather than growing into a
            // least-squares one (those join with kinks, and short ones are near straight).
            // On a bend only: along a straight line least-squares pieces are long and straight, as they should be.
            if k - 1 > s, let t = tangentPiece(s, k - 1, joint), bends(t) { return false }
            let c = coefficients(k, sums, pinned: pinned)
            guard c.cx * c.cx + c.cy * c.cy <= maxLength * maxLength, turnsWithin(c.dx, c.dy, c.cx, c.cy) else { return false }
            return c.sse <= tolerance * tolerance * Double(max(sums.count, 1))
        }

        /// The piece after point `s` up to point `e` with `sums`, after the check pass: every point
        /// within `maxDeviation`, radius within `tolerance`. When a point is too far, the piece ends one
        /// point earlier (sums recomputed) until it passes; one interval always passes. Returns the piece
        /// and the point it ends at.
        func close(_ s: Int, _ e: Int, _ joint: Joint?, _ sums: Sums, pinned: Bool) -> (segment: QuadSegment, end: Int) {
            let r0 = joint?.r ?? self[s].r
            var end = e, acc = sums, pin = pinned
            // Rather than a least-squares piece, the longest piece along the points' directions that still covers
            // half the span (the remaining straight cuts in recorded strokes were 159 of 210 at a least-squares piece
            // next to one along the points, a long gentle stretch kinked 6 degrees at the median where they meet).
            var half = end
            while (half - s) * 2 >= end - s, half > s {
                if let seg = tangentPiece(s, half, joint) { return (seg, half) }
                half -= 1
            }
            while true {
                if let seg = tangentPiece(s, end, joint) { return (seg, end) }
                let seg = solve(end, acc, pinned: pin, r0: r0)
                if end == s + 1 || passes(seg, s, end, pinned: pin) { return (seg, end) }
                end -= 1
                pin = false
                acc = Sums(x0: acc.x0, y0: acc.y0)
                for i in (s + 1)...end { acc.add(self[i], data: true) }
            }
        }

        /// The check pass: each of the piece's points within `maxDeviation` (at its chord-length
        /// parameter, or when too far there, after two Newton steps on the true distance) and its
        /// radius within `tolerance`.
        func passes(_ seg: QuadSegment, _ s: Int, _ e: Int, pinned: Bool) -> Bool {
            let x0 = Double(seg.p0.x), y0 = Double(seg.p0.y)
            let dx = Double(seg.p1.x) - x0, dy = Double(seg.p1.y) - y0
            let cx = Double(seg.p2.x) - x0, cy = Double(seg.p2.y) - y0
            let ex = cx - 2 * dx, ey = cy - 2 * dy   // B'' / 2
            var total = 0.0
            var px = x0, py = y0
            for i in (s + 1)...e {
                let p = self[i]
                total += ((p.x - px) * (p.x - px) + (p.y - py) * (p.y - py)).squareRoot()
                px = p.x; py = p.y
            }
            guard total > 0 else { return true }
            let far2 = maxDeviation * maxDeviation
            let r0 = seg.r0, r1 = seg.r1, r2 = seg.r2
            var cum = 0.0
            px = x0; py = y0
            for i in (s + 1)...(pinned ? e - 1 : e) {
                let p = self[i]
                cum += ((p.x - px) * (p.x - px) + (p.y - py) * (p.y - py)).squareRoot()
                px = p.x; py = p.y
                var t = cum / total
                let ux = p.x - x0, uy = p.y - y0
                // B(t) - p relative to P0: 2t D + t^2 (C - 2D) - u.
                var vx = 2 * t * dx + t * t * ex - ux, vy = 2 * t * dy + t * t * ey - uy
                if vx * vx + vy * vy > far2 {
                    for _ in 0..<2 {
                        let bx = 2 * dx + 2 * t * ex, by = 2 * dy + 2 * t * ey   // B'
                        let g = vx * bx + vy * by
                        let gp = bx * bx + by * by + 2 * (vx * ex + vy * ey)
                        guard gp > 0 else { break }
                        t = min(max(t - g / gp, 0), 1)
                        vx = 2 * t * dx + t * t * ex - ux
                        vy = 2 * t * dy + t * t * ey - uy
                    }
                    if vx * vx + vy * vy > far2 { return false }
                }
                let w = 1 - t
                if abs(w * w * r0 + 2 * w * t * r1 + t * t * r2 - p.r) > tolerance { return false }
            }
            return true
        }
    }

    /// The swept area of variable-radius pieces as a filled outline (the wet surface draws a
    /// varying width by filling this; fill with the non-zero rule). The radius along a piece is the
    /// quadratic Bezier of r0, r1, r2, as in the shader; `outset` is added to every radius (negative
    /// insets, floored at 0.02). Left offsets forward, a round cap, right offsets back, a round cap. Each
    /// piece is sampled about every 2 page points (2 to 16 samples). Offsets are exact where the radius
    /// changes slower than the arc length (|dr/ds| < 1), which the width model keeps.
    public static func outline(_ segments: [QuadSegment], outset: Double = 0) -> CGPath {
        let path = CGMutablePath()
        guard !segments.isEmpty else { return path }
        var centre: [(p: CGPoint, n: CGVector, r: Double)] = []
        for (k, seg) in segments.enumerated() {
            let len = hypot(seg.p1.x - seg.p0.x, seg.p1.y - seg.p0.y) + hypot(seg.p2.x - seg.p1.x, seg.p2.y - seg.p1.y)
            let steps = min(max(Int((len / 2).rounded(.up)), 2), 16)
            for j in (k == 0 ? 0 : 1)...steps {
                let t = Double(j) / Double(steps), u = 1 - t
                let p = seg.point(at: t)
                // Tangent of the quadratic; at a degenerate end use the chord.
                var dx = 2 * (u * (seg.p1.x - seg.p0.x) + t * (seg.p2.x - seg.p1.x))
                var dy = 2 * (u * (seg.p1.y - seg.p0.y) + t * (seg.p2.y - seg.p1.y))
                if hypot(dx, dy) < 1e-9 { dx = seg.p2.x - seg.p0.x; dy = seg.p2.y - seg.p0.y }
                let l = hypot(dx, dy)
                let n = l > 1e-9 ? CGVector(dx: -dy / l, dy: dx / l) : (centre.last?.n ?? CGVector(dx: 0, dy: 1))
                let r = max(u * u * seg.r0 + 2 * u * t * seg.r1 + t * t * seg.r2 + outset, 0.02)
                centre.append((p, n, r))
            }
        }
        guard let first = centre.first, let last = centre.last else { return path }
        if centre.count == 1 || segments.allSatisfy(\.isDot) {
            path.addEllipse(in: CGRect(x: first.p.x - first.r, y: first.p.y - first.r, width: 2 * first.r, height: 2 * first.r))
            return path
        }
        path.move(to: CGPoint(x: first.p.x + first.n.dx * first.r, y: first.p.y + first.n.dy * first.r))
        for c in centre.dropFirst() { path.addLine(to: CGPoint(x: c.p.x + c.n.dx * c.r, y: c.p.y + c.n.dy * c.r)) }
        let a1 = atan2(last.n.dy, last.n.dx)
        path.addArc(center: last.p, radius: last.r, startAngle: a1, endAngle: a1 - .pi, clockwise: true)
        for c in centre.reversed().dropFirst() { path.addLine(to: CGPoint(x: c.p.x - c.n.dx * c.r, y: c.p.y - c.n.dy * c.r)) }
        let a0 = atan2(-first.n.dy, -first.n.dx)
        path.addArc(center: first.p, radius: first.r, startAngle: a0, endAngle: a0 - .pi, clockwise: true)
        path.closeSubpath()
        return path
    }

    /// The centre line as a CGPath (for vector drawing and export: stroke it with a round cap and join
    /// at 2r). A dot becomes a zero-length line, which CoreGraphics draws as a round cap.
    public static func centreLine(_ segments: [QuadSegment]) -> CGPath {
        let path = CGMutablePath()
        guard let first = segments.first else { return path }
        path.move(to: first.p0)
        var end = first.p0
        for s in segments {
            // A dashed stroke's next dash: a new subpath, not a line across the gap.
            if abs(s.p0.x - end.x) > 1e-6 || abs(s.p0.y - end.y) > 1e-6 { path.move(to: s.p0) }
            end = s.p2
            if s.isDot {
                path.addLine(to: s.p2)
            } else {
                path.addQuadCurve(to: s.p2, control: s.p1)
            }
        }
        return path
    }
}
