import UIKit
import os
import NibPerf
import NibStore

/// What a page shows now, for the end marks of open, create, tab switch and page actions (`FieldPageProbe`).
struct FieldPageReadiness {
    /// At least one paper tile of the page landed.
    var firstTile: Bool
    /// The page's paper tiles cover its visible part (`PaperView`).
    var paper: Bool
    /// Paper is on screen: the instant picture (`PaperPicture`) or a tile.
    var paperShown: Bool = false
    /// The paper on screen is final: tiles cover the view or the picture is at full pixel scale (sharp tab switch).
    var paperSharp: Bool = false
    /// The page's ink layer presented its strokes (or has none).
    var ink: Bool
    /// The ink is shown with its pencil stamps built (sharp tab switch).
    var inkFinal: Bool = false
    /// The page's canvas is in the window and takes touches: the pen can draw.
    var drawable: Bool
}

/// The editor that answers `FieldPageReadiness` for a page index (nil: the current page).
@MainActor protocol FieldPageProbe: AnyObject {
    func fieldReadiness(page: Int?) -> FieldPageReadiness?
}

/// Always-on timings of user-felt actions in the field log (NIB_INK builds: Debug and the field install; no launch
/// flag). One compact `perf` event per action, built from the marks the app already has (OpenTiming, TabSwitchClock,
/// LaunchTrace, LibraryPerf) plus the readiness of the page it ends on.
///
/// Cost: nothing on the pen or frame path but a Bool read (`watchesPenDown`, `watchesInk`); a display link runs only
/// while an action waits for its page (at most `timeout`) or the library scrolls. Events go through
/// `InkFieldRecorder.event`, buffered and written by the field stream as every other event. Never titles, file
/// names or handwriting: kinds, counts, sizes and durations only.
@MainActor
enum FieldPerf {
    #if NIB_INK
    static let isOn = InkFrameLedger.isEnabled
    #else
    static let isOn = false
    #endif

    /// The end marks of an action that ends on a notebook page.
    static let pageEnds = ["pages", "paper", "ink", "drawable"]

    private static var current: ActionTimeline? {
        didSet { mirror() }
    }

    /// The action in flight and its last step, for the hang watchdog's thread (`FieldHang`).
    struct InFlight: Sendable {
        var action: String
        var kind: String
        var step: String?
        /// `CACurrentMediaTime` of the action's start.
        var start: CFTimeInterval
    }

    nonisolated static let inFlight = OSAllocatedUnfairLock<InFlight?>(initialState: nil)
    private static var lastStep: String?

    private static func mirror() {
        guard isOn else { return }
        let value = current.map { InFlight(action: $0.action, kind: $0.kind, step: lastStep, start: $0.start) }
        inFlight.withLock { $0 = value }
    }
    private static var target: Int?
    private static var generation = 0
    private static weak var probe: FieldPageProbe?
    private static var link: CADisplayLink?
    private static let ticker = Ticker()
    /// The display's refresh interval, from the readiness link (bare frame estimate).
    private static var frameInterval = 1.0 / 120

    // MARK: Emit

    /// Writes one field event (any thread). DEBUG also logs it as `[NibField] <name> <json>`.
    nonisolated static func emit(_ name: String, _ fields: [String: Any]) {
        #if NIB_INK
        InkFieldRecorder.event(name, fields)
        #if DEBUG
        if let d = InkSafeJSON.data(fields) { NSLog("[NibField] %@ %@", name, String(decoding: d, as: UTF8.self)) }
        #endif
        #endif
    }

    /// A wait that ran into its timeout or took a fallback (`outcome`), with how long it waited. Always its own
    /// `perfWait` event, named after the action in flight if any, so a long pause in a session can be traced to it.
    /// `detail`: more fields of that wait (numbers or short strings, no titles or contents).
    static func wait(_ name: String, ms: Double, outcome: String, detail: [String: Any] = [:]) {
        guard isOn else { return }
        var f: [String: Any] = ["wait": name, "ms": ActionTimeline.json(ms), "outcome": outcome]
        for (k, v) in detail { f[k] = v }
        if let c = current { f["action"] = c.action; f["kind"] = c.kind }
        emit("perfWait", f)
    }

    // MARK: Actions

    /// Starts an action at `start` (default now). An action in flight ends as `replaced`.
    static func begin(_ action: String, kind: String, ends: [String], target page: Int? = nil,
                      start: CFTimeInterval = CACurrentMediaTime(), timeout: Double = 10) {
        guard isOn else { return }
        AXSnapshotProbe.install()
        finish(.replaced)
        // A scroll or jump after an open still waits for the first stroke; another open starts over.
        if action != "page" { stopStrokeWatch() }
        lastStep = nil
        current = ActionTimeline(action: action, kind: kind, start: start, ends: ends)
        target = page
        generation += 1
        let g = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
            MainActor.assumeIsolated { if generation == g { finish(.timeout) } }
        }
        if ends.contains(where: { ["paper", "ink", "drawable", "firstTile"].contains($0) }) { startLink() }
    }

    /// The action in flight, if it is one of `actions` and still before its editor loaded (it continues there).
    private static func pending(_ actions: [String]) -> Bool {
        guard let c = current, actions.contains(c.action) else { return false }
        return !c.has("load")
    }

    static func mark(_ step: String, at time: CFTimeInterval = CACurrentMediaTime()) {
        guard isOn, current != nil else { return }
        lastStep = step
        current?.mark(step, at: time)
        if current?.isComplete == true { finish(.complete) }
    }

    /// A step that belongs to a create only (the listing rescan can land during a later page or tab switch action).
    static func markCreate(_ step: String) {
        guard current?.action == "create" else { return }
        mark(step)
    }

    static func set(_ name: String, _ value: Double) { current?.set(name, value) }

    static func add(_ name: String, _ value: Double = 1) { current?.add(name, value) }

    static func expect(_ ends: [String]) { current?.expect(ends) }

    static func drop(_ ends: [String]) {
        current?.drop(ends)
        if current?.isComplete == true { finish(.complete) }
    }

    static var action: String? { current?.action }

    /// Ms since the action in flight started (its touch-down when a touch fired it), for the `cover` event.
    static func actionAge(now: CFTimeInterval) -> Double? {
        guard let c = current, ["open", "create", "tabSwitch"].contains(c.action) else { return nil }
        return (now - c.start) * 1000
    }

    /// DEBUG: this launch's last `tabSwitch` and `open` events (test hook command `tabperf?`).
    private static var debugTabLog: [String] = []
    /// Test hook command `tabperf?`: this launch's last `tabSwitch` and `open` events as JSON, joined by " | ".
    static var debugTabEvents: String { debugTabLog.isEmpty ? "none" : debugTabLog.joined(separator: " | ") }

    /// Changes whenever an action starts or ends: a late callback checks it still belongs to the same action.
    static var token: Int { generation }

    private static func finish(_ end: ActionTimeline.End) {
        guard var c = current else { return }
        current = nil
        generation += 1
        stopLink()
        let now = CACurrentMediaTime()
        if c.action == "tabSwitch" { addBareFrames(&c) }
        let fields = c.fields(endedAt: now, end: end)
        #if DEBUG
        if c.action == "open", let d = InkSafeJSON.data(fields) {
            OpenTrace.flush(String(format: "open %.4f %.4f ", c.start, now) + String(decoding: d, as: UTF8.self))
        }
        #endif
        emit("perf", fields)
        #if DEBUG && NIB_INK
        if c.action == "tabSwitch" || c.action == "open", let d = InkSafeJSON.data(fields) {
            debugTabLog.append(String(decoding: d, as: UTF8.self))
            if debugTabLog.count > 12 { debugTabLog.removeFirst() }
        }
        #endif
        Perf.record("field.\(c.action).\(c.kind)", c.total(endedAt: now))
        if end != .replaced, ["open", "create", "tabSwitch"].contains(c.action), let drawable = c.ms("drawable") {
            startStrokeWatch(after: c.start + drawable / 1000, action: c.action)
        }
    }

    /// Tab switch: frames where the page area showed neither the held old page nor the new pages, estimated from the
    /// marks at the display's refresh rate (DEBUG's TabSwitchProbe counts them exactly from rendered frames).
    private static func addBareFrames(_ c: inout ActionTimeline) {
        guard let pages = c.ms("pages") else { return }
        let from = c.numbers["held"] == 1 ? c.ms("reveal") : c.ms("swap")
        guard let from else { return }
        c.set("bareFrames", max(0, ((pages - from) / (frameInterval * 1000)).rounded(.down)))
    }

    // MARK: Page readiness

    private static func startLink() {
        guard link == nil else { return }
        let l = CADisplayLink(target: ticker, selector: #selector(Ticker.tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }

    private static func stopLink() {
        link?.invalidate()
        link = nil
    }

    fileprivate static func tick() {
        #if DEBUG
        OpenTrace.add(String(format: "tick %.4f", CACurrentMediaTime()))
        #endif
        guard let c = current else { return stopLink() }
        // Open, create and tab switch wait for their own editor (the old one may still be on screen). A page added in
        // the open editor has no editor load: it is read at once (waiting for its paper, ink and drawable, which never
        // came, used to end every add page event on its timeout or the next action).
        if ["open", "create", "tabSwitch"].contains(c.action), !c.has("load"), !addsPage(c) { return }
        guard let r = probe?.fieldReadiness(page: target) else { return }
        if r.paperShown { mark("paperShown") }
        if r.paperSharp { mark("paperSharp") }
        if r.firstTile {
            if current?.has("firstTile") == false { CoverPerf.firstTile() }
            mark("firstTile")
        }
        if r.paper { mark("paper") }
        if r.ink { mark("ink") }
        if r.drawable { mark("drawable") }
    }

    /// A page added in the editor (Add Page, a template from the sheet), not a new notebook.
    private static func addsPage(_ c: ActionTimeline) -> Bool {
        c.action == "create" && ["page", "pageStyle", "pageTemplate"].contains(c.kind)
    }

    final class Ticker: NSObject {
        @objc func tick(_ link: CADisplayLink) {
            let interval = link.targetTimestamp - link.timestamp
            MainActor.assumeIsolated {
                if interval > 0 { FieldPerf.frameInterval = interval }
                FieldPerf.tick()
            }
        }

        @objc func foregroundFrame(_ link: CADisplayLink) {
            link.invalidate()
            MainActor.assumeIsolated { FieldPerf.foregroundFrame() }
        }
    }

    // MARK: Hooks

    /// A notebook editor loaded (`viewDidLoad`): it continues the open, create or tab switch in flight, or starts an
    /// `open` of kind `editor` (a restored tab, a new window).
    static func editorLoaded(_ editor: FieldPageProbe) {
        guard isOn else { return }
        if !pending(["open", "create", "tabSwitch"]) { begin("open", kind: "editor", ends: pageEnds) }
        probe = editor
        target = nil
        mark("load")
    }

    /// A notebook was opened from the library (or after it was made). A cover tapped with a finger starts at its
    /// touch-down (`TapClock`): `touchDown` 0, `touchUp` the lift, `tap` the open's call (SwiftUI's tap
    /// fires on the lift; a gap between `touchUp` and `tap` is the tap waiting for the cover's drag gestures).
    static func libraryOpen() {
        guard isOn else { return }
        if pending(["create"]) {
            mark("openTap")
        } else {
            let now = CACurrentMediaTime()
            let touch = TapClock.take(now: now)
            begin("open", kind: "library", ends: pageEnds, start: touch?.down ?? now)
            if let touch {
                mark("touchDown", at: touch.down)
                mark("touchUp", at: touch.up)
                mark("tap", at: now)
            }
        }
    }

    /// Something is being made: a notebook, quick note, PDF import, template notebook, scan. A create already in
    /// flight (its tap) continues. `opens`: the tap opens the new notebook, so the action ends on its first page
    /// (`pageEnds`), otherwise when it is listed. `keepsKind`: the store's own call, inside a create a tap already
    /// started with its kind.
    /// `touch`: the tap's touch-down and lift (a New panel row, `TapClock`): the action starts at the touch-down.
    static func beginCreate(_ kind: String, opens: Bool = false, keepsKind: Bool = false, touch: TapClock.Touch? = nil) {
        guard isOn else { return }
        if pending(["create"]), current?.has("package") == false {
            if !keepsKind { current?.kind = kind }
            if opens { expect(pageEnds) }
        } else {
            let now = CACurrentMediaTime()
            begin("create", kind: kind, ends: opens ? pageEnds : ["listed"], start: touch?.down ?? now, timeout: 30)
            if let touch {
                mark("touchDown", at: touch.down)
                mark("touchUp", at: touch.up)
                mark("tap", at: now)
            }
        }
    }

    // MARK: Return from background

    /// One `perf` action `foreground` per return from the background: from `willEnterForeground` to the
    /// app active (`active`) and the first display frame after it (`frame`: the screen can take a tap). Kind `editor`
    /// when a notebook editor is on screen, `library` otherwise. Once, at launch.
    static func installForegroundTiming() {
        guard isOn, foregroundObservers.isEmpty else { return }
        let c = NotificationCenter.default
        foregroundObservers.append(c.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil,
                                                 queue: .main) { _ in
            MainActor.assumeIsolated {
                begin("foreground", kind: probe == nil ? "library" : "editor", ends: ["active", "frame"], timeout: 10)
                foregroundToken = token
            }
        })
        foregroundObservers.append(c.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil,
                                                 queue: .main) { _ in
            MainActor.assumeIsolated {
                guard current?.action == "foreground", token == foregroundToken else { return }
                mark("active")
                let link = CADisplayLink(target: foregroundTicker, selector: #selector(Ticker.foregroundFrame(_:)))
                link.add(to: .main, forMode: .common)
            }
        })
    }

    private static var foregroundObservers: [NSObjectProtocol] = []
    private static var foregroundToken = -1
    private static let foregroundTicker = Ticker()

    fileprivate static func foregroundFrame() {
        guard current?.action == "foreground", token == foregroundToken else { return }
        mark("frame")
    }

    /// The tab strip, Home or a close was tapped in an editor (`TabSwitchClock.tapped`). An open from the library
    /// that made the switch continues.
    /// `start`: the tap's touch-down when a touch fired it (`TabSwitchClock`), so the event times what the user waits.
    static func tabTapped(_ kind: String, start: CFTimeInterval = CACurrentMediaTime()) {
        guard isOn else { return }
        if kind == "switch", pending(["open", "create"]) {
            mark("tabTap")
            return
        }
        if kind == "switch" {
            begin("tabSwitch", kind: "notebook", ends: pageEnds, start: start)
        } else {
            begin("closeEditor", kind: kind, ends: ["closed"], start: start)
        }
        probe = nil
    }

    /// The editor jumped or landed on page `index`: an action in flight ends on it; otherwise a `page` action.
    static func pageShown(_ index: Int, kind: String) {
        guard isOn else { return }
        if let c = current, c.action != "page" {
            if target == nil { target = index }
            return
        }
        begin("page", kind: kind, ends: ["paper", "ink"], target: index, timeout: 5)
    }

    private static var settledReady = 0

    /// A scroll of the page stack came to rest: a `page` action of kind `scroll` when the page in the middle is not
    /// ready yet; a page already showing paper and ink is only counted (`n.readyBefore` of the next one).
    static func scrollSettled() {
        guard isOn, current == nil, let r = probe?.fieldReadiness(page: nil) else { return }
        if r.paper, r.ink {
            settledReady += 1
            return
        }
        begin("page", kind: "scroll", ends: ["paper", "ink"], timeout: 5)
        set("readyBefore", Double(settledReady))
        settledReady = 0
    }

    // MARK: First stroke after an open

    /// Read on every touch and ink frame: plain Bools, nothing else on those paths.
    private(set) static var watchesPenDown = false
    private(set) static var watchesInk = false
    private static var strokeWatch: (ready: CFTimeInterval, action: String, penDown: CFTimeInterval, touchType: Int)?

    private static func startStrokeWatch(after ready: CFTimeInterval, action: String) {
        strokeWatch = (ready, action, 0, 0)
        watchesPenDown = true
        watchesInk = false
    }

    private static func stopStrokeWatch() {
        strokeWatch = nil
        watchesPenDown = false
        watchesInk = false
    }

    /// The first touch that began on a page canvas after an open (field recorder). `timestamp`: the touch's.
    static func penDown(at timestamp: TimeInterval, touchType: Int) {
        guard watchesPenDown, var w = strokeWatch else { return }
        watchesPenDown = false
        w.penDown = timestamp
        w.touchType = touchType
        strokeWatch = w
        watchesInk = true
        // PencilKit ink (or a finger that scrolls) never makes an engine ink frame: the event goes without it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            MainActor.assumeIsolated { if watchesInk { firstStroke(ink: nil) } }
        }
    }

    /// An ink frame with input presented (InkSurfaceView).
    static func inkFrame() {
        guard watchesInk else { return }
        firstStroke(ink: CACurrentMediaTime())
    }

    private static func firstStroke(ink: CFTimeInterval?) {
        guard let w = strokeWatch else { return }
        stopStrokeWatch()
        var f: [String: Any] = ["after": w.action, "readyToPenDownMs": ActionTimeline.json((w.penDown - w.ready) * 1000),
                                "touchType": w.touchType, "shadowContact": HoverShadow.shadowAtContact ? 1 : 0]
        if let ink { f["penDownToInkMs"] = ActionTimeline.json((ink - w.penDown) * 1000) }
        emit("firstStroke", f)
    }

    // MARK: Launch

    private static var launch: ActionTimeline?
    private static var launchDone = false
    /// Ms from process start to the first launch mark when that time was not the user's wait (`launchMark`).
    private static var launchOffset = 0.0

    /// iOS prewarming starts the process ahead of the user and suspends it before the app's code (`ActivePrewarm`).
    nonisolated static let isPrewarmed = ProcessInfo.processInfo.environment["ActivePrewarm"] == "1"

    /// A launch milestone in ms since process start (LaunchTrace, LibraryPerf). One `perf` event of action `launch`
    /// once the library is shown and its first screenful of covers loaded, or 30 s after the first mark.
    ///
    /// The process start clock (`kp_proc.p_starttime`) counts everything since exec, also a prewarmed process waiting
    /// for the user and a launch stalled before the app's code. `n.beforeAppCodeMs` is that part (process start to the
    /// first mark, `appInit`). A prewarmed launch is kind `prewarmed` and its steps count from the first mark, the
    /// earliest time known to be the user's.
    static func launchMark(_ step: String, ms: Double, items: Int? = nil) {
        AXSnapshotProbe.install()
        guard isOn, !launchDone else { return }
        if launch == nil {
            launchOffset = isPrewarmed ? ms : 0
            launch = ActionTimeline(action: "launch", kind: isPrewarmed ? "prewarmed" : "cold",
                                    start: CACurrentMediaTime() - (ms - launchOffset) / 1000,
                                    ends: ["libraryShown", "gridFilled"])
            launch?.set("beforeAppCodeMs", ms.rounded())
            launch?.set("shadowContact", HoverShadow.shadowAtContact ? 1 : 0)
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
                MainActor.assumeIsolated { finishLaunch(.timeout) }
            }
        }
        let t = ms - launchOffset
        launch?.mark(step, ms: t)
        if let items { launch?.set("items", Double(items)) }
        if step == "libraryShown" {
            if items == 0 {
                launch?.mark("gridFilled", ms: t)
            } else {
                // A grid of folders only asks for no cover: it is filled as it shows.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    MainActor.assumeIsolated {
                        if launch != nil, covers.start == nil { launch?.mark("gridFilled", ms: t); finishLaunchIfComplete() }
                    }
                }
            }
        }
        finishLaunchIfComplete()
    }

    private static func finishLaunchIfComplete() {
        if launch?.isComplete == true { finishLaunch(.complete) }
    }

    private static func finishLaunch(_ end: ActionTimeline.End) {
        guard let l = launch, !launchDone else { return }
        launchDone = true
        launch = nil
        emit("perf", l.fields(endedAt: CACurrentMediaTime(), end: end))
    }

    // MARK: Library covers and scrolling

    private static var covers = CoverBatch()
    private static var coverGeneration = 0

    static func coverRequested(cached: Bool) {
        guard isOn else { return }
        covers.requested(cachedHit: cached, at: CACurrentMediaTime())
        if cached { scheduleCoverClose() }
    }

    /// A plain-colour cover: nothing to load (a library of only these fills its grid at once).
    static func coverPlain() {
        guard isOn else { return }
        covers.plain(at: CACurrentMediaTime())
        scheduleCoverClose()
    }

    static func coverLoaded(after seconds: Double) {
        guard isOn else { return }
        covers.loaded(after: seconds, at: CACurrentMediaTime())
        scheduleCoverClose()
    }

    /// A batch closes 200 ms after its last cover with nothing outstanding: one `libraryCovers` event per screenful.
    private static func scheduleCoverClose() {
        guard covers.isIdle else { return }
        coverGeneration += 1
        let g = coverGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            MainActor.assumeIsolated {
                guard g == coverGeneration, covers.isIdle, let f = covers.fields() else { return }
                let done = covers.lastDone
                covers = CoverBatch()
                emit("libraryCovers", f)
                if launch != nil, let since = LibraryPerf.msSinceProcessStart() {
                    launchMark("gridFilled", ms: since - (CACurrentMediaTime() - done) * 1000)
                }
            }
        }
    }

    private static var hitches: HitchCounter?
    private static var scrollLink: CADisplayLink?
    private static let scrollTicker = ScrollTicker()

    /// The library's scroll view started or stopped moving: one `libraryScroll` event per scroll with its frames and
    /// hitches (frames over two refreshes).
    static func libraryScrolling(_ moving: Bool) {
        guard isOn else { return }
        if moving {
            guard scrollLink == nil else { return }
            hitches = HitchCounter()
            let l = CADisplayLink(target: scrollTicker, selector: #selector(ScrollTicker.tick(_:)))
            l.add(to: .main, forMode: .common)
            scrollLink = l
        } else {
            scrollLink?.invalidate()
            scrollLink = nil
            if let h = hitches, h.frames > 0 { emit("libraryScroll", h.fields()) }
            hitches = nil
        }
    }

    final class ScrollTicker: NSObject {
        @objc func tick(_ link: CADisplayLink) {
            let t = link.timestamp, interval = link.targetTimestamp - link.timestamp
            MainActor.assumeIsolated { FieldPerf.hitches?.frame(at: t, interval: interval) }
        }
    }

    // MARK: Save

    /// Every flush that wrote something becomes a `save` event (NibStore's `flushTimingObserver`). Once, at launch.
    static func installSaveTiming() {
        guard isOn, NotebookPackage.flushTimingObserver == nil else { return }
        NotebookPackage.flushTimingObserver = { t in
            FieldPerf.emit("save", ["encodeMs": ActionTimeline.json(t.encodeMs), "writeMs": ActionTimeline.json(t.writeMs),
                                    "snapshotMs": ActionTimeline.json(t.snapshotMs),
                                    "totalMs": ActionTimeline.json(t.totalMs), "bytes": t.bytes, "pages": t.pages,
                                    "removed": t.removed, "encodes": t.deferredEncodes, "manifest": t.manifest,
                                    "autosave": t.autosave, "inkFiles": t.inkFiles,
                                    "inkWriteMs": ActionTimeline.json(t.inkWriteMs), "inkBytes": t.inkBytes])
        }
    }

    // MARK: Search

    private static var keystroke: CFTimeInterval = 0
    private static var keystrokes = 0
    private static var titlesMs = 0.0

    /// A title search ran (every keystroke).
    static func titleSearch(ms: Double) {
        keystroke = CACurrentMediaTime()
        keystrokes += 1
        titlesMs = ms
    }

    /// The page search after the typing pause finished: one `search` event.
    static func pageSearch(ms: Double, notebooks: Int, hits: Int, results: Int, queryLength: Int) {
        guard isOn else { return }
        emit("search", ["titlesMs": ActionTimeline.json(titlesMs), "pagesMs": ActionTimeline.json(ms),
                        "keystrokeToResultsMs": ActionTimeline.json((CACurrentMediaTime() - keystroke) * 1000),
                        "keystrokes": keystrokes, "notebooks": notebooks, "hits": hits, "results": results,
                        "queryLength": queryLength])
        keystrokes = 0
    }
}

/// One export (NotebookExport.run): per page times from its progress calls, one `export` event at the end.
@MainActor
final class FieldExportClock {
    private let format: String
    private let start = CACurrentMediaTime()
    private var last: CFTimeInterval
    private var perPage: [Double] = []
    private var pages = 0

    init(format: String, pages: Int) {
        self.format = format
        self.pages = pages
        last = start
    }

    func progress(done: Int, total: Int) {
        let now = CACurrentMediaTime()
        if done > 0 { perPage.append((now - last) * 1000) }
        last = now
        pages = total
    }

    func finish(_ outcome: String) {
        guard FieldPerf.isOn else { return }
        FieldPerf.emit("export", ["format": format, "outcome": outcome, "pages": pages,
                                  "totalMs": ActionTimeline.json((CACurrentMediaTime() - start) * 1000),
                                  "perPageMedianMs": ActionTimeline.json(ActionTimeline.median(perPage)),
                                  "slowestPageMs": ActionTimeline.json(perPage.max() ?? 0)])
    }
}
