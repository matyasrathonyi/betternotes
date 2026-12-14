import CoreGraphics
import Foundation
import NibStroke

/// The stroke helpers of the editor's ink path (pen gestures, the lasso's rules, snapped shapes, ink fills) for Nib's
/// own strokes (`EngineStroke`). Each gives what its `PKStroke` counterpart gave for the same
/// stroke stored as a tagged PencilKit stroke (FORMAT.md section 14), without building one: the control points of the
/// tagged form are the stroke's page points (`EngineStroke.pagePoints`), its point size is the radius plus 2
/// (`EngineInk.pencilKitSize`), its transform the identity.
extension StrokeSampling {
    /// Samples about every `spacing` page points along the visible part of `stroke`, in page space: the curve through
    /// its page points (the uniform B-spline PencilKit draws through a tagged stroke's control points, as
    /// `lassoSamples` takes it). A masked stroke is sampled only where its mask shows ink; one that shows ink nowhere
    /// on its centre line is represented by its bounds' centre, so it can always be selected.
    public static func samples(of stroke: EngineStroke, spacing: CGFloat = 3) -> [CGPoint] {
        let pts = stroke.pagePoints
        guard !pts.isEmpty else { return [] }
        let line = curve(pts.map { CGPoint(x: $0.x, y: $0.y) }, spacing: max(spacing, 0.01))
        guard let mask = stroke.pageMask else { return line }
        let shown = line.filter { mask.contains($0) }
        if shown.isEmpty, !stroke.bounds.isNull, !stroke.bounds.isEmpty {
            return [CGPoint(x: stroke.bounds.midX, y: stroke.bounds.midY)]
        }
        return shown
    }

    /// The lasso's samples of `stroke`: the same curve as `samples(of:)`.
    public static func lassoSamples(of stroke: EngineStroke, spacing: CGFloat = 3) -> [CGPoint] {
        samples(of: stroke, spacing: spacing)
    }

    /// Half the stroke's ink width in page points (the lasso's ink-edge rule): its median radius, scaled by its
    /// transform.
    public static func inkRadius(of stroke: EngineStroke) -> Double {
        let r = stroke.points.map(\.r).sorted()
        guard !r.isEmpty else { return 0 }
        let scale = stroke.transform.meanScale
        return r[r.count / 2] * (scale > 0 ? scale : 1)
    }

    /// The largest point size of the tagged form (page radius plus 2, `EngineInk.pencilKitSize`; the tagged form has its
    /// transform baked in) in page points: what the pen gestures' reach and the ink fill rules measured on PencilKit's
    /// point sizes.
    public static func pointSize(of stroke: EngineStroke) -> Double {
        stroke.pagePoints.reduce(0) { max($0, $1.r) } + 2
    }

    /// Points every `spacing` along the uniform B-spline through `raw` (knots at (p[i-1] + 4 p[i] + p[i+1]) / 6, the
    /// ends clamped), joined by straight lines.
    static func curve(_ raw: [CGPoint], spacing: CGFloat) -> [CGPoint] {
        let n = raw.count
        guard n > 1 else { return raw }
        var knots: [CGPoint] = []
        knots.reserveCapacity(n)
        for i in 0..<n {
            let a = raw[max(0, i - 1)], b = raw[i], c = raw[min(n - 1, i + 1)]
            knots.append((i == 0 || i == n - 1) ? b : CGPoint(x: (a.x + 4 * b.x + c.x) / 6, y: (a.y + 4 * b.y + c.y) / 6))
        }
        var out: [CGPoint] = []
        out.reserveCapacity(n * 2)
        var last = knots[0]
        out.append(last)
        var carried: CGFloat = 0
        for i in 1..<n {
            let p = knots[i]
            let dx = p.x - last.x, dy = p.y - last.y
            let d = hypot(dx, dy)
            if d > 0 {
                var at = spacing - carried
                while at <= d {
                    out.append(CGPoint(x: last.x + dx * at / d, y: last.y + dy * at / d))
                    at += spacing
                }
                carried = d - (at - spacing)
            }
            last = p
        }
        if out.last != last { out.append(last) }
        return out
    }
}

extension EngineInk {
    /// A clean stroke along `points` (page space; a snapped shape's outline, a straightened line) that looks like
    /// `template`, the engine form of `ReplacementStroke.stroke(along:like:)`: the template's tool, colour, dash and
    /// shape flag; at every point the template's median radius (scaled by its transform), force, altitude and azimuth;
    /// time 1/240 s per point; a round nib, the identity transform and no mask. Values on the ink file's grid.
    public static func replacement(along points: [CGPoint], like template: EngineStroke) -> EngineStroke {
        let src = template.pagePoints
        func median(_ v: [Double], _ fallback: Double) -> Double {
            guard !v.isEmpty else { return fallback }
            return v.sorted()[v.count / 2]
        }
        let r = median(src.map(\.r), 0.5)
        let force = median(src.map(\.force), 1)
        let altitude = median(src.map(\.altitude), .pi / 2)
        let azimuth = median(src.map(\.azimuth), 0)
        let keep = InkGrid.pose(for: template.tool, nibRatio: 1)
        let pts = points.enumerated().map { i, p in
            InkGrid.snapped(StrokePoint(x: Double(p.x), y: Double(p.y), t: Double(i) / 240, r: r, force: force,
                                        altitude: altitude, azimuth: azimuth), keep: keep)
        }
        let radius = pts.first?.r ?? r
        return EngineStroke(tool: template.tool, color: InkGrid.snapped(template.color), width: 2 * radius / BallPen.widthFactor,
                            points: pts, dash: storedDash(template), shape: template.shape)
    }

    /// `stroke` marked as a snapped ink shape's stroke (the shape flag, FORMAT.md section 14).
    public static func markedShape(_ stroke: EngineStroke) -> EngineStroke {
        var s = stroke
        s.shape = true
        return s
    }
}
