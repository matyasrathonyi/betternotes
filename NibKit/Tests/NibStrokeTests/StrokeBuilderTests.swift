import CoreGraphics
import Foundation
import Testing
@testable import NibStroke

@Suite struct StrokeBuilderTests {
    let style = StrokeStyle(tool: .ballPen, color: .inkBlack, width: 0.6)

    func samples(_ n: Int, from: Double = 0, dx: Double = 1, y: (Int) -> Double = { _ in 100 }) -> [InkSample] {
        (0..<n).map { i in InkSample(x: 50 + Double(i) * dx, y: y(i), t: from + Double(i) / 240, force: 1) }
    }

    @Test func dropsRepeatsButKeepsTheirLatestProperties() {
        var b = StrokeBuilder(style: style)
        b.add([InkSample(x: 10, y: 10, t: 0, force: 0.5),
               InkSample(x: 10.01, y: 10, t: 0.004, force: 0.7),
               InkSample(x: 10, y: 10.02, t: 0.008, force: 0.9)])
        #expect(b.raw.count == 1 && b.body.count == 1)
        #expect(b.raw[0].force == 0.9 && b.raw[0].t == 0)
        let s = b.finish()!
        #expect(s.points.count == 1)
        #expect(s.segments.count == 1 && s.segments[0].isDot)
        #expect(s.points[0].r == BallPen.radius(width: 0.6))
    }

    @Test func emptyBuilderHasNoStroke() {
        var b = StrokeBuilder(style: style)
        #expect(b.finish() == nil)
        b.setPredicted([InkSample(x: 1, y: 1, t: 0)])
        #expect(b.livePoints().isEmpty)
    }

    @Test func inkReachesTheNibAndStartsWherePenTouched() {
        var b = StrokeBuilder(style: style)
        let s = samples(80, y: { i in 100 + 10 * sin(Double(i) / 9) })
        for k in 0..<s.count {
            b.add([s[k]])
            let live = b.livePoints(includePrediction: false)
            // On the ink file's grid (InkGrid): the samples to the nearest 0.01 pt.
            #expect(live.last!.x == InkGrid.snappedPosition(s[k].x) && live.last!.y == InkGrid.snappedPosition(s[k].y))
            #expect(live.first!.x == InkGrid.snappedPosition(s[0].x) && live.first!.y == InkGrid.snappedPosition(s[0].y))
        }
    }

    @Test func predictionIsATailThatRealSamplesReplace() {
        // Any horizon (the default limits it to one sample; InkWidthModelTests covers that).
        var unlimited = style
        unlimited.predictionHorizon = .infinity
        var b = StrokeBuilder(style: unlimited)
        b.add(samples(10))
        let committed = b.committedPoints
        b.setPredicted([InkSample(x: 70, y: 100, t: 1), InkSample(x: 75, y: 101, t: 1.01),
                        InkSample(x: 75.01, y: 101, t: 1.02)])
        #expect(b.livePoints().count == committed.count + 2)
        #expect(Array(b.livePoints().prefix(committed.count)) == committed)
        #expect(b.livePoints().last!.x == 75)
        #expect(b.livePoints(includePrediction: false) == committed)
        b.add([InkSample(x: 61, y: 100, t: 0.05, force: 1)])
        #expect(b.predicted.isEmpty)
        #expect(b.livePoints().last!.x == 61)
        #expect(!b.finish()!.points.contains { $0.x >= 70 })
    }

    @Test func lateForceUpdatesFindTheirSample() {
        var b = StrokeBuilder(style: style)
        let s = samples(5)
        b.add(s, estimationIndex: [10, 11, 12, nil, 14])
        b.update(estimationIndex: 12, force: 2.5, altitude: 0.7, azimuth: 1.25)
        b.update(estimationIndex: 99, force: 9, altitude: nil, azimuth: nil)
        // The ball pen's stroke keeps no pose (InkGrid.pose): the updates land on the
        // accepted samples (`raw`), which the width models read.
        #expect(b.raw[2].force == 2.5 && b.raw[2].altitude == 0.7 && b.raw[2].azimuth == 1.25)
        #expect(b.raw.allSatisfy { $0.force != 9 })
        #expect(b.finish()!.points.allSatisfy { $0.force == 0 && $0.altitude == .pi / 2 && $0.azimuth == 0 })
        // An update for the newest sample reaches the nib point too.
        b.update(estimationIndex: 14, force: 0.25, altitude: nil, azimuth: nil)
        #expect(b.raw.last!.force == 0.25)
        #expect(b.head!.force == 0.25)
    }

    /// RMS distance of the settled part of a jittered horizontal line from its true y.
    func jitterLeft(stabilization: Double) -> (rms: Double, lag: Double) {
        var b = StrokeBuilder(style: StrokeStyle(tool: .ballPen, color: .inkBlack, width: 0.6, stabilization: stabilization))
        var rng = StrokeRandom(42)
        let n = 480
        var input: [InkSample] = []
        for i in 0..<n {
            input.append(InkSample(x: 50 + Double(i) * 0.4, y: 100 + rng.d(-0.3...0.3), t: Double(i) / 240, force: 1))
        }
        b.add(input)
        let pts = b.committedPoints
        let settled = pts.dropFirst(60).dropLast(b.settleCount)
        let rms = (settled.map { ($0.y - 100) * ($0.y - 100) }.reduce(0, +) / Double(settled.count)).squareRoot()
        // Lag along the line: how far the filtered point trails its raw sample.
        let lag = zip(b.body, b.raw).dropFirst(60).map { $1.x - $0.x }.reduce(0, +) / Double(n - 60)
        return (rms, lag)
    }

    @Test func stabilizationStrengthGrowsWithTheSlider() {
        let results = [0, 0.3, 0.6, 1].map { ($0, jitterLeft(stabilization: $0)) }
        for (s, r) in results {
            print(String(format: "stabilization %.1f: jitter rms %.4f pt (raw about 0.173), lag %.3f pt at 96 pt/s", s, r.rms, r.lag))
        }
        for i in 1..<results.count {
            #expect(results[i].1.rms < results[i - 1].1.rms)
            #expect(results[i].1.lag > results[i - 1].1.lag)
        }
        // At 0% the filter already hides some Pencil jitter but lags under a point.
        #expect(results[0].1.rms < 0.17 && results[0].1.lag < 1)
        #expect(StrokeBuilder(style: style).settleCount == 6)
        #expect(StrokeBuilder(style: StrokeStyle(tool: .ballPen, color: .inkBlack, width: 1, stabilization: 1)).settleCount == 48)
    }

    @Test func settledPointsNeverMoveAgain() {
        var b = StrokeBuilder(style: style)
        let s = samples(100, y: { i in 100 + 20 * sin(Double(i) / 7) })
        var previous: [StrokePoint] = []
        for k in 0..<s.count {
            b.add([s[k]])
            let now = b.committedPoints
            let frozen = max(0, previous.count - b.settleCount)
            #expect(Array(now.prefix(frozen)) == Array(previous.prefix(frozen)))
            // Points still settling move a little per sample, never far.
            for i in frozen..<previous.count {
                #expect(hypot(now[i].x - previous[i].x, now[i].y - previous[i].y) < 1)
            }
            previous = now
        }
    }

    @Test func noJumpAtPenLiftOnTheCorpus() {
        let rec = SyntheticInk.recording()
        #expect(rec.strokes.count == SyntheticInk.corpus.count)
        for (i, s) in rec.strokes.enumerated() {
            let r = InkReplayer.replay(s)
            let stroke = try! #require(r.stroke)
            #expect(r.frames.count == s.events.count)
            #expect(stroke.points == r.frames.last!, "stroke \(SyntheticInk.corpus[i].name) jumps at lift")
            // The stroke ends at the last sample (or one within the dedupe step of it) and starts at the first.
            let end = s.events.last!
            #expect(hypot(stroke.points.last!.x - end.x, stroke.points.last!.y - end.y) < StrokeBuilder.minimumStep)
            #expect(stroke.points.first!.x == InkGrid.snappedPosition(s.events.first!.x)
                    && stroke.points.first!.y == InkGrid.snappedPosition(s.events.first!.y))
        }
    }

    @Test func noJumpAtPenLiftWithPredictionAndUpdates() {
        // A recording as the app writes it: coalesced samples and predictions per frame, late force updates.
        let base = SyntheticInk.corpus[3].samples   // the fast zigzag
        var events: [InkRecording.Event] = []
        var frame = 0
        var i = 0
        while i < base.count {
            let handled = 1000 + Double(frame) / 120
            let chunk = base[i..<min(i + 2, base.count)]
            let last = chunk.endIndex == base.count
            for (k, s) in chunk.enumerated() {
                let phase = i == 0 && k == 0 ? "began" : (last ? "ended" : "moved")
                events.append(.init(kind: .sample, phase: phase, handledAt: handled, t: s.t, x: s.x, y: s.y,
                                    force: 0.5, estimationIndex: i + k, expects: ["force"]))
            }
            if !last {
                let s = chunk.last!
                for p in 1...3 {
                    events.append(.init(kind: .predicted, phase: "moved", handledAt: handled, t: s.t + Double(p) / 240,
                                        x: s.x + Double(p) * 1.5, y: s.y + Double(p)))
                }
            }
            if i >= 2 {
                events.append(.init(kind: .update, phase: "moved", handledAt: handled + 0.001, t: base[i - 2].t,
                                    x: base[i - 2].x, y: base[i - 2].y, force: 1.25, estimationIndex: i - 2))
            }
            i += chunk.count
            frame += 1
        }
        let s = InkRecording.Stroke(tool: "ballPen", width: 0.6, rgba: [0, 0, 0, 1], stabilization: 0.2,
                                    touchType: "pencil", events: events)
        let r = InkReplayer.replay(s)
        let stroke = try! #require(r.stroke)
        // Same geometry as the last frame (a force update that came after it changes only force).
        #expect(stroke.points.map { [$0.x, $0.y, $0.r, $0.t] } == r.frames.last!.map { [$0.x, $0.y, $0.r, $0.t] })
        #expect(stroke.points.last!.x == InkGrid.snappedPosition(base.last!.x))
        // Earlier frames showed a predicted tail beyond the committed line (points on the ink file's grid, InkGrid).
        let predictedX = Set(events.filter { $0.kind == .predicted }.map { InkGrid.snappedPosition($0.x) })
        #expect(r.frames.dropLast().contains { predictedX.contains($0.last!.x) })
        let predictedXY = Set(events.filter { $0.kind == .predicted }.map { [InkGrid.snappedPosition($0.x), InkGrid.snappedPosition($0.y)] })
        #expect(!stroke.points.contains { p in predictedXY.contains([p.x, p.y]) && !base.contains(where: { InkGrid.snappedPosition($0.x) == p.x }) })
        // The late force updates are not visible in a ball pen stroke, which keeps no force (InkGrid.pose).
        // Through JSON and back the replay is the same.
        let back = try! InkRecording.decode(InkRecording(device: "t", pageScale: 1, strokes: [s]).encoded())
        #expect(InkReplayer.replay(back.strokes[0]).stroke == stroke)
    }

    /// The live pieces (frozen plus the open tail's fit) at the last event are exactly the finished
    /// stroke's pieces as the finished layer fits them from scratch, so nothing moves at lift; frozen
    /// pieces never change while the stroke grows. Corpus strokes fed in frames of 1 to 4 samples, with
    /// a predicted tail between frames and late force updates.
    @Test func livePiecesAtLiftAreTheFinishedStrokesPieces() {
        for (k, item) in SyntheticInk.corpus.enumerated() {
            for stabilization in [0.0, 0.5] {
                var b = StrokeBuilder(style: StrokeStyle(tool: .ballPen, color: .inkBlack, width: 0.6,
                                                         stabilization: stabilization))
                var tail = QuadFitter.Tail(), pieces: [QuadSegment] = []
                var seen: [QuadSegment] = []
                var i = 0
                while i < item.samples.count {
                    let chunk = Array(item.samples[i..<min(i + 1 + (i + k) % 4, item.samples.count)])
                    b.add(chunk, estimationIndex: chunk.indices.map { i + $0 })
                    if i >= 3 { b.update(estimationIndex: i - 3, force: 0.4, altitude: nil, azimuth: nil) }
                    i += chunk.count
                    if i < item.samples.count, let s = chunk.last {
                        b.setPredicted([InkSample(x: s.x + 0.7, y: s.y + 0.2, t: s.t + 0.004),
                                        InkSample(x: s.x + 1.4, y: s.y + 0.5, t: s.t + 0.008)])
                    }
                    // Frozen pieces only grow.
                    #expect(Array(b.frozenSegments.prefix(seen.count)) == seen, "\(item.name) frozen piece changed")
                    seen = b.frozenSegments
                    b.liveTail(into: &tail)
                    tail.fit(into: &pieces)
                    // What a frame shows is the from-scratch fit of the live points.
                    #expect(b.frozenSegments + pieces == QuadFitter.segments(b.livePoints()), "\(item.name) frame \(i)")
                }
                b.liveTail(into: &tail, includePrediction: false)
                tail.fit(into: &pieces)
                let stroke = try! #require(b.finish())
                #expect(b.frozenSegments + pieces == stroke.segments, "\(item.name) moves at lift")
                #expect(stroke.segments == QuadFitter.segments(stroke.points))
            }
        }
    }

    /// Adding a sample to a long stroke touches only the newest points: the settled count follows the
    /// stroke and the tail's input stays bounded (rule 16).
    @Test func tailInputStaysBounded() {
        var b = StrokeBuilder(style: style)
        var tail = QuadFitter.Tail()
        var largest = 0
        for (k, s) in samples(4000, dx: 0.3, y: { i in 100 + 15 * sin(Double(i) / 25) }).enumerated() {
            b.add([s])
            b.liveTail(into: &tail)
            largest = max(largest, tail.points.count)
            #expect(b.settled == max(0, b.body.count - b.settleCount), "sample \(k)")
        }
        #expect(largest <= QuadFitter.maxPoints + b.settleCount + 2, "tail input grew to \(largest) points")
    }

    @Test func cancelledStrokeHasNoResult() {
        var s = SyntheticInk.recording().strokes[0]
        s.events[s.events.count - 1].phase = "cancelled"
        #expect(InkReplayer.replay(s).stroke == nil)
    }
}
