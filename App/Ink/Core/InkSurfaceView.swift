import UIKit
import Metal
import QuartzCore
import os
import NibStroke

/// The ink display core: all of one page's engine ink on screen, in one Metal layer that is never
/// replaced.
///
/// One `CAMetalLayer` per page slot, created with the slot and kept for its life. It covers the visible
/// part of the page, snapped to whole screen pixels, and is drawn 1:1 at the current camera (the baked
/// scale times any zoom in progress). Every frame is one render pass with one pipeline (`NibInk.metal`):
/// clear, every finished stroke, then the stroke under the pen. So:
/// - the stroke under the pen and the finished stroke are the same shader, the same pieces and the same
///   pass: a lift changes no pixel, and there is no handoff, no settle timer and no layer swap;
/// - a scroll, zoom step or bake renders the visible ink as vectors for that frame's camera, presented in
///   the same Core Animation transaction that moves the page (`presentsWithTransaction`), so ink and
///   paper stay registered and a zoom is never a stretched bitmap;
/// - nothing presents when nothing changed (no display link while the pen is up and the page rests).
///
/// Frames are rendered at most once per run loop turn: input frames by the pacer (`InkFramePacer`, one per
/// display update while the pen is down), every other change (camera, strokes) just before Core
/// Animation commits (`InkSurfaceCommit`). Every present goes to the frame ledger as kind `.surface`
/// with the ids of every stroke it shows.
@MainActor final class InkSurfaceView: UIView {
    /// The one Metal layer (a sublayer: the view is a container the size of the page slot).
    private let metal = CAMetalLayer()

    static var isSupported: Bool { InkRenderer.shared != nil }

    // MARK: Counters (test hooks and run reports)

    /// Frames every surface presented (test hook `eframes=`: idle pages must present none).
    private(set) static var framesPresented = 0
    /// Frames rendered for input (pen down), and for everything else.
    private(set) static var liveFrames = 0
    private(set) static var otherFrames = 0
    /// Frames skipped because no drawable came within the timeout.
    private(set) static var droppedFrames = 0
    private static let live = NSHashTable<InkSurfaceView>.weakObjects()
    static var liveSurfaces: [InkSurfaceView] { live.allObjects }

    /// The graphite pass finished building; surfaces redraw (pencil strokes listed
    /// meanwhile draw from their next frame). When the build failed, every surface lists its
    /// pencil strokes again as plain pen lines (`InkSurfaceGraphite.plain`), on screen or not, so none stays
    /// invisible. Not DEBUG-only: the pass calls it in every build.
    static func graphiteReady() {
        let relist = InkSurfaceGraphite.plain
        for v in liveSurfaces {
            if relist, v.ink.relistPencilPlain() { v.setNeedsFrame("graphite failed: pencil plain") }
            if v.window != nil { v.setNeedsFrame("graphite ready") }
        }
    }

    /// Debug (`surf drawables N`, memory test): sets every surface's drawable count now.
    static func setDrawableCount(_ n: Int) {
        for v in live.allObjects { v.metal.maximumDrawableCount = n }
    }

    /// Drawable bytes the visible surfaces can hold (their size times the drawable count).
    static var totalTextureBytes: (bytes: Int, views: Int) {
        var bytes = 0, views = 0
        for v in live.allObjects where v.window != nil && !v.metal.isHidden {
            let b = Int(v.metal.drawableSize.width * v.metal.drawableSize.height) * 4 * v.metal.maximumDrawableCount
            if b > 4 * 4 { bytes += b + v.ink.cacheBytes; views += 1 }
            let h = v.highlight.layer
            if !h.isHidden { bytes += Int(h.drawableSize.width * h.drawableSize.height) * 4 * h.maximumDrawableCount }
        }
        return (bytes, views)
    }

    /// Memory accounting: drawable bytes of the visible surfaces alone, and their ink caches.
    static var drawableBytes: Int {
        live.allObjects.reduce(0) { $0 + ($1.window != nil ? $1.heldPixels : 0) } * 4 * drawableCount
    }
    static var cacheBytes: Int { live.allObjects.reduce(0) { $0 + ($1.window != nil && !$1.metal.isHidden ? $1.ink.cacheBytes : 0) } }
    static var budgetMB: Double {
        guard let w = live.allObjects.first(where: { $0.window != nil })?.window else { return 0 }
        return Double(budgetPixels(w)) * 4 * Double(drawableCount) / 1_048_576
    }

    // MARK: Drawable budget

    /// Ink drawables may take about 50 MB while zoomed, for all pages together. The
    /// budget is one window of pixels (capped at `maxDrawablePixels`) shared by every visible surface, times
    /// the drawable count: 48.6 MB on an 11 inch iPad, 50 MB on a 13 inch one.
    static func budgetPixels(_ window: UIWindow) -> CGFloat {
        let ds = max(window.screen.scale, 1)
        let full = (ceil(window.bounds.width * ds) + 2) * (ceil(window.bounds.height * ds) + 2)
        return min(full, maxDrawablePixels)
    }
    /// Pixels of one drawable this surface holds (0 while hidden): the ink layer's, plus the highlighter layer's
    /// while it shows (it takes the ink layer's size and count; two full-screen layers measured 96.9 MB
    /// outside the budget).
    private var heldPixels: Int {
        let d = metal.drawableSize
        let ink = metal.isHidden || d.width * d.height <= 1 ? 0 : Int(d.width * d.height)
        #if DEBUG
        if InkSurfaceProbe.budgetIgnoresHighlight { return ink }
        #endif
        let h = highlight.layer, hd = h.drawableSize
        return ink + (h.isHidden || hd.width * hd.height <= 1 ? 0 : Int(hd.width * hd.height))
    }
    /// Layers that take this surface's drawable size: the ink layer, and the highlighter layer when the page has
    /// highlighter ink. The room the budget leaves this surface is shared between them.
    private var sizedLayers: CGFloat {
        #if DEBUG
        if InkSurfaceProbe.budgetIgnoresHighlight { return 1 }
        #endif
        return highlight.hasInk ? 2 : 1
    }
    /// Pixels the other visible surfaces hold.
    private var othersPixels: CGFloat {
        CGFloat(Self.live.allObjects.reduce(0) { $0 + ($1 !== self && $1.window != nil ? $1.heldPixels : 0) })
    }
    /// True from a pinch's or snap's start until its bake (`PageStackView`): a camera that needs more pixels
    /// than the drawable has draws at a lower density instead of resizing it (a resize costs a frame that may
    /// never show), unless that density is under `zoomDensityFloor` of the camera's.
    static var zooming = false
    static let zoomDensityFloor: CGFloat = 0.8
    /// The floor of every zooming surface (it used to be only one with highlighter ink, two sized layers): about the
    /// lowest zoom density D7 accepts. Its
    /// edge ramp is 1.39 px; the blur 1.39 x (1/k - 1) stays under the 0.6 px zooming limit from k = 0.70, and the
    /// step back to full density at the bake under the 0.5 px pop limit from k = 0.736 (0.72 popped 0.54 px).
    /// At 0.75 both layers hold 2 x 0.5625 = 1.125 windows while zooming; at the old 0.8 on each side of
    /// the room's box they held 70.9 MB against the 46.3 MB budget (the old logic 74.5 MB).
    static let zoomDensityFloorShared: CGFloat = 0.75
    /// `-inkZoomBudgetStrict YES`: a page with highlighter ink keeps both layers inside the budget while zooming, even
    /// below the density floor (half density for a full-screen zoom).
    static let zoomBudgetStrict = ProcessInfo.processInfo.arguments.contains("-inkZoomBudgetStrict")
        && UserDefaults.standard.bool(forKey: "inkZoomBudgetStrict")
    /// The drawable box the last zooming camera was fitted into (nil outside that case).
    private var zoomBox: CGSize?
    /// The zoom box is the shared floor's (a highlighter page): the drawable takes exactly that size, even where the
    /// held drawable was larger on one side.
    private var zoomBoxExact = false
    #if DEBUG
    /// The last zooming camera's density against the full one (`probe floor`).
    fileprivate var probeZoomRatio: CGFloat?
    #endif
    /// The zoom ended (bake): every surface draws at its full density again (and may grow, at rest).
    static func zoomEnded() {
        guard zooming else { return }
        zooming = false
        // The frames at full density right after the bake grow exactly to the visible part (on the iPad two
        // pages grew to 81 MB here, whole page or quarter steps); the rebalance runs after those frames.
        // One page alone keeps its drawable (exact sizes there cost a resize at every later zoom start).
        let visible = live.allObjects.filter { $0.window != nil && !$0.metal.isHidden }
        #if DEBUG
        InkSurfaceProbe.floorBake(visible.map { ($0.highlight.hasInk, $0.probeZoomRatio) })
        #endif
        settling = visible.count > 1
        for v in visible { v.setNeedsFrame() }
        #if DEBUG
        InkSurfaceProbe.bakeEnded()
        #endif
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                settling = false
                rebalance()
            }
        }
    }
    private static var settling = false

    /// At rest (a zoom's bake, the end of a scroll or a page landing): when the visible surfaces hold more
    /// than the budget, each one holding at least a quarter more than its visible part needs shrinks to it. Not while moving: a resize costs a frame that may never
    /// show. On the iPad two pages at rest held 92.6 MB against 46.3 (each kept a window-sized drawable).
    static func rebalance() {
        guard !zooming else { return }
        let views = live.allObjects.filter { $0.window != nil && !$0.metal.isHidden && $0.heldPixels > 0 }
        guard let w = views.first?.window else { return }
        let total = views.reduce(0) { $0 + $1.heldPixels }
        guard CGFloat(total) > budgetPixels(w) * 1.02 else { return }
        for v in views { v.shrinkToNeed() }
    }

    private func shrinkToNeed() {
        guard let cam = makeCamera() else { return }
        // Exactly the visible part (plus the camera snapping's pixel each side): the visible parts of all
        // pages add up to about one window. Quarter-window steps left two pages at 57.9 MB on the iPad.
        let t = CGSize(width: cam.pixels.width + 2, height: cam.pixels.height + 2)
        let d = metal.drawableSize
        guard t.width * t.height * 1.25 < d.width * d.height else { return }
        metal.drawableSize = t
        ink.forgetLastFrame()
        Self.drawableResizes += 1
        InkFrameLedger.fact("drawable", "\(Int(t.width))x\(Int(t.height)) (over budget, at rest)")
        shownCamera = nil
        setNeedsFrame()
    }

    /// Each visible surface's drawable (`surf` debug command): pixel size times drawable count.
    static var drawableSizes: String {
        live.allObjects.filter { $0.window != nil && !$0.metal.isHidden }.map {
            "\(Int($0.metal.drawableSize.width))x\(Int($0.metal.drawableSize.height))x\($0.metal.maximumDrawableCount)"
        }.joined(separator: ",")
    }

    nonisolated static let signposter = OSSignposter(subsystem: "com.matyasrathonyi.nib", category: "ink")

    /// Drawables per surface (`-inkCoreDrawables 2|3`). Three: with two, a frame waits for the drawable
    /// the previous one replaces at the next vsync, and the iPad delivered touches and drew at 60 Hz
    /// (25 percent missed, touch to commit p95 30.7 ms; three: 2.9 percent, 9.6 ms). The cost: a page filling the screen holds 3 screens of render targets
    /// (48 MB on an 11 inch iPad) against the budget's 2 (32 MB); at fit in landscape 15 MB.
    static let drawableCount: Int = {
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "-inkCoreDrawables"), i + 1 < a.count, let n = Int(a[i + 1]), (2...3).contains(n) { return n }
        return lazyThird ? 2 : 3
    }()
    /// Lazy third drawable test (`-inkCoreDrawables lazy`): two drawables while the page rests, three from a
    /// pen-down until 0.5 s after the last lift (handwriting keeps three between strokes).
    static let lazyThird: Bool = {
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "-inkCoreDrawables"), i + 1 < a.count { return a[i + 1] == "lazy" }
        return false
    }()
    private var dropThird: DispatchWorkItem?

    /// Latency test (`-inkCorePresent tx|direct`): `direct` presents input frames whose camera did
    /// not move from the command buffer (`presentsWithTransaction` off for that frame) instead of in the
    /// Core Animation transaction; frames that move or resize the layer always go with the transaction,
    /// so ink and paper stay registered.
    /// Zoom (the only path; the camera-sized drawable is gone): the
    /// drawable keeps its size while the camera changes. A camera change moves the layer and
    /// its `contentsRect`, and every pass of the frame draws into the drawable's top-left part only
    /// (`InkSurfaceInk.viewport`). Why: the render server dropped nearly every frame whose drawableSize
    /// differed from the last one (presentedTime 0; on the iPad: 301 of 320 pinch frames, 29 of 235
    /// scroll frames), so the screen showed the pre-pinch picture stretched, then a pop. With the
    /// diagnostic on the iPad: 13 of 330 pinch frames, 5 of 233 scroll frames.
    /// Size (`drawableTarget`): on the first frame the page's whole visible extent at that camera, up to
    /// the window (a page at fit keeps it while it scrolls); when a camera needs more (the first zoom step
    /// past it, a rotation) the window's size at once, so a pinch resizes at most once. It shrinks only when
    /// the layer hides (the slot left the screen). Memory per page: at most 3 window-sized drawables,
    /// 48.5 MB on an 11 inch iPad, capped by `maxDrawablePixels`.
    /// Most pixels one frame and one drawable may have (`-inkCoreMaxDrawablePixels <n>`): three drawables
    /// of 4.17 Mpx are 50 MB, the per-page budget for smooth zoom. A camera that needs
    /// more renders at a lower density and Core Animation scales it up. An 11 inch window is 4.05 Mpx, under
    /// the cap; a 13 inch window (about 4.85 Mpx) is over it at every zoom, fit included (density about 0.86 of
    /// the screen's).
    static let maxDrawablePixels: CGFloat = {
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "-inkCoreMaxDrawablePixels"), i + 1 < a.count, let n = Double(a[i + 1]), n >= 4096 { return n }
        return 4_170_000
    }()
    /// Drawable size changes (each one costs a frame that may never show).
    private(set) static var drawableResizes = 0
    static let presentsDirect: Bool = {
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "-inkCorePresent"), i + 1 < a.count { return a[i + 1] == "direct" }
        return false
    }()

    // MARK: Stroke state

    let ink = InkSurfaceInk()
    /// The stroke under the pen.
    private var current: InkSurfaceInk.LiveStroke?
    /// Counts live strokes (the previous-frame reuse tells strokes apart).
    private var liveID: UInt64 = 0
    /// Frame ledger serial of the current stroke (the input's live serial).
    private var currentSerial: UInt64 = 0
    private var newestTouch: TimeInterval = 0
    private var newestDelivered: CFTimeInterval = 0

    // MARK: Camera

    /// The visible part of the page in page points, the baked scale (slot points per page point).
    private var visible = CGRect.null
    private var scale: CGFloat = 0
    /// What the last presented frame was drawn for (re-render only when it changes). A drawable resize clears
    /// it so the next frame re-places the layer; `glassCamera` keeps what the picture on screen was drawn for.
    private var shownCamera: Camera?
    /// The camera the picture on glass was drawn for, cleared only when the layer
    /// hides. Render invalidation (a drawable grow or shrink) does not touch it, so a hold after a resize can
    /// still re-place the old picture in register (pinch-start growth, no drawable, a bake before any frame).
    private var glassCamera: Camera?
    struct Camera: Equatable {
        /// Layer frame in the slot (points), drawable size (pixels), page point at the top-left, pixels
        /// per page point.
        var frame: CGRect
        var pixels: CGSize
        var origin: CGPoint
        var density: CGFloat
    }

    // MARK: Frames

    private var needsFrame = false
    private var contentSerial: UInt64 = 0
    private var pacerStorage: InkFramePacer?
    private var pacer: InkFramePacer { pacerStorage! }
    private let pass = MTLRenderPassDescriptor()
    #if !targetEnvironment(macCatalyst)
    private var commitLink: UIUpdateLink?
    #endif
    private let ledger = InkFrameLedger.makeLayer(.surface, name: "surface")
    /// The page's highlighter strokes in their own multiply layer under `metal`, drawn in the same
    /// command buffer and transaction. `current` stays the
    /// pen-down state for every tool; a highlighter stroke under the pen lives in `highlight`.
    private let highlight = InkHighlightSurface()
    /// The highlighter layer, for a host that places it next to the paper (PageSlotView): its
    /// multiply only reaches what its superlayer drew before it. Hidden with this view.
    var highlightLayer: CAMetalLayer { highlight.layer }
    private let highlightLedger = InkFrameLedger.makeLayer(.surface, name: "highlight")
    private var currentIsHighlight = false
    private var highlightShown: (camera: Camera, version: Int)?
    #if DEBUG
    /// Board reopen check (`bhl`): the page point at the top left of each highlighter present since the last
    /// page open (`setStrokes(pageOpen: true)`), and the highlighter strokes the last present drew.
    private(set) var debugHighlightOrigins: [CGPoint] = []
    private(set) var debugHighlightDrawn = 0
    #endif
    /// The highlighter layer wanted a frame and had no drawable (or waits after one did not come).
    private var highlightMissed = false
    private var highlightFailures = 0
    private var highlightRetryAt: CFTimeInterval = 0
    private var highlightSerial: UInt64 = 0
    /// The highlighter layer's own content ids (the ink layer's `contentSerial` tracks only its own frames).
    private var highlightContent: UInt64 = 1 << 40
    /// What the ink layer last presented: the listed strokes' version and whether no live stroke was in it.
    private var inkShown: (version: Int, noLive: Bool)?
    /// The page shown (set by the slot), for ledger records.
    var ledgerPage: UInt64 = 0 { didSet { ink.ledgerPage = ledgerPage; highlight.ledgerPage = ledgerPage } }
    /// Latency harness: called with the newest touch a presented input frame showed.
    var onPresented: (@Sendable (_ newestTouch: TimeInterval, _ presentedTime: CFTimeInterval) -> Void)?
    /// GPU milliseconds of the last frames (input frames and the rest), for run reports.
    static let gpuTimes = InkSurfaceGPUTimes()

    override init(frame: CGRect) {
        super.init(frame: frame)
        // A page's pencil stamps built off the main thread arrive later.
        ink.onPencilReady = { [weak self] in self?.setNeedsFrame() }
        isUserInteractionEnabled = false
        isOpaque = false
        backgroundColor = nil
        let m = metal
        m.device = InkRenderer.shared?.device
        m.pixelFormat = InkRenderer.colorFormat
        m.isOpaque = false
        m.presentsWithTransaction = true
        m.maximumDrawableCount = Self.drawableCount
        m.allowsNextDrawableTimeout = true
        // Not framebuffer-only: dense pages copy the finished-ink texture into the drawable (and the
        // drawable ring copies presented frames out of it).
        m.framebufferOnly = false
        m.drawableSize = CGSize(width: 1, height: 1)
        m.isHidden = true
        m.actions = Self.noActions
        m.anchorPoint = .zero
        layer.addSublayer(m)
        let h = highlight.layer
        h.presentsWithTransaction = true
        h.allowsNextDrawableTimeout = true
        h.drawableSize = CGSize(width: 1, height: 1)
        h.actions = Self.noActions
        h.anchorPoint = .zero
        layer.insertSublayer(h, below: m)
        InkFrameLedger.layer(highlightLedger, .created)
        let c = pass.colorAttachments[0]!
        c.loadAction = .clear
        c.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        c.storeAction = .store
        let p = InkFramePacer(view: self, immediate: InkLivePath.immediatePresentation)
        p.isDirty = { [weak self] in self?.needsFrame ?? false }
        p.onFrame = { [weak self] low in self?.inputFrame(lowLatency: low) }
        pacerStorage = p
        #if !targetEnvironment(macCatalyst)
        // The flush before UIKit's update commits (see InkSurfaceCommit). It runs only on updates
        // that happen anyway (no continuous updates), and only while the surface is in a window.
        let link = UIUpdateLink(view: self)
        EnergyRegistry.track(link, "inkCommit")
        link.addAction(to: .beforeCATransactionCommit) { _, _ in InkSurfaceCommit.beforeUpdateCommit() }
        link.addAction(to: .afterCATransactionCommit) { _, _ in InkSurfaceCommit.afterUpdateCommit() }
        link.addAction(to: .afterLowLatencyCATransactionCommit) { _, _ in InkSurfaceCommit.afterUpdateCommit() }
        link.isEnabled = false
        commitLink = link
        #endif
        if InkLatency.isEnabled { InkLatency.registerEngineLayer(m) }
        Self.live.add(self)
        InkFrameLedger.layer(ledger, .created)
        // The core reports itself (the saved inkLivePath names only the older paths).
        InkFrameLedger.fact("livePath", "core")
        InkFrameLedger.fact("immediate", p.immediate && InkFramePacer.immediateAllowed ? "on" : "off")
        NotificationCenter.default.addObserver(self, selector: #selector(memoryWarning),
                                               name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(enteredForeground),
                                               name: UIApplication.willEnterForegroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(enteredBackground),
                                               name: UIApplication.didEnterBackgroundNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    isolated deinit {
        #if !targetEnvironment(macCatalyst)
        commitLink?.isEnabled = false
        #endif
        pacerStorage?.invalidate()
        InkFrameLedger.layer(ledger, .destroyed)
        InkFrameLedger.layer(highlightLedger, .destroyed)
    }

    static let noActions: [String: any CAAction] = [
        "position": NSNull(), "bounds": NSNull(), "hidden": NSNull(), "contents": NSNull(), "transform": NSNull(),
        "opacity": NSNull(), "contentsScale": NSNull(), "anchorPoint": NSNull(), "frame": NSNull(),
        "onOrderIn": NSNull(), "onOrderOut": NSNull(), "contentsRect": NSNull(),
    ]

    override func didMoveToWindow() {
        super.didMoveToWindow()
        applyPresence()
    }

    /// Keep editors (`KeptEditorPool`): views of kept editors, hidden in the window. Their surfaces, also ones built
    /// while hidden, act as out of the window: no commit link, no prewarm or hover, input ended, layer hidden. Empty
    /// unless `-NibKeepEditors YES`.
    private static let keptHiddenRoots = NSHashTable<UIView>.weakObjects()

    static func setKeptHidden(root: UIView, _ hidden: Bool) {
        if hidden { keptHiddenRoots.add(root) } else { keptHiddenRoots.remove(root) }
        for s in live.allObjects where s.isDescendant(of: root) { s.applyPresence() }
    }

    /// In the window and not under a kept editor's hidden view.
    private var isPresent: Bool {
        guard window != nil else { return false }
        guard Self.keptHiddenRoots.count > 0 else { return true }
        return !Self.keptHiddenRoots.allObjects.contains { isDescendant(of: $0) }
    }

    /// Under a kept editor's hidden view (set with its presence): frames are not rendered for it. Always false unless
    /// `-NibKeepEditors YES`.
    private var underKeptRoot = false

    private func applyPresence() {
        let present = isPresent
        underKeptRoot = window != nil && !present
        #if !targetEnvironment(macCatalyst)
        commitLink?.isEnabled = present
        if !present { endRetry(); stopDeferral() }
        #endif
        // A surface that leaves the window in the middle of a commit no longer gets its link's
        // after-commit call; with no surface on screen nothing would clear the flag.
        if !present, !Self.live.allObjects.contains(where: { $0.isPresent }) { InkSurfaceCommit.transactionEnded() }
        if !present {
            if current != nil { endInput() }
            shownCamera = nil
            hideLayer()
            pacer.setPrewarm(false)
            pacer.hover(false)
        } else {
            setNeedsFrame()
            pacer.setPrewarm(true)
            if InkFramePacer.hoverSim { pacer.hover(true) }
        }
    }

    override var isHidden: Bool {
        didSet {
            guard isHidden != oldValue else { return }
            if isHidden { shownCamera = nil; hideLayer(); hideHighlight() } else { setNeedsFrame() }
        }
    }

    // MARK: API: strokes (page slot)

    var strokeCount: Int { ink.count + highlight.count }

    /// Field log (FieldPerf): the strokes it holds are on screen (a frame presented since the last change), or it
    /// has none.
    var fieldInkShown: Bool { strokeCount == 0 || (shownCamera != nil && !needsFrame) }
    /// Sharp tab switch: shown and no pencil stamps still building off the main thread (a page open draws its graphite
    /// strokes when their stamps are ready, a frame or more after the rest).
    var fieldInkFinal: Bool { fieldInkShown && ink.pencilPending == 0 }

    /// Full replace (page load, undo, lasso, paste). Strokes that ended under the pen and that the
    /// editor has not appended yet stay on top. A change on the page keeps the pencil stamps of the strokes it
    /// did not touch and stamps the rest here, so nothing it shows disappears for a frame. Only `pageOpen` (a page
    /// arriving in its slot) stamps its pencil strokes off the main thread and draws them when ready
    /// (undo, lasso moves and the lasso's lift surface must not blink).
    func setStrokes(_ strokes: [EngineStroke], pageOpen: Bool = false) {
        #if DEBUG
        if pageOpen { debugHighlightOrigins = [] }
        #endif
        ink.setFinished(strokes.filter { !InkHighlightSurface.owns($0) }, pencilOffMain: pageOpen)
        highlight.setFinished(strokes)
        setNeedsFrame()
    }

    /// The lasso's drag: the highlighter strokes as they show now (the page's others and the lifted
    /// ones at the drag's transform), multiplied by the highlighter layer as when placed. The model's strokes
    /// come back with the next `setStrokes`.
    func previewHighlights(_ strokes: [EngineStroke]) {
        highlight.setFinished(strokes)
        setNeedsFrame()
    }

    /// A finished stroke (the editor's commit). When it is the stroke that just ended under the pen it is
    /// already drawn, with the same pieces: nothing changes on screen.
    func append(_ stroke: EngineStroke) {
        if InkHighlightSurface.owns(stroke) {
            if !highlight.append(stroke) { setNeedsFrame() }
            return
        }
        if ink.adopt(stroke) { return }
        ink.appendFinished(stroke)
        setNeedsFrame()
    }

    /// An erase: the page's new list.
    func replace(_ strokes: [EngineStroke], dirty: CGRect) {
        ink.setFinished(strokes.filter { !InkHighlightSurface.owns($0) })
        highlight.setFinished(strokes)
        setNeedsFrame()
    }

    /// The editor will not commit the strokes that ended under the pen (cancelled, page read only).
    func dropEnded() {
        if InkDefects.on(.stale) { staleEnded += ink.endedStrokes() }
        let droppedHighlight = highlight.dropEnded()
        guard ink.dropEnded() || droppedHighlight else { return }
        setNeedsFrame()
    }

    // MARK: API: the stroke under the pen (input recogniser)

    var isDrawing: Bool { current != nil }

    func strokeChanged(_ builder: StrokeBuilder, newestTouch: TimeInterval) {
        if current == nil {
            if InkDefects.on(.stale), !staleEnded.isEmpty {
                // Injected D6: the last stroke's live content comes back under its old live serial.
                for e in staleEnded { ink.addEnded(e.pieces, stroke: e.stroke) }
                staleEnded.removeAll()
                staleShown = staleSerials
                staleSerials.removeAll()
                InkDefects.injectedThisFrame = true
            }
            current = InkSurfaceInk.LiveStroke(style: builder.style)
            currentIsHighlight = builder.style.tool == .highlighter
            if Self.lazyThird {
                dropThird?.cancel()
                dropThird = nil
                if metal.maximumDrawableCount != 3 { metal.maximumDrawableCount = 3 }
            }
            liveID &+= 1
            currentSerial = InkFrameLedger.liveStroke
            InkPenActivity.began()
        }
        if currentIsHighlight { highlight.strokeChanged(builder) } else { current?.update(from: builder) }
        if newestTouch != self.newestTouch { newestDelivered = CACurrentMediaTime() }
        self.newestTouch = newestTouch
        needsFrame = true
        pacer.start()
    }

    /// The pen lifted (`stroke` is what the builder finished) or the stroke was cancelled (nil). A
    /// finished stroke keeps its pieces, which the last input frame drew, and stays drawn until the
    /// editor appends it (`append`) or drops it (`dropEnded`).
    func strokeEnded(_ stroke: EngineStroke?) {
        // The lift's own samples came through `strokeChanged` in the same event: draw them as the stroke
        // under the pen first, so the frame that shows the finished stroke changes no pixel (on the
        // iPad: 10 of 14 handoffs changed 2 to 4 percent of the stroke's box at the end of the stroke).
        if stroke != nil, current != nil, needsFrame { render(input: true, lowLatency: false) }
        guard var s = current else { return }
        current = nil
        if currentIsHighlight {
            highlight.strokeEnded(stroke)
        } else if let stroke {
            s.finishTail()
            ink.addEnded(live: s, stroke: stroke)
            if InkDefects.on(.stale) {
                staleShown.removeAll()
                staleEnded = [(s.pieces, stroke)]
                staleSerials = currentSerial != 0 ? [currentSerial] : []
            }
            if InkDefects.on(.gap) { injectGapFrames = 1 }
            if InkDefects.on(.double) {
                injectDoubleUntil = CACurrentMediaTime() + 0.034
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in self?.setNeedsFrame() }
            }
        }
        endInput()
        setNeedsFrame()
    }

    private func endInput() {
        current = nil
        if currentIsHighlight, highlight.isDrawing { highlight.strokeEnded(nil) }
        currentIsHighlight = false
        InkPenActivity.ended()
        currentSerial = 0
        if Self.lazyThird {
            dropThird?.cancel()
            let item = DispatchWorkItem { [weak self] in
                guard let self, current == nil else { return }
                metal.maximumDrawableCount = 2
            }
            dropThird = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: item)
        }
    }

    // MARK: API: Apple Pencil hover (page canvas)

    /// The Pencil entered or left the hover range over this page: the display wakes before the touch
    /// (`InkFramePacer.hover`: hover plus a short linger, not always awake).
    func pencilHover(_ near: Bool) {
        if InkFramePacer.hoverSim { return }
        pacer.hover(near)
    }

    // MARK: API: camera (page slot, on every scroll, zoom step, bake and layout)

    /// `pageRect`: the visible part of the page in page points; `scale`: slot points per page point.
    ///
    /// A new camera renders once, just before Core Animation commits the
    /// transaction that moves the page (`InkSurfaceCommit`: the update link's `beforeCATransactionCommit`
    /// phase inside UIKit's update, the run loop observer outside it), with the last camera of the turn.
    /// Rendering at once here presented several frames in one transaction (a zoom step sets the zoom, then
    /// the offset; a bake sets the zoom, the layout, then the offset), and the render server showed an
    /// earlier one while the newest never reached the screen: in a field log the ink of another part of
    /// the page stayed on screen after a bounce at the zoom limit and after bakes. Inside the commit itself (a layout pass) the frame
    /// renders at once if the surface has not presented in this transaction yet; otherwise `render` holds
    /// the old picture in register and retries on the next update (one present per surface per transaction).
    func setVisible(pageRect: CGRect, scale: CGFloat) {
        noteDirection(pageRect, scale: scale)
        visible = pageRect
        self.scale = scale
        guard window != nil, !isHidden, !underKeptRoot else { return }
        let cam = currentCamera()
        if cam == shownCamera, !(cam == nil && !metal.isHidden) {
            if lastCovered { Self.coveredSteps &+= 1 }
            return
        }
        if InkDefects.on(.misreg), shownCamera != nil {
            misregUntil = CACurrentMediaTime() + 0.2
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.21) { [weak self] in self?.setNeedsFrame() }
        }
        if Self.cameraNow || InkSurfaceCommit.isCommitting {
            render(input: false, lowLatency: false)
        } else {
            setNeedsFrame()
        }
    }
    /// `-inkCameraNow YES`: the camera renders at once on every call again (the earlier path, for comparison).
    static let cameraNow = ProcessInfo.processInfo.arguments.contains("-inkCameraNow")
        && UserDefaults.standard.bool(forKey: "inkCameraNow")

    // MARK: Scroll coverage

    /// Scroll energy: on the iPad a notebook scroll cost about 450 mW more than a system list scroll with
    /// the same drags, and every scroll frame drew each visible page's ink again for its new visible part. A frame now
    /// draws as much of the page as the drawable already holds (`InkScrollCoverage.coverage`, the room ahead of the
    /// scroll), and a camera change whose visible part that picture still covers, on the same pixel grid and density,
    /// draws nothing: the layer moves with the page, so the screen shows the same pixels a new frame would draw. No
    /// drawable grows for it; zooms (`zooming`) and capped cameras draw as before.
    /// `-NibScrollInkOld YES`: every camera change draws the visible part again (the code before).
    /// The Mac draws as before (no device measure there yet).
    static let scrollCoverageOld: Bool = {
        #if targetEnvironment(macCatalyst)
        return true
        #else
        return ProcessInfo.processInfo.arguments.contains("-NibScrollInkOld") && UserDefaults.standard.bool(forKey: "NibScrollInkOld")
        #endif
    }()
    /// Camera changes the picture on screen still covered (no frame drawn), and frames drawn larger than the visible
    /// part (`surf` line).
    private(set) static var coveredSteps = 0
    private(set) static var coverageFrames = 0
    /// Set by the page stack for its slots (`PageStackView.attach`): only notebook pages in the page column draw coverage
    /// frames. Boards, cards, the lasso's lift surface, the Zoom Window pane, presentation slots and onboarding drawings
    /// draw as before.
    var coversScroll = false
    /// Coverage applies to this surface now: a page column slot, the new path, and no injected defect (the detector
    /// self-tests need every scroll step drawn, as before).
    private var coverageOn: Bool { coversScroll && !Self.scrollCoverageOld && InkDefects.active == nil }
    /// The last scroll step moved the visible part by whole device pixels (a step off the grid means the next ones
    /// cannot reuse a picture either, so a frame then draws only the visible part, as before).
    private var lastStepOnGrid = true
    /// This frame drew a coverage camera, or reuses one: the ledger's `covers` flag.
    private var frameCovers = false
    /// The last `currentCamera` reused the shown camera because it still covers the visible part.
    private var lastCovered = false
    /// Which way the visible part last moved (slot points), per axis: -1, 0 or 1. The room of a coverage frame goes ahead.
    private var direction = CGVector.zero
    private var lastVisibleSlot = CGRect.null

    private func noteDirection(_ pageRect: CGRect, scale: CGFloat) {
        let r = CGRect(x: pageRect.minX * scale, y: pageRect.minY * scale, width: pageRect.width * scale, height: pageRect.height * scale)
        defer { lastVisibleSlot = r }
        guard !lastVisibleSlot.isNull, !r.isNull, scale == self.scale else { return }
        let dx = r.midX - lastVisibleSlot.midX, dy = r.midY - lastVisibleSlot.midY
        if abs(dx) > 0.01 { direction.dx = dx > 0 ? 1 : -1 }
        if abs(dy) > 0.01 { direction.dy = dy > 0 ? 1 : -1 }
        // Each edge moved by whole device pixels (an edge the page clips does not move).
        let ds = max(window?.screen.scale ?? 2, 1)
        func whole(_ d: CGFloat) -> Bool { let p = d * ds; return abs(p - p.rounded()) <= 0.01 }
        lastStepOnGrid = whole(r.minX - lastVisibleSlot.minX) && whole(r.maxX - lastVisibleSlot.maxX)
            && whole(r.minY - lastVisibleSlot.minY) && whole(r.maxY - lastVisibleSlot.maxY)
    }

    /// The visible part of the page and the whole slot in window pixels, snapped outward as `makeCamera` snaps.
    private func gridRects() -> (visible: CGRect, extent: CGRect, ds: CGFloat)? {
        guard let window, scale > 0, !visible.isNull, visible.width > 0, visible.height > 0 else { return nil }
        let ds = max(window.screen.scale, 1)
        let slotRect = CGRect(x: visible.minX * scale, y: visible.minY * scale, width: visible.width * scale,
                              height: visible.height * scale).intersection(bounds)
        guard !slotRect.isNull, slotRect.width > 0, slotRect.height > 0 else { return nil }
        func snap(_ r: CGRect) -> CGRect {
            let w = convert(r, to: window)
            let x0 = floor(w.minX * ds), y0 = floor(w.minY * ds), x1 = ceil(w.maxX * ds), y1 = ceil(w.maxY * ds)
            return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        }
        return (snap(slotRect), snap(bounds), ds)
    }

    /// True when the picture on screen (`shownCamera`) still shows `cam` pixel for pixel: same density, on the same
    /// pixel grid, containing its visible part. Never while zooming, hidden, or for a camera that is not 1:1.
    private func covers(_ cam: Camera) -> Bool {
        guard coverageOn, !Self.zooming, !metal.isHidden, let shown = shownCamera, shown != cam, let window,
              let g = gridRects(), cam.pixels == g.visible.size,
              abs(shown.density - cam.density) <= cam.density * 1e-6 else { return false }
        let w = convert(shown.frame, to: window)
        let drawn = CGRect(x: w.minX * g.ds, y: w.minY * g.ds, width: w.width * g.ds, height: w.height * g.ds)
        return InkScrollCoverage.covers(drawn: drawn, drawnPixels: shown.pixels, visible: g.visible)
    }

    /// The camera a frame now needs: the shown one while it still covers the visible part, else `makeCamera`'s.
    private func currentCamera() -> Camera? {
        lastCovered = false
        guard let cam = makeCamera() else { return nil }
        if covers(cam), let shown = shownCamera {
            lastCovered = true
            return shown
        }
        return cam
    }

    /// For a frame that moves the layer: the camera for as much of the page as the drawable holds, around the visible
    /// part `cam` (nil: draw `cam` as it is).
    private func coverageCamera(_ cam: Camera) -> Camera? {
        guard coverageOn, lastStepOnGrid, !Self.zooming, let window, scale > 0, let g = gridRects(), cam.pixels == g.visible.size,
              let c = InkScrollCoverage.coverage(visible: g.visible, extent: g.extent, drawable: metal.drawableSize,
                                                 direction: direction),
              c != g.visible else { return nil }
        let frame = convert(CGRect(x: c.minX / g.ds, y: c.minY / g.ds, width: c.width / g.ds, height: c.height / g.ds), from: window)
        guard frame.width > 0 else { return nil }
        return Camera(frame: frame, pixels: c.size, origin: CGPoint(x: frame.minX / scale, y: frame.minY / scale),
                      density: c.width / (frame.width / scale))
    }

    /// A zoom is about to start (pinch or snap): the drawable grows to the window now, before the
    /// first zoom frame, so no frame of the gesture resizes it. The old picture stays on screen (its
    /// `contentsRect` is unchanged) until the next frame, which draws the same camera into the new size.
    /// Only the slot under the pinch's centre (or the snap's page) grows, within the
    /// budget the other visible slots leave; they keep their drawables and draw at a lower density until the
    /// bake (`zooming`).
    func prepareForZoom() {
        guard let window, !isHidden, !metal.isHidden, let cam = shownCamera ?? glassCamera else { return }
        #if DEBUG
        if InkSurfaceProbe.growFailArmed { InkSurfaceProbe.growFailing = true }
        #endif
        var t = drawableTarget(cam, first: false)
        let allowance = (Self.budgetPixels(window) - othersPixels) / sizedLayers
        if t.width * t.height > allowance {
            let k = (max(allowance, 0) / (t.width * t.height)).squareRoot()
            t = CGSize(width: floor(t.width * k), height: floor(t.height * k))
        }
        let d = metal.drawableSize
        #if DEBUG
        if InkSurfaceProbe.growFailing {
            InkSurfaceProbe.lastPrep = "d \(Int(d.width))x\(Int(d.height)) t \(Int(t.width))x\(Int(t.height)) room \(Int(allowance))"
        }
        #endif
        guard d.width < t.width || d.height < t.height else { return }
        let size = CGSize(width: max(d.width, t.width), height: max(d.height, t.height))
        // Not worth a resize (a frame that may never show) for less than a tenth more pixels.
        guard size.width * size.height > d.width * d.height * 1.1, size.width * size.height <= max(allowance, 0) else { return }
        metal.drawableSize = size
        ink.forgetLastFrame()
        Self.drawableResizes += 1
        #if DEBUG
        if InkSurfaceProbe.growFailing { InkSurfaceProbe.growths += 1 }
        #endif
        InkFrameLedger.fact("drawable", "\(Int(size.width))x\(Int(size.height)) (zoom begins)")
        shownCamera = nil
        setNeedsFrame()
    }

    // MARK: Frames

    /// `cause`: the caller, for the ledger's `frameCause` fact (a device try showed a redraw 1.1 s after the page
    /// opened, no input, trigger not in the ledger).
    private func setNeedsFrame(_ cause: String = #function) {
        needsFrame = true
        if frameCause.isEmpty { frameCause = cause }
        InkSurfaceCommit.schedule(self)
    }
    private var frameCause = ""

    /// `-inkGestureWake YES`, off by default until the iPad measures it: after an idle
    /// pause the display drops the first 2 to 5 frames of a gesture while it wakes (first frame on screen
    /// 28 to 44 ms into the run, confirmed on device). A finger landing on the pages redraws the same
    /// picture at once, so the wake starts before the gesture's first camera change.
    static let gestureWake = ProcessInfo.processInfo.arguments.contains("-inkGestureWake")
        && UserDefaults.standard.bool(forKey: "inkGestureWake")
    static func wakeForTouch() {
        guard gestureWake else { return }
        let views = live.allObjects.filter { $0.window != nil && !$0.metal.isHidden && CACurrentMediaTime() - $0.lastPresent > 0.5 }
        guard !views.isEmpty else { return }
        InkFrameLedger.fact("wake", "touch")
        for v in views { v.setNeedsFrame() }
    }
    private var lastCauseFact: CFTimeInterval = 0

    /// Redraws left after a newest frame that never showed (at most 2 in a row, so a surface whose frames
    /// keep being dropped does not spin).
    private var unshownRedraws = 0
    static private(set) var unshownRedrawCount = 0

    /// A presented handler's result, on the main thread. When the newest frame (no newer one encoded since)
    /// never reached the screen and nothing is pending, the same content is drawn again.
    private func notePresented(serial: UInt64, shown: Bool) {
        if serial == watchSerial { watchSerial = nil }
        if shown {
            if serial == contentSerial { unshownRedraws = 0 }
            return
        }
        // Scroll coverage: the picture on screen is not the newest frame, so no later camera may count as covered by it.
        if serial == contentSerial, coverageOn { shownCamera = nil }
        guard serial == contentSerial, !needsFrame, current == nil, unshownRedraws < 2, window != nil, !metal.isHidden else { return }
        unshownRedraws += 1
        Self.unshownRedrawCount += 1
        InkFrameLedger.fact("redraw", "newest frame never shown")
        setNeedsFrame()
    }

    // MARK: Stuck-frame watchdog

    /// At the end of a pinch out to the fit the newest frame was committed but neither shown nor reported
    /// (its presented handler came 256 ms later, at the bake, with no presented time): the screen kept an older
    /// camera's frame and the unshown-frame redraw above never ran. When the newest frame has no presented report
    /// `watchRefreshes` refreshes after its present and nothing newer was drawn or asked for, it is drawn once more.
    /// 4.5, not 2: on the iPad a shown frame's report came 16.9 ms after its present at the median, 31.8 ms at most
    /// (4281 frames at 120 Hz); 2.5 refreshes (20.8 ms) would have retried 1823 of them. A retry's
    /// own frame is never retried; a pinch that presents every refresh always has a newer frame, so it never fires
    /// there; with no presents nothing is scheduled (no cost at rest). Every retry is a `presentRetry` fact.
    /// `-inkPresentWatchdog NO` turns it off.
    private var watchSerial: UInt64?
    private var watchAt: CFTimeInterval = 0
    private var watchScheduled = false
    private var noRetrySerial: UInt64 = 0
    private var retryPending = false
    static private(set) var presentRetries = 0
    static let watchRefreshes = 4.5
    static let presentWatchdog = !(ProcessInfo.processInfo.arguments.contains("-inkPresentWatchdog")
        && !UserDefaults.standard.bool(forKey: "inkPresentWatchdog"))

    private func watchPresent(serial: UInt64, dropped: Bool) {
        if retryPending { retryPending = false; noRetrySerial = serial }
        #if DEBUG
        InkSurfaceProbe.notePresent(serial, dropped: dropped)
        #endif
        #if targetEnvironment(simulator)
        // No presented handlers on the simulator: a frame counts as reported once presented (only the probe's
        // dropped present is not).
        if !dropped { watchSerial = nil; return }
        #endif
        watchSerial = serial
        watchAt = CACurrentMediaTime()
        scheduleWatch(after: Self.watchRefreshes * pacer.refreshDuration)
    }

    private func scheduleWatch(after delay: Double) {
        guard !watchScheduled else { return }
        watchScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated { self?.checkWatch() }
        }
    }

    private func checkWatch() {
        watchScheduled = false
        guard let s = watchSerial else { return }
        let period = pacer.refreshDuration
        let waited = CACurrentMediaTime() - watchAt
        // A newer frame moved the deadline: check again then.
        if waited < Self.watchRefreshes * period { scheduleWatch(after: Self.watchRefreshes * period - waited); return }
        watchSerial = nil
        #if DEBUG
        let on = Self.presentWatchdog && !InkSurfaceProbe.watchdogOff
        #else
        let on = Self.presentWatchdog
        #endif
        guard on, s == contentSerial, s != noRetrySerial, !needsFrame, window != nil, !metal.isHidden else { return }
        Self.presentRetries += 1
        retryPending = true
        InkFrameLedger.fact("presentRetry", String(format: "no presented report %.0f ms after the newest frame", waited * 1000))
        setNeedsFrame("presentRetry")
    }

    /// Before Core Animation commits this turn (`InkSurfaceCommit`).
    func commitFrame() {
        // A frame rendered elsewhere since (without presenting, or a deferral it overtook): nothing waits any more.
        guard needsFrame else { stopDeferral(); return }
        // The pacer renders input frames; a turn while the pen is down waits for it unless the camera moved.
        // (Without this wait, a turn at pen-down rendered a frame and the link
        // rendered another under a millisecond later, in the same refresh, so the first never showed;
        // `-inkCoreCommitWhileDrawing YES` restores that for comparison.)
        if current != nil, pacer.isRunning, !Self.commitWhileDrawing, !InkDefects.on(.blur), let cam = currentCamera(),
           shownCamera?.frame == cam.frame, shownCamera?.pixels == cam.pixels, !metal.isHidden {
            // A change that is not a touch (undo, reload, back from the background) while the
            // pen rests still: the link fires only on UIKit updates, so ask it for updates until it draws.
            // A deferred frame (a lift's finished frame, then the pen went down before the update)
            // is the pacer's to draw now, so the commit link stops asking for updates.
            stopDeferral()
            pacer.requestFrame()
            return
        }
        // At most one present per refresh: a second frame in the same refresh replaces the first,
        // which never shows; at a lift the finished frame came 1 to 2 ms after the lift's live frame and one
        // of them was lost in 5 to 8 of 14 strokes. A turn within 0.72 of a refresh (6 ms at 120 Hz) after the
        // last present waits for the next refresh unless the camera moved. `-inkCoreOnePerRefresh NO` turns
        // this off.
        if deferToNextRefresh(inUpdate: InkSurfaceCommit.isUpdateFlush) { return }
        render(input: false, lowLatency: false)
    }

    /// True (and the frame is scheduled for the next refresh) when a frame was presented under 0.72 of a
    /// refresh ago (the link's measured period: 60 Hz in Low Power Mode keeps lift frames too) and the
    /// camera did not move.
    ///
    /// The deferred frame commits in UIKit's next update: the commit
    /// link asks for that update and the frame is queued for its pre-commit flush, as a hold's retry is. A
    /// main-queue timer used to bring it, and its frame committed from the run loop observer outside UIKit's
    /// update: on the iPad the lift's finished frame reached the glass a refresh late (23.3 ms after its present
    /// instead of 16.3), and after such lifts the next stroke often started with two 80 Hz refreshes while frames
    /// came at 120 Hz, so one stayed queued and the whole stroke showed a refresh late (ball pen, the same 31
    /// strokes per run: 3 to 10 such starts per run with the timer, 0 in 3 runs with the update; pencil-r3/latency).
    /// Catalyst has no update link and keeps the timer. `inUpdate`: called from UIKit's update (the commit
    /// link's flush or the pacer), not from the run loop observer.
    private func deferToNextRefresh(inUpdate: Bool) -> Bool {
        let since = CACurrentMediaTime() - lastPresent
        let period = pacer.refreshDuration
        // A frame that waits for the update stays queued through a run loop observer flush that comes first, even
        // past 0.72 of a refresh (simulator: 2 of 3 such frames committed from the observer before this).
        #if targetEnvironment(macCatalyst)
        let waits = false
        #else
        let waits = deferredFrame && !timerDeferral && !inUpdate && commitLink?.isEnabled == true
        #endif
        guard Self.onePerRefresh, since < 0.72 * period || waits, !InkDefects.on(.blur), let cam = currentCamera(),
              shownCamera?.frame == cam.frame, shownCamera?.pixels == cam.pixels, !metal.isHidden else {
            // The frame renders now (or not at all): nothing waits for an update any more.
            stopDeferral()
            return false
        }
        #if DEBUG
        if !deferredFrame { InkSurfaceProbe.noteDeferral(self) }
        #endif
        #if targetEnvironment(macCatalyst)
        deferByTimer(after: period - since)
        #else
        #if DEBUG
        if InkSurfaceProbe.deferByTimer { deferByTimer(after: period - since); return true }
        #endif
        deferredFrame = true
        commitLink?.requiresContinuousUpdates = true
        // Queued without waking the run loop: a run loop observer flush before the update queues it again.
        InkSurfaceCommit.schedule(self, wake: false)
        #endif
        return true
    }

    /// The timer path: Catalyst, and the old logic for the DEBUG probe (`probe lift old`).
    private func deferByTimer(after delay: CFTimeInterval) {
        guard !deferredFrame else { return }
        deferredFrame = true
        timerDeferral = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.timerDeferral else { return }
                self.deferredFrame = false
                self.timerDeferral = false
                if self.needsFrame { self.setNeedsFrame() }
            }
        }
    }

    /// A frame was presented: a deferred frame is no longer pending.
    private func endDeferral() {
        #if DEBUG
        InkSurfaceProbe.notePresentAfterDeferral(self, inUpdate: InkSurfaceCommit.isUpdateFlush)
        #endif
        stopDeferral()
    }

    /// No deferred frame waits any more (presented, rendering now, or the surface left the window): the commit
    /// link stops asking for updates unless a hold's retry still needs them. A timer deferral ends itself.
    private func stopDeferral() {
        guard deferredFrame, !timerDeferral else { return }
        deferredFrame = false
        #if !targetEnvironment(macCatalyst)
        if !retrying { commitLink?.requiresContinuousUpdates = false }
        #endif
    }
    private var lastPresent: CFTimeInterval = 0
    private var deferredFrame = false
    private var timerDeferral = false
    static let onePerRefresh = !(ProcessInfo.processInfo.arguments.contains("-inkCoreOnePerRefresh")
        && !UserDefaults.standard.bool(forKey: "inkCoreOnePerRefresh"))
    static let commitWhileDrawing = ProcessInfo.processInfo.arguments.contains("-inkCoreCommitWhileDrawing")
        && UserDefaults.standard.bool(forKey: "inkCoreCommitWhileDrawing")

    private func inputFrame(lowLatency: Bool) {
        guard needsFrame else { return }
        if current != nil, let d = InkDefects.active {
            inputCount += 1
            // Injected D11 (a 40 ms stall every 20 frames) and D12 (30 ms before every frame).
            if d == .pacing, inputCount % 20 == 0 { Thread.sleep(forTimeInterval: 0.04) }
            if d == .latency { Thread.sleep(forTimeInterval: 0.03) }
        }
        if current != nil, InkDefects.on(.nevershown), inputCount % 10 == 0 {
            // Injected D14: this frame and a second one in the same transaction; the first never shows.
            InkDefects.injectedThisFrame = true
            render(input: true, lowLatency: lowLatency)
            needsFrame = true
        }
        // The pacer's frame after a lift: the lift's own frame was presented moments ago (strokeEnded).
        if current == nil, deferToNextRefresh(inUpdate: true) { pacer.stop(); return }
        render(input: true, lowLatency: lowLatency)
        if current == nil { pacer.stop() }
    }

    /// The camera for the visible rect now: whole screen pixels, drawn 1:1.
    private func makeCamera() -> Camera? {
        guard let window, scale > 0, !visible.isNull, visible.width > 0, visible.height > 0 else { return nil }
        let ds = max(window.screen.scale, 1)
        let slotRect = CGRect(x: visible.minX * scale, y: visible.minY * scale, width: visible.width * scale,
                              height: visible.height * scale).intersection(bounds)
        guard !slotRect.isNull, slotRect.width > 0, slotRect.height > 0 else { return nil }
        let w = convert(slotRect, to: window)
        let x0 = floor(w.minX * ds), y0 = floor(w.minY * ds), x1 = ceil(w.maxX * ds), y1 = ceil(w.maxY * ds)
        guard x1 > x0, y1 > y0, x1 - x0 <= 16384, y1 - y0 <= 16384 else { return nil }
        let frame = convert(CGRect(x: x0 / ds, y: y0 / ds, width: (x1 - x0) / ds, height: (y1 - y0) / ds), from: window)
        var pixels = CGSize(width: x1 - x0, height: y1 - y0)
        if pixels.width * pixels.height > Self.maxDrawablePixels {
            let k = (Self.maxDrawablePixels / (pixels.width * pixels.height)).squareRoot()
            pixels = CGSize(width: max(1, floor(pixels.width * k)), height: max(1, floor(pixels.height * k)))
        }
        // Ruling A: while zooming, a camera larger than the drawable draws at a lower density (no resize).
        let held = metal.drawableSize
        zoomBox = nil
        zoomBoxExact = false
        if Self.zooming, !metal.isHidden, held.width * held.height > 1, pixels.width > held.width || pixels.height > held.height {
            let k = min(held.width / pixels.width, held.height / pixels.height)
            if k >= Self.zoomDensityFloor {
                pixels = CGSize(width: max(1, floor(pixels.width * k)), height: max(1, floor(pixels.height * k)))
            } else {
                // Growing is allowed only into what the other pages leave of the budget (on the iPad two
                // pages grew to 81 MB during one pinch); past that the frame draws at a lower density until the
                // bake. The camera is fitted into a box (the drawable grown as far as the budget allows), not an
                // area: an area cap let one side outgrow the drawable every frame, and each resized frame
                // never reached the screen (70 frames, 5.3 s of an old picture).
                let ds = max(window.screen.scale, 1)
                var full = CGSize(width: ceil(window.bounds.width * ds) + 2, height: ceil(window.bounds.height * ds) + 2)
                if full.width * full.height > Self.maxDrawablePixels {
                    let c = (Self.maxDrawablePixels / (full.width * full.height)).squareRoot()
                    full = CGSize(width: floor(full.width * c), height: floor(full.height * c))
                }
                var box = CGSize(width: max(held.width, min(full.width, pixels.width)), height: max(held.height, min(full.height, pixels.height)))
                let room = (Self.budgetPixels(window) - othersPixels) / sizedLayers
                if box.width * box.height > room {
                    if room <= held.width * held.height {
                        box = held
                    } else {
                        let c = (room / (box.width * box.height)).squareRoot()
                        box = CGSize(width: max(held.width, floor(box.width * c)), height: max(held.height, floor(box.height * c)))
                    }
                }
                // With a highlighter layer the room is shared between two layers, which alone would draw a full-screen
                // zoom at about half density (D7 failed with the highlighter session: frames magnified 2x). The shared
                // room never pushes the density under `zoomDensityFloorShared`: the drawable is resized once to 0.75 of
                // the screen on each side, so every camera up to the full screen draws at 0.75 or more with no resize
                // per frame, and the two layers hold about 1.125 windows while zooming. Flooring each side of the room's
                // box instead kept the held side (the page's full height at fit) and held 63.9 MB
                // (`-inkZoomBudgetStrict` keeps the budget strict).
                // Grow only for at least a tenth more pixels (no creeping by a pixel a frame). Before the shared floor:
                // after it, this put the held drawable back under the floor (D7 pops of 1.94 px at the bake from
                // frames at 0.72).
                if box.width * box.height < held.width * held.height * 1.1 { box = held }
                var floored = false
                // Every surface, not only one with highlighter ink (the plain page next to a highlighter page got
                // the room the other page's two layers left, drew at 0.726 and popped 1.9 px at the bake).
                #if DEBUG
                let floorsHere = sizedLayers > 1 || !InkSurfaceProbe.floorHighlightOnly
                #else
                let floorsHere = true
                #endif
                if floorsHere, !Self.zoomBudgetStrict, min(1, box.width / pixels.width, box.height / pixels.height) < Self.zoomDensityFloorShared {
                    if min(held.width / pixels.width, held.height / pixels.height) >= Self.zoomDensityFloorShared {
                        box = held
                    } else {
                        box = CGSize(width: ceil(full.width * Self.zoomDensityFloorShared), height: ceil(full.height * Self.zoomDensityFloorShared))
                        floored = box != held
                    }
                }
                let k2 = min(1, box.width / pixels.width, box.height / pixels.height)
                pixels = CGSize(width: max(1, floor(pixels.width * k2)), height: max(1, floor(pixels.height * k2)))
                zoomBox = box
                zoomBoxExact = floored
            }
        }
        var density = pixels.width / (frame.width / scale)
        #if DEBUG
        if Self.zooming {
            // Drawn pixels against the window pixels the frame covers (the live pinch zoom included).
            let k = pixels.width / max(x1 - x0, 1)
            probeZoomRatio = k
            InkSurfaceProbe.noteZoomRatio(highlighted: highlight.hasInk, k)
        } else {
            probeZoomRatio = nil
        }
        #endif
        if InkDefects.on(.blur), let held = blurHold(density) {
            // Injected D7: after a zoom the frame keeps the old density for 1 s (stretched by Core Animation).
            density = held
            pixels = CGSize(width: max(1, (frame.width / scale * held).rounded()), height: max(1, (frame.height / scale * held).rounded()))
        }
        return Camera(frame: frame, pixels: pixels, origin: CGPoint(x: frame.minX / scale, y: frame.minY / scale), density: density)
    }

    private var renderStart: CFTimeInterval = 0

    private func render(input: Bool, lowLatency: Bool) {
        needsFrame = false
        let cause = frameCause
        frameCause = ""
        if !input, !cause.isEmpty, !cause.hasPrefix("setVisible"), InkFrameLedger.isEnabled {
            let now = CACurrentMediaTime()
            if now - lastCauseFact > 0.5 { lastCauseFact = now; InkFrameLedger.fact("frameCause", cause) }
        }
        guard let renderer = InkRenderer.shared, window != nil, !isHidden, !underKeptRoot else { return }
        guard var cam = currentCamera() else {
            shownCamera = nil
            hideLayer()
            return
        }
        let hasInk = ink.count > 0 || ink.endedCount > 0 || current != nil || highlight.hasInk
        guard hasInk else {
            // Nothing to draw: the layer goes away (it held ink before) or stays away.
            shownCamera = cam
            hideLayer()
            return
        }
        renderStart = CACurrentMediaTime()
        #if DEBUG
        // The Pencil's tool shadow is placed from the same touch events: never behind this frame's input (test hook).
        if input { HoverShadow.noteInkFrame(newestTouch: newestTouch) }
        #endif
        let signpost = Self.signposter.beginInterval("ink.surface.frame", id: Self.signposter.makeSignpostID(),
                                                     "\(input ? "input" : "other", privacy: .public)")
        defer { Self.signposter.endInterval("ink.surface.frame", signpost) }
        let m = metal
        // At most one present per surface per Core Animation transaction (a second one replaces the
        // first, and the render server showed the first). A frame asked for after this surface presented in the
        // transaction holds the old picture in register and comes on the next update.
        // The flag clears only when a commit really ended (the update link's
        // after-commit phases, or the run loop observer after Core Animation's commit: `transactionEnded`), never
        // by age: a main-thread stall over 0.1 s followed by a second render before the commit presented twice.
        #if DEBUG
        if InkSurfaceProbe.staleReset, presentedInTransaction, CACurrentMediaTime() - lastPresent > 0.1 { presentedInTransaction = false }
        #endif
        if presentedInTransaction, !Self.cameraNow, !InkDefects.on(.nevershown) {
            hold(reason: "second frame in one transaction")
            return
        }
        let moves = m.isHidden || shownCamera?.frame != cam.frame || shownCamera?.pixels != cam.pixels
        frameCovers = lastCovered
        let direct = Self.presentsDirect && input && !moves
        if currentIsHighlight || highlightMissed, !moves, highlightOnlyFrame(cam, input: input) { return }
        if m.presentsWithTransaction == direct { m.presentsWithTransaction = !direct }
        // The drawable first (its size may have to change for this camera), the layer's frame and
        // contentsRect only once one came. Without a drawable the layer is left as it is: it sits inside the
        // zooming content, so Core Animation moves the old picture with the paper (soft but registered)
        // instead of stretching it into the new frame.
        if moves {
            let d = m.drawableSize
            if d.width < cam.pixels.width || d.height < cam.pixels.height {
                let t = drawableTarget(cam, first: d.width <= 1 && d.height <= 1)
                m.drawableSize = t
                ink.forgetLastFrame()
                Self.drawableResizes += 1
                InkFrameLedger.fact("drawable", "\(Int(t.width))x\(Int(t.height))")
            }
        }
        // Scroll coverage: as much of the page as the drawable holds, so the next scroll steps draw nothing.
        var drawsCoverage = false
        if moves, let c = coverageCamera(cam) {
            cam = c
            drawsCoverage = true
        }
        frameCovers = lastCovered || drawsCoverage
        current?.fitTail()
        let live = current.map { [$0] } ?? []
        let noDrawable = InkDefects.on(.nodrawable) && moves && !m.isHidden && { otherCount += 1; return otherCount % 7 == 0 }()
        #if DEBUG
        // Probe: every frame finds no drawable from the zoom's drawable growth until after the bake.
        let probeFail = (InkSurfaceProbe.growFailing && !m.isHidden) || InkSurfaceProbe.inkFailAll
        #else
        let probeFail = false
        #endif
        // After a drawable did not come (`nextDrawable` can block the main thread for up to 1 s
        // before it gives up), the next tries wait 1, 2, 4, then 8 refreshes; the old picture stays held in
        // register meanwhile.
        // Also while the layer is hidden (first show, back from the background).
        #if DEBUG
        let backoffSkipsHidden = InkSurfaceProbe.backoffNeedsShown && m.isHidden
        #else
        let backoffSkipsHidden = false
        #endif
        if drawableFailures > 0, !backoffSkipsHidden, CACurrentMediaTime() < drawableRetryAt {
            Self.drawableBackoffs += 1
            hold(reason: "no drawable (waiting)")
            return
        }
        guard !noDrawable, !probeFail, let drawable = InkMainTrace.measure("surface.drawable", { m.nextDrawable() }) else {
            Self.droppedFrames += 1
            ink.forgetLastFrame()
            #if DEBUG
            if probeFail { InkSurfaceProbe.failedFrames += 1; if InkSurfaceProbe.inkFailAll { InkSurfaceProbe.hiddenTries += 1 } }
            #endif
            if !noDrawable {
                drawableFailures += 1
                drawableRetryAt = CACurrentMediaTime() + pacer.refreshDuration * Double(1 << min(drawableFailures - 1, 3))
            }
            if noDrawable {
                // Injected defect: the earlier order, the layer moved for a frame that never came.
                needsFrame = true
                m.frame = cam.frame
                InkFrameLedger.layer(ledger, .placed, placement: Self.placed(drawn: glassCamera.map(placement) ?? placement(cam),
                                                                              at: placement(cam)))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.setNeedsFrame() }
                return
            }
            hold(reason: "no drawable")
            return
        }
        drawableFailures = 0
        if drawsCoverage { Self.coverageFrames &+= 1 }
        #if DEBUG
        if moves {
            ScrollWork.cameraFrames += 1
            ScrollWork.piecesEncoded += ink.pieceCount
        }
        #endif
        if moves {
            m.frame = cam.frame
            let s = m.drawableSize
            m.contentsRect = CGRect(x: 0, y: 0, width: cam.pixels.width / s.width, height: cam.pixels.height / s.height)
            ink.viewport = s == cam.pixels ? nil
                : MTLViewport(originX: 0, originY: 0, width: Double(cam.pixels.width), height: Double(cam.pixels.height),
                              znear: 0, zfar: 1)
        }
        guard let cb = renderer.queue.makeCommandBuffer() else { return }
        cb.label = input ? "Nib ink input frame" : "Nib ink frame"
        let uniforms = InkGPUUniforms(origin: SIMD2(Float(cam.origin.x), Float(cam.origin.y)),
                                      pixelsPerPoint: SIMD2(Float(cam.density), Float(cam.density)),
                                      viewSize: SIMD2(Float(cam.pixels.width), Float(cam.pixels.height)),
                                      pixel: Float(1 / cam.density))
        pass.colorAttachments[0].texture = drawable.texture
        frameInjection = injection(input: input, density: cam.density)
        InkMainTrace.measure("surface.encode") {
            ink.encode(live: live, liveID: liveID, uniforms: uniforms, pass: pass, renderer: renderer, in: cb, inject: frameInjection)
        }
        pass.colorAttachments[0].texture = nil
        contentSerial &+= 1
        let serial = contentSerial
        let marker = highlightFrame(cam, uniforms: uniforms, presentsWithTransaction: m.presentsWithTransaction, in: cb)
        // The drawable ring's copy, and the seam defect (which writes into the drawable: the next frame
        // must not start from it).
        InkInstrumentHooks.encoded(drawable.texture, region: ink.viewport.map { (Int($0.width), Int($0.height)) },
                                   layer: ledger, content: serial, in: cb)
        #if NIB_INK
        if InkDefects.on(.seam) { InkDefects.injectedThisFrame = true; ink.forgetLastFrame() }
        #endif
        let times = Self.gpuTimes
        let span = input && InkFrameTiming.recordsGPU ? InkGPUSpan() : nil
        let ledgerLayer = ledger
        cb.addCompletedHandler { b in
            times.add(input: input, ms: (b.gpuEndTime - b.gpuStartTime) * 1000)
            span?.set(b.gpuStartTime, b.gpuEndTime)
            // Keyed by the content serial, which the present record also carries (its sequence is assigned
            // after commit, so the handler could run before it exists).
            InkFrameLedger.gpu(ledgerLayer, content: serial, start: b.gpuStartTime, end: b.gpuEndTime, input: input)
        }
        var seq: UInt64 = 0
        #if !targetEnvironment(simulator)
        let touch = newestTouch
        let report = input ? onPresented : nil
        var timing = input && InkLatency.isEnabled
            ? InkFrameTiming(touch: touch, delivered: newestDelivered, render: renderStart, estimated: pacer.lastEstimatedPresentation,
                             stamp: pacer.lastStamp) : nil
        timing?.gpu = span
        let timingDone = timing
        let seqBox = InkSurfaceSequence()
        // The pacer's early resync (a stroke whose first frames all land a frame after UIKit's estimate
        // gets a new link) needs each input frame's presented time against its update's estimate.
        let estimated = input && (InkFramePacer.earlyResyncEnabled || InkFramePacer.drainEnabled) ? pacer.lastEstimatedPresentation : 0
        let pacerRef = pacer
        let shownSerial = serial
        drawable.addPresentedHandler { [weak self] d in
            let t = d.presentedTime
            InkFrameLedger.presented(ledgerLayer, sequence: seqBox.value, at: t)
            // The newest frame never reached the screen (a lift frame in 5 to
            // 8 of 14 strokes), so the screen keeps an older one. Draw the same content once more.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.notePresented(serial: shownSerial, shown: t > 0) } }
            if let report { report(touch, t) }
            if let timingDone, t > 0 { InkFrameTiming.record(timingDone, presented: t) }
            if estimated > 0, t > 0 {
                DispatchQueue.main.async { MainActor.assumeIsolated { pacerRef.notePresented(estimated: estimated, presented: t) } }
            }
        }
        #endif
        #if DEBUG
        // `probe stuck`: the first frame after a camera step is drawn but never presented (a committed frame
        // that never reached the screen and had no presented report for 256 ms).
        let dropThis = InkSurfaceProbe.dropArmed && moves
        if dropThis { InkSurfaceProbe.dropArmed = false; InkSurfaceProbe.noteDrop(serial) }
        #else
        let dropThis = false
        #endif
        if direct, !dropThis { cb.present(drawable) }
        if direct, let marker { cb.present(marker.drawable) }
        InkMainTrace.measure("surface.commit") {
            cb.commit()
            cb.waitUntilScheduled()
        }
        if m.isHidden {
            m.isHidden = false
            InkFrameLedger.layer(ledger, .shown, placement: placement(cam))
        } else if shownCamera?.frame != cam.frame {
            InkFrameLedger.layer(ledger, .placed, placement: placement(cam))
        }
        if !direct, !dropThis { drawable.present() }
        if let marker { highlightPresented(marker, cam, direct: direct) }
        lastPresent = CACurrentMediaTime()
        endDeferral()
        watchPresent(serial: serial, dropped: dropThis)
        if !direct { presentedInTransaction = true }
        seq = ledgerPresent(cam, serial: serial, lowLatency: lowLatency, live: live)
        #if !targetEnvironment(simulator)
        seqBox.value = seq
        #endif
        InkInstrumentHooks.drawablePresented(layer: ledger, content: serial, sequence: seq)
        // Field log: the first stroke after an open (one Bool read per frame otherwise).
        if input, FieldPerf.watchesInk { FieldPerf.inkFrame() }
        _ = seq
        shownCamera = cam
        glassCamera = cam
        InkDefects.injectedThisFrame = false
        inkShown = (ink.version, live.isEmpty || currentIsHighlight)
        // The highlighter layer had no drawable (or waits after one did not come). Its
        // old picture stays, re-placed in register by the hold, and the retry keeps running until it presents (a
        // successful ink frame alone ended it before and left the highlighter stale at rest).
        #if DEBUG
        if InkSurfaceProbe.highlightMissIgnored { highlightMissed = false }
        #endif
        if highlightMissed { hold(reason: "highlighter: no drawable") } else if retrying { endRetry() }
        if injectFollowUp { injectFollowUp = false; DispatchQueue.main.async { [weak self] in self?.setNeedsFrame() } }
        Self.framesPresented &+= 1
        if input { Self.liveFrames &+= 1 } else { Self.otherFrames &+= 1 }
    }

    /// The drawable size for a camera that does not fit the current one: the window in
    /// pixels (plus the pixel the camera's snapping may add each side), capped at `maxDrawablePixels`.
    /// The first frame after the layer was hidden takes only the page's extent on screen if that is
    /// smaller, so a page at fit (landscape: 5 MB a drawable instead of 16) keeps it while it scrolls.
    /// Never over the cap (the larger of two capped sizes per side could pass it by about
    /// 17 percent): when the window shape and the camera's shape differ that much, the camera's own size.
    /// The first frame takes the visible part (rounded up to a quarter of the window
    /// each side), not the whole page; a later need grows to the whole page at this camera if the shared
    /// budget allows, else by quarter-window steps. Outside a zoom nothing shrinks while visible.
    private func drawableTarget(_ cam: Camera, first: Bool, fromZero: Bool = false) -> CGSize {
        guard let window else { return cam.pixels }
        let ds = max(window.screen.scale, 1)
        var full = CGSize(width: ceil(window.bounds.width * ds) + 2, height: ceil(window.bounds.height * ds) + 2)
        if full.width * full.height > Self.maxDrawablePixels {
            let k = (Self.maxDrawablePixels / (full.width * full.height)).squareRoot()
            full = CGSize(width: floor(full.width * k), height: floor(full.height * k))
        }
        let held = metal.drawableSize, d = !fromZero && held.width * held.height > 1 ? held : .zero
        func stepped() -> CGSize {
            let sx = ceil(full.width / 4), sy = ceil(full.height / 4)
            return CGSize(width: min(full.width, max(d.width, ceil(cam.pixels.width / sx) * sx)),
                          height: min(full.height, max(d.height, ceil(cam.pixels.height / sy) * sy)))
        }
        var t: CGSize
        if Self.settling {
            t = CGSize(width: max(d.width, cam.pixels.width + 2), height: max(d.height, cam.pixels.height + 2))
        } else if first {
            t = stepped()
        } else {
            // The whole slot (page) on screen at this camera, at the camera's pixel density, up to the window.
            let k = cam.pixels.width / max(cam.frame.width * ds, 0.0001)
            let page = convert(bounds, to: window)
            t = CGSize(width: max(d.width, min(full.width, ceil(page.width * ds * k) + 2)),
                       height: max(d.height, min(full.height, ceil(page.height * ds * k) + 2)))
            if t.width * t.height * sizedLayers > Self.budgetPixels(window) - othersPixels { t = stepped() }
            // While zooming, exactly the box the camera was fitted into (`makeCamera`): one resize, then the
            // camera fits the drawable for the rest of the gesture.
            if Self.zooming, let box = zoomBox {
                t = zoomBoxExact
                    ? CGSize(width: max(cam.pixels.width, box.width), height: max(cam.pixels.height, box.height))
                    : CGSize(width: max(cam.pixels.width, d.width, box.width), height: max(cam.pixels.height, d.height, box.height))
            }
        }
        let r = CGSize(width: max(t.width, cam.pixels.width), height: max(t.height, cam.pixels.height))
        return r.width * r.height > Self.maxDrawablePixels ? cam.pixels : r
    }

    // MARK: Hold and retry

    /// True from this surface's present until the transaction commits (`InkSurfaceCommit.transactionEnded`).
    var presentedInTransaction = false
    private var retrying = false
    /// Drawables that did not come in a row, and when the next try may run.
    private var drawableFailures = 0
    private var drawableRetryAt: CFTimeInterval = 0
    private(set) static var drawableBackoffs = 0
    private var heldSince: CFTimeInterval = 0
    /// Frames held (no drawable, or a second frame in one transaction) and the longest hold (ms).
    private(set) static var holds = 0
    private(set) static var longestHoldMs = 0.0

    /// No new frame now: the picture on screen stays, kept in register with the page, and the frame comes on
    /// the next update. Register: the layer's frame is the drawn picture's page rect at today's baked scale, so a
    /// bake (which changes the slot's scale and resets the zoom around it) or a layout keeps the old picture on
    /// its page place, soft but in register; within a live pinch the layer rides the zooming content anyway.
    private func hold(reason: String) {
        needsFrame = true
        Self.holds += 1
        if !retrying {
            retrying = true
            heldSince = CACurrentMediaTime()
            InkFrameLedger.fact("hold", reason)
        }
        // The picture on glass (`glassCamera`), not the render's invalidation state: a drawable resize clears
        // `shownCamera`, and the old picture must still be re-placed.
        var onGlass = glassCamera
        #if DEBUG
        if InkSurfaceProbe.holdUsesShownCamera { onGlass = shownCamera }
        #endif
        if !metal.isHidden, let shown = onGlass, scale > 0 {
            let drawn = placement(shown)
            let f = CGRect(x: drawn.pageRect.minX * scale, y: drawn.pageRect.minY * scale,
                           width: drawn.pageRect.width * scale, height: drawn.pageRect.height * scale)
            if abs(f.minX - metal.frame.minX) > 0.01 || abs(f.minY - metal.frame.minY) > 0.01
                || abs(f.width - metal.frame.width) > 0.01 || abs(f.height - metal.frame.height) > 0.01 {
                metal.frame = f
                glassCamera?.frame = f
                shownCamera?.frame = f
                InkFrameLedger.layer(ledger, .placed, placement: drawn)
                #if DEBUG
                InkSurfaceProbe.repairs += 1
                #endif
            }
        }
        // The highlighter layer's picture is re-placed the same way, from the camera it was
        // drawn for (`highlightShown`), so a bake that changes the slot's scale keeps it on the paper.
        placeHighlightOnGlass()
        #if !targetEnvironment(macCatalyst)
        commitLink?.requiresContinuousUpdates = true
        #endif
        // Queued, without waking the run loop: the retry comes with the next update (continuous updates are on),
        // not in a busy loop (a surface without a drawable spun the main thread: 77,623 tries in 2 s on sim 11).
        // Catalyst has no update link: there the retry still wakes the run loop.
        #if targetEnvironment(macCatalyst)
        InkSurfaceCommit.schedule(self)
        #else
        InkSurfaceCommit.schedule(self, wake: false)
        #endif
    }

    private func endRetry() {
        guard retrying else { return }
        retrying = false
        let ms = (CACurrentMediaTime() - heldSince) * 1000
        Self.longestHoldMs = max(Self.longestHoldMs, ms)
        if ms > 20 { InkFrameLedger.fact("hold", String(format: "ended after %.1f ms", ms)) }
        #if !targetEnvironment(macCatalyst)
        // A deferred frame still waits for the next update (`deferToNextRefresh`).
        if !deferredFrame || timerDeferral { commitLink?.requiresContinuousUpdates = false }
        #endif
    }

    /// A layer-move record: where the picture now sits (`at`, page points) and, as the transform, how far that
    /// is from where its content was drawn (`drawn`): identity when they agree (D10 reads the transform).
    static func placed(drawn: InkFrameLedger.Placement, at: InkFrameLedger.Placement) -> InkFrameLedger.Placement {
        var p = at
        let a = drawn.pageRect, b = at.pageRect
        guard a.width > 0, a.height > 0 else { return p }
        let sx = b.width / a.width, sy = b.height / a.height
        p.transform = CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: b.minX - a.minX * sx, ty: b.minY - a.minY * sy)
        p.pageRect = a
        return p
    }

    private func placement(_ cam: Camera) -> InkFrameLedger.Placement {
        InkFrameLedger.Placement(pageRect: CGRect(x: cam.origin.x, y: cam.origin.y, width: cam.pixels.width / cam.density,
                                                  height: cam.pixels.height / cam.density),
                                 pixelsPerPoint: cam.density)
    }

    private var ledgerIDs: [UInt64] = []

    @discardableResult
    private func ledgerPresent(_ cam: Camera, serial: UInt64, lowLatency: Bool, live: [InkSurfaceInk.LiveStroke]) -> UInt64 {
        guard InkFrameLedger.isEnabled else { return 0 }
        ledgerIDs.removeAll(keepingCapacity: true)
        ink.appendIDs(into: &ledgerIDs)
        if !live.isEmpty, !currentIsHighlight, currentSerial != 0 { ledgerIDs.append(currentSerial) }
        // Injected frames: the ledger says what the frame drew (the detectors read it).
        if let j = frameInjection, let newest = ink.newestEndedID {
            if j.hideNewestEnded, let i = ledgerIDs.lastIndex(of: newest) { ledgerIDs.remove(at: i) }
            if j.doubleNewestEnded { ledgerIDs.append(newest) }
        }
        ledgerIDs.append(contentsOf: staleShown)
        var flags: InkFrameLedger.PresentFlags = [.transaction, .full]
        if lowLatency { flags.insert(.lowLatency) }
        if ledgerIDs.isEmpty { flags.insert(.empty) }
        if frameCovers { flags.insert(.covers) }
        let ds = window?.screen.scale ?? 2
        var place = placement(cam)
        if InkDefects.on(.misreg), CACurrentMediaTime() < misregUntil { place.transform = CGAffineTransform(translationX: 0, y: 3) }
        if InkDefects.injectedThisFrame { flags.insert(.injected) }
        return InkFrameLedger.present(ledger, content: serial, strokes: ledgerIDs,
                                      camera: .init(page: ledgerPage, visible: visible, scale: cam.density / ds),
                                      placement: place, flags: flags)
    }

    private func hideLayer() {
        glassCamera = nil
        direction = .zero
        lastVisibleSlot = .null
        lastStepOnGrid = true
        drawableFailures = 0
        // A hidden layer holds nothing, so a retry left running would keep continuous updates on; a
        // deferred frame too (endRetry keeps them on while one waits).
        endRetry()
        stopDeferral()
        guard !metal.isHidden else { return }
        metal.isHidden = true
        InkFrameLedger.layer(ledger, .hidden)
        // Drop the drawables (the next frame sizes them again).
        metal.drawableSize = CGSize(width: 1, height: 1)
        hideHighlight()
    }

    /// A memory warning gives back what the camera does not need (`prepareForZoom` grows
    /// every visible slot to the window, up to about 150 MB with three slots): the drawables shrink to the
    /// page's extent at this camera and the same camera is drawn into them; the old picture stays until then.
    @objc private func memoryWarning() {
        ink.dropCaches()
        ink.forgetLastFrame()
        guard window != nil, !metal.isHidden, let cam = makeCamera() else { return }
        let t = drawableTarget(cam, first: true, fromZero: true)
        guard t.width * t.height < metal.drawableSize.width * metal.drawableSize.height else { return }
        metal.drawableSize = t
        Self.drawableResizes += 1
        InkFrameLedger.fact("drawable", "\(Int(t.width))x\(Int(t.height)) (memory warning)")
        shownCamera = nil
        setNeedsFrame()
    }

    /// In the background the drawables go (the layer hides); back in the foreground the next frame sizes them.
    @objc private func enteredBackground() {
        endRetry()
        shownCamera = nil
        hideLayer()
    }

    /// CAMetalLayer does not promise that a drawable keeps its pixels, so the
    /// moments a purge is likely (back from the background, a memory warning, a resize, a drawable that did
    /// not come) restart per-drawable damage: the next frame on each drawable is drawn in full.
    @objc private func enteredForeground() {
        ink.forgetLastFrame()
        setNeedsFrame()
    }

    // MARK: Defect injection (`-inkInjectDefect`, the detectors' self-test)

    private var injectGapFrames = 0
    private var injectDoubleUntil: CFTimeInterval = 0
    private var injectFollowUp = false
    private var inputCount = 0
    private var otherCount = 0
    private var misregUntil: CFTimeInterval = 0
    private var staleEnded: [(pieces: [QuadSegment], stroke: EngineStroke)] = []
    private var staleSerials: [UInt64] = []
    private var staleShown: [UInt64] = []
    private var frameInjection: InkSurfaceInk.Injection?
    private var blurSettled: CGFloat = 0
    private var blurFrom: CGFloat = 0
    private var blurUntil: CFTimeInterval = 0
    private var idleTimer: Timer?

    /// The density to hold while an injected blur lasts, or nil.
    private func blurHold(_ density: CGFloat) -> CGFloat? {
        let now = CACurrentMediaTime()
        if blurSettled == 0 { blurSettled = density; return nil }
        if abs(density - blurSettled) > 0.001 {
            if now >= blurUntil { blurFrom = blurSettled; blurUntil = now + 1 }
            blurSettled = density
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.02) { [weak self] in self?.setNeedsFrame() }
        }
        return now < blurUntil ? blurFrom : nil
    }

    private func injection(input: Bool, density: CGFloat) -> InkSurfaceInk.Injection? {
        guard let d = InkDefects.active else { return nil }
        var j = InkSurfaceInk.Injection()
        var hit = false
        switch d {
        case .gap:
            if injectGapFrames > 0 { injectGapFrames -= 1; j.hideNewestEnded = true; hit = true; injectFollowUp = true }
        case .double:
            if CACurrentMediaTime() < injectDoubleUntil { j.doubleNewestEnded = true; hit = true }
        case .pop:
            if input { j.liveRadius = 1.3; hit = true }
        case .shift:
            if ink.count > 0 { j.listedOffset = CGPoint(x: 1 / max(density, 0.01), y: 0); hit = true }
        case .flicker:
            if input, inputCount % 6 == 3 { j.liveOffset = CGPoint(x: 0, y: 2); hit = true }
            if input { inputCount += 1 }
        case .blank:
            if !input { otherCount += 1; if otherCount % 3 == 0 { j.blank = true; hit = true } }
        case .misreg:
            if CACurrentMediaTime() < misregUntil { j.listedOffset = CGPoint(x: 0, y: 3); hit = true }
        case .idle:
            if idleTimer == nil {
                idleTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.needsFrame = true
                        self.commitFrame()
                    }
                }
            }
        default:
            break
        }
        if hit { InkDefects.injectedThisFrame = true }
        return j
    }

    // MARK: Test hooks

    var debugCamera: Camera? { shownCamera }
    /// Scroll energy run (`scrollwork`): this surface asks for display updates now (continuous commit link or pen pacer).
    var debugAsksContinuous: Bool {
        #if targetEnvironment(macCatalyst)
        pacer.isRunning
        #else
        commitLink?.requiresContinuousUpdates == true || pacer.isRunning
        #endif
    }
    var pacerStats: InkFramePacer.Stats { pacer.stats }
}

/// The presented handler's sequence number, filled in after `present` returns it.
nonisolated final class InkSurfaceSequence: @unchecked Sendable {
    var value: UInt64 = 0
}

/// The highlighter layer's frames.
extension InkSurfaceView {
    /// The ink layer's frame and contents rect cut to `bounds` (the page), the same fraction off both, so the
    /// picture keeps its scale. The ink layer's frame is rounded out to whole pixels and can reach up to a pixel
    /// past the page; there the highlighter layer's white had no paper under it and showed as a light line along
    /// the page's edge on the iPad.
    static func clipped(frame f: CGRect, contentsRect c: CGRect, to bounds: CGRect) -> (frame: CGRect, contentsRect: CGRect) {
        let i = f.intersection(bounds)
        guard !i.isNull, f.width > 0, f.height > 0, i != f else { return (f, c) }
        let x = c.minX + (i.minX - f.minX) / f.width * c.width
        let y = c.minY + (i.minY - f.minY) / f.height * c.height
        return (i, CGRect(x: x, y: y, width: c.width * i.width / f.width, height: c.height * i.height / f.height))
    }

    private struct HighlightFrame {
        let drawable: CAMetalDrawable
        let serial: UInt64
        let sequence = InkSurfaceSequence()
    }

    /// Encodes the highlighter layer's frame into `cb` when its content or the camera changed since it last
    /// showed (pen frames of other tools leave it alone). It takes the ink layer's drawable size, viewport
    /// and placement, so both layers show the same camera; without a drawable the layer keeps its picture
    /// (as the ink layer does) and the next frame tries again.
    private func highlightFrame(_ cam: Camera, uniforms: InkGPUUniforms, presentsWithTransaction: Bool,
                                in cb: MTLCommandBuffer) -> HighlightFrame? {
        guard highlight.hasInk else { hideHighlight(); return nil }
        let h = highlight.layer
        // Redrawn when its strokes, the camera or the ink layer's drawable size changed (the drawable budget
        // resizes the ink layer at rest; the highlighter layer follows it, size and count, so it stays inside it).
        if let shown = highlightShown, shown.camera == cam, shown.version == highlight.version, !h.isHidden,
           h.drawableSize == metal.drawableSize { highlightMissed = false; return nil }
        // After a drawable did not come, the next tries wait 1, 2, 4, then 8 refreshes, as
        // the ink layer's do; the caller keeps the retry running and the hold keeps the old picture in register.
        if highlightFailures > 0, CACurrentMediaTime() < highlightRetryAt {
            highlightMissed = true
            return nil
        }
        if h.drawableSize != metal.drawableSize { h.drawableSize = metal.drawableSize }
        if h.maximumDrawableCount != metal.maximumDrawableCount { h.maximumDrawableCount = metal.maximumDrawableCount }
        if h.presentsWithTransaction != presentsWithTransaction { h.presentsWithTransaction = presentsWithTransaction }
        #if DEBUG
        let probeFail = InkSurfaceProbe.highlightFailing
        #else
        let probeFail = false
        #endif
        guard !probeFail, let d = h.nextDrawable() else {
            needsFrame = true
            highlightMissed = true
            highlightFailures += 1
            highlightRetryAt = CACurrentMediaTime() + pacer.refreshDuration * Double(1 << min(highlightFailures - 1, 3))
            #if DEBUG
            InkSurfaceProbe.highlightFailedTries += 1
            #endif
            InkFrameLedger.fact("highlight", "no drawable")
            return nil
        }
        highlightMissed = false
        highlightFailures = 0
        h.frame = metal.frame
        h.contentsRect = metal.contentsRect
        h.contentsScale = metal.contentsScale
        (h.frame, h.contentsRect) = Self.clipped(frame: h.frame, contentsRect: h.contentsRect, to: bounds)
        highlight.encode(uniforms: uniforms, viewport: ink.viewport, target: d.texture, in: cb)
        highlightContent &+= 1
        let f = HighlightFrame(drawable: d, serial: highlightContent)
        InkInstrumentHooks.encoded(d.texture, layer: highlightLedger, content: f.serial, in: cb)
        #if !targetEnvironment(simulator)
        let ledgerLayer = highlightLedger, seq = f.sequence
        d.addPresentedHandler { d in InkFrameLedger.presented(ledgerLayer, sequence: seq.value, at: d.presentedTime) }
        #endif
        highlightShown = (cam, highlight.version)
        return f
    }

    /// While a highlighter stroke draws and nothing else changed, only the highlighter layer presents: the ink
    /// layer already shows exactly its strokes (same version, same camera, no live stroke). False when the
    /// ink layer must draw too.
    private func highlightOnlyFrame(_ cam: Camera, input: Bool) -> Bool {
        guard InkDefects.active == nil, unshownRedraws == 0, let shown = inkShown, shown.version == ink.version, shown.noLive,
              !metal.isHidden, let renderer = InkRenderer.shared, let cb = renderer.queue.makeCommandBuffer() else { return false }
        cb.label = "Nib highlighter frame"
        let uniforms = InkGPUUniforms(origin: SIMD2(Float(cam.origin.x), Float(cam.origin.y)),
                                      pixelsPerPoint: SIMD2(Float(cam.density), Float(cam.density)),
                                      viewSize: SIMD2(Float(cam.pixels.width), Float(cam.pixels.height)),
                                      pixel: Float(1 / cam.density))
        let direct = Self.presentsDirect && input
        guard let f = highlightFrame(cam, uniforms: uniforms, presentsWithTransaction: !direct, in: cb) else {
            // No drawable for the highlighter: keep its picture in register and try again on the next update.
            if highlightMissed { hold(reason: "highlighter: no drawable") } else if retrying { endRetry() }
            return true
        }
        let times = Self.gpuTimes
        cb.addCompletedHandler { b in times.add(input: input, ms: (b.gpuEndTime - b.gpuStartTime) * 1000) }
        if direct { cb.present(f.drawable) }
        cb.commit()
        cb.waitUntilScheduled()
        highlightPresented(f, cam, direct: direct)
        lastPresent = CACurrentMediaTime()
        endDeferral()
        // This present counts for the one-present-per-transaction rule like an ink frame's,
        // so a camera change later in the same transaction holds instead of presenting the highlighter again.
        #if DEBUG
        if !InkSurfaceProbe.highlightNoFlag, !direct { presentedInTransaction = true }
        #else
        if !direct { presentedInTransaction = true }
        #endif
        if retrying { endRetry() }
        Self.highlightOnlyFrames &+= 1
        Self.framesPresented &+= 1
        if input { Self.liveFrames &+= 1 } else { Self.otherFrames &+= 1 }
        return true
    }
    /// Frames in which only the highlighter layer presented.
    private(set) static var highlightOnlyFrames = 0

    /// After the command buffer was committed: present (unless the command buffer did), show, ledger.
    private func highlightPresented(_ f: HighlightFrame, _ cam: Camera, direct: Bool) {
        if !direct { f.drawable.present() }
        #if DEBUG
        InkSurfaceProbe.highlightPresents += 1
        if debugHighlightOrigins.count < 32 { debugHighlightOrigins.append(cam.origin) }
        debugHighlightDrawn = highlight.count
        #endif
        let h = highlight.layer
        if h.isHidden {
            h.isHidden = false
            InkFrameLedger.layer(highlightLedger, .shown, placement: placement(cam))
        }
        guard InkFrameLedger.isEnabled else { return }
        var ids: [UInt64] = []
        highlight.appendIDs(into: &ids)
        if highlight.isDrawing {
            if highlightSerial == 0 { highlightSerial = currentSerial }
            if highlightSerial != 0 { ids.append(highlightSerial) }
        } else {
            highlightSerial = 0
        }
        var flags: InkFrameLedger.PresentFlags = [.transaction, .full]
        if ids.isEmpty { flags.insert(.empty) }
        if frameCovers { flags.insert(.covers) }
        let ds = window?.screen.scale ?? 2
        let seq = InkFrameLedger.present(highlightLedger, content: f.serial, strokes: ids,
                                         camera: .init(page: ledgerPage, visible: visible, scale: cam.density / ds),
                                         placement: placement(cam), flags: flags)
        f.sequence.value = seq
        InkInstrumentHooks.drawablePresented(layer: highlightLedger, content: f.serial, sequence: seq)
    }

    /// Re-places the highlighter layer's picture where its camera puts it at today's baked scale (the hold's rule).
    private func placeHighlightOnGlass() {
        let h = highlight.layer
        guard !h.isHidden, let shown = highlightShown?.camera, scale > 0 else { return }
        #if DEBUG
        if InkSurfaceProbe.holdSkipsHighlight { return }
        #endif
        let drawn = placement(shown)
        let f = CGRect(x: drawn.pageRect.minX * scale, y: drawn.pageRect.minY * scale,
                       width: drawn.pageRect.width * scale, height: drawn.pageRect.height * scale)
        guard abs(f.minX - h.frame.minX) > 0.01 || abs(f.minY - h.frame.minY) > 0.01
            || abs(f.width - h.frame.width) > 0.01 || abs(f.height - h.frame.height) > 0.01 else { return }
        h.frame = f
        highlightShown?.camera.frame = f
        InkFrameLedger.layer(highlightLedger, .placed, placement: drawn)
    }

    private func hideHighlight() {
        let h = highlight.layer
        highlightShown = nil
        highlightMissed = false
        highlightFailures = 0
        guard !h.isHidden else { return }
        h.isHidden = true
        InkFrameLedger.layer(highlightLedger, .hidden)
        h.drawableSize = CGSize(width: 1, height: 1)
    }
}

/// GPU time per surface frame (ms), input frames and others, last 4096 of each.
nonisolated final class InkSurfaceGPUTimes: @unchecked Sendable {
    private let lock = NSLock()
    private var input: [Double] = []
    private var other: [Double] = []

    func add(input isInput: Bool, ms: Double) {
        guard ms > 0, ms < 1000 else { return }
        lock.lock()
        if isInput { input.append(ms); if input.count > 4096 { input.removeFirst(2048) } } else {
            other.append(ms); if other.count > 4096 { other.removeFirst(2048) }
        }
        lock.unlock()
    }

    func take() -> (input: [Double], other: [Double]) {
        lock.lock()
        defer { input.removeAll(); other.removeAll(); lock.unlock() }
        return (input, other)
    }

    func summary() -> String {
        lock.lock()
        let a = input.sorted(), b = other.sorted()
        lock.unlock()
        func p(_ v: [Double], _ q: Double) -> Double { v.isEmpty ? 0 : v[min(v.count - 1, Int(Double(v.count) * q))] }
        return String(format: "gpu input n%d p50 %.3f p95 %.3f max %.3f; other n%d p50 %.3f p95 %.3f max %.3f",
                      a.count, p(a, 0.5), p(a, 0.95), a.last ?? 0, b.count, p(b, 0.5), p(b, 0.95), b.last ?? 0)
    }
}

/// Renders every surface that changed this run loop turn, just before Core Animation commits it, so a
/// frame lands with the layer moves of the same turn (scroll, zoom, bake) and several changes in one
/// turn cost one frame.
///
/// Two places commit a transaction: UIKit's update (touches, gestures, scroll deceleration, display links)
/// commits inside the update sequence without returning to the run loop, so a run loop observer would be a
/// transaction late there; every other change commits in Core Animation's run loop observer. So the flush
/// runs from both: each surface's update link calls it in the `beforeCATransactionCommit` phase,
/// and a run loop observer runs it just before Core Animation's. `isCommitting` is true from that
/// flush until the commit is done: a camera change made inside the commit (a layout pass) renders at once.
@MainActor enum InkSurfaceCommit {
    private static var pending: [InkSurfaceView] = []
    private static var observer: CFRunLoopObserver?
    private static var after: CFRunLoopObserver?
    /// Work that must run once per transaction before the surfaces render (the page stack's camera
    /// records: one per page per transaction, the camera that reaches the screen).
    private static var actions: [ObjectIdentifier: () -> Void] = [:]
    /// Between the pre-commit flush and the end of the commit.
    private(set) static var isCommitting = false
    /// During the flush from UIKit's update (the commit link's pre-commit phase), not the run loop observer's.
    private(set) static var isUpdateFlush = false

    static func schedule(_ v: InkSurfaceView, wake: Bool = true) {
        install()
        let first = pending.isEmpty && actions.isEmpty
        if !pending.contains(where: { $0 === v }) { pending.append(v) }
        if wake { self.wake(first: first) }
    }

    /// Runs `action` once before the next flush (keyed by `owner`: a second call replaces the first).
    static func beforeFlush(_ owner: AnyObject, _ action: @escaping () -> Void) {
        install()
        let first = pending.isEmpty && actions.isEmpty
        actions[ObjectIdentifier(owner)] = action
        wake(first: first)
    }

    private static func wake(first: Bool) {
        // No main-queue flush (it could run before the transaction's real pre-commit point,
        // so a later camera change in the same transaction rendered a second frame). While UIKit's updates keep
        // the run loop busy (a frame after a lift could wait about 1 s), every update runs the
        // surface's link, whose pre-commit phase flushes; outside updates the run loop observer does.
        CFRunLoopWakeUp(CFRunLoopGetMain())
        #if targetEnvironment(macCatalyst)
        if first { DispatchQueue.main.async { flush() } }
        #endif
    }

    private static func install() {
        guard observer == nil else { return }
        // Core Animation's commit observer has order 2000000; this one runs just before it, the second
        // just after it.
        let o = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue,
                                                   true, 1_999_000) { _, _ in
            MainActor.assumeIsolated { flush(); isCommitting = true }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes)
        observer = o
        let a = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue,
                                                   true, 2_001_000) { _, _ in
            MainActor.assumeIsolated { transactionEnded() }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), a, .commonModes)
        after = a
    }

    /// The update link's phases (`InkSurfaceView`'s commit link).
    static func beforeUpdateCommit() {
        isUpdateFlush = true
        flush()
        isUpdateFlush = false
        isCommitting = true
    }
    /// The transaction committed: every surface may present again.
    static func transactionEnded() {
        isCommitting = false
        for v in InkSurfaceView.liveSurfaces where v.presentedInTransaction { v.presentedInTransaction = false }
        #if DEBUG
        InkSurfaceProbe.transactionEnded()
        #endif
    }

    static func afterUpdateCommit() {
        transactionEnded()
        #if DEBUG
        ScrollWork.committed()
        #endif
        // The ledger's commit mark for every update commit while a surface is on screen (the pacer's link marks
        // only while the pen is down, the run loop observer only when the run loop sleeps).
        InkFrameLedger.markCommit()
    }

    /// Main-thread time of the forced layout and of the whole flush (layout, camera
    /// records, frames), split by whether a zoom runs (`surf` line; `surf reset` clears).
    struct Timing {
        private var values: [Double] = []
        private(set) var count = 0
        private(set) var maxMs = 0.0
        mutating func add(_ ms: Double) {
            count += 1
            maxMs = max(maxMs, ms)
            if values.count < 8192 { values.append(ms) }
        }
        mutating func reset() { self = Timing() }
        var summary: String {
            guard !values.isEmpty else { return "0" }
            let s = values.sorted()
            return String(format: "n %d p50 %.2f p95 %.2f max %.2f ms", count, s[s.count / 2], s[min(s.count - 1, s.count * 95 / 100)], maxMs)
        }
    }
    static var layoutTiming = Timing()
    static var flushTiming = Timing()
    static var zoomFlushTiming = Timing()
    static func resetTimings() { layoutTiming.reset(); flushTiming.reset(); zoomFlushTiming.reset() }

    static func flush() {
        let start = CACurrentMediaTime()
        let worked = !pending.isEmpty || !actions.isEmpty
        defer {
            if worked {
                let ms = (CACurrentMediaTime() - start) * 1000
                if InkSurfaceView.zooming { zoomFlushTiming.add(ms) } else { flushTiming.add(ms) }
            }
        }
        if !pending.isEmpty || !actions.isEmpty {
            // The commit's layout pass runs after this flush; a scroll view that re-clamps its offset there
            // moved the camera again and a second frame joined the transaction (on the iPad: 9 shown frames 2 to
            // 5 pt off the page's camera). Layout first, so the frame below is the transaction's last camera.
            var windows: [UIWindow] = []
            for v in pending { if let w = v.window, !windows.contains(where: { $0 === w }) { windows.append(w) } }
            let l0 = CACurrentMediaTime()
            for w in windows { w.layoutIfNeeded() }
            if !windows.isEmpty { layoutTiming.add((CACurrentMediaTime() - l0) * 1000) }
        }
        if !actions.isEmpty {
            let run = actions
            actions.removeAll(keepingCapacity: true)
            for a in run.values { a() }
        }
        guard !pending.isEmpty else { return }
        let views = pending
        pending.removeAll(keepingCapacity: true)
        for v in views { v.commitFrame() }
    }
}

#if DEBUG
/// Probes for the simulator tests (`SurfaceTransactionUITests`, `surf probe ...` debug commands).
/// Each one can switch back to the old logic, so a test shows the case failing before and passing after.
@MainActor enum InkSurfaceProbe {
    // Every frame finds no drawable from the zoom's drawable growth until 0.4 s after the bake;
    // after each commit in that window the layers' distance from where their on-glass picture belongs.
    static var growFailArmed = false
    static var growFailing = false
    /// Old logic: the hold re-places the layer from `shownCamera` (which a resize clears).
    static var holdUsesShownCamera = false
    static var growths = 0
    // Highlighter layer: old-logic switches and counters.
    static var highlightNoFlag = false
    static var budgetIgnoresHighlight = false
    // Pop at the bake on the plain page: old logic floors only pages with highlighter ink;
    // the lowest zooming density against the full one, and the last one at the bake, per kind of page.
    static var floorHighlightOnly = false
    // Stuck frame: `probe stuck [old]` drops the next present after a camera step; old logic has no
    // watchdog. Read: when the next present came after the drop, and how many retries ran.
    static var dropArmed = false
    static var watchdogOff = false
    static var dropSerial: UInt64 = 0, dropAt: CFTimeInterval = 0, nextAt: CFTimeInterval = 0
    static var retriesAtArm = 0
    // Lift frame: `probe lift [old]` counts frames deferred to the next refresh and
    // where the present after each one ran: in UIKit's update (the commit link's flush) or outside it, per surface.
    // Old logic: the main-queue timer. `liftHid` and `liftLeftAsking`: deferred frames whose layer hid before the
    // update, and how many of those left the commit link asking for updates.
    static var deferByTimer = false
    static var deferrals = 0, deferredInUpdate = 0, deferredOutside = 0, liftHid = 0, liftLeftAsking = 0
    static var liftCounts = ""
    private static var deferralPending: Set<ObjectIdentifier> = []

    static func resetLift(old: Bool) {
        deferByTimer = old; deferrals = 0; deferredInUpdate = 0; deferredOutside = 0; deferralPending = []
        liftHid = 0; liftLeftAsking = 0; liftCounts = ""
    }

    static func noteDeferral(_ v: AnyObject) { deferrals += 1; deferralPending.insert(ObjectIdentifier(v)) }

    static func notePresentAfterDeferral(_ v: AnyObject, inUpdate: Bool) {
        guard deferralPending.remove(ObjectIdentifier(v)) != nil else { return }
        if inUpdate { deferredInUpdate += 1 } else { deferredOutside += 1 }
    }

    static func armDrop(old: Bool) {
        dropArmed = true; watchdogOff = old; dropSerial = 0; dropAt = 0; nextAt = 0
        retriesAtArm = InkSurfaceView.presentRetries
    }

    static func noteDrop(_ serial: UInt64) { dropSerial = serial; dropAt = CACurrentMediaTime() }

    static func notePresent(_ serial: UInt64, dropped: Bool) {
        if !dropped, dropAt > 0, nextAt == 0, serial != dropSerial { nextAt = CACurrentMediaTime() }
    }

    static var stuckSummary: String {
        let period = InkSurfaceView.liveSurfaces.first.map { $0.probeRefresh } ?? (1.0 / 60)
        let ms = nextAt > 0 ? (nextAt - dropAt) * 1000 : -1
        return String(format: "dropped=%d;caughtup=%.1f;refreshes=%.2f;period=%.1f;retries=%d;", dropAt > 0 ? 1 : 0, ms,
                      ms < 0 ? -1 : ms / 1000 / period, period * 1000, InkSurfaceView.presentRetries - retriesAtArm)
    }
    static var plainMin: CGFloat = 9, plainBake: CGFloat = 9, highlightMin: CGFloat = 9, highlightBake: CGFloat = 9
    static var bakesSeen = 0

    static func resetFloor(old: Bool) {
        floorHighlightOnly = old
        plainMin = 9; plainBake = 9; highlightMin = 9; highlightBake = 9; bakesSeen = 0
    }

    static func noteZoomRatio(highlighted: Bool, _ k: CGFloat) {
        if highlighted { highlightMin = min(highlightMin, k) } else { plainMin = min(plainMin, k) }
    }

    static func floorBake(_ surfaces: [(highlighted: Bool, ratio: CGFloat?)]) {
        bakesSeen += 1
        for s in surfaces {
            guard let k = s.ratio else { continue }
            if s.highlighted { highlightBake = min(highlightBake, k) } else { plainBake = min(plainBake, k) }
        }
    }

    static var floorSummary: String {
        let f = { (k: CGFloat) in k > 8 ? "-" : String(format: "%.3f", k) }
        return "plainmin=\(f(plainMin));plainbake=\(f(plainBake));hlmin=\(f(highlightMin));hlbake=\(f(highlightBake));bakes=\(bakesSeen);"
            + "surfaces=\(InkSurfaceView.liveSurfaces.filter { $0.window != nil && !$0.isHidden }.count);"
    }
    static var holdSkipsHighlight = false
    static var highlightFailing = false
    static var highlightPresents = 0
    static var highlightFailedTries = 0
    static var repairs = 0
    static var highlightMissIgnored = false
    static var backoffNeedsShown = false
    static var inkFailAll = false
    static var hiddenTries = 0
    static var peakPixels = 0
    static var peakZoomPixels = 0
    /// The most one surface (both its layers) held while zooming.
    static var peakZoomSurfacePixels = 0
    /// What the largest surface held in the first zooming commit (the drawables from rest, plus prepareForZoom).
    static var zoomStartSurfacePixels = 0
    static var lastSize = ""
    private static var wasZooming = false
    static var highlightWorst = 0.0
    static var lastPrep = ""
    static var measured = 0
    static var unmeasured = 0
    static var failedFrames = 0
    static var bakes = 0
    static var commitsChecked = 0
    static var worstRegisterPixels = 0.0
    private static var checking = false

    static func armGrowFail(old: Bool) {
        growFailArmed = true
        growFailing = false
        holdUsesShownCamera = old
        growths = 0; failedFrames = 0; bakes = 0; commitsChecked = 0; worstRegisterPixels = 0; lastPrep = ""; measured = 0; unmeasured = 0; highlightWorst = 0; repairs = 0
        holdSkipsHighlight = old
    }

    static func bakeEnded() {
        guard growFailing else { return }
        bakes += 1
        checking = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            MainActor.assumeIsolated {
                checking = false
                growFailing = false
                growFailArmed = false
                holdUsesShownCamera = false
                holdSkipsHighlight = false
                for v in InkSurfaceView.liveSurfaces { v.probeRedraw() }
            }
        }
    }

    static func transactionEnded() {
        let total = InkSurfaceView.liveSurfaces.reduce(0) { $0 + $1.probeTruePixels }
        peakPixels = max(peakPixels, total)
        if InkSurfaceView.zooming {
            peakZoomPixels = max(peakZoomPixels, total)
            let biggest = InkSurfaceView.liveSurfaces.max { $0.probeTruePixels < $1.probeTruePixels }
            let px = biggest?.probeTruePixels ?? 0
            if !wasZooming { zoomStartSurfacePixels = px }
            if px > peakZoomSurfacePixels { lastSize = biggest?.probeSizes ?? "" }
            peakZoomSurfacePixels = max(peakZoomSurfacePixels, px)
        }
        wasZooming = InkSurfaceView.zooming
        guard checking else { return }
        commitsChecked += 1
        for v in InkSurfaceView.liveSurfaces {
            if let e = v.probeHighlightRegisterPixels() { highlightWorst = max(highlightWorst, e) }
            if let e = v.probeRegisterPixels() { measured += 1; worstRegisterPixels = max(worstRegisterPixels, e) }
            else if v.window != nil, !v.isHidden { unmeasured += 1 }
        }
    }

    static var growFailSummary: String {
        "armed=\(growFailArmed ? 1 : 0);growths=\(growths);failed=\(failedFrames);bakes=\(bakes);commits=\(commitsChecked);"
            + String(format: "worst=%.2f;", worstRegisterPixels) + "prep=\(lastPrep);measured=\(measured);unmeasured=\(unmeasured);repairs=\(repairs);" + String(format: "hlworst=%.2f;", highlightWorst)
    }

    // Fidelity 2: two renders in one run loop turn with a 150 ms main-thread stall between them.
    /// Old logic: a flag older than 0.1 s counts as stale.
    static var staleReset = false
    static var twiceSummary = "none"
}

extension InkSurfaceView {
    /// Pixels between the layer's frame and where the picture on glass belongs at today's baked scale.
    fileprivate func probeRegisterPixels() -> Double? {
        guard let window, !isHidden, !metal.isHidden, let g = glassCamera, scale > 0 else { return nil }
        let d = placement(g)
        let f = CGRect(x: d.pageRect.minX * scale, y: d.pageRect.minY * scale, width: d.pageRect.width * scale,
                       height: d.pageRect.height * scale)
        let m = metal.frame
        return Double(max(abs(f.minX - m.minX), abs(f.minY - m.minY), abs(f.width - m.width), abs(f.height - m.height))
                      * window.screen.scale)
    }

    fileprivate func probeRedraw() { if window != nil, !isHidden { setNeedsFrame() } }

    /// The highlighter layer's distance from where its picture belongs (nil when it does not show).
    fileprivate func probeHighlightRegisterPixels() -> Double? {
        let h = highlight.layer
        guard let window, !isHidden, !h.isHidden, let g = highlightShown?.camera, scale > 0 else { return nil }
        let d = placement(g)
        let f = CGRect(x: d.pageRect.minX * scale, y: d.pageRect.minY * scale, width: d.pageRect.width * scale,
                       height: d.pageRect.height * scale)
        let m = h.frame
        return Double(max(abs(f.minX - m.minX), abs(f.minY - m.minY), abs(f.width - m.width), abs(f.height - m.height))
                      * window.screen.scale)
    }

    fileprivate var probeRefresh: Double { pacer.refreshDuration }

    fileprivate var probeSizes: String {
        "\(Int(metal.drawableSize.width))x\(Int(metal.drawableSize.height))+\(highlight.layer.isHidden ? "hidden" : "\(Int(highlight.layer.drawableSize.width))x\(Int(highlight.layer.drawableSize.height))")"
    }
    /// Drawable pixels both layers really hold (whatever the budget counts).
    fileprivate var probeTruePixels: Int {
        guard window != nil else { return 0 }
        func px(_ l: CAMetalLayer) -> Int { l.isHidden || l.drawableSize.width * l.drawableSize.height <= 1 ? 0 : Int(l.drawableSize.width * l.drawableSize.height) }
        return px(metal) + px(highlight.layer)
    }

    /// Blocker 2: the most drawable pixels both layers of all surfaces held after a commit (any time, and while
    /// zooming), against the budget, in MB (times the drawable count).
    static var probePeakSummary: String {
        let w = liveSurfaces.first(where: { $0.window != nil })?.window
        let budget = w.map { budgetPixels($0) } ?? 0
        let mb = { (px: Int) in Double(px) * 4 * Double(drawableCount) / 1_048_576 }
        return String(format: "peak=%.1f;zoompeak=%.1f;zoomsurf=%.1f;zoomstart=%.1f;budget=%.1f;", mb(InkSurfaceProbe.peakPixels),
                      mb(InkSurfaceProbe.peakZoomPixels), mb(InkSurfaceProbe.peakZoomSurfacePixels),
                      mb(InkSurfaceProbe.zoomStartSurfacePixels), Double(budget) * 4 * Double(drawableCount) / 1_048_576)
            + "sizes=\(InkSurfaceProbe.lastSize);"
    }

    /// Blocker 1: a highlighter-only frame (after a missed highlighter frame), then a camera change of 1 pt in the
    /// same run loop turn. Counts highlighter presents.
    static func probeTwiceHighlight(old: Bool) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let views = liveSurfaces.filter { $0.window != nil && !$0.isHidden && !$0.metal.isHidden && $0.highlight.hasInk }
                InkSurfaceProbe.highlightNoFlag = old
                let h0 = InkSurfaceProbe.highlightPresents, k0 = holds
                for v in views {
                    v.highlightShown = nil
                    v.highlightMissed = true
                    v.render(input: false, lowLatency: false)
                }
                let first = InkSurfaceProbe.highlightPresents - h0
                for v in views {
                    v.visible = v.visible.offsetBy(dx: 0, dy: 1 / max(v.scale, 0.01))
                    v.render(input: false, lowLatency: false)
                }
                InkSurfaceProbe.highlightNoFlag = false
                InkSurfaceProbe.twiceSummary = "views=\(views.count);first=\(first);presents=\(InkSurfaceProbe.highlightPresents - h0);holds=\(holds - k0);"
                for v in views { v.visible = v.visible.offsetBy(dx: 0, dy: -1 / max(v.scale, 0.01)); v.setNeedsFrame() }
            }
        }
    }

    /// Blocker 4: the highlighter has no drawable for 0.3 s while it must redraw (at rest). After 1 s, whether it
    /// shows its current strokes.
    static func probeHighlightFail(old: Bool) -> String {
        let views = liveSurfaces.filter { $0.window != nil && !$0.isHidden && !$0.metal.isHidden && $0.highlight.hasInk }
        InkSurfaceProbe.highlightMissIgnored = old
        InkSurfaceProbe.highlightFailing = true
        InkSurfaceProbe.highlightFailedTries = 0
        for v in views { v.highlightShown = nil; v.setNeedsFrame() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            MainActor.assumeIsolated { InkSurfaceProbe.highlightFailing = false }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            MainActor.assumeIsolated {
                InkSurfaceProbe.highlightMissIgnored = false
                let stale = views.filter { v in v.highlightShown == nil || v.highlightShown?.version != v.highlight.version }.count
                InkSurfaceProbe.twiceSummary = "views=\(views.count);stale=\(stale);tries=\(InkSurfaceProbe.highlightFailedTries);retrying=\(views.filter { $0.retrying }.count);"
            }
        }
        return "hlfail pending"
    }

    /// Blocker 5: the layer hides (as in the background), then every ink drawable fails for 0.3 s from the first
    /// show; counts the tries.
    static func probeFirstShowFail(old: Bool) -> String {
        let views = liveSurfaces.filter { $0.window != nil && !$0.isHidden && !$0.metal.isHidden }
        InkSurfaceProbe.backoffNeedsShown = old
        InkSurfaceProbe.hiddenTries = 0
        InkSurfaceProbe.inkFailAll = true
        for v in views { v.shownCamera = nil; v.hideLayer(); v.setNeedsFrame() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            MainActor.assumeIsolated {
                InkSurfaceProbe.inkFailAll = false
                let tries = InkSurfaceProbe.hiddenTries
                InkSurfaceProbe.backoffNeedsShown = false
                for v in views { v.setNeedsFrame() }
                InkSurfaceProbe.twiceSummary = "views=\(views.count);tries=\(tries);"
            }
        }
        return "firstfail pending"
    }

    /// Every visible surface takes the memory-warning path (drawables shrink to the visible part), so the next
    /// zoom's start must grow them again.
    static func probeShrink() -> String {
        let views = liveSurfaces.filter { $0.window != nil && !$0.isHidden && !$0.metal.isHidden }
        for v in views { v.memoryWarning() }
        return "shrunk " + drawableSizes
    }

    /// Listed pieces of every surface in a window (for a test: the page must be over the dense threshold).
    static var probePieces: String {
        "pieces=" + liveSurfaces.filter { $0.window != nil }.map { "\($0.ink.pieceCount)" }.joined(separator: ",") + ";"
            + "threshold=\(InkSurfaceInk.cacheThreshold);viewOnly=\(InkSurfaceInk.probeViewOnlyChanges);grownAge=\(InkSurfaceInk.probeGrownAgeFrames);ageFrames=\(InkSurfaceInk.ageFrames);"
    }

    /// Renders every visible surface twice in this run loop turn, 150 ms apart (no commit between them).
    static func probeTwice(old: Bool) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let views = liveSurfaces.filter { $0.window != nil && !$0.isHidden && !$0.metal.isHidden }
                InkSurfaceProbe.staleReset = old
                let p0 = framesPresented, h0 = holds
                for v in views { v.render(input: false, lowLatency: false) }
                let p1 = framesPresented
                Thread.sleep(forTimeInterval: 0.15)
                for v in views { v.render(input: false, lowLatency: false) }
                InkSurfaceProbe.staleReset = false
                InkSurfaceProbe.twiceSummary = "views=\(views.count);first=\(p1 &- p0);presents=\(framesPresented &- p0);holds=\(holds - h0);"
            }
        }
    }

    /// Lift frame: every visible surface presents a frame and at once asks for another (as a lift's finished frame
    /// follows its live frame), three times 0.3 s apart from 0.3 s on. The second frame is deferred to the next
    /// refresh and must present in UIKit's next update. Those counts are taken at 1.1 s. Then once
    /// more, and 3 ms later, before the update, the layer hides: the commit link must stop asking for updates at
    /// once; the layer shows again. After 1.5 s: the counts, hidden deferrals and how many left the link asking,
    /// and surfaces whose commit link still asks for updates (`probe lift?`).
    static func probeLift(old: Bool) {
        InkSurfaceProbe.resetLift(old: old)
        InkSurfaceProbe.twiceSummary = "pending"
        let views = liveSurfaces.filter { $0.window != nil && !$0.isHidden && !$0.metal.isHidden }
        for k in 1...3 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3 * Double(k)) {
                MainActor.assumeIsolated {
                    for v in views { v.render(input: false, lowLatency: false); v.setNeedsFrame() }
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
            MainActor.assumeIsolated {
                InkSurfaceProbe.liftCounts = "deferrals=\(InkSurfaceProbe.deferrals);inUpdate=\(InkSurfaceProbe.deferredInUpdate);"
                    + "outside=\(InkSurfaceProbe.deferredOutside);"
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            MainActor.assumeIsolated {
                for v in views { v.render(input: false, lowLatency: false); v.setNeedsFrame() }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.003) {
                    MainActor.assumeIsolated {
                        for v in views where v.deferredFrame && !v.timerDeferral {
                            InkSurfaceProbe.liftHid += 1
                            v.hideLayer()
                            #if !targetEnvironment(macCatalyst)
                            if v.commitLink?.requiresContinuousUpdates == true { InkSurfaceProbe.liftLeftAsking += 1 }
                            #endif
                            v.shownCamera = nil
                            v.setNeedsFrame()
                        }
                    }
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            MainActor.assumeIsolated {
                #if targetEnvironment(macCatalyst)
                let asking = 0
                #else
                let asking = views.filter { $0.commitLink?.requiresContinuousUpdates == true }.count
                #endif
                InkSurfaceProbe.twiceSummary = "views=\(views.count);" + InkSurfaceProbe.liftCounts
                    + "hid=\(InkSurfaceProbe.liftHid);leftAsking=\(InkSurfaceProbe.liftLeftAsking);asking=\(asking);"
                InkSurfaceProbe.deferByTimer = false
            }
        }
    }
}
#endif
