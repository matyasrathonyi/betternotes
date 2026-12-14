import CoreGraphics
import Foundation
import NibStroke

/// The highlighter and the pencil outside the screen (PDF export, thumbnails):
/// - the highlighter is one stroked path in its swatch with an ExtGState of /CA 0.5 and /BM /Multiply
///   (`drawVector` sets the multiply blend; one path, so a stroke counts once per pixel);
/// - the pencil is graphite: each run of pencil strokes one image through the CPU twin
///   (`drawGraphite`). In a bitmap context the image is laid on the device's pixel grid at its scale, so a
///   thumbnail shows exactly the CPU twin's pixels.
extension EngineInk {
    /// The grid graphite is rastered on for `ctx`: in a bitmap with an axis-aligned,
    /// uniform scale the device's pixels, else 300 dpi from the page's corner (PDF export). Thumbnails do not rely on
    /// it: UIGraphicsImageRenderer's context reports no width on iOS 27, so `draw(_:rect:scale:in:)` hands its own
    /// grid.
    static func graphiteCanvas(for ctx: CGContext) -> GraphiteCanvas {
        let t = ctx.userSpaceToDeviceSpaceTransform
        if ctx.width > 0, abs(t.b) < 1e-9, abs(t.c) < 1e-9, t.a > 1e-9, abs(abs(t.d) - t.a) < 1e-9 * t.a {
            return GraphiteCanvas(origin: CGPoint(x: -t.tx / t.a, y: -t.ty / t.d), scale: Double(t.a))
        }
        return GraphiteCanvas(origin: .zero, scale: GraphiteImage.exportScale)
    }

    /// A run of graphite pencil strokes as one image through the CPU twin, on `canvas`'s grid
    /// (made for `ctx` at the page's first run), which carries the graphite share from run to run. A masked
    /// stroke's graphite is scaled by its mask's coverage (eraser masks), as on screen.
    static func drawGraphite(_ run: [EngineStroke], in ctx: CGContext, canvas: inout GraphiteCanvas?) {
        let strokes = run.map { (GraphiteEntry(stroke: $0, pageWidth: 612).stamps, $0.color) }
        guard strokes.contains(where: { !$0.0.isEmpty }), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return }
        let masks: [InkMask?]? = run.contains { $0.pageMask != nil } ? run.map(\.pageMask) : nil
        if canvas == nil { canvas = graphiteCanvas(for: ctx) }
        guard let c = canvas, let r = c.draw(strokes, masks: masks) else { return }
        let k = c.scale
        let rect = CGRect(x: Double(c.origin.x) + Double(r.x) / k, y: Double(c.origin.y) + Double(r.y) / k,
                          width: Double(r.width) / k, height: Double(r.height) / k)
        guard let provider = CGDataProvider(data: Data(r.rgba) as CFData),
              let image = CGImage(width: r.width, height: r.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: r.width * 4,
                                  space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return }
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height))
        ctx.restoreGState()
    }

    /// The page's ink drawn straight into `ctx` (thumbnails): a context in pixels with y down (UIKit's), page
    /// rect `rect` at its origin, `scale` pixels per page point, the paper already in it. Engine strokes as
    /// vectors (the highlighter multiplies the paper and the ink under it, which an ink image laid over the paper
    /// cannot), then PencilKit's strokes over them, as `image(of:rect:scale:)` orders them.
    public static func draw(_ strokes: [EngineStroke], rect: CGRect, scale: CGFloat, in ctx: CGContext) {
        guard !strokes.isEmpty else { return }
        ctx.saveGState()
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -rect.minX, y: -rect.minY)
        // Pencil on the thumbnail's own pixels (`scale` per page point from the rect's corner), not 300 dpi.
        drawVector(strokes, in: ctx, graphiteGrid: GraphiteCanvas(origin: rect.origin, scale: Double(scale)))
        ctx.restoreGState()
    }

}
