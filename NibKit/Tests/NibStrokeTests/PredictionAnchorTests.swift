import Foundation
import Testing
import NibStroke

/// The live tip with the fitted shaping. The ball pen's line ends at the newest real sample
/// (`PredictionAnchor.rawTip`); the fountain and brush end at the filtered point (`.line`, chosen
/// over ending at the pen). UIKit predicts in only part of the events; the shaping draws behind the raw
/// samples. Synthetic input only.
@Suite struct PredictionAnchorTests {
    /// A 240 Hz curve at 300 pt/s, two samples per event; UIKit's one predicted sample on every other event.
    func events() -> [(samples: [InkSample], predicted: [InkSample])] {
        func at(_ i: Int) -> InkSample {
            let t = Double(i) / 240, a = t * 3
            return InkSample(x: 100 + 300 * t, y: 300 + 20 * sin(a * 4), t: t, force: 0.8, altitude: 1, azimuth: 0.5)
        }
        return stride(from: 0, to: 120, by: 2).enumerated().map { k, i in
            ([at(i), at(i + 1)], k % 2 == 0 ? [at(i + 2)] : [])
        }
    }

    @Test func tipReachesTheNewestSampleEveryFrame() {
        for (pen, tuning) in [("ball", StrokeBuilder.FilterTuning.tunedBallPen())] {
            #expect(tuning.predictionAnchor == .rawTip && tuning.fillsPrediction)
            var b = StrokeBuilder(style: StrokeStyle(tool: .ballPen, color: .inkBlack, width: 2), tuning: tuning)
            var rawTuning = tuning
            rawTuning.predictionAnchor = .raw
            rawTuning.fillsPrediction = false
            var raw = StrokeBuilder(style: StrokeStyle(tool: .ballPen, color: .inkBlack, width: 2), tuning: rawTuning)
            var worstGap = 0.0, rawWorstGap = 0.0
            for (k, e) in events().enumerated() {
                b.add(e.samples); raw.add(e.samples)
                if !e.predicted.isEmpty { b.setPredicted(e.predicted); raw.setPredicted(e.predicted) }
                guard k > 4, let newest = e.samples.last else { continue }
                // How far the drawn tip is short of the newest sample.
                func gap(_ x: StrokeBuilder) -> Double {
                    let tip = x.livePoints(includePrediction: true).last!
                    return max(0, (newest.x - tip.x))
                }
                worstGap = max(worstGap, gap(b)); rawWorstGap = max(rawWorstGap, gap(raw))
            }
            #expect(worstGap < 0.01, "\(pen): tip \(worstGap) pt short of the pen")
            #expect(rawWorstGap > 0.3, "\(pen): the raw anchor is short every other frame (\(rawWorstGap))")
        }
    }

    @Test func liftFrameIsTheFinishedStroke() {
        for tuning in [StrokeBuilder.FilterTuning.tunedBallPen(), .tunedFountainPen(), .tunedBrushPen()] {
            var b = StrokeBuilder(style: StrokeStyle(tool: .ballPen, color: .inkBlack, width: 2), tuning: tuning)
            for e in events() { b.add(e.samples); if !e.predicted.isEmpty { b.setPredicted(e.predicted) } }
            #expect(!b.predicted.isEmpty)
            b.dropPrediction()
            #expect(b.livePoints(includePrediction: true) == b.finish()!.points)
        }
    }

    /// The ball pen's finished stroke ends at the last real sample (no pull-back at the lift), the live tip never
    /// shrinks below the newest real sample, and predicted points never draw wider than the tapered end.
    @Test func endsAtThePenWithoutABlob() {
        for tuning in [StrokeBuilder.FilterTuning.tunedBallPen()] {
            var b = StrokeBuilder(style: StrokeStyle(tool: .ballPen, color: .inkBlack, width: 2), tuning: tuning)
            var lastSample: InkSample?
            for e in events() {
                b.add(e.samples); lastSample = e.samples.last
                if !e.predicted.isEmpty { b.setPredicted(e.predicted) }
                let live = b.livePoints(includePrediction: true)
                let drawnEnd = b.livePoints(includePrediction: false).last!
                // On the ink file's grid (InkGrid): within half a 0.01 pt step of the sample.
                #expect(abs(drawnEnd.x - lastSample!.x) <= 0.005 && abs(drawnEnd.y - lastSample!.y) <= 0.005)
                for p in live.suffix(from: live.count - b.predicted.count) { #expect(p.r <= drawnEnd.r + 1e-12) }
            }
            b.dropPrediction()
            let end = b.finish()!.points.last!
            #expect(abs(end.x - lastSample!.x) <= 0.005 && abs(end.y - lastSample!.y) <= 0.005)
        }
    }

    /// The fountain and brush end at the filtered point, live and finished (live ink ends
    /// where the final stroke ends); the predicted tail continues from that end (one filled sample
    /// when UIKit predicts nothing), never wider than it, and goes at the lift.
    @Test func pressurePensEndAtTheFilteredPoint() {
        for tuning in [StrokeBuilder.FilterTuning.tunedFountainPen(), .tunedBrushPen()] {
            #expect(tuning.predictionAnchor == .line && tuning.fillsPrediction)
            var b = StrokeBuilder(style: StrokeStyle(tool: .fountainPen, color: .inkBlack, width: 2), tuning: tuning)
            var lastSample: InkSample?
            for (k, e) in events().enumerated() {
                b.add(e.samples); lastSample = e.samples.last
                if !e.predicted.isEmpty { b.setPredicted(e.predicted) }
                let filtered = b.acceptedPoints.last!
                let drawnEnd = b.livePoints(includePrediction: false).last!
                // On the ink file's grid (InkGrid): within half a 0.01 pt step of the filtered point.
                #expect(abs(drawnEnd.x - filtered.x) <= 0.005 && abs(drawnEnd.y - filtered.y) <= 0.005)
                if k > 2 { #expect(!b.predicted.isEmpty) }
                for p in b.predicted { #expect(p.r <= drawnEnd.r + 1e-12) }
            }
            // The filtered point lags the pen: the end is short of the last sample.
            #expect(hypot(b.acceptedPoints.last!.x - lastSample!.x, b.acceptedPoints.last!.y - lastSample!.y) > 0.3)
            b.dropPrediction()
            let end = b.finish()!.points.last!
            #expect(abs(end.x - b.acceptedPoints.last!.x) <= 0.005 && abs(end.y - b.acceptedPoints.last!.y) <= 0.005)
        }
    }

    /// The pressure pens taper their end at the lift, not while the pen is down; the finished stroke has the taper.
    @Test func endTaperAtTheLift() {
        for tuning in [StrokeBuilder.FilterTuning.tunedFountainPen(), .tunedBrushPen()] {
            #expect(!tuning.liveEndTaper)
            var b = StrokeBuilder(style: StrokeStyle(tool: .fountainPen, color: .inkBlack, width: 2), tuning: tuning)
            for e in events() { b.add(e.samples) }
            let live = b.livePoints(includePrediction: false)
            let done = b.finish()!.points
            #expect(live.count == done.count)
            #expect(done.last!.r < 0.8 * live.last!.r)
            b.dropPrediction()
            #expect(b.livePoints(includePrediction: true) == done)
        }
    }

    /// Two samples 0.1 ms apart (a timing glitch) must not throw the filled prediction far ahead: the step is
    /// scaled as if a 480 Hz interval passed, and capped.
    @Test func filledPredictionHasNoSpikeOnCloseSamples() {
        for tuning in [StrokeBuilder.FilterTuning.tunedBallPen(), .tunedFountainPen(), .tunedBrushPen()] {
            var b = StrokeBuilder(style: StrokeStyle(tool: .ballPen, color: .inkBlack, width: 2), tuning: tuning)
            for e in events().prefix(10) { b.add(e.samples) }
            let last = events()[9].samples.last!
            // 2 pt past the newest real sample in 0.1 ms: unscaled, 42 times the step (84 pt).
            b.add([InkSample(x: last.x + 2, y: last.y, t: last.t + 0.0001, force: 0.8, altitude: 1, azimuth: 0.5)])
            let drawn = b.livePoints(includePrediction: false).last!
            let tip = b.livePoints(includePrediction: true).last!
            let lead = hypot(tip.x - drawn.x, tip.y - drawn.y)
            #expect(!b.predicted.isEmpty)
            #expect(lead <= StrokeBuilder.maxFilledStep + 1e-9, "filled prediction \(lead) pt ahead")
            let horizon = StrokeStyle(tool: .ballPen, color: .inkBlack, width: 2).predictionHorizon
            #expect(lead < 2 * horizon * 480 + 0.01, "\(lead) pt: the step was not scaled as a 480 Hz interval")
        }
    }

    @Test func brushEndIsTheIPads() {
        let m = PressurePen.brush.width
        #expect(m.endWidth == 0.62 && m.endLength == 1.5)
    }
}
