import Foundation
import CoreGraphics

/// Erasing engine strokes geometrically: the stroke
/// eraser removes any stroke the eraser touches, the Standard eraser the touched node-to-node segments
/// (`removeSegments`), and the Precision eraser cuts the swept area out of the stroke's mask (`mask`;
/// `cut`, which splits the centre line where the eraser covers its ink, is kept for callers and
/// tests). Everything is measured in page space: a stroke's transform is applied first.
public enum StrokeErasing {
    /// The eraser as a polyline of page points with a radius (the area a circle sweeps along it).
    public struct Eraser: Sendable {
        public var points: [CGPoint]
        public var radius: Double
        public init(points: [CGPoint], radius: Double) { self.points = points; self.radius = radius }

        public var bounds: CGRect {
            var r = CGRect.null
            for p in points { r = r.union(CGRect(x: p.x, y: p.y, width: 0, height: 0)) }
            return r.insetBy(dx: -radius, dy: -radius)
        }

        /// Distance from `p` to the eraser's centre line.
        public func distance(to p: CGPoint) -> Double {
            guard let first = points.first else { return .infinity }
            if points.count == 1 { return hypot(p.x - first.x, p.y - first.y) }
            var best = Double.infinity
            for i in 1..<points.count {
                best = min(best, segmentDistance(p, points[i - 1], points[i]))
            }
            return best
        }
    }

    /// The point of the line segment `a`-`b` closest to `p`.
    static func segmentClosest(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGPoint {
        let dx = b.x - a.x, dy = b.y - a.y
        let l2 = dx * dx + dy * dy
        guard l2 > 1e-24 else { return a }
        let t = min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / l2, 0), 1)
        return CGPoint(x: a.x + t * dx, y: a.y + t * dy)
    }

    static func segmentDistance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> Double {
        let dx = b.x - a.x, dy = b.y - a.y
        let l2 = dx * dx + dy * dy
        guard l2 > 1e-24 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / l2, 0), 1)
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    /// Signed distance from the line segment `a`-`b` to the ink of `seg` (negative when they overlap):
    /// the exact closest pair of a segment and a quadratic curve, minus the curve's radius there.
    ///
    /// The minimum over the square (s, t) in [0, 1]^2 is on an edge (an end of either curve: exact
    /// point distances) or inside, where the curve point projects into the segment and the distance to
    /// the segment's line h(t) (a quadratic) has h h' = 0: a crossing (distance 0) or the curve running
    /// parallel to the segment.
    static func signedDistance(segment a: CGPoint, _ b: CGPoint, to seg: QuadSegment) -> Double {
        let ux = Double(b.x - a.x), uy = Double(b.y - a.y)
        let l2 = ux * ux + uy * uy
        guard l2 > 1e-24 else { return seg.signedDistance(to: a) }
        var best = min(seg.signedDistance(to: a), seg.signedDistance(to: b))
        best = min(best, segmentDistance(seg.p0, a, b) - seg.r0)
        best = min(best, segmentDistance(seg.p2, a, b) - seg.r2)
        let l = l2.squareRoot()
        let nx = -uy / l, ny = ux / l
        // Q(t) - A = (p0 - A) + 2t (p1 - p0) + t^2 (p0 - 2 p1 + p2)
        let ex = Double(seg.p0.x - a.x), ey = Double(seg.p0.y - a.y)
        let qax = Double(seg.p1.x - seg.p0.x), qay = Double(seg.p1.y - seg.p0.y)
        let qbx = Double(seg.p0.x - 2 * seg.p1.x + seg.p2.x), qby = Double(seg.p0.y - 2 * seg.p1.y + seg.p2.y)
        let h0 = nx * ex + ny * ey, ha = nx * qax + ny * qay, hb = nx * qbx + ny * qby
        func check(_ t: Double, distance: Double) {
            guard t >= 0, t <= 1 else { return }
            let x = ex + t * (2 * qax + t * qbx), y = ey + t * (2 * qay + t * qby)
            let s = (x * ux + y * uy) / l2
            guard s >= 0, s <= 1 else { return }
            best = min(best, distance - seg.radius(at: t))
        }
        // h(t) = hb t^2 + 2 ha t + h0
        if hb != 0 {
            let tv = -ha / hb
            check(tv, distance: abs((hb * tv + 2 * ha) * tv + h0))
            let disc = ha * ha - hb * h0
            if disc >= 0 {
                let q = -(ha + (ha >= 0 ? 1 : -1) * disc.squareRoot())
                check(q / hb, distance: 0)
                if q != 0 { check(h0 / q, distance: 0) }
            }
        } else if ha != 0 {
            check(-h0 / (2 * ha), distance: 0)
        }
        return best
    }

    /// Whether the eraser touches the stroke's ink (its swept circles, not just the centre line); for the pencil also
    /// its graphite, which a tilted pencil lays well past the stroke's radius (`touchesGraphite`).
    public static func touches(_ stroke: EngineStroke, eraser: Eraser) -> Bool {
        let area = eraser.bounds
        guard !eraser.points.isEmpty, reachBounds(stroke).intersects(area) else { return false }
        if stroke.bounds.intersects(area), touchesInk(stroke, eraser: eraser) { return true }
        return stroke.tool == .pencil && touchesGraphite(stroke, eraser: eraser)
    }

    /// The box the eraser looks for `stroke` in, page points: its ink's box, for the pencil grown by its graphite's
    /// reach (`GraphiteModel.reach`: 22.8 pt past the last point at width 4 and 20 degrees).
    public static func reachBounds(_ stroke: EngineStroke) -> CGRect {
        guard stroke.tool == .pencil, !stroke.bounds.isNull else { return stroke.bounds }
        let g = GraphiteModel.standard.reach(width: GraphiteStamper(width: stroke.width).width) * stroke.transform.meanScale
        return stroke.bounds.insetBy(dx: -g, dy: -g)
    }

    /// A graphite stamp's ellipse as discs of its short semi-axis along its long axis, at most half that apart (their
    /// union holds the ellipse up to a sliver of b / 32).
    static func discs(_ s: GraphiteStamp) -> [(c: CGPoint, r: Double)] {
        let h = max(s.a - s.b, 0)
        let n = h > 0 ? Int((4 * h / max(s.b, 1e-3)).rounded(.up)) : 0
        let ux = cos(s.angle), uy = sin(s.angle)
        return (0...n).map { k in
            let u = n == 0 ? 0 : -h + 2 * h * Double(k) / Double(n)
            return (CGPoint(x: s.x + ux * u, y: s.y + uy * u), s.b)
        }
    }

    /// Whether the eraser reaches the pencil stroke's graphite (its stamps as laid, page space) where it shows.
    static func touchesGraphite(_ stroke: EngineStroke, eraser: Eraser) -> Bool {
        let area = eraser.bounds, r = eraser.radius, ep = eraser.points
        let m = stroke.pageMask
        for st in GraphiteEntry(stroke: stroke).stamps {
            let far = max(st.a, st.b) + r
            guard CGRect(x: st.x - far, y: st.y - far, width: 2 * far, height: 2 * far).intersects(area) else { continue }
            for d in discs(st) {
                for j in 0..<max(1, ep.count - 1) {
                    let a = ep[j], b = ep.count == 1 ? ep[0] : ep[j + 1]
                    if let m {
                        if lensVisible(d.c, d.r, a, b, radius: r, mask: m) { return true }
                    } else if segmentDistance(d.c, a, b) <= r + d.r {
                        return true
                    }
                }
            }
        }
        return false
    }

    /// Whether the eraser touches the ink of the stroke's centre line (circles of the points' radii).
    static func touchesInk(_ stroke: EngineStroke, eraser: Eraser) -> Bool {
        let area = eraser.bounds
        let r = eraser.radius
        let ep = eraser.points
        for seg in stroke.segments {
            let sb = seg.bounds.insetBy(dx: -r, dy: -r)
            guard sb.intersects(area) else { continue }
            for j in 0..<max(1, ep.count - 1) {
                let a = ep[j], b = ep.count == 1 ? ep[0] : ep[j + 1]
                let box = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
                guard sb.intersects(box) else { continue }
                if signedDistance(segment: a, b, to: seg) <= r {
                    // A masked stroke is touched only where its ink shows (not by its erased part).
                    guard let m = stroke.pageMask else { return true }
                    if touchesVisible(seg, a, b, radius: r, mask: m) { return true }
                }
            }
        }
        return false
    }

    /// Whether ink of `seg` that is visible through `mask` comes within `radius` of the eraser segment a b: the
    /// centre line sampled every quarter point (at least 8 samples). Each sample tests the largest disk inside both its
    /// ink circle and the eraser's circle at the closest point of a b (the lens they share), so ink beside a cut that
    /// the eraser does not reach does not count (testing the whole ink circle let an eraser inside a
    /// Precision hole touch a stroke from up to the ink's diameter away, 24 pt for a highlighter).
    static func touchesVisible(_ seg: QuadSegment, _ a: CGPoint, _ b: CGPoint, radius r: Double, mask: InkMask) -> Bool {
        let chord = hypot(Double(seg.p2.x - seg.p0.x), Double(seg.p2.y - seg.p0.y))
            + hypot(Double(seg.p1.x - seg.p0.x), Double(seg.p1.y - seg.p0.y))
        let n = max(8, Int((chord * 4).rounded(.up)))
        for k in 0...n {
            let t = Double(k) / Double(n)
            if lensVisible(seg.point(at: t), seg.radius(at: t), a, b, radius: r, mask: mask) { return true }
        }
        return false
    }

    /// Whether ink of radius `rr` around `c` that the eraser segment a b (radius `r`) covers shows through `mask`,
    /// tested on the largest disk inside both the ink's circle and the eraser's circle at the point of a b closest to
    /// `c` (the lens they share).
    static func lensVisible(_ c: CGPoint, _ rr: Double, _ a: CGPoint, _ b: CGPoint, radius r: Double, mask: InkMask) -> Bool {
        let q = segmentClosest(c, a, b)
        let d = hypot(Double(c.x - q.x), Double(c.y - q.y))
        guard d <= r + rr else { return false }
        let p: CGPoint, rho: Double
        if d + rr <= r {
            (p, rho) = (c, rr)          // the ink circle lies inside the eraser's
        } else if d + r <= rr {
            (p, rho) = (q, r)           // the eraser's circle lies inside the ink circle
        } else {
            let w = rr + r - d, u = (rr - w / 2) / d
            (p, rho) = (CGPoint(x: Double(c.x) + Double(q.x - c.x) * u, y: Double(c.y) + Double(q.y - c.y) * u), w / 2)
        }
        return mask.visible(p, radius: rho)
    }

    /// The pieces of `stroke` left after the partial eraser, nil when the eraser missed it (empty when
    /// it erased everything).
    ///
    /// A centre-line point is erased when its ink circle overlaps the eraser (its distance to the
    /// eraser's line is at most eraser radius plus stroke radius), so no ink of a kept piece lies inside
    /// the eraser's area: no slivers. The polyline between points is walked in sub-steps of a quarter of
    /// that sum, and each cut is placed by bisection, so the pieces end where the eraser's edge is,
    /// whatever the point spacing. The pieces' own fitted curves are then checked exactly against the
    /// eraser (less `sliverTolerance`); where a curve still dips in (sharp corners between sparse points,
    /// a grazing eraser) the cut is redone with a margin. Pieces shorter than the stroke's radius (they
    /// would show as a blob of round caps) are dropped. Pieces keep the stroke's tool, colour, width and
    /// transform; new end points are interpolated (position, time, radius, force, angles), in stroke space.
    public static func cut(_ stroke: EngineStroke, eraser: Eraser) -> [EngineStroke]? {
        guard !stroke.points.isEmpty, !eraser.points.isEmpty, stroke.bounds.intersects(eraser.bounds) else { return nil }
        // A dashed stroke: only its drawn ink counts; its pieces keep their dashes' places.
        if stroke.dash != nil, !touches(stroke, eraser: eraser) { return nil }
        let inner = Eraser(points: eraser.points, radius: eraser.radius - sliverTolerance)
        let reach = eraser.radius + maxRadius(stroke.points) * stroke.transform.meanScale
        var result: [EngineStroke]? = nil
        for f in [0, 1.0 / 32, 1.0 / 8, 1.0 / 4, 1.0 / 2, 1] {
            result = cut(stroke, eraser: eraser, margin: f * reach).map { QuadDash.keepPlaces(of: stroke, $0) }
            let left = result ?? [stroke]
            if !left.contains(where: { touches($0, eraser: inner) }) { return result }
        }
        return result
    }

    /// What an eraser gesture removes.
    public enum Mode: Sendable {
        /// Every stroke it touches (the Stroke Eraser).
        case stroke
        /// Every stored segment of a stroke it touches (the Standard Eraser, `removeSegments`).
        case segments
        /// Exactly the ink under it (the Precision Eraser): the swept area is cut out of the
        /// stroke's mask (`mask`; before it, `cut` split the centre line).
        case exact
    }

    /// The Standard Eraser: the stroke's centre line is split at its nodes (`nodes`), and every
    /// node-to-node segment whose ink the eraser touches goes, whole; the rest stays as pieces that end
    /// on nodes. Nodes are at least every `maxNodeSpacing` along the line. Nil when the eraser missed.
    ///
    /// A pencil piece starts on the first graphite stamp of `stroke` past its node (`GraphiteStamper.keepPlaces`), so
    /// its grain stays where it was; that is at most one stamp step past the node (about 0.1 pt on a thin upright
    /// stroke, up to 4.6 pt on the widest pencil laid flat).
    ///
    /// The intended behaviour: every piece left by the Standard Eraser ends exactly on a node
    /// of the stroke as stored before; a straight line and a line crossed by two others go whole; on curves
    /// the removed segments lie within 14.9 units of the eraser's line and the kept ones 21.7 or more. Nodes
    /// are about every second input sample on curves and merge on straight runs: `nodes` drops points
    /// within `nodeTolerance` of the chord between their neighbours (Douglas-Peucker).
    public static func removeSegments(_ stroke: EngineStroke, eraser: Eraser,
                                      tolerance: Double = nodeTolerance) -> [EngineStroke]? {
        let pts = stroke.points
        guard !pts.isEmpty, !eraser.points.isEmpty, stroke.bounds.intersects(eraser.bounds) else { return nil }
        // A dashed stroke: only its drawn ink counts (the curves below, not the points in its gaps).
        let dashed = stroke.dash != nil
        if dashed, !touches(stroke, eraser: eraser) { return nil }
        let tr = stroke.transform
        if pts.count == 1 { return touches(stroke, eraser: eraser) ? [] : nil }
        let page = pts.map { $0.point.applying(tr) }
        // `page` already has the transform applied, so the tolerance is in page units as it is (scaling it
        // again by `k` made Standard much coarser on scaled strokes).
        let node = nodes(page, tolerance: tolerance, maxSpacing: maxNodeSpacing)
        // Segment j runs from point node[j] to node[j + 1].
        var hit = [Bool](repeating: false, count: node.count - 1)
        var any = false
        // The ink is the fitted curves (`segments`, what the page shows), not the chords between points:
        // between sparse points a curve bows away from its chord, so a grazing eraser can touch the ink
        // and miss every chord. Each touched curve marks the node segments
        // under the parts of it the eraser covers, and always the one under its closest part.
        let ep = eraser.points
        let area = eraser.bounds
        func eraserDistance(_ q: CGPoint) -> Double {
            var d = Double.infinity
            for e in 0..<max(1, ep.count - 1) {
                d = min(d, segmentDistance(q, ep[e], ep.count == 1 ? ep[e] : ep[e + 1]))
            }
            return d
        }
        func mark(_ q: CGPoint) {
            // The chord nearest the curve point, then the node segment holding it.
            var best = Double.infinity, at = 0
            for i in 0..<(page.count - 1) {
                let d = segmentDistance(q, page[i], page[i + 1])
                if d < best { best = d; at = i }
            }
            markChord(at)
        }
        // The ink circles at the stored points (on the curves, within the fit's 0.1 pt): a touched point
        // takes the node segments on both sides, so no kept piece ends in the eraser.
        func markChord(_ i: Int) {
            guard i >= 0, i < page.count - 1 else { return }
            var lo = 0, hi = node.count - 1
            while hi - lo > 1 {
                let m = (lo + hi) / 2
                if node[m] <= i { lo = m } else { hi = m }
            }
            hit[lo] = true; any = true
        }
        let k = tr.meanScale
        for i in page.indices where !dashed && area.insetBy(dx: -pts[i].r * k, dy: -pts[i].r * k).contains(page[i]) {
            if eraserDistance(page[i]) <= eraser.radius + pts[i].r * k {
                markChord(i - 1); markChord(i)
            }
        }
        for seg in stroke.segments {
            guard seg.bounds.insetBy(dx: -eraser.radius, dy: -eraser.radius).intersects(area) else { continue }
            var touched = false
            for e in 0..<max(1, ep.count - 1) where signedDistance(segment: ep[e], ep.count == 1 ? ep[e] : ep[e + 1], to: seg) <= eraser.radius {
                touched = true
                break
            }
            guard touched else { continue }
            // Samples about every half point along the curve (pieces are at most `QuadFitter.maxLength`).
            let n = max(4, Int((hypot(seg.p2.x - seg.p0.x, seg.p2.y - seg.p0.y) * 2).rounded(.up)))
            var closest = (gap: Double.infinity, point: seg.p0)
            for i in 0...n {
                let t = Double(i) / Double(n)
                let q = seg.point(at: t)
                let gap = eraserDistance(q) - eraser.radius - seg.radius(at: t)
                if gap <= 0 { mark(q) }
                if gap < closest.gap { closest = (gap, q) }
            }
            mark(closest.point)
        }
        guard any else { return nil }
        var pieces: [EngineStroke] = []
        var j = 0
        while j < hit.count {
            guard !hit[j] else { j += 1; continue }
            let start = node[j]
            while j < hit.count, !hit[j] { j += 1 }
            var piece = stroke
            piece.points = Array(pts[start...node[j]])
            pieces.append(piece)
        }
        // Dashes and graphite stamps keep their places along the line (the pieces would start their pattern again). Both
        // put a new first point between two of the stroke's: the pieces go onto the ink file's grid (InkGrid), so they
        // draw now as they will once read back (a piece made only of the stroke's own points is on it already).
        if dashed { return QuadDash.keepPlaces(of: stroke, pieces).map(InkGrid.snapped) }
        return stroke.tool == .pencil ? GraphiteStamper.keepPlaces(of: stroke, pieces).map(InkGrid.snapped) : pieces
    }

    /// How far (page points) a point may lie off the chord of its neighbours and still not be a node.
    public static let nodeTolerance = 0.05

    /// Longest run (page points along the centre line) between two nodes (finger lines): the
    /// smallest Standard eraser takes about 30 pt off the end of a straight line and about 60 pt out of its
    /// middle (where Precision leaves 26 pt), so straight runs keep nodes about 30 pt apart; with merging
    /// alone a straight line was one segment and went whole.
    public static let maxNodeSpacing = 30.0

    /// Indices of the points kept as nodes (first and last always), ascending: Douglas-Peucker on the
    /// centre line with `tolerance`.
    public static func nodes(_ p: [CGPoint], tolerance: Double, maxSpacing: Double) -> [Int] {
        let kept = nodes(p, tolerance: tolerance)
        guard maxSpacing > 0, kept.count >= 2 else { return kept }
        var out = [kept[0]]
        for (a, b) in zip(kept, kept.dropFirst()) {
            var run = 0.0
            for i in (a + 1)..<(b + 1) {
                run += hypot(p[i].x - p[i - 1].x, p[i].y - p[i - 1].y)
                if run >= maxSpacing, i < b { out.append(i); run = 0 }
            }
            out.append(b)
        }
        return out
    }

    public static func nodes(_ p: [CGPoint], tolerance: Double) -> [Int] {
        guard p.count > 2 else { return Array(0..<p.count) }
        var keep = [Bool](repeating: false, count: p.count)
        keep[0] = true; keep[p.count - 1] = true
        var stack = [(0, p.count - 1)]
        while let (a, b) = stack.popLast() {
            guard b > a + 1 else { continue }
            var worst = -1.0, at = a
            for i in (a + 1)..<b {
                let d = segmentDistance(p[i], p[a], p[b])
                if d > worst { worst = d; at = i }
            }
            if worst > tolerance {
                keep[at] = true
                stack.append((a, at)); stack.append((at, b))
            }
        }
        return keep.indices.filter { keep[$0] }
    }

    /// Distance between the segments `a`-`b` and `c`-`d`.
    static func segmentSegmentDistance(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> Double {
        func cross(_ o: CGPoint, _ p: CGPoint, _ q: CGPoint) -> Double { (p.x - o.x) * (q.y - o.y) - (p.y - o.y) * (q.x - o.x) }
        let d1 = cross(c, d, a), d2 = cross(c, d, b), d3 = cross(a, b, c), d4 = cross(a, b, d)
        if ((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0)) && ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0)) { return 0 }
        return min(segmentDistance(a, c, d), segmentDistance(b, c, d), segmentDistance(c, a, b), segmentDistance(d, a, b))
    }

    /// How far (page points) a piece's ink may reach into the eraser's area: rounding, not slivers.
    public static let sliverTolerance = 0.01

    static func cut(_ stroke: EngineStroke, eraser: Eraser, margin: Double) -> [EngineStroke]? {
        let pts = stroke.points
        let tr = stroke.transform
        let k = tr.meanScale
        let reach = eraser.bounds.insetBy(dx: -margin, dy: -margin)
        func hit(_ p: StrokePoint) -> Bool {
            eraser.distance(to: p.point.applying(tr)) <= eraser.radius + p.r * k + margin
        }
        if pts.count == 1 { return hit(pts[0]) ? [] : nil }

        var pieces: [[StrokePoint]] = []
        var run: [StrokePoint] = []
        var removed = false
        var inside = hit(pts[0])
        if inside { removed = true } else { run.append(pts[0]) }
        func append(_ p: StrokePoint) {
            if let l = run.last, abs(l.x - p.x) < 1e-9, abs(l.y - p.y) < 1e-9 { return }
            run.append(p)
        }

        for i in 1..<pts.count {
            let a = pts[i - 1], b = pts[i]
            let pa = a.point.applying(tr), pb = b.point.applying(tr)
            let grow = eraser.radius + max(a.r, b.r) * k + margin
            let box = CGRect(x: min(pa.x, pb.x), y: min(pa.y, pb.y), width: abs(pb.x - pa.x), height: abs(pb.y - pa.y))
                .insetBy(dx: -grow, dy: -grow)
            if !inside, !box.intersects(reach) {
                append(b)
                continue
            }
            let step = max(1e-3, (eraser.radius + min(a.r, b.r) * k + margin) / 4)
            let n = max(1, Int((hypot(pb.x - pa.x, pb.y - pa.y) / step).rounded(.up)))
            var prevF = 0.0
            for j in 1...n {
                let f = Double(j) / Double(n)
                let h = hit(j == n ? b : lerp(a, b, f))
                if h != inside {
                    var lo = prevF, hi = f
                    for _ in 0..<40 {
                        let m = 0.5 * (lo + hi)
                        if hit(lerp(a, b, m)) == inside { lo = m } else { hi = m }
                    }
                    if inside {
                        // Leaving the eraser: a new piece starts on the kept side.
                        run = []
                        append(hi >= 1 ? b : lerp(a, b, hi))
                    } else {
                        // Entering the eraser: the piece ends on the kept side.
                        append(lo <= 0 ? a : lerp(a, b, lo))
                        pieces.append(run)
                        run = []
                        removed = true
                    }
                    inside = h
                }
                prevF = f
            }
            if !inside { append(b) }
        }
        if !inside, !run.isEmpty { pieces.append(run) }
        guard removed else { return nil }

        let minLength = maxRadius(pts) * k
        return pieces.compactMap { run in
            guard run.count >= 2 else { return nil }
            var length = 0.0
            for i in 1..<run.count {
                let p = run[i - 1].point.applying(tr), q = run[i].point.applying(tr)
                length += hypot(q.x - p.x, q.y - p.y)
            }
            guard length >= minLength else { return nil }
            var piece = stroke
            piece.points = run
            return piece
        }
    }

    static func maxRadius(_ pts: [StrokePoint]) -> Double {
        var m = 0.0
        for p in pts { m = max(m, p.r) }
        return m
    }

    static func lerp(_ a: StrokePoint, _ b: StrokePoint, _ f: Double) -> StrokePoint {
        StrokePoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f, t: a.t + (b.t - a.t) * f,
                    r: a.r + (b.r - a.r) * f, force: a.force + (b.force - a.force) * f,
                    altitude: a.altitude + (b.altitude - a.altitude) * f,
                    azimuth: a.azimuth + (b.azimuth - a.azimuth) * f)
    }
}

// MARK: - Spatial prefilter

/// A uniform grid of stroke bounds: a query visits only the cells a
/// rect covers, so the eraser's hit test on a dense page costs the strokes near it, not the page.
/// Strokes are stored by key (any Int64 the owner picks). A stroke whose bounds span more than
/// `maxCells` cells (a page-wide line, a stroke moved far off the page) is kept in a short list that
/// every query returns instead.
public struct StrokeGrid: Sendable {
    public let cellSize: Double
    private var cells: [Int64: [Int64]] = [:]
    private var wide: [Int64] = []
    static let maxCells = 64
    /// Cell coordinates are clamped to this, so absurd bounds cannot overflow the packed cell key.
    static let limit = 1 << 30

    public init(cellSize: Double = 64) { self.cellSize = max(cellSize, 1e-3) }

    private struct Span { var x0, y0, x1, y1: Int; var count: Int { (x1 - x0 + 1) * (y1 - y0 + 1) } }

    private func span(_ r: CGRect) -> Span? {
        guard !r.isNull, r.minX.isFinite, r.minY.isFinite, r.maxX.isFinite, r.maxY.isFinite else { return nil }
        func c(_ v: Double) -> Int { Int(min(max((v / cellSize).rounded(.down), -Double(Self.limit)), Double(Self.limit))) }
        return Span(x0: c(r.minX), y0: c(r.minY), x1: c(r.maxX), y1: c(r.maxY))
    }

    @inline(__always) private static func cell(_ x: Int, _ y: Int) -> Int64 {
        Int64(x) << 32 | Int64(UInt32(bitPattern: Int32(y)))
    }

    public mutating func insert(_ key: Int64, bounds: CGRect) {
        guard let s = span(bounds) else { return }
        if s.count > Self.maxCells { wide.append(key); return }
        for y in s.y0...s.y1 {
            for x in s.x0...s.x1 { cells[Self.cell(x, y), default: []].append(key) }
        }
    }

    /// `bounds` must be the ones the key was inserted with.
    public mutating func remove(_ key: Int64, bounds: CGRect) {
        guard let s = span(bounds) else { return }
        if s.count > Self.maxCells {
            if let i = wide.firstIndex(of: key) { wide.remove(at: i) }
            return
        }
        for y in s.y0...s.y1 {
            for x in s.x0...s.x1 {
                let c = Self.cell(x, y)
                guard let i = cells[c]?.firstIndex(of: key) else { continue }
                cells[c]?.remove(at: i)
                if cells[c]?.isEmpty == true { cells[c] = nil }
            }
        }
    }

    /// Keys of the strokes whose bounds may meet `rect`, ascending, each once, written into `out`
    /// (reused between calls).
    public func query(_ rect: CGRect, into out: inout [Int64]) {
        out.removeAll(keepingCapacity: true)
        out.append(contentsOf: wide)
        if let s = span(rect) {
            if s.count <= cells.count {
                for y in s.y0...s.y1 {
                    for x in s.x0...s.x1 { if let list = cells[Self.cell(x, y)] { out.append(contentsOf: list) } }
                }
            } else {
                for (c, list) in cells {
                    let x = Int(c >> 32), y = Int(Int32(truncatingIfNeeded: c))
                    if x >= s.x0, x <= s.x1, y >= s.y0, y <= s.y1 { out.append(contentsOf: list) }
                }
            }
        }
        guard out.count > 1 else { return }
        out.sort()
        var w = 1
        for i in 1..<out.count where out[i] != out[w - 1] {
            out[w] = out[i]
            w += 1
        }
        out.removeLast(out.count - w)
    }
}

extension StrokeErasing {
    /// One eraser gesture over a page's engine strokes. Made once
    /// when the eraser goes down (a grid of the strokes' cached bounds); each eraser move then tests
    /// only the strokes in the grid cells the move covers, exactly, and updates the grid for what it
    /// changed. No work per move grows with the page except moving array elements after a change.
    ///
    /// Strokes keep their order: each has a key, ascending with its position, and a cut stroke's
    /// pieces take keys between its own and the next stroke's (renumbered when that gap runs out).
    public struct Session: Sendable {
        /// The page's engine strokes now, back to front.
        public private(set) var strokes: [EngineStroke]
        private var keys: [Int64]
        private var grid: StrokeGrid
        private var found: [Int64] = []
        static let spacing: Int64 = 1 << 32

        public init(_ strokes: [EngineStroke], cellSize: Double = 64) {
            self.strokes = strokes
            keys = []
            grid = StrokeGrid(cellSize: cellSize)
            renumber()
        }

        /// One stroke at `index` (in `strokes` before the change) replaced by `pieces` (none: removed).
        public struct Splice: Sendable, Equatable {
            public var index: Int
            public var pieces: [EngineStroke]
        }

        /// What one eraser move changed: splices ascending by index (apply them from the last to the
        /// first to a parallel array), and the page rect whose ink changed (the union of the changed
        /// strokes' bounds; pieces lie inside it).
        public struct Change: Sendable {
            public var splices: [Splice]
            public var dirty: CGRect
        }

        /// Erases along `eraser`: whole strokes it touches (`wholeStrokes`), or the parts of strokes
        /// under it (`cut`). Strokes `erases` refuses (the eraser filter, and Erase Shapes and
        /// Highlighter) are left alone. Returns nil when nothing changed.
        public mutating func erase(_ eraser: Eraser, wholeStrokes: Bool,
                                   erases: (EngineStroke) -> Bool = { _ in true }) -> Change? {
            erase(eraser, mode: wholeStrokes ? .stroke : .exact, erases: erases)
        }

        /// Erases along `eraser` in `mode` (see `Mode`). Strokes `erases` refuses (the eraser filter,
        /// and Erase Shapes and Highlighter) are left alone. Returns nil when nothing changed.
        public mutating func erase(_ eraser: Eraser, mode: Mode,
                                   erases: (EngineStroke) -> Bool = { _ in true }) -> Change? {
            guard !eraser.points.isEmpty, !strokes.isEmpty else { return nil }
            let area = eraser.bounds
            grid.query(area, into: &found)
            var splices: [Splice] = []
            var dirty = CGRect.null
            for key in found {
                guard let i = index(of: key) else { continue }
                let s = strokes[i]
                guard erases(s), StrokeErasing.reachBounds(s).intersects(area) else { continue }
                switch mode {
                case .stroke:
                    guard StrokeErasing.touches(s, eraser: eraser) else { continue }
                    splices.append(Splice(index: i, pieces: []))
                case .segments:
                    guard let pieces = StrokeErasing.removeSegments(s, eraser: eraser) else { continue }
                    splices.append(Splice(index: i, pieces: pieces))
                case .exact:
                    // The swept area leaves the stroke's mask (`mask`), not its centre line.
                    guard let pieces = StrokeErasing.mask(s, eraser: eraser) else { continue }
                    splices.append(Splice(index: i, pieces: pieces))
                }
                dirty = dirty.union(StrokeErasing.reachBounds(s))
            }
            guard !splices.isEmpty else { return nil }
            for sp in splices.reversed() { apply(sp) }
            return Change(splices: splices, dirty: dirty)
        }

        private func index(of key: Int64) -> Int? {
            var lo = 0, hi = keys.count
            while lo < hi {
                let m = (lo + hi) / 2
                if keys[m] < key { lo = m + 1 } else { hi = m }
            }
            return lo < keys.count && keys[lo] == key ? lo : nil
        }

        private mutating func apply(_ sp: Splice) {
            let i = sp.index, n = sp.pieces.count
            func gap() -> (Int64, Int64) { (keys[i], i + 1 < keys.count ? keys[i + 1] : keys[i] + Self.spacing) }
            var (lower, upper) = gap()
            if n > 0, (upper - lower) / Int64(n) < 1 {
                renumber()
                (lower, upper) = gap()
            }
            grid.remove(keys[i], bounds: StrokeErasing.reachBounds(strokes[i]))
            let step = n > 0 ? (upper - lower) / Int64(n) : 0
            var newKeys: [Int64] = []
            newKeys.reserveCapacity(n)
            for (j, p) in sp.pieces.enumerated() {
                let k = lower + Int64(j) * step
                newKeys.append(k)
                grid.insert(k, bounds: StrokeErasing.reachBounds(p))
            }
            strokes.replaceSubrange(i...i, with: sp.pieces)
            keys.replaceSubrange(i...i, with: newKeys)
        }

        private mutating func renumber() {
            keys = (0..<strokes.count).map { Int64($0) * Self.spacing }
            grid = StrokeGrid(cellSize: grid.cellSize)
            for (k, s) in zip(keys, strokes) { grid.insert(k, bounds: StrokeErasing.reachBounds(s)) }
        }
    }
}
