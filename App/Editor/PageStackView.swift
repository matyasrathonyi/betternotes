import UIKit
import NibStore
import NibFormat
import NibEditing
import NibStroke
import NibPerf
import NibInkFile

@MainActor
protocol PageStackDataSource: AnyObject {
    var pages: [EditorPage] { get }
    /// A slot for `index` is about to show; load its ink if needed.
    func pageWillAppear(_ index: Int)
}

@MainActor
protocol PageStackDelegate: AnyObject {
    func pageStackDidScroll(_ stack: PageStackView)
}

/// Vertical stack of pages in a `UIScrollView` with one zoom view. Live slots exist only for the
/// visible pages plus or minus one, from a small pool. Pinch zooms by transform; when it ends the
/// zoom is baked into the layout so PencilKit and the paper re-render sharp.
final class PageStackView: UIView, UIScrollViewDelegate {
    /// True while a popover is up over the editor. The tap that closes a popover
    /// can reach the views under it (iPadOS 26 and later); here it must not ink or select.
    var blocksTouches: (() -> Bool)?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if blocksTouches?() == true { return nil }
        // A touch on frozen pages (the stale state was not caught at the last lift). The reset waits until that
        // touch lifts (on the iPad, a reset while it is down, on the next turn or before it is
        // delivered, cancels it, a Pencil stroke after one turn, and left the pages stuck for the next drag too).
        if let event, event.type == .touches, touchCounter.down == 0, staleTouchWatch == nil, hasStaleGestures {
            watchStaleTouchEnd(event)
        }
        #if targetEnvironment(macCatalyst)
        if let event, event.type == .touches, let scroller = scrollerPress(at: point, event: event) { return scroller }
        #endif
        return super.hitTest(point, with: event)
    }

    #if targetEnvironment(macCatalyst)
    /// Mac: Catalyst drags a scroll view's scroller through its pan,
    /// and the pages' pan takes neither the mouse (a pointer touch; it takes finger touches only, the Pencil's while
    /// it scrolls) nor one touch alone (one mouse press draws, `applyInputPolicy`), so the scroller could not be
    /// grabbed or its track clicked. A press on the vertical scroller's strip (the right edge of the pages' area
    /// while they scroll) is the scroll view's, with a pan that takes that one pointer touch, as on any Mac scroll
    /// view; every other press finds the pan as it was. Over a page the strip is the scroller's only while the
    /// scroller shows (`MacScrollerShown`), so ink and clicks at a zoomed page's edge still reach the page.
    private func scrollerPress(at point: CGPoint, event: UIEvent?) -> UIView? {
        let p = convert(point, to: scroll)
        let b = scroll.bounds
        let inset = scroll.adjustedContentInset
        var onStrip = scroll.showsVerticalScrollIndicator && scroll.isScrollEnabled
            && scroll.contentSize.height + inset.top + inset.bottom > b.height + 0.5
            && p.x >= b.maxX - MacScrollerShown.strip && p.x <= b.maxX && p.y >= b.minY && p.y <= b.maxY
        if onStrip, !MacScrollerShown.shows(lastScroll: lastScrollTime) {
            // A page under the point takes the press while the scroller is hidden.
            let hit = super.hitTest(point, with: event)
            onStrip = hit == nil || hit === scroll || hit === content || hit === self
        }
        setScrollerPan(onStrip)
        return onStrip ? scroll : nil
    }

    /// The pages' pan for a press on the scroller (one pointer touch), or as `applyInputPolicy` and `pencilScrolls`
    /// left it. Read from the pan itself, so a policy change in between cannot leave it stale.
    private func setScrollerPan(_ on: Bool) {
        let pan = scroll.panGestureRecognizer
        let pointer = NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
        if on {
            if pan.minimumNumberOfTouches != 1 { pan.minimumNumberOfTouches = 1 }
            if !pan.allowedTouchTypes.contains(pointer) { pan.allowedTouchTypes.append(pointer) }
        } else if pan.allowedTouchTypes.contains(pointer) {
            pan.allowedTouchTypes.removeAll { $0 == pointer }
            pan.minimumNumberOfTouches = effectiveFingerDraws ? 2 : 1
        }
    }
    #endif
    /// When the pages last scrolled (Mac: an overlay scroller shows for a moment after).
    private var lastScrollTime: CFTimeInterval = 0

    /// After an AirDrop and back, the canvas could stay frozen until something was drawn on it. A finger that
    /// starts on the pages and that the system then takes (a swipe up
    /// from the bottom edge for the Dock or Home, Control Center from the corner) leaves the page stack's recognisers
    /// finished (on the iPad: scroll pan 3 ended; pinch, taps, object pan and touch counter 5 failed) and UIKit never
    /// resets them: for UIKit that touch never ended. The scroll pan never begins again (offset unchanged after every
    /// drag, also after the background and back) until a Pencil stroke. A field log: a
    /// finger contact 1.6 s before Nib left, then 20 s with no scroll until a Pencil stroke. Turning the recognisers
    /// off and on does not reset them. With no touch counted on the pages and a recogniser still finished on the
    /// next turn (or after a deceleration, or at a new touch), the scroll view is re-attached (`flushStaleTouches`).
    private func checkStaleGestures(via: String = "lift") {
        #if DEBUG
        if Self.staleGestureResetOff { return }
        if Self.staleHitOnly, !via.hasPrefix("hit") { return }
        #endif
        guard touchCounter.down == 0, !scroll.isTracking, !scroll.isZooming, !scroll.isDecelerating, !isSnapping,
              hasStaleGestures else { return }
        let pinch = scroll.pinchGestureRecognizer
        let before = "\(scroll.panGestureRecognizer.state.rawValue)/\(pinch?.state.rawValue ?? -1)"
        flushStaleTouches()
        staleGestureResets += 1
        let after = "\(scroll.panGestureRecognizer.state.rawValue)/\(pinch?.state.rawValue ?? -1)"
        #if NIB_INK
        InkFieldRecorder.event("gestureReset", ["before": before, "after": after, "via": via])
        #endif
    }

    private var hasStaleGestures: Bool {
        func finished(_ g: UIGestureRecognizer) -> Bool { g.state == .ended || g.state == .cancelled || g.state == .failed }
        return finished(scroll.panGestureRecognizer) || scroll.pinchGestureRecognizer.map(finished) == true
    }

    /// Checks every 50 ms whether the touches of `event` (UIKit's shared touch event) have all lifted, then resets;
    /// gives up after 60 s with a touch still down.
    private var staleTouchWatch: Timer?
    private func watchStaleTouchEnd(_ event: UIEvent) {
        let start = CACurrentMediaTime()
        let watch = Timer(timeInterval: 0.05, repeats: true) { [weak self, weak event] timer in
            let stop = MainActor.assumeIsolated { () -> Bool in
                let down = event?.allTouches?.contains { $0.phase != .ended && $0.phase != .cancelled } ?? false
                let late = CACurrentMediaTime() - start > 60
                guard !down || late else { return false }
                self?.staleTouchWatch = nil
                if !down { self?.checkStaleGestures(via: "hit") }
                return true
            }
            if stop { timer.invalidate() }
        }
        // Common modes: it also fires while UIKit tracks a touch.
        RunLoop.main.add(watch, forMode: .common)
        staleTouchWatch = watch
    }

    /// Takes the scroll view out of the window and puts it back in the same turn: UIKit cancels and resets every
    /// recogniser on it and its subviews (on the iPad: all back to possible, the next drag scrolled). Turning them off
    /// and on, UIApplication's ignore-interaction pair and the window's interaction switch did not.
    /// The ink surfaces hide their layers while out of the window and draw again at once (one frame without ink, only
    /// in this state).
    private func flushStaleTouches() {
        guard let i = subviews.firstIndex(of: scroll) else { return }
        scroll.removeFromSuperview()
        insertSubview(scroll, at: i)
    }

    /// Stale recogniser flushes since launch (DEBUG probe).
    private(set) var staleGestureResets = 0
    let scroll = UIScrollView()
    let content = UIView()
    weak var dataSource: PageStackDataSource?
    weak var delegate: PageStackDelegate?
    /// A canvas's pen has rested mid-stroke (`PageCanvasView.onHold`).
    var onCanvasHold: ((PageCanvasView) -> Void)?
    /// The notebook package folder, for PDF paper and image assets. It arrives after the session
    /// opens, possibly after slots were attached (a layout pass during the open), so live slots get it
    /// here and redraw their paper and objects.
    var assetRoot: URL? {
        didSet {
            guard assetRoot != oldValue else { return }
            let all = pages
            for slot in live.values {
                slot.assetRoot = assetRoot
                guard all.indices.contains(slot.index) else { continue }
                slot.showAssets(all[slot.index], scale: scale)
            }
        }
    }

    /// Screen space kept free above the first page (for the floating tool capsule) and below the last.
    /// Landscape: the page starts 61 pt under the toolbar and ends 25 pt above
    /// the screen edge, so a 455x588 page fits at 491x634 (x 360 to 851).
    var topInset: CGFloat = 60 { didSet { setNeedsLayout() } }
    var bottomInset: CGFloat = PageStackView.baseBottomInset
    static let baseBottomInset: CGFloat = 25
    /// Portrait: a 781 pt page column with 27 pt each side.
    /// The page's side margin at fit; iPhone: none (`PhoneChrome.pageSideMargin`), the page runs edge to edge.
    var sideMargin: CGFloat = 27
    /// iPhone (`EditorViewController`): vertical pages fit the width only. Fitting the whole page left it a fifth of the
    /// width of a landscape phone (166 pt of 874); in portrait both fits are the same.
    var fitsWidth = false

    /// The fit scale for `viewport`: the whole first page, or its width with `fitsWidth` on vertical pages.
    private func fit(_ viewport: CGSize) -> CGFloat {
        let widest = max(layout.size.width, layout.sizes.first?.width ?? 0)
        guard fitsWidth, !isHorizontal, widest > 0, viewport.width > 0 else { return layout.fitScale(viewport: viewport) }
        return viewport.width / widest
    }
    let maxZoomFactor: CGFloat = 5
    /// Pull to Add Page: dragging this far past the end of the last page adds one when released.
    /// The ring is full at 415 pt of pull.
    static let pullToAddDistance: CGFloat = 415
    /// The page in the middle of the screen changed (memory governance drops far pages then).
    var onCurrentPageChanged: ((Int) -> Void)?
    private var reportedCurrent = -1
    /// Set by the editor: called when the user pulled past the last page and let go.
    var onPullToAddPage: (() -> Void)?
    /// Pages can be added right now (not read-only, not closing).
    var canPullToAddPage: () -> Bool = { false }
    private let pullIndicator = PullToAddIndicator()
    /// The light tick at the threshold, prepared when a drag starts so it plays on time.
    private let pullHaptic = UIImpactFeedbackGenerator(style: .light)
    // Pull to Add Page and the landing scroll (App/Editor/Pages/PageStackMotion.swift).
    private lazy var landing = PageScrollAnimator(scroll: scroll)
    /// Extra bottom inset while a drag may pull past the end, so the page follows the fingers 1:1.
    private var pullRoom: CGFloat = 0 { didSet { if pullRoom != oldValue { updateInsets() } } }
    /// The pull was released armed: the next landing (`scrollTo(animated:)`) takes it.
    private var pullReleased = false
    /// The ring fades after an armed release; the scroll callbacks leave it alone meanwhile.
    private var pullFading = false
    /// A pull released short of the threshold is animating back to the end (the pull room stays till then).
    private var pullSpringing = false
    /// Arming needs the finger slower than this (pt/s): a flick that runs past the end is navigation,
    /// not a pull (each fast flick at the end of a notebook used to add a page).
    static let pullArmMaxSpeed: CGFloat = 1200
    /// A release moving up the page column faster than this (pt/s) is a flick and adds nothing.
    static let pullFlickReleaseSpeed: CGFloat = 2500
    private lazy var doubleTap: UITapGestureRecognizer = {
        let g = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        g.numberOfTapsRequired = 2
        g.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        g.cancelsTouchesInView = false
        g.delaysTouchesEnded = false
        return g
    }()

    private(set) var layout = PageLayout(sizes: [])
    /// Settings > Scrolling Direction > Horizontal: pages side by side, a swipe moves
    /// one page at the fit zoom. Switching keeps the current page.
    var isHorizontal = false {
        didSet {
            guard isHorizontal != oldValue else { return }
            isJumping = true
            defer { isJumping = false }
            let current = currentIndex
            lockedOffsetX = nil
            fittedSize = .zero
            scale = 1
            scroll.zoomScale = 1
            reloadLayout()
            scrollTo(page: current)
        }
    }
    private(set) var scale: CGFloat = 1
    private(set) var fitScale: CGFloat = 1
    /// Live slots by the page id they show. A slot keeps its page for its whole time on screen and
    /// follows it to a new index; `slot.index` is the page's current index.
    private(set) var live: [PageID: PageSlotView] = [:]
    private var pool: [PageSlotView] = []
    private var fittedSize: CGSize = .zero
    private var isBaking = false
    // Width snap: the pinch that is zooming, and the zoom before the last snap to the width.
    private var pinchStartFactor: CGFloat = 1
    /// (time, zoom) while the fingers move: the end velocity is measured over the last 0.1 s, so
    /// the lift (which UIKit's pinch velocity can read as a jolt) does not count.
    private var pinchSamples: [(t: CFTimeInterval, z: CGFloat)] = []
    private var pinchPoint: CGPoint?
    private var isPinchZoom = false
    private var factorBeforeWidthSnap: CGFloat?
    /// The last pinch for the DEBUG status: `start>end@velocity>target` (`-` before any).
    private(set) var lastPinchSummary = "-"
    /// True while a snap animates: no page leaves the screen until it lands (no blank pages).
    private(set) var isSnapping = false
    /// The snap zoom's display-link driver (`animateZoom`).
    private lazy var zoomAnimator = FrameAnimator()
    /// The Mac mouse wheel's page turns side by side (`wheelNotch`).
    private var wheelPager = WheelPager()
    /// The x offset a vertical-start drag is held at (through its deceleration), or nil
    /// while the scroll may move freely. Decided in `scrollViewWillBeginDragging` by `ScrollAxisLock`.
    private var lockedOffsetX: CGFloat?
    /// The last drag's axis for the DEBUG status: `v` (held vertical), `free`, or `-` before any.
    private(set) var lastScrollAxis = "-"
    /// The page current when a horizontal drag began; one swipe lands at most one page away.
    private var dragStartPage: Int?

    /// The engine style of the current tool, or nil when it draws no ink (eraser, lasso) or Nib Ink cannot draw.
    var engineStyle: StrokeStyle? {
        didSet {
            guard engineStyle != oldValue else { return }
            reapplyInkGestures()
        }
    }
    /// Every eraser mode is Nib's. PencilKit erases nothing and draws no second ring; the editor
    /// erases every page's strokes (`engineEraserTouches`).
    var nibErases = false
    /// Reduce Latency for the engine tool: draw UIKit's predicted touches.
    var enginePrediction = true { didSet { live.values.forEach { $0.canvas.inkInput.usesPrediction = enginePrediction } } }
    /// An engine stroke finished on a page (nil stroke: cancelled).
    var onEngineStroke: ((PageID, EngineStroke?) -> Void)?
    /// Touches on a page canvas in page points (the engine strokes' eraser follows them).
    var onEraserTouches: ((PageID, UITouch.Phase, [CGPoint]) -> Void)?

    /// One finger draws and two fingers scroll, or (false) only the Pencil draws and one finger scrolls.
    var fingerDraws = true { didSet { applyInputPolicy() } }

    /// No canvas takes ink (closing, read-only, notebook gone). Turning it on cancels a stroke in progress.
    /// In Read Only the Apple Pencil scrolls the pages like a finger (nothing can be written).
    var pencilScrolls = false {
        didSet {
            guard pencilScrolls != oldValue else { return }
            var types: [UITouch.TouchType] = [.direct]
            if pencilScrolls { types.append(.pencil) }
            scroll.panGestureRecognizer.allowedTouchTypes = types.map { NSNumber(value: $0.rawValue) }
        }
    }

    var isInkBlocked = false {
        didSet { if isInkBlocked != oldValue { reloadAllPages() } }
    }

    /// Lasso and Text modes: the overlays take input and the canvases draw nothing.
    var overlayMode: SelectionOverlayView.Mode = .off {
        didSet {
            guard overlayMode != oldValue else { return }
            updateDoubleTap()
            for (id, slot) in live {
                slot.overlay.mode = overlayMode
                if let page = pages.first(where: { $0.id == id }) { applyInkGesture(slot, page) }
            }
        }
    }
    weak var overlayDelegate: SelectionOverlayDelegate?
    /// A slot is about to show another page (or none): selection and text editing on it must end.
    var onSlotRecycle: ((PageID) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        LiveObjects.add("stacks", self)
        scroll.delegate = self
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.delaysContentTouches = false
        // No zoom rubber band. Past the limit UIKit snapped the zoom back in one step and animated
        // the content with Core Animation (reporting only the end), and the ink of another part of the page
        // stayed on screen (a field log: 5 of 5 pinches past 5.39x). The zoom now stops at the limit.
        // `-inkZoomBounce YES` restores the rubber band for comparison.
        scroll.bouncesZoom = UserDefaults.standard.bool(forKey: "inkZoomBounce")
        scroll.alwaysBounceVertical = true
        scroll.showsHorizontalScrollIndicator = false
        scroll.accessibilityIdentifier = "editor.pageStack"
        // The Pencil never scrolls while it can write: only finger touches pan (see `pencilScrolls`).
        scroll.panGestureRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        #if !targetEnvironment(macCatalyst)
        // Nor zooms: a resting palm plus the Pencil are two touches, which the pinch would otherwise
        // take as a zoom in the middle of a stroke. (Catalyst keeps its trackpad pinch as it is.)
        scroll.pinchGestureRecognizer?.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        #endif
        addSubview(scroll)
        scroll.addSubview(content)
        pullIndicator.alpha = 0
        // Under the pages: the page a release adds slides in over the ring.
        scroll.insertSubview(pullIndicator, belowSubview: content)
        scroll.addGestureRecognizer(doubleTap)
        scroll.pinchGestureRecognizer?.addTarget(self, action: #selector(pinchChanged(_:)))
        scroll.panGestureRecognizer.addTarget(self, action: #selector(panChanged(_:)))
        if InkSurfaceView.gestureWake { addGestureRecognizer(TouchWakeRecognizer()) }
        // The last lift reaches the counter before the pinch and pan have handled that event (their states still
        // say down), so the held-back work runs again on the next turn too (simulator: a bake stayed held back
        // after the last lift, zoom 1.72 unbaked).
        touchCounter.onAllUp = { [weak self] in
            self?.runPending()
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.runPending() } }
            // UIKit resets the recognisers at the end of the event that lifted the last touch; still finished a
            // moment later means the system took a touch (`checkStaleGestures`).
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { MainActor.assumeIsolated { self?.checkStaleGestures() } }
        }
        addGestureRecognizer(touchCounter)
        applyInputPolicy()
        MacPointerEvents.track(self)
        #if DEBUG
        // Probe: the page stack's gesture states as the scroll view's accessibility value (WDA and UI tests read it
        // without touching the app), refreshed twice a second with the test hooks on.
        if EditorTestHooks.isEnabled {
            gestureProbe = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.scroll.accessibilityValue = self?.debugGestureState }
            }
        }
        #endif
    }

    #if DEBUG
    private var gestureProbe: Timer?
    /// Every recogniser on the scroll view and the page stack: name or class, state, enabled; then the scroll and
    /// animation flags that can hold the pages still.
    var debugGestureState: String {
        func row(_ g: UIGestureRecognizer) -> String {
            let n = g.name ?? String(describing: type(of: g))
            return "\(n):\(g.state.rawValue)\(g.isEnabled ? "" : "x")"
        }
        let gs = (scroll.gestureRecognizers ?? []) + (gestureRecognizers ?? [])
        return gs.map(row).joined(separator: ",")
            + ";track=\(scroll.isTracking ? 1 : 0);drag=\(scroll.isDragging ? 1 : 0);decel=\(scroll.isDecelerating ? 1 : 0)"
            + ";zooming=\(scroll.isZooming ? 1 : 0);snap=\(isSnapping ? 1 : 0);settle=\(isSettling ? 1 : 0)"
            + ";anim=\(zoomAnimator.isRunning ? 1 : 0);land=\(landing.isRunning ? 1 : 0);down=\(touchCounter.down)"
            + ";lockX=\(lockedOffsetX.map { String(format: "%.0f", $0) } ?? "-");block=\(blocksTouches?() == true ? 1 : 0)"
            + ";scrollOn=\(scroll.isScrollEnabled ? 1 : 0);ui=\(scroll.isUserInteractionEnabled ? 1 : 0)"
            + String(format: ";off=%.0f,%.0f", scroll.contentOffset.x, scroll.contentOffset.y) + ";resets=\(staleGestureResets)"
    }
    #endif

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var effectiveFingerDraws: Bool {
        #if targetEnvironment(macCatalyst)
        // The mouse does not draw with .pencilOnly.
        true
        #else
        fingerDraws
        #endif
    }

    private func applyInputPolicy() {
        let any = effectiveFingerDraws
        scroll.panGestureRecognizer.minimumNumberOfTouches = any ? 2 : 1
        updateDoubleTap()
        live.values.forEach {
            $0.canvas.pencilOnly = !any
            $0.canvas.inkInput.fingerDraws = any
            $0.overlay.fingerInput = any
        }
    }

    /// One-finger double tap zooms (quick zoom) only when a finger does not draw: with
    /// finger drawing on, two taps are two dots of ink, and in Lasso and Text modes a double tap
    /// belongs to the selection (select a word).
    private func updateDoubleTap() {
        doubleTap.isEnabled = !effectiveFingerDraws && overlayMode == .off
    }

    @objc private func doubleTapped(_ g: UITapGestureRecognizer) {
        guard g.state == .ended else { return }
        quickZoom(at: g.location(in: scroll))
    }

    /// The double tap's zoom (and the Mac's smart zoom): to the screen width at `point` (scroll view coordinates),
    /// or back to the whole page.
    private func quickZoom(at point: CGPoint) {
        guard fittedSize != .zero else { return }
        // On Nib's own zoom path in `NibMotion.zoom` (0.20 s), not UIKit's `zoom(to:animated:)`. The snap
        // path marks itself `isSnapping`, so the axis lock lets go and no page recycles mid-zoom.
        // The screen width first, then back to the whole page (`ZoomSnap.doubleTapTarget`).
        // A double tap during a double-tap or pinch snap counts from where that snap is going (two
        // double taps: the width, then back to the whole page), and takes over from the frame on screen.
        let from = zoomAnimator.isRunning && isSnapping && !isSettling ? (snapTargetFactor ?? zoomFactor) : zoomFactor
        let target = ZoomSnap.doubleTapTarget(factor: from, fitWidth: fitWidthFactor, maxFactor: maxZoomFactor)
        if target == 1 {
            animateZoom(to: 1, keeping: nil, toWidth: false)
        } else {
            animateZoom(to: target, keeping: point, toWidth: true)
        }
    }

    private func applyInkGesture(_ slot: PageSlotView, _ page: EditorPage) {
        let inks = page.isWritable && !isInkBlocked && overlayMode == .off
        // Nib's engine input is the only thing that takes the pen (the canvas
        // is a plain view with no PencilKit gesture at all). The erasers are Nib's (`nibErases`).
        slot.canvas.inkInput.isEnabled = inks && engineStyle != nil
    }

    func reapplyInkGestures() {
        let all = pages
        for (id, slot) in live {
            if let page = all.first(where: { $0.id == id }) { applyInkGesture(slot, page) }
        }
    }

    /// Wires a slot's engine input to its engine layer and to the editor.
    private func connectEngine(_ slot: PageSlotView) {
        let input = slot.canvas.inkInput
        input.fingerDraws = effectiveFingerDraws
        input.usesPrediction = enginePrediction
        input.styleProvider = { [weak self] in self?.engineStyle }
        input.onLive = { [weak slot] builder, newest in
            // Minimal hook: tape's engine stroke is fully transparent (its
            // strip preview is a layer of TapeController), so it is never drawn: no input frame per sample.
            guard let slot, builder.style.color.a > 0 else { return }
            slot.surface.strokeChanged(builder, newestTouch: newest)
        }
        slot.canvas.onPencilHover = { [weak slot] near in
            guard let slot, !near || slot.canvas.inkInput.isEnabled else { return }
            slot.surface.pencilHover(near)
        }
        slot.canvas.onEraserTouches = { [weak self, weak slot] phase, points in
            guard let self, let id = slot?.canvas.pageID else { return }
            onEraserTouches?(id, phase, points)
        }
        input.onFinish = { [weak self, weak slot] stroke in
            guard let self, let slot else { return }
            // A cancelled stroke leaves the live view at once; a finished one stays until the finished
            // ink shows it (the editor appends it to the slot) or the editor drops it (`dropEngineLive`).
            slot.surface.strokeEnded(stroke)
            // A slot that is no longer the live slot of its page (recycled
            // or reassigned before the lift) gets no commit, so its ended stroke must leave the surface
            // here; otherwise it stays on screen with no model copy, also after the slot is reused.
            guard let id = slot.canvas.pageID, live[id] === slot, let onEngineStroke else {
                if stroke != nil { slot.dropEngineLive() }
                return
            }
            onEngineStroke(id, stroke)
            if recycleAfterLift {
                recycleAfterLift = false
                updateVisible()
            }
        }
    }

    // MARK: Layout

    private var pages: [EditorPage] { dataSource?.pages ?? [] }

    private func viewport(_ size: CGSize) -> CGSize {
        CGSize(width: size.width - 2 * sideMargin, height: size.height - topInset - bottomInset)
    }

    /// Call after pages were added, removed or resized. The first call with pages fits the first page.
    func reloadLayout() {
        let all = pages
        let sizes = all.map { CGSize(width: $0.size.w, height: $0.size.h) }
        // Side by side, the vertical seam (1.1% of the width) read as one sheet, so
        // horizontal pages get a 4% gutter (24 pt on a Letter page), the surround showing between them.
        let widest = sizes.map(\.width).max() ?? 0
        let gap = isHorizontal && widest > 0 ? widest * 0.04 : PageLayout.standardGap(widestPage: widest)
        layout = PageLayout(sizes: sizes, gap: gap, horizontal: isHorizontal)
        // Slots whose page left the list go; the others move to their page's new index.
        var indexOf: [PageID: Int] = [:]
        for (i, p) in all.enumerated() { indexOf[p.id] = i }
        for (id, slot) in live {
            if let i = indexOf[id] { setIndex(i, of: slot) } else { recycle(id, slot) }
        }
        guard bounds.width > 0, bounds.height > 0, layout.count > 0 else { return }
        let isFirstFit = fittedSize == .zero
        // The first fit attaches slots only for the page it lands on (and its neighbours), not page 1's on the way.
        if isFirstFit { isJumping = true; isPlacingFirstPage = true }
        defer { if isFirstFit { isJumping = false; isPlacingFirstPage = false } }
        fitScale = fit(viewport(bounds.size))
        if isFirstFit { scale = fitScale }
        fittedSize = bounds.size
        relayout()
        updateZoomLimits()
        if isFirstFit {
            scroll.contentOffset = CGPoint(x: -scroll.contentInset.left, y: -scroll.contentInset.top)
            if let start = firstPage, start > 0 {
                // Opened where it was left (`NotebookPlaces`, a tab's page).
                scrollTo(page: min(start, all.count - 1))
            } else if all.count > 1, all[0].paper.isCover {
                // The cover is page 1; a notebook opens on its first
                // paper page, page 2, with the cover's lower edge just above it.
                scrollTo(page: 1)
            }
            firstPage = nil
            isPlacingFirstPage = false
            updateVisible()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scroll.frame = bounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        if fittedSize == .zero {
            reloadLayout()
        } else if fittedSize != bounds.size {
            // Not while fingers are on the pages (it resets a live zoom); after the gesture.
            if gesturesDown || scroll.isZooming { resizePending = true; return }
            isJumping = true
            defer { isJumping = false }
            // Rotation or window resize: keep the zoom factor relative to fit.
            // The factor counts a live (unbaked) zoom too, which drifted the zoom on
            // every rotation; near fit it snaps to fit, and horizontal pages land centred on the page
            // that was current (they were left between two pages).
            let current = currentIndex
            var factor = zoomFactor
            if abs(factor - 1) < 0.03 { factor = 1 }
            // The page point at the top left of the visible area, in page-layout
            // points, so the same place stays in view when the width changes (the page sidebar
            // opening in portrait showed the next page: the offset stayed while the pages shrank).
            let shown = scroll.zoomScale * scale
            let anchor = CGPoint(x: (scroll.contentOffset.x + scroll.adjustedContentInset.left) / max(shown, 0.0001),
                                 y: (scroll.contentOffset.y + scroll.adjustedContentInset.top) / max(shown, 0.0001))
            if abs(scroll.zoomScale - 1) > 0.0001 {
                isBaking = true
                scroll.zoomScale = 1
                isBaking = false
            }
            fitScale = fit(viewport(bounds.size))
            scale = fitScale * factor
            fittedSize = bounds.size
            relayout()
            updateZoomLimits()
            if isHorizontal {
                scrollTo(page: current)
            } else {
                let inset = scroll.adjustedContentInset
                let maxX = max(-inset.left, scroll.contentSize.width + inset.right - scroll.bounds.width)
                let maxY = max(-inset.top, scroll.contentSize.height + inset.bottom - scroll.bounds.height)
                scroll.contentOffset = CGPoint(x: min(max(anchor.x * scale - inset.left, -inset.left), maxX),
                                               y: min(max(anchor.y * scale - inset.top, -inset.top), maxY))
                updateVisible()
            }
            delegate?.pageStackDidScroll(self)
        }
    }

    private func scaled(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX * scale, y: r.minY * scale, width: r.width * scale, height: r.height * scale)
    }

    private func relayout() {
        content.frame = CGRect(origin: .zero, size: CGSize(width: layout.size.width * scale,
                                                           height: layout.size.height * scale))
        scroll.contentSize = content.frame.size
        let all = pages
        for slot in live.values where slot.index >= 0 && slot.index < min(all.count, layout.count) {
            slot.frame = scaled(layout.rects[slot.index])
            slot.apply(scale: scale, page: all[slot.index])
        }
        updateInsets()
        updateVisible()
    }

    private func updateInsets() {
        let i = insets(zoom: scroll.zoomScale)
        if scroll.contentInset != i { scroll.contentInset = i }
    }

    /// The content insets at zoom scale `z` (content size = layout size times scale times z).
    private func insets(zoom z: CGFloat) -> UIEdgeInsets {
        let size = CGSize(width: layout.size.width * scale * z, height: layout.size.height * scale * z)
        if isHorizontal {
            // The first and last page can sit in the middle; the row is centred in the free height.
            let first = (layout.rects.first?.width ?? 0) * scale * z
            let last = (layout.rects.last?.width ?? 0) * scale * z
            let free = scroll.bounds.height - topInset - bottomInset - size.height
            let y = max(0, free / 2)
            return UIEdgeInsets(top: topInset + y, left: max(0, (scroll.bounds.width - first) / 2),
                                bottom: bottomInset + y, right: max(0, (scroll.bounds.width - last) / 2))
        }
        let x = max(0, (scroll.bounds.width - size.width) / 2)
        return UIEdgeInsets(top: topInset, left: x, bottom: bottomInset + pullRoom, right: x)
    }

    /// A pinch may go below the fit, to about 0.72 of it, with the page under the fingers, and animates back to
    /// the fit after the lift. The old logic stops at the fit.
    static let belowFitFactor: CGFloat = 0.72

    private func updateZoomLimits() {
        #if DEBUG
        let floor: CGFloat = Self.zoomAnchorOld ? 1 : Self.belowFitFactor
        #else
        let floor = Self.belowFitFactor
        #endif
        scroll.minimumZoomScale = fitScale * floor / scale
        scroll.maximumZoomScale = fitScale * maxZoomFactor / scale
    }

    // MARK: Live slots

    /// The visible band in page points (unscaled).
    private var visibleBand: (top: CGFloat, bottom: CGFloat) {
        let r = scroll.convert(scroll.bounds, to: content)
        return isHorizontal ? (r.minX / scale, r.maxX / scale) : (r.minY / scale, r.maxY / scale)
    }

    var currentIndex: Int {
        let band = visibleBand
        return layout.pageIndex(atY: (band.top + band.bottom) / 2)
    }

    /// The page the first fit lands on (the editor's start page), instead of the first paper page.
    var firstPage: Int?
    /// The first fit is placing its page: no slots until it is there.
    private var isPlacingFirstPage = false

    /// `-NibBakeVisibleOld YES` (every build): the slots are updated inside the bake's relayout too (the old way),
    /// for paired runs.
    static let bakeVisibleOld = UserDefaults.standard.bool(forKey: "NibBakeVisibleOld")

    // MARK: Long PDF fast scroll

    /// Scroll speed (points per second, smoothed) from the content offset's moves, and where it was last sampled.
    private var scrollSpeed: CGFloat = 0
    private var lastSpeedSample: (y: CGFloat, t: CFTimeInterval)?
    private var scrollForward = true
    /// The last scheduled still-finger check (`trackSpeed`).
    private var speedCheck = 0
    /// Preview keys by page (`focusPreviews`), with the paper, size and rotation they were made for.
    private var previewKeys: [PageID: (paper: Paper, size: Size, rotation: Int, root: URL?, key: PagePreview.Key?)] = [:]
    /// Faster than this many visible heights per second counts as fast (`PaperView.scrollIsFast`): pages passing by then
    /// show their previews and draw nothing sharp. A scanned page takes 300 ms to over a second to draw.
    static let fastHeightsPerSecond: CGFloat = 1.0
    /// The page the previews were last ordered around (`PagePreview.focus`), and for how many pages.
    private var previewFocus: (index: Int, count: Int)?

    private lazy var blankWatch: ScrollBlankWatch = {
        let w = ScrollBlankWatch { [weak self] in
        guard let self else { return ([], [], 0) }
        var visible: [Int] = [], bare = Set<Int>()
        let viewport = self.scroll.bounds
        for slot in self.live.values where !slot.isHidden && slot.window != nil {
            let r = slot.convert(slot.bounds, to: self.scroll).intersection(viewport)
            guard !r.isNull, r.height >= 1, r.width >= 1 else { continue }
            visible.append(slot.index)
            if slot.paper.isBareForScroll { bare.insert(slot.index) }
        }
        return (visible, bare, self.pages.count)
        }
        w.reason = { [weak self] i in self?.live.values.first { $0.index == i }?.paper.bareReason ?? "-" }
        return w
    }()

    private func trackSpeed(_ offset: CGPoint) {
        let now = CACurrentMediaTime()
        defer { lastSpeedSample = (offset.y, now) }
        guard let last = lastSpeedSample, now - last.t > 0.001, now - last.t < 0.25 else { return }
        let v = (offset.y - last.y) / CGFloat(now - last.t)
        if abs(v) > 1 { scrollForward = v > 0 }
        scrollSpeed = scrollSpeed * 0.6 + abs(v) * 0.4
        let fast = !PagePreview.isOff && !scroll.isZooming && scrollSpeed > Self.fastHeightsPerSecond * max(scroll.bounds.height, 1)
        if fast != PaperView.scrollIsFast { setFastScroll(fast) }
        // A finger held still after a fast drag sends no more scroll callbacks: no move for 120 ms ends the fast mode.
        if fast {
            speedCheck += 1
            let check = speedCheck
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                guard let self, self.speedCheck == check, PaperView.scrollIsFast else { return }
                self.scrollSpeed = 0
                self.lastSpeedSample = nil
                self.setFastScroll(false)
            }
        }
    }

    private func setFastScroll(_ fast: Bool) {
        PaperView.scrollIsFast = fast
        if !fast { for slot in live.values { slot.paper.resumeDeferred() } }
    }

    /// The scroll rested: deferred pages draw, the blank watch reports.
    private func scrollRested() {
        #if DEBUG
        ScrollWork.moving = false
        #endif
        scrollSpeed = 0
        lastSpeedSample = nil
        if PaperView.scrollIsFast { setFastScroll(false) }
        blankWatch.end()
    }

    private func focusPreviews() {
        guard !PagePreview.isOff else { return }
        let all = pages
        let c = currentIndex
        guard !all.isEmpty, previewFocus?.index != c || previewFocus?.count != all.count else { return }
        previewFocus = (c, all.count)
        var keys: [PagePreview.Key] = []
        let root = assetRoot
        for i in PreviewOrder.order(current: c, count: all.count, forward: scrollForward, behind: 6) {
            let p = all[i]
            let k: PagePreview.Key?
            if let e = previewKeys[p.id], e.size == p.size, e.rotation == p.rotation, e.root == root, e.paper == p.paper {
                k = e.key
            } else {
                k = PagePreview.key(paper: p.paper, size: p.size, rotation: p.rotation, assetRoot: root)
                previewKeys[p.id] = (p.paper, p.size, p.rotation, root, k)
            }
            if let k { keys.append(k) }
        }
        PagePreview.focus(keys)
    }

    func updateVisible() {
        guard fittedSize != .zero, !isPlacingFirstPage else { return }
        // Not inside a bake (`bake`): between `zoomScale = 1` and the restored content offset the visible band is neither
        // the old nor the new one. On the device (one white frame on a PDF page at the bake that ends an animated
        // zoom): a page's fresh tiles were checked against an empty visible part there, counted as covering it, and its old
        // paper (the old tiles' snapshot, the picture) went with nothing drawn yet (field `paperTiles`: 0 tiles, covered in
        // 3 ms). The bake updates the slots itself once the offset is back. (The frame ledger still marks this turn a bake.)
        if isBaking, !Self.bakeVisibleOld {
            if InkFrameLedger.isEnabled { noteLedgerCameras() }
            return
        }
        let all = pages
        guard all.count == layout.count else { return }
        let band = visibleBand
        let plan = SlotPlanning.reconcile(live: live.keys, pages: all.map(\.id),
                                          visible: layout.visibleRange(top: band.top, bottom: band.bottom))
        for id in plan.recycle where !isSnapping {
            guard let slot = live[id] else { continue }
            // A slot whose pen is down keeps its page until the lift, so the stroke under
            // the pen is committed to the model (recycling it dropped the stroke); the lift recycles it.
            if slot.isEnginePenDown { recycleAfterLift = true; continue }
            recycle(id, slot)
        }
        for (id, i) in plan.keep where live[id]?.index != i {
            guard let slot = live[id] else { continue }
            setIndex(i, of: slot)
            slot.frame = scaled(layout.rects[i])
            slot.apply(scale: scale, page: all[i])
        }
        for i in plan.attach { attach(i) }
        for slot in live.values { slot.updateViewport(visible: scroll.convert(scroll.bounds, to: slot), zoom: scroll.zoomScale) }
        if InkFrameLedger.isEnabled { noteLedgerCameras() }
        focusPreviews()
    }

    /// Field `zoom` event (`ZoomPerf`): the lowest `PaperView.pdfSharpness` of the visible PDF pages at the zoom now (1:
    /// as sharp as at rest; nil when no PDF page is visible), their paper tiles drawn and live pictures shown.
    func pdfZoomState() -> (sharpness: Double?, tiles: Int, live: Int) {
        var worst: Double?
        var tiles = 0, lives = 0
        let z = scroll.zoomScale
        for slot in live.values where !slot.isHidden && slot.window != nil {
            guard let r = slot.paper.pdfSharpness(zoom: z) else { continue }
            worst = min(worst ?? r, r)
            let f = slot.paper.fieldLive
            tiles += f.tiles
            if f.live { lives += 1 }
        }
        return (worst, tiles, lives)
    }

    /// Field `zoom` event (`ZoomPerf`): what the visible pages show now.
    func zoomReadiness() -> ZoomReadiness? {
        let all = pages
        let shown = live.values.filter { slot in
            guard !slot.isHidden, slot.window != nil else { return false }
            let r = slot.convert(slot.bounds, to: self).intersection(bounds)
            return !r.isNull && r.width > 1 && r.height > 1
        }
        guard !shown.isEmpty else { return nil }
        var kinds = Set<String>()
        var strokes = 0, ink = true, anyInk = false, paper = true
        for slot in shown {
            if all.indices.contains(slot.index) { kinds.insert(all[slot.index].paper.kind.rawValue) }
            strokes += slot.surface.strokeCount
            let i = slot.surface.fieldInkShown
            ink = ink && i
            anyInk = anyInk || i
            paper = paper && slot.paper.fieldTiles.covered
        }
        return ZoomReadiness(ink: ink, anyInk: anyInk, paper: paper, pages: shown.count, strokes: strokes,
                             paperKind: kinds.count == 1 ? kinds.first! : "mixed")
    }

    /// Field `paperGap` event (`PaperGapWatch`): each visible page's paper gap now, and the zoom's phase.
    func paperGapSamples() -> (phase: String, zoom: Double, pages: [(page: Int, kind: String, share: Double, covering: PaperGap.Layers)]) {
        let all = pages
        var out: [(page: Int, kind: String, share: Double, covering: PaperGap.Layers)] = []
        for slot in live.values where !slot.isHidden && slot.window != nil && all.indices.contains(slot.index) {
            let g = slot.paper.fieldGap
            out.append((slot.index, all[slot.index].paper.kind.rawValue, g.share, g.covering))
        }
        let phase = isPinchZoom || scroll.isZooming ? "pinch" : isSettling ? "settle" : isSnapping ? "snap" : "after"
        return (phase, Double(zoomFactor), out)
    }

    /// Frame ledger: each visible page's camera, with the gesture that moved it. One record
    /// per page per transaction, written just before the surfaces render (`InkSurfaceCommit.beforeFlush`), so
    /// the camera is the one that reaches the screen, not a step in the middle of a zoom or bake.
    /// The gesture is the strongest one of the turn (a bake's layout counts as the bake).
    private func noteLedgerCameras() {
        // A page landing (Add Page, Pull to Add Page) is navigation on the landing curve, whose first frame
        // can move 175 pt (on the iPad): an intended move (`jump`); rule C still judges its frames.
        let gesture: InkFrameLedger.Gesture = isJumping || landing.isRunning ? .jump : isBaking ? .bake
            : scroll.isZooming || [.began, .changed].contains(scroll.pinchGestureRecognizer?.state) ? .pinch
            : isSnapping ? .zoomAnimation
            : scroll.isDragging || scroll.isDecelerating || isAnimatingScroll ? .scroll : .layout
        if let g = turnGesture, Self.rank(g) >= Self.rank(gesture) {} else { turnGesture = gesture }
        if InkSurfaceView.cameraNow { writeLedgerCameras(); return }
        InkSurfaceCommit.beforeFlush(self) { [weak self] in self?.writeLedgerCameras() }
    }

    private var turnGesture: InkFrameLedger.Gesture?
    private static func rank(_ g: InkFrameLedger.Gesture) -> Int {
        switch g {
        case .jump: 6
        case .bake: 5
        case .pinch: 4
        case .zoomAnimation: 3
        case .scroll: 2
        case .layout: 1
        case .none: 0
        }
    }

    private func writeLedgerCameras() {
        let gesture = turnGesture ?? .layout
        turnGesture = nil
        if InkDefects.on(.camjump), gesture == .scroll || gesture == .pinch || gesture == .zoomAnimation {
            camjumpTurns += 1
            if camjumpTurns % 10 == 0 {
                // Injected D15: the page column jumps 300 pt in this transaction.
                let inset = scroll.adjustedContentInset
                let maxY = max(-inset.top, scroll.contentSize.height + inset.bottom - scroll.bounds.height)
                var o = scroll.contentOffset
                o.y = o.y + 300 <= maxY ? o.y + 300 : max(-inset.top, o.y - 300)
                isBaking = true
                scroll.contentOffset = o
                isBaking = false
                for slot in live.values { slot.updateViewport(visible: scroll.convert(scroll.bounds, to: slot), zoom: scroll.zoomScale) }
            }
        }
        #if NIB_INK
        if gesture != .layout { InkWindowSnapshots.shared?.pagesMoved(in: window) }
        #endif
        let pinch = scroll.pinchGestureRecognizer
        let pinching = gesture == .pinch && (pinch?.state == .began || pinch?.state == .changed)
        for slot in live.values where slot.ledgerVisible.isNull && slot.ledgerPage != 0 && !slot.ledgerGone {
            slot.ledgerGone = true
            InkFrameLedger.camera(.init(page: slot.ledgerPage, visible: .null, scale: 0), gesture: gesture)
        }
        #if DEBUG
        // The page view's own frame on screen per transaction while pinching or snapping.
        // Also scroll and layout turns, so a test sees how the view settles after the lift.
        if gesture != .jump, gesture != .none, Self.zoomLog.count < 600,
           let slot = live.values.min(by: { $0.index < $1.index }), let window {
            let f = slot.convert(slot.bounds, to: window)
            let p = pinch.map { $0.location(in: window) } ?? .zero
            Self.zoomLog.append(String(format: "%.4f %@ z%.4f x%.1f..%.1f y%.1f off%.1f in%.1f p%.1f,%.1f n%d",
                                       CACurrentMediaTime(), "\(gesture)", scroll.zoomScale, f.minX, f.maxX, f.minY,
                                       scroll.contentOffset.x, scroll.contentInset.left, p.x, p.y, pinch?.numberOfTouches ?? 0))
        }
        #endif
        for slot in live.values where !slot.ledgerVisible.isNull && slot.ledgerPage != 0 {
            var centre: CGPoint?
            var touches = 0
            if pinching, let pinch, slot.scale > 0 {
                let p = pinch.location(in: slot)
                centre = CGPoint(x: p.x / slot.scale, y: p.y / slot.scale)
                touches = pinch.numberOfTouches
            }
            InkFrameLedger.camera(.init(page: slot.ledgerPage, visible: slot.ledgerVisible, scale: slot.ledgerScreenScale),
                                  gesture: gesture, pinch: centre, touches: touches)
        }
    }
    private var camjumpTurns = 0
    #if DEBUG
    /// `probe paper?`: the current page's paper tiles (old tiles kept, fresh coverage).
    var debugPaper: String {
        let i = currentIndex
        return live.values.first { $0.index == i }?.paper.probeState ?? "no slot"
    }
    func debugRetile() {
        let i = currentIndex
        live.values.first { $0.index == i }?.paper.probeRetile()
    }
    func debugPaper(page i: Int) -> String { live.values.first { $0.index == i }?.paper.probeState ?? "no slot" }
    func debugRetile(page i: Int) { live.values.first { $0.index == i }?.paper.probeRetile() }
    static var zoomLog: [String] = []
    /// Old logic: the horizontal offset may leave its range during a pinch (the page wobbles sideways).
    static var zoomCentreOld = false
    /// Old logic: no pinch anchor and no settle after the lift (the zoom-step clamp keeps the page
    /// centred while it is narrower than the view).
    static var zoomAnchorOld = UserDefaults.standard.bool(forKey: "zoomAnchorOld")
    /// Old logic: no reset of recognisers left finished by a touch the system took.
    static var staleGestureResetOff = UserDefaults.standard.bool(forKey: "staleGestureResetOff")
    /// `-staleHitOnly YES` leaves only the reset after a touch on frozen pages (no check after
    /// the lift or a deceleration).
    static var staleHitOnly = UserDefaults.standard.bool(forKey: "staleHitOnly")
    #endif
    /// An intended move is running (page navigation, resize, opening): camera records say `jump`.
    private var isJumping = false

    private func setIndex(_ i: Int, of slot: PageSlotView) {
        guard slot.index != i else { return }
        slot.index = i
        slot.canvas.accessibilityIdentifier = "canvas.\(i)"
        // A notebook page's ink is one accessibility element, the page,
        // not one element per stroke; the ink is drawn by Nib, so PencilKit's stroke elements never listed it.
        slot.canvas.isAccessibilityElement = true
        slot.canvas.accessibilityLabel = "Page \(i + 1)"
    }

    private func attach(_ i: Int) {
        let all = pages
        guard i < all.count, i < layout.count, live[all[i].id] == nil else { return }
        let slot = pool.popLast() ?? PageSlotView.takeSpare() ?? PageSlotView()
        // Page column slots draw scroll coverage frames (InkSurfaceView, `coversScroll`).
        slot.surface.coversScroll = true
        setIndex(i, of: slot)
        slot.assetRoot = assetRoot
        slot.canvas.pencilOnly = !effectiveFingerDraws
        connectEngine(slot)
        slot.overlay.fingerInput = effectiveFingerDraws
        slot.overlay.mode = overlayMode
        slot.overlay.delegate = overlayDelegate
        slot.frame = scaled(layout.rects[i])
        content.addSubview(slot)
        live[all[i].id] = slot
        slot.apply(scale: scale, page: all[i])
        configure(slot, with: all[i])
        slot.updateViewport(visible: scroll.convert(scroll.bounds, to: slot), zoom: scroll.zoomScale)
        dataSource?.pageWillAppear(i)
    }

    private func recycle(_ id: PageID, _ slot: PageSlotView) {
        onSlotRecycle?(id)
        if InkFrameLedger.isEnabled, slot.ledgerPage != 0, !slot.ledgerGone {
            slot.ledgerGone = true
            InkFrameLedger.camera(.init(page: slot.ledgerPage, visible: .null, scale: 0), gesture: .layout)
        }
        slot.overlay.reset()
        slot.overlay.pageID = nil
        slot.objectsBelow.hiddenIDs = []
        slot.objectsAbove.hiddenIDs = []
        slot.show(ink: NibDrawing())
        slot.canvas.strokeTracker.cancel()
        slot.canvas.pageID = nil
        slot.index = -1
        slot.paper.slotRecycled()
        slot.removeFromSuperview()
        live[id] = nil
        if pool.count < 3 { pool.append(slot) }
    }

    /// Pushes the model's drawing and state into a live slot without going through the delegate.
    private func configure(_ slot: PageSlotView, with page: EditorPage) {
        // A page arriving in this slot (not a reload of the one it shows) may draw its pencil
        // strokes when their off-main stamps are ready; a reload (undo, lasso drop) draws them at once.
        let opening = slot.canvas.pageID != page.id
        slot.canvas.pageID = page.id
        slot.show(ink: page.ink ?? NibDrawing(), pageOpen: opening)
        applyInkGesture(slot, page)
        slot.overlay.pageID = page.id
        slot.showObjects(page, scale: scale)
        slot.setNote(page.note)
        slot.canvas.onHold = { [weak self] c in self?.onCanvasHold?(c) }
    }

    // MARK: Objects and selection

    func slot(for id: PageID) -> PageSlotView? { live[id] }

    /// Add Page: the paper picture of a page with `paper` next to page `index` (same size and scale, not turned) is
    /// drawn ahead, off the main thread.
    func warmPaperPicture(_ paper: Paper, nextTo index: Int) {
        let all = pages
        guard all.indices.contains(index), all[index].rotation == 0, let slot = live[all[index].id] else { return }
        slot.paper.warmPicture(of: paper)
    }

    /// A slot kept past its recycle because its pen was down (recycled at the lift).
    private var recycleAfterLift = false

    /// A page is drawing an engine stroke now (pen down).
    var isEngineDrawing: Bool { live.values.contains { $0.canvas.inkInput.builder != nil || $0.surface.isDrawing } }

    /// Shows `drawing` on a page's canvas without telling the model (a dragged selection lifts its
    /// strokes off the canvas). `reloadPage` puts the model's drawing back.
    func setCanvasPreview(_ drawing: NibDrawing, for id: PageID) {
        guard let slot = live[id] else { return }
        slot.show(ink: drawing)
    }

    /// The lasso's preview: the page's ink without the lifted strokes (`rest`, the model already in hand).
    func previewInk(_ rest: NibDrawing, without lifted: IndexSet, for id: PageID) {
        setCanvasPreview(rest, for: id)
    }

    /// The part of page `index` on screen, in page points (nil when it is not on screen).
    func visiblePageRect(_ index: Int) -> CGRect? {
        guard index >= 0, index < layout.count else { return nil }
        let r = scroll.convert(scroll.bounds, to: content)
        let page = layout.rects[index]
        let band = CGRect(x: r.minX / scale, y: r.minY / scale, width: r.width / scale, height: r.height / scale)
        let v = band.intersection(page)
        guard !v.isNull, !v.isEmpty else { return nil }
        return v.offsetBy(dx: -page.minX, dy: -page.minY)
    }

    /// The stack's baked scale (screen points per page point, before a live pinch).
    var bakedScale: CGFloat { scale }

    /// The model of page `index` changed (loaded, undone, read-only): refresh its slot if it is live.
    func reloadPage(_ index: Int) {
        let all = pages
        guard all.indices.contains(index), let slot = live[all[index].id] else { return }
        configure(slot, with: all[index])
    }

    /// Pushes every live page's model into its slot (read-only or blocked input changed).
    func reloadAllPages() {
        let all = pages
        for (id, slot) in live {
            guard all.indices.contains(slot.index), all[slot.index].id == id else { continue }
            configure(slot, with: all[slot.index])
        }
    }

    // MARK: Navigation

    /// `duration`: an animated landing's length. `ended`: the column is at rest on the page (at once for a jump, a
    /// horizontal scroll or no move; at the end of a landing, or when a touch takes over from it).
    func scrollTo(page index: Int, animated: Bool = false, duration: TimeInterval = NibMotion.pageLand,
                  ended: (() -> Void)? = nil) {
        guard index >= 0, index < layout.count else { ended?(); return }
        let target: CGPoint
        if isHorizontal {
            target = CGPoint(x: horizontalOffset(for: index), y: scroll.contentOffset.y)
        } else {
            let y = layout.rects[index].minY * scale - topInset
            let maxY = max(-topInset, scroll.contentSize.height - scroll.bounds.height + bottomInset)
            target = CGPoint(x: scroll.contentOffset.x, y: min(max(-topInset, y), maxY))
        }
        // Side by side too (it used UIKit's `setContentOffset(animated:)`: a fixed 0.3 s, and the pages
        // passed on the way stayed blank).
        if animated {
            // The landing curve, frame by frame (PageStackMotion.swift).
            scroll.setContentOffset(scroll.contentOffset, animated: false)  // stops a deceleration
            finishPullRelease()
            pullSpringing = false
            isAnimatingScroll = true
            landing.run(to: target, duration: duration, completion: { [weak self] in
                guard let self else { return }
                isAnimatingScroll = false
                endProgrammaticScroll()
                pullRoom = 0
                updateVisible()
                InkSurfaceView.rebalance()
                delegate?.pageStackDidScroll(self)
            }, ended: ended)
            return
        }
        landing.stop()
        isAnimatingScroll = false
        pullSpringing = false
        pullRoom = 0
        isJumping = true
        scroll.setContentOffset(target, animated: false)
        endProgrammaticScroll()
        updateVisible()
        isJumping = false
        ended?()
    }

    /// An animated scroll Nib started (a page landing, the debug `scroll` command) is moving the pages:
    /// the frame ledger records its camera moves as a scroll, not a layout change (otherwise D13
    /// counts the debug command's scroll as presents with no input).
    private(set) var isAnimatingScroll = false

    /// Scrolls the page column to content offset `y`, animated by UIKit (DEBUG `scroll` command).
    func animateScroll(toY y: CGFloat) {
        guard abs(y - scroll.contentOffset.y) >= 0.5 else { return }
        isAnimatingScroll = true
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: y), animated: true)
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        isAnimatingScroll = false
    }

    /// A jump or landing that cut a deceleration short never gets
    /// `scrollViewDidEndDecelerating`, which left background work (sidebar thumbnails) paused for up
    /// to the scheduler's 8 s stale-input limit.
    private func endProgrammaticScroll() {
        guard !scroll.isDragging else { return }
        lockedOffsetX = nil
        WorkScheduler.shared.scrolling(false)
        AppTips.setScrolling(false) // tips wait while the page moves (onboarding L3)
        // A jump that cut a fling short never gets `scrollViewDidEndDecelerating`: deferred pages draw now.
        scrollRested()
    }

    /// The x offset that centres page `index` (clamped to the content).
    private func horizontalOffset(for index: Int) -> CGFloat {
        let z = scale * scroll.zoomScale
        let x = layout.rects[index].midX * z - scroll.bounds.width / 2
        let lo = -scroll.contentInset.left
        let hi = max(lo, scroll.contentSize.width - scroll.bounds.width + scroll.contentInset.right)
        return min(max(lo, x), hi)
    }

    /// Scrolls to `index` only if no part of it is on screen (used by undo, so it does not jump).
    func reveal(page index: Int) {
        guard index >= 0, index < layout.count else { return }
        let r = scroll.convert(scroll.bounds, to: content)
        if !r.intersects(scaled(layout.rects[index])) { scrollTo(page: index) }
        updateVisible()
    }

    /// Zoom to `factor` times fit around the centre of the view, then bake.
    func zoom(factor: CGFloat) {
        zoom(factor: factor, around: nil, animated: false)
    }

    /// Zoom to `factor` times fit, centred on `point` (content coordinates) or the view's centre.
    /// Animated zooms run on Nib's snap path (`animateZoom`, frame by frame, interruptible) and bake at its end;
    /// they used to run on UIKit's `zoom(to:animated:)` (a stretched picture, no touch could take over).
    func zoom(factor: CGFloat, around point: CGPoint?, animated: Bool) {
        if animated, fittedSize != .zero {
            animateZoom(to: factor, keeping: point.map { content.convert($0, to: scroll) }, toWidth: false,
                        centring: point != nil)
            return
        }
        let z = fitScale * factor / scale
        let r = scroll.convert(scroll.bounds, to: content)
        let c = point ?? CGPoint(x: r.midX, y: r.midY)
        let w = scroll.bounds.width / z, h = scroll.bounds.height / z
        // An instant zoom (keyboard, debug pinch, opening zoomed) is an intended jump for the ledger (D15).
        if !animated { isJumping = true }
        defer { if !animated { isJumping = false } }
        scroll.zoom(to: CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h), animated: animated)
        if !animated { bakeWhenSafe(snaps: false) }
    }

    var zoomFactor: CGFloat { scale * scroll.zoomScale / fitScale }

    /// Tab switch: the zoom (times fit) and the view's top-left corner from page `index`'s top-left corner, in page
    /// points, so the tab can come back exactly here.
    func spot(page index: Int) -> (zoom: CGFloat, x: CGFloat, y: CGFloat)? {
        guard index >= 0, index < layout.count, scale > 0 else { return nil }
        let z = scale * scroll.zoomScale
        let r = layout.rects[index]
        return (zoomFactor, scroll.contentOffset.x / z - r.minX, scroll.contentOffset.y / z - r.minY)
    }

    /// Tab switch: zooms and scrolls to a `spot(page:)` at once, before the page is first shown. The zoom is baked
    /// (the pages are laid out at it), so the paper tiles and the ink draw at the new size instead of being scaled
    /// up and sharpened later.
    func restore(zoom: CGFloat, x: CGFloat, y: CGFloat, page index: Int) {
        guard index >= 0, index < layout.count, zoom.isFinite, x.isFinite, y.isFinite else { return }
        let factor = min(max(zoom, 1), maxZoomFactor)
        // Pages side by side, fitted: `scrollTo(page:)` already centred the page for this window's width; a corner
        // saved at another width (rotation, Split View) would land between two pages.
        if isHorizontal, factor < 1.03 { return }
        if abs(factor - zoomFactor) > 0.001 { self.zoom(factor: factor) }
        let z = scale * scroll.zoomScale
        let r = layout.rects[index]
        let inset = scroll.contentInset
        let size = scroll.bounds.size
        let loX = -inset.left, hiX = max(loX, scroll.contentSize.width - size.width + inset.right)
        let loY = -inset.top, hiY = max(loY, scroll.contentSize.height - size.height + inset.bottom)
        let target = CGPoint(x: min(max((r.minX + x) * z, loX), hiX), y: min(max((r.minY + y) * z, loY), hiY))
        isJumping = true
        scroll.setContentOffset(target, animated: false)
        isJumping = false
        updateVisible()
    }

    private func bake() {
        let z = scroll.zoomScale
        guard abs(z - 1) > 0.0001 else { return }
        let offset = scroll.contentOffset
        #if DEBUG
        Self.probeBakes += 1
        if touchCounter.down > 0 { Self.probeBakesWhileTouching += 1 }
        Self.probeLastBake = "pinch \(scroll.pinchGestureRecognizer?.state.rawValue ?? -1) pan \(scroll.panGestureRecognizer.state.rawValue) down \(touchCounter.down)"
        #endif
        isBaking = true
        scroll.zoomScale = 1
        scale *= z
        relayout()
        updateZoomLimits()
        scroll.contentOffset = offset
        isBaking = false
        updateVisible()
        ZoomPerf.baked(factor: zoomFactor, scale: scale)
        PaperGapWatch.baked(self)
        // The scroll callbacks were muted while baking: chrome that follows the pages (the tool
        // strip above the first page, selection bars) moves to the baked layout now.
        delegate?.pageStackDidScroll(self)
    }

    // MARK: UIScrollViewDelegate

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { content }

    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
        AppTips.setScrolling(true) // tips wait while the page zooms (onboarding L3)
        // A pinch during a fling: no fast scroll any more (deferred pages draw).
        if PaperView.scrollIsFast { scrollRested() }
        let state = scrollView.pinchGestureRecognizer?.state
        isPinchZoom = state == .began || state == .changed
        if isPinchZoom, zoomAnimator.isRunning {
            zoomAnimator.cancel()
            snapTargetFactor = nil
            isSnapping = false
            isSettling = false
        }
        // A zoom moves the offset on both axes around its centre: the drag is no longer held.
        lockedOffsetX = nil
        landing.stop()
        isAnimatingScroll = false
        pullSpringing = false
        pullRoom = 0
        pinchStartFactor = zoomFactor
        pinchSamples = []
        pinchPoint = nil
        // The anchor is taken here, before UIKit's first zoom step (its offset and scale agree now).
        heldOffset = nil
        lastPinchOffset = nil
        pinchAnchor = nil
        pinchAnchorTouches = 0
        if isPinchZoom, let pinch = scroll.pinchGestureRecognizer, Self.anchors(touches: pinch.numberOfTouches) {
            pinchAnchor = pinch.location(in: content)
            pinchAnchorTouches = pinch.numberOfTouches
        }
        // The drawable of the page under the pinch grows before the first zoom frame,
        // within the shared budget; the other pages keep theirs until the bake.
        if isPinchZoom { ZoomPerf.began(self, factor: zoomFactor) }
        PaperGapWatch.zoomBegan(self, factor: zoomFactor)
        InkSurfaceView.zooming = true
        focusSlot(at: scroll.pinchGestureRecognizer.map { $0.location(in: self) })?.surface.prepareForZoom()
        // The grown slot redraws now, before the first zoom step: its frame belongs to the pinch (otherwise D13
        // counts it as a present with no input on the iPad).
        if InkFrameLedger.isEnabled { noteLedgerCameras() }
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        guard !isBaking else { return }
        if let pinch = scrollView.pinchGestureRecognizer, pinch.state == .changed {
            let now = CACurrentMediaTime()
            pinchSamples.append((now, zoomFactor))
            ZoomPerf.stepped()
            pinchSamples.removeAll { now - $0.t > 0.25 }
            pinchPoint = pinch.location(in: scrollView)
        }
        updateInsets()
        // A pinch keeps the content under its centre (below); the range is restored after the lift.
        if holdsPinchAnchor {
            holdPinchAnchor()
            updateVisible()
            delegate?.pageStackDidScroll(self)
            return
        }
        // During a pinch UIScrollView lets the offset leave its range to keep the anchor,
        // and with the page narrower than the view the centring inset changes every zoom step: the page (paper and
        // ink) wobbled 5 to 30 pt sideways frame to frame (simulator zoom log) and stepped up to 38 pt when the zoom
        // reached its minimum (on the iPad). The horizontal offset stays inside its range at every zoom step: a page
        // edge stays at the view's edge, and a page narrower than the view stays centred, so the hand-over between the
        // two is continuous (forcing only the centre jumped 84 pt there).
        // Now only for zooms without fingers (programmatic zooms); a pinch holds its anchor instead.
        #if DEBUG
        let clamps = !Self.zoomCentreOld
        #else
        let clamps = true
        #endif
        // Not for the pinch's own last zoom callback after the lift (isPinchZoom lasts until it ends): the view
        // settles into the range after the lift instead.
        if clamps, !isHorizontal, !(isPinchZoom && !Self.zoomAnchorOldValue) {
            let inset = scroll.adjustedContentInset
            let lo = -inset.left
            let hi = max(lo, scroll.contentSize.width + inset.right - scroll.bounds.width)
            let x = min(max(scroll.contentOffset.x, lo), hi)
            if x != scroll.contentOffset.x { scroll.contentOffset.x = x }
        }
        updateVisible()
        // A pinch does not always move the content offset, so the strip and bars follow here too.
        delegate?.pageStackDidScroll(self)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        lastScrollTime = CACurrentMediaTime()
        guard !isBaking else { return }
        // A new drag or pinch lets go (`scrollViewWillBeginDragging`, `scrollViewWillBeginZooming`). The scroll
        // view may still report tracking or zooming in the turn of the lift, where the move into the range happens.
        if let h = heldOffset, !writingOffset,
           abs(scrollView.contentOffset.x - h.x) > 0.01 || abs(scrollView.contentOffset.y - h.y) > 0.01 {
            // Calls back here once with the held offset in place; the rest runs then.
            writeOffset(h)
            return
        }
        if let x = lockedOffsetX, scrollView.contentOffset.x != x {
            if scrollView.isZooming || isSnapping {
                lockedOffsetX = nil
            } else {
                // Calls back here once with x in place; the rest runs then.
                scrollView.contentOffset.x = x
                return
            }
        }
        // The pan that runs with a pinch (and UIKit's own range handling) must not move the content away from
        // the pinch's centre. The corrected offset calls back here; the rest runs then.
        if holdPinchAnchor() { return }
        ScrollPerf.scrolled(offset: scrollView.contentOffset)
        #if DEBUG
        ScrollWork.scrolled(scrollView.contentOffset, scale: window?.screen.scale ?? 2,
                            moving: scrollView.isDragging || scrollView.isDecelerating)
        #endif
        if scrollView.isDragging || scrollView.isDecelerating { trackSpeed(scrollView.contentOffset) }
        updateVisible()
        updatePullIndicator()
        delegate?.pageStackDidScroll(self)
        let current = currentIndex
        if current != reportedCurrent {
            reportedCurrent = current
            onCurrentPageChanged?(current)
        }
    }

    /// Live page canvases that could zoom their own ink (the zoom bug, research 4.3). Always 0 now.
    var selfPinchingCanvases: Int { live.values.filter { $0.canvas.canPinchItself }.count }

    /// Ids of the pages that have a live slot (on screen plus or minus one).
    var livePageIDs: Set<PageID> { Set(live.keys) }

    // MARK: Pull to Add Page

    /// How far the user has dragged past the end of the last page (0 when not past it).
    private var pullDistance: CGFloat {
        guard !isHorizontal else { return 0 }
        let end = scroll.contentSize.height + bottomInset - scroll.bounds.height
        return max(0, scroll.contentOffset.y - max(end, -topInset))
    }

    /// The ring sits just under the last page and moves with it, so it follows the finger and rides back
    /// with the page when a short pull springs back. It fills linearly with the pull and arms at the
    /// threshold (a light haptic); only a finger on the glass changes the armed state, so the spring back
    /// never flips it. Hidden in horizontal scrolling (no pull there) and once a release was taken.
    private func updatePullIndicator() {
        guard !pullFading else { return }
        let d = pullDistance
        guard canPullToAddPage(), !pullReleased, !isHorizontal, d > 0 else {
            if pullIndicator.alpha != 0, !pullReleased { pullIndicator.alpha = 0 }
            if !pullReleased { pullIndicator.isArmed = false }
            return
        }
        // Fades in over the first 50 pt while the ring comes up from the screen edge.
        pullIndicator.alpha = min(1, max(0, (d - 8) / 50))
        pullIndicator.progress = min(1, d / Self.pullToAddDistance)
        if scroll.isTracking {
            let speed = abs(scroll.panGestureRecognizer.velocity(in: scroll).y)
            let armed = d >= Self.pullToAddDistance && (pullIndicator.isArmed || speed < Self.pullArmMaxSpeed)
            if armed, !pullIndicator.isArmed { pullHaptic.impactOccurred() }
            pullIndicator.isArmed = armed
        }
        let size = PullToAddIndicator.size
        pullIndicator.frame = CGRect(x: scroll.contentOffset.x + (scroll.bounds.width - size.width) / 2,
                                     y: content.frame.maxY + PullToAddIndicator.gapBelowPage,
                                     width: size.width, height: size.height)
    }

    /// Released armed: the new page now lies under the ring; the ring fades while the column lands on it.
    private func finishPullRelease() {
        guard pullReleased else { return }
        pullReleased = false
        pullFading = true
        NibMotion.animate(NibMotion.sidebar) { [self] in
            pullIndicator.alpha = 0
        } completion: { [weak self] _ in
            guard let self, pullFading else { return }
            pullFading = false
            pullIndicator.isArmed = false
            pullIndicator.progress = 0
        }
    }

    // Background work waits while the page column moves.
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        ScrollPerf.panBegan(offset: scrollView.contentOffset, fingers: scrollView.panGestureRecognizer.numberOfTouches)
        #if DEBUG
        ScrollWork.moving = true
        #endif
        WorkScheduler.shared.scrolling(true)
        AppTips.setScrolling(true) // tips wait while the page moves (onboarding L3)
        lastSpeedSample = nil
        blankWatch.begin()
        heldOffset = nil
        // A finger takes over from the settle after a pinch, where the view is. Also from a double-tap,
        // pinch or zoom-to-object snap too (each snap frame wrote its offset over the drag until the snap ended).
        if isSettling || (isSnapping && zoomAnimator.isRunning) {
            zoomAnimator.cancel()
            snapTargetFactor = nil
            isSettling = false
            isSnapping = false
            // The settle's end was the bake; now the drag's or the deceleration's end bakes.
            if abs(scroll.zoomScale - 1) > 0.0001, !Self.settleDragBakeOld { bakePending = true }
            InkSurfaceView.zoomEnded()
        }
        // A touch takes over from a landing; a drag may pull past the end 1:1.
        landing.stop()
        isAnimatingScroll = false
        pullReleased = false
        pullSpringing = false
        if pullFading {
            pullFading = false
            pullIndicator.layer.removeAllAnimations()
            pullIndicator.alpha = 0
            pullIndicator.isArmed = false
        }
        pullRoom = !isHorizontal && canPullToAddPage() ? max(bounds.height, Self.pullToAddDistance + 200) : 0
        if pullRoom > 0 { pullHaptic.prepare() }
        // Scrolling Direction = Vertical. A drag that starts mostly vertical stays on the
        // vertical axis until it stops (no sideways drift on a page zoomed wider than the screen);
        // any other start pans freely, as UIKit does. Horizontal page switching is untouched.
        lockedOffsetX = nil
        dragStartPage = isHorizontal ? currentIndex : nil
        guard !isHorizontal, !scrollView.isZooming, !isSnapping else { return }
        let pan = scrollView.panGestureRecognizer
        let vertical = ScrollAxisLock.locksVertical(translation: pan.translation(in: scrollView),
                                                    velocity: pan.velocity(in: scrollView))
        lastScrollAxis = vertical ? "v" : "free"
        if vertical { lockedOffsetX = scrollView.contentOffset.x }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            ScrollPerf.rested()
            scrollRested()
            InkSurfaceView.rebalance()
            lockedOffsetX = nil
            WorkScheduler.shared.scrolling(false)
            AppTips.setScrolling(false) // tips wait while the page moves (onboarding L3)
            FieldPerf.scrollSettled()
            if !landing.isRunning, !pullReleased, !pullSpringing { pullRoom = 0 }
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        ScrollPerf.rested()
        scrollRested()
        runPending()
        settleIntoRange()
        checkStaleGestures()
        InkSurfaceView.rebalance()
        lockedOffsetX = nil
        WorkScheduler.shared.scrolling(false)
        AppTips.setScrolling(false) // tips wait while the page moves (onboarding L3)
        if !landing.isRunning, !pullReleased, !pullSpringing { pullRoom = 0 }
        FieldPerf.scrollSettled()
    }

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                   targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        ScrollPerf.lifted(velocity: velocity)
        if isHorizontal, zoomFactor < 1.05, layout.count > 0 {
            // One page per swipe at the fit zoom. Counted
            // from the page the drag started on, so a long fast swipe that already carried the next
            // page under the centre does not turn a second one.
            let offsets = (0..<layout.count).map(horizontalOffset(for:))
            let position = HorizontalPaging.position(of: scrollView.contentOffset.x, offsets: offsets)
            let start = dragStartPage ?? Int(position.rounded())
            let target = HorizontalPaging.target(start: start, position: position, velocity: velocity.x,
                                                 count: layout.count)
            dragStartPage = nil
            targetContentOffset.pointee.x = offsets[target]
            return
        }
        // A held vertical drag decelerates straight down or up.
        if let x = lockedOffsetX { targetContentOffset.pointee.x = x }
        guard pullRoom > 0 else { return }
        // The pull room is only for the fingers: nothing decelerates into it.
        let end = max(-topInset, scroll.contentSize.height + bottomInset - scroll.bounds.height)
        // What the ring showed when the finger lifted decides: armed adds, anything else springs back. A lift
        // still moving faster than a flick (velocity in pt/ms) is a flick that armed on its last sample.
        let flicked = velocity.y * 1000 > Self.pullFlickReleaseSpeed
        guard canPullToAddPage(), pullIndicator.isArmed, !flicked, pullDistance > 0 else {
            // Not pulled past the end, or flicked back down the notebook (faster than a pull): UIKit's
            // deceleration, clamped. A slow drag back is a cancelled pull and springs back.
            guard pullDistance > 0.5, velocity.y * 1000 > -Self.pullArmMaxSpeed else {
                targetContentOffset.pointee.y = min(targetContentOffset.pointee.y, end)
                return
            }
            // Short of the threshold: back to the end on the landing curve, the ring riding on the page
            // (UIKit jumped there in one frame when the pull room went at the lift).
            targetContentOffset.pointee = scrollView.contentOffset
            pullSpringing = true
            Task { @MainActor [weak self] in
                guard let self, pullSpringing else { return }
                springBackToEnd()
            }
            return
        }
        // Armed: hold here; the new page is added and the column lands on it (`scrollTo(animated:)`).
        targetContentOffset.pointee = scrollView.contentOffset
        pullReleased = true
        // After the gesture callback, so the landing does not fight the end of the drag.
        Task { @MainActor [weak self] in
            guard let self, pullReleased else { return }  // a new drag took over first
            onPullToAddPage?()
            if pullReleased {  // nothing was added (the notebook went read-only meanwhile): back to the end
                finishPullRelease()
                springBackToEnd()
            }
        }
    }

    /// Animates a pull back to the end of the notebook, then drops the pull room.
    private func springBackToEnd() {
        let end = max(-topInset, scroll.contentSize.height + bottomInset - scroll.bounds.height)
        pullSpringing = true
        isAnimatingScroll = true
        landing.run(to: CGPoint(x: scroll.contentOffset.x, y: end), duration: NibMotion.pageLand) { [weak self] in
            guard let self else { return }
            isAnimatingScroll = false
            pullSpringing = false
            endProgrammaticScroll()
            pullRoom = 0
            // The notebook may have got shorter meanwhile (Undo, a page deleted): no resting past the end.
            let now = max(-topInset, scroll.contentSize.height + bottomInset - scroll.bounds.height)
            if scroll.contentOffset.y > now { scroll.contentOffset.y = now }
            updatePullIndicator()
        }
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale: CGFloat) {
        AppTips.setScrolling(false)
        let wasPinch = isPinchZoom
        isPinchZoom = false
        // The pinch's zoom ended: its last finger lifted (the zoom does not bounce, `bouncesZoom`).
        if wasPinch { ZoomPerf.lifted() }
        // A snap that animates bakes in its own completion.
        guard !isSnapping else {
            ZoomPerf.held(isSettling ? "settle" : "snap")
            return
        }
        bakeWhenSafe(snaps: wasPinch)
    }

    // MARK: Bakes and resizes only with no fingers on the pages

    /// A bake or a resize held back while fingers were on the pages (a pinch paused or re-grabbed, a finger
    /// left on the glass after lifting the others from a pinch, a pan): it runs when the gestures end.
    private var bakePending = false
    private var bakePendingSnaps = false
    private var resizePending = false

    /// Fingers or a Pencil on the pages: the pinch or the pan running, or any touch still down.
    /// The recognisers alone are not enough; with finger drawing on the pan needs two touches, so
    /// lifting from three (or two) fingers to one ends both while a finger still rests on the glass.
    private var gesturesDown: Bool {
        let pinch = scroll.pinchGestureRecognizer?.state, pan = scroll.panGestureRecognizer.state
        let running = pinch == .began || pinch == .changed || pan == .began || pan == .changed
        #if DEBUG
        if Self.probeBakesIgnoreTouches { return running }
        #endif
        return running || touchCounter.down > 0
    }

    /// Every finger and Pencil touch on the pages, without recognising, delaying or cancelling any.
    private let touchCounter = PageTouchCounter()
    var touchesDown: Int { touchCounter.down }
    var touchesSeen: Int { touchCounter.seen }
    #if DEBUG
    var debugBakeState: String { "pending=\(bakePending ? 1 : 0);zs=\(String(format: "%.3f", scroll.zoomScale));" }
    #endif

    #if DEBUG
    /// Tests: page `index`'s top edge at `fraction` of the scroll view's height, no animation.
    func debugPlace(page index: Int, at fraction: CGFloat) -> CGFloat {
        guard !isHorizontal, index >= 0, index < layout.count else { return scroll.contentOffset.y }
        let ds = max(window?.screen.scale ?? 2, 1)
        let y = ((layout.rects[index].minY * scale - fraction * scroll.bounds.height) * ds).rounded() / ds
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: y), animated: false)
        return scroll.contentOffset.y
    }

    /// Tests: a scroll by whole points, no animation (a finger's scroll lands on pixels).
    func debugScroll(by dy: CGFloat) -> CGFloat {
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: scroll.contentOffset.y + dy), animated: false)
        return scroll.contentOffset.y
    }

    static var probeBakes = 0
    static var probeBakesWhileTouching = 0
    static var probeBakesIgnoreTouches = false
    static var probeLastBake = ""
    static func resetBakeProbe(old: Bool) { probeBakes = 0; probeBakesWhileTouching = 0; probeBakesIgnoreTouches = old }
    static var bakeProbeSummary: String { "bakes=\(probeBakes);touching=\(probeBakesWhileTouching);old=\(probeBakesIgnoreTouches ? 1 : 0);last=\(probeLastBake);" }
    #endif

    /// The slot a zoom is about: the one under `point` (the pinch's centre), else the one with the
    /// most of its page on screen.
    private func focusSlot(at point: CGPoint?) -> PageSlotView? {
        let slots = live.values.filter { !$0.isHidden && $0.window != nil }
        if let point, let s = slots.first(where: { $0.convert($0.bounds, to: self).contains(point) }) { return s }
        func area(_ s: PageSlotView) -> CGFloat {
            let r = s.convert(s.bounds, to: self).intersection(bounds)
            return r.isNull ? 0 : r.width * r.height
        }
        return slots.max { area($0) < area($1) }
    }

    /// Every bake goes through here: the pinch's end, a programmatic zoom, the end of a snap.
    private func bakeWhenSafe(snaps: Bool) {
        if gesturesDown {
            ZoomPerf.held("touch")
            bakePending = true
            bakePendingSnaps = bakePendingSnaps || snaps
            return
        }
        finishZoom(snaps: snaps)
    }

    private func finishZoom(snaps: Bool) {
        if settlesBeforeBake(snaps: snaps) { return }
        bake()
        delegate?.pageStackDidScroll(self)
        if snaps { snapToWidthIfNeeded() }
        settleIntoRange()
        if !isSnapping { InkSurfaceView.zoomEnded() }
    }

    /// A pinch may end with the view outside the scroll range (it held the page under the fingers). Baking there
    /// showed one frame with the page in the range (centred, at the top) before the snap moved it back (simulator
    /// ZoomAnchorUITests: 270 pt after a pinch in at the side, 167 pt after a pinch out below the fit);
    /// the bake sets the content size and UIKit moves the offset into the range at the next layout [inferred]. So
    /// the snap or the settle runs on the live zoom first, and its end bakes in the range.
    private func settlesBeforeBake(snaps: Bool) -> Bool {
        #if DEBUG
        if Self.zoomAnchorOld { return false }
        #endif
        guard abs(scroll.zoomScale - 1) > 0.0001, !isSnapping else { return false }
        let o = scroll.contentOffset, c = clampedOffset(o)
        guard hypot(c.x - o.x, c.y - o.y) > 0.5 else { return false }
        if snaps { snapToWidthIfNeeded() }
        if !isSnapping {
            settlePending = true
            settleIntoRange()
        }
        if isSnapping { return true }
        // The settle cannot start yet (the zoom is still ending, a drag or a deceleration runs): the bake waits for
        // the next pending run (the pinch's or the pan's end, the end of the deceleration).
        if scroll.isZooming || scroll.isDragging || scroll.isDecelerating {
            ZoomPerf.held(scroll.isZooming ? "zooming" : scroll.isDragging ? "drag" : "decel")
            bakePending = true
            return true
        }
        return false
    }

    /// Runs what was held back once no gesture is down (cleared only when it really ran).
    private func runPending() {
        guard bakePending || resizePending, !gesturesDown, !scroll.isZooming, !isSnapping else { return }
        if resizePending {
            resizePending = false
            setNeedsLayout()
            layoutIfNeeded()
        }
        if bakePending {
            let snaps = bakePendingSnaps
            bakePending = false
            bakePendingSnaps = false
            finishZoom(snaps: snaps)
        }
        settleIntoRange()
    }

    @objc private func pinchChanged(_ g: UIPinchGestureRecognizer) {
        if g.state == .began || g.state == .changed {
            // UIKit's own handler ran first (its target was added first): the anchor wins over its offset, and a new
            // anchor (touch count changed) is taken here, where UIKit's step is complete.
            holdPinchAnchor(capture: true)
            lastPinchOffset = scroll.contentOffset
            return
        }
        pinchAnchor = nil
        pinchAnchorTouches = 0
        guard g.state == .ended || g.state == .cancelled || g.state == .failed else { return }
        holdOffsetOutsideRange()
        settlePending = true
        runPending()
        settleIntoRange()
    }

    // MARK: The pinch's anchor

    /// A pinch should zoom where it is made. The page under the fingers drifted away
    /// from them: with a page narrower than the window (a portrait page at fit in landscape, up to about 2.6x) the
    /// zoom-step clamp above kept the page centred while it grew, so a point at the side of the page slid out from
    /// under the fingers, and once the page was wider than the window the view sat at another spot (a screen
    /// recording). The pinch now keeps the page point under its centre there through the whole
    /// pinch, two-finger pan included, and centres the page after the lift.
    /// The page point under the centre when the pinch began (or its touch count last changed), in the zoom view's
    /// coordinates.
    private var pinchAnchor: CGPoint?
    private var pinchAnchorTouches = 0
    private var holdingAnchor = false
    /// A pinch ended: once nothing else moves the view (bake, snap, deceleration), it settles into the range.
    private var settlePending = false
    private var isSettling = false
    /// The zoom factor the running snap (`animateZoom`) is going to.
    private var snapTargetFactor: CGFloat?

    /// A pinch is down and holds its anchor (not the old logic).
    private var holdsPinchAnchor: Bool {
        #if DEBUG
        if Self.zoomAnchorOld { return false }
        #endif
        let state = scroll.pinchGestureRecognizer?.state
        return state == .began || state == .changed
    }

    /// Moves the offset so the anchor sits under the pinch's centre again. True when it moved the offset.
    /// `capture`: only from the pinch's own target, after UIKit's step is complete. Inside `scrollViewDidZoom` UIKit
    /// has set the new zoom but not yet its offset, so a point read there is wrong by up to the offset times the
    /// step (on the iPad, pinches that began zoomed in jumped 1160 pt on their first frame).
    @discardableResult
    private func holdPinchAnchor(capture: Bool = false) -> Bool {
        guard !holdingAnchor, !isBaking, holdsPinchAnchor, let pinch = scroll.pinchGestureRecognizer else { return false }
        let n = pinch.numberOfTouches
        // A finger lifting or landing moves the centre: the point under the new centre becomes the anchor (UIKit's
        // own pinch does the same), so the view does not jump by the centre's move.
        guard Self.anchors(touches: n), let anchor = pinchAnchor, pinchAnchorTouches == n else {
            if capture {
                pinchAnchorTouches = n
                pinchAnchor = Self.anchors(touches: n) ? pinch.location(in: content) : nil
            }
            return false
        }
        let here = pinch.location(in: self)
        let at = content.convert(anchor, to: self)
        let dx = at.x - here.x, dy = at.y - here.y
        guard abs(dx) > 0.01 || abs(dy) > 0.01 else { return false }
        holdingAnchor = true
        scroll.contentOffset = CGPoint(x: scroll.contentOffset.x + dx, y: scroll.contentOffset.y + dy)
        holdingAnchor = false
        return true
    }

    /// A pinch with this many touches holds its anchor: two fingers or more on the glass, and on the Mac none at all,
    /// which is a trackpad pinch: UIKit delivers it as a transform with no touches and puts its location at the
    /// pointer. In a Mac recording, with no anchor held there, the content under the pointer slid
    /// up to 19 pt per frame while the centring insets changed under UIKit's own zoom step. The pointer does not move
    /// during the pinch, so a scroll that arrives meanwhile is held to it too. On the iPad and the iPhone the pinch
    /// takes direct touches only (`init`); there no touches has no defined location and holds nothing.
    /// One touch (a finger lifted mid-pinch) has no centre to hold.
    static func anchors(touches n: Int) -> Bool {
        #if targetEnvironment(macCatalyst)
        #if DEBUG
        if trackpadAnchorOld { return n >= 2 }
        #endif
        return n >= 2 || n == 0
        #else
        return n >= 2
        #endif
    }

    #if DEBUG
    /// Test hook: `-trackpadAnchorOld YES` gives a trackpad pinch no anchor again (the old way), for paired runs.
    static let trackpadAnchorOld = UserDefaults.standard.bool(forKey: "trackpadAnchorOld")
    #endif

    private static var zoomAnchorOldValue: Bool {
        #if DEBUG
        return zoomAnchorOld
        #else
        return false
        #endif
    }

    /// From the pinch's lift until the settle or snap ends, the offset is Nib's: anything else that moves it is
    /// undone in `scrollViewDidScroll` before the frame is drawn. On the iPad, a pinch over two pages: the first
    /// frame after the lift showed the view at the settle's end (175 pt) and the next one back at the start (the
    /// frame reached the glass). A probe: UIKit's own pinch handling moves the offset into the range
    /// after `scrollViewDidEndZooming` (where the settle starts), with no Nib frame on the stack. So the settle and
    /// the snap hold their offset from their start, and the lift holds it too. A drag, a new pinch or the end of the
    /// settle or snap lets go.
    private var heldOffset: CGPoint?
    private var writingOffset = false

    /// The offset after the pinch's last step: UIKit's handler for the lift runs before Nib's and may already have
    /// moved it.
    private var lastPinchOffset: CGPoint?

    private func holdOffsetOutsideRange() {
        defer { lastPinchOffset = nil }
        #if DEBUG
        if Self.zoomAnchorOld { return }
        #endif
        let o = lastPinchOffset ?? scroll.contentOffset, c = clampedOffset(o)
        // In the range: nothing to hold here (a settle or snap that already runs keeps its own hold).
        guard hypot(c.x - o.x, c.y - o.y) > 0.5 else { return }
        heldOffset = o
        if scroll.contentOffset != o { writeOffset(o) }
    }

    /// Nib's own offset change (a settle or snap step, a held offset put back).
    private func writeOffset(_ o: CGPoint) {
        writingOffset = true
        scroll.contentOffset = o
        if heldOffset != nil { heldOffset = scroll.contentOffset }
        writingOffset = false
    }

    #if DEBUG
    /// Test hooks: a slower settle, so a drag lands inside it (`-zoomSettleSeconds 2`), and the old logic
    /// for a drag that cancels it (`-settleDragBakeOld YES`: no bake until the next zoom).
    static let settleSeconds: TimeInterval = {
        let v = UserDefaults.standard.double(forKey: "zoomSettleSeconds")
        return v > 0 ? v : NibMotion.zoom
    }()
    static let settleDragBakeOld = UserDefaults.standard.bool(forKey: "settleDragBakeOld")
    /// Test hook: a slower snap zoom (double tap, pinch snap, zoom to object), so a tap or drag lands inside it
    /// (`-zoomSnapSeconds 2`).
    static let snapSeconds: TimeInterval = {
        let v = UserDefaults.standard.double(forKey: "zoomSnapSeconds")
        return v > 0 ? v : NibMotion.zoom
    }()
    #else
    static let settleSeconds = NibMotion.zoom
    static let settleDragBakeOld = false
    static let snapSeconds = NibMotion.zoom
    #endif

    /// The offset nearest to `o` inside the scroll range of the current zoom.
    private func clampedOffset(_ o: CGPoint) -> CGPoint {
        let inset = scroll.adjustedContentInset
        let size = scroll.contentSize, b = scroll.bounds.size
        return CGPoint(x: min(max(o.x, -inset.left), max(-inset.left, size.width + inset.right - b.width)),
                       y: min(max(o.y, -inset.top), max(-inset.top, size.height + inset.bottom - b.height)))
    }

    /// After the lift the view may sit outside the scroll range (a page narrower than the window away from the
    /// centre, an edge pulled in). It moves back on Nib's zoom curve, frame by frame (every frame's camera goes
    /// through `scrollViewDidScroll`), instead of UIKit's jump to the range at the next layout or the bake.
    private func settleIntoRange() {
        guard settlePending, !isSnapping, !scroll.isZooming, !scroll.isDragging, !scroll.isDecelerating, !gesturesDown,
              !bakePending, fittedSize != .zero else { return }
        settlePending = false
        #if DEBUG
        if Self.zoomAnchorOld { return }
        #endif
        let from = scroll.contentOffset
        let to = clampedOffset(from)
        guard hypot(to.x - from.x, to.y - from.y) > 0.5 else {
            if from != to { scroll.contentOffset = to }
            return
        }
        isSnapping = true
        isSettling = true
        ZoomPerf.settleStarted()
        heldOffset = from
        if InkFrameLedger.isEnabled { noteLedgerCameras() }
        zoomAnimator.run(duration: Self.settleSeconds) { [self] p in
            let q = CGFloat(min(max(p, 0), 1))
            writeOffset(CGPoint(x: from.x + (to.x - from.x) * q, y: from.y + (to.y - from.y) * q))
        } completion: { [weak self] in
            guard let self else { return }
            heldOffset = nil
            isSnapping = false
            isSettling = false
            if !scroll.isZooming { bakeWhenSafe(snaps: false) } else { updateVisible() }
            delegate?.pageStackDidScroll(self)
        }
    }

    @objc private func panChanged(_ g: UIPanGestureRecognizer) {
        guard g.state == .ended || g.state == .cancelled || g.state == .failed else { return }
        runPending()
    }

    // MARK: Width snap

    /// Relative zoom change per second over the pinch's last 0.1 s (positive zooms in).
    private var pinchEndVelocity: CGFloat {
        #if DEBUG
        if let v = debugPinchVelocity { return v }
        #endif
        guard let last = pinchSamples.last else { return 0 }
        let first = pinchSamples.first { last.t - $0.t <= 0.1 } ?? last
        let dt = last.t - first.t
        guard dt > 0.01, first.z > 0 else { return 0 }
        return (last.z / first.z - 1) / CGFloat(dt)
    }

    /// The zoom factor at which the page is exactly as wide as the screen: the widest page when
    /// scrolling vertically, the current page side by side.
    var fitWidthFactor: CGFloat {
        guard layout.count > 0, fitScale > 0 else { return 1 }
        let w = isHorizontal ? layout.rects[min(max(currentIndex, 0), layout.count - 1)].width : layout.size.width
        return w > 0 ? bounds.width / (w * fitScale) : 1
    }

    #if DEBUG
    private var debugPinchVelocity: CGFloat?

    /// DEBUG (`debug.pinch`): a pinch that ends at `factor` times fit with `velocity`, without a
    /// gesture (XCUITest's synthetic pinch does not zoom the page). The snap after it is the real one.
    func debugPinch(to factor: CGFloat, velocity: CGFloat) {
        pinchStartFactor = zoomFactor
        pinchPoint = nil
        zoom(factor: factor)
        debugPinchVelocity = velocity
        snapToWidthIfNeeded()
        debugPinchVelocity = nil
    }
    #endif

    /// A pinch ending with the page about as wide as the screen settles at the screen
    /// width; a quick pinch out goes to the width, a quick pinch in back to the zoom before it.
    private func snapToWidthIfNeeded() {
        // A pinch that ended below the fit goes back to the fit, centred, on Nib's zoom path.
        if zoomFactor < 0.999 {
            lastPinchSummary = String(format: "%.2f>%.2f@%.1f>1.00", pinchStartFactor, zoomFactor, pinchEndVelocity)
            animateZoom(to: 1, keeping: pinchPoint, toWidth: false)
            return
        }
        let width = fitWidthFactor
        let target = ZoomSnap.target(factor: zoomFactor, start: pinchStartFactor, fitWidth: width,
                                     velocity: pinchEndVelocity, previous: factorBeforeWidthSnap,
                                     maxFactor: maxZoomFactor)
        lastPinchSummary = String(format: "%.2f>%.2f@%.1f>%@", pinchStartFactor, zoomFactor, pinchEndVelocity,
                                  target.map { String(format: "%.2f", $0) } ?? "-")
        guard let target else { return }
        if abs(target - width) < 0.001, !ZoomSnap.isNear(pinchStartFactor, fitWidth: width) {
            factorBeforeWidthSnap = pinchStartFactor
        }
        animateZoom(to: target, keeping: pinchPoint, toWidth: abs(target - width) < 0.001)
    }

    /// Zooms to `factor` (times fit) on UIKit's zoom path in `NibMotion.zoom`, keeping `point` (scroll
    /// view coordinates, the pinch's centre) where it is on screen, then bakes. At the width the page
    /// fills the screen edge to edge.
    /// With `centring` the point lands in the middle of the view instead of staying where it is (the
    /// double tap, as UIKit's `zoom(to:)` did).
    private func animateZoom(to factor: CGFloat, keeping point: CGPoint?, toWidth: Bool, centring: Bool = false) {
        // A snap that runs stops where it is and the new one starts from that frame. Before,
        // `FrameAnimator.run` finished it: the view jumped to its end and baked before the new snap began.
        let interrupted = zoomAnimator.isRunning
        if interrupted {
            zoomAnimator.cancel()
            isSettling = false
        }
        snapTargetFactor = factor
        PaperGapWatch.zoomBegan(self, factor: zoomFactor)
        let z = fitScale * factor / scale / scroll.zoomScale
        let offset = scroll.contentOffset
        let size = scroll.bounds.size
        let centre = CGPoint(x: size.width / 2, y: size.height / 2)
        let onScreen = point.map { CGPoint(x: $0.x - offset.x, y: $0.y - offset.y) } ?? centre
        let anchor = CGPoint(x: offset.x + onScreen.x, y: offset.y + onScreen.y)
        let target = centring ? centre : onScreen
        let page = layout.count > 0 ? layout.rects[min(max(currentIndex, 0), layout.count - 1)] : .zero
        isSnapping = true
        heldOffset = offset
        ZoomPerf.snapStarted()
        InkSurfaceView.zooming = true
        if !interrupted { focusSlot(at: nil)?.surface.prepareForZoom() }
        if InkFrameLedger.isEnabled { noteLedgerCameras() }
        // Frame by frame (a display link), so every frame's zoom goes through
        // `scrollViewDidZoom` and the engine's ink is drawn for that frame's camera. A UIView animation
        // reported only the final zoom, so the ink was a bitmap stretched by Core Animation.
        let z0 = scroll.zoomScale, z1 = scroll.zoomScale * z
        // The final offset, clamped with the final insets and content size, is computed once here;
        // every step's free path is corrected by a share of the difference, so the last step lands exactly on
        // it and the bake after it moves nothing (a field log showed the end of the snap jumping 321 pt).
        // A snap after a pinch may start outside the range (the pinch held the page under the fingers). The
        // allowed range starts at that offset and closes on each step's own range as the snap runs (`slack` 1 to 0),
        // so the first frame does not jump into the range.
        var below = CGPoint.zero, above = CGPoint.zero
        func clamp(_ o: CGPoint, zoom k: CGFloat, slack s: CGFloat = 0) -> CGPoint {
            let inset = insets(zoom: k)
            let w = layout.size.width * scale * k, h = layout.size.height * scale * k
            return CGPoint(x: min(max(o.x, -inset.left - below.x * s), max(-inset.left, w - size.width + inset.right) + above.x * s),
                           y: min(max(o.y, -inset.top - below.y * s), max(-inset.top, h - size.height + inset.bottom) + above.y * s))
        }
        let inRange = clamp(offset, zoom: z0)
        below = CGPoint(x: max(0, inRange.x - offset.x), y: max(0, inRange.y - offset.y))
        above = CGPoint(x: max(0, offset.x - inRange.x), y: max(0, offset.y - inRange.y))
        let free1 = CGPoint(x: anchor.x * (z1 / z0) - target.x, y: anchor.y * (z1 / z0) - target.y)
        var final = free1
        if toWidth, isHorizontal { final.x = page.minX * scale * z1 }
        // Side by side, the way back from below the fit lands centred on the current page (not between two).
        if isHorizontal, abs(factor - 1) < 0.001 { final.x = page.midX * scale * z1 - size.width / 2 }
        final = clamp(final, zoom: z1)
        zoomAnimator.run(duration: Self.snapSeconds) { [self] p in
            writingOffset = true
            defer {
                if heldOffset != nil { heldOffset = scroll.contentOffset }
                writingOffset = false
            }
            let k = p >= 1 ? z1 : z0 * pow(z1 / z0, CGFloat(p))
            scroll.setZoomScale(k, animated: false)
            updateInsets()
            let r = k / z0
            let at = CGPoint(x: onScreen.x + (target.x - onScreen.x) * CGFloat(p), y: onScreen.y + (target.y - onScreen.y) * CGFloat(p))
            let q = CGFloat(min(max(p, 0), 1))
            let o = p >= 1 ? final
                : clamp(CGPoint(x: anchor.x * r - at.x + (final.x - free1.x) * q, y: anchor.y * r - at.y + (final.y - free1.y) * q),
                        zoom: k, slack: 1 - q)
            scroll.contentOffset = o
        } completion: { [weak self] in
            guard let self else { return }
            heldOffset = nil
            isSnapping = false
            snapTargetFactor = nil
            // A new pinch that started during the snap bakes when it ends.
            if !scroll.isZooming { bakeWhenSafe(snaps: false) } else { updateVisible() }
            delegate?.pageStackDidScroll(self)
        }
    }
}

/// Counts every finger and Pencil touch on the pages so a held-back bake or resize waits
/// for the last lift. Never recognises, delays or cancels a touch; other recognisers neither prevent it nor are
/// prevented (the same shape as `HoverContactWatcher`). Not exclusive: a Pencil landing while a finger rests counts.
final class PageTouchCounter: UIGestureRecognizer, UIGestureRecognizerDelegate {
    var onAllUp: (() -> Void)?
    private(set) var down = 0

    init() {
        super.init(target: nil, action: nil)
        name = "nib.pages.touches"
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        requiresExclusiveTouchType = false
        allowedTouchTypes = [UITouch.TouchType.direct.rawValue as NSNumber, UITouch.TouchType.pencil.rawValue as NSNumber]
        delegate = self
    }

    /// Touches seen since launch (DEBUG probe: shows the counter receives them).
    private(set) var seen = 0
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if down == 0, let t = touches.first {
            ZoomPerf.firstTouchDown(at: t.timestamp)
            ScrollPerf.firstTouchDown(at: t.timestamp)
        }
        down += touches.count
        seen += touches.count
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if let t = touches.first { ScrollPerf.touchesMoved(at: t.timestamp) }
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { lift(touches.count) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { lift(touches.count) }

    private func lift(_ count: Int) {
        down -= count
        guard down <= 0 else { return }
        down = 0
        state = .failed
        ScrollPerf.allUp()
        onAllUp?()
    }

    override func reset() {
        super.reset()
        let was = down
        down = 0
        if was > 0 { onAllUp?() }
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}

/// `-inkGestureWake YES`: sees fingers land on the pages and never recognizes (other gestures and touches
/// are untouched): the ink surfaces redraw once so the display wakes before the gesture moves.
final class TouchWakeRecognizer: UIGestureRecognizer {
    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if touches.contains(where: { $0.type == .direct }) { InkSurfaceView.wakeForTouch() }
        state = .failed
    }
    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}

// MARK: Mac pointer gestures (MacPointerEvents)

extension PageStackView: PointerZoomTarget {
    var pointerView: UIView { scroll }

    /// Command-scroll or Option-scroll: on the snap zoom path (frame by frame, baked at its end), keeping the point
    /// under the pointer; each event takes over from the frame on screen, as a second double tap does.
    func pointerZoom(by factor: CGFloat, at point: CGPoint) {
        guard fittedSize != .zero, fitScale > 0 else { return }
        let from = zoomAnimator.isRunning && isSnapping && !isSettling ? (snapTargetFactor ?? zoomFactor) : zoomFactor
        let low = scale * scroll.minimumZoomScale / fitScale, high = scale * scroll.maximumZoomScale / fitScale
        let to = min(max(from * factor, low), high)
        guard abs(to - from) > from * 0.0005 else { return }
        animateZoom(to: to, keeping: point, toWidth: false)
    }

    func smartZoom(at point: CGPoint) { quickZoom(at: point) }

    /// Pages side by side at the fit zoom: a wheel notch turns one page (a wheel has no horizontal axis, and
    /// Shift-wheel's few points fell back to the same page). Zoomed in, the wheel scrolls the page as before.
    func wheelNotch(delta: CGFloat, at time: TimeInterval) -> Bool {
        guard isHorizontal, layout.count > 0, zoomFactor < 1.05 else { return false }
        let step = wheelPager.step(delta: delta, at: time)
        let index = min(max(currentIndex + step, 0), layout.count - 1)
        if step != 0, index != currentIndex { scrollTo(page: index, animated: true) }
        return true
    }
}
