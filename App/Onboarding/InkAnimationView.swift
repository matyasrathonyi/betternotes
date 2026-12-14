import SwiftUI
import UIKit
import NibInk
import NibInkFile
import NibStroke

/// Onboarding: a drawing written in Nib Ink (`App/Onboarding/Visuals/<asset>.nibink`) played as the
/// writer drew it, in the onboarding palette, on every onboarding screen.
///
/// - Plays once each time it enters a window and holds the finished drawing; it replays only when it leaves the
///   window and comes back. Rotation and resize keep the playhead.
/// - `progress` (screen C): nil plays the whole drawing. A value 0...1 shows the drawing's groups in steps
///   (`InkTimeline.groupsShown`): the first group (the shelf) always, then one more per equal step; each newly earned
///   group is drawn in quickly. `atOnce` (screen C's head start): the groups earned within that much progress show
///   whole on the first frame of each appearance instead of drawing in.
/// - `repeats` (the library banner's scribble): after finishing it holds about a second, fades and draws again, until
///   set false (it then finishes the pass under way and holds). Ignored in progress mode.
/// - Reduce Motion (observed live): the finished drawing (or the groups earned) as a still with a 0.2 s cross-fade;
///   no repeat.
/// - Zero work at rest: the display link runs only while ink is moving and the view is in a window.
/// - VoiceOver: one image element with `accessibilityLabel`.
///
/// The drawing is aspect-fitted and centred in the bounds; give it a size from layout.
@MainActor
final class InkAnimationView: UIView {
    /// Which renderer draws the ink.
    enum Path: String {
        /// Nib's display core (`InkSurfaceView`): the editor's own Metal ink.
        case surface
        /// Core Graphics vectors (`EngineInk.image`): the finished strokes as one bitmap, the stroke under way as a
        /// second, sized to that stroke.
        case image
    }

    var asset: String { didSet { if asset != oldValue { load() } } }
    var palette: OnboardingPalette { didSet { if palette != oldValue { recolor() } } }
    /// 1 is the writer's pace (pauses between strokes capped at 0.3 s).
    var speed: Double = 1 { didSet { playback.speed = speed } }
    var progress: Double? { didSet { if progress != oldValue { progressChanged() } } }
    var repeats: Bool = false { didSet { if repeats, !oldValue, finishedAt != nil, link == nil { scheduleRepeat() } } }
    var onFinished: (() -> Void)?
    /// Progress mode: the share of progress whose groups show at once on an appearance (`InkPlayback.atOnce`).
    let atOnce: Double?

    let path: Path
    /// The drawing in time and its playhead (NibKit, tested there): every rule about what may show.
    private var playback = InkPlayback(timeline: InkTimeline([]))
    private var timeline: InkTimeline { playback.timeline }
    private let renderer: any InkAnimationRenderer
    private var link: CADisplayLink?
    private var lastTimestamp: CFTimeInterval?
    /// Set when the run ended (cleared by a replay); the hold before a repeat counts from it.
    private var finishedAt: CFTimeInterval?
    private var repeatWork: Task<Void, Never>?
    /// Whether this appearance has started its run (cleared when the view leaves the window).
    private var started = false
    /// Last state handed to the renderer, so a frame that changes nothing draws nothing.
    private var shown: (finished: Int, partialPoints: Int)?

    /// DEBUG frame meter (the debug scene shows it): frames and the longest gap of the last run.
    private(set) var meterFrames = 0
    private(set) var meterWorst: CFTimeInterval = 0
    private(set) var meterSpan: CFTimeInterval = 0
    /// DEBUG: when the run started, the first frame with ink, and the renderer's time per drawn frame.
    private var meterStart: CFTimeInterval = 0
    private var meterFirstInk: CFTimeInterval?
    private var meterDraw: (count: Int, total: CFTimeInterval, worst: CFTimeInterval) = (0, 0, 0)
    /// DEBUG: whole groups on the first drawn frame of this appearance (UI tests, screen C's head start).
    private var firstFrameGroups: Int?

    init(asset: String, palette: OnboardingPalette = .standard, speed: Double = 1, progress: Double? = nil,
         atOnce: Double? = nil, repeats: Bool = false, accessibilityLabel: String, path: Path? = nil) {
        self.asset = asset
        self.palette = palette
        self.speed = speed
        self.progress = progress
        self.atOnce = atOnce
        self.repeats = repeats
        let chosen = path ?? Self.defaultPath
        self.path = chosen
        renderer = chosen == .surface ? SurfaceRenderer() : ImageRenderer()
        super.init(frame: .zero)
        isOpaque = false
        backgroundColor = nil
        clipsToBounds = false
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        self.accessibilityLabel = accessibilityLabel
        accessibilityTraits = .image
        addSubview(renderer.view)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (v: InkAnimationView, _) in v.recolor() }
        NotificationCenter.default.addObserver(self, selector: #selector(reduceMotionChanged),
                                               name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(powerStateChanged),
                                               name: .NSProcessInfoPowerStateDidChange, object: nil)
        load()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The system's Reduce Motion, or (DEBUG) `debugReduceMotion` when set: `-NibReduceMotion on|off`, or the debug
    /// scene's switch, which posts the system's change notification so a change is seen live as the real one is.
    static var reduceMotion: Bool {
        #if DEBUG
        if let forced = debugReduceMotion { return forced }
        #endif
        return UIAccessibility.isReduceMotionEnabled
    }

    #if DEBUG
    static var debugReduceMotion: Bool? = {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-NibReduceMotion"), i + 1 < a.count else { return nil }
        return a[i + 1] == "on"
    }()
    #endif

    /// `-NibInkAnimationPath surface|image` (DEBUG) picks the renderer; otherwise Core Graphics in Line and wash order:
    /// the display core draws the highlighter as the editor does, multiplied into what is behind the view, which
    /// leaves nothing of a wash on the dark background and tints the lines a wash crosses.
    static var defaultPath: Path {
        #if DEBUG
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "-NibInkAnimationPath"), i + 1 < a.count, let p = Path(rawValue: a[i + 1]) { return p }
        #endif
        return .image
    }

    // MARK: Idle

    /// The one switch for the idle motion after a drawing has drawn in.
    /// `-NibInkIdle NO` turns it off for a run; changing this
    /// constant turns it off for good. Never under Reduce Motion, never while a drawing repeats.
    static let idleByDefault = true
    static var idle: Bool { UserDefaults.standard.object(forKey: "NibInkIdle") as? Bool ?? idleByDefault }
    /// How far the washes drift (points) and how long one round takes (seconds).
    static let idleDrift: CGFloat = 1.6
    static let idlePeriod: CFTimeInterval = 7
    /// Battery: the drift runs briefly, then rests. Rounds of the drift before it rests, 2 (about 14 s);
    /// `-NibInkIdleRounds 0` drifts for as long as the drawing shows (the old way), another number that many rounds.
    /// On the iPad (0 percent brightness) the empty library with its endless drift drew 1550 to 1670 mW against 1345 mW
    /// for a library with one item: the 15 Hz drift keeps the display and the render server from resting.
    static let idleRoundsDefault = 2
    static var idleRounds: Float? {
        let d = UserDefaults.standard
        let n = d.object(forKey: "NibInkIdleRounds") == nil ? idleRoundsDefault : d.integer(forKey: "NibInkIdleRounds")
        return n > 0 ? Float(n) : nil
    }
    /// Low Power Mode: no idle drift (the system's signal to drop what is decorative). Read live.
    static var lowPower: Bool { ProcessInfo.processInfo.isLowPowerModeEnabled }

    /// The drawing's bytes: `<asset>.nibink` in the app bundle, or (DEBUG) an absolute path to any `.nibink` file.
    static func data(for asset: String) -> Data? {
        #if DEBUG
        if asset.hasPrefix("/") { return try? Data(contentsOf: URL(fileURLWithPath: asset)) }
        #endif
        guard let url = Bundle.main.url(forResource: asset, withExtension: NibInkFile.fileExtension) else { return nil }
        return try? Data(contentsOf: url)
    }

    // MARK: Loading and colour

    private func load() {
        var t = (Self.data(for: asset)).flatMap { try? InkTimeline(nibInk: $0) } ?? InkTimeline([])
        t.recolor(palette.inks(for: traitCollection.userInterfaceStyle))
        playback = InkPlayback(timeline: t, speed: speed, progress: progress, atOnce: atOnce)
        renderer.invalidate()
        shown = nil
        setNeedsLayout()
        if window != nil { restart() }
    }

    private func recolor() {
        playback.recolor(palette.inks(for: traitCollection.userInterfaceStyle))
        renderer.invalidate()
        shown = nil
        draw()
    }

    // MARK: Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = timeline.size
        guard size.width > 0, size.height > 0, bounds.width > 0, bounds.height > 0 else {
            renderer.view.frame = .zero
            return
        }
        // Aspect fit inside an inset of 16 pt or 4 percent of the short side, whichever is larger (the timeline's own
        // margin keeps antialiased edges and round caps inside the renderer's bounds).
        let inset = max(16, 0.04 * min(bounds.width, bounds.height))
        let room = bounds.insetBy(dx: inset, dy: inset)
        guard room.width > 0, room.height > 0 else {
            renderer.view.frame = .zero
            return
        }
        let k = min(room.width / size.width, room.height / size.height)
        let fitted = CGSize(width: size.width * k, height: size.height * k)
        let scale = max(window?.screen.scale ?? traitCollection.displayScale, 1)
        // Whole pixels for the origin, so the ink does not shimmer between layouts.
        let origin = CGPoint(x: ((bounds.midX - fitted.width / 2) * scale).rounded() / scale,
                             y: ((bounds.midY - fitted.height / 2) * scale).rounded() / scale)
        let frame = CGRect(origin: origin, size: fitted)
        if renderer.view.frame != frame || renderer.fitScale != k {
            renderer.view.frame = frame
            renderer.layout(drawing: size, fitScale: k, screenScale: scale)
            shown = nil
            draw()
        }
    }

    // MARK: Appearance

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            if !started { restart() }
        } else {
            // Leaves the window: all work stops; the next appearance plays again.
            stopLink()
            renderer.stopIdle()
            repeatWork?.cancel()
            repeatWork = nil
            started = false
        }
    }

    /// Plays from the start (or shows the still under Reduce Motion).
    func replay() {
        started = false
        restart()
    }

    private func restart() {
        guard window != nil else { return }
        #if DEBUG
        print("NIBINKANIM \(asset) appeared, \(path.rawValue) path, reduceMotion \(Self.reduceMotion ? "on" : "off")")
        #endif
        started = true
        finishedAt = nil
        renderer.stopIdle()
        repeatWork?.cancel()
        repeatWork = nil
        playback.start()
        meterStart = CACurrentMediaTime()
        meterFirstInk = nil
        meterDraw = (0, 0, 0)
        firstFrameGroups = nil
        if Self.reduceMotion {
            showStill(crossFade: false)
            return
        }
        renderer.view.alpha = 1
        shown = nil
        draw()
        startLink()
    }

    /// The finished state (or the earned groups) at once in 0.2 s: faded in on an appearance (the drawing may not be
    /// laid out yet; it draws when it is, under the fade), cross-faded from what shows otherwise.
    private func showStill(crossFade: Bool) {
        stopLink()
        playback.finish()
        if crossFade {
            renderer.view.alpha = 1
            UIView.transition(with: self, duration: NibMotion.dissolve, options: [.transitionCrossDissolve, .allowUserInteraction]) {
                self.shown = nil
                self.draw()
            }
        } else {
            renderer.view.alpha = 0
            shown = nil
            draw()
            NibMotion.animate(NibMotion.dissolve) { self.renderer.view.alpha = 1 }
        }
        finished()
    }

    /// Low Power Mode on: the drift stops at once; off: a finished, shown, non-repeating drawing drifts again.
    /// The notification comes on any thread.
    @objc nonisolated private func powerStateChanged() {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.applyPowerState() }
        }
    }

    private func applyPowerState() {
        guard window != nil, started else { return }
        if Self.lowPower {
            renderer.stopIdle()
        } else if Self.idle, !Self.reduceMotion, !repeats, finishedAt != nil, link == nil {
            renderer.startIdle()
        }
    }

    @objc private func reduceMotionChanged() {
        #if DEBUG
        print("NIBINKANIM \(asset) reduceMotion \(Self.reduceMotion ? "on" : "off")")
        #endif
        guard window != nil, started else { return }
        if Self.reduceMotion {
            renderer.stopIdle()
            repeatWork?.cancel()
            repeatWork = nil
            if link != nil || renderer.view.alpha < 1 { showStill(crossFade: true) }
        }
    }

    // MARK: Progress

    private func progressChanged() {
        let change = playback.setProgress(progress)
        #if DEBUG
        print("NIBINKANIM \(asset) progress \(progress.map { String(format: "%.3f", $0) } ?? "nil") \(change) clock "
              + String(format: "%.3f target %.3f rate %.2f", playback.clock, playback.target, playback.rate)
              + " link \(link != nil)")
        #endif
        guard window != nil, started else { return }
        switch change {
        case .none:
            return
        case .restart:
            restart()
        case .snap:
            showStill(crossFade: true)
        case .drawIn:
            if Self.reduceMotion {
                showStill(crossFade: true)
            } else {
                finishedAt = nil
                renderer.stopIdle()
                startLink()
            }
        }
    }

    // MARK: Clock

    private func startLink() {
        guard link == nil, window != nil else { return }
        let l = EnergyRegistry.displayLink("inkAnimation", target: self, selector: #selector(tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
        lastTimestamp = nil
        meterFrames = 0
        meterWorst = 0
        meterSpan = 0
    }

    private func stopLink() {
        link?.invalidate()
        link = nil
        lastTimestamp = nil
    }

    @objc private func tick(_ l: CADisplayLink) {
        if let last = lastTimestamp {
            let gap = l.timestamp - last
            meterFrames += 1
            meterWorst = max(meterWorst, gap)
            meterSpan += gap
            // A long gap (the app was in the background, a hitch) does not jump the drawing ahead.
            playback.advance(min(max(gap, 0), 1.0 / 30))
        }
        lastTimestamp = l.timestamp
        draw()
        if !playback.isRunning {
            stopLink()
            finished()
        }
    }

    /// DEBUG: the frame meter of the last finished run, also printed (`NIBINKANIM ...`).
    static var lastMeter = ""

    private func finished() {
        #if DEBUG
        if meterFrames > 0 {
            Self.lastMeter = "\(path.rawValue) path, " + String(format: "%d frames, %.0f fps mean, worst gap %.1f ms",
                                    meterFrames, Double(meterFrames) / max(meterSpan, 1e-6), meterWorst * 1000)
                + String(format: ", first ink %.1f ms, draw mean %.2f ms worst %.2f ms over %d draws",
                         (meterFirstInk ?? 0) * 1000, meterDraw.total / Double(max(meterDraw.count, 1)) * 1000,
                         meterDraw.worst * 1000, meterDraw.count)
            print("NIBINKANIM \(asset) \(Self.lastMeter)")
        }
        #endif
        finishedAt = CACurrentMediaTime()
        onFinished?()
        if repeats {
            scheduleRepeat()
        } else if Self.idle, !Self.reduceMotion, !Self.lowPower, window != nil {
            renderer.startIdle()
        }
    }

    private func scheduleRepeat() {
        guard progress == nil, !Self.reduceMotion, window != nil, repeatWork == nil else { return }
        repeatWork = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, !Task.isCancelled else { return }
            self.repeatWork = nil
            guard self.repeats, self.window != nil, !Self.reduceMotion else { return }
            NibMotion.animate(NibMotion.fadeAway, options: [.curveEaseIn]) {
                self.renderer.view.alpha = 0
            } completion: { _ in
                guard self.repeats, self.window != nil else { self.renderer.view.alpha = 1; return }
                self.restart()
            }
        }
    }

    // MARK: Drawing

    private func draw() {
        guard renderer.fitScale > 0 else { return }
        let (finished, partial) = playback.frame()
        let state = (finished: finished, partialPoints: partial?.points.count ?? 0)
        if let s = shown, s == state { return }
        shown = state
        #if DEBUG
        // UI tests read the whole groups on screen now and on this appearance's first frame (screen C's books at 0
        // percent).
        let entries = timeline.entries
        let groups = finished < entries.count ? entries[finished].group : timeline.groupCount
        if firstFrameGroups == nil { firstFrameGroups = groups }
        accessibilityValue = "groups \(groups), first \(firstFrameGroups ?? groups)"
        #endif
        let t0 = CACurrentMediaTime()
        renderer.show(timeline.entries[..<finished].map(\.stroke), finishedCount: finished, partial: partial)
        let t1 = CACurrentMediaTime()
        meterDraw = (meterDraw.count + 1, meterDraw.total + t1 - t0, max(meterDraw.worst, t1 - t0))
        if meterFirstInk == nil, finished > 0 || partial != nil { meterFirstInk = t1 - meterStart }
    }
}

// MARK: Renderers

@MainActor
private protocol InkAnimationRenderer: AnyObject {
    var view: UIView { get }
    var fitScale: CGFloat { get }
    /// The drawing is `drawing` page points; the view is `drawing * fitScale` points.
    func layout(drawing: CGSize, fitScale: CGFloat, screenScale: CGFloat)
    /// The first `finishedCount` strokes (`finished`) and the stroke under way. `finishedCount` only changes when
    /// `finished` does (a cache key).
    func show(_ finished: [EngineStroke], finishedCount: Int, partial: EngineStroke?)
    /// Colours changed: cached pictures are stale.
    func invalidate()
    /// The finished drawing's idle motion on and off (renderers without one ignore it).
    func startIdle()
    func stopIdle()
}

extension InkAnimationRenderer {
    func startIdle() {}
    func stopIdle() {}
}

/// Nib's display core: one `InkSurfaceView` the size of the fitted drawing, its camera set once per layout, the
/// strokes handed over whole on each change.
@MainActor
private final class SurfaceRenderer: InkAnimationRenderer {
    let surface = InkSurfaceView(frame: .zero)
    var view: UIView { surface }
    private(set) var fitScale: CGFloat = 0
    private var size = CGSize.zero

    func layout(drawing: CGSize, fitScale: CGFloat, screenScale: CGFloat) {
        self.fitScale = fitScale
        size = drawing
        surface.setVisible(pageRect: CGRect(origin: .zero, size: drawing), scale: fitScale)
    }

    func show(_ finished: [EngineStroke], finishedCount: Int, partial: EngineStroke?) {
        surface.setStrokes(partial.map { finished + [$0] } ?? finished)
    }

    func invalidate() {}
}

/// Core Graphics in Line and wash order (`LineWashRender`, NibInk): the washes (highlighter strokes) in one layer and
/// the lines in a second over it, so a wash shows on the dark background too and never tints a line. Each layer is a
/// canvas of its finished strokes (a finished stroke is added to it; it is drawn again only when the size or the colours
/// change) plus a bitmap of the stroke under way, sized to that stroke. `washes` holds the wash layers, for the idle drift.
@MainActor
private final class ImageRenderer: InkAnimationRenderer {
    let view = UIView()
    let washes = CALayer()
    private let washBase = CALayer()
    private let washLive = CALayer()
    private let lineBase = CALayer()
    private let lineLive = CALayer()
    private(set) var fitScale: CGFloat = 0
    private var screenScale: CGFloat = 1
    private var size = CGSize.zero
    private var baseCount: Int?
    private var counts: (wash: Int, line: Int)?
    private var washCanvas: LineWashRender.Canvas?
    private var lineCanvas: LineWashRender.Canvas?

    init() {
        view.isUserInteractionEnabled = false
        washes.actions = InkSurfaceView.noActions
        view.layer.addSublayer(washes)
        for l in [washBase, washLive] {
            l.actions = InkSurfaceView.noActions
            l.contentsGravity = .resize
            washes.addSublayer(l)
        }
        for l in [lineBase, lineLive] {
            l.actions = InkSurfaceView.noActions
            l.contentsGravity = .resize
            view.layer.addSublayer(l)
        }
    }

    func layout(drawing: CGSize, fitScale: CGFloat, screenScale: CGFloat) {
        self.fitScale = fitScale
        self.screenScale = screenScale
        size = drawing
        washes.frame = view.bounds
        washBase.frame = view.bounds
        lineBase.frame = view.bounds
        invalidate()
    }

    func invalidate() {
        baseCount = nil
        counts = nil
        washCanvas = nil
        lineCanvas = nil
    }

    func show(_ finished: [EngineStroke], finishedCount: Int, partial: EngineStroke?) {
        let k = fitScale * screenScale
        let rect = CGRect(origin: .zero, size: size)
        if baseCount != finishedCount {
            let w = finished.filter { LineWashRender.layer(of: $0) == .wash }
            let l = finished.filter { LineWashRender.layer(of: $0) == .line }
            // Each layer is a canvas strokes are added to: a newly finished stroke costs that stroke. A canvas is made
            // again (all its strokes drawn) only when the size or the colours change, or the drawing went back.
            func update(_ canvas: inout LineWashRender.Canvas?, drawn: Int?, strokes: [EngineStroke], layer: CALayer) {
                if strokes.isEmpty {
                    canvas = nil
                    layer.contents = nil
                    return
                }
                guard drawn != strokes.count else { return }
                var from = drawn ?? 0
                if canvas == nil || from > strokes.count {
                    canvas = LineWashRender.Canvas(rect: rect, scale: k)
                    from = 0
                }
                canvas?.add(Array(strokes[from...]))
                layer.contents = canvas?.image
            }
            update(&washCanvas, drawn: counts?.wash, strokes: w, layer: washBase)
            update(&lineCanvas, drawn: counts?.line, strokes: l, layer: lineBase)
            baseCount = finishedCount
            counts = (w.count, l.count)
        }
        guard let partial, !partial.bounds.isNull else {
            washLive.contents = nil
            lineLive.contents = nil
            return
        }
        let isWash = LineWashRender.layer(of: partial) == .wash
        let live = isWash ? washLive : lineLive
        (isWash ? lineLive : washLive).contents = nil
        // Whole pixels around the stroke, so the bitmap lands exactly on the base's grid.
        let b = partial.bounds
        let px = CGRect(x: floor(b.minX * k), y: floor(b.minY * k), width: ceil(b.maxX * k) - floor(b.minX * k),
                        height: ceil(b.maxY * k) - floor(b.minY * k))
        let box = CGRect(x: px.minX / k, y: px.minY / k, width: px.width / k, height: px.height / k)
        live.contents = LineWashRender.image(of: [partial], layer: isWash ? .wash : .line, rect: box, scale: k)
        live.frame = CGRect(x: box.minX * fitScale, y: box.minY * fitScale, width: box.width * fitScale,
                            height: box.height * fitScale)
    }

    // MARK: Idle

    /// The finished drawing's idle motion (`InkAnimationView.idle`): the washes drift slowly about a point, a little
    /// off their lines and back, as colour laid by hand sits off register. One Core Animation animation on one layer:
    /// no bitmap is drawn again; the render server moves the layer at a low frame rate.
    func startIdle() {
        guard washes.animation(forKey: "idle") == nil, washBase.contents != nil else { return }
        let a = CAKeyframeAnimation(keyPath: "transform.translation")
        let r = InkAnimationView.idleDrift
        a.values = [CGSize.zero, CGSize(width: -r, height: r * 0.6), CGSize(width: r * 0.2, height: r),
                    CGSize(width: r, height: -r * 0.2), CGSize.zero].map { NSValue(cgSize: $0) }
        a.calculationMode = .cubic
        a.duration = InkAnimationView.idlePeriod
        let rounds = InkAnimationView.idleRounds
        a.repeatCount = rounds ?? .infinity
        // A bounded drift ends where it began (zero), so it is removed when done and nothing is left to composite.
        a.isRemovedOnCompletion = rounds != nil
        a.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: 20, preferred: 15)
        washes.add(a, forKey: "idle")
    }

    func stopIdle() { washes.removeAnimation(forKey: "idle") }
}

// MARK: SwiftUI

/// `InkAnimationView` for SwiftUI screens. Size it from layout (`.frame`, a container); it has no size of its own.
struct InkAnimation: UIViewRepresentable {
    var asset: String
    var palette: OnboardingPalette = .standard
    var speed: Double = 1
    var progress: Double?
    var atOnce: Double? = nil
    var repeats: Bool = false
    var accessibilityLabel: String
    var path: InkAnimationView.Path? = nil
    var onFinished: (() -> Void)? = nil

    init(_ asset: String, palette: OnboardingPalette = .standard, speed: Double = 1, progress: Double? = nil,
         atOnce: Double? = nil, repeats: Bool = false, accessibilityLabel: String, path: InkAnimationView.Path? = nil,
         onFinished: (() -> Void)? = nil) {
        self.asset = asset
        self.palette = palette
        self.speed = speed
        self.progress = progress
        self.atOnce = atOnce
        self.repeats = repeats
        self.accessibilityLabel = accessibilityLabel
        self.path = path
        self.onFinished = onFinished
    }

    func makeUIView(context: Context) -> InkAnimationView {
        let v = InkAnimationView(asset: asset, palette: palette, speed: speed, progress: progress, atOnce: atOnce,
                                 repeats: repeats, accessibilityLabel: accessibilityLabel, path: path)
        v.onFinished = onFinished
        v.setContentHuggingPriority(.defaultLow, for: .horizontal)
        v.setContentHuggingPriority(.defaultLow, for: .vertical)
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        v.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return v
    }

    func updateUIView(_ v: InkAnimationView, context: Context) {
        v.asset = asset
        v.palette = palette
        v.speed = speed
        v.progress = progress
        v.repeats = repeats
        v.accessibilityLabel = accessibilityLabel
        v.onFinished = onFinished
    }
}
