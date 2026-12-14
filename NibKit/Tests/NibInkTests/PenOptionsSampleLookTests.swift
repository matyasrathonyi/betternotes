import Foundation
import CoreGraphics
import Testing
import NibInk
import NibStroke

// The pen options sample, drawn as the popover draws it (`PenOptionsSample`, `EngineInk.drawVector`, `PenOptionsSample.scale` times the
// ink, 2 pixels per point), changes visibly as Tip Sharpness moves, on the fountain and the brush.

/// The sample at Tip Sharpness `t` as the popover's 440 x 200 pixel image: one byte per pixel, ink or not.
private func sampleImage(_ pen: PressurePen, sharpness t: Double) -> [Bool] {
    let style = StrokeStyle(tool: pen == .fountain ? .fountainPen : .brushPen, color: InkColor(r: 0, g: 0, b: 0, a: 1),
                            width: SlotWidths.pressurePenWidth(pen, slotPoints: 2.7, pageWidth: 612),
                            feel: InkFeel(tipSharpness: t, tipFlatness: pen == .fountain ? 1.0 / 3 : 0))
    let tuning: StrokeBuilder.FilterTuning = pen == .fountain ? .tunedFountainPen(pageWidth: 612) : .tunedBrushPen(pageWidth: 612)
    let w = Int(PenOptionsSample.imageWidth * 2), h = Int(PenOptionsSample.imageHeight * 2)
    var bytes = [UInt8](repeating: 0, count: w * h)
    bytes.withUnsafeMutableBytes { buf in
        guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let stroke = PenOptionsSample.stroke(style, tuning: tuning) else { return }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.translateBy(x: 0, y: CGFloat(h))
        let k = PenOptionsSample.scale(style.tool)
        ctx.scaleBy(x: 2 * k, y: -2 * k)
        EngineInk.drawVector([stroke], in: ctx)
    }
    return bytes.map { $0 < 128 }
}

/// Pixels inked in one image and not the other, over the pixels inked at 50%.
private func change(_ a: [Bool], _ b: [Bool], over base: [Bool]) -> Double {
    Double(zip(a, b).filter { $0 != $1 }.count) / Double(max(base.filter { $0 }.count, 1))
}

@Suite struct PenOptionsSampleLookTests {
    /// 0 and 100 each change at least 6% of the sample's ink against 50, 25 and 75 at least 4% (so the knob shows
    /// its effect on the way), and the change only grows toward either end. The older mapping (2.2 times, a straight one):
    /// 100 changed 4.5% (fountain) and 4.9% (brush), 75 2.6% and 3.2%, the fountain's 0 5.7%.
    @Test(arguments: [PressurePen.fountain, .brush])
    func sampleShowsTipSharpness(_ pen: PressurePen) {
        let levels = [0.0, 0.25, 0.5, 0.75, 1.0]
        let images = levels.map { sampleImage(pen, sharpness: $0) }
        let base = images[2]
        #expect(base.contains(true), "\(pen): no sample drawn")
        let d = images.map { change($0, base, over: base) }
        print("SAMPLE \(pen) change against 50 at 0/25/50/75/100:", d.map { String(format: "%.3f", $0) })
        #expect(d[0] >= 0.06, "\(pen): Blunt (0) barely changes the sample (\(d[0]))")
        #expect(d[4] >= 0.06, "\(pen): Sharp (100) barely changes the sample (\(d[4]))")
        #expect(d[1] >= 0.04 && d[3] >= 0.04, "\(pen): 25 or 75 barely changes the sample (\(d[1]), \(d[3]))")
        // The sample stays inside its image: no ink on the outermost pixel columns and rows.
        let w = Int(PenOptionsSample.imageWidth * 2), h = Int(PenOptionsSample.imageHeight * 2)
        for (i, image) in images.enumerated() {
            let edge = (0..<h).contains { image[$0 * w] || image[$0 * w + w - 1] } || (0..<w).contains { image[$0] || image[(h - 1) * w + $0] }
            #expect(!edge, "\(pen) at \(levels[i]): the sample touches the image's edge")
        }
        #expect(d[0] > d[1] && d[4] > d[3], "\(pen): the change does not grow toward the ends")
    }
}
