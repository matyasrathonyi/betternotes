import Foundation
import Testing
import NibStroke

/// Rough starts and ends of fountain and brush strokes: UIKit's late
/// force at the start, the lift sample without force, the fountain's lagged speed. Synthetic input only; the field
/// numbers are `PenStartEndReplayTests`.
@Suite struct PressurePenStartEndTests {
    static let page = TunedPens.pageUnits

    /// A straight 240 Hz line; `speed(i)` page units per second per step, `force(i)` per sample.
    static func line(count: Int = 120, speed: (Int) -> Double = { _ in 150 }, force: (Int) -> Double) -> [InkSample] {
        var x = 100.0
        return (0..<count).map { i in
            if i > 0 { x += speed(i) / 240 }
            return InkSample(x: x, y: 300, t: Double(i) / 240, force: force(i))
        }
    }

    static func tuning(_ pen: PressurePen) -> StrokeBuilder.FilterTuning {
        pen == .fountain ? .tunedFountainPen(pageWidth: page) : .tunedBrushPen(pageWidth: page)
    }

    static func style(_ pen: PressurePen) -> StrokeStyle {
        StrokeStyle(tool: pen == .fountain ? .fountainPen : .brushPen, color: .inkBlack, width: 4.68,
                    feel: pen == .fountain ? InkFeel(tipFlatness: 0) : nil)
    }

    /// Feeds `samples` one per event with estimation indices; each sample whose force is in `late` gets that force
    /// `delay` samples later (UIKit's estimated properties, 22 to 42 ms in the field); nil `delay`: never.
    static func build(_ pen: PressurePen, _ samples: [InkSample], late: [Int: Double], delay: Int?) -> StrokeBuilder {
        var b = StrokeBuilder(style: style(pen), tuning: tuning(pen))
        for (i, s) in samples.enumerated() {
            if let delay, i >= delay, let f = late[i - delay] { b.update(estimationIndex: i - delay, force: f, altitude: nil, azimuth: nil) }
            b.add([s], estimationIndex: [i])
        }
        return b
    }

    /// UIKit delivers the first samples' force low and corrects it 30 ms (7 samples) later: the start is drawn with
    /// the corrected force, as wide as a stroke that had it from the first sample. Without the correction (it never
    /// comes) the start stays thin, and the stroke still finalizes its quads once the wait is over.
    @Test func lateForceWidensTheStart() {
        for pen in [PressurePen.fountain, .brush] {
            let truth = Self.line { _ in 1.2 }
            var delivered = truth
            var late: [Int: Double] = [:]
            for i in 0..<6 { delivered[i].force = 0.4; late[i] = 1.2 }
            let real = Self.build(pen, truth, late: [:], delay: nil).finish()!.points
            let fixed = Self.build(pen, delivered, late: late, delay: 7)
            let never = Self.build(pen, delivered, late: [:], delay: nil)
            let a = fixed.finish()!.points, n = never.finish()!.points
            #expect(abs(a[0].r / real[0].r - 1) < 0.01, "\(pen): start \(a[0].r) against \(real[0].r)")
            #expect(n[0].r < 0.8 * real[0].r, "\(pen): without the late force the start is thin (\(n[0].r / real[0].r))")
            #expect(!never.frozenSegments.isEmpty)
            #expect(fixed.lateUpdatesChangeShape)
        }
    }

    /// With late updates the live stroke at the lift is still exactly the finished one (quads that froze never
    /// change; an update after a quad froze changes only what is still open).
    @Test func liveFitEqualsFinishWithLateForce() {
        for pen in [PressurePen.fountain, .brush] {
            var delivered = Self.line(count: 200, speed: { 150 + 600 * Double($0 % 40) / 40 }) { 0.3 + 2 * Double($0) / 200 }
            var late: [Int: Double] = [:]
            for i in delivered.indices { late[i] = delivered[i].force * 1.3; if i < 15 { delivered[i].force *= 0.5 } }
            var b = Self.build(pen, delivered, late: late, delay: 9)
            let stroke = b.finish()!
            b.dropPrediction()
            var tail = QuadFitter.Tail()
            b.liveTail(into: &tail, includePrediction: false)
            var rest: [QuadSegment] = []
            tail.fit(into: &rest)
            #expect(b.frozenSegments + rest == stroke.segments, "\(pen)")
            #expect(b.committedPoints == stroke.points)
        }
    }

    /// The lift sample has force 0: it keeps the force (and speed) before it, so the tip tapers instead of swelling
    /// (force 0 used to read as the finger's pressure 0.9: up to 3.25 times its neighbour on a recorded brush stroke).
    @Test func liftWithoutForceMakesNoKnob() {
        for pen in [PressurePen.fountain, .brush] {
            var samples = Self.line { _ in 0.5 }
            samples[samples.count - 1].force = 0
            var b = StrokeBuilder(style: Self.style(pen), tuning: Self.tuning(pen))
            for s in samples { b.add([s]) }
            let acc = b.acceptedPoints
            #expect(abs(acc[acc.count - 1].r / acc[acc.count - 2].r - 1) < 1e-9, "\(pen)")
            let pts = b.finish()!.points
            #expect(pts.last!.r < pts[pts.count - 2].r)
        }
    }

    /// The fountain's speed term is lagged over time: steps alternating 600 and 1,100 units/s no longer make the
    /// width jump between neighbouring samples (each step's own speed did, 1.3 times or more); a steady fast stroke
    /// still thins as much.
    @Test func fountainSpeedIsLagged() {
        let uneven = Self.line(count: 160, speed: { $0 % 2 == 0 ? 600 : 1100 }) { _ in 1.2 }
        func worstStep(_ t: StrokeBuilder.FilterTuning) -> Double {
            var b = StrokeBuilder(style: Self.style(.fountain), tuning: t)
            for s in uneven { b.add([s]) }
            let acc = b.acceptedPoints
            return acc.indices.dropFirst(40).map { max(acc[$0].r, acc[$0 - 1].r) / min(acc[$0].r, acc[$0 - 1].r) }.max()!
        }
        var unlagged = Self.tuning(.fountain)
        var w = PressurePen.fountain.width
        w.speedLagTime = 0
        unlagged.slotPenWidth = w
        #expect(worstStep(unlagged) >= 1.3)
        #expect(worstStep(Self.tuning(.fountain)) < 1.1)
        func steady(_ t: StrokeBuilder.FilterTuning) -> Double {
            var b = StrokeBuilder(style: Self.style(.fountain), tuning: t)
            for s in Self.line(count: 160, speed: { _ in 1000 }, force: { _ in 1.2 }) { b.add([s]) }
            return b.acceptedPoints[150].r
        }
        #expect(abs(steady(Self.tuning(.fountain)) / steady(unlagged) - 1) < 0.01)
    }

    /// The fountain starts at the body width at a steady force (no creep), the brush keeps the fitted start.
    @Test func fountainStartIsTheIPads() {
        let m = PressurePen.fountain.width
        #expect(m.startWidth == 1 && m.startPressure == 1 && m.speedLagTime == 0.030)
        #expect(PressurePen.brush.width.startWidth == PressureWidthCurve.brushPen.startWidth)
    }
}
