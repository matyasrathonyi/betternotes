import CoreGraphics
import Foundation
import NibStroke
import Testing
@testable import NibInk

// Fountain and brush strokes off the Metal surface (thumbnails, lasso image, PDF) keep their nib and
// width: drawVector's filled outline against the CPU twin (SDFRasterizer, what the screen draws).
@Suite struct EngineInkPensTests {
    private func strokes(_ tool: EngineTool, flatness: Double) -> [EngineStroke] {
        let page = 612.0
        let pen: PressurePen = tool == .fountainPen ? .fountain : .brush
        let width = SlotWidths.pressurePenWidth(pen, slotPoints: 4.5, pageWidth: page)
        let style = StrokeStyle(tool: tool, color: .inkBlack, width: width,
                                feel: tool == .fountainPen ? InkFeel(tipFlatness: flatness) : nil, followsRoll: true)
        let tuning: StrokeBuilder.FilterTuning = tool == .fountainPen ? .tunedFountainPen(pageWidth: page) : .tunedBrushPen(pageWidth: page)
        let paths: [(Double) -> (Double, Double)] = [
            { u in (40 + 160 * u, 60) }, { u in (60, 90 + 150 * u) }, { u in (90 + 100 * u, 100 + 100 * u) },
            { u in (300 + 60 * cos(2 * .pi * u), 140 + 60 * sin(2 * .pi * u)) },
            { u in (60 + 300 * u, 300 + 30 * sin(6 * .pi * u)) }]
        return paths.enumerated().map { i, path in
            let s = SyntheticInk.stroke(name: "p", duration: 0.7, jitter: 0, seed: UInt64(i + 1), path: path)
            var b = StrokeBuilder(style: style, tuning: tuning)
            for (j, var x) in s.samples.enumerated() {
                x.force = 0.4 + 1.2 * Double(j % 40) / 40   // the width varies along the stroke
                x.roll = Double(i) * 0.7 + Double(j) * 0.01
                b.add([x])
            }
            return b.finish()!
        }
    }

    /// Ink coverage per pixel (0...1) of `draw` into a white page `w` x `h` at `scale`.
    private func coverage(_ w: Int, _ h: Int, _ scale: Double, _ draw: (CGContext) -> Void) -> [Double] {
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        buf.withUnsafeMutableBytes { raw in
            let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: scale, y: -scale)
            draw(ctx)
        }
        return (0..<(w * h)).map { Double(buf[$0 * 4 + 3]) / 255 }
    }

    @Test(arguments: [(EngineTool.fountainPen, 1.0 / 3), (.fountainPen, 1.0), (.brushPen, 0.0)])
    func vectorMatchesTheTwin(tool: EngineTool, flatness: Double) {
        let all = strokes(tool, flatness: flatness)
        let scale = 2.0, w = 900, h = 800
        let vector = coverage(w, h, scale) { EngineInk.drawVector(all, in: $0) }
        // The twin over white, back to coverage by the ink colour.
        var bmp = InkBitmap(width: w, height: h, fill: (255, 255, 255))
        SDFRasterizer.draw(all, into: &bmp, origin: .zero, scale: scale)
        let ink = InkColor.inkBlack.r * 255
        let twin = (0..<(w * h)).map { (255 - Double(bmp.rgba[$0 * 4])) / (255 - ink) }
        // Intersection over union of the inked pixels (coverage over one half), and the summed ink.
        var both = 0, either = 0, sumV = 0.0, sumT = 0.0
        for i in 0..<(w * h) {
            let v = vector[i] > 0.5, t = twin[i] > 0.5
            if v && t { both += 1 }
            if v || t { either += 1 }
            sumV += vector[i]; sumT += twin[i]
        }
        let iou = Double(both) / Double(max(either, 1))
        #expect(either > 5000)
        #expect(iou > 0.97, "IoU \(iou)")
        #expect(abs(sumV / sumT - 1) < 0.03, "ink \(sumV) vs \(sumT)")
        // The median-radius line it replaces is far off for a flat nib (the check has teeth).
        if tool == .fountainPen, flatness == 1 {
            let old = coverage(w, h, scale) { ctx in
                for s in all {
                    ctx.setLineWidth(CGFloat(2 * EngineInk.medianRadius(s.pagePoints)))
                    ctx.setLineCap(.round); ctx.setLineJoin(.round)
                    ctx.addPath(QuadFitter.centreLine(s.segments)); ctx.strokePath()
                }
            }
            var b2 = 0, e2 = 0
            for i in 0..<(w * h) {
                let v = old[i] > 0.5, t = twin[i] > 0.5
                if v && t { b2 += 1 }
                if v || t { e2 += 1 }
            }
            #expect(Double(b2) / Double(e2) < 0.9)
        }
    }

    /// An abrupt nib-angle change at a joint: each piece is drawn with its own nib, as the
    /// renderer does, so the outline holds no hull bridging the last nib of one piece and the first of the next.
    /// Every point inside the outline is inside the rendered pieces (up to the polygon's own error).
    @Test func abruptNibChangeAtAJoint() {
        func seg(_ p0: CGPoint, _ p2: CGPoint, angle: Float) -> QuadSegment {
            var s = QuadSegment(p0: p0, p1: CGPoint(x: (p0.x + p2.x) / 2, y: (p0.y + p2.y) / 2), p2: p2, r0: 10, r1: 10, r2: 10)
            s.nibAngle = angle; s.nibRatio = 0.1
            return s
        }
        let o = CGPoint(x: 100, y: 100)
        let segs = [seg(CGPoint(x: 60, y: 100), o, angle: 0), seg(o, CGPoint(x: 100, y: 140), angle: .pi / 2)]
        let path = EngineInk.nibOutline(segs)
        // The reviewer's point: (4, -4) from the joint is about 3 pt outside both rendered pieces.
        let probe = CGPoint(x: o.x + 4, y: o.y - 4)
        #expect(segs.map { $0.signedDistance(to: probe) }.min()! > 2)
        #expect(!path.contains(probe, using: .winding))
        var worst = -Double.infinity
        for i in 0..<120 {
            for j in 0..<120 {
                let p = CGPoint(x: 50 + Double(i) * 0.5, y: 50 + Double(j) * 0.5)
                guard path.contains(p, using: .winding) else { continue }
                worst = max(worst, segs.map { $0.signedDistance(to: p) }.min()!)
            }
        }
        #expect(worst < 0.2, "outline reaches \(worst) pt outside the rendered pieces")
    }

    /// A translucent stroke's overlapping hulls blend once (non-zero fill of one path).
    @Test func translucentBlendsOnce() {
        var s = strokes(.brushPen, flatness: 0)[0]
        s.color = InkColor(r: 0, g: 0, b: 0, a: 0.5)
        let cov = coverage(500, 200, 2) { EngineInk.drawVector([s], in: $0) }
        let peak = cov.max()!
        #expect(abs(peak - 0.5) < 0.01, "\(peak)")
    }
}
