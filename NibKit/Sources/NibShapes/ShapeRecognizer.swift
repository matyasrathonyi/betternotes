import CoreGraphics
import Foundation

/// Recognises a single stroke as a line, circle, ellipse, rectangle or triangle and fits clean geometry
/// for "draw and hold".
///
/// Method (simple and deterministic, no templates):
/// 1. Drop the trailing hold, resample the path to evenly spaced points.
/// 2. Closure: if the path comes back near its start after at least 60% of its length, it is a closed loop;
///    anything drawn past the start (overdraw) is cut off for fitting but still counts in the error.
/// 3. Open paths: a total-least-squares line, accepted when the points stay close to it and the path is
///    nearly as long as the chord. Open paths with corners and straight pieces are `.openPolyline`.
/// 4. Closed loops: corners are local maxima of the turning angle between chords a few samples long.
///    Candidates are a least-squares circle (Kasa), a least-squares ellipse (axes from the principal
///    directions, then a linear fit in that frame) and, for 3 or 4 corners, a polygon whose sides are
///    line fits between the corners. Each error is the RMS distance of all points to the candidate over
///    the loop's equivalent radius. The smallest error under its tolerance wins.
public enum ShapeRecognizer {
    static let openSamples = 96
    static let loopSamples = 64
    static let cornerWindow = 3
    static let cornerAngle = 55.0 * .pi / 180

    public static func recognize(_ samples: [ShapeSample], options: ShapeOptions = ShapeOptions()) -> ShapeResult {
        var raw: [Vec] = []
        for s in trimmingHold(samples, options: options) where raw.last != s.vec { raw.append(s.vec) }
        guard raw.count >= 3 else { return .none }
        let xs = raw.map(\.x), ys = raw.map(\.y)
        let diag = Vec(xs.max()! - xs.min()!, ys.max()! - ys.min()!).length
        guard diag >= options.minimumSize else { return .none }

        let path = resample(raw, count: openSamples)
        let length = pathLength(path)

        // Closure: the closest return to the start after 60% of the path. Real drags on the iPad:
        // hands often stop a circle short, about 90% of the way round; 0.2 of the diagonal missed those.
        let closeTolerance = 0.35 * diag
        var cumulative = [0.0]
        for i in 1..<path.count { cumulative.append(cumulative[i - 1] + distance(path[i - 1], path[i])) }
        let late = path.indices.filter { cumulative[$0] >= 0.6 * length }
        if let end = late.min(by: { distance(path[$0], path[0]) < distance(path[$1], path[0]) }),
           distance(path[end], path[0]) <= closeTolerance {
            // The raw samples up to the same return (dense, for the gap a round shape leaves: `gapShare`).
            var rawLength = [0.0]
            for i in 1..<raw.count { rawLength.append(rawLength[i - 1] + distance(raw[i - 1], raw[i])) }
            let rawLate = raw.indices.filter { rawLength[$0] >= 0.6 * rawLength[raw.count - 1] }
            let rawEnd = rawLate.min(by: { distance(raw[$0], raw[0]) < distance(raw[$1], raw[0]) }) ?? raw.count - 1
            let closed = closedShape(path: path, loopEnd: end, start: raw[0], options: options, loopRaw: Array(raw[...rawEnd]))
            if closed.kind != .none { return closed }
            // A zigzag can end near its start; nothing closed fits, so judge it as an open path.
        }
        return openShape(path: path, options: options)
    }

    /// The samples without a trailing hold: when the pen rested at the end for at least `holdTrimMinimum`
    /// seconds, everything within the hold radius is replaced by one sample at the resting point, so
    /// tremor and hooks while holding do not bend the shape and nothing of the real motion is cut off early.
    static func trimmingHold(_ samples: [ShapeSample], options: ShapeOptions) -> [ShapeSample] {
        guard options.trimsHold, samples.count > 2,
              HoldDetector.holdDuration(samples, radius: options.holdRadius) >= holdTrimMinimum else { return samples }
        let k = HoldDetector.holdStart(samples, radius: options.holdRadius)
        let rest = samples[k...]
        let x = rest.map(\.x).reduce(0, +) / Double(rest.count)
        let y = rest.map(\.y).reduce(0, +) / Double(rest.count)
        return Array(samples[..<k]) + [ShapeSample(x: x, y: y, t: samples[samples.count - 1].t)]
    }

    static let holdTrimMinimum = 0.15
    static let polylineTolerance = 0.04

    // MARK: - Open strokes

    static func openShape(path: [Vec], options: ShapeOptions) -> ShapeResult {
        let length = pathLength(path)
        let chord = distance(path[0], path[path.count - 1])
        guard length > 0 else { return .none }
        let axis = principalAxis(path)
        let normal = Vec(-axis.direction.y, axis.direction.x)
        let devs = path.map { abs(($0 - axis.center).dot(normal)) }
        let lineError = rms(devs) / max(chord, 1e-9)
        let maxDev = devs.max()! / max(chord, 1e-9)
        if chord / length > 0.8, maxDev < options.lineTolerance * 2.5, lineError < options.lineTolerance {
            var a = axis.center + axis.direction * (path[0] - axis.center).dot(axis.direction)
            var b = axis.center + axis.direction * (path[path.count - 1] - axis.center).dot(axis.direction)
            let angle = atan2(b.y - a.y, b.x - a.x)
            if let snapped = axisSnap(angle, degrees: options.axisSnapDegrees) {
                let mid = (a + b) / 2, half = distance(a, b) / 2
                let dir = Vec(cos(snapped), sin(snapped))
                a = mid - dir * half
                b = mid + dir * half
            }
            let confidence = max(0.05, 1 - lineError / options.lineTolerance)
            return ShapeResult(kind: .line, confidence: confidence,
                               shape: .line(start: CGPoint(x: a.x, y: a.y), end: CGPoint(x: b.x, y: b.y)))
        }
        // Straight pieces joined at corners: recognised, never snapped. Each piece's interior (two samples
        // away from its corners, which are only located to a sample or two) must lie close to a fitted line.
        let corners = cornerIndices(path, cyclic: false)
        if !corners.isEmpty {
            let cuts = [0] + corners + [path.count - 1]
            var worst = 0.0
            for j in 0..<(cuts.count - 1) {
                let lo = cuts[j] + (j == 0 ? 0 : 2), hi = cuts[j + 1] - (j == cuts.count - 2 ? 0 : 2)
                guard hi - lo >= 2 else { worst = .infinity; break }
                let piece = Array(path[lo...hi])
                let fit = principalAxis(piece)
                let normal = Vec(-fit.direction.y, fit.direction.x)
                let err = rms(piece.map { ($0 - fit.center).dot(normal) }) / max(pathLength(piece), 1e-9)
                worst = max(worst, err)
            }
            if worst < polylineTolerance {
                return ShapeResult(kind: .openPolyline, confidence: max(0.05, 1 - worst / polylineTolerance), shape: nil)
            }
        }
        return .none
    }

    // MARK: - Closed strokes

    static func closedShape(path: [Vec], loopEnd: Int, start: Vec, options: ShapeOptions, loopRaw: [Vec]? = nil) -> ShapeResult {
        var loopPath = Array(path[...loopEnd])
        loopPath.append(path[0])
        var loop = resample(loopPath, count: loopSamples + 1)
        loop.removeLast()
        let area = abs(signedArea(loop))
        let size = (area / .pi).squareRoot()
        guard size > 0, area > 0 else { return .none }
        // A loop thinner than this is a line drawn back over itself, not a shape.
        let axis = principalAxis(loop)
        guard axis.minor > 0.004 * axis.major else { return .none }

        // `accept` decides whether a candidate fits at all (polygons leave out their rounded corners);
        // `error` (every point against the clean shape) decides between candidates that fit.
        var candidates: [(kind: ShapeKind, accept: Double, error: Double, tolerance: Double, shape: FittedShape)] = []

        if let e = fitEllipse(loop) {
            let ratio = e.b / e.a
            let ellipseError = rms(path.map { ellipseDistance($0, e) }) / size
            if ratio >= options.circleRatio {
                // A hand circle is often a little oval (0.8 to 0.9). The least-squares circle can then
                // miss by more than the tolerance although the stroke is plainly round; the circle through
                // the ellipse's centre with its mean radius stands in for it.
                var circle = Circle(center: e.center, radius: (e.a + e.b) / 2)
                var err = ellipseError
                if let c = fitCircle(loop) {
                    let kasa = rms(path.map { abs(distance($0, c.center) - c.radius) }) / size
                    if kasa <= ellipseError * 1.25 { circle = c; err = min(kasa, ellipseError) }
                }
                candidates.append((.circle, err, err, options.ellipseTolerance,
                                   .circle(center: CGPoint(x: circle.center.x, y: circle.center.y), radius: circle.radius)))
            } else {
                var rotation = e.rotation
                if let s = axisSnap(rotation, degrees: options.axisSnapDegrees) { rotation = s }
                rotation = normalizedHalfTurn(rotation)
                candidates.append((.ellipse, ellipseError, ellipseError, options.ellipseTolerance,
                                   .ellipse(center: CGPoint(x: e.center.x, y: e.center.y), radiusX: e.a, radiusY: e.b,
                                            rotation: rotation)))
            }
        }

        // Corners from the turning angle miss well rounded ones (a quick triangle), so the extreme
        // points of the loop (its diameter, then the points farthest from it) are tried as corners too.
        // Each set is refitted from the sides' straight middles, so the corners come out sharp.
        let clockwise = signedArea(loop) < 0
        var cornerSets: [[Int]] = []
        let turning = cornerIndices(loop, cyclic: true)
        if turning.count == 3 || turning.count == 4 { cornerSets.append(turning) }
        cornerSets += extremeCorners(loop)
        var bestPolygon: (kind: ShapeKind, accept: Double, error: Double, tolerance: Double, shape: FittedShape)?
        let fromTurning = turning.count == 3 || turning.count == 4
        for (setIndex, corners) in cornerSets.enumerated() {
            guard var poly = fitPolygon(loop, corners: corners) else { continue }
            if poly.count == 4 {
                // Corners from extreme points find four on a trapezoid or a "D" too, so
                // those need angles closer to square (hand rectangles stay within 18 degrees).
                let extreme = !(fromTurning && setIndex == 0)
                let angle = extreme ? extremeRectangleAngle : options.rectangleAngleTolerance
                guard let rect = regularRectangle(poly, options: options, angleTolerance: angle) else { continue }
                poly = rect
            } else if !triangleIsSound(poly) {
                continue
            }
            if (signedArea(poly) < 0) != clockwise { poly.reverse() }
            let first = poly.indices.min { distance(poly[$0], start) < distance(poly[$1], start) }!
            poly = Array(poly[first...] + poly[..<first])
            let (whole, sides) = polygonErrors(path, poly)
            // Over the radius of the circle with the polygon's perimeter: the loop's area radius is only
            // 0.37 of a triangle's side (0.56 of a square's), which judged triangles far more strictly.
            let scale = max(1e-9, pathLength(poly + [poly[0]]) / (2 * .pi))
            let err = whole / scale, accept = sides / scale
            // A polygon must also follow the stroke as a whole: rounded corners, not a different shape
            // (2.5 times let a semicircle, a trapezoid and a "D" through; hand-drawn triangles and
            // rectangles stay under 1 time).
            guard err < options.polygonTolerance * wholeLimit else { continue }
            // And its sides must be straight. A side that bulges outward is a curve (a semicircle's
            // arc, a "D"'s bowl), however well three or four corners fit it.
            guard sideBend(path, poly) < maxSideBend else { continue }
            let pts = poly.map { CGPoint(x: $0.x, y: $0.y) }
            let candidate = poly.count == 4
                ? (ShapeKind.rectangle, accept, err, options.polygonTolerance, FittedShape.rectangle(corners: pts))
                : (ShapeKind.triangle, accept, err, options.polygonTolerance, FittedShape.triangle(corners: pts))
            if bestPolygon == nil || candidate.1 / candidate.3 < bestPolygon!.accept / bestPolygon!.tolerance {
                bestPolygon = candidate
            }
        }
        if let bestPolygon { candidates.append(bestPolygon) }

        // What was drawn after the loop closed must stay on the shape (overdraw, a hook);
        // a stem that leaves it (a handwritten "a") means the stroke is not that shape.
        // The gap is measured on the loop resampled to 32 even steps: on raw samples, a slow stroke's jitter added
        // length and made the gap look small (a 310 degree arc read 0.07 at 0.5 pt jitter, 0.135 clean).
        let share = gapShare(resample(loopRaw ?? Array(path[...loopEnd]), count: shareSamples))
        let accepted = candidates.filter {
            $0.accept < $0.tolerance && tailDeparture(path, after: loopEnd, $0.shape) <= tailLimit * size
                && (($0.kind != .circle && $0.kind != .ellipse) || share <= maxGapShare)
        }
        guard let best = accepted.min(by: { $0.error < $1.error }) else { return .none }
        return ShapeResult(kind: best.kind, confidence: max(0.05, 1 - best.accept / best.tolerance), shape: best.shape)
    }

    /// Held "C" arcs of 300 to 320 degrees used to close into circles (193 times in 200, 115 before the checks
    /// above): a circle or ellipse needs the stroke to come round to within 14% of the closed loop's
    /// length, measured on the loop resampled to 32 steps. A clean 300 degree arc leaves 16%, 310 degrees 13.5%,
    /// 320 degrees 11%. Swept with the hand-drawn set, a held-arc set and slow, dense, jittery held arcs,
    /// 0.14 keeps hand circles at 297 of 300 and ellipses at 291, triangles and rectangles as they were,
    /// closes no slow jittery 300 degree arc, and brings the held-arc set's C arcs to 137 of 200.
    static let maxGapShare = 0.14
    /// Points the loop is resampled to before its gap is measured.
    static let shareSamples = loopSamples / 2 + 1

    /// The gap a loop leaves open, as a share of the closed loop's length: the chord from its end back to its
    /// start over the loop's length plus that chord.
    static func gapShare(_ loop: [Vec]) -> Double {
        guard loop.count > 1 else { return 1 }
        let chord = distance(loop[loop.count - 1], loop[0])
        let total = pathLength(loop) + chord
        return total > 0 ? chord / total : 1
    }

    /// How far the stroke drawn after the loop closed (overdraw, a hook, an "a"'s stem) leaves `shape`:
    /// the largest distance of those points from its outline, in page points.
    static func tailDeparture(_ path: [Vec], after loopEnd: Int, _ shape: FittedShape) -> Double {
        guard loopEnd + 1 < path.count else { return 0 }
        let outline: [Vec]
        switch shape {
        case let .circle(c, r):
            outline = (0..<96).map { Vec(c.x + r * cos(Double($0) * .pi / 48), c.y + r * sin(Double($0) * .pi / 48)) }
        case let .ellipse(c, rx, ry, rot):
            outline = (0..<96).map { i in
                let a = Double(i) * .pi / 48
                return Vec(c.x, c.y) + Vec(rx * cos(a), ry * sin(a)).rotated(rot)
            }
        case let .triangle(pts), let .rectangle(pts):
            outline = pts.map { Vec($0.x, $0.y) }
        default:
            return 0
        }
        let k = outline.count
        return path[(loopEnd + 1)...].map { p in
            (0..<k).map { segmentDistance(p, outline[$0], outline[($0 + 1) % k]) }.min()!
        }.max() ?? 0
    }

    /// Polygon checks: the whole-stroke error limit over the polygon tolerance, the largest
    /// outward bend of a side (`sideBend`) and the angle allowance for rectangles from extreme corners.
    /// Measured on generated strokes: hand-drawn triangles and rectangles reach 0.97 times, bend 0.10 at the
    /// 95th percentile (0.25 at most) and 18 degrees; a closed semicircle bends 0.26 and more, a trapezoid's
    /// whole error is 1.2 times and more, a held "D" bends 0.13 and more. At 0.13 about 1% of hand
    /// triangles and rectangles with wobbly sides stay as drawn (0.17 would keep them and snap 1 "D" in 200).
    static let wholeLimit = 1.0
    static let maxSideBend = 0.13
    static let extremeRectangleAngle = 18.0
    /// How far the stroke after the loop's close may leave the shape, over the loop's area radius: hand-drawn
    /// overdraw and hooks reach 0.23, a handwritten "a"'s stem 0.42 and more.
    static let tailLimit = 0.3

    /// The most outward bend of a side: a parabola `offset = c0 + c1 t + c2 t^2` (offset outward, both over
    /// the side's length, t from 0 to 1 along it) fitted to the stroke's points along the side away from its
    /// corners; the bend is the parabola's sagitta over the whole side, -c2 / 4 (a side bulging outward is
    /// positive). A quarter circle drawn as one side bends about 0.18; a straight side about 0.
    static func sideBend(_ path: [Vec], _ poly: [Vec]) -> Double {
        let k = poly.count
        let ccw = signedArea(poly) > 0
        var pts = [[(Double, Double)]](repeating: [], count: k)
        for p in path {
            let j = poly.indices.min { segmentDistance(p, poly[$0], poly[($0 + 1) % k]) < segmentDistance(p, poly[$1], poly[($1 + 1) % k]) }!
            let a = poly[j], b = poly[(j + 1) % k]
            let len = distance(a, b)
            guard len > 0 else { continue }
            let d = (b - a) / len
            let t = (p - a).dot(d) / len
            guard t > cornerZone * 0.5, t < 1 - cornerZone * 0.5 else { continue }
            let off = (p - a).cross(d) / len
            pts[j].append((t, ccw ? off : -off))
        }
        var worst = -Double.infinity
        for j in 0..<k where pts[j].count >= 6 {
            var m = [[Double]](repeating: [0, 0, 0], count: 3), r = [0.0, 0, 0]
            for (t, o) in pts[j] {
                let row = [1, t, t * t]
                for i in 0..<3 { r[i] += row[i] * o; for c in 0..<3 { m[i][c] += row[i] * row[c] } }
            }
            guard let c = solve(m, r) else { continue }
            worst = max(worst, -c[2] / 4)
        }
        return worst.isFinite ? worst : 0
    }

    /// Share of the shorter side next to a corner within which a drawn corner may run round.
    static let cornerZone = 0.3

    /// RMS distance of `path` to the polygon: over every point, and over the points along the sides
    /// only (away from the corners by `cornerZone` of the shorter side next to each).
    static func polygonErrors(_ path: [Vec], _ poly: [Vec]) -> (whole: Double, sides: Double) {
        let k = poly.count
        let zones = (0..<k).map { j in
            cornerZone * min(distance(poly[j], poly[(j + 1) % k]), distance(poly[j], poly[(j + k - 1) % k]))
        }
        var all: [Double] = [], sides: [Double] = []
        for p in path {
            let d = poly.indices.map { segmentDistance(p, poly[$0], poly[($0 + 1) % k]) }.min()!
            all.append(d)
            if !(0..<k).contains(where: { distance(p, poly[$0]) < zones[$0] }) { sides.append(d) }
        }
        // Mostly corner (a tiny or very round loop): judge it by every point.
        return (rms(all), sides.count * 3 >= path.count ? rms(sides) : rms(all))
    }

    /// Corner guesses from the loop's extreme points: a triangle (the two points farthest apart, then
    /// the point farthest from the line through them) and a quadrilateral (the farthest pair as a
    /// diagonal, then the farthest point on each side of it). Indices in loop order.
    static func extremeCorners(_ loop: [Vec]) -> [[Int]] {
        let n = loop.count
        guard n >= 8 else { return [] }
        var a = 0, b = 0, far = -1.0
        for i in 0..<n {
            for j in (i + 1)..<n where distance(loop[i], loop[j]) > far {
                far = distance(loop[i], loop[j]); a = i; b = j
            }
        }
        guard far > 0 else { return [] }
        let dir = (loop[b] - loop[a]) / far
        let side = loop.indices.map { (loop[$0] - loop[a]).cross(dir) }
        var out: [[Int]] = []
        if let c = side.indices.max(by: { abs(side[$0]) < abs(side[$1]) }), abs(side[c]) > 0.1 * far {
            out.append([a, b, c].sorted())
        }
        if let p = side.indices.max(by: { side[$0] < side[$1] }), let q = side.indices.min(by: { side[$0] < side[$1] }),
           side[p] > 0.1 * far, -side[q] > 0.1 * far {
            out.append([a, b, p, q].sorted())
        }
        return out
    }

    // MARK: - Corners

    /// Indices of corners: local maxima of the turning angle between chords `cornerWindow` samples long,
    /// above `cornerAngle`. Endpoints of open paths are never corners.
    static func cornerIndices(_ p: [Vec], cyclic: Bool) -> [Int] {
        let n = p.count, w = cornerWindow
        guard n > 2 * w + 1 else { return [] }
        func at(_ i: Int) -> Vec { p[((i % n) + n) % n] }
        var turn = [Double](repeating: 0, count: n)
        let range = cyclic ? 0..<n : w..<(n - w)
        for i in range {
            let a = at(i) - at(i - w), b = at(i + w) - at(i)
            guard a.length > 0, b.length > 0 else { continue }
            turn[i] = abs(atan2(a.cross(b), a.dot(b)))
        }
        var out: [Int] = []
        for i in range where turn[i] >= cornerAngle {
            var isMax = true
            for k in -w...w where k != 0 {
                let j = cyclic ? ((i + k) % n + n) % n : i + k
                guard j >= 0, j < n else { continue }
                if turn[j] > turn[i] || (turn[j] == turn[i] && j < i) { isMax = false; break }
            }
            if isMax { out.append(i) }
        }
        return out
    }

    // MARK: - Fits

    struct Circle { var center: Vec; var radius: Double }
    struct Ellipse { var center: Vec; var a: Double; var b: Double; var rotation: Double }

    /// Algebraic (Kasa) circle fit on centred points.
    static func fitCircle(_ p: [Vec]) -> Circle? {
        let m = centroid(p)
        var sxx = 0.0, syy = 0.0, sxy = 0.0, sx = 0.0, sy = 0.0, sxz = 0.0, syz = 0.0, sz = 0.0
        for q in p {
            let d = q - m
            let z = d.x * d.x + d.y * d.y
            sxx += d.x * d.x; syy += d.y * d.y; sxy += d.x * d.y; sx += d.x; sy += d.y
            sxz += d.x * z; syz += d.y * z; sz += z
        }
        let n = Double(p.count)
        guard let s = solve([[sxx, sxy, sx], [sxy, syy, sy], [sx, sy, n]], [-sxz, -syz, -sz]) else { return nil }
        let c = Vec(-s[0] / 2, -s[1] / 2)
        let r2 = c.x * c.x + c.y * c.y - s[2]
        guard r2 > 0 else { return nil }
        return Circle(center: m + c, radius: r2.squareRoot())
    }

    /// Ellipse fit: principal axes give the rotation, then `A u^2 + B v^2 + C u + D v = 1` by least squares.
    static func fitEllipse(_ p: [Vec]) -> Ellipse? {
        let axis = principalAxis(p)
        let phi = atan2(axis.direction.y, axis.direction.x)
        let uv = p.map { ($0 - axis.center).rotated(-phi) }
        var m = [[Double]](repeating: [Double](repeating: 0, count: 4), count: 4)
        var rhs = [Double](repeating: 0, count: 4)
        for q in uv {
            let row = [q.x * q.x, q.y * q.y, q.x, q.y]
            for i in 0..<4 {
                rhs[i] += row[i]
                for j in 0..<4 { m[i][j] += row[i] * row[j] }
            }
        }
        guard let s = solve(m, rhs), s[0] > 0, s[1] > 0 else { return nil }
        let (a2, b2, c2, d2) = (s[0], s[1], s[2], s[3])
        let g = 1 + c2 * c2 / (4 * a2) + d2 * d2 / (4 * b2)
        guard g > 0 else { return nil }
        var ra = (g / a2).squareRoot(), rb = (g / b2).squareRoot()
        let centerUV = Vec(-c2 / (2 * a2), -d2 / (2 * b2))
        var rotation = phi
        if ra < rb { swap(&ra, &rb); rotation += .pi / 2 }
        return Ellipse(center: axis.center + centerUV.rotated(phi), a: ra, b: rb, rotation: normalizedHalfTurn(rotation))
    }

    /// Approximate distance from `p` to the ellipse along the ray from its centre.
    static func ellipseDistance(_ p: Vec, _ e: Ellipse) -> Double {
        let q = (p - e.center).rotated(-e.rotation)
        let r = ((q.x / e.a) * (q.x / e.a) + (q.y / e.b) * (q.y / e.b)).squareRoot()
        guard r > 0 else { return min(e.a, e.b) }
        return q.length * abs(1 - 1 / r)
    }

    /// Corners from line fits of the sides between detected corners (sharp corners even when drawn rounded).
    static func fitPolygon(_ loop: [Vec], corners: [Int]) -> [Vec]? {
        let n = loop.count, k = corners.count
        var lines: [(Vec, Vec)] = []
        for j in 0..<k {
            let a = corners[j], b = corners[(j + 1) % k]
            let span = ((b - a) % n + n) % n
            let margin = span > 6 ? 2 : (span > 3 ? 1 : 0)
            var side: [Vec] = []
            var i = a + margin
            while i <= a + span - margin { side.append(loop[i % n]); i += 1 }
            guard side.count >= 2 else { return nil }
            let axis = principalAxis(side)
            lines.append((axis.center, axis.direction))
        }
        var out: [Vec] = []
        for j in 0..<k {
            let prev = lines[(j + k - 1) % k], cur = lines[j]
            guard let p = intersect(prev.0, prev.1, cur.0, cur.1) else { return nil }
            out.append(p)
        }
        // Corners must stay near the drawn ones (a wild intersection means a bad fit).
        let span = max(1e-9, pathLength(loop) / Double(k))
        for j in 0..<k where distance(out[j], loop[corners[j]]) > 0.5 * span { return nil }
        return out
    }

    /// A true rectangle from four fitted corners, or nil when the angles are not near 90 degrees.
    static func regularRectangle(_ q: [Vec], options: ShapeOptions, angleTolerance: Double? = nil) -> [Vec]? {
        let tolerance = (angleTolerance ?? options.rectangleAngleTolerance) * .pi / 180
        for i in 0..<4 {
            let a = q[(i + 3) % 4] - q[i], b = q[(i + 1) % 4] - q[i]
            guard a.length > 0, b.length > 0 else { return nil }
            let angle = acos(max(-1, min(1, a.dot(b) / (a.length * b.length))))
            if abs(angle - .pi / 2) > tolerance { return nil }
        }
        // Orientation: average of the side directions modulo 90 degrees.
        var sum = Vec(0, 0)
        for i in 0..<4 {
            let d = q[(i + 1) % 4] - q[i]
            let a = atan2(d.y, d.x)
            sum += Vec(cos(4 * a), sin(4 * a)) * d.length
        }
        var theta = atan2(sum.y, sum.x) / 4
        if let s = axisSnap(theta, degrees: options.axisSnapDegrees) { theta = s }
        let c = centroid(q)
        let local = q.map { ($0 - c).rotated(-theta) }
        let sx = local.map(\.x).sorted(), sy = local.map(\.y).sorted()
        let minX = (sx[0] + sx[1]) / 2, maxX = (sx[2] + sx[3]) / 2
        let minY = (sy[0] + sy[1]) / 2, maxY = (sy[2] + sy[3]) / 2
        guard maxX - minX > 0, maxY - minY > 0 else { return nil }
        // Keep each corner next to the drawn one it replaces.
        return local.map { p in
            Vec(p.x < (minX + maxX) / 2 ? minX : maxX, p.y < (minY + maxY) / 2 ? minY : maxY).rotated(theta) + c
        }
    }

    /// A triangle with no sliver angle.
    static func triangleIsSound(_ t: [Vec]) -> Bool {
        for i in 0..<3 {
            let a = t[(i + 2) % 3] - t[i], b = t[(i + 1) % 3] - t[i]
            guard a.length > 0, b.length > 0 else { return false }
            let angle = acos(max(-1, min(1, a.dot(b) / (a.length * b.length))))
            if angle < 15 * .pi / 180 { return false }
        }
        return true
    }

    // MARK: - Helpers

    static func rms(_ v: [Double]) -> Double {
        guard !v.isEmpty else { return 0 }
        return (v.map { $0 * $0 }.reduce(0, +) / Double(v.count)).squareRoot()
    }

    /// The nearest multiple of 90 degrees when `angle` is within `degrees` of it.
    static func axisSnap(_ angle: Double, degrees: Double) -> Double? {
        guard degrees > 0 else { return nil }
        let quarter = Double.pi / 2
        let nearest = (angle / quarter).rounded() * quarter
        return abs(angle - nearest) <= degrees * .pi / 180 ? nearest : nil
    }

    /// An axis angle in (-pi/2, pi/2].
    static func normalizedHalfTurn(_ a: Double) -> Double {
        var r = wrapAngle(a)
        if r > .pi / 2 { r -= .pi }
        if r <= -.pi / 2 { r += .pi }
        return r
    }
}
