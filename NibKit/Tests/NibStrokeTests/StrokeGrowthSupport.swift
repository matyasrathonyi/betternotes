import Darwin
import Foundation
import Testing
@testable import NibStroke

// The live stroke's per-event cost, counted in retired
// instructions of the measuring thread instead of time. Instruction counts do not move with core type, clock,
// machine load or other suites running in the same process; the opt-in `SpeedStrokeCPUBench` uses the same
// counter.

@_silgen_name("thread_selfcounts")
private func strokeGrowthThreadSelfcounts(_ type: Int32, _ buf: UnsafeMutableRawPointer, _ nbytes: Int) -> Int32

enum StrokeGrowth {
    /// Late events may cost at most this much more than early events of the same stroke.
    static let limit = 1.05
    /// One long stroke of 13 input periods: 6,240 events (26 s at 240 Hz). Early = the second period (events
    /// 480 to 959, after the start-up), late = the last period (events 5,760 to 6,239): same input, 5,280 events apart.
    static let events = 13 * period
    static let early = period..<(2 * period)
    static let lateCount = period

    /// This thread's retired instructions (Apple silicon fixed counters), nil where they cannot be read.
    @inline(never) static func instructions() -> UInt64? {
        var b: (UInt64, UInt64) = (0, 0)
        let r = withUnsafeMutableBytes(of: &b) { strokeGrowthThreadSelfcounts(1, $0.baseAddress!, 16) }
        return r == 0 ? b.0 : nil
    }

    static let countersAvailable: Bool = instructions() != nil

    /// A pen as the app configures it by default (App/Ink/InkEngine.swift `style(for:)` and
    /// `tuning(for:pageWidth:)`, ToolState's default presets at the middle slot, stabilization 0, page 612 pt).
    struct Pen: Sendable, CustomTestStringConvertible {
        let name: String
        let style: StrokeStyle
        let tuning: StrokeBuilder.FilterTuning
        /// The change that removes this pen's growth while it still grows (a known issue until then).
        var knownIssue: String? = nil
        /// The growth shows only in optimized builds: in a debug build the guard runs plainly for this pen.
        var knownIssueOnlyOptimized = false
        var testDescription: String { name }
        var knownIssueApplies: Bool { knownIssue != nil && (optimized || !knownIssueOnlyOptimized) }
    }

    static var optimized: Bool {
        #if DEBUG
        false
        #else
        true
        #endif
    }

    static let black = InkColor.inkBlack

    /// Every live branch the app ships. Every pen gets late force and angle updates 8 samples behind, as the
    /// Pencil sends them (App/Ink/InkInputRecognizer.swift `update(estimationIndex:...)` for every tool).
    static let pens: [Pen] = [
        // Default ball pen (ballTuning .tunedBallPen).
        Pen(name: "ball.tunedBallPen", style: StrokeStyle(tool: .ballPen, color: black,
            width: SlotWidths.ballPenWidth(slotPoints: 2.7)), tuning: .tunedBallPen(pageWidth: 612)),
        // Ball pen with ballTuning .legacy: the `.standard` tuning the test guarded before T8.
        Pen(name: "ball.standard", style: StrokeStyle(tool: .ballPen, color: black, width: 0.9),
            tuning: .standard),
        Pen(name: "highlighter.standard", style: StrokeStyle(tool: .highlighter, color: black,
            width: HighlighterInk.lineWidth(slot: 18)), tuning: .standard),
        Pen(name: "fountain.tunedFountainPen", style: StrokeStyle(tool: .fountainPen, color: black,
            width: SlotWidths.pressurePenWidth(.fountain, slotPoints: 2.7), feel: InkFeel(tipFlatness: 1.0 / 3)),
            tuning: .tunedFountainPen(pageWidth: 612),
            knownIssue: "P15: each late force update scans every control point of the stroke (gnRerun)"),
        Pen(name: "brush.tunedBrushPen", style: StrokeStyle(tool: .brushPen, color: black,
            width: SlotWidths.pressurePenWidth(.brush, slotPoints: 2.7)),
            tuning: .tunedBrushPen(pageWidth: 612),
            knownIssue: "P15: each late force update scans every control point of the stroke (gnRerun)"),
        // The pencil is graphite (this measured the particle look's live stamper before).
        // Its live update copies the whole stroke every event too: `GraphiteStamper.preview` copies the walker's node
        // array, `GraphiteLive.rechunk` the chunk list. 1.235 x late over early in a debug build on the M1, so a known
        // issue in debug and release builds alike.
        Pen(name: "pencil.live", style: StrokeStyle(tool: .pencil, color: black,
            width: PencilGrain.lineWidth(slot: 4), stabilization: 0), tuning: .standard,
            knownIssue: "P14: the graphite live update copies the whole stroke every event (preview and rechunk)"),
    ]

    /// 240 Hz handwriting-like input with force and angles that repeats exactly every `period` events (2 s;
    /// frequencies near LiveBudgetTests.handwriting's 23, 17 and 41 rad/s, rounded to whole cycles per 2 s), so
    /// the early and the late window see the same shapes and differ only in how long the stroke already is.
    static let period = 480
    static func handwriting(_ n: Int) -> [InkSample] {
        let w = 2 * Double.pi / (Double(period) / 240)
        return (0..<n).map { i in
            let u = Double(i) / 240
            return InkSample(x: 50 + 25 * u + 3 * sin(u * 7 * w), y: 100 + 4 * sin(u * 5 * w) + 2 * cos(u * 13 * w), t: 100 + u,
                             force: 0.65 + 0.3 * sin(u * 2 * w), altitude: 1.0, azimuth: 0.5)
        }
    }

    struct Result {
        var early: Double
        var late: Double
        var ratio: Double { late / early }
    }

    static func median(_ v: ArraySlice<Double>) -> Double {
        let s = v.sorted()
        return s[s.count / 2]
    }

    /// Instructions per live event (the work InkSurfaceInk.LiveStroke does per touch event: add the sample,
    /// apply the late update, set the prediction, then copy the new frozen pieces and fit the open tail, or
    /// for the pencil copy the settle window and update the stamps). Nil when the counters cannot be read.
    static func measure(_ pen: Pen) -> Result? {
        guard let cost = perEvent(pen, events: events) else { return nil }
        return Result(early: median(cost[early]), late: median(cost[(events - lateCount)...]))
    }

    /// Retired instructions of each live event of one `n`-event stroke of `pen`.
    static func perEvent(_ pen: Pen, events n: Int) -> [Double]? {
        guard countersAvailable else { return nil }
        let input = handwriting(n)
        var b = StrokeBuilder(style: pen.style, tuning: pen.tuning)
        var tail = QuadFitter.Tail(capacity: 128)
        var fitted: [QuadSegment] = []; fitted.reserveCapacity(128)
        var pieces: [QuadSegment] = []; pieces.reserveCapacity(512)
        var pencil = pen.style.tool == .pencil ? GraphiteLive(width: pen.style.width, pageWidth: 612) : nil
        var points: [StrokePoint] = [], settledTail: [StrokePoint] = []
        var cost: [Double] = []; cost.reserveCapacity(n)
        for (i, s) in input.enumerated() {
            let k0 = instructions()
            b.add([s], estimationIndex: [i])
            if i >= 8 {
                let u = input[i - 8]
                b.update(estimationIndex: i - 8, force: u.force * 1.1, altitude: u.altitude, azimuth: u.azimuth)
            }
            b.setPredicted([InkSample(x: s.x + 0.5, y: s.y, t: s.t + 0.004, force: s.force, altitude: s.altitude, azimuth: s.azimuth)])
            if pencil != nil {
                b.livePoints(into: &points, includePrediction: false)
                let settled = min(max(0, b.body.count - b.settleCount), points.count)
                settledTail.removeAll(keepingCapacity: true)
                settledTail.append(contentsOf: points[settled...])
                _ = pencil!.update(body: b.body, settleCount: b.settleCount, tail: settledTail + b.predicted)
            } else {
                let f = b.frozenSegments
                if f.count < pieces.count { pieces.removeAll(keepingCapacity: true) }
                if f.count > pieces.count { pieces.append(contentsOf: f[pieces.count...]) }
                b.liveTail(into: &tail)
                tail.fit(into: &fitted)
            }
            let k1 = instructions()
            guard let k0, let k1 else { return nil }
            cost.append(Double(k1 &- k0))
        }
        return cost
    }
}
