import CoreGraphics
import Foundation

/// The Precision eraser cuts the ink exactly where its circle went, with a sharp edge. Instead of cutting the
/// centre line into pieces, which takes the stroke's whole width wherever the eraser touches it and leaves round
/// caps, the swept area is cut out of the stroke's mask (FORMAT.md section 14): every point stays stored and the
/// renderers show the ink only inside the mask, with the ink edge's ramp, so a graze takes only the grazed edge.
extension StrokeErasing {
    /// Largest distance from the true circle to the polygon that stands for it, page points. PencilKit stores the mask
    /// on its 0.01 pt grid and flattens curves itself (about 0.15 pt off for a circle as 4 cubics, measured),
    /// so the sweep is written as lines this close to the circle. The polygon lies around the circle (its edges touch
    /// it), so no ink the circle covered stays visible.
    public static let sweepTolerance = 0.02

    /// Sides of the polygon around a circle of radius `r` whose corners are within `sweepTolerance` of it (at least 16).
    static func circleSides(_ r: Double) -> Int {
        guard r > 0 else { return 16 }
        return max(16, Int((Double.pi / acos(r / (r + sweepTolerance))).rounded(.up)))
    }

    /// The eraser's swept area in page space as line polygons that all turn the same way, so their non-zero fill is
    /// their union: a polygon around the circle at each point and a rectangle of the circle's width along each step
    /// (the union holds the whole swept area and reaches at most `sweepTolerance` past it).
    public static func sweep(_ e: Eraser) -> CGPath {
        let path = CGMutablePath()
        let r = e.radius
        guard r > 0, !e.points.isEmpty else { return path }
        func add(_ pts: [CGPoint]) {
            var area = 0.0
            for i in pts.indices {
                let a = pts[i], b = pts[(i + 1) % pts.count]
                area += Double(a.x * b.y - b.x * a.y)
            }
            path.addLines(between: area < 0 ? pts.reversed() : pts)
            path.closeSubpath()
        }
        let n = circleSides(r)
        let corner = r / cos(Double.pi / Double(n))
        var last: CGPoint?
        for c in e.points {
            if let l = last, hypot(Double(c.x - l.x), Double(c.y - l.y)) < 1e-9 { continue }
            add((0..<n).map { k in
                let a = Double(k) * 2 * Double.pi / Double(n)
                return CGPoint(x: Double(c.x) + corner * cos(a), y: Double(c.y) + corner * sin(a))
            })
            if let l = last {
                let dx = Double(c.x - l.x), dy = Double(c.y - l.y), len = hypot(dx, dy)
                let nx = -dy / len * r, ny = dx / len * r
                add([CGPoint(x: Double(l.x) + nx, y: Double(l.y) + ny), CGPoint(x: Double(c.x) + nx, y: Double(c.y) + ny),
                     CGPoint(x: Double(c.x) - nx, y: Double(c.y) - ny), CGPoint(x: Double(l.x) - nx, y: Double(l.y) - ny)])
            }
            last = c
        }
        return path
    }

    /// The whole stroke as a region in stroke space: its points' box grown well past its ink (pens reach their radius),
    /// and for the pencil also every graphite stamp as laid with room to spare (a tilted pencil lays graphite far past
    /// its radius), so nothing that shows today falls outside it.
    static func wholeRegion(_ stroke: EngineStroke) -> CGPath? {
        var box = CGRect.null
        for p in stroke.points { box = box.union(CGRect(x: p.x, y: p.y, width: 0, height: 0)) }
        guard !box.isNull else { return nil }
        let room = 4 * maxRadius(stroke.points) + 8
        box = box.insetBy(dx: -room, dy: -room)
        if stroke.tool == .pencil {
            for st in graphiteStamps(stroke) {
                let far = max(st.a, st.b) + 8
                box = box.union(CGRect(x: st.x - far, y: st.y - far, width: 2 * far, height: 2 * far))
            }
        }
        return CGPath(rect: box, transform: nil)
    }

    /// The pencil's graphite stamps in stroke space, as the renderers lay them (page width 612, `InkSurfaceInk`).
    static func graphiteStamps(_ stroke: EngineStroke) -> [GraphiteStamp] {
        GraphiteStamper.stamps(for: stroke.points, width: stroke.width)
    }

    /// Precision erasing with masks: `stroke` with the eraser's swept area cut out of its mask; nil when the eraser
    /// touched none of its visible ink, empty when none of it shows afterwards.
    public static func mask(_ stroke: EngineStroke, eraser: Eraser) -> [EngineStroke]? {
        guard !stroke.points.isEmpty, !eraser.points.isEmpty, touches(stroke, eraser: eraser) else { return nil }
        let t = stroke.transform
        guard abs(Double(t.a * t.d - t.b * t.c)) > 1e-12 else { return nil }
        var toStroke = t.inverted()
        guard let local = sweep(eraser).copy(using: &toStroke), let base = stroke.mask?.path ?? wholeRegion(stroke) else { return nil }
        // A pass over ink it already hid can still come within reach of ink circles beside the cut (`touches` samples
        // the centre line) while it removes nothing of the region: no change, so no rewrite and no undo step.
        guard area(InkMask(path: base.intersection(local, using: .winding))) >= minimumChange else { return nil }
        // On the ink file's 0.01 pt grid (InkGrid), as the file stores it: the mask drawn now is the one read back.
        let left = InkGrid.snapped(base.subtracting(local, using: .winding))
        guard !left.isEmpty, !left.boundingBoxOfPath.isEmpty else { return [] }
        var out = stroke
        let kept = InkMaskPath(left)
        // A region PencilKit would drop or grid away (a fully erased stroke is deleted; an empty mask would
        // read back as no mask, the whole stroke shown again).
        let box = kept.region.bounds
        guard box.width >= minimumExtent, box.height >= minimumExtent, area(kept.region) >= minimumArea else { return [] }
        out.mask = kept
        return shows(out) ? [out] : []
    }

    /// A visible region thinner than this (page points) or smaller than `minimumArea` (square points) counts as empty.
    static let minimumExtent: CGFloat = 0.05
    static let minimumArea = 0.25
    /// Less of the region than this (square points) under the eraser is no erase at all.
    static let minimumChange = 0.001

    /// The region's area (non-zero fill of edges oriented as CGPath's boolean operations leave them: holes run the
    /// other way, so the signed sum is the area).
    static func area(_ m: InkMask) -> Double {
        abs(m.edges.reduce(0.0) { $0 + Double($1.a.x * $1.b.y - $1.b.x * $1.a.y) }) / 2
    }

    /// Whether any of the stroke's ink shows through its mask: a centre-line sample (every quarter point) whose ink
    /// circle meets the visible region, or for the pencil a graphite stamp that does (stroke space: a
    /// tilted dab erased along its centre still shows graphite beside it).
    static func shows(_ s: EngineStroke) -> Bool {
        guard let m = s.pageMask else { return true }
        if s.tool == .pencil, let local = s.mask?.region {
            for st in graphiteStamps(s) {
                for d in discs(st) where local.visible(d.c, radius: d.r) { return true }
            }
            // Then its centre line too: where graphite cannot be drawn, a pencil draws as pen pieces.
        }
        for seg in s.segments {
            let chord = hypot(Double(seg.p2.x - seg.p0.x), Double(seg.p2.y - seg.p0.y))
                + hypot(Double(seg.p1.x - seg.p0.x), Double(seg.p1.y - seg.p0.y))
            let n = max(2, Int((chord * 4).rounded(.up)))
            for k in 0...n {
                let u = Double(k) / Double(n)
                if m.visible(seg.point(at: u), radius: seg.radius(at: u)) { return true }
            }
        }
        return false
    }
}
