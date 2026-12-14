import CoreGraphics
import Foundation
import NibStroke

/// How a Line and wash drawing is drawn (LineWashStyle): the washes (highlighter strokes) as one picture, the lines
/// (every other stroke) as a second picture over it. Both are transparent where there is no ink, so they sit on any
/// background, light or dark.
///
/// Why not the editor's way: on a page the highlighter multiplies the paper. On the app's dark background a multiply
/// leaves black, so the colour would vanish, and a highlighter drawn after a line would tint the line. Here a wash on
/// an empty spot is its colour at the highlighter's opacity (0.5), washes over each other still multiply, and the lines
/// always sit on top. On white that is exactly what the highlighter shows on paper.
///
/// Pure Core Graphics, no UIKit: the app's still view and animation view, and the authoring tool's previews, all draw
/// through here, so a preview is what the app shows.
public enum LineWashRender {
    public enum Layer: Sendable { case wash, line }

    /// The layer a stroke belongs to.
    public static func layer(of s: EngineStroke) -> Layer { s.tool == .highlighter ? .wash : .line }

    /// `strokes` of one layer (or all, nil) into `ctx`, whose transform maps page points to its pixels (y down).
    public static func draw(_ strokes: [EngineStroke], layer only: Layer?, in ctx: CGContext) {
        let washes = strokes.filter { layer(of: $0) == .wash }
        let lines = strokes.filter { layer(of: $0) == .line }
        if only != .line { for w in washes { drawWash(w, in: ctx) } }
        if only != .wash { for l in lines { drawLine(l, in: ctx) } }
    }

    /// A wash: the highlighter's colour at its opacity, multiplied over what is drawn already. Each piece of the centre
    /// line is stroked on its own, opaque, inside one transparency layer that is then laid down at the opacity: one
    /// stroked path that runs back and forth over itself (a scrubbed fill) leaves thin holes where its outline winds
    /// both ways, and the pieces' union has none. A stroke over itself still does not darken, as on a page.
    public static func drawWash(_ s: EngineStroke, in ctx: CGContext) {
        let pts = s.pagePoints
        guard !pts.isEmpty, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return }
        let radii = pts.map(\.r).sorted()
        let r = radii[radii.count / 2]
        let c = HighlighterInk.ink(s.color)
        guard r > 0, let color = CGColor(colorSpace: space, components: [c.r, c.g, c.b, 1].map { CGFloat(min(max($0, 0), 1)) })
        else { return }
        ctx.saveGState()
        let masked = EngineInk.clipToMask(s, in: ctx)
        // The layer covers only the stroke's box (a layer is as big as the clip).
        ctx.clip(to: s.bounds.insetBy(dx: -1, dy: -1))
        ctx.setAlpha(CGFloat(min(max(c.a, 0), 1)))
        ctx.setBlendMode(.multiply)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.setStrokeColor(color)
        ctx.setLineWidth(CGFloat(2 * r))
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        // Pieces in batches of 8 subpaths: a batch whose pieces run both ways over each other would leave lenses, so
        // a batch stays within a run of pieces heading the same way (a pass, or a turn).
        var batch = 0
        var heading: Bool?
        for seg in s.segments {
            let east = seg.p2.x >= seg.p0.x
            if batch >= 8 || (heading != nil && heading != east) {
                ctx.strokePath()
                batch = 0
            }
            heading = east
            ctx.move(to: seg.p0)
            ctx.addQuadCurve(to: seg.p2, control: seg.p1)
            batch += 1
        }
        if batch > 0 { ctx.strokePath() }
        ctx.endTransparencyLayer()
        if masked { ctx.restoreGState() }
        ctx.restoreGState()
    }

    /// A line: the round nib's swept area as short round-capped pieces, each as wide as the stroke is there (the
    /// width quantised to 0.1 pt, so runs of one width are one path). Same shape as the export's swept-nib outline
    /// (`EngineInk.drawVector`) within a fraction of a point, about 20 times cheaper: the outline builds a hull every
    /// 0.2 pt and fills thousands of polygons (200 ms for the welcome drawing on an M-class Mac, 10 ms this way). A
    /// flat nib or a semi-transparent line goes the export's way.
    public static func drawLine(_ s: EngineStroke, in ctx: CGContext) {
        let segs = s.segments
        guard !segs.isEmpty, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return }
        guard s.nibRatio >= 1, s.color.a >= 1, s.tool != .pencil, s.tool != .highlighter, s.mask == nil else {
            EngineInk.drawVector([s], in: ctx)
            return
        }
        guard let color = CGColor(colorSpace: space, components: [s.color.r, s.color.g, s.color.b, 1].map { CGFloat(min(max($0, 0), 1)) })
        else { return }
        ctx.saveGState()
        ctx.setStrokeColor(color)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        var width = -1.0
        var last: CGPoint?
        func flush() { if !ctx.isPathEmpty { ctx.strokePath() } }
        for seg in segs {
            let length = Double(hypot(seg.p1.x - seg.p0.x, seg.p1.y - seg.p0.y) + hypot(seg.p2.x - seg.p1.x, seg.p2.y - seg.p1.y))
            let n = max(1, min(512, Int((length / 0.75).rounded(.up))))
            var a = seg.point(at: 0)
            for i in 1...n {
                let t0 = Double(i - 1) / Double(n), t1 = Double(i) / Double(n), tm = (t0 + t1) / 2
                let w = 1 - tm
                let r = w * w * Double(seg.r0) + 2 * w * tm * Double(seg.r1) + tm * tm * Double(seg.r2)
                let b = seg.point(at: t1)
                let q = (2 * max(r, 0.05) * 10).rounded() / 10
                if q != width {
                    flush()
                    width = q
                    ctx.setLineWidth(CGFloat(q))
                    last = nil
                }
                if last != a { ctx.move(to: a) }
                ctx.addLine(to: b)
                last = b
                a = b
            }
        }
        flush()
        ctx.restoreGState()
    }

    /// One picture of `strokes` (one layer, or both with the lines over the washes): `rect` in page points,
    /// `rect.size * scale` pixels, sRGB, premultiplied, transparent where there is no ink. `background` fills it first
    /// (previews; nil for the app).
    public static func image(of strokes: [EngineStroke], layer: Layer? = nil, rect: CGRect, scale: CGFloat,
                             background: InkColor? = nil) -> CGImage? {
        let w = Int((rect.width * scale).rounded()), h = Int((rect.height * scale).rounded())
        guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        if let background {
            ctx.setFillColor(CGColor(colorSpace: space, components: [background.r, background.g, background.b, 1].map { CGFloat($0) })!)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        }
        if background != nil, layer == nil {
            // Over an opaque background the washes still go in their own transparent picture first, as in the app.
            let washes = strokes.filter { Self.layer(of: $0) == .wash }
            if !washes.isEmpty, let img = image(of: washes, layer: .wash, rect: rect, scale: scale) {
                ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
        }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: scale, y: -scale)
        ctx.translateBy(x: -rect.minX, y: -rect.minY)
        draw(strokes, layer: background != nil && layer == nil ? .line : layer, in: ctx)
        return ctx.makeImage()
    }

    /// A bitmap strokes are added to one at a time (the animation's finished strokes): adding a stroke costs that
    /// stroke, not the whole drawing. `rect` in page points, `rect.size * scale` pixels, transparent.
    public final class Canvas {
        public let rect: CGRect
        public let scale: CGFloat
        private let ctx: CGContext

        public init?(rect: CGRect, scale: CGFloat) {
            let w = Int((rect.width * scale).rounded()), h = Int((rect.height * scale).rounded())
            guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: scale, y: -scale)
            ctx.translateBy(x: -rect.minX, y: -rect.minY)
            self.rect = rect
            self.scale = scale
            self.ctx = ctx
        }

        /// Draws `strokes` over what the canvas holds (washes under lines among them).
        public func add(_ strokes: [EngineStroke]) { LineWashRender.draw(strokes, layer: nil, in: ctx) }

        /// The canvas as it stands (a copy; the canvas can keep growing).
        public var image: CGImage? { ctx.makeImage() }
    }
}
