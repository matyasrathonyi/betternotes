import CoreGraphics
import Foundation
import NibStroke

/// The lasso, the selection and its image on Nib's own strokes: what `StrokeSampling`
/// and `PKDrawing.image` gave the objects controller for tagged `PKStroke`s, read straight from `EngineStroke`. Pure
/// value code: no PencilKit, no UIKit, any thread.
public enum SelectionInk {
    /// A stroke's box for the lasso and the selection: its ink's box (radius included), clipped to its mask's box when
    /// it has one (a partly erased stroke's selection hugs what still shows). Falls back
    /// to the ink's box when the two do not meet.
    public static func visibleBounds(_ s: EngineStroke) -> CGRect {
        let r = s.bounds
        guard let m = s.pageMask else { return r }
        let v = r.intersection(m.bounds)
        return v.isNull || v.isEmpty ? r : v
    }

    /// Half the stroke's ink width in page points (the lasso's ink-edge rule): the median radius of its page-space
    /// points (a moved or resized stroke's radius is scaled with it).
    public static func inkRadius(of s: EngineStroke) -> Double {
        let pts = s.pagePoints
        guard !pts.isEmpty else { return 0 }
        var lo = Double.infinity, hi = -Double.infinity
        for p in pts { lo = min(lo, p.r); hi = max(hi, p.r) }
        return lo == hi ? lo : pts.map(\.r).sorted()[pts.count / 2]
    }

    /// The widest the stroke is drawn anywhere, page points (resize's smallest scale, the ink-fill rules).
    public static func widestLine(of s: EngineStroke) -> Double {
        2 * s.pagePoints.reduce(0) { max($0, $1.r) }
    }

    /// Points about every `spacing` page points along the stroke's centre line, in page space, for the lasso's "half
    /// of the samples inside" rule. A masked stroke (the eraser left part of it) gives only the
    /// samples inside its mask; one with none left there gives its visible box's centre, so it can still be selected.
    public static func lassoSamples(of s: EngineStroke, spacing: CGFloat = 3) -> [CGPoint] {
        let pts = s.pagePoints
        guard !pts.isEmpty else { return [] }
        let step = max(spacing, 0.01)
        var out: [CGPoint] = []
        out.reserveCapacity(pts.count * 2)
        var last = pts[0].point
        out.append(last)
        var carried: CGFloat = 0
        for p in pts.dropFirst() {
            let q = p.point
            let dx = q.x - last.x, dy = q.y - last.y
            let d = hypot(dx, dy)
            if d > 0 {
                var at = step - carried
                while at <= d {
                    out.append(CGPoint(x: last.x + dx * at / d, y: last.y + dy * at / d))
                    at += step
                }
                carried = d - (at - step)
            }
            last = q
        }
        if out.count == 1 || out.last != last { out.append(last) }
        guard let mask = s.pageMask else { return out }
        let visible = out.filter { mask.contains($0) }
        if !visible.isEmpty { return visible }
        let box = visibleBounds(s)
        return box.isNull || box.isEmpty ? [] : [CGPoint(x: box.midX, y: box.midY)]
    }

    /// The strokes as one image (the lasso's lifted ink, Take Screenshot): drawn as Nib draws them
    /// (`EngineInk.drawVector`). `rect` is in page points; the image is `rect.size * scale` pixels, sRGB, transparent
    /// where there is no ink.
    public static func image(of strokes: [EngineStroke], rect: CGRect, scale: CGFloat) -> CGImage? {
        let w = Int((rect.width * scale).rounded()), h = Int((rect.height * scale).rounded())
        guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        if !strokes.isEmpty {
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: scale, y: -scale)
            ctx.translateBy(x: -rect.minX, y: -rect.minY)
            EngineInk.drawVector(strokes, in: ctx)
        }
        return ctx.makeImage()
    }

    /// The strokes drawn straight into `ctx` (the selection image): a context in pixels with y down (UIKit's), page
    /// rect `rect` at its origin, `scale` pixels per page point, what lies under the ink already in it (so the
    /// highlighter multiplies it). Pencil is stamped on the context's own pixels.
    public static func draw(_ strokes: [EngineStroke], rect: CGRect, scale: CGFloat, in ctx: CGContext) {
        guard !strokes.isEmpty else { return }
        ctx.saveGState()
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -rect.minX, y: -rect.minY)
        EngineInk.drawVector(strokes, in: ctx, graphiteGrid: GraphiteCanvas(origin: rect.origin, scale: Double(scale)))
        ctx.restoreGState()
    }
}
