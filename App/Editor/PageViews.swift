import os
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Synchronization
import NibFormat
import NibStore
import NibRender
import NibEditing
import NibShapes
import NibStroke
import NibInk
import NibPerf
import NibInkFile

/// Reports the touches of a one-touch gesture on its view (with coalesced touches while moving, so a fast
/// Pencil gives every sample) without ever recognising: drawing and scrolling work as if it were not there.
/// A second touch cancels, so a two-finger scroll is never taken for a stroke. A finger while the Pencil draws (a
/// resting hand) is ignored instead, as PencilKit and Nib Ink do (`InkInputRecognizer`).
final class TouchObserver: UIGestureRecognizer, UIGestureRecognizerDelegate {
    var onTouches: ((UITouch.Phase, [UITouch]) -> Void)?
    /// True when fingers do not draw. A canvas says so itself (Pencil Only); an observer on
    /// another view (the tape eraser's, on the page stack) asks here.
    var fingersIgnored: () -> Bool = { false }
    #if DEBUG
    /// UI tests (XCTest has no Pencil touches): `-NibTestTrackedIsPencil` counts the touch being followed as the
    /// Pencil's, so a second finger plays a resting hand. `-touchHandCancels YES` runs the old rule (any second touch
    /// ends the gesture; a hand is kept off a canvas) in the same binary.
    private static let trackedIsPencil = ProcessInfo.processInfo.arguments.contains("-NibTestTrackedIsPencil")
    private static let handCancels = UserDefaults.standard.bool(forKey: "touchHandCancels")
    #endif
    #if DEBUG || NIB_INK
    /// The touch and its event, for the field recorder (NIB_INK builds).
    var onEvent: ((UITouch.Phase, UITouch, UIEvent?) -> Void)?
    var onEstimatedUpdates: ((Set<UITouch>) -> Void)?
    #endif
    private weak var tracked: UITouch?

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        // A finger on a Pencil Only canvas is not a touch here, as on the canvas: it never erases engine
        // strokes or takes the place of the Pencil. It is handed back to UIKit, so the
        // observer never owns it and a resting hand cannot fail it for the strokes that follow.
        // Erased tape could come back: the tape eraser's observer is on the page stack, not a
        // canvas, so it kept a resting hand. A hand landing during an eraser movement ended the movement as
        // cancelled: the strips it had hidden showed again and were never erased, while Nib Ink, which ignores
        // that hand, erased the ink. A hand down first took the gesture, so the Pencil erased no tape at all.
        let (pencilOnly, pencilDraws) = fingerRule()
        var kept = Set<UITouch>()
        for touch in touches {
            if (pencilOnly || pencilDraws) && touch.type == .direct {
                ignore(touch, for: event)
            } else {
                kept.insert(touch)
            }
        }
        if kept.isEmpty { return }
        let touches = kept
        guard tracked == nil, touches.count == 1, let t = touches.first else {
            if tracked != nil { onTouches?(.cancelled, []) }
            tracked = nil
            state = .failed
            return
        }
        tracked = t
        onTouches?(.began, [t])
        #if DEBUG || NIB_INK
        onEvent?(.began, t, event)
        #endif
    }

    /// Whether fingers are not touches here at all (Pencil Only), and whether the touch being followed is the Pencil's
    /// (a finger then is a resting hand).
    private func fingerRule() -> (pencilOnly: Bool, pencilDraws: Bool) {
        let canvasPencilOnly = (view as? FingerPolicyView)?.pencilOnly ?? false
        #if DEBUG
        if Self.handCancels { return (canvasPencilOnly, false) }
        if tracked != nil, Self.trackedIsPencil { return (canvasPencilOnly || fingersIgnored(), true) }
        #endif
        return (canvasPencilOnly || fingersIgnored(), tracked?.type == .pencil)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = tracked, touches.contains(t) else { return }
        onTouches?(.moved, event.coalescedTouches(for: t) ?? [t])
        #if DEBUG || NIB_INK
        onEvent?(.moved, t, event)
        #endif
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = tracked, touches.contains(t) else { return }
        onTouches?(.ended, event.coalescedTouches(for: t) ?? [t])
        #if DEBUG || NIB_INK
        onEvent?(.ended, t, event)
        #endif
        tracked = nil
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        // Only the tracked touch's own cancel ends the gesture (an ignored palm's cancel does not).
        guard let t = tracked, touches.contains(t) else { return }
        onTouches?(.cancelled, [])
        #if DEBUG || NIB_INK
        onEvent?(.cancelled, t, event)
        #else
        _ = t
        #endif
        tracked = nil
        state = .failed
    }

    override func reset() {
        super.reset()
        tracked = nil
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }

    #if DEBUG || NIB_INK
    override func touchesEstimatedPropertiesUpdated(_ touches: Set<UITouch>) {
        onEstimatedUpdates?(touches)
    }
    #endif
}

/// A view whose touches become page points: its bounds coordinates divided by `zoomScale`, with `contentOffset` the
/// origin of the part it covers (a page canvas; a whiteboard's PencilKit canvas). The
/// hover shadow, the eraser circle and the recorders work in these coordinates.
@MainActor
protocol InkCanvasGeometry: UIView {
    var zoomScale: CGFloat { get }
    var contentOffset: CGPoint { get }
}

extension UIScrollView: InkCanvasGeometry {}

/// A canvas that hosts Nib's ink input and hover shadow (the page canvas; the whiteboard pane's PencilKit canvas).
@MainActor
protocol NibInputCanvas: InkCanvasGeometry {
    var inkInput: InkInputRecognizer { get }
    var hoverShadow: HoverShadow { get }
}

/// A view that says whether a finger is a touch on it at all (Pencil Only): `TouchObserver` asks its view.
@MainActor
protocol FingerPolicyView: UIView {
    var pencilOnly: Bool { get }
}

/// One page's input host (a plain view, no longer a `PKCanvasView`). Transparent, never
/// scrolls or zooms itself: the page stack positions it over the part of the page on screen. It draws nothing: the
/// page's ink is on the slot's Nib Ink surface. It hosts Nib's recognisers (ink input, touch observer, hover), the hold
/// timer of Draw and Hold, the hover shadow and the eraser circle.
///
/// Geometry, as the PencilKit canvas had it: `contentOffset` is the bounds origin (the part of the page it covers, in
/// slot points) and `zoomScale` the stack's baked scale (`pin(zoom:)`), so a touch's location divided by the zoom is
/// in page points.
final class PageCanvasView: UIView, NibInputCanvas, FingerPolicyView {
    var pageID: PageID?
    /// Touch locations (page points) and times of the stroke being drawn, for Draw and Hold, fed by the passive touch
    /// observer.
    var strokeTracker = StrokeTracker()
    /// Called once per stroke when the pen has rested `HoldDetector.defaultDuration` while still
    /// down (Draw and Hold snaps then, not only when the pen lifts).
    var onHold: ((PageCanvasView) -> Void)?
    /// The Apple Pencil entered (true) or left (false) the hover range over this canvas (the engine wakes the display
    /// before the touch).
    var onPencilHover: ((Bool) -> Void)?
    private var pencilNear = false
    private var holdTimer: Timer?
    private var holdAnchor: CGPoint?
    /// The hold radius is 8 points on screen whatever the zoom (6 page points was under 5 on
    /// screen at the iPad's fit zoom, so a trembling finger never counted as holding), in page points.
    var holdRadius: Double { 8 / Double(max(zoomScale, 0.01)) }
    /// Snaps made while the pen rested (test status).
    private(set) static var holdSnapCount = 0
    static func noteHoldSnap() { holdSnapCount += 1 }

    /// Screen points per page point: the stack's baked scale (`pin(zoom:)`). Only the page stack zooms; this view
    /// has no pinch of its own.
    private(set) var zoomScale: CGFloat = 1
    /// The origin of the part of the page this view covers, in slot points (its bounds origin).
    var contentOffset: CGPoint {
        get { bounds.origin }
        set { bounds.origin = newValue }
    }
    /// Only the Pencil is a touch here (Pencil Only); a finger scrolls (`PageStackView.applyInputPolicy`).
    var pencilOnly = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        clipsToBounds = true
        // VoiceOver: the page is one element (no element per stroke), and a person using it can write on it.
        isAccessibilityElement = true
        accessibilityLabel = "Page"
        accessibilityTraits = .allowsDirectInteraction
        touchObserver.onTouches = { [weak self] phase, touches in self?.track(phase, touches) }
        #if NIB_INK
        // The field recorder sees every touch on the page.
        if let f = InkFieldRecorder.shared {
            touchObserver.onEvent = { [weak self] p, t, e in
                guard let self else { return }
                f.touches(p, touch: t, event: e, canvas: self, page: self.ledgerPageKey, engine: self.inkInput.isEnabled)
            }
            touchObserver.onEstimatedUpdates = { [weak self] ts in
                guard let self else { return }
                f.updates(ts, canvas: self, page: self.ledgerPageKey, engine: self.inkInput.isEnabled)
            }
            hoverTarget.onFieldHover = { [weak self] g in
                guard let self else { return }
                f.hover(g, canvas: self, page: self.ledgerPageKey)
            }
        }
        #endif
        #if DEBUG
        if let r = InkRecorder.shared {
            // Pencil hover between strokes (recorded with an Apple Pencil Pro). Strokes record themselves
            // through the engine input.
            hoverTarget.onHover = { [weak self] g in
                guard let self else { return }
                r.hover(g, canvas: self)
            }
            let hover = UIHoverGestureRecognizer(target: hoverTarget, action: #selector(InkHoverTarget.hovered(_:)))
            hover.name = "nib.hover.recorder"
            hover.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
            addGestureRecognizer(hover)
        }
        #endif
        // Pencil hover near the page: the engine's display wakes before the touch (`InkSurfaceView.pencilHover`), and
        // the field recorder logs it.
        if InkRenderer.shared != nil {
            hoverTarget.onHoverForEngine = { [weak self] g in
                InkHover.note(g)
                guard let self else { return }
                hoverTarget.onFieldHover?(g)
                let near = g.state == .began || g.state == .changed
                if near != pencilNear {
                    pencilNear = near
                    PaperTrail.hover(near)
                    onPencilHover?(near)
                }
            }
            let near = UIHoverGestureRecognizer(target: hoverTarget, action: #selector(InkHoverTarget.hoveredForEngine(_:)))
            near.name = "nib.hover.near"
            near.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
            near.cancelsTouchesInView = false
            near.delaysTouchesEnded = false
            addGestureRecognizer(near)
        }
        addGestureRecognizer(touchObserver)
        _ = hoverShadow
    }

    /// Nib's own hover shadow for tools that draw through the engine.
    private(set) lazy var hoverShadow: HoverShadow = {
        let h = HoverShadow(canvas: self)
        h.takesEngineInk = { [weak self] in self?.inkInput.isEnabled ?? false }
        return h
    }()

    /// The part of the page on screen, in the page slot's coordinates (`PageSlotView.updateViewport`); `.null` when
    /// none of it is on screen.
    var onScreenInSlot: CGRect = .null

    /// Passive: sees every touch on the canvas, never recognises, never delays or cancels touches.
    private let touchObserver = TouchObserver()
    private let hoverTarget = InkHoverTarget()
    #if NIB_INK
    /// The frame ledger's key of the page this canvas shows.
    var ledgerPageKey: UInt64 { pageID.map { InkFrameLedger.pageKey($0.rawValue) } ?? 0 }
    #endif

    /// Nib's engine input: the only thing that takes the pen (on while the tool draws with Nib Ink on a writable page).
    private(set) lazy var inkInput: InkInputRecognizer = {
        let g = InkInputRecognizer()
        g.toPage = { [weak self] p in
            let z = (self?.zoomScale ?? 1) > 0 ? (self?.zoomScale ?? 1) : 1
            return CGPoint(x: p.x / z, y: p.y / z)
        }
        g.isEnabled = false
        addGestureRecognizer(g)
        return g
    }()

    /// Eraser touches in page points (the engine strokes' eraser follows them).
    var onEraserTouches: ((UITouch.Phase, [CGPoint]) -> Void)?

    private func track(_ phase: UITouch.Phase, _ touches: [UITouch]) {
        if InkTiming.isEnabled { InkTiming.shared.touch(phase, timestamp: touches.last?.timestamp ?? CACurrentMediaTime()) }
        if InkLatency.isEnabled { InkLatency.noteTouch(phase, timestamp: touches.last?.timestamp ?? CACurrentMediaTime()) }
        // Background work starts nothing new while a stroke is in progress.
        switch phase {
        case .began: WorkScheduler.shared.penDown(true); PaperTrail.touch(true); AppTips.penDown(touches.last)
        case .ended, .cancelled: WorkScheduler.shared.penDown(false); PaperTrail.touch(false); AppTips.penUp()
        default: break
        }
        // Bounds coordinates include the content offset; dividing by the zoom gives page points.
        let z = zoomScale > 0 ? zoomScale : 1
        let samples = touches.map { t in
            let p = t.location(in: self)
            return ShapeSample(x: p.x / z, y: p.y / z, t: t.timestamp)
        }
        // A finger erases only when fingers draw.
        if !(touches.last?.type == .direct && pencilOnly) {
            onEraserTouches?(phase, samples.map { CGPoint(x: $0.x, y: $0.y) })
        }
        guard let last = samples.last else { return }
        switch phase {
        case .began:
            // The canvas holds no strokes: the tracker counts the stroke in progress from none (`drawingChanged` at the
            // lift reports 1).
            strokeTracker.began(strokeCount: 0, at: last)
            restartHold(at: last.point)
        case .moved:
            samples.forEach { strokeTracker.moved(to: $0) }
            if let a = holdAnchor, hypot(last.x - a.x, last.y - a.y) > holdRadius { restartHold(at: last.point) }
        case .ended:
            stopHold()
            samples.dropLast().forEach { strokeTracker.moved(to: $0) }
            strokeTracker.ended(at: last)
        default:
            stopHold()
            strokeTracker.cancel()
        }
    }

    /// The pen moved on: the hold starts again from here (tremor within the hold radius does not count).
    private func restartHold(at p: CGPoint) {
        holdTimer?.invalidate()
        holdAnchor = p
        guard onHold != nil else { return }
        holdTimer = Timer.scheduledTimer(withTimeInterval: HoldDetector.defaultDuration + 0.02, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.strokeTracker.isTracking else { return }
                let s = self.strokeTracker.samples
                guard s.count >= 3, HoldDetector.isHolding(s, radius: self.holdRadius, now: CACurrentMediaTime()) else { return }
                self.onHold?(self)
            }
        }
    }

    private func stopHold() {
        holdTimer?.invalidate()
        holdTimer = nil
        holdAnchor = nil
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The stack's baked scale: touches divide by it to give page points.
    func pin(zoom scale: CGFloat) {
        guard scale > 0 else { return }
        zoomScale = scale
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        #if DEBUG
        if window != nil, HoverShadow.auditRequested {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self else { return }
                HoverShadow.audit(self)
            }
        }
        #endif
    }

    /// True when this canvas could zoom itself (the zoom bug, research 4.3). A plain view has no pinch: always false
    /// (test hooks count these).
    var canPinchItself: Bool { false }
}

/// Draws a page's paper in 512 px tiles (one row tall during the library slide, `Tiles.fitTilesToSlide`) on background
/// threads, at the stack's current scale.
/// PDF paper is drawn from the package's `assets/` as vector, so each bake re-renders it sharp.
/// State lives behind a Mutex because `draw(in:)` runs off the main thread.
nonisolated final class PaperTiledLayer: CATiledLayer, @unchecked Sendable {
    private struct Params: Sendable {
        var paper = Paper.blank
        var pageSize = Size.letter
        var scale: CGFloat = 1
        var assetRoot: URL?
        var rotation = 0
    }
    private let params = Mutex(Params())
    /// Every tile drawn, in layer points, with its draw
    /// time, reported on the main thread (`PaperView` keeps the old tiles up until these cover the view).
    /// Fresh-page wait: the third value is when the draw began (`CACurrentMediaTime`, off the main thread), so
    /// the field log tells a late tile request (Core Animation asked late) from a late landing (the main thread was busy).
    nonisolated(unsafe) var onTile: (@Sendable (CGRect, Double, CFTimeInterval) -> Void)?

    override class func fadeDuration() -> CFTimeInterval { 0 }

    func configure(paper: Paper, pageSize: Size, scale: CGFloat, assetRoot: URL?, rotation: Int) {
        params.withLock {
            $0 = Params(paper: paper, pageSize: pageSize, scale: scale, assetRoot: assetRoot, rotation: rotation)
        }
    }

    #if DEBUG
    /// `-NibSlowTiles <seconds>`: delays every tile, to see what a busy device shows before tiles land.
    /// `probe slow <seconds>` changes it at run time (the background-trip test slows only the fresh tiles).
    nonisolated(unsafe) static var slowTiles = UserDefaults.standard.double(forKey: "NibSlowTiles")
    /// `-NibPaperGeoLog YES`: logs each tile's context and each instant picture's geometry (pixel-identity checks).
    static let logGeometry = UserDefaults.standard.bool(forKey: "NibPaperGeoLog")
    #endif

    override func draw(in ctx: CGContext) {
        let p = params.withLock { $0 }
        guard p.scale > 0 else { return }
        let start = CACurrentMediaTime()
        let tile = ctx.boundingBoxOfClipPath
        #if DEBUG
        if Self.slowTiles > 0 { Thread.sleep(forTimeInterval: Self.slowTiles) }
        #endif
        #if DEBUG
        if Self.logGeometry {
            NSLog("[NibPaperGeo] tile clip %@ ctm %@ scale %.5f contentsScale %.2f bounds %@", NSCoder.string(for: tile),
                  NSCoder.string(for: ctx.ctm), p.scale, contentsScale, NSCoder.string(for: bounds))
        }
        #endif
        #if DEBUG
        let cpu0 = PaperWork.threadMs()
        #endif
        ctx.saveGState()
        ctx.scaleBy(x: p.scale, y: p.scale)
        PDFExporter.drawPaper(p.paper, size: p.pageSize, rotation: p.rotation, in: ctx, assetRoot: p.assetRoot)
        ctx.restoreGState()
        PagePerfLog.tileDrawn()
        #if DEBUG
        ScrollWork.tileDrawn()
        let cpuMs = PaperWork.threadMs() - cpu0
        let px = Int((tile.width * ctx.ctm.a.magnitude) * (tile.height * ctx.ctm.d.magnitude))
        PaperWork.add { $0.tiles += 1; $0.tilePixels += px; $0.tileMs += cpuMs }
        #endif
        onTile?(tile, (CACurrentMediaTime() - start) * 1000, start)
        #if DEBUG
        OpenTrace.add(String(format: "draw %lu %.4f %.4f %u %u %.0f,%.0f", UInt(bitPattern: ObjectIdentifier(self).hashValue), start, CACurrentMediaTime(),
                             pthread_mach_thread_np(pthread_self()), qos_class_self().rawValue, tile.minX, tile.minY))
        #endif
    }
}

/// The paper of one page: its colour on a plain view, with the ruling or PDF drawn in tiles on top.
///
/// Tiles draw on background threads and can land late on a busy device. Two rules keep that
/// invisible (otherwise bands of the editor background showed through the page):
/// - The colour sits on this view, not on the tiled layer: a tiled layer shows its background only
///   inside tiles it has drawn, so pending tiles used to show the canvas behind the page.
/// - A new scale or size gets a fresh tiled layer: the old tiles were drawn for the old geometry and
///   stayed up, misplaced past the page edge, until their replacements arrived.
/// - Zooming a PDF in and out was not smooth (every bake showed a
///   fresh empty layer and the PDF came back tile by tile): the old layer stays under the fresh one, scaled to the
///   new geometry (the same page, so in its place, only softer), until the fresh tiles cover the visible part.
///   A different page, paper, rotation or asset drops it as before.
final class PaperView: UIView {
    private final class Tiles: UIView {
        override class var layerClass: AnyClass { PaperTiledLayer.self }
        var tiled: PaperTiledLayer { layer as! PaperTiledLayer }
        /// The bounds its tiles are drawn for; tiles drawn so far (layer points); when it was made.
        let drawnSize: CGSize
        var drawn: [CGRect] = []
        let made = CACurrentMediaTime()
        var firstMs: Double?
        /// When the first tile's draw began, in ms since this view was made (off the main thread).
        var firstDrawMs: Double?
        var slowestMs = 0.0
        var logged = false
        /// Field log (fresh-page wait): the display state when made (`PaperTrail.state`), at the first tile's landing,
        /// and the trail of events from made to the first tile's draw.
        var madeState = ""
        var firstState = ""
        var firstTrail = ""
        /// PDF paper: the page's whole-page picture covers the view at the tiles' pixel scale, so
        /// these tiles stay hidden and draw nothing (`PaperView.skipTilesUnderPicture`).
        var pictureOnly = false
        #if DEBUG
        /// `PaperWork`: the paper became final (picture at full scale or tiles covering) and was counted.
        var sharpNoted = false
        #endif

        override init(frame: CGRect) {
            drawnSize = frame.size
            super.init(frame: frame)
            tiled.tileSize = CGSize(width: 512, height: 512)
            #if DEBUG
            OpenTrace.add(String(format: "made %lu %.4f %.1fx%.1f", UInt(bitPattern: ObjectIdentifier(layer).hashValue), made, frame.width, frame.height))
            #endif
            tiled.levelsOfDetail = 1
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if drawn.isEmpty { PaperTrail.note(window == nil ? "win-" : String(format: "win+%.0f", layer.contentsScale)) }
            fitTilesToSlide()
        }

        /// Tiles of one row while the open slide runs (PDF open time). Core Animation asks a tiled layer
        /// only for the tiles on screen, and the slide brings the editor up from the bottom edge, so a page made during
        /// the slide got its 512 px rows one by one as they came up: on the iPad its tiles covered the page 28 to 50 ms
        /// after the first one (layers made at rest: 0 to 5 ms), and that step grew with every merge that built the
        /// editor earlier in the slide. The page's paper picture (`PaperPicture`, the same pixels) already shows from
        /// the first frame, so nothing on screen waited; only the tiles' cover, the `paper` end mark, did.
        /// A layer made while the library slide runs (`LibrarySlide.isSliding`) gets tiles as tall as the page (at most
        /// `slideTileMax` px): when the page's top edge comes on screen its whole height is asked at once. The same
        /// area is drawn, in fewer, taller tiles. Layers made at rest (zoom bakes, scrolling, tab switches) keep 512 px
        /// tiles. `-NibSlideTilesOld YES` (every build): 512 px tiles always, as before.
        func fitTilesToSlide() {
            guard drawn.isEmpty, !Self.slideTilesOld, let w = window else { return }
            let px = bounds.height * (w.traitCollection.displayScale > 0 ? w.traitCollection.displayScale : layer.contentsScale)
            let tall = LibrarySlide.isSliding && px > 512
            let size = tall ? CGSize(width: 512, height: min(Self.slideTileMax, (px / 512).rounded(.up) * 512)) : CGSize(width: 512, height: 512)
            guard tiled.tileSize != size else { return }
            tiled.tileSize = size
            if tall { FieldPerf.add("slideTiles") }
        }

        /// The tallest tile of a layer made during the open slide, in pixels.
        static let slideTileMax: CGFloat = 4096
        static let slideTilesOld = UserDefaults.standard.bool(forKey: "NibSlideTilesOld")

        /// The drawn tiles cover `rect` (this view's points).
        func covers(_ rect: CGRect) -> Bool { coveredShare(rect) >= 0.999 }

        /// The share of `rect` (this view's points) the drawn tiles cover. The tiled layer draws only whole device pixels
        /// of fractional bounds, rounded down, and Core Animation stretches them over the bounds (`PaperPicture.pixelSize`):
        /// tiles of a view 1009.41 pt tall end at 1009, so `rect` is mapped onto that grid first (onto whole points,
        /// which can leave the share a little over 1 where the tiles end on a half point at 2x). Field log: compared
        /// unmapped, a page whose bottom edge showed in a band under about 400 pt (a neighbour after a zoom) could
        /// never be covered, and the 10 s backstop reported a `paperCover` timeout for paper that was on screen.
        func coveredShare(_ rect: CGRect) -> Double {
            guard !rect.isEmpty else { return 1 }
            let w = bounds.width, h = bounds.height
            var kx = w >= 1 ? w.rounded(.down) / w : 1, ky = h >= 1 ? h.rounded(.down) / h : 1
            #if DEBUG
            if Self.coverOld { kx = 1; ky = 1 }
            #endif
            let r = CGRect(x: rect.minX * kx, y: rect.minY * ky, width: rect.width * kx, height: rect.height * ky)
            guard !r.isEmpty else { return 1 }
            var area = 0.0
            for t in drawn { let i = t.intersection(r); if !i.isNull { area += Double(i.width * i.height) } }
            return area / Double(r.width * r.height)
        }

        #if DEBUG
        /// `-NibPaperCoverOld YES`: the older coverage (fractional bounds never covered), for paired runs.
        static let coverOld = UserDefaults.standard.bool(forKey: "NibPaperCoverOld")
        #endif
    }

    private var tiles: Tiles?
    /// A snapshot of the old tiles' part on screen, placed and scaled for the current bounds, shown under `tiles` until
    /// those cover the view. A snapshot, not the old tiled layer: scaled (directly or through a holder view), the tiled
    /// layer stopped showing its tiles (simulator: bare paper after the bake).
    private var backdrop: UIView?
    private var backdropBounds: CGSize = .zero
    private var backdropTimer: Timer?
    private var backdropMade: CFTimeInterval = 0
    /// Since when the backstop counts the wait for fresh tiles: when they were made, or the window's return to the
    /// foreground (no tile draws in the background, and a Timer cannot fire while the app is suspended).
    private var waitSince: CFTimeInterval = 0
    /// The longest the old paper waits for fresh tiles in the foreground.
    private static let backstopWait: TimeInterval = 10
    #if DEBUG
    /// `-NibPaperBackstopOld YES`: the older backstop (counts background time, fires there, no checks).
    static let backstopOld = UserDefaults.standard.bool(forKey: "NibPaperBackstopOld")
    #endif
    /// Long PDF fast scroll: the page's low-resolution preview (`PagePreview`), under everything.
    private var preview: UIView?
    private var previewKey: PagePreview.Key?
    /// A fast scroll attached this page (`scrollIsFast`): its tiles are hidden (Core Animation asks them for nothing) and
    /// its sharp picture is not drawn until the scroll slows (`resumeDeferred`); the preview shows meanwhile.
    private var deferred = false
    /// The page stack scrolls fast (`PageStackView`): file paper attached now waits with its tiles and sharp picture.
    static var scrollIsFast = false
    /// `-NibRecycleTilesOld YES` (every build): a recycled slot keeps its tiles for another page of the same size.
    static let recycleTilesOld = UserDefaults.standard.bool(forKey: "NibRecycleTilesOld")
    /// `-NibPreviewDropOld YES` (every build): the preview goes once the tiles cover the view, the older behaviour.
    static let dropsPreviewOnCover = UserDefaults.standard.bool(forKey: "NibPreviewDropOld")
    /// `-NibCoverOffscreenOld YES` (every build): a view with nothing on screen counts as covered (`checkCovered`).
    static let coverOffscreenOld = UserDefaults.standard.bool(forKey: "NibCoverOffscreenOld")
    /// `-NibPaperPictureStandsIn YES` (every build): file paper's whole-page picture stands in for its tiles
    /// (`skipTilesUnderPicture`). Off by default: the picture has no tile seams, so a resting page differs from the
    /// tiles in a few hundred pixels along two seam columns.
    nonisolated static let pictureStandsIn = UserDefaults.standard.bool(forKey: "NibPaperPictureStandsIn")
    /// The tiles were kept for another page and none has landed since (`isBareForScroll`; the old way only).
    private var staleTiles = false
    /// Instant paper (`PaperPicture`): the page's paper drawn at once, under fresh tiles until they cover the view.
    private var picture: UIView?
    private var pictureKey: PaperPicture.Key?
    /// When the picture was set, in ms since the tiles were made (0: in the same pass; -1: none).
    private var pictureMs = -1.0
    /// The screen scale last seen in a window, for a view configured before it joins one.
    private static var lastScreenScale: CGFloat = 2
    /// The visible part in this view's coordinates, from the page stack's last viewport update (before a bake changes
    /// the geometry, this is still the old one).
    var lastVisible: CGRect = .null
    /// The page stack's zoom on top of the baked scale at the last viewport update (1 at rest, above 1 while a pinch,
    /// snap or settle zooms in before the bake).
    private(set) var liveZoomScale: CGFloat = 1
    /// PDF text sharp during a pinch (`PDFLiveDetail`): a picture of the visible part drawn at the live zoom, over the
    /// stretched tiles; kept through the bake (rescaled) under the fresh tiles until they cover the view.
    private var live: UIView?
    /// Its pixels per point of this view, the bounds it is placed for, its bytes and token (newer pictures win).
    private var liveDensity: CGFloat = 0
    private var liveBounds: CGSize = .zero
    private var liveBytes = 0
    private var liveShownToken = 0
    /// The newest picture asked for and still drawing.
    private var liveAsked: (token: Int, density: CGFloat, region: CGRect, bounds: CGSize)?
    private var liveToken = 0
    /// Bumped when the page changes or the pictures are dropped: pictures asked for before never show.
    private var liveEpoch = 0
    /// The backdrop's pixels per point of this view (the old tiles' snapshot, stretched by each bake since).
    private var backdropDensity: CGFloat = 0
    /// The last geometry change's backdrop outcome: `snap WxH` (a fresh snapshot of that part), or why none was taken
    /// (`undrawn`, `novis`, `picture`, `older`, `nosnap`: the snapshot call gave nothing, `newpage`).
    private var backdropWhy = "-"
    private var current: (paper: Paper, size: Size, scale: CGFloat, assetRoot: URL?, rotation: Int)?
    #if DEBUG
    /// Old logic: a fresh empty tiled layer at every new scale (`probe paper old`).
    static var freshOnly = false
    /// Old measurement: the tiles must cover the window's part of the page, toolbar strip included, and only
    /// a landing tile checks it (`probe cover old`).
    static var coverWindowOnly = false
    /// `probe retile`: the next configure makes fresh tiles at the same geometry, as a bake does (old tiles kept).
    static var retileNext = false

    func probeRetile() {
        guard let c = current else { return }
        Self.retileNext = true
        configure(paper: c.paper, pageSize: c.size, scale: c.scale, assetRoot: c.assetRoot, rotation: c.rotation)
    }
    /// When the last fresh tiles covered the view, in ms since they were made (`probe paper?`).
    private var lastCover = "-"
    #endif

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func configure(paper: Paper, pageSize: Size, scale: CGFloat, assetRoot: URL?, rotation: Int) {
        #if DEBUG
        let forced = Self.retileNext
        Self.retileNext = false
        #else
        let forced = false
        #endif
        if !forced, let c = current, c.paper == paper, c.size == pageSize, c.scale == scale, c.assetRoot == assetRoot,
           c.rotation == rotation, tiles?.bounds.size == bounds.size {
            // A pooled slot deferred during a fast scroll, given its page back after the scroll rested.
            if deferred, !Self.scrollIsFast { resumeDeferred() }
            return
        }
        let geometryChanged = forced || (current.map { $0.size != pageSize || $0.scale != scale } ?? true)
        let samePage = current.map { $0.paper == paper && $0.size == pageSize && $0.assetRoot == assetRoot && $0.rotation == rotation } ?? false
        current = (paper, pageSize, scale, assetRoot, rotation)
        backgroundColor = UIColor(cgColor: PaperRenderer.cgColor(paper.rgba ?? PaperRenderer.defaultPaperColor))
        // Long PDF fast scroll: a recycled slot showing another page at the same size and scale (every page
        // of a PDF notebook) used to keep its tiles and only invalidate them: no instant picture, no preview, paper colour
        // until a scanned page's tiles drew (300 ms to seconds). Another page now gets fresh tiles like a new slot.
        // `-NibRecycleTilesOld YES`: the old way.
        let newPage = !samePage && !Self.recycleTilesOld
        if geometryChanged || newPage || tiles?.bounds.size != bounds.size {
            #if DEBUG
            let keeps = samePage && !Self.freshOnly
            #else
            let keeps = samePage
            #endif
            if keeps, let t = tiles {
                // A page whose picture stood in for its tiles (`skipTilesUnderPicture`): that picture is the old paper,
                // as a snapshot of covering tiles would be (the same pixels, and the whole page).
                let promoted = t.pictureOnly && t.logged && picture?.layer.contents != nil && backdrop == nil
                if promoted, let p = picture {
                    backdrop = p
                    backdropBounds = pictureKey?.points ?? t.drawnSize
                    backdropDensity = pictureKey?.pixelScale ?? t.layer.contentsScale
                    picture = nil
                    pictureKey = nil
                    pictureMs = -1
                }
                // The old tiles' part that was on screen. A fresh snapshot when they covered it (or there is nothing
                // older); otherwise the older snapshot stays (a half-drawn layer shows less).
                let r = lastVisible.intersection(t.bounds)
                // Tiles that drew nothing, or less than the instant picture shows, would leave a poorer snapshot over it:
                // the picture is drawn again at the new geometry instead.
                // Field `paperTiles` (`old tiles none (why)`): why no fresh snapshot was taken at this geometry change.
                backdropWhy = t.drawn.isEmpty ? "undrawn" : r.isNull || r.width <= 1 || r.height <= 1 ? "novis"
                    : picture != nil && !t.covers(r) ? "picture" : backdrop != nil && !t.covers(r) ? "older" : "nosnap"
                if promoted { backdropWhy = "pictureOnly" }
                if !t.drawn.isEmpty, picture == nil || t.covers(r), !r.isNull, r.width > 1, r.height > 1, backdrop == nil || t.covers(r),
                   let snap = t.resizableSnapshotView(from: r, afterScreenUpdates: false, withCapInsets: .zero) {
                    backdropWhy = String(format: "snap %.0fx%.0f", r.width, r.height)
                    backdrop?.removeFromSuperview()
                    snap.frame = r
                    snap.isUserInteractionEnabled = false
                    insertSubview(snap, belowSubview: t)
                    backdrop = snap
                    backdropBounds = t.drawnSize
                    backdropDensity = t.layer.contentsScale
                }
                if let b = backdrop {
                    let kx = bounds.width / max(backdropBounds.width, 1), ky = bounds.height / max(backdropBounds.height, 1)
                    b.frame = CGRect(x: b.frame.minX * kx, y: b.frame.minY * ky, width: b.frame.width * kx, height: b.frame.height * ky)
                    backdropBounds = bounds.size
                    backdropDensity /= max(kx, 0.0001)
                }
                // The live picture: same page, so in its place at the new geometry (as sharp as the zoom it was drawn
                // for); the fresh tiles go over it and it goes once they cover the view.
                if let v = live, liveBounds.width >= 1, liveBounds.height >= 1 {
                    let kx = bounds.width / liveBounds.width, ky = bounds.height / liveBounds.height
                    v.frame = CGRect(x: v.frame.minX * kx, y: v.frame.minY * ky, width: v.frame.width * kx, height: v.frame.height * ky)
                    liveBounds = bounds.size
                    liveDensity /= max(kx, 0.0001)
                }
            } else {
                backdropWhy = "newpage"
                backdrop?.removeFromSuperview()
                backdrop = nil
                dropLive()
            }
            tiles?.removeFromSuperview()
            let t = Tiles(frame: bounds)
            tiles = t
            staleTiles = false
            if let v = live { insertSubview(t, aboveSubview: v) } else if let b = backdrop { insertSubview(t, aboveSubview: b) } else { addSubview(t) }
            // Not for a zoom bake of the same page (its old tiles stay under the fresh ones).
            if !samePage { showPreview(paper: paper, pageSize: pageSize, rotation: rotation, assetRoot: assetRoot) }
            // Long PDF fast scroll: a page passing by during a fast scroll draws nothing sharp (a scanned page's drawing
            // takes hundreds of ms to seconds, and they piled up behind the scroll); its preview shows instead. Only when
            // the preview is there: a page without one draws as before.
            deferred = !samePage && Self.scrollIsFast && preview?.layer.contents != nil
            #if DEBUG
            if !samePage, PaperPicture.needsFile(paper) { let d = deferred; PaperWork.add { $0.pagesShown += 1; if d { $0.pagesDeferred += 1 } } }
            #endif
            if deferred {
                t.isHidden = true
                dropPicture()
            } else if backdrop == nil, !PaperPicture.isOff {
                showPicture(paper: paper, pageSize: pageSize, scale: scale, assetRoot: assetRoot, rotation: rotation, for: t)
                skipTilesUnderPicture(t)
            } else {
                dropPicture()
            }
            #if DEBUG
            if PaperPicture.isOnly { t.isHidden = true }
            #endif
            if InkFrameLedger.isEnabled { t.madeState = fieldState(t) }
            // Fresh-page wait, part B: if no tile drew within 250 ms, ask once more. A missed request then shows as
            // "nudge" right before the first tile in `paperWhy`; tiles that still come late were not a missed request.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self, weak t] in
                guard let self, let t, self.tiles === t, t.drawn.isEmpty, !t.isHidden else { return }
                PaperTrail.note(String(format: "nudge%.0fx%.0f", self.visibleRect(of: t).width, self.visibleRect(of: t).height))
                t.tiled.setNeedsDisplay()
            }
            t.tiled.onTile = { [weak self, weak t] rect, ms, began in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, let t, self.tiles === t else { return }
                        self.tileLanded(rect, ms: ms, began: began, in: t)
                    }
                }
            }
            // A backstop only: the old picture goes when the fresh tiles cover the view (or at the next geometry change).
            backdropMade = CACurrentMediaTime()
            waitSince = t.made
            armBackstop()
        } else if !samePage {
            // The old way (`recycleTilesOld`): the kept tiles redraw for another page; until one lands the page is bare.
            staleTiles = true
        }
        tiles?.tiled.configure(paper: paper, pageSize: pageSize, scale: scale, assetRoot: assetRoot, rotation: rotation)
        tiles?.tiled.setNeedsDisplay()
    }

    /// The part of `t` the tiled layer can draw now, in its layer points: the window, cut by every ancestor that clips
    /// (the page stack's scroll view ends at the toolbar), the page and the tiles' bounds, all in `t`'s coordinates.
    /// The window alone counted the strip under the toolbar, whose tiles only draw after the next scroll, so
    /// covers waited 2 to 5 s (p95 3.4 s) and one ran into the 10 s backstop.
    private func visibleRect(of t: Tiles) -> CGRect {
        guard let window else { return .zero }
        var r = t.convert(window.bounds, from: window)
        #if DEBUG
        let clips = !Self.coverWindowOnly
        #else
        let clips = true
        #endif
        if clips {
            var v: UIView? = superview
            while let a = v, a !== window {
                if a.clipsToBounds || a.layer.masksToBounds { r = r.intersection(t.convert(a.bounds, from: a)) }
                v = a.superview
            }
            r = r.intersection(t.convert(bounds, from: self))
        }
        r = r.intersection(t.bounds)
        return r.isNull ? .zero : r
    }

    private func tileLanded(_ rect: CGRect, ms: Double, began: CFTimeInterval, in t: Tiles) {
        #if DEBUG
        OpenTrace.add(String(format: "land %lu %.4f %.0f,%.0f", UInt(bitPattern: ObjectIdentifier(t.layer).hashValue), CACurrentMediaTime(), rect.minX, rect.minY))
        #endif
        t.drawn.append(rect)
        staleTiles = false
        let drawMs = (began - t.made) * 1000
        t.firstDrawMs = min(t.firstDrawMs ?? drawMs, drawMs)
        let sinceMade = (CACurrentMediaTime() - t.made) * 1000
        if t.firstMs == nil {
            t.firstMs = sinceMade
            if InkFrameLedger.isEnabled {
                t.firstState = fieldState(t)
                t.firstTrail = PaperTrail.between(t.made, began)
            }
        }
        t.slowestMs = max(t.slowestMs, ms)
        checkCovered(t)
    }

    /// The backstop for the old paper under fresh tiles (`backdrop`), counting only foreground time. Field log:
    /// a timer made before a trip to the background fired at the return and reported the time away (49 to 67 s
    /// `paperCover` waits) and took the old paper away before the fresh tiles, which the return draws, landed.
    private func armBackstop() {
        backdropTimer?.invalidate()
        backdropTimer = nil
        #if DEBUG
        if Self.backstopOld, backdrop != nil {
            backdropTimer = Timer.scheduledTimer(withTimeInterval: Self.backstopWait, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.backstopFired() }
            }
            return
        }
        #endif
        guard backdrop != nil, let t = tiles, !t.logged, !inBackground else { return }
        if !observesScene {
            observesScene = true
            NotificationCenter.default.addObserver(self, selector: #selector(sceneLeft(_:)),
                                                   name: UIScene.didEnterBackgroundNotification, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(sceneReturns(_:)),
                                                   name: UIScene.willEnterForegroundNotification, object: nil)
        }
        let left = max(0.5, Self.backstopWait - (CACurrentMediaTime() - waitSince))
        backdropTimer = Timer.scheduledTimer(withTimeInterval: left, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.backstopFired() }
        }
    }

    private var observesScene = false

    /// This view's window scene is in the background (no window: the app's state).
    private var inBackground: Bool {
        if let scene = window?.windowScene { return scene.activationState == .background }
        return UIApplication.shared.applicationState == .background
    }

    private func isMine(_ note: Notification) -> Bool {
        guard let scene = note.object as? UIScene, let mine = window?.windowScene else { return window == nil }
        return scene === mine
    }

    @objc private func sceneLeft(_ note: Notification) {
        guard isMine(note) else { return }
        backdropTimer?.invalidate()
        backdropTimer = nil
    }

    @objc private func sceneReturns(_ note: Notification) {
        guard isMine(note), backdrop != nil else { return }
        waitSince = CACurrentMediaTime()
        // The state is still `background` in willEnterForeground: arm on the next turn.
        DispatchQueue.main.async { [weak self] in self?.armBackstop() }
    }

    private func backstopFired() {
        backdropTimer = nil
        guard let t = tiles, !t.logged else { return dropBackdrop() }
        var old = false
        #if DEBUG
        old = Self.backstopOld
        #endif
        if !old {
            // The view can have moved, been hidden or left the window with no tile landing and no viewport update:
            // nothing waits for tiles then.
            checkCovered(t, offscreen: true)
            guard !t.logged else { return }
            if inBackground { return } // the return arms it again
            // Not drawn at all (out of the window, or under a hidden or transparent view): Core Animation asks for no
            // tile and nobody looks at this paper. The old paper stays; tiles landing once it shows take it away.
            guard isDisplayed(t) else { return }
        }
        let vis = visibleRect(of: t)
        logTiles(t, kept: true, timedOut: true)
        FieldPerf.wait("paperCover", ms: (CACurrentMediaTime() - waitSince) * 1000, outcome: "timeout",
                       detail: ["tiles": t.drawn.count, "coveredPct": (t.coveredShare(vis) * 1000).rounded() / 10,
                                "visW": vis.width.rounded(), "visH": vis.height.rounded(),
                                "boundsW": (bounds.width * 100).rounded() / 100, "boundsH": (bounds.height * 100).rounded() / 100,
                                "madeMs": ((CACurrentMediaTime() - t.made) * 1000).rounded(),
                                "state": PaperTrail.state(of: t)])
        dropBackdrop()
    }

    /// `t` is in a window with no hidden or fully transparent view on the way up.
    private func isDisplayed(_ t: Tiles) -> Bool {
        guard t.window != nil else { return false }
        var v: UIView? = t
        while let a = v {
            if a.isHidden || a.alpha < 0.01 { return false }
            v = a.superview
        }
        return true
    }

    /// `offscreen`: whether a view with nothing on screen counts as covered. Only the backstop settles such a view: a
    /// page attached just outside the viewport (the next one) used to count as covered on its first viewport update,
    /// which dropped its instant picture and preview before it scrolled in, bare (long PDF fast scroll).
    /// `-NibCoverOffscreenOld YES`: the old way.
    private func checkCovered(_ t: Tiles, offscreen: Bool = false) {
        // Tiles a picture stands in for draw nothing: only the picture landing covers them (`pictureCovers`).
        guard !t.pictureOnly else { return }
        let vis = visibleRect(of: t)
        if vis.isEmpty, !offscreen, !Self.coverOffscreenOld { return }
        guard !t.logged, t.covers(vis) else { return }
        logTiles(t, kept: backdrop != nil)
        dropBackdrop()
        // The live picture is sharper than tiles that cover the view only while the zoom is still a transform on them.
        if liveZoomScale <= 1.001 { dropLive() }
        // A few frames later: the tiles' contents reach the screen in their own transaction, and the two are the same
        // pixels, so a late removal shows nothing.
        if picture != nil || preview != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self, weak t] in
                guard let self, let t, self.tiles === t else { return }
                self.dropPicture()
                // File paper keeps its low-resolution preview under the tiles: a pinch out shows parts of the page
                // the tiles never drew, and the preview fills them instead of blank paper (field log).
                if Self.dropsPreviewOnCover { self.dropPreview() }
            }
        }
    }

    /// The page's low-resolution preview under everything (`PagePreview`): from memory at once, else when it is ready.
    private func showPreview(paper: Paper, pageSize: Size, rotation: Int, assetRoot: URL?) {
        let key = PagePreview.key(paper: paper, size: pageSize, rotation: rotation, assetRoot: assetRoot)
        if key == previewKey, preview != nil { return }
        dropPreview()
        guard let key else { return }
        let v = UIView(frame: bounds)
        v.isUserInteractionEnabled = false
        v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        v.layer.contentsGravity = .resize
        insertSubview(v, at: 0)
        preview = v
        previewKey = key
        if let image = PagePreview.image(key) {
            v.layer.contents = image
        } else {
            PagePreview.urgent(key)
            PagePreview.whenReady(key) { [weak self, weak v] image in
                guard let self, let v, self.preview === v, self.previewKey == key else { return }
                v.layer.contents = image
            }
        }
    }

    private func dropPreview() {
        preview?.removeFromSuperview()
        preview = nil
        previewKey = nil
    }

    /// The scroll slowed or rested: a page attached during the fast scroll now draws its tiles and sharp picture.
    func resumeDeferred() {
        guard deferred, let t = tiles, let c = current else { return }
        deferred = false
        t.isHidden = false
        waitSince = CACurrentMediaTime()
        if backdrop == nil, !PaperPicture.isOff {
            showPicture(paper: c.paper, pageSize: c.size, scale: c.scale, assetRoot: c.assetRoot, rotation: c.rotation, for: t)
            skipTilesUnderPicture(t)
        }
        t.tiled.setNeedsDisplay()
    }

    /// Why a bare page is bare (`ScrollBlankWatch`, DEBUG reasons): no preview for this paper, preview not in memory
    /// (decoding, drawing, or neither), or in memory but not on the view.
    var bareReason: String {
        guard let k = previewKey else {
            // No preview on the view: why the rest shows nothing (t: no tiles, h: hidden, s: stale, d0: none drawn,
            // c: covered once, p: picture view without contents, n: never configured).
            guard current != nil else { return "nokey-n" }
            guard let t = tiles else { return "nokey-t" }
            return "nokey-" + (t.isHidden ? "h" : "") + (staleTiles ? "s" : "") + (t.drawn.isEmpty ? "d0" : "")
                + (t.logged ? "c" : "") + (picture != nil ? "p" : "") + (deferred ? "f" : "")
        }
        if preview?.layer.contents != nil { return "shown" }
        if PagePreview.has(k) { return "memNotShown" }
        return PagePreview.isDecoding(k) ? "decoding" : PagePreview.isDrawing(k) ? "drawing" : "idle"
    }

    /// Scroll blank time (`ScrollBlankWatch`): nothing of the page's paper shows, only its colour.
    var isBareForScroll: Bool {
        let tileShown = !staleTiles && (tiles.map { !$0.isHidden && !$0.drawn.isEmpty } ?? false)
        return !tileShown && picture?.layer.contents == nil && preview?.layer.contents == nil && backdrop == nil && live == nil
    }

    /// The page stack moved the view (`updateViewport`): a scroll can bring the visible part onto tiles already drawn,
    /// with no tile landing after it; the old picture goes then too.
    func viewportMoved() {
        // Scrolled off screen: its live picture goes, so the pictures held stay those of the pages on screen. Before
        // this, a page left with its picture kept it until a memory warning or a new page, and the budget filled
        // (field log: 62 of 64 MB held at rest, every new picture skipped).
        if live != nil, !isOnScreen, !PDFLiveDetail.keepsAway { dropLive(); PDFLiveDetail.stats.evicted += 1 }
        #if DEBUG
        if Self.coverWindowOnly { return }
        #endif
        if let t = tiles { checkCovered(t) }
    }

    /// Part of the page is on screen (the page stack's last viewport update) and the view is in a window.
    var isOnScreen: Bool {
        window != nil && !lastVisible.isNull && lastVisible.width >= 1 && lastVisible.height >= 1
    }

    /// Whether a live picture is held (`PDFLiveDetail` evicts these first when the budget is full).
    var holdsLive: Bool { live != nil }

    isolated deinit {
        // A view freed with its picture still held gives the bytes back (they were never released before).
        if liveBytes > 0 { PDFLiveDetail.release(liveBytes) }
    }

    /// Field ledger: how long a new tiled layer took to cover the view (after a bake: since the bake).
    private func logTiles(_ t: Tiles, kept: Bool, timedOut: Bool = false) {
        t.logged = true
        #if DEBUG
        noteSharp(t)
        #endif
        #if DEBUG
        lastCover = String(format: "%@%.0f", timedOut ? "timeout:" : "", (CACurrentMediaTime() - t.made) * 1000)
        #endif
        guard InkFrameLedger.isEnabled else { return }
        InkFrameLedger.fact("paperTiles", String(format: "%@%d tiles, first %.0f ms (drawn from %.0f ms), covered %.0f ms, slowest tile %.0f ms, scale %.3f, old tiles %@, picture %@",
                                                 timedOut ? "timeout: " : "", t.drawn.count, t.firstMs ?? -1, t.firstDrawMs ?? -1,
                                                 (CACurrentMediaTime() - t.made) * 1000, t.slowestMs, current?.scale ?? 0, kept ? "kept (\(backdropWhy))" : "none (\(backdropWhy))",
                                                 pictureMs < 0 ? "none" : String(format: "%.0f ms", pictureMs)))
        // Fresh-page wait, part B: why the first tile came when it did (made and first-tile state, events between).
        InkFrameLedger.fact("paperWhy", "made: \(t.madeState); first: \(t.firstState.isEmpty ? "-" : t.firstState); trail: \(t.firstTrail.isEmpty ? "-" : t.firstTrail)")
    }

    /// `PaperTrail.state` plus the part of the tiles the layer can draw now (`vis`; 0x0: off screen or clipped away).
    private func fieldState(_ t: Tiles) -> String {
        let v = visibleRect(of: t)
        return PaperTrail.state(of: t) + String(format: ", vis %.0fx%.0f", v.width, v.height)
    }

    /// Field log (FieldPerf): a tile of the current tiled layer landed; its tiles cover the visible part; paper is on
    /// screen (the instant picture or a tile).
    var fieldTiles: (any: Bool, covered: Bool, shown: Bool) {
        guard let t = tiles else { return (false, false, false) }
        // A page whose picture stands in for its tiles: the picture landing is its first and covering paper, so with
        // `-NibPaperPictureStandsIn YES` `firstTile` and `paper` mark the picture, not tiles (open-time comparisons
        // against the old path are not like for like).
        return (!t.drawn.isEmpty || (t.pictureOnly && t.logged), t.logged, !t.drawn.isEmpty || picture?.layer.contents != nil)
    }

    /// Sharp tab switch: the paper on screen is as sharp as it will get: the tiles cover the view, or the instant picture
    /// shows at the screen's pixel scale (a large zoomed page's picture is drawn softer, `PaperPicture.maxPixels`).
    var fieldPaperSharp: Bool {
        guard let t = tiles else { return false }
        if t.logged { return true }
        guard let key = pictureKey, picture?.layer.contents != nil else { return false }
        let screen = window?.traitCollection.displayScale ?? Self.lastScreenScale
        return key.pixelScale >= screen - 0.001
    }

    /// Shows the page's paper picture under `t` at once (cached or drawn now), or as soon as a file paper's is drawn.
    private func showPicture(paper: Paper, pageSize: Size, scale: CGFloat, assetRoot: URL?, rotation: Int, for t: Tiles) {
        if let w = window, w.traitCollection.displayScale > 0 { Self.lastScreenScale = w.traitCollection.displayScale }
        let screen = window?.traitCollection.displayScale ?? Self.lastScreenScale
        let points = bounds.size
        guard points.width >= 1, points.height >= 1, scale > 0 else { return dropPicture() }
        let key = PaperPicture.Key(paper: paper, size: pageSize, rotation: rotation, assetRoot: PaperPicture.needsFile(paper) ? assetRoot : nil,
                                   scale: scale, points: points,
                                   pixelScale: PaperPicture.pixelScale(points: points, screenScale: screen))
        if pictureKey == key, picture?.layer.contents != nil {
            pictureMs = 0
            return
        }
        dropPicture()
        let v = UIView(frame: .zero)
        v.isUserInteractionEnabled = false
        v.layer.contentsGravity = .resize
        // Under the live picture too (`PDFLiveDetail`): a large zoomed page's picture is drawn softer.
        insertSubview(v, belowSubview: live ?? t)
        picture = v
        pictureKey = key
        let made = t.made
        let image = PaperPicture.picture(key) { [weak self, weak t] image in
            guard let self, let t, self.tiles === t, self.pictureKey == key, !t.logged else { return }
            // No picture (the file could not be drawn): the tiles draw after all.
            guard let image else { return self.useTiles(t) }
            self.setPicture(image, key: key)
            self.pictureMs = (CACurrentMediaTime() - made) * 1000
            self.pictureCovers(t)
        }
        if let image {
            setPicture(image, key: key)
            pictureMs = 0
        }
    }

    #if DEBUG
    /// `PaperWork`: how long a page's paper took to become final since its tiles were made (or a deferred page resumed):
    /// the first of its picture at full pixel scale landing and its tiles covering the view.
    private func noteSharp(_ t: Tiles) {
        guard !t.sharpNoted, tiles === t, !deferred else { return }
        t.sharpNoted = true
        let ms = (CACurrentMediaTime() - max(t.made, waitSince)) * 1000
        let slow = ms > 1000 ? String(format: "%.0f/t%d/%@/p%.0f", ms, t.drawn.count, t.pictureOnly ? "only" : "tiles", pictureMs) : nil
        PaperWork.add { if $0.sharpMs.count < 10_000 { $0.sharpMs.append(ms) }; if let slow { $0.tileReasons["slow " + slow, default: 0] += 1 } }
    }
    #endif

    /// PDF paper: the whole-page picture of file paper (PDF, image) is drawn with the tiles' own
    /// routine on their pixel grid at their pixel scale (`PaperPicture.draw`), so once it shows, the tiles under it
    /// would draw the same pixels a second time (a scanned page decodes its whole scan for every tile). When it is at
    /// the screen's full pixel scale, the fresh tiles stay hidden and draw nothing; the picture is the page's paper
    /// and counts as covering it (`pictureCovers`). A zoom bake makes it the old paper under fresh tiles at the new
    /// scale, as a snapshot of covering tiles would be (`configure`). A softer picture (past `PaperPicture.maxPixels`),
    /// template paper, a backdrop or a live picture keep the tiles as before. Only with `-NibPaperPictureStandsIn YES`.
    private func skipTilesUnderPicture(_ t: Tiles) {
        #if DEBUG
        if let c = current, PaperPicture.needsFile(c.paper) {
            let why = !Self.pictureStandsIn ? "old" : tiles !== t ? "other" : t.logged ? "logged" : !t.drawn.isEmpty ? "drawn"
                : backdrop != nil ? "backdrop" : live != nil ? "live" : pictureKey == nil || picture == nil ? "nopic"
                : (pictureKey?.pixelScale ?? 0) < (window?.traitCollection.displayScale ?? Self.lastScreenScale) - 0.001 ? "soft" : ""
            if !why.isEmpty { PaperWork.add { $0.tileReasons[why, default: 0] += 1 } }
        }
        #endif
        guard Self.pictureStandsIn, tiles === t, !t.logged, t.drawn.isEmpty, backdrop == nil, live == nil,
              let key = pictureKey, picture != nil, PaperPicture.needsFile(key.paper) else { return }
        let screen = window?.traitCollection.displayScale ?? Self.lastScreenScale
        guard screen > 0, key.pixelScale >= screen - 0.001 else { return }
        t.pictureOnly = true
        t.isHidden = true
        #if DEBUG
        PaperWork.add { $0.tilesSkipped += 1 }
        #endif
        pictureCovers(t)
    }

    /// The picture standing in for `t` shows: the page's paper is final, as when tiles cover it.
    private func pictureCovers(_ t: Tiles) {
        guard t.pictureOnly, tiles === t, !t.logged, picture?.layer.contents != nil else { return }
        logTiles(t, kept: false)
    }

    /// The page stack put this slot back in its pool (`PageStackView.recycle`). A picture standing in for the tiles is
    /// the whole page at full scale (up to `PaperPicture.maxPixels`), where old tiles held only what was on screen: it
    /// goes, and the next page given to the slot builds its paper from scratch (`attach` always configures it).
    func slotRecycled() {
        guard let t = tiles, t.pictureOnly else { return }
        dropPicture()
        t.removeFromSuperview()
        tiles = nil
        current = nil
    }

    /// The picture cannot stand in for `t` after all: its tiles draw as before.
    private func useTiles(_ t: Tiles) {
        guard t.pictureOnly, tiles === t else { return }
        #if DEBUG
        PaperWork.add { $0.tileReasons["fallback", default: 0] += 1 }
        #endif
        t.pictureOnly = false
        guard !deferred else { return }
        t.isHidden = false
        waitSince = CACurrentMediaTime()
        t.tiled.setNeedsDisplay()
    }

    /// A new page with `paper` and this page's size and scale is about to be shown (Add Page): its picture is drawn
    /// off the main thread now (`PaperPicture.warm`) with the key `showPicture` will look up for it.
    func warmPicture(of paper: Paper) {
        guard let c = current, bounds.width >= 1, bounds.height >= 1, c.scale > 0 else { return }
        let screen = window?.traitCollection.displayScale ?? Self.lastScreenScale
        PaperPicture.warm(PaperPicture.Key(paper: paper, size: c.size, rotation: 0,
                                           assetRoot: PaperPicture.needsFile(paper) ? c.assetRoot : nil, scale: c.scale,
                                           points: bounds.size,
                                           pixelScale: PaperPicture.pixelScale(points: bounds.size, screenScale: screen)))
    }

    /// Tab pictures (`PaperPicture.pin`): the key `showPicture` looks this page's picture up by, when it is paper drawn
    /// from a file at the screen's full pixel scale (nil otherwise: nothing worth keeping, or a picture too soft to cut to).
    var tabPictureKey: PaperPicture.Key? {
        guard let c = current, PaperPicture.needsFile(c.paper), bounds.width >= 1, bounds.height >= 1, c.scale > 0,
              let screen = window?.traitCollection.displayScale, screen > 0 else { return nil }
        let px = PaperPicture.pixelScale(points: bounds.size, screenScale: screen)
        guard px >= screen - 0.001 else { return nil }
        return PaperPicture.Key(paper: c.paper, size: c.size, rotation: c.rotation, assetRoot: c.assetRoot, scale: c.scale,
                                points: bounds.size, pixelScale: px)
    }

    /// The picture on the tiles' grid, stretched over the view exactly as their content is.
    private func setPicture(_ image: CGImage, key: PaperPicture.Key) {
        guard let v = picture else { return }
        v.layer.contentsScale = key.pixelScale
        v.layer.contents = image
        #if DEBUG
        if let t = tiles, !t.logged, PaperPicture.needsFile(key.paper),
           key.pixelScale >= (window?.traitCollection.displayScale ?? Self.lastScreenScale) - 0.001 { noteSharp(t) }
        #endif
        // Stretched over the bounds as the tiled layer's whole-point content is (`PaperPicture.draw`).
        v.frame = CGRect(origin: .zero, size: key.points)
        #if DEBUG
        if PaperTiledLayer.logGeometry {
            NSLog("[NibPaperGeo] picture scale %.5f points %@ px %.2f image %dx%d frame %@ paper bounds %@ window %@", key.scale,
                  NSCoder.string(for: key.points), key.pixelScale, image.width, image.height, NSCoder.string(for: v.frame),
                  NSCoder.string(for: bounds), NSCoder.string(for: convert(bounds, to: nil)))
        }
        #endif
    }

    private func dropPicture() {
        picture?.removeFromSuperview()
        picture = nil
        pictureKey = nil
        pictureMs = -1
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // Out of the window: its live picture's bytes go back to the budget (`PDFLiveDetail.maxBytes`).
        if window == nil, !PDFLiveDetail.keepsAway { dropLive() }
        // A picture standing in for the tiles, on a screen of another scale: the tiles draw after all (and the
        // picture again at their scale, below).
        // Built from scratch at the new scale (fresh tiles and picture), so its marks and field facts start over once.
        if let w = window, let key = pictureKey, let t = tiles, t.pictureOnly, w.traitCollection.displayScale > 0,
           PaperPicture.pixelScale(points: key.points, screenScale: w.traitCollection.displayScale) != key.pixelScale,
           let c = current {
            Self.lastScreenScale = w.traitCollection.displayScale
            dropPicture()
            t.removeFromSuperview()
            tiles = nil
            current = nil
            configure(paper: c.paper, pageSize: c.size, scale: c.scale, assetRoot: c.assetRoot, rotation: c.rotation)
            return
        }
        // Configured before it joined a window at another screen scale: draw the picture again at the tiles' scale.
        guard let w = window, let key = pictureKey, let t = tiles, !t.logged, let c = current else { return }
        let screen = w.traitCollection.displayScale
        guard screen > 0, PaperPicture.pixelScale(points: key.points, screenScale: screen) != key.pixelScale else { return }
        Self.lastScreenScale = screen
        showPicture(paper: c.paper, pageSize: c.size, scale: c.scale, assetRoot: c.assetRoot, rotation: c.rotation, for: t)
    }

    // MARK: PDF text sharp during a pinch (PDFLiveDetail)

    /// The page stack's viewport update: `zoom` is its zoom on top of the baked scale (1 at rest). While it zooms a PDF
    /// page in past a step (`PDFLiveDetail.step`), a picture of the visible part at the live zoom is asked for; until it
    /// lands (or if it never does) the stretched tiles show, as before. Only rect maths and a queued job here.
    func zoomChanged(_ zoom: CGFloat) {
        liveZoomScale = zoom
        if zoom <= 1.001 {
            // At rest with no bake (the pinch came back to where it began): the tiles are already the right ones.
            if live != nil, let t = tiles, t.logged { dropLive() }
            return
        }
        guard !PDFLiveDetail.isOff, let c = current, c.paper.kind == .pdf, c.paper.asset != nil, tiles != nil,
              let w = window else { return }
        let screen = w.traitCollection.displayScale > 0 ? w.traitCollection.displayScale : Self.lastScreenScale
        let vis = lastVisible.intersection(bounds)
        guard !vis.isNull, vis.width >= 1, vis.height >= 1 else { return }
        let need = screen * zoom
        guard need / shownDensity(over: vis, screen: screen) >= PDFLiveDetail.step else { return }
        // A picture on its way that will do: wait for it.
        if let a = liveAsked, a.bounds == bounds.size, need / a.density < PDFLiveDetail.step, Self.share(of: vis, in: a.region) >= 0.98 {
            return
        }
        // The visible part and a little more (a pinch in only shrinks it; a pan during the pinch moves it).
        let margin = min(vis.width, vis.height) * 0.05
        let region = vis.insetBy(dx: -margin, dy: -margin).intersection(bounds).integral.intersection(bounds)
        guard !region.isNull, region.width >= 1, region.height >= 1 else { return }
        var density = need * PDFLiveDetail.ahead
        let px = region.width * region.height * density * density
        if px > PDFLiveDetail.maxPixels { density *= (PDFLiveDetail.maxPixels / px).squareRoot() }
        guard density > shownDensity(over: vis, screen: screen) * 1.05 else { return }
        liveToken += 1
        let token = liveToken, epoch = liveEpoch, asked = bounds.size
        let job = PDFLiveDetail.Job(paper: c.paper, size: c.size, rotation: c.rotation, assetRoot: c.assetRoot, scale: c.scale,
                                    region: region, density: density)
        liveAsked = (token, density, region, asked)
        let queued = PDFLiveDetail.request(job, for: self) { [weak self] image, _ in
            guard let self else { return }
            if self.liveAsked?.token == token { self.liveAsked = nil }
            guard let image else { return }   // replaced before it started, or not drawn
            self.showLive(image, token: token, epoch: epoch, region: region, density: density, bounds: asked)
        }
        if !queued { liveAsked = nil }
    }

    /// The share of `rect` inside `region`.
    private static func share(of rect: CGRect, in region: CGRect) -> CGFloat {
        guard rect.width > 0, rect.height > 0 else { return 1 }
        let i = rect.intersection(region)
        return i.isNull ? 0 : (i.width * i.height) / (rect.width * rect.height)
    }

    /// Pixels per point of this view of the paper shown over `vis`: the live picture when it covers it, else the tiles
    /// when drawn there, else the old tiles' snapshot, else the instant picture.
    private func shownDensity(over vis: CGRect, screen: CGFloat) -> CGFloat {
        var d: CGFloat = 0
        if let t = tiles, t.logged || t.coveredShare(vis) >= 0.98 {
            d = t.layer.contentsScale
        } else if let b = backdrop, Self.share(of: vis, in: b.frame) >= 0.98 {
            d = backdropDensity
        } else if let key = pictureKey, picture?.layer.contents != nil {
            d = key.pixelScale
        }
        if let v = live, Self.share(of: vis, in: v.frame) >= 0.98 { d = max(d, liveDensity) }
        return max(d, 0.0001)
    }

    private func showLive(_ image: CGImage, token: Int, epoch: Int, region: CGRect, density: CGFloat, bounds asked: CGSize) {
        // Late: the page changed, the pictures were dropped, a newer one already shows, or the fresh tiles after the bake
        // already cover the view.
        guard epoch == liveEpoch, token > liveShownToken, let t = tiles, !(t.logged && liveZoomScale <= 1.001),
              asked.width >= 1, asked.height >= 1 else {
            PDFLiveDetail.stats.dropped += 1
            return
        }
        let kx = bounds.width / asked.width, ky = bounds.height / asked.height
        let v: UIView
        if let l = live {
            v = l
        } else {
            v = UIView(frame: .zero)
            v.isUserInteractionEnabled = false
            v.layer.contentsGravity = .resize
            // Over the stretched tiles while the zoom is a transform; after the bake, under the fresh tiles.
            if liveZoomScale > 1.001 { addSubview(v) } else { insertSubview(v, belowSubview: t) }
            live = v
        }
        v.layer.contents = image
        v.frame = CGRect(x: region.minX * kx, y: region.minY * ky, width: region.width * kx, height: region.height * ky)
        PDFLiveDetail.release(liveBytes)
        liveBytes = image.bytesPerRow * image.height
        PDFLiveDetail.hold(liveBytes)
        liveDensity = density / max(kx, 0.0001)
        liveBounds = bounds.size
        liveShownToken = token
        PDFLiveDetail.stats.shown += 1
    }

    /// Drops the live picture and any on its way (memory warning, a new page, fresh tiles cover the view).
    func dropLive() {
        liveEpoch += 1
        liveAsked = nil
        guard let v = live else { return }
        v.removeFromSuperview()
        live = nil
        PDFLiveDetail.release(liveBytes)
        liveBytes = 0
        liveDensity = 0
    }

    /// Field `zoom` event: for PDF paper, the density shown over the visible part over the density the zoom needs
    /// (1: as sharp as at rest); nil for other paper or when nothing of the page is visible.
    func pdfSharpness(zoom: CGFloat) -> Double? {
        guard let c = current, c.paper.kind == .pdf, let w = window else { return nil }
        let vis = lastVisible.intersection(bounds)
        guard !vis.isNull, vis.width >= 1, vis.height >= 1 else { return nil }
        let screen = w.traitCollection.displayScale > 0 ? w.traitCollection.displayScale : Self.lastScreenScale
        return Double(shownDensity(over: vis, screen: screen) / (screen * max(zoom, 0.0001)))
    }

    /// Field `zoom` event: tiles the current tiled layer drew, and whether a live picture shows.
    var fieldLive: (tiles: Int, live: Bool) { (tiles?.drawn.count ?? 0, live != nil) }

    /// Field `paperGap` event (`PaperGap`): the share of the visible paper nothing covers now, and the layers that cover
    /// any of it. The tiles count only where tiles landed (on their whole-point grid, `Tiles.coveredShare`); the old
    /// tiles' snapshot, the instant picture and the live picture where they are placed with content.
    var fieldGap: (share: Double, covering: PaperGap.Layers) {
        let vis = lastVisible.intersection(bounds)
        guard !vis.isNull, vis.width >= 1, vis.height >= 1 else { return (0, []) }
        var covers: [PaperGap.Cover] = []
        if let t = tiles, !t.drawn.isEmpty {
            let w = t.bounds.width, h = t.bounds.height
            let kx = w >= 1 ? w.rounded(.down) / w : 1, ky = h >= 1 ? h.rounded(.down) / h : 1
            for d in t.drawn {
                let r = CGRect(x: d.minX / kx, y: d.minY / ky, width: d.width / kx, height: d.height / ky)
                covers.append(.init(t.convert(r, to: self), .tiles))
            }
        }
        if let b = backdrop, !b.isHidden { covers.append(.init(b.frame, .backdrop)) }
        if let p = picture, p.layer.contents != nil { covers.append(.init(p.frame, .picture)) }
        // The low-resolution preview counts as an instant picture of the paper (soft, not blank).
        if let p = preview, p.layer.contents != nil { covers.append(.init(p.frame, .picture)) }
        if let l = live, l.layer.contents != nil { covers.append(.init(l.frame, .live)) }
        #if DEBUG
        if Self.gapForce { covers.removeAll { $0.layer != .tiles } }
        #endif
        return PaperGap.blank(visible: vis, covers: covers)
    }

    #if DEBUG
    /// `probe gap force`: the gap watch counts only the tiles (as if the old tiles' snapshot and the pictures were gone),
    /// so a zoom's bake with tiles still drawing must report a `paperGap` (the event's own check).
    static var gapForce = false
    #endif

    #if DEBUG
    /// `probe paper?`: the live picture.
    var probeLive: String {
        guard let v = live else { return "live=-;" }
        return String(format: "live=%.0f,%.0f %.0fx%.0f d%.2f;", v.frame.minX, v.frame.minY, v.frame.width, v.frame.height, liveDensity)
    }
    #endif

    private func dropBackdrop() {
        backdropTimer?.invalidate()
        backdropTimer = nil
        backdrop?.removeFromSuperview()
        backdrop = nil
    }

    #if DEBUG
    /// `probe paper?`: whether old tiles are shown, and how much of the view the fresh tiles cover.
    var probeState: String {
        guard let t = tiles else { return "tiles=0;" }
        let v = visibleRect(of: t)
        let fresh = t.coveredShare(v)
        let bd = backdrop.map { "\(Int($0.frame.minX)),\(Int($0.frame.minY)) \(Int($0.frame.width))x\(Int($0.frame.height)) hidden \($0.isHidden) alpha \($0.alpha) sub \($0.subviews.count) layer \($0.layer.contents != nil)" } ?? "-"
        return String(format: "backdrop=%d;fresh=%.2f;tiles=%d;", backdrop == nil ? 0 : 1, fresh, t.drawn.count) + "cover=\(t.logged ? lastCover : "-");why=\(backdropWhy);" + probeLive
            + String(format: "age=%.2f;", backdrop == nil ? -1 : CACurrentMediaTime() - backdropMade) + "bd=\(bd);bounds=\(Int(bounds.width))x\(Int(bounds.height));bh=\(String(format: "%.2f", bounds.height));lv=\(lastVisible.integral);vis=\(v.integral);order=\(subviews.firstIndex { $0 === backdrop } ?? -1)/\(subviews.count);"
    }
    #endif

    override func layoutSubviews() {
        super.layoutSubviews()
        // A frame change without a new configure (rare) still gets tiles of the right size.
        if let c = current, tiles?.bounds.size != bounds.size {
            configure(paper: c.paper, pageSize: c.size, scale: c.scale, assetRoot: c.assetRoot, rotation: c.rotation)
        }
    }
}

/// One page in the stack: paper, objects below the ink, a viewport-sized canvas, objects above the
/// ink, and the selection overlay (lasso, handles, text editing) on top.
final class PageSlotView: UIView {
    let paper = PaperView()
    let objectsBelow = ObjectsLayerView()
    /// All of the page's engine ink (finished strokes and the stroke under the pen)
    /// in one Metal layer (`InkSurfaceView`), under the input canvas (`PageCanvasView`, which draws nothing).
    let surface = InkSurfaceView()
    let canvas = PageCanvasView()
    let objectsAbove = ObjectsLayerView()
    let overlay = SelectionOverlayView()
    private let badge = UILabel()
    var index = -1
    /// The notebook package folder, for PDF paper assets.
    var assetRoot: URL?
    /// The page's ink layer (`EngineInkLayer`, shared with whiteboards): the page's model (`NibDrawing`) on `surface`.
    /// The canvas only hosts input (a plain view).
    private(set) lazy var ink = EngineInkLayer(surface: surface)
    /// The signpost for a page's ink handed to the surface.
    private static let inkSignposter = OSSignposter(subsystem: "com.matyasrathonyi.nib", category: "ink")
    private(set) var scale: CGFloat = 1

    /// Shows a page's ink (`EditorPage.ink`) on the surface. `pageOpen`: a page arriving in this slot (its pencil
    /// strokes may be stamped off the main thread); a reload of the same page keeps what it shows. The strokes are the
    /// model's own values, so a page read from disk shows exactly what its file stores.
    func show(ink model: NibDrawing, pageOpen: Bool = false) {
        let signpost = Self.inkSignposter.beginInterval("ink.page.show")
        defer { Self.inkSignposter.endInterval("ink.page.show", signpost) }
        ink.show(model: model, pageOpen: pageOpen)
    }

    /// The page as the slot shows it: the model's strokes and dates (`EngineInkLayer.model`).
    var model: NibDrawing { ink.model }

    /// The engine strokes the slot shows (`model.strokes`), for the eraser and the pen's checks.
    var engineDecoded: [EngineStroke] { ink.decoded }

    /// A finished engine stroke (pen lift): the surface already shows it (the same pieces), so nothing
    /// changes on screen. Injected D1 and D2 live in the surface (`strokeEnded`).
    func appendEngineStroke(_ stroke: EngineStroke, createdAt: Date) {
        ink.append(stroke, createdAt: createdAt)
    }

    /// An engine stroke is under the pen on this page.
    var isEnginePenDown: Bool { canvas.inkInput.builder != nil || surface.isDrawing }

    /// The live stroke was dropped (cancelled, or the page cannot take it).
    func dropEngineLive() { ink.dropLive() }

    /// After the model took `drawing` without a reload: picks up strokes appended outside the pen path (a snapped
    /// shape); other changes show `drawing` again.
    func adoptEngineStrokes(of drawing: NibDrawing) {
        ink.adopt(model: drawing)
    }

    /// A page slot was built in this process. The first one of a launch costs about 360 ms on the main thread on the
    /// simulator (a later one about 3), so a library open waits for its notebook only once this is true
    /// (`LibraryStore.open`). The launch prewarm (`LaunchPrewarm`) usually builds it before the first open.
    static private(set) var wasBuilt = false

    /// Slots warmed at launch idle (`LaunchPrewarm`), never shown on a page: the first page stack takes its slots
    /// from here before it builds new ones.
    private static var spares: [PageSlotView] = []
    static var spareCount: Int { spares.count }
    static func addSpare(_ slot: PageSlotView) { spares.append(slot) }
    static func takeSpare() -> PageSlotView? { spares.popLast() }

    override init(frame: CGRect) {
        super.init(frame: frame)
        LiveObjects.add("slots", self)
        Self.wasBuilt = true
        clipsToBounds = false
        // A soft shadow darkens the canvas by about 2 levels for 2 to 6 px around the
        // page. A fixed shadow path keeps it off the offscreen render pass.
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.22
        layer.shadowRadius = 2.5
        layer.shadowOffset = .zero
        addSubview(paper)
        addSubview(objectsBelow)
        // Latency reports cost a closure per frame: only while timing (`-NibInkTiming`).
        if InkLatency.isEnabled {
            surface.onPresented = { t, p in InkLatency.enginePresented(newestTouch: t, presentedTime: p) }
        }
        // The engine's ink under the input canvas, which is transparent and draws nothing; the surface takes no
        // touches.
        addSubview(surface)
        addSubview(canvas)
        // The highlighter's multiply layer lives in this view's layer, right above the paper and the
        // objects below and under the surface's ink layer. Core Animation multiplies a layer only with what its
        // own superlayer drew before it: inside the surface's transparent layer the backdrop was empty, so the
        // layer's white covered the paper (iPad and simulator). The surface keeps
        // drawing and placing it; its frame is in the surface's space, which equals this view's (the surface
        // fills the slot, `layoutSubviews`).
        #if DEBUG
        let oldHost = UserDefaults.standard.string(forKey: "hlHost") == "surface"   // gate: the old place
        #else
        let oldHost = false
        #endif
        if !oldHost { layer.insertSublayer(surface.highlightLayer, above: objectsBelow.layer) }
        addSubview(objectsAbove)
        addSubview(overlay)
        // The tool shadow follows the Pencil on the selection overlay too (lasso, text, shapes, a dragged selection).
        canvas.hoverShadow.watchContacts(on: overlay)
        badge.font = .preferredFont(forTextStyle: .footnote)
        badge.textColor = .secondaryLabel
        badge.textAlignment = .center
        badge.isHidden = true
        addSubview(badge)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The frame ledger's page key and camera of this slot.
    private(set) var ledgerPage: UInt64 = 0
    private(set) var ledgerVisible = CGRect.null
    private func noteLedgerCamera(_ pageRect: CGRect) {
        let key = canvas.pageID.map { InkFrameLedger.pageKey($0.rawValue) } ?? 0
        if key != ledgerPage {
            ledgerPage = key
            surface.ledgerPage = key
        }
        ledgerVisible = pageRect
        ledgerGone = false
    }
    /// The ledger was told this page left the screen (a camera record with no visible rect, D15).
    var ledgerGone = false
    /// Screen points per page point now (the baked scale times any zoom in progress).
    var ledgerScreenScale: CGFloat {
        let r = convert(CGRect(x: 0, y: 0, width: 1, height: 1), to: nil)
        return scale * r.width
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if layer.shadowPath?.boundingBox != bounds {
            layer.shadowPath = UIBezierPath(rect: bounds).cgPath
        }
    }

    /// After a bake or a new page: the slot frame is already page size times scale.
    func apply(scale: CGFloat, page: EditorPage) {
        paper.frame = bounds
        paper.configure(paper: page.paper, pageSize: page.size, scale: scale, assetRoot: assetRoot,
                        rotation: page.rotation)
        for v in [objectsBelow, objectsAbove, overlay] as [UIView] { v.frame = bounds }
        overlay.scale = scale
        self.scale = scale
        showObjects(page, scale: scale)
        canvas.hoverShadow.hide()   // the dot's position and size belong to the old scale
        canvas.pin(zoom: scale)
        badge.frame = CGRect(x: 0, y: bounds.midY - 12, width: bounds.width, height: 24)
    }

    /// Text boxes and images on their side of the ink, at the baked scale.
    func showObjects(_ page: EditorPage, scale: CGFloat) {
        let all = page.objects.map(PageObjectEditing.drawable) ?? []
        objectsBelow.update(all.filter { !$0.aboveInk }.map(\.item), scale: scale, assetRoot: assetRoot)
        objectsAbove.update(all.filter { $0.aboveInk }.map(\.item), scale: scale, assetRoot: assetRoot)
    }

    /// Redraws what depends on `assetRoot` (PDF paper, images) after it changed.
    func showAssets(_ page: EditorPage, scale: CGFloat) {
        paper.configure(paper: page.paper, pageSize: page.size, scale: scale, assetRoot: assetRoot,
                        rotation: page.rotation)
        showObjects(page, scale: scale)
    }

    /// The object view for `id` on either side of the ink.
    func objectView(_ id: String) -> UIView? {
        objectsBelow.view(for: id) ?? objectsAbove.view(for: id)
    }

    /// Shows a short note over pages that cannot be edited right now.
    func setNote(_ text: String?) {
        badge.text = text
        badge.isHidden = text == nil
    }

    /// `visible` is the scroll view's visible rect in this slot's coordinates. The canvas covers that
    /// part of the page plus 25% each side, so its backing store does not grow with zoom.
    /// `zoom`: the stack's zoom on top of the baked scale (1 at rest; PDF paper sharpens during a pinch, `PDFLiveDetail`).
    func updateViewport(visible: CGRect, zoom: CGFloat = 1) {
        paper.lastVisible = visible.intersection(bounds)
        canvas.onScreenInSlot = paper.lastVisible.width > 0 && paper.lastVisible.height > 0 ? paper.lastVisible : .null
        paper.zoomChanged(zoom)
        paper.viewportMoved()
        let padded = visible.insetBy(dx: -visible.width * 0.25, dy: -visible.height * 0.25)
        let r = padded.intersection(bounds).integral.intersection(bounds)
        guard !r.isNull, r.width > 1, r.height > 1 else {
            canvas.hoverShadow.hide()
            canvas.isHidden = true
            surface.isHidden = true
            ledgerVisible = .null
            return
        }
        canvas.isHidden = false
        // The hover dot sits in canvas coordinates: a moved canvas would carry it away from the Pencil.
        // Hide it; the next hover sample places it again.
        if canvas.frame != r || canvas.contentOffset != r.origin { canvas.hoverShadow.hide() }
        if canvas.frame != r { canvas.frame = r }
        if canvas.contentOffset != r.origin { canvas.contentOffset = r.origin }
        let v = visible.intersection(bounds)
        guard !v.isNull, v.width >= 1, v.height >= 1, scale > 0 else {
            surface.isHidden = true
            ledgerVisible = .null
            return
        }
        let pageRect = CGRect(x: v.minX / scale, y: v.minY / scale, width: v.width / scale, height: v.height / scale)
        if InkFrameLedger.isEnabled { noteLedgerCamera(pageRect) }
        if surface.isHidden { surface.isHidden = false }
        if surface.frame != bounds { surface.frame = bounds }
        surface.setVisible(pageRect: pageRect, scale: scale)
    }
}

#if DEBUG
/// `-NibOpenTrace <path>` (DEBUG, PDF open time): tile, picture and readiness-tick lines, appended to the
/// file at the end of each open.
nonisolated enum OpenTrace {
    static let path: String? = {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-NibOpenTrace"), i + 1 < a.count else { return nil }
        return a[i + 1]
    }()
    private static let buffer = Mutex<[String]>([])

    static func add(_ line: @autoclosure () -> String) {
        guard path != nil else { return }
        let s = line()
        buffer.withLock { $0.append(s) }
    }

    static func flush(_ head: String) {
        guard let path else { return }
        let lines = buffer.withLock { b -> [String] in
            let x = b
            b.removeAll()
            return x
        }
        let text = ([head] + lines).joined(separator: "\n") + "\n"
        if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
        guard let h = FileHandle(forWritingAtPath: path) else { return }
        h.seekToEndOfFile()
        h.write(Data(text.utf8))
        try? h.close()
    }
}
#endif
