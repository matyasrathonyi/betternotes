import CoreGraphics
import Foundation
#if canImport(QuartzCore)
import QuartzCore
#endif

/// A tape strip's look: its outline with square ends, inset by a small corner radius, filled and then
/// stroked at twice that radius, so the ends are square with rounded corners. The live strip and the finished
/// strip both draw it (`TapeObjectView.style` in the app).
///
/// Spikes while drawing tape: the live strip's layer stroked
/// the outline with the layer's default miter join (limit 10). Where the strip turns tighter than its width the
/// outline has needle-sharp corners, and a miter join draws each one out to 10 times the edge's half width:
/// thin spikes all round a wide strip. The edge is stroked with round joins (`edgeJoin`). The outline is closed,
/// so the cap (`edgeCap`, round to match) has no effect on it; the strip's ends stay square.
public enum TapeLook {
    /// The corner radius of a strip `width` wide (1.5 pt on a 21 pt strip).
    public static func cornerRadius(width: CGFloat) -> CGFloat { min(width * 0.07, width / 4) }

    /// The joins and caps of the edge stroke.
    public static let edgeJoin: CGLineJoin = .round
    public static let edgeCap: CGLineCap = .round

    #if canImport(QuartzCore)
    /// The same join and cap for a CAShapeLayer (the live and finished strip's layer use these).
    public static var layerJoin: CAShapeLayerLineJoin {
        switch edgeJoin { case .round: .round; case .bevel: .bevel; default: .miter }
    }
    public static var layerCap: CAShapeLayerLineCap {
        switch edgeCap { case .round: .round; case .square: .square; default: .butt }
    }
    #endif

    /// The centre line as a path.
    public static func centreLine(_ points: [CGPoint]) -> CGPath {
        let p = CGMutablePath()
        for (k, q) in points.enumerated() {
            if k == 0 { p.move(to: q) } else { p.addLine(to: q) }
        }
        return p
    }

    /// The strip's outline inset by the corner radius (filled, then stroked at twice the radius); nil for fewer
    /// than two points.
    public static func body(along points: [CGPoint], width: CGFloat) -> CGPath? {
        guard points.count >= 2 else { return nil }
        let r = cornerRadius(width: width)
        return centreLine(points).copy(strokingWithWidth: max(width - 2 * r, 0.1), lineCap: .butt, lineJoin: .round,
                                       miterLimit: 10)
    }

    /// The edge as drawn: `body` stroked at twice the corner radius with `join`, `cap` and `miterLimit` (what a
    /// shape layer with those settings draws around its filled path).
    public static func drawnEdge(along points: [CGPoint], width: CGFloat, join: CGLineJoin = edgeJoin,
                                 cap: CGLineCap = edgeCap, miterLimit: CGFloat = 10) -> CGPath? {
        guard let body = body(along: points, width: width) else { return nil }
        return body.copy(strokingWithWidth: 2 * cornerRadius(width: width), lineCap: cap, lineJoin: join,
                         miterLimit: miterLimit)
    }

    /// How far the drawn edge reaches past the strip's half width from the centre line (page or layer points; 0 or
    /// less when it stays inside). Curves are sampled at eighths.
    public static func overshoot(_ edge: CGPath, centre: [CGPoint], width: CGFloat) -> CGFloat {
        guard centre.count >= 2 else { return 0 }
        var farthest: CGFloat = 0
        func note(_ p: CGPoint) { farthest = max(farthest, distance(p, to: centre)) }
        var current = CGPoint.zero
        edge.applyWithBlock { element in
            let e = element.pointee
            switch e.type {
            case .moveToPoint:
                current = e.points[0]; note(current)
            case .addLineToPoint:
                current = e.points[0]; note(current)
            case .addQuadCurveToPoint:
                let c = e.points[0], end = e.points[1]
                for k in 1...8 {
                    let t = CGFloat(k) / 8, u = 1 - t
                    note(CGPoint(x: u * u * current.x + 2 * u * t * c.x + t * t * end.x,
                                 y: u * u * current.y + 2 * u * t * c.y + t * t * end.y))
                }
                current = end
            case .addCurveToPoint:
                let c1 = e.points[0], c2 = e.points[1], end = e.points[2]
                for k in 1...8 {
                    let t = CGFloat(k) / 8, u = 1 - t
                    let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
                    note(CGPoint(x: a * current.x + b * c1.x + c * c2.x + d * end.x,
                                 y: a * current.y + b * c1.y + c * c2.y + d * end.y))
                }
                current = end
            case .closeSubpath:
                break
            @unknown default:
                break
            }
        }
        return farthest - width / 2
    }

    /// Distance from `p` to the polyline.
    static func distance(_ p: CGPoint, to line: [CGPoint]) -> CGFloat {
        var best = CGFloat.infinity
        for i in 1..<line.count {
            let a = line[i - 1], b = line[i]
            let dx = b.x - a.x, dy = b.y - a.y
            let len2 = dx * dx + dy * dy
            let t = len2 > 0 ? min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / len2, 0), 1) : 0
            best = min(best, hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy)))
        }
        return best
    }
}
