import Testing
import Foundation
import CoreGraphics
@testable import NibStroke

/// The width model behind the four sliders, the prediction horizon, the late-force settle window
/// and the variable-width outline the wet surface fills.
@Suite struct InkWidthModelTests {
    func line(from: (Double, Double), to: (Double, Double), duration: Double = 0.5, force: Double = 0.65) -> [InkSample] {
        let n = max(2, Int(duration * 240))
        return (0...n).map { i in
            let u = Double(i) / Double(n)
            return InkSample(x: from.0 + (to.0 - from.0) * u, y: from.1 + (to.1 - from.1) * u, t: 10 + u * duration,
                             force: force, altitude: 1, azimuth: 0)
        }
    }

    func style(_ feel: InkFeel?, width: Double = 4) -> StrokeStyle {
        StrokeStyle(tool: .ballPen, color: .inkBlack, width: width, stabilization: 0, feel: feel)
    }

    @Test func ballPenWithoutFeelStaysConstant() {
        var b = StrokeBuilder(style: style(nil))
        b.add(line(from: (0, 0), to: (100, 0), force: 3))
        let r = b.finish()!.points.map(\.r)
        #expect(Set(r).count == 1 && abs(r[0] - 2) < 1e-12)
        #expect(!b.lateUpdatesChangeShape)
        #expect(b.settleCount == 6)
    }

    @Test func pressureSensitivityScalesWithForceAndMinDoesNotRemoveIt() {
        let mid = InkFeel(tipSharpness: 0, pressureSensitivity: 0.5, tipFlatness: 0, adjustBySpeed: false)
        #expect(abs(mid.pressureFactor(InkFeel.referenceForce) - 1) < 1e-12)
        #expect(mid.pressureFactor(0) == 1)  // finger: no force
        #expect(mid.pressureFactor(0.2) < 1 && mid.pressureFactor(3) > 1)
        let lo = InkFeel(tipSharpness: 0, pressureSensitivity: 0, tipFlatness: 0, adjustBySpeed: false)
        let hi = InkFeel(tipSharpness: 0, pressureSensitivity: 1, tipFlatness: 0, adjustBySpeed: false)
        // "Min reduces but does not remove it."
        #expect(lo.pressureFactor(3) > 1.05 && lo.pressureFactor(3) < mid.pressureFactor(3))
        #expect(hi.pressureFactor(3) > mid.pressureFactor(3))
        // In a stroke: heavier is wider.
        func width(_ f: Double) -> Double {
            var b = StrokeBuilder(style: style(mid))
            b.add(line(from: (0, 0), to: (100, 0), force: f))
            let pts = b.finish()!.points
            return 2 * pts[pts.count / 2].r
        }
        #expect(width(3) > width(0.65) && width(0.65) > width(0.2))
    }

    @Test func tipSharpnessTapersBothEndsAndZeroIsRound() {
        func radii(_ sharp: Double) -> [Double] {
            var b = StrokeBuilder(style: style(InkFeel(tipSharpness: sharp, pressureSensitivity: 0.5, tipFlatness: 0, adjustBySpeed: false)))
            b.add(line(from: (0, 0), to: (200, 0), duration: 1))
            return b.finish()!.points.map(\.r)
        }
        let round = radii(0), sharp = radii(1)
        #expect(abs(round.first! - round[round.count / 2]) < 1e-9 && abs(round.last! - round[round.count / 2]) < 1e-9)
        #expect(sharp.first! < 0.3 * sharp[sharp.count / 2])
        #expect(sharp.last! < 0.3 * sharp[sharp.count / 2])
        #expect(abs(sharp[sharp.count / 2] - round[round.count / 2]) < 1e-9)
    }

    @Test func taperKeepsFrozenPiecesAndLiftExact() {
        // The incremental contract with the width model on: frozen pieces never change between frames,
        // and the finished stroke is exactly the last frame without prediction.
        var b = StrokeBuilder(style: style(InkFeel(tipSharpness: 0.8, pressureSensitivity: 0.7, tipFlatness: 0.5)))
        let samples = (0...300).map { i -> InkSample in
            let u = Double(i) / 300
            return InkSample(x: 200 * u, y: 30 * sin(u * 9), t: 10 + u * 1.2, force: 0.3 + 2 * u, altitude: 1, azimuth: 0)
        }
        var frozen: [QuadSegment] = []
        for chunk in stride(from: 0, to: samples.count, by: 1) {
            b.add([samples[chunk]])
            let now = b.frozenSegments
            #expect(Array(now.prefix(frozen.count)) == frozen)
            frozen = now
        }
        let committed = b.committedPoints
        #expect(b.finish()!.points == committed)
        var tail = QuadFitter.Tail(capacity: 128)
        var pieces: [QuadSegment] = []
        b.liveTail(into: &tail, includePrediction: false)
        tail.fit(into: &pieces)
        #expect(b.frozenSegments + pieces == QuadFitter.segments(committed))
    }

    @Test func tipFlatnessMakesWidthDependOnDirection() {
        func width(_ flat: Double, angle: Double) -> Double {
            var b = StrokeBuilder(style: style(InkFeel(tipSharpness: 0, pressureSensitivity: 0, tipFlatness: flat, adjustBySpeed: false)))
            b.add(line(from: (0, 0), to: (100 * cos(angle), 100 * sin(angle))))
            let pts = b.finish()!.points
            return 2 * pts[pts.count / 2].r
        }
        // Along the nib (45 degrees) thinnest, across it widest; flatness 0: the same both ways.
        #expect(width(1, angle: .pi / 4) < 0.5 * width(1, angle: -.pi / 4))
        #expect(abs(width(0, angle: .pi / 4) - width(0, angle: -.pi / 4)) < 1e-9)
    }

    @Test func lateForceLandsWithinTheLongerSettleWindow() {
        var b = StrokeBuilder(style: style(InkFeel(tipSharpness: 0, pressureSensitivity: 1, tipFlatness: 0, adjustBySpeed: false)))
        #expect(b.settleCount >= 15)
        #expect(b.lateUpdatesChangeShape)
        let s = line(from: (0, 0), to: (100, 0), force: 0.3333)
        // Samples arrive one per callback; each one's late force comes 8 samples (33 ms) later.
        for (i, x) in s.enumerated() {
            b.add([x], estimationIndex: [i])
            if i >= 8 { b.update(estimationIndex: i - 8, force: 2.5, altitude: nil, azimuth: nil) }
        }
        let pts = b.finish()!.points
        let wide = 4 * InkFeel(pressureSensitivity: 1).pressureFactor(2.5)
        // Every sample whose update came got the refined width (none was settled before it).
        // Radii on the ink file's 0.01 pt grid (InkGrid): the width within one step.
        #expect(pts.dropLast(8).allSatisfy { abs(2 * $0.r - wide) <= 0.01 + 1e-9 })
    }

    @Test func predictionHorizonLimitsTheTail() {
        var b = StrokeBuilder(style: style(nil))
        b.add(line(from: (0, 0), to: (50, 0), duration: 0.2))
        let last = b.raw.last!
        let future = (1...4).map { k in InkSample(x: last.x + Double(k), y: 0, t: last.t + Double(k) / 240, force: 0.65, altitude: 1, azimuth: 0) }
        b.setPredicted(future)
        #expect(b.predicted.count == 1)  // default: one 240 Hz sample
        var wide = StrokeBuilder(style: StrokeStyle(tool: .ballPen, color: .inkBlack, width: 4, predictionHorizon: 0.017))
        wide.add(line(from: (0, 0), to: (50, 0), duration: 0.2))
        wide.setPredicted(future)
        #expect(wide.predicted.count == 4)
        var none = StrokeBuilder(style: StrokeStyle(tool: .ballPen, color: .inkBlack, width: 4, predictionHorizon: 0))
        none.add(line(from: (0, 0), to: (50, 0), duration: 0.2))
        none.setPredicted(future)
        #expect(none.predicted.isEmpty)
    }

    #if canImport(AppKit)
    /// The filled outline covers what stroking the centre line at 2r covers (constant radius), and
    /// follows a varying radius.
    @Test func outlineMatchesTheStrokedLine() {
        let segs = QuadFitter.segments((0...40).map { i in
            StrokePoint(x: 20 + Double(i) * 4, y: 40 + 15 * sin(Double(i) / 6), t: Double(i), r: 3)
        })
        func raster(_ draw: (CGContext) -> Void) -> [UInt8] {
            let w = 240, h = 100
            var px = [UInt8](repeating: 0, count: w * h)
            let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.setStrokeColor(gray: 1, alpha: 1)
            draw(ctx)
            return px
        }
        let stroked = raster { c in
            c.addPath(QuadFitter.centreLine(segs)); c.setLineWidth(6); c.setLineCap(.round); c.setLineJoin(.round); c.strokePath()
        }
        let filled = raster { c in c.addPath(QuadFitter.outline(segs)); c.fillPath(using: .winding) }
        let a = stroked.reduce(0) { $0 + Int($1) }, b = filled.reduce(0) { $0 + Int($1) }
        #expect(abs(Double(a - b)) / Double(a) < 0.01, "ink \(a) vs \(b)")
        var differing = 0
        for i in stroked.indices where abs(Int(stroked[i]) - Int(filled[i])) > 64 { differing += 1 }
        #expect(differing < 40, "\(differing) pixels differ")
        // Outset grows the area by about the perimeter times the outset.
        let grown = raster { c in c.addPath(QuadFitter.outline(segs, outset: 0.5)); c.fillPath(using: .winding) }
        #expect(grown.reduce(0) { $0 + Int($1) } > b)
    }
    #endif
}
