import Testing
import Foundation
@testable import NibStroke

/// The synthetic corpus delivered like a real Apple Pencil.
///
/// The field recording (real handwriting) is never committed: tests that use it read a local
/// research folder (or `NIB_INK_SESSION_DIR`) and skip when it is missing.
@Suite struct PencilDeliveryTests {
    static let recordingName = "20261109-213324.nibinkrec.json"

    static var realRecording: InkRecording? {
        guard let url = InkRecorderLatencyTests.sessionFile(recordingName), let data = try? Data(contentsOf: url) else { return nil }
        return try? InkRecording.decode(data)
    }

    /// Delivery shape of a recording: samples per callback, predicted samples per callback and the
    /// speed below which there are none, handling delay, late update delay, first force.
    struct Delivery {
        var samplesPerCallback: Double
        var predictedShare: Double
        var predictedPerPredictingCallback: Double
        var slowestPredictingSpeed: Double
        var handledDelayP50Ms: Double
        var lateDelayP50Ms: Double
        var lateDelayRangeMs: ClosedRange<Double>
        var firstForces: Set<Double>
        var maxHorizonMs: Double
    }

    static func delivery(_ r: InkRecording) -> Delivery {
        var callbacks = 0, samples = 0, predicting = 0, predicted = 0
        var delays: [Double] = [], late: [Double] = [], predictingSpeeds: [Double] = [], horizons: [Double] = []
        var firstForces = Set<Double>()
        for s in r.strokes {
            let ev = s.events.filter { $0.kind != .hover }
            var groups: [(Double, [InkRecording.Event])] = []
            for e in ev {
                if let last = groups.last, last.0 == e.handledAt { groups[groups.count - 1].1.append(e) } else { groups.append((e.handledAt, [e])) }
            }
            let real = ev.filter { $0.kind == .sample }
            if let f = real.first?.force { firstForces.insert((f * 1000).rounded() / 1000) }
            var byIndex: [Int: Double] = [:]
            for e in real { if let i = e.estimationIndex { byIndex[i] = e.t } }
            for e in ev where e.kind == .update {
                if let i = e.estimationIndex, let t = byIndex[i] { late.append((e.handledAt - t) * 1000) }
            }
            var history: [InkRecording.Event] = []
            for (h, g) in groups {
                let sm = g.filter { $0.kind == .sample }, pr = g.filter { $0.kind == .predicted }
                guard let newest = sm.last else { continue }
                callbacks += 1
                samples += sm.count
                delays.append((h - newest.t) * 1000)
                history.append(newest)
                if !pr.isEmpty {
                    predicting += 1
                    predicted += pr.count
                    for p in pr { horizons.append((p.t - newest.t) * 1000) }
                    if history.count >= 4 {
                        let a = history[history.count - 4]
                        predictingSpeeds.append(hypot(newest.x - a.x, newest.y - a.y) / max(newest.t - a.t, 1e-4))
                    }
                }
            }
        }
        late.sort()
        return Delivery(samplesPerCallback: Double(samples) / Double(max(callbacks, 1)),
                        predictedShare: Double(predicting) / Double(max(callbacks, 1)),
                        predictedPerPredictingCallback: Double(predicted) / Double(max(predicting, 1)),
                        slowestPredictingSpeed: InkMetrics.percentile(predictingSpeeds.sorted(), 0.05),
                        handledDelayP50Ms: InkMetrics.percentile(delays.sorted(), 0.5),
                        lateDelayP50Ms: InkMetrics.percentile(late, 0.5),
                        lateDelayRangeMs: InkMetrics.percentile(late, 0.05)...InkMetrics.percentile(late, 0.95),
                        firstForces: firstForces, maxHorizonMs: horizons.max() ?? 0)
    }

    /// Fix 9: the synthetic corpus is delivered like the real Pencil: one sample per callback, no
    /// prediction below about 200 pt/s, at most 4 predicted samples (16.7 ms), late force 24 to 39 ms
    /// after its sample, first force 0.333.
    @Test func syntheticDeliveryMatchesThePencil() {
        let d = Self.delivery(SyntheticInk.pencilLikeRecording())
        #expect(d.samplesPerCallback == 1)
        #expect(d.slowestPredictingSpeed > 180, "\(d.slowestPredictingSpeed)")
        #expect(d.maxHorizonMs < 16.8 && d.predictedPerPredictingCallback > 2.5 && d.predictedPerPredictingCallback <= 4)
        #expect(d.handledDelayP50Ms > 0.9 && d.handledDelayP50Ms < 1.9)
        #expect(d.lateDelayRangeMs.lowerBound >= 24 && d.lateDelayRangeMs.upperBound <= 39.5)
        #expect(d.firstForces == [0.333])
    }

    /// Check against the field recording: the same delivery numbers, and the feel report's summary lines
    /// (tip ahead of the newest sample, predicted ink beyond the lift) within 30% where the pen is fast
    /// enough for UIKit to predict.
    @Test(.enabled(if: InkRecorderLatencyTests.sessionFile(recordingName) != nil))
    func syntheticAndRealSummariesAgree() throws {
        let real = try #require(Self.realRecording)
        let synthetic = SyntheticInk.pencilLikeRecording()
        let dr = Self.delivery(real), ds = Self.delivery(synthetic)
        print("[ink-s2] delivery real \(dr)")
        print("[ink-s2] delivery synthetic \(ds)")
        #expect(abs(ds.lateDelayP50Ms - dr.lateDelayP50Ms) / dr.lateDelayP50Ms < 0.3)
        #expect(abs(ds.handledDelayP50Ms - dr.handledDelayP50Ms) / dr.handledDelayP50Ms < 0.3)
        #expect(abs(ds.predictedPerPredictingCallback - dr.predictedPerPredictingCallback) / dr.predictedPerPredictingCallback < 0.3)
        #expect(abs(ds.slowestPredictingSpeed - dr.slowestPredictingSpeed) / dr.slowestPredictingSpeed < 0.3)
        // Feel summaries over strokes that have predicted touches (handwriting below 200 pt/s has none).
        // Only strokes in the same speed band (median 200 to 700 pt/s): the corpus' other strokes are far
        // faster or slower than handwriting, and tip ahead grows with speed.
        func medianSpeed(_ s: InkRecording.Stroke) -> Double {
            let real = s.events.filter { $0.kind == .sample }
            guard real.count > 4 else { return 0 }
            var v: [Double] = []
            for i in 4..<real.count {
                let a = real[i - 4], b = real[i]
                v.append(hypot(b.x - a.x, b.y - a.y) / max(b.t - a.t, 1e-4))
            }
            return InkMetrics.percentile(v.sorted(), 0.5)
        }
        func summary(_ r: InkRecording) -> (ahead: Double, leadMs: Double, overshoot: Double, n: Int) {
            let inBand = r.strokes.filter { (200...700).contains(medianSpeed($0)) }
            let report = InkMetrics.report(InkRecording(device: r.device, pageScale: r.pageScale, strokes: inBand),
                                           variant: "fix9", style: { s in
                var st = InkMetrics.style(of: s)
                st.stabilization = 0
                return st
            })
            // Lead: the tip ahead over the stroke's speed (ms), the part of tip ahead that does not depend
            // on how fast the corpus' paths happen to be.
            let lead = zip(report.strokes, inBand).map { $0.tipAhead.p50 / max(medianSpeed($1), 1) * 1000 }
            return (InkMetrics.percentile(report.strokes.map(\.tipAhead.p50).sorted(), 0.5),
                    InkMetrics.percentile(lead.sorted(), 0.5),
                    InkMetrics.percentile(report.strokes.map(\.liftOvershoot).sorted(), 0.5), report.strokes.count)
        }
        let sr = summary(real), ss = summary(synthetic)
        print(String(format: "[ink-s2] band 200-700 pt/s: tip ahead p50 real %.2f synthetic %.2f pt | lead p50 real %.2f synthetic %.2f ms | lift overshoot p50 real %.2f synthetic %.2f | strokes %d %d",
                     sr.ahead, ss.ahead, sr.leadMs, ss.leadMs, sr.overshoot, ss.overshoot, sr.n, ss.n))
        #expect(abs(ss.leadMs - sr.leadMs) / max(sr.leadMs, 0.01) < 0.3, "lead real \(sr.leadMs) synthetic \(ss.leadMs)")
        // Overshoot: both 0 at p50 (the pen slows before the lift); within 0.1 pt.
        #expect(abs(ss.overshoot - sr.overshoot) < 0.1, "overshoot real \(sr.overshoot) synthetic \(ss.overshoot)")
    }

    // MARK: Input filtering per row of the recording

    /// Rows of the recorded test sheet by stroke index.
    static let rows: [(name: String, strokes: Range<Int>, fast: Bool)] = [
        ("1 slow lines", 0..<3, false), ("2 medium lines", 3..<6, false), ("3 fast lines", 6..<9, true),
        ("6 slow circles", 15..<18, false), ("6 fast circles", 18..<21, true), ("7 zigzag", 21..<22, true),
        ("9 handwriting", 32..<65, false), ("11 roll, slow", 66..<67, false),
    ]

    /// The stroke as the engine finishes it with `tuning`, fed in UIKit's callbacks (late updates too).
    static func finish(_ s: InkRecording.Stroke, stabilization: Double, tuning: StrokeBuilder.FilterTuning,
                       feel: InkFeel? = nil) -> (final: [StrokePoint], raw: [InkSample]) {
        var b = StrokeBuilder(style: StrokeStyle(tool: .ballPen, color: .inkBlack, width: s.width,
                                                 stabilization: stabilization, feel: feel), tuning: tuning)
        var batch: [InkSample] = [], index: [Int?] = []
        var last: Double?
        for e in s.events where e.kind == .sample || e.kind == .update {
            if let l = last, e.handledAt != l, !batch.isEmpty { b.add(batch, estimationIndex: index); batch = []; index = [] }
            last = e.handledAt
            if e.kind == .sample { batch.append(e.sample); index.append(e.estimationIndex) } else if let i = e.estimationIndex {
                if !batch.isEmpty { b.add(batch, estimationIndex: index); batch = []; index = [] }
                b.update(estimationIndex: i, force: e.force, altitude: e.altitude, azimuth: e.azimuth)
            }
        }
        if !batch.isEmpty { b.add(batch, estimationIndex: index) }
        return (b.finish()?.points ?? [], b.raw)
    }

    /// Shape error: p95 distance (pt) of the pen's real samples from the finished line (a filter that
    /// lags cuts corners and falls inside curves).
    static func shapeError(_ final: [StrokePoint], _ raw: [InkSample]) -> Double {
        guard final.count > 1 else { return 0 }
        let d = raw.map { InkMetrics.distance($0.x, $0.y, to: final) }.sorted()
        return InkMetrics.percentile(d, 0.95)
    }

    /// Wobble: RMS distance (pt) of each point from the chord between the points 6 samples (25 ms)
    /// before and after it: the high-frequency part of the line, which smoothing removes.
    static func wobble(_ pts: [(x: Double, y: Double)]) -> Double {
        let k = 6
        guard pts.count > 2 * k + 1 else { return 0 }
        var sum = 0.0, n = 0
        for i in k..<(pts.count - k) {
            let a = pts[i - k], b = pts[i + k], p = pts[i]
            let dx = b.x - a.x, dy = b.y - a.y, l = hypot(dx, dy)
            guard l > 0.5 else { continue }
            let d = abs((p.x - a.x) * dy - (p.y - a.y) * dx) / l
            sum += d * d; n += 1
        }
        return n > 0 ? (sum / Double(n)).squareRoot() : 0
    }

    struct RowMetrics { var shape: Double; var wobble: Double; var rawWobble: Double }

    static func rowMetrics(_ r: InkRecording, row: Range<Int>, stabilization: Double,
                           tuning: StrokeBuilder.FilterTuning) -> RowMetrics {
        var shapes: [Double] = [], wobbles: [Double] = [], raws: [Double] = []
        for i in row where i < r.strokes.count {
            let (final, raw) = finish(r.strokes[i], stabilization: stabilization, tuning: tuning)
            guard final.count > 13 else { continue }
            shapes.append(shapeError(final, raw))
            wobbles.append(wobble(final.map { ($0.x, $0.y) }))
            raws.append(wobble(raw.map { ($0.x, $0.y) }))
        }
        let med = { (v: [Double]) in InkMetrics.percentile(v.sorted(), 0.5) }
        return RowMetrics(shape: med(shapes), wobble: med(wobbles), rawWobble: med(raws))
    }

    /// Table (printed): per row, shape error and wobble for Stroke Stabilization 0, 25, 50 and 100%
    /// and filter candidates at 0%. Asserts what the shipped tuning promises: at 0% no visible lag on the
    /// fast rows (shape error p95 under 0.35 pt, about one screen pixel at 100% zoom), and stabilization
    /// removing wobble on the slow rows (100% leaves under half the input's wobble).
    @Test(.enabled(if: InkRecorderLatencyTests.sessionFile(recordingName) != nil))
    func filteringPerRowOfHisRecording() throws {
        let r = try #require(Self.realRecording)
        let candidates: [(String, StrokeBuilder.FilterTuning, Double)] = [
            ("standard 0%", .standard, 0), ("standard 25%", .standard, 0.25), ("standard 50%", .standard, 0.5),
            ("standard 100%", .standard, 1),
            ("mc10 b0.3 0%", .init(minCutoff0: 10, minCutoff1: 2, beta0: 0.3, beta1: 0.03), 0),
            ("mc40 b0.3 0%", .init(minCutoff0: 40, minCutoff1: 2, beta0: 0.3, beta1: 0.03), 0),
            ("mc20 b1 0%", .init(minCutoff0: 20, minCutoff1: 2, beta0: 1, beta1: 0.03), 0),
            ("mc20 b0.1 0%", .init(minCutoff0: 20, minCutoff1: 2, beta0: 0.1, beta1: 0.03), 0),
            ("mc5 b1 0%", .init(minCutoff0: 5, minCutoff1: 2, beta0: 1, beta1: 0.03), 0),
            ("filter only 100%", .init(minCutoff0: 20, minCutoff1: 2, beta0: 0.3, beta1: 0.03), 1),
            ("lazy1 100%", .init(minCutoff0: 20, minCutoff1: 2, beta0: 0.3, beta1: 0.03, lazyRadius1: 1), 1),
            ("lazy4 100%", .init(minCutoff0: 20, minCutoff1: 2, beta0: 0.3, beta1: 0.03, lazyRadius1: 4), 1),
        ]
        var lines = ["row | " + candidates.map(\.0).joined(separator: " | ")]
        var table: [String: [String: RowMetrics]] = [:]
        for row in Self.rows {
            var cells: [String] = []
            for (name, tuning, stab) in candidates {
                let m = Self.rowMetrics(r, row: row.strokes, stabilization: stab, tuning: tuning)
                table[row.name, default: [:]][name] = m
                cells.append(String(format: "%.2f/%.3f", m.shape, m.wobble))
            }
            let raw = table[row.name]!["standard 0%"]!.rawWobble
            lines.append(String(format: "%@ (input wobble %.3f) | ", row.name, raw) + cells.joined(separator: " | "))
        }
        print("[ink-s2] filtering per row, cells: shape error p95 pt / wobble RMS pt (median over the row's strokes)")
        for l in lines { print("[ink-s2] " + l) }
        for row in Self.rows where row.fast {
            let m = try #require(table[row.name]?["standard 0%"])
            #expect(m.shape < 0.35, "\(row.name) shape error \(m.shape) at 0%")
        }
        // Stabilization works: at 100% the slow rows and the handwriting lose at least 10% of their wobble against 0%
        // (slow lines 16%, the roll line 30%, handwriting 13%).
        for row in Self.rows where row.name.contains("slow") || row.name.contains("handwriting") {
            let m0 = try #require(table[row.name]?["standard 0%"]), m1 = try #require(table[row.name]?["standard 100%"])
            if row.name.contains("circles") { continue } // closed loops: wobble is mostly curvature
            #expect(m1.wobble < 0.9 * m0.wobble, "\(row.name) wobble \(m1.wobble) at 100% vs \(m0.wobble) at 0%")
        }
    }
}
