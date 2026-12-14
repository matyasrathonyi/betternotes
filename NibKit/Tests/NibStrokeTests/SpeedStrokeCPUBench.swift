import Darwin
import Foundation
import NibStroke
import Testing

// Stroke engine CPU benchmark. Skipped unless NIB_SPEED_BENCH=1.
// Counts retired instructions of the measuring thread (`thread_selfcounts`, Apple Silicon fixed counters, as
// probe 02 did), which do not move with machine load, plus thread CPU time, which does.
// New benchmark: LiveBudgetTests and EnginePerfTests are unchanged.

@_silgen_name("thread_selfcounts")
private func speedThreadSelfcounts(_ type: Int32, _ buf: UnsafeMutableRawPointer, _ nbytes: Int) -> Int32

private enum StrokeBench {
    static let enabled = ProcessInfo.processInfo.environment["NIB_SPEED_BENCH"] == "1"

    static var configuration: String {
        #if DEBUG
        "debug"
        #else
        "release"
        #endif
    }

    static var host: String {
        var buf = [CChar](repeating: 0, count: 256)
        gethostname(&buf, buf.count)
        let name = String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return name.split(separator: ".").first.map(String.init) ?? name
    }

    static func load1() -> Double {
        var l = [Double](repeating: 0, count: 3)
        return getloadavg(&l, 3) == 3 ? l[0] : -1
    }

    static func emit(_ name: String, _ value: Double, _ unit: String, load: Double, extra: [String: Any] = [:]) {
        var o: [String: Any] = [
            "name": name, "value": value.isFinite ? (value * 1000).rounded() / 1000 : -1, "unit": unit,
            "host": host, "configuration": configuration, "load1": (load * 100).rounded() / 100,
            "date": ISO8601DateFormatter().string(from: Date()),
        ]
        if let label = ProcessInfo.processInfo.environment["NIB_SPEED_BENCH_LABEL"], !label.isEmpty { o["label"] = label }
        for (k, v) in extra { o[k] = v }
        guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]) else { return }
        print("NIBBENCH " + String(decoding: d, as: UTF8.self))
    }

    /// This thread's retired instructions, nil when the counters are not readable (not Apple silicon, sandbox).
    @inline(never) static func instructions() -> UInt64? {
        var b: (UInt64, UInt64) = (0, 0)
        let r = withUnsafeMutableBytes(of: &b) { speedThreadSelfcounts(1, $0.baseAddress!, 16) }
        return r == 0 ? b.0 : nil
    }

    @inline(__always) static func cpuNs() -> UInt64 { clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) }

    static func median<C: Collection>(_ v: C) -> Double where C.Element == Double {
        let s = v.sorted()
        return s.isEmpty ? .nan : s[s.count / 2]
    }

    /// Runs `body` on its own thread at user-interactive QoS (P cores on M1, as the probe did) and waits.
    static func onThread(_ body: @escaping @Sendable () -> Void) {
        let done = DispatchSemaphore(value: 0)
        let t = Thread { body(); done.signal() }
        t.qualityOfService = .userInteractive
        t.start()
        done.wait()
    }

    /// 240 Hz handwriting-like input (probe 02's generator).
    static func handwriting(_ n: Int, force: Bool) -> [InkSample] {
        (0..<n).map { i in
            let u = Double(i) / 240
            return InkSample(x: 50 + 25 * u + 3 * sin(u * 23), y: 100 + 4 * sin(u * 17) + 2 * cos(u * 41), t: 100 + u,
                             force: force ? 0.65 + 0.3 * sin(u * 7) : 0, altitude: 1.0, azimuth: 0.5)
        }
    }
}

private struct EventCost: Sendable {
    var ns: [Double] = []
    var instr: [Double] = []
}

/// One tool configuration as the app ships it (App/Ink/InkEngine.swift `tuning(for:pageWidth:)`).
struct SpeedPenCase: Sendable, CustomTestStringConvertible {
    let name: String
    let tool: EngineTool
    let width: Double
    let feel: Bool
    let lateForce: Bool
    let tuning: @Sendable () -> StrokeBuilder.FilterTuning
    var testDescription: String { name }

    static let all: [SpeedPenCase] = [
        SpeedPenCase(name: "ball.standard", tool: .ballPen, width: 0.9, feel: false, lateForce: false) { .standard },
        SpeedPenCase(name: "ball.tunedBallPen", tool: .ballPen, width: 3.43, feel: false, lateForce: false) { .tunedBallPen(pageWidth: 612) },
        SpeedPenCase(name: "fountain.tunedFountainPen.lateForce", tool: .fountainPen, width: 3.43, feel: true, lateForce: true) { .tunedFountainPen(pageWidth: 612) },
        SpeedPenCase(name: "brush.tunedBrushPen.lateForce", tool: .brushPen, width: 3.43, feel: true, lateForce: true) { .tunedBrushPen(pageWidth: 612) },
        SpeedPenCase(name: "highlighter.standard", tool: .highlighter, width: 12, feel: false, lateForce: false) { .standard },
    ]
}

@Suite(.serialized, .enabled(if: StrokeBench.enabled, "set NIB_SPEED_BENCH=1"))
struct SpeedStrokeCPUBench {
    static let events = 6000
    static let early = 500..<1000

    /// Per-event cost of the live pen path (probe 02 [2]: add, late force update, prediction, frozen copy,
    /// live tail fit) early in a long stroke versus its last 500 events. A ratio above 1 means the cost per
    /// sample grows with the stroke.
    @Test(arguments: SpeedPenCase.all) func penEventCost(_ c: SpeedPenCase) {
        let load = StrokeBench.load1()
        let n = Self.events
        nonisolated(unsafe) var cost = EventCost()
        StrokeBench.onThread {
            let input = StrokeBench.handwriting(n, force: c.lateForce || c.feel)
            let style = StrokeStyle(tool: c.tool, color: .inkBlack, width: c.width, feel: c.feel ? InkFeel() : nil)
            var b = StrokeBuilder(style: style, tuning: c.tuning())
            var tail = QuadFitter.Tail(capacity: 128)
            var pieces: [QuadSegment] = []; pieces.reserveCapacity(128)
            var frozenCopy: [QuadSegment] = []; frozenCopy.reserveCapacity(512)
            var e = EventCost()
            e.ns.reserveCapacity(n); e.instr.reserveCapacity(n)
            for (i, s) in input.enumerated() {
                let k0 = StrokeBench.instructions(), t0 = StrokeBench.cpuNs()
                b.add([s], estimationIndex: [i])
                if c.lateForce, i >= 8 {
                    b.update(estimationIndex: i - 8, force: input[i - 8].force * 1.4, altitude: nil, azimuth: nil)
                }
                b.setPredicted([InkSample(x: s.x + 0.5, y: s.y, t: s.t + 0.004, force: s.force)])
                let f = b.frozenSegments
                if f.count > frozenCopy.count { frozenCopy.append(contentsOf: f[frozenCopy.count...]) }
                b.liveTail(into: &tail)
                tail.fit(into: &pieces)
                let t1 = StrokeBench.cpuNs(), k1 = StrokeBench.instructions()
                e.ns.append(Double(t1 - t0))
                if let k0, let k1 { e.instr.append(Double(k1 - k0)) }
            }
            cost = e
        }
        report("stroke.pen.\(c.name)", cost, load: load)
    }

    /// The app's pencil branch per event (probe 02 [2] pencil: livePoints, settled tail copy, the live stamper's update;
    /// graphite since the particle look was removed).
    @Test func pencilEventCost() {
        let load = StrokeBench.load1()
        let n = Self.events
        nonisolated(unsafe) var cost = EventCost()
        nonisolated(unsafe) var update: [Double] = []
        nonisolated(unsafe) var stamps = 0
        StrokeBench.onThread {
            let input = StrokeBench.handwriting(n, force: true)
            let style = StrokeStyle(tool: .pencil, color: .inkBlack, width: PencilGrain.lineWidth(slot: 1.0), stabilization: 0)
            var b = StrokeBuilder(style: style, tuning: .standard)
            var live = GraphiteLive(width: style.width, pageWidth: 612)
            var points: [StrokePoint] = [], settledTail: [StrokePoint] = []
            var e = EventCost(); var up: [Double] = []
            for s in input {
                let k0 = StrokeBench.instructions(), t0 = StrokeBench.cpuNs()
                b.add([s])
                b.setPredicted([InkSample(x: s.x + 0.5, y: s.y, t: s.t + 0.004, force: s.force)])
                b.livePoints(into: &points, includePrediction: false)
                let settled = min(max(0, b.body.count - b.settleCount), points.count)
                settledTail.removeAll(keepingCapacity: true)
                settledTail.append(contentsOf: points[settled...])
                let ku = StrokeBench.instructions()
                _ = live.update(body: b.body, settleCount: b.settleCount, tail: settledTail + b.predicted)
                let t1 = StrokeBench.cpuNs(), k1 = StrokeBench.instructions()
                e.ns.append(Double(t1 - t0))
                if let k0, let k1 { e.instr.append(Double(k1 - k0)) }
                if let ku, let k1 { up.append(Double(k1 - ku)) }
            }
            cost = e; update = up; stamps = live.stamps.count
        }
        report("stroke.pencil.live", cost, load: load, extra: ["stampsAtEnd": stamps])
        if !update.isEmpty {
            let tag: [String: Any] = ["events": n, "part": "GraphiteLive.update"]
            StrokeBench.emit("stroke.pencil.live.update.instr.early.p50", StrokeBench.median(update[Self.early]), "instructions", load: load, extra: tag)
            StrokeBench.emit("stroke.pencil.live.update.instr.late.p50", StrokeBench.median(update[(n - 500)...]), "instructions", load: load, extra: tag)
        }
    }

    /// Finished pencil stroke stamping (`GraphiteEntry(stroke:)`, run per pencil stroke a surface has no stamps for:
    /// off the main thread at page open, on it for a stroke a change made): cost per stamp (probe 02 [3b]).
    @Test(arguments: [240, 1200, 4800]) func pencilStampCost(samples len: Int) {
        let load = StrokeBench.load1()
        nonisolated(unsafe) var ns: [Double] = [], instr: [Double] = []
        nonisolated(unsafe) var stamps = 0, points = 0
        StrokeBench.onThread {
            let style = StrokeStyle(tool: .pencil, color: .inkBlack, width: PencilGrain.lineWidth(slot: 1.0))
            var b = StrokeBuilder(style: style, tuning: .standard)
            b.add(StrokeBench.handwriting(len, force: true))
            let s = b.finish()!
            points = s.points.count
            for _ in 0..<9 {
                let k0 = StrokeBench.instructions(), t0 = StrokeBench.cpuNs()
                stamps = GraphiteEntry(stroke: s, pageWidth: 612).stamps.count
                let t1 = StrokeBench.cpuNs(), k1 = StrokeBench.instructions()
                ns.append(Double(t1 - t0))
                if let k0, let k1 { instr.append(Double(k1 - k0)) }
            }
        }
        let per = Double(max(stamps, 1))
        let tag: [String: Any] = ["samples": len, "points": points, "stamps": stamps, "repeats": 9]
        StrokeBench.emit("stroke.pencil.stamp.cpu.perStamp.p50", StrokeBench.median(ns) / per, "ns", load: load, extra: tag)
        if instr.isEmpty {
            StrokeBench.emit("stroke.pencil.stamp.instr.unavailable", 0, "none", load: load, extra: tag)
        } else {
            StrokeBench.emit("stroke.pencil.stamp.instr.perStamp.p50", StrokeBench.median(instr) / per, "instructions", load: load, extra: tag)
        }
    }

    private func report(_ name: String, _ c: EventCost, load: Double, extra: [String: Any] = [:]) {
        let n = c.ns.count
        guard n >= 1000 else { return }
        var tag = extra
        tag["events"] = n
        tag["early"] = "\(Self.early.lowerBound)..<\(Self.early.upperBound)"
        tag["late"] = "last 500"
        let nsEarly = StrokeBench.median(c.ns[Self.early]), nsLate = StrokeBench.median(c.ns[(n - 500)...])
        StrokeBench.emit("\(name).cpu.early.p50", nsEarly, "ns", load: load, extra: tag)
        StrokeBench.emit("\(name).cpu.late.p50", nsLate, "ns", load: load, extra: tag)
        guard c.instr.count == n else {
            StrokeBench.emit("\(name).instr.unavailable", 0, "none", load: load,
                             extra: tag.merging(["reason": "thread_selfcounts failed"]) { a, _ in a })
            return
        }
        let iEarly = StrokeBench.median(c.instr[Self.early]), iLate = StrokeBench.median(c.instr[(n - 500)...])
        StrokeBench.emit("\(name).instr.early.p50", iEarly, "instructions", load: load, extra: tag)
        StrokeBench.emit("\(name).instr.late.p50", iLate, "instructions", load: load, extra: tag)
        StrokeBench.emit("\(name).instr.lateOverEarly", iLate / iEarly, "ratio", load: load, extra: tag)
    }
}
