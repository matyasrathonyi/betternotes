import CoreGraphics
import Foundation
import NibStroke

// The fountain and brush pens off the Metal surface (thumbnails, the lasso's drag image, PDF export).
// Their width varies along the stroke and the fountain's nib is an ellipse, so a centre line stroked at one
// width (the ball pen's vector form) loses both. The outline here is the area the nib sweeps along the fitted
// pieces (what the renderer and the CPU twin draw): the nib at closely spaced points of each piece, and the
// convex hull of each consecutive pair, all in one path filled with the non-zero rule, so a translucent stroke
// is blended once per pixel.
extension EngineInk {
    /// Fills `s`'s swept nib outline (`nibOutline`) in `color`.
    static func drawPressurePen(_ s: EngineStroke, color: CGColor, in ctx: CGContext) {
        let path = nibOutline(s.segments)
        guard !path.isEmpty else { return }
        ctx.saveGState()
        ctx.setFillColor(color)
        ctx.addPath(path)
        ctx.fillPath(using: .winding)
        ctx.restoreGState()
    }

    /// The area the nib sweeps along `segments`: per piece, the nib (an ellipse of semi-axis r along angle
    /// + pi/2 and ratio x r along the angle, a circle for ratio 1) at points no farther apart than half its
    /// minor semi-axis (at least 0.2 page points), and the counter-clockwise convex hull of each consecutive
    /// pair within the piece (never across a joint). Every hull winds the same way, so the non-zero fill is their
    /// union.
    public static func nibOutline(_ segments: [QuadSegment], sides: Int = 24) -> CGPath {
        let path = CGMutablePath()
        // The polygon's edges sit between the inscribed and the circumscribed one (mean radius error 0).
        let grow = (1 + 1 / cos(Double.pi / Double(sides))) / 2
        let unit = (0..<sides).map { i -> (Double, Double) in
            let a = 2 * Double.pi * Double(i) / Double(sides)
            return (cos(a) * grow, sin(a) * grow)
        }
        var previous: [CGPoint] = []
        var nib: [CGPoint] = []
        var pair: [CGPoint] = []
        for s in segments {
            // Each piece is its own chain of hulls with its own nib, as the renderer draws it; the pieces meet at
            // the joint (both nibs there) and the non-zero fill unions them. No hull bridges two pieces' nibs.
            previous.removeAll(keepingCapacity: true)
            let k = Double(s.nibRatio < 1 ? max(s.nibRatio, 0.01) : 1)
            let ang = Double(s.nibAngle)
            let ma = (x: -sin(ang), y: cos(ang)), mi = (x: cos(ang), y: sin(ang))
            let length = hypot(s.p1.x - s.p0.x, s.p1.y - s.p0.y) + hypot(s.p2.x - s.p1.x, s.p2.y - s.p1.y)
            let step = max(0.2, 0.5 * k * max(min(s.r0, s.r1, s.r2), 0.05))
            let n = max(1, min(4096, Int((length / step).rounded(.up))))
            for i in 0...n {
                let t = Double(i) / Double(n), w = 1 - t
                let c = s.point(at: t)
                let r = w * w * s.r0 + 2 * w * t * s.r1 + t * t * s.r2
                guard r > 0, r.isFinite else { continue }
                nib.removeAll(keepingCapacity: true)
                for (u, v) in unit {
                    nib.append(CGPoint(x: c.x + r * (u * ma.x + k * v * mi.x), y: c.y + r * (u * ma.y + k * v * mi.y)))
                }
                if previous.isEmpty {
                    addPolygon(convexHull(nib), to: path)
                } else {
                    pair.removeAll(keepingCapacity: true)
                    pair.append(contentsOf: previous)
                    pair.append(contentsOf: nib)
                    addPolygon(convexHull(pair), to: path)
                }
                swap(&previous, &nib)
            }
        }
        return path
    }

    private static func addPolygon(_ pts: [CGPoint], to path: CGMutablePath) {
        guard pts.count >= 3 else { return }
        path.addLines(between: pts)
        path.closeSubpath()
    }

    /// Andrew's monotone chain; counter-clockwise in a y-up frame (the same orientation for every hull).
    static func convexHull(_ input: [CGPoint]) -> [CGPoint] {
        let p = input.sorted { $0.x < $1.x || ($0.x == $1.x && $0.y < $1.y) }
        guard p.count >= 3 else { return p }
        func cross(_ o: CGPoint, _ a: CGPoint, _ b: CGPoint) -> Double {
            (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
        }
        var lower: [CGPoint] = [], upper: [CGPoint] = []
        for q in p {
            while lower.count >= 2, cross(lower[lower.count - 2], lower[lower.count - 1], q) <= 0 { lower.removeLast() }
            lower.append(q)
        }
        for q in p.reversed() {
            while upper.count >= 2, cross(upper[upper.count - 2], upper[upper.count - 1], q) <= 0 { upper.removeLast() }
            upper.append(q)
        }
        return Array(lower.dropLast() + upper.dropLast())
    }
}
