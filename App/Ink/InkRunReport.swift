import UIKit
import QuartzCore
import NibStroke

/// Ink metrics: one report file per run, written when the run ends (a replay finishing, or `flush`),
/// to `<Application Support>/Nib/InkRuns/<yyyyMMdd-HHmmss>-<label>.json` with a `.txt` summary next to it, and `[ink] run` lines on stdout. Active whenever `InkLatency` is
/// (`-NibInkTiming`, `-NibInkLatencyProbe`, or Ink Lab > Measure Ink Latency).
///
/// Per stroke and source (`pencilkit`, `engine`, `engine-probe`): touch-to-present per first presented
/// frame, its distribution and the climb within the stroke (`InkMetrics.climb`). Per stroke: the main
/// thread's busy time per run loop iteration while the pen was down (`MainThreadMonitor`), and touch to
/// main thread. Per run: pooled latency and climb per source, main-thread iterations over 8.3 ms,
/// pacer counters (updates, renders, low-latency renders, immediate presentations expected), idle
/// frames and run loop wake-ups after the pen rested, and the app's memory footprint.
@MainActor final class InkRunReport {
    static let shared = InkRunReport()

    struct SourceStroke: Codable {
        var source: String
        var frames: [InkMetrics.LatencyFrame]
        var latency: InkMetrics.Distribution
        var climb: InkMetrics.Climb
    }

    struct StrokeEntry: Codable {
        var stroke: Int
        /// Who drew the stroke: `engine` or `pencilkit`.
        var owner: String?
        var durationMs: Double
        var sources: [SourceStroke]
        var touchToMain: InkMetrics.Distribution
        /// Main-thread busy time per run loop iteration while the pen was down (ms).
        var mainBusy: InkMetrics.Distribution
        var mainOverFrame: Int
        /// The app's footprint and the finished ink's drawable bytes when the stroke's
        /// report was made (MB; the stroke has usually not settled yet: `finishedTextureMB` is the ink
        /// before it).
        var footprintMB: Double?
        var finishedTextureMB: Double?
    }

    /// Memory of a run (MB).
    struct Memory: Codable {
        /// Footprint before the first engine stroke (the editor open, engine idle: what the engine-off
        /// launch also shows) and the largest rise per stroke.
        var footprintBeforeStrokesMB: Double
        var footprintPerStrokeMB: InkMetrics.Distribution
        /// Footprint change from before the first stroke to the end of the run (strokes kept and settled).
        var footprintGrowthMB: Double
        /// Finished-ink drawables at the end and the most seen, and how many page views held them.
        var finishedTextureEndMB: Double
        var finishedTexturePeakMB: Double
        var finishedTextureViews: Int
        /// Budget B6: the visible page's ink render targets at most 32 MB.
        var budgetB6MB: Double
        var budgetB6Pass: Bool
    }

    struct SourceSummary: Codable {
        var latency: InkMetrics.Distribution
        var climb: InkMetrics.Climb
        var firstFrameP50: Double
        var strokes: Int
    }

    struct Idle: Codable {
        var seconds: Double
        var inkFrames: Int
        var runLoopWakeups: Int
        var wakeupsPerSecond: Double
    }

    struct Report: Codable {
        var label: String
        var date: String
        var device: String
        var build: String
        var livePath: String
        var immediatePresentation: Bool
        var sources: [String: SourceSummary]
        /// Frames attributed by stroke owner: `pencilkit` only in PencilKit strokes, `engine`
        /// in engine strokes, `other-metal` for unregistered Metal layers inside engine strokes.
        var attributed: [InkLatencyAttribution.Line]
        /// Every Metal layer the probe saw, per probe tag.
        var layers: [String: [String]]
        var mainBusy: InkMetrics.Distribution
        /// Run loop iterations over one 120 Hz frame (8.33 ms) while a pen was down.
        var mainOverFrame: Int
        var touchToMain: InkMetrics.Distribution
        var pacer: [String: Int]
        var idle: Idle?
        var memoryStartMB: Double
        var memoryEndMB: Double
        var memoryPeakMB: Double
        /// Main-thread iterations over 8.33 ms while a pen was down, with what they spent their time on.
        var slowIterations: [InkMainTrace.Slow]?
        var memory: Memory?
        /// The engine's wet frames step by step (ms; every presented frame, not only
        /// the first per touch): p50 / p90 per step, and the share presented at UIKit's estimate.
        var frameSteps: FrameSteps?
        var strokes: [StrokeEntry]
    }

    struct FrameSteps: Codable {
        var n: Int
        var touchToDeliver: InkMetrics.Distribution
        var deliverToRender: InkMetrics.Distribution
        var renderToCommit: InkMetrics.Distribution
        var commitToPresent: InkMetrics.Distribution
        var presentMinusEstimate: InkMetrics.Distribution
        var total: InkMetrics.Distribution
        /// Frames presented within 1 ms of UIKit's estimate, and later by about one or more frames.
        var onEstimate: Double
        var oneFrameLate: Double
        var twoOrMoreLate: Double
        var lowLatencyFrames: Int
        /// Commit end minus the update's deadline, and the render's time after the update's model time.
        var commitMinusDeadline: InkMetrics.Distribution?
        var renderAfterModel: InkMetrics.Distribution?
        /// The late share for frames whose commit ended before / after the deadline.
        var lateWhenCommitBeforeDeadline: Double?
        var lateWhenCommitAfterDeadline: Double?
        /// Every frame (ms): touch to present, present minus estimate, commit minus deadline, render after
        /// model time, touch to wet view; for offline analysis.
        var frames: [[Double]]?
        static func lateShare(_ s: [InkFrameTiming.Step]) -> Double? {
            s.isEmpty ? nil : Double(s.filter { $0.presentMinusEstimate >= 1 }.count) / Double(s.count)
        }
        static func of(_ s: [InkFrameTiming.Step]) -> FrameSteps? {
            guard !s.isEmpty else { return nil }
            let d = { (k: (InkFrameTiming.Step) -> Double) in InkMetrics.Distribution(s.map(k).filter { $0 >= 0 }, interpolated: true) }
            let late = s.map(\.presentMinusEstimate)
            let n = Double(s.count)
            return FrameSteps(n: s.count, touchToDeliver: d(\.touchToDeliver), deliverToRender: d(\.deliverToRender),
                              renderToCommit: d(\.renderToCommit), commitToPresent: d(\.commitToPresent),
                              presentMinusEstimate: InkMetrics.Distribution(late, interpolated: true),
                              total: d(\.total),
                              onEstimate: Double(late.filter { abs($0) < 1 }.count) / n,
                              oneFrameLate: Double(late.filter { $0 >= 1 && $0 < 12.5 }.count) / n,
                              twoOrMoreLate: Double(late.filter { $0 >= 12.5 }.count) / n,
                              lowLatencyFrames: s.filter(\.lowLatency).count,
                              commitMinusDeadline: InkMetrics.Distribution(s.map(\.commitMinusDeadline), interpolated: true),
                              renderAfterModel: InkMetrics.Distribution(s.map(\.renderAfterModel), interpolated: true),
                              lateWhenCommitBeforeDeadline: lateShare(s.filter { $0.commitMinusDeadline <= 0 }),
                              lateWhenCommitAfterDeadline: lateShare(s.filter { $0.commitMinusDeadline > 0 }),
                              frames: s.map { f in [f.total, f.presentMinusEstimate, f.commitMinusDeadline, f.renderAfterModel, f.touchToDeliver]
                                .map { ($0 * 100).rounded() / 100 } })
        }
    }

    private var label = "live"
    private var entries: [StrokeEntry] = []
    private var memoryStart = 0.0
    private var memoryPeak = 0.0
    private var texturePeak = 0
    private var idle: Idle?
    private var started = false

    static let frameBudgetMs = 1000.0 / 120


    func begin(label: String) {
        self.label = label
        entries.removeAll()
        idle = nil
        memoryStart = Self.footprintMB()
        memoryPeak = memoryStart
        texturePeak = InkInkTotals.textureBytes.bytes
        started = true
        MainThreadMonitor.shared.install()
        MainThreadMonitor.shared.installCommitTimers()
    }

    /// One stroke's frames from InkLatency's report (first presented frame per touch timestamp).
    func addStroke(_ stroke: Int, owner: String, began: TimeInterval, ended: TimeInterval, frames: [String: [InkMetrics.LatencyFrame]],
                   touchToMain: [Double]) {
        if !started { begin(label: label) }
        let busy = MainThreadMonitor.shared.busy(from: began, to: ended)
        var sources: [SourceStroke] = []
        for (source, f) in frames.sorted(by: { $0.key < $1.key }) {
            sources.append(SourceStroke(source: source, frames: f, latency: InkMetrics.Distribution(f.map(\.ms)),
                                        climb: InkMetrics.climb(f)))
        }
        entries.append(StrokeEntry(stroke: stroke, owner: owner, durationMs: (ended - began) * 1000, sources: sources,
                                   touchToMain: InkMetrics.Distribution(touchToMain.map { $0 * 1000 }),
                                   mainBusy: InkMetrics.Distribution(busy),
                                   mainOverFrame: busy.filter { $0 > Self.frameBudgetMs }.count))
        let footprint = Self.footprintMB()
        let texture = InkInkTotals.textureBytes.bytes
        entries[entries.count - 1].footprintMB = footprint
        entries[entries.count - 1].finishedTextureMB = Double(texture) / 1_048_576
        memoryPeak = max(memoryPeak, footprint)
        texturePeak = max(texturePeak, texture)
    }

    /// Frames and run loop wake-ups over `seconds` of rest, measured from now (the caller has already
    /// waited for settling).
    func measureIdle(seconds: Double, then done: @escaping @MainActor () -> Void) {
        let frames0 = InkInkTotals.framesPresented
        let wake0 = MainThreadMonitor.shared.wakeups
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [self] in
            let w = MainThreadMonitor.shared.wakeups - wake0
            // The asyncAfter itself wakes the run loop once.
            idle = Idle(seconds: seconds, inkFrames: InkInkTotals.framesPresented - frames0,
                        runLoopWakeups: max(w - 1, 0), wakeupsPerSecond: Double(max(w - 1, 0)) / seconds)
            done()
        }
    }

    /// Writes the report and starts a new one. Returns the JSON file.
    @discardableResult
    func flush(pacer: InkFramePacer.Stats? = nil) -> URL? {
        guard !entries.isEmpty || idle != nil else { return nil }
        var bySource: [String: [[InkMetrics.LatencyFrame]]] = [:]
        for e in entries { for s in e.sources { bySource[s.source, default: []].append(s.frames) } }
        var sources: [String: SourceSummary] = [:]
        for (k, strokes) in bySource {
            let all = strokes.flatMap { $0 }.map(\.ms)
            let firsts = strokes.compactMap { $0.min(by: { $0.elapsed < $1.elapsed })?.ms }.sorted()
            sources[k] = SourceSummary(latency: InkMetrics.Distribution(all), climb: InkMetrics.pooledClimb(strokes),
                                       firstFrameP50: InkMetrics.percentile(firsts, 0.5), strokes: strokes.count)
        }
        let busy = entries.flatMap { e in [e.mainBusy.max] }
        let allBusy = MainThreadMonitor.shared.allBusyWhileDown
        let p = pacer ?? InkFramePacer.total
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let date = f.string(from: Date())
        let report = Report(
            label: label, date: date, device: Self.device(), build: Self.build(),
            livePath: InkLivePath.name, immediatePresentation: InkLivePath.immediatePresentation,
            sources: sources,
            attributed: InkLatencyAttribution.lines(entries.map { e in
                InkLatencyAttribution.StrokeInput(stroke: e.stroke, owner: e.owner, sources: e.sources.map {
                    InkLatencyAttribution.SourceFrames(source: $0.source, frames: $0.frames)
                })
            }),
            layers: InkLatency.layerNames,
            mainBusy: InkMetrics.Distribution(allBusy.isEmpty ? busy : allBusy),
            mainOverFrame: entries.reduce(0) { $0 + $1.mainOverFrame },
            touchToMain: InkMetrics.Distribution(entries.map(\.touchToMain.p50)),
            pacer: ["updates": p.updates, "renders": p.renders, "lowLatencyRenders": p.lowLatencyRenders,
                    "immediateExpected": p.immediateExpected, "immediateLinkFrames": p.immediateLinkFrames,
                    "resyncs": p.resyncs, "resyncGap": p.resyncGap, "resyncLate": p.resyncLate, "resyncEarly": p.resyncEarly,
                    "droppedFrames": InkSurfaceView.droppedFrames],
            idle: idle, memoryStartMB: memoryStart, memoryEndMB: Self.footprintMB(), memoryPeakMB: memoryPeak,
            slowIterations: InkMainTrace.takeSlow(), memory: memorySummary(), frameSteps: FrameSteps.of(InkFrameTiming.take()),
            strokes: entries)
        entries.removeAll()
        idle = nil
        started = false
        MainThreadMonitor.shared.resetDown()
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = support.appending(path: "Nib/InkRuns", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = label.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: " ", with: "_")
        let json = dir.appending(path: "\(date)-\(safe).json")
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        let text = Self.summary(report)
        do {
            try e.encode(report).write(to: json, options: .atomic)
            try Data(text.utf8).write(to: json.deletingPathExtension().appendingPathExtension("txt"), options: .atomic)
        } catch {
            print("[ink] run report write failed: \(error)")
        }
        for line in text.split(separator: "\n") { print("[ink] run \(line)") }
        print("[ink] run surface \(InkSurfaceView.gpuTimes.summary()) frames input \(InkSurfaceView.liveFrames) other \(InkSurfaceView.otherFrames) dropped \(InkSurfaceView.droppedFrames)")
        print("[ink] run-report \(json.path)")
        return json
    }

    static let budgetB6MB = 32.0

    private func memorySummary() -> Memory {
        var rises: [Double] = []
        var last = memoryStart
        for e in entries { if let f = e.footprintMB { rises.append(f - last); last = f } }
        let texture = InkInkTotals.textureBytes
        texturePeak = max(texturePeak, texture.bytes)
        let peakMB = Double(texturePeak) / 1_048_576
        return Memory(footprintBeforeStrokesMB: memoryStart, footprintPerStrokeMB: InkMetrics.Distribution(rises),
                      footprintGrowthMB: Self.footprintMB() - memoryStart,
                      finishedTextureEndMB: Double(texture.bytes) / 1_048_576, finishedTexturePeakMB: peakMB,
                      finishedTextureViews: texture.views, budgetB6MB: Self.budgetB6MB, budgetB6Pass: peakMB <= Self.budgetB6MB)
    }

    static func summary(_ r: Report) -> String {
        var lines = ["\(r.label) | path \(r.livePath) immediate \(r.immediatePresentation) | \(r.device) | \(r.build)"]
        lines.append("by stroke owner (pencilkit = PencilKit strokes only; engine = engine strokes only):")
        for line in r.attributed { lines.append("  " + line.description) }
        lines.append("raw probe tags (pooled over all strokes, for reference):")
        for (k, s) in r.sources.sorted(by: { $0.key < $1.key }) {
            lines.append(String(format: "  %@ latency %@ | first frame p50 %.2f | climb %@ | strokes %d",
                                k, s.latency.description, s.firstFrameP50, s.climb.description, s.strokes))
        }
        for (k, names) in r.layers.sorted(by: { $0.key < $1.key }) {
            for n in names { lines.append("layer \(k): \(n)") }
        }
        lines.append("main busy per run loop iteration while pen down (ms) \(r.mainBusy) | over 8.33 ms: \(r.mainOverFrame)")
        lines.append("touch to main p50 of strokes (ms) \(r.touchToMain)")
        lines.append("pacer \(r.pacer.sorted(by: { $0.key < $1.key }).map { "\($0.key)=\($0.value)" }.joined(separator: " "))")
        if let i = r.idle {
            lines.append(String(format: "idle %.1f s: ink frames %d, run loop wake-ups %d (%.2f/s)", i.seconds, i.inkFrames,
                                i.runLoopWakeups, i.wakeupsPerSecond))
        }
        lines.append(String(format: "memory footprint start %.1f MB, end %.1f MB, peak %.1f MB", r.memoryStartMB,
                            r.memoryEndMB, r.memoryPeakMB))
        if let m = r.memory {
            lines.append(String(format: "memory: before strokes %.1f MB, per stroke %@, growth %.1f MB | finished ink drawables end %.1f MB, peak %.1f MB (%d views) | B6 <= %.0f MB %@",
                                m.footprintBeforeStrokesMB, m.footprintPerStrokeMB.description, m.footprintGrowthMB,
                                m.finishedTextureEndMB, m.finishedTexturePeakMB, m.finishedTextureViews, m.budgetB6MB,
                                m.budgetB6Pass ? "pass" : "FAIL"))
        }
        if let f = r.frameSteps {
            lines.append("frame steps (ms, p50 / p90, \(f.n) frames, \(f.lowLatencyFrames) low latency):")
            for (k, v) in [("touch to wet view", f.touchToDeliver), ("wet view to render", f.deliverToRender),
                           ("render to commit end", f.renderToCommit), ("commit end to present", f.commitToPresent),
                           ("present minus estimate", f.presentMinusEstimate), ("touch to present", f.total)] {
                lines.append(String(format: "  %@ %.2f / %.2f", k, v.p50, v.p90))
            }
            lines.append(String(format: "  presented at the estimate %.1f%%, one frame later %.1f%%, two or more %.1f%%",
                                100 * f.onEstimate, 100 * f.oneFrameLate, 100 * f.twoOrMoreLate))
            if let c = f.commitMinusDeadline, let m = f.renderAfterModel {
                lines.append(String(format: "  commit end minus deadline %.2f / %.2f, render after model time %.2f / %.2f, late share with commit before / after deadline %.1f%% / %.1f%%",
                                    c.p50, c.p90, m.p50, m.p90, 100 * (f.lateWhenCommitBeforeDeadline ?? -0.01),
                                    100 * (f.lateWhenCommitAfterDeadline ?? -0.01)))
            }
        }
        for slow in r.slowIterations ?? [] { lines.append("slow iteration " + slow.description) }
        return lines.joined(separator: "\n") + "\n"
    }

    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    static func device() -> String {
        var info = utsname()
        uname(&info)
        let model = withUnsafeBytes(of: &info.machine) { raw in String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) }
        return "\(model) \(UIDevice.current.systemName) \(UIDevice.current.systemVersion)"
    }

    static func build() -> String {
        #if DEBUG
        let config = "DEBUG"
        #else
        let config = "Release"
        #endif
        let b = Bundle.main.infoDictionary
        return "\(config) \(b?["CFBundleShortVersionString"] as? String ?? "?") (\(b?["CFBundleVersion"] as? String ?? "?"))"
    }
}

/// Main run loop busy time per iteration (from waking to going back to sleep) and wake-up counts,
/// for the "main thread idle while the pen is down" gate (no iteration over 8.3 ms).
@MainActor final class MainThreadMonitor {
    static let shared = MainThreadMonitor()

    private var observer: CFRunLoopObserver?
    private var wokeAt: CFTimeInterval = 0
    private(set) var wakeups = 0
    /// (start, duration ms) of recent iterations, newest last; bounded.
    private var recent: [(CFTimeInterval, Double)] = []
    /// Busy times of iterations that started while a pen was down, since the last reset.
    private(set) var allBusyWhileDown: [Double] = []

    func install() {
        guard observer == nil else { return }
        let activities = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
        let o = CFRunLoopObserverCreateWithHandler(nil, activities, true, Int.max) { _, activity in
            MainActor.assumeIsolated { MainThreadMonitor.shared.note(activity) }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes)
        observer = o
        wokeAt = CACurrentMediaTime()
    }

    private func note(_ activity: CFRunLoopActivity) {
        let now = CACurrentMediaTime()
        if activity == .afterWaiting {
            wokeAt = now
            wakeups &+= 1
            InkMainTrace.iterationBegan()
        } else if activity == .beforeWaiting {
            let ms = (now - wokeAt) * 1000
            recent.append((wokeAt, ms))
            if recent.count > 4096 { recent.removeFirst(2048) }
            if InkLatency.isPenDown {
                allBusyWhileDown.append(ms)
                if ms > InkRunReport.frameBudgetMs { InkMainTrace.slowIteration(start: wokeAt, ms: ms) }
            }
        }
    }

    /// Installs the commit timers of `InkMainTrace` (run loop observers just before and after Core
    /// Animation's commit observer, order 2000000).
    func installCommitTimers() {
        guard commitObservers.isEmpty else { return }
        for (order, before) in [(1_999_999, true), (2_000_001, false)] {
            let o = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, order) { _, _ in
                MainActor.assumeIsolated { InkMainTrace.commitBoundary(before: before) }
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes)
            commitObservers.append(o!)
        }
    }

    private var commitObservers: [CFRunLoopObserver] = []

    func busy(from: CFTimeInterval, to: CFTimeInterval) -> [Double] {
        recent.filter { $0.0 >= from - 0.001 && $0.0 <= to }.map(\.1)
    }

    func resetDown() { allBusyWhileDown.removeAll() }
}

/// What a main-thread iteration spent its time on (behind a slow first stroke). Named
/// sections (`measure`) and the Core Animation commit are timed per run loop iteration; an iteration over
/// 8.33 ms while a pen is down is kept with its breakdown (run report `slowIterations`, `[ink] slow`
/// lines, an `ink.main.slow` signpost event for Instruments). Off unless `InkLatency` is enabled.
@MainActor enum InkMainTrace {
    struct Slow: Codable, CustomStringConvertible {
        var stroke: Int
        /// Since the stroke's first touch (ms).
        var atMs: Double
        var ms: Double
        var commitMs: Double
        var sections: [String: Double]
        var description: String {
            let parts = sections.sorted { $0.value > $1.value }.map { String(format: "%@ %.2f", $0.key, $0.value) }
            return String(format: "stroke %d at %.0f ms: %.2f ms, CA commit %.2f, ", stroke, atMs, ms, commitMs)
                + parts.joined(separator: ", ")
        }
    }

    private static var sections: [String: Double] = [:]
    private static var commitStart: CFTimeInterval = 0
    private static var commitMs = 0.0
    private static var slow: [Slow] = []

    static func iterationBegan() {
        sections.removeAll(keepingCapacity: true)
        commitMs = 0
    }

    static func commitBoundary(before: Bool) {
        let now = CACurrentMediaTime()
        if before { commitStart = now } else if commitStart > 0 { commitMs += (now - commitStart) * 1000; commitStart = 0 }
    }

    /// Times `body` as section `name` of the current iteration (nested sections count in both).
    @inline(__always) static func measure<T>(_ name: String, _ body: () throws -> T) rethrows -> T {
        guard InkLatency.isEnabled else { return try body() }
        let t0 = CACurrentMediaTime()
        defer { sections[name, default: 0] += (CACurrentMediaTime() - t0) * 1000 }
        return try body()
    }

    /// Adds the time since `start` to section `name` (for code that returns early).
    static func add(_ name: String, since start: CFTimeInterval) {
        guard InkLatency.isEnabled else { return }
        sections[name, default: 0] += (CACurrentMediaTime() - start) * 1000
    }

    static func slowIteration(start: CFTimeInterval, ms: Double) {
        let (stroke, began) = InkLatency.state.withLock { ($0.stroke, $0.began) }
        let s = Slow(stroke: stroke, atMs: (start - began) * 1000, ms: ms, commitMs: commitMs, sections: sections)
        slow.append(s)
        if slow.count > 256 { slow.removeFirst(128) }
        InkLatency.signposter.emitEvent("ink.main.slow", "\(s.description, privacy: .public)")
        print("[ink] slow \(s.description)")
    }

    static func takeSlow() -> [Slow] {
        defer { slow.removeAll() }
        return slow
    }
}

/// Ink frames and render-target bytes of the r3 display core (the only ink display path).
@MainActor enum InkInkTotals {
    static var framesPresented: Int { InkSurfaceView.framesPresented }
    static var textureBytes: (bytes: Int, views: Int) { InkSurfaceView.totalTextureBytes }
}
