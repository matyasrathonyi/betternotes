import Foundation

/// John Hobby's smooth curve through points (the METAFONT / MetaPost `..` path with tension 1 and
/// curl 1), as cubic Bezier pieces. Used for `shape` kind `path` (imported smooth shapes are stored
/// as Hobby points) and for curved connectors through middle points. Pure maths, no drawing.
///
/// Method (Knuth, The METAFONTbook ch. 14; Hobby 1986): the outgoing angle at every point is chosen so
/// the mock curvature is continuous, which is a tridiagonal linear system (cyclic for a closed curve);
/// the control points then follow Hobby's velocity function. Corner points split the curve into
/// pieces that are solved separately with curl ends, so the curve may turn sharply there.
public enum HobbyCurve {
    public struct Point: Sendable, Equatable {
        public var x: Double, y: Double
        public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
    }

    /// One cubic piece: start, two controls, end.
    public struct Cubic: Sendable, Equatable {
        public var p0: Point, c1: Point, c2: Point, p1: Point
        public init(_ p0: Point, _ c1: Point, _ c2: Point, _ p1: Point) {
            self.p0 = p0; self.c1 = c1; self.c2 = c2; self.p1 = p1
        }

        public func at(_ t: Double) -> Point {
            let u = 1 - t
            let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
            return Point(a * p0.x + b * c1.x + c * c2.x + d * p1.x, a * p0.y + b * c1.y + c * c2.y + d * p1.y)
        }

        /// The two halves at `t` (de Casteljau).
        public func split(_ t: Double) -> (Cubic, Cubic) {
            func lerp(_ a: Point, _ b: Point) -> Point { Point(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t) }
            let ab = lerp(p0, c1), bc = lerp(c1, c2), cd = lerp(c2, p1)
            let abc = lerp(ab, bc), bcd = lerp(bc, cd), m = lerp(abc, bcd)
            return (Cubic(p0, ab, abc, m), Cubic(m, bcd, cd, p1))
        }
    }

    /// Cubic pieces through `points` (two or more). `corners[i]` true makes point i a corner: the curve
    /// is solved on each side of it separately (an open end on both sides). A closed curve gets one
    /// piece per point; an open one, one fewer. Coincident neighbours are skipped.
    public static func cubics(_ points: [Point], corners: [Bool]? = nil, closed: Bool) -> [Cubic] {
        var pts: [Point] = []
        var corner: [Bool] = []
        for (i, p) in points.enumerated() where p.x.isFinite && p.y.isFinite {
            let c = corners.map { i < $0.count ? $0[i] : false } ?? false
            if let last = pts.last, hypot(last.x - p.x, last.y - p.y) < 1e-9 {
                corner[corner.count - 1] = corner[corner.count - 1] || c
                continue
            }
            pts.append(p)
            corner.append(c)
        }
        if closed, pts.count > 1, let f = pts.first, let l = pts.last, hypot(f.x - l.x, f.y - l.y) < 1e-9 {
            corner[0] = corner[0] || corner[corner.count - 1]
            pts.removeLast()
            corner.removeLast()
        }
        guard pts.count >= 2 else { return [] }
        let n = pts.count
        if !closed {
            // Split at interior corners into open runs.
            var out: [Cubic] = []
            var start = 0
            for i in 1..<n where corner[i] || i == n - 1 {
                out += open(Array(pts[start...i]))
                start = i
            }
            return out
        }
        guard let first = corner.firstIndex(of: true) else { return cyclic(pts) }
        // Closed with corners: start at a corner, run to each next corner, wrap back to the first.
        let rotated = Array(pts[first...] + pts[..<first]) + [pts[first]]
        let rc = Array(corner[first...] + corner[..<first]) + [true]
        var out: [Cubic] = []
        var start = 0
        for i in 1..<rotated.count where rc[i] {
            out += open(Array(rotated[start...i]))
            start = i
        }
        return out
    }

    // MARK: Solver

    private static func angle(_ a: Point, _ b: Point) -> Double { atan2(b.y - a.y, b.x - a.x) }

    private static func wrap(_ a: Double) -> Double {
        var v = a.truncatingRemainder(dividingBy: 2 * .pi)
        if v > .pi { v -= 2 * .pi }
        if v <= -.pi { v += 2 * .pi }
        return v
    }

    /// Hobby's velocity with tension 1.
    static func velocity(_ theta: Double, _ phi: Double) -> Double {
        let s5 = 5.0.squareRoot(), s2 = 2.0.squareRoot()
        let num = 2 + s2 * (sin(theta) - sin(phi) / 16) * (sin(phi) - sin(theta) / 16) * (cos(theta) - cos(phi))
        let den = 3 * (1 + 0.5 * (s5 - 1) * cos(theta) + 0.5 * (3 - s5) * cos(phi))
        guard den > 1e-9 else { return 4 }
        return min(max(num / den, 0), 4)
    }

    /// The piece from `a` to `b` leaving at `theta` above the chord and arriving `phi` below it.
    private static func piece(_ a: Point, _ b: Point, theta: Double, phi: Double) -> Cubic {
        let d = hypot(b.x - a.x, b.y - a.y)
        let w = angle(a, b)
        let r = d * velocity(theta, phi), s = d * velocity(phi, theta)
        let c1 = Point(a.x + r * cos(w + theta), a.y + r * sin(w + theta))
        let c2 = Point(b.x - s * cos(w - phi), b.y - s * sin(w - phi))
        return Cubic(a, c1, c2, b)
    }

    /// An open run with curl 1 at both ends.
    static func open(_ z: [Point]) -> [Cubic] {
        let n = z.count - 1
        guard n >= 1 else { return [] }
        if n == 1 { return [piece(z[0], z[1], theta: 0, phi: 0)] }
        var d = [Double](repeating: 0, count: n)
        for k in 0..<n { d[k] = max(hypot(z[k + 1].x - z[k].x, z[k + 1].y - z[k].y), 1e-9) }
        var psi = [Double](repeating: 0, count: n + 1)
        for k in 1..<n { psi[k] = wrap(angle(z[k], z[k + 1]) - angle(z[k - 1], z[k])) }
        // Rows 0...n of a tridiagonal system in theta_0...theta_n.
        var a = [Double](repeating: 0, count: n + 1), b = a, c = a, r = a
        b[0] = 1; c[0] = 1; r[0] = -psi[1]
        for k in 1..<n {
            a[k] = 1 / d[k - 1]
            b[k] = 2 / d[k - 1] + 2 / d[k]
            c[k] = 1 / d[k]
            r[k] = -2 * psi[k] / d[k - 1] - psi[k + 1] / d[k]
        }
        a[n] = 1; b[n] = 1; r[n] = 0
        let theta = tridiagonal(a, b, c, r)
        var out: [Cubic] = []
        for k in 0..<n {
            let phi = -theta[k + 1] - psi[k + 1]
            out.append(piece(z[k], z[k + 1], theta: theta[k], phi: phi))
        }
        return out
    }

    /// A closed curve through every point (no corners).
    static func cyclic(_ z: [Point]) -> [Cubic] {
        let n = z.count
        if n == 2 {
            // Two points: a symmetric lens-free loop is degenerate; draw there and back as a straight line.
            return [piece(z[0], z[1], theta: 0, phi: 0), piece(z[1], z[0], theta: 0, phi: 0)]
        }
        var d = [Double](repeating: 0, count: n)
        for k in 0..<n { d[k] = max(hypot(z[(k + 1) % n].x - z[k].x, z[(k + 1) % n].y - z[k].y), 1e-9) }
        var psi = [Double](repeating: 0, count: n)
        for k in 0..<n {
            let prev = z[(k - 1 + n) % n], next = z[(k + 1) % n]
            psi[k] = wrap(angle(z[k], next) - angle(prev, z[k]))
        }
        var a = [Double](repeating: 0, count: n), b = a, c = a, r = a
        for k in 0..<n {
            let dp = d[(k - 1 + n) % n]
            a[k] = 1 / dp
            b[k] = 2 / dp + 2 / d[k]
            c[k] = 1 / d[k]
            r[k] = -2 * psi[k] / dp - psi[(k + 1) % n] / d[k]
        }
        let theta = cyclicTridiagonal(a, b, c, r)
        var out: [Cubic] = []
        for k in 0..<n {
            let phi = -theta[(k + 1) % n] - psi[(k + 1) % n]
            out.append(piece(z[k], z[(k + 1) % n], theta: theta[k], phi: phi))
        }
        return out
    }

    /// Thomas algorithm: a[i] x[i-1] + b[i] x[i] + c[i] x[i+1] = r[i].
    static func tridiagonal(_ a: [Double], _ b: [Double], _ c: [Double], _ r: [Double]) -> [Double] {
        let n = b.count
        var cp = [Double](repeating: 0, count: n), rp = cp
        var denom = b[0]
        guard abs(denom) > 1e-12 else { return [Double](repeating: 0, count: n) }
        cp[0] = c[0] / denom
        rp[0] = r[0] / denom
        for i in 1..<n {
            denom = b[i] - a[i] * cp[i - 1]
            guard abs(denom) > 1e-12 else { return [Double](repeating: 0, count: n) }
            cp[i] = i < n - 1 ? c[i] / denom : 0
            rp[i] = (r[i] - a[i] * rp[i - 1]) / denom
        }
        var x = [Double](repeating: 0, count: n)
        x[n - 1] = rp[n - 1]
        if n >= 2 { for i in stride(from: n - 2, through: 0, by: -1) { x[i] = rp[i] - cp[i] * x[i + 1] } }
        return x
    }

    /// Cyclic tridiagonal (a[0] couples to x[n-1], c[n-1] to x[0]) by Sherman-Morrison.
    static func cyclicTridiagonal(_ a: [Double], _ b: [Double], _ c: [Double], _ r: [Double]) -> [Double] {
        let n = b.count
        guard n >= 3 else { return tridiagonal(a, b, c, r) }
        let alpha = c[n - 1], beta = a[0]
        let gamma = -b[0]
        var bb = b
        bb[0] = b[0] - gamma
        bb[n - 1] = b[n - 1] - alpha * beta / gamma
        let x = tridiagonal(a, bb, c, r)
        var u = [Double](repeating: 0, count: n)
        u[0] = gamma
        u[n - 1] = alpha
        let z = tridiagonal(a, bb, c, u)
        let num = x[0] + beta * x[n - 1] / gamma
        let den = 1 + z[0] + beta * z[n - 1] / gamma
        guard abs(den) > 1e-12 else { return x }
        let f = num / den
        return (0..<n).map { x[$0] - f * z[$0] }
    }

    // MARK: Rounded corners

    /// `cubics` with each corner whose radius is above 0 rounded: both pieces meeting there are cut back
    /// by the tangent length of a circle of that radius (at most 45% of the shorter piece) and joined by
    /// a circular arc. For straight sides this is exactly a fillet of that radius.
    public static func rounded(_ pieces: [Cubic], radiusAt: (Point) -> Double, closed: Bool) -> [Cubic] {
        guard pieces.count >= 2 else { return pieces }
        var out = pieces
        let n = out.count
        // Joints between piece i and i+1 (and the wrap joint for a closed curve).
        let joints = closed ? Array(0..<n) : Array(0..<(n - 1))
        var arcs: [Int: Cubic] = [:]
        for i in joints {
            let j = (i + 1) % n
            let p = out[i].p1
            let r = radiusAt(p)
            guard r > 0 else { continue }
            let tin = direction(out[i], atEnd: true), tout = direction(out[j], atEnd: false)
            let turn = wrap(atan2(tout.y, tout.x) - atan2(tin.y, tin.x))
            guard abs(turn) > 0.01, abs(turn) < .pi - 0.01 else { continue }
            var cut = r * tan(abs(turn) / 2)
            cut = min(cut, 0.45 * approxLength(out[i]), 0.45 * approxLength(out[j]))
            guard cut > 1e-6 else { continue }
            let ti = parameter(out[i], distanceFromEnd: cut), tj = parameter(out[j], distanceFromStart: cut)
            out[i] = out[i].split(ti).0
            out[j] = out[j].split(tj).1
            let a = out[i].p1, b = out[j].p0
            // Arc between the cut points, tangent to both pieces: control length for an arc of `turn`.
            let radius = cut / max(tan(abs(turn) / 2), 1e-9)
            let k = 4.0 / 3.0 * tan(abs(turn) / 4) * radius
            let da = direction(out[i], atEnd: true), db = direction(out[j], atEnd: false)
            arcs[i] = Cubic(a, Point(a.x + da.x * k, a.y + da.y * k), Point(b.x - db.x * k, b.y - db.y * k), b)
        }
        guard !arcs.isEmpty else { return out }
        var result: [Cubic] = []
        for i in 0..<n {
            result.append(out[i])
            // The wrap arc (closed curves) comes last and ends where piece 0 now starts.
            if let arc = arcs[i] { result.append(arc) }
        }
        return result
    }

    private static func direction(_ c: Cubic, atEnd: Bool) -> Point {
        var dx: Double, dy: Double
        if atEnd {
            dx = c.p1.x - c.c2.x; dy = c.p1.y - c.c2.y
            if hypot(dx, dy) < 1e-9 { dx = c.p1.x - c.c1.x; dy = c.p1.y - c.c1.y }
            if hypot(dx, dy) < 1e-9 { dx = c.p1.x - c.p0.x; dy = c.p1.y - c.p0.y }
        } else {
            dx = c.c1.x - c.p0.x; dy = c.c1.y - c.p0.y
            if hypot(dx, dy) < 1e-9 { dx = c.c2.x - c.p0.x; dy = c.c2.y - c.p0.y }
            if hypot(dx, dy) < 1e-9 { dx = c.p1.x - c.p0.x; dy = c.p1.y - c.p0.y }
        }
        let l = max(hypot(dx, dy), 1e-12)
        return Point(dx / l, dy / l)
    }

    static func approxLength(_ c: Cubic, steps: Int = 24) -> Double {
        var total = 0.0, last = c.p0
        for s in 1...steps {
            let q = c.at(Double(s) / Double(steps))
            total += hypot(q.x - last.x, q.y - last.y)
            last = q
        }
        return total
    }

    private static func parameter(_ c: Cubic, distanceFromStart d: Double) -> Double {
        var total = 0.0, last = c.p0
        let steps = 64
        for s in 1...steps {
            let t = Double(s) / Double(steps)
            let q = c.at(t)
            let step = hypot(q.x - last.x, q.y - last.y)
            if total + step >= d {
                let f = step > 0 ? (d - total) / step : 0
                return t - (1 - f) / Double(steps)
            }
            total += step
            last = q
        }
        return 1
    }

    private static func parameter(_ c: Cubic, distanceFromEnd d: Double) -> Double {
        let reversed = Cubic(c.p1, c.c2, c.c1, c.p0)
        return 1 - parameter(reversed, distanceFromStart: d)
    }
}
