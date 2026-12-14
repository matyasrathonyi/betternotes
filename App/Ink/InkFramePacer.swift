import UIKit
import QuartzCore

/// Display pacing for the wet stroke: at most one render per display update, 120 Hz
/// requested only while it runs, nothing while it is stopped.
///
/// iPad: a `UIUpdateLink` with low-latency event dispatch (Pencil events arrive mid-update). The
/// render runs after the low-latency dispatch when this update will have one (Apple's advice in
/// `UIUpdateInfo.lowLatencyEventDispatchConfirmed`), otherwise after the normal event dispatch, so a
/// frame never renders twice. `wantsImmediatePresentation` is off unless `immediate` is set (it
/// crashes Core Animation after keyboard text input; see `immediateAllowed`). Mac Catalyst has no UIUpdateLink: a
/// CADisplayLink, paused with the pacer.
///
/// `onFrame(lowLatency)` is called with the pen's newest input already delivered. `requestFrame()`
/// asks for updates even without input (a frame due after lift, a zoom), until the next `onFrame`.
@MainActor final class InkFramePacer {
    struct Stats {
        var updates = 0
        var renders = 0
        var lowLatencyRenders = 0
        /// Normal-phase renders skipped while input frames ran.
        var normalSkips = 0
        var immediateExpected = 0
        /// Link restarts after a stall, and what triggered them.
        var resyncs = 0
        /// Stalls seen while running (each arms the late test), and restarts the late test made.
        var resyncGap = 0
        var resyncLate = 0
        /// Restarts because a stroke's first frames were all late.
        var resyncEarly = 0
        /// Input frames skipped so a queued frame can drain (`-inkPacerDrain`).
        var drains = 0
        /// Frames rendered by a link with `wantsImmediatePresentation` on (fix 5: proves the setting
        /// was in force; `immediateExpected` counts only updates where UIKit announced it).
        var immediateLinkFrames = 0
    }

    /// In one device session a 20 ms main-thread stall left the rest of a stroke one full
    /// frame late (every frame 22.5 or 26.6 ms instead of 14) until the pen lifted, when the link stopped.
    /// The pacer now restarts its link within the stroke when both happen: a stall (an update callback
    /// more than 2.5 frames of wall time after the previous one), then, within the next 30 frames, four
    /// frames in a row presented more than 0.75 frame later, relative to their update's estimate, than
    /// the stroke's first frames (`notePresented`, from the latency sentinel when it runs). Stroke 8's
    /// shape. Looser triggers restarted the link 66 to 127 times per replay (the normal mix of 10 and
    /// 18 ms frames looks like lateness) and cost 1.5 ms p50, so lateness alone never restarts it.
    /// Opt-in (`-inkPacerResync YES` or the `inkPacerResync` default): in replays the stuck state never
    /// happens (frames after a stall are not late) and even the armed restart cost 1.5 ms p50, so it
    /// waits for a real-Pencil session. Stalls are counted either way (`resyncGap` in run reports). DEBUG `-inkPacerResync NO` turns it off for comparisons.
    static let resyncEnabled: Bool = {
        #if DEBUG
        return UserDefaults.standard.bool(forKey: "inkPacerResync")
        #else
        return false
        #endif
    }()
    /// In replays whole strokes present every frame one frame after UIKit's estimate
    /// (7 to 17 of 67 strokes per run, the rest almost never), so the link's phase is set when it starts.
    /// With this on, a stroke whose first `earlyFrames` presented frames are all at least 0.75 frame late
    /// against their update's estimate gets a new link once (DEBUG `-inkPacerEarlyResync YES|NO`; needs
    /// presentation times, so only while latency is measured).
    static let earlyResyncEnabled: Bool = {
        #if DEBUG
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "-inkPacerEarlyResync"), i + 1 < a.count { return ["YES", "1", "true"].contains(a[i + 1]) }
        return UserDefaults.standard.bool(forKey: "inkPacerEarlyResync")
        #else
        return false
        #endif
    }()
    static let earlyFrames = 3
    /// Latency test (`-inkPacerDrain YES|NO`): whole strokes land one vsync after UIKit's estimate
    /// (commit to glass 23 ms instead of 15, on the core and on the old shape path, with the commit 6.8 ms
    /// before its deadline), as if one frame stays queued while a frame is committed every vsync. With
    /// this on, three input frames in a row presented 0.75 frame or more after their estimate make the
    /// pacer skip the next input frame (the touches go into the one after), at most once per 6 reports.
    static let drainEnabled: Bool = {
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "-inkPacerDrain"), i + 1 < a.count { return ["YES", "1", "true"].contains(a[i + 1]) }
        return false
    }()
    private var drainLate = 0
    private var drainHold = 0
    private var skipNextFrame = false
    private var earlySeen = 0
    private var earlyLate = 0
    private var earlyDone = false
    private var lastUpdateModelTime: CFTimeInterval = 0
    /// The display's refresh period as the link sees it (seconds): the shortest gap between consecutive
    /// updates' model times over the last 32 updates (a touch that skips a refresh makes a longer gap, never
    /// a shorter one; 60 Hz in Low Power Mode, 120 on ProMotion). Before any update, `refreshDuration`
    /// falls back to the screen's rate.
    private(set) var frameDuration: CFTimeInterval = 1.0 / 120
    private var periodSeen = false
    private var recentGaps: [CFTimeInterval] = []
    /// The refresh period to plan a frame with (the lift's wait rule must not assume 120 Hz).
    var refreshDuration: CFTimeInterval {
        if periodSeen { return frameDuration }
        var fps = view?.window?.screen.maximumFramesPerSecond ?? 120
        if ProcessInfo.processInfo.isLowPowerModeEnabled { fps = min(fps, 60) }
        return 1.0 / Double(max(fps, 1))
    }
    private var lateInARow = 0
    private var lastCallbackWall: CFTimeInterval = 0
    /// Frames left in which lateness may restart the link (set by a stall).
    private var armedFrames = 0
    /// Presented minus estimated for the first frames since the link started (the stroke's baseline).
    private var baseline: [CFTimeInterval] = []
    private var lastResync: CFTimeInterval = 0
    private var resyncPending = false
    /// Estimated presentation time of the last rendered frame (for `notePresented`).
    private(set) var lastEstimatedPresentation: CFTimeInterval = 0

    /// Per rendered frame, when its update's Core Animation commit ended (set by the
    /// after-commit phase; read by the latency breakdown when the frame is presented).
    nonisolated final class Stamp: @unchecked Sendable {
        var commitEnd: CFTimeInterval = 0
        var lowLatency = false
        /// The update's completion deadline and model time (UIUpdateInfo).
        var deadline: CFTimeInterval = 0
        var modelTime: CFTimeInterval = 0
    }
    private(set) var lastStamp: Stamp?
    static let measuresCommits = InkLatency.isEnabled

    /// One render per update; `lowLatency` when called in the low-latency part of the update.
    var onFrame: ((_ lowLatency: Bool) -> Void)?
    /// Whether a frame is wanted (input arrived or `requestFrame`): the owner sets it.
    var isDirty: () -> Bool = { false }
    private(set) var stats = Stats()
    /// Every pacer's counters since launch (run reports).
    private(set) static var total = Stats()
    private(set) var isRunning = false
    private var continuous = false
    private var lastModelTime: TimeInterval = -1

    #if !targetEnvironment(macCatalyst)
    private var updateLink: UIUpdateLink?
    #endif
    private var displayLink: CADisplayLink?
    private weak var view: UIView?
    /// Immediate presentation was asked for (the link uses it only while `immediateAllowed`).
    let immediate: Bool

    init(view: UIView, immediate: Bool = false) {
        self.view = view
        self.immediate = immediate
        Self.watchTextInput() // normally already running since launch (NibApp.init)
        Self.pacers.add(self)
    }

    /// The encode_set_low_latency crash (SIGSEGV at 0x20 in the commit of a
    /// low-latency section, iPadOS 27.0 and 27.1) needs three things on one process: keyboard text
    /// input at any earlier time (one typed debug command was enough), immediate presentation on, and
    /// a real touch. With either of the first two missing it did not crash. So immediate presentation ends for the process once any text editing or keyboard
    /// starts (watched from launch, `watchTextInput`), and every running link drops it at once.
    private(set) static var immediateAllowed = true

    /// Latency test (`-inkPacerKeepLink YES|NO`): the link stays enabled after a stroke (without
    /// continuous updates it fires only when UIKit has an update anyway), so the next pen-down meets an
    /// enabled link. UIKit's low-latency dispatch came per stroke, all or none.
    /// `-inkPacerKeepLink <seconds>` keeps it enabled that long after the lift, then disables it. Default:
    /// 2 s while immediate presentation is in force, else off (iPad: immediate on, median stroke
    /// 18.0 and 18.3 ms touch to glass with 2 s against 22.1 and 21.4 with the link disabled at each lift,
    /// and 18.0 / 17.4 ms p50 in a later build; immediate off no gain, 25.0 and 25.7 ms, and D11 missed
    /// 8.4 percent against 3.7 to 3.9 without the linger).
    /// The old shape path's settle timer kept the link alive the same way.
    static let keepLinkSeconds: Double? = {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-inkPacerKeepLink"), i + 1 < a.count else { return nil }
        if ["YES", "true"].contains(a[i + 1]) { return .infinity }
        return max(0, Double(a[i + 1]) ?? 0)
    }()
    private var lingerOff: DispatchWorkItem?
    /// Latency test (`-inkPacerReassert YES|NO`): when an existing link is enabled again at a
    /// pen-down, set its immediate presentation and low-latency dispatch again (with the link disabled
    /// between strokes, immediate presentation reached glass one vsync after the commit on 3 of 14
    /// strokes; with the link kept enabled on 5 to 11 of 14).
    static let reasserts: Bool = {
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "-inkPacerReassert"), i + 1 < a.count { return ["YES", "1", "true"].contains(a[i + 1]) }
        return false
    }()
    private static let pacers = NSHashTable<InkFramePacer>.weakObjects()
    private static var watching = false

    /// Lead test (`-inkImmediateRearm <seconds>`, default off): immediate presentation comes back
    /// once the keyboard has been hidden that long with no new text input. Only to test whether the
    /// crash needs text input at any earlier time or only a keyboard up at the moment of the touch.
    static let rearmSeconds: Double? = {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-inkImmediateRearm"), i + 1 < a.count, let v = Double(a[i + 1]), v >= 0 else { return nil }
        return v
    }()
    private static var rearm: DispatchWorkItem?

    /// Lead test (`-inkAfterTextInput lowLatencyOff`, default off): after text input keep immediate
    /// presentation and turn off UIKit's low-latency event dispatch instead (the crash stack is in the
    /// low-latency section's commit).
    static let textEndsLowLatencyOnly = ProcessInfo.processInfo.arguments.contains("-inkAfterTextInput")
        && UserDefaults.standard.string(forKey: "inkAfterTextInput") == "lowLatencyOff"
    private(set) static var lowLatencyAllowed = true

    /// Watches text input for the whole process. Called at launch (NibApp.init), so text typed before
    /// any page opens (a library rename, a search) also ends immediate presentation: the crash needs
    /// text input at any earlier time in the process. Idempotent.
    static func watchTextInput() {
        guard !watching else { return }
        watching = true
        let names = [UIResponder.keyboardWillShowNotification, UIResponder.keyboardWillChangeFrameNotification,
                     UITextField.textDidBeginEditingNotification, UITextView.textDidBeginEditingNotification]
        for n in names {
            NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { endImmediatePresentation() }
            }
        }
        if rearmSeconds != nil {
            NotificationCenter.default.addObserver(forName: UIResponder.keyboardDidHideNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { scheduleRearm() }
            }
        }
    }

    static func endImmediatePresentation() {
        rearm?.cancel()
        rearm = nil
        if textEndsLowLatencyOnly {
            guard lowLatencyAllowed else { return }
            lowLatencyAllowed = false
            InkFrameLedger.fact("lowLatency", "off after text input")
            #if !targetEnvironment(macCatalyst)
            for p in pacers.allObjects { p.updateLink?.wantsLowLatencyEventDispatch = false }
            #endif
            return
        }
        guard immediateAllowed else { return }
        immediateAllowed = false
        InkFrameLedger.fact("immediate", "off after text input")
        #if !targetEnvironment(macCatalyst)
        for p in pacers.allObjects { p.updateLink?.wantsImmediatePresentation = false }
        #endif
    }

    private static func scheduleRearm() {
        guard let seconds = rearmSeconds, !immediateAllowed else { return }
        rearm?.cancel()
        let item = DispatchWorkItem {
            MainActor.assumeIsolated {
                rearm = nil
                immediateAllowed = true
                InkFrameLedger.fact("immediate", "on again after keyboard hidden \(seconds) s")
                #if !targetEnvironment(macCatalyst)
                for p in pacers.allObjects where p.immediate { p.updateLink?.wantsImmediatePresentation = true }
                #endif
            }
        }
        rearm = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    func invalidate() {
        wakeEnd?.cancel()
        wakeEnd = nil
        displayLink?.invalidate()
        displayLink = nil
        #if !targetEnvironment(macCatalyst)
        updateLink?.requiresContinuousUpdates = false
        updateLink?.isEnabled = false
        updateLink = nil
        #endif
        isRunning = false
    }

    func start() {
        guard !isRunning, let view else { return }
        isRunning = true
        lingerOff?.cancel()
        lingerOff = nil
        #if targetEnvironment(macCatalyst)
        if displayLink == nil {
            let proxy = PacerProxy()
            proxy.pacer = self
            let link = EnergyRegistry.displayLink("inkPacer", target: proxy, selector: #selector(PacerProxy.tick(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
        displayLink?.isPaused = false
        #else
        if updateLink == nil {
            let link = UIUpdateLink(view: view)
            EnergyRegistry.track(link, "inkPacer")
            link.wantsLowLatencyEventDispatch = Self.lowLatencyAllowed
            link.wantsImmediatePresentation = immediate && Self.immediateAllowed
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
            link.addAction(to: .afterEventDispatch) { [weak self] _, info in self?.afterEventDispatch(info) }
            link.addAction(to: .afterLowLatencyEventDispatch) { [weak self] _, info in self?.afterLowLatency(info) }
            // After each commit: the ledger's commit mark (the run loop observer misses low-latency
            // commits) and, with latency measured, the commit time of the frame.
            if Self.measuresCommits || InkFrameLedger.isEnabled {
                let measures = Self.measuresCommits
                link.addAction(to: .afterCATransactionCommit) { [weak self] _, _ in
                    InkFrameLedger.markCommit()
                    if measures { self?.committed(lowLatency: false) }
                }
                link.addAction(to: .afterLowLatencyCATransactionCommit) { [weak self] _, _ in
                    InkFrameLedger.markCommit()
                    if measures { self?.committed(lowLatency: true) }
                }
            }
            updateLink = link
        }
        updateLink?.isEnabled = true
        if Self.reasserts, let link = updateLink {
            let want = immediate && Self.immediateAllowed
            link.wantsLowLatencyEventDispatch = false
            link.wantsLowLatencyEventDispatch = Self.lowLatencyAllowed
            link.wantsImmediatePresentation = false
            link.wantsImmediatePresentation = want
        }
        if continuous { updateLink?.requiresContinuousUpdates = true }
        #endif
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        continuous = false
        lastUpdateModelTime = 0
        lastCallbackWall = 0
        armedFrames = 0
        lateInARow = 0
        earlySeen = 0
        earlyLate = 0
        earlyDone = false
        drainLate = 0
        drainHold = 0
        skipNextFrame = false
        baseline.removeAll(keepingCapacity: true)
        displayLink?.isPaused = true
        #if !targetEnvironment(macCatalyst)
        if let updateLink {
            // Turning continuous updates off before disabling: the device traps when an enabled link
            // without actions requests them, and a stale request would keep the display at 120 Hz.
            updateLink.requiresContinuousUpdates = false
            let keep = Self.keepLinkSeconds ?? (immediate && Self.immediateAllowed ? 2 : 0)
            if keep == 0 {
                updateLink.isEnabled = false
            } else if keep.isFinite {
                let item = DispatchWorkItem { [weak self] in
                    guard let self, !isRunning else { return }
                    self.updateLink?.isEnabled = false
                }
                lingerOff = item
                DispatchQueue.main.asyncAfter(deadline: .now() + keep, execute: item)
            }
            if prewarming {
                lingerOff?.cancel()
                lingerOff = nil
                updateLink.isEnabled = true
                updateLink.requiresContinuousUpdates = true
            } else if Self.hoverWake != .off {
                // The last stroke ended: stay awake while the Pencil hovers, then `hoverLinger` seconds.
                holdAwake()
                if !hovering { scheduleWakeEnd() }
            }
        }
        #endif
    }

    // MARK: Hover wake

    /// What the Apple Pencil's hover does to the display (`-inkHoverWake off|link`, default `off`): `link`
    /// starts the update link with continuous updates when the Pencil enters the hover range and keeps it
    /// `hoverLinger` seconds after the hover or the last stroke ends, then stops it; `off` does nothing.
    /// Off by default. Its reason was a 55 ms first ink from finger runs; the real
    /// Pencil shows 19.4 ms p50 in a field log, and the link cost 370 against 247 wake-ups per second
    /// without keeping the panel awake. The `frames` mode (presents while idle) is gone.
    enum HoverWake: String { case off, link }
    static let hoverWake: HoverWake = {
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "-inkHoverWake"), i + 1 < a.count, let m = HoverWake(rawValue: a[i + 1]) { return m }
        return .off
    }()
    /// Seconds the wake lasts after the hover or the last stroke ends (`-inkHoverLinger <s>`, default 3).
    static let hoverLinger: Double = {
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "-inkHoverLinger"), i + 1 < a.count, let v = Double(a[i + 1]), v >= 0 { return v }
        return 3
    }()
    /// Test only (`-inkHoverSim YES`): finger touches cannot hover, so the surface reports the Pencil as
    /// hovering for as long as it is on screen: the wake's best case (the pen always near before a touch).
    static let hoverSim = ProcessInfo.processInfo.arguments.contains("-inkHoverSim")
        && UserDefaults.standard.bool(forKey: "inkHoverSim")
    private(set) var hovering = false
    private(set) var awake = false
    private var wakeEnd: DispatchWorkItem?
    /// Wakes started and update callbacks while awake without input (run reports and field logs).
    private(set) static var wakes = 0
    private(set) static var wakeUpdates = 0

    /// The Pencil entered (`near`) or left the hover range over this page.
    func hover(_ near: Bool) {
        guard Self.hoverWake != .off, near != hovering else { return }
        hovering = near
        #if !targetEnvironment(macCatalyst)
        if near {
            holdAwake()
        } else if !isRunning {
            scheduleWakeEnd()
        }
        #endif
    }

    #if !targetEnvironment(macCatalyst)
    private func holdAwake() {
        wakeEnd?.cancel()
        wakeEnd = nil
        if !awake {
            awake = true
            Self.wakes += 1
            InkFrameLedger.fact("hoverWake", hovering ? "on (hover)" : "on (after stroke)")
        }
        guard !isRunning else { return }
        if updateLink == nil { start(); stop(); return } // creates the link; stop() comes back here
        lingerOff?.cancel()
        lingerOff = nil
        updateLink?.isEnabled = true
        updateLink?.requiresContinuousUpdates = true
    }

    private func scheduleWakeEnd() {
        wakeEnd?.cancel()
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.endWake() }
        }
        wakeEnd = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hoverLinger, execute: item)
    }

    private func endWake() {
        wakeEnd = nil
        guard awake, !hovering else { return }
        awake = false
        InkFrameLedger.fact("hoverWake", "off")
        guard !isRunning, !prewarming, let updateLink else { return }
        updateLink.requiresContinuousUpdates = false
        if Self.keepLinkSeconds != .infinity { updateLink.isEnabled = false }
    }
    #endif

    /// Pre-warm experiment (`-inkPacerPrewarm YES`, default off): while the surface is in a window the
    /// update link stays enabled with continuous updates (nothing is drawn: the surface is not dirty), so the
    /// display never idles before pen-down (the trace showed it waking on demand).
    static let prewarmEnabled = ProcessInfo.processInfo.arguments.contains("-inkPacerPrewarm")
        && UserDefaults.standard.bool(forKey: "inkPacerPrewarm")
    private(set) var prewarming = false

    func setPrewarm(_ on: Bool) {
        guard Self.prewarmEnabled, on != prewarming else { return }
        prewarming = on
        #if !targetEnvironment(macCatalyst)
        if on {
            InkFrameLedger.fact("prewarm", "on")
            if !isRunning { start(); stop() } // stop() keeps the link enabled while prewarming
        } else if !isRunning, let updateLink {
            updateLink.requiresContinuousUpdates = false
            updateLink.isEnabled = false
        }
        #endif
    }

    /// Updates even without input until the next frame renders.
    func requestFrame() {
        start()
        guard !continuous else { return }
        continuous = true
        #if !targetEnvironment(macCatalyst)
        updateLink?.requiresContinuousUpdates = true
        #endif
    }

    private func rendered(lowLatency: Bool) {
        stats.renders += 1
        Self.total.renders += 1
        if lowLatency { stats.lowLatencyRenders += 1; Self.total.lowLatencyRenders += 1 }
        if continuous {
            continuous = false
            #if !targetEnvironment(macCatalyst)
            updateLink?.requiresContinuousUpdates = false
            #endif
        }
    }

    /// A frame rendered for an update with presentation estimate `estimated` reached the screen at
    /// `presented` (seconds, CACurrentMediaTime base). Two late frames in a row restart the link.
    func notePresented(estimated: CFTimeInterval, presented: CFTimeInterval) {
        guard isRunning, estimated > 0, presented > 0 else { return }
        let delta = presented - estimated
        if Self.drainEnabled {
            if drainHold > 0 {
                drainHold -= 1
            } else if delta > 0.75 * frameDuration {
                drainLate += 1
                if drainLate >= 3 {
                    drainLate = 0
                    drainHold = 6
                    skipNextFrame = true
                    stats.drains += 1
                    Self.total.drains += 1
                }
            } else {
                drainLate = 0
            }
        }
        if Self.earlyResyncEnabled, !earlyDone {
            earlySeen += 1
            if delta > 0.75 * frameDuration { earlyLate += 1 }
            if earlySeen >= Self.earlyFrames {
                earlyDone = true
                if earlyLate == earlySeen { stats.resyncEarly += 1; Self.total.resyncEarly += 1; scheduleResync(late: false) }
            }
        }
        if baseline.count < 4 {
            baseline.append(delta)
            return
        }
        guard armedFrames > 0 else { lateInARow = 0; return }
        armedFrames -= 1
        if delta > (baseline.min() ?? delta) + 0.75 * frameDuration {
            lateInARow += 1
            if lateInARow >= 4, Self.resyncEnabled { armedFrames = 0; scheduleResync(late: true) }
        } else {
            lateInARow = 0
        }
    }

    private func scheduleResync(late: Bool) {
        let now = CACurrentMediaTime()
        guard !resyncPending, now - lastResync > 0.25 else { return }
        resyncPending = true
        lastResync = now
        if late { stats.resyncLate += 1; Self.total.resyncLate += 1 }
        lateInARow = 0
        // After this update's actions: replace the link (a disabled and re-enabled link keeps its
        // phase; a new one starts a new low-latency phase), as the lift's stop and the next pen-down do.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            resyncPending = false
            guard isRunning else { return }
            #if !targetEnvironment(macCatalyst)
            let wasContinuous = continuous
            updateLink?.requiresContinuousUpdates = false
            updateLink?.isEnabled = false
            updateLink = nil
            isRunning = false
            start()
            if wasContinuous { continuous = true; updateLink?.requiresContinuousUpdates = true }
            #endif
            stats.resyncs += 1
            Self.total.resyncs += 1
        }
    }

    #if !targetEnvironment(macCatalyst)
    private func afterEventDispatch(_ info: UIUpdateInfo) {
        stats.updates += 1
        Self.total.updates += 1
        do {
            let now = CACurrentMediaTime()
            if lastCallbackWall > 0, now - lastCallbackWall > 2.5 * frameDuration, now - lastCallbackWall < 0.25 {
                armedFrames = 30
                stats.resyncGap += 1
                Self.total.resyncGap += 1
            }
            lastCallbackWall = now
            // The period: the shortest of the last 32 gaps between updates (1/130 to 1/24 s).
            if lastUpdateModelTime > 0 {
                let d = info.modelTime - lastUpdateModelTime
                if d > 1.0 / 130, d < 1.0 / 24 {
                    recentGaps.append(d)
                    if recentGaps.count > 32 { recentGaps.removeFirst(recentGaps.count - 32) }
                    frameDuration = recentGaps.min() ?? d
                    periodSeen = true
                }
            }
            lastUpdateModelTime = info.modelTime
        }
        guard isDirty() else {
            if awake, !isRunning { Self.wakeUpdates += 1 }
            return
        }
        // The pen's events of this update come in the low-latency phase: render once, after them.
        if info.isLowLatencyEventDispatchConfirmed, !info.isPerformingLowLatencyPhases { return }
        // Confirmation is rarely known yet in this phase, so every refresh while writing
        // presented a normal-phase frame and 2.4 ms later a low-latency one that replaced it (12,150 frames never
        // shown). While input frames run (the previous update rendered in the low-latency phase) this phase skips;
        // if the low-latency phase does not come, the next update's normal phase renders (one update late at most).
        if Self.skipNormalWhileInput, lastRenderWasLowLatency, lowLatencyMissed == 0,
           CACurrentMediaTime() - lastLowLatencyWall < 2.5 * frameDuration {
            lowLatencyMissed = 1
            stats.normalSkips += 1
            Self.total.normalSkips += 1
            return
        }
        lowLatencyMissed = 0
        lastRenderWasLowLatency = false
        frame(info, lowLatency: false)
    }

    private func afterLowLatency(_ info: UIUpdateInfo) {
        guard isDirty() else { return }
        lowLatencyMissed = 0
        lastRenderWasLowLatency = true
        lastLowLatencyWall = CACurrentMediaTime()
        frame(info, lowLatency: true)
    }

    /// `-inkPacerNormalPhase YES`: render in the normal phase while input frames run, as it did before.
    static let skipNormalWhileInput: Bool = !(ProcessInfo.processInfo.arguments.contains("-inkPacerNormalPhase")
        && UserDefaults.standard.bool(forKey: "inkPacerNormalPhase"))
    private var lastRenderWasLowLatency = false
    private var lastLowLatencyWall: CFTimeInterval = 0
    private var lowLatencyMissed = 0

    private func frame(_ info: UIUpdateInfo, lowLatency: Bool) {
        // Never twice in one update.
        guard info.modelTime != lastModelTime else { return }
        lastModelTime = info.modelTime
        if skipNextFrame {
            skipNextFrame = false
            InkFrameLedger.fact("drain", "skipped an input frame")
            return
        }
        lastEstimatedPresentation = info.estimatedPresentationTime
        if immediate, info.isImmediatePresentationExpected { stats.immediateExpected += 1; Self.total.immediateExpected += 1 }
        if updateLink?.wantsImmediatePresentation == true { stats.immediateLinkFrames += 1; Self.total.immediateLinkFrames += 1 }
        if Self.measuresCommits {
            let s = Stamp()
            s.lowLatency = lowLatency
            s.deadline = info.completionDeadlineTime
            s.modelTime = info.modelTime
            lastStamp = s
        }
        onFrame?(lowLatency)
        rendered(lowLatency: lowLatency)
    }

    private func committed(lowLatency: Bool) {
        guard let s = lastStamp, s.commitEnd == 0, s.lowLatency == lowLatency else { return }
        s.commitEnd = CACurrentMediaTime()
    }
    #endif

    fileprivate func tick() {
        stats.updates += 1
        Self.total.updates += 1
        guard isDirty() else {
            if !continuous { displayLink?.isPaused = true; isRunning = false }
            return
        }
        onFrame?(false)
        rendered(lowLatency: false)
    }
}

/// CADisplayLink keeps its target: the proxy holds the pacer weakly (Mac Catalyst).
private final class PacerProxy: NSObject {
    weak var pacer: InkFramePacer?

    @objc func tick(_ link: CADisplayLink) {
        guard let pacer else {
            link.invalidate()
            return
        }
        pacer.tick()
    }
}
