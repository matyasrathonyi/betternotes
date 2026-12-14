#if DEBUG
import UIKit
import NibStroke
import NibFormat

/// DEBUG `-NibInkReplay <synthetic|file name|path>`: replays recorded input through the
/// engine's real live path on the open page (the page slot's wet surface, the editor's lift, settle
/// and commit), at the recorded timing, with no person and no UIKit touches, then writes a run report
/// (`InkRunReport`).
///
/// Timing: every recorded callback (events sharing a `handledAt`) is due at its recorded offset from
/// the stroke's start; due callbacks are fed in the update's `beforeEventDispatch` phase, so the wet
/// surface renders them in the same update, as it would real input. Each sample's touch timestamp is
/// shifted by the same offset, so the recorded delivery delay (touch to main) is kept and the latency
/// in the report is touch timestamp to `presentedTime`, comparable with PencilKit's real-Pencil
/// numbers. Low-latency (mid-update) dispatch only exists for real Pencil events, so a replay never
/// gets it: replayed latency is an upper bound for the same path with a real Pencil.
///
/// Options: `-NibInkReplayRepeat <n>` (default 3) plays the strokes n times, each pass lower on the
/// page; `-NibInkReplayGap <s>` the pause between strokes (default: recorded, clamped 0.15...1 s, 0.25 s
/// for the synthetic corpus); `-NibInkReplayTool ball|fountain|brush|highlighter|pencil` the engine tool (default ball),
/// shaped with the app's own tuning for it (`InkEngine.tuning`). A file name is looked up in `<Application Support>/Nib/InkRecordings/`
/// and `<Application Support>/Nib/InkFixtures/` (copy fixtures there with `devicectl device copy to`).
/// When done: `[ink] replay done` on stdout, the report, and an idle measurement of 5 s after the
/// strokes settled.
@MainActor final class InkReplayDriver {
    /// The tool the replay draws with (`-NibInkReplayTool`, default the ball pen).
    static let replayTool: EngineTool = {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-NibInkReplayTool"), i + 1 < args.count else { return .ballPen }
        return EngineTool(shortName: args[i + 1]) ?? .ballPen
    }()

    static var requested: String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-NibInkReplay"), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    private static var current: InkReplayDriver?
    private(set) static var status = "-"

    private struct Due {
        var at: CFTimeInterval
        var events: [InkRecording.Event]
    }

    private let label: String
    private let strokes: [InkRecording.Stroke]
    /// The recording's zoom (screen points per page point), for strokes that do not carry their own.
    private let pageScale: Double
    private let repeats: Int
    private let gap: Double?
    private weak var editor: EditorViewController?
    private var queue: [(stroke: InkRecording.Stroke, offsetY: Double)] = []
    private var due: [Due] = []
    private var shift: Double = 0
    private var builder: StrokeBuilder?
    private var pageID: PageID?
    #if !targetEnvironment(macCatalyst)
    private var link: UIUpdateLink?
    #endif
    private var nextStart: CFTimeInterval = 0
    private var lastStrokeEndWall: CFTimeInterval = 0
    private var lastStrokeEnd: Double?

    /// Starts once per launch when requested, 2 s after the editor shows a page.
    static func startIfRequested(editor: EditorViewController) {
        guard current == nil, let name = requested else { return }
        guard let rec = load(name) else {
            status = "missing"
            print("[ink] replay: cannot load \(name)")
            return
        }
        let args = ProcessInfo.processInfo.arguments
        func value(_ flag: String) -> Double? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return Double(args[i + 1])
        }
        let d = InkReplayDriver(label: "replay-\(name)-\(InkLivePath.name)", recording: rec,
                                repeats: Int(value("-NibInkReplayRepeat") ?? 3),
                                gap: value("-NibInkReplayGap") ?? (name == "synthetic" ? 0.25 : nil), editor: editor)
        current = d
        status = "waiting"
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { d.begin() }
    }

    static func load(_ name: String) -> InkRecording? {
        if name == "synthetic" { return SyntheticInk.pencilLikeRecording(width: 1.36) }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let candidates = [URL(filePath: name),
                          support.appending(path: "Nib/InkRecordings/\(name)"),
                          support.appending(path: "Nib/InkFixtures/\(name)")]
        for c in candidates {
            if let data = try? Data(contentsOf: c), let r = try? InkRecording.decode(data) { return r }
        }
        return nil
    }

    private init(label: String, recording: InkRecording, repeats: Int, gap: Double?, editor: EditorViewController) {
        self.label = label
        self.strokes = recording.strokes.filter { $0.events.contains { $0.kind == .sample } }
        self.pageScale = recording.pageScale
        self.repeats = max(repeats, 1)
        self.gap = gap
        self.editor = editor
    }

    private var attempts = 0

    private func begin() {
        guard let editor, let page = editor.currentPageIDForInk, editor.stack.slot(for: page) != nil else {
            attempts += 1
            Self.status = "no page"
            if attempts < 15 { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.begin() } }
            return
        }
        // Start once the finished ink has rendered the opened page (up to 5 s). Its GPU
        // work delayed the latency sentinel's first present inside the first stroke (5.6 ms on the main
        // thread), a measurement artefact a person opening a notebook and writing two seconds later
        // would not see in an unmeasured session.
        pageID = page
        InkRunReport.shared.begin(label: label)
        for k in 0..<repeats {
            for s in strokes { queue.append((s, Double(k % 3) * 240)) }
        }
        Self.status = "running"
        print("[ink] replay start \(label): \(queue.count) strokes")
        #if !targetEnvironment(macCatalyst)
        let l = UIUpdateLink(view: editor.view)
        l.addAction(to: .beforeEventDispatch) { [weak self] _, _ in self?.tick() }
        l.isEnabled = true
        l.requiresContinuousUpdates = true
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        link = l
        #endif
        nextStart = CACurrentMediaTime() + 0.2
    }

    private func tick() {
        let now = CACurrentMediaTime()
        if builder == nil {
            guard now >= nextStart else { return }
            guard !queue.isEmpty else { finish(); return }
            startStroke(now: now)
        }
        while let d = due.first, d.at <= now {
            due.removeFirst()
            InkMainTrace.measure("replay.deliver") { deliver(d.events) }
            if builder == nil { break }
        }
    }

    private func startStroke(now: CFTimeInterval) {
        let (s, dy) = queue.removeFirst()
        let real = s.events.filter { $0.kind != .hover }
        guard let first = real.first(where: { $0.kind == .sample }) else { return }
        // Recorded touch time + shift = now at the first callback's delivery.
        shift = now - first.handledAt
        var groups: [Due] = []
        for e in real {
            var e = e
            e.y += dy
            if let last = groups.last, last.events.first?.handledAt == e.handledAt {
                groups[groups.count - 1].events.append(e)
            } else {
                groups.append(Due(at: e.handledAt + shift, events: [e]))
            }
        }
        due = groups
        var style = InkMetrics.style(of: s)
        style = StrokeStyle(tool: Self.replayTool, color: style.color, width: style.width, stabilization: style.stabilization,
                            feel: Self.replayTool == .fountainPen ? InkFeel(tipFlatness: 1.0 / 3) : nil)
        // The highlighter and the pencil at their middle slots and first swatches.
        if Self.replayTool == .highlighter {
            style = StrokeStyle(tool: .highlighter, color: InkColor(r: 0xF6 / 255.0, g: 0xE3 / 255.0, b: 0x4F / 255.0),
                                width: HighlighterInk.lineWidth(slot: 18))
        } else if Self.replayTool == .pencil {
            style = StrokeStyle(tool: .pencil, color: InkColor(r: 0x1E / 255.0, g: 0x1B / 255.0, b: 0x1B / 255.0),
                                width: PencilGrain.lineWidth(slot: 4))
        }
        // The app's shaping for the tool.
        var tuning = InkEngine.tuning(for: style, pageWidth: InkEngine.referencePageWidth)
        // As InkInputRecognizer: the zoom at pen-down (the finger brush follows its screen speed); the recorded one,
        // since the recorded motion was made at that zoom.
        tuning.screenScale = s.pageScale ?? pageScale
        builder = StrokeBuilder(style: style, tuning: tuning)
        let g = gap ?? min(max((real.first?.t ?? 0) - (lastStrokeEnd ?? 0), 0.15), 1)
        lastStrokeEnd = real.last?.t
        lastStrokeEndWall = real.last.map { $0.handledAt + shift } ?? now
        nextStart = lastStrokeEndWall + g
    }

    /// The frame ledger's serial of the stroke being replayed.
    private var liveSerial: UInt64 = 0

    private func deliver(_ events: [InkRecording.Event]) {
        guard var b = builder, let editor, let pageID, let slot = editor.stack.slot(for: pageID) else { return }
        var samples: [InkSample] = [], indices: [Int?] = [], predicted: [InkSample] = []
        var phase = UITouch.Phase.moved
        var newest: TimeInterval = 0
        var cancelled = false
        for e in events {
            var sample = e.sample
            sample.t += shift
            switch e.kind {
            case .sample:
                samples.append(sample)
                indices.append(e.estimationIndex)
                newest = max(newest, sample.t)
                if e.phase == "began" { phase = .began }
                if e.phase == "ended" { phase = .ended }
                if e.phase == "cancelled" { cancelled = true }
            case .predicted:
                predicted.append(sample)
            case .update:
                if !samples.isEmpty { b.add(samples, estimationIndex: indices); samples = []; indices = [] }
                if let i = e.estimationIndex { b.update(estimationIndex: i, force: e.force, altitude: e.altitude, azimuth: e.azimuth) }
            case .hover:
                break
            }
        }
        if cancelled {
            builder = nil
            InkLatency.noteTouch(.cancelled, timestamp: newest)
            slot.surface.strokeEnded(nil)
            InkFrameLedger.endLiveStroke()
            #if NIB_INK
            InkFieldRecorder.event("replay", ["phase": "cancelled"])
            #endif
            return
        }
        if !samples.isEmpty { b.add(samples, estimationIndex: indices) }
        // As InkInputRecognizer: the lift frame has no predicted tail and takes the finished end. (A cancelled
        // stroke returned above: the replay discards it, so there is no lift frame to shape.)
        if phase == .ended { b.dropPrediction() }
        if !predicted.isEmpty, phase != .ended { b.setPredicted(predicted) }
        builder = b
        guard newest > 0 else {
            // Only late updates: the ball pen's shape does not change.
            return
        }
        if InkLatency.isEnabled {
            InkLatency.noteTouch(phase, timestamp: newest)
            // Replayed strokes are the engine's (run report attribution).
            if phase == .began { InkLatency.markEngineStroke() }
        }
        if phase == .began {
            // The frame ledger's live serial (as InkInputRecognizer does for touches), and an input
            // mark for the field log: replayed strokes have no touch records (D11, D13 need activity).
            liveSerial = InkFrameLedger.beginLiveStroke()
            #if NIB_INK
            InkFieldRecorder.event("replay", ["phase": "began"])
            #endif
        }
        // The tool shadow follows the replayed tip as it follows the Pencil's touch (`-NibToolShadowContact NO` to
        // compare without it).
        // As the touch path: the newest predicted point while the pen moves, the real one at the lift.
        if var tip = (phase == .ended ? nil : predicted.last) ?? events.last(where: { $0.kind == .sample })?.sample {
            tip.t = newest
            let z = slot.canvas.zoomScale
            slot.canvas.hoverShadow.replayContact(phase, point: CGPoint(x: tip.x * z, y: tip.y * z), sample: tip)
        }
        slot.surface.strokeChanged(b, newestTouch: newest)
        if phase == .ended {
            // The rest of this stroke's late updates no longer matter to the ball pen.
            due.removeAll()
            builder = nil
            let stroke = b.finish()
            if let stroke { InkFrameLedger.alias(live: liveSerial, stroke: InkFrameLedger.strokeID(stroke)) }
            InkMainTrace.measure("wet.ended") { slot.surface.strokeEnded(stroke) }
            InkFrameLedger.endLiveStroke()
            #if NIB_INK
            InkFieldRecorder.event("replay", ["phase": "ended"])
            #endif
            InkMainTrace.measure("lift") { editor.stack.onEngineStroke?(pageID, stroke) }
        }
    }

    private func finish() {
        #if !targetEnvironment(macCatalyst)
        link?.requiresContinuousUpdates = false
        link?.isEnabled = false
        link = nil
        #endif
        Self.status = "settling"
        // Let the last strokes settle (the editor's settle delay plus the finished ink's frame), then
        // measure 5 s of rest.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [self] in
            InkRunReport.shared.measureIdle(seconds: 5) { [self] in
                let url = InkRunReport.shared.flush()
                Self.status = "done"
                print("[ink] replay done \(label) report \(url?.path ?? "-")")
                Self.current = nil
            }
        }
    }
}
#endif
