import UIKit
import UIKit.UIGestureRecognizerSubclass
import os
import NibStroke
import NibEditing

/// Stylus input for Nib's stroke engine, on a page canvas.
///
/// It begins on the first touch (no delay, so the first sample is on screen as early as PencilKit's),
/// feeds every coalesced sample into a `StrokeBuilder` (page points through `toPage`), keeps UIKit's
/// estimation update index for samples whose force or angles will arrive later and applies those
/// updates, and sets the predicted touches as the stroke's tail when `usesPrediction` is on.
/// `onLive` runs after every touch event (began, moved, and ended with the lift's samples and no
/// prediction) with the builder and the newest real touch timestamp. It only hands the new geometry to
/// the display core (`InkSurfaceView.strokeChanged`), which renders once per display refresh, never per event.
/// Estimated-property updates call it only when they change the stroke's
/// shape (not for the ball pen, whose radius ignores force and angles). `onFinish` gets the finished
/// stroke on lift, or nil when the stroke was cancelled. Each touch callback is an `ink.event` signpost
/// interval.
///
/// Touches:
/// - Pencil and indirect pointer (iPad trackpad or mouse) always draw; direct touches (fingers) only
///   when `fingerDraws`. On Mac Catalyst direct touches are always allowed too, so a mouse click draws
///   whether Catalyst delivers it as `.direct` or `.indirectPointer` (Nib does not set
///   UIApplicationSupportsIndirectInputEvents; which one arrives is not yet observed, see the
///   `touchType` of a `-NibRecordInk` recording), and there are no fingers to reject.
/// - Nib has no palm filter of its own (palm rejection follows Apple's): a finger
///   touching while the Pencil draws is ignored, any other second touch cancels the stroke, as PencilKit
///   does (it is the start of a two-finger scroll or pinch).
///
/// The recogniser never cancels or delays touches for other views, and it does not prevent the page
/// scroll view's pan or pinch, so a two-finger scroll can take over after a cancel.
final class InkInputRecognizer: UIGestureRecognizer {
    /// Called when a touch begins; nil means the page is not drawing with the engine now (fail at once).
    var styleProvider: () -> StrokeStyle? = { nil }
    /// The builder's shaping for a stroke of a style on a page of a width (page points), asked once per
    /// stroke (each tool's profile).
    var tuningProvider: (_ style: StrokeStyle, _ pageWidth: Double) -> StrokeBuilder.FilterTuning = InkEngine.tuning(for:pageWidth:)
    /// Show UIKit's predicted touches as the live tail (Reduce Latency for the tool).
    var usesPrediction = true
    /// `.direct` touches draw when true; `.pencil` and `.indirectPointer` always do.
    var fingerDraws = false {
        didSet { if fingerDraws != oldValue { applyTouchTypes() } }
    }
    /// A point in `view` coordinates to page points.
    var toPage: (CGPoint) -> CGPoint = { $0 }
    /// After each touch event (see above). Do not keep `builder` beyond the call: a kept copy makes the
    /// next sample copy its arrays.
    var onLive: ((_ builder: StrokeBuilder, _ newestTouch: TimeInterval) -> Void)?
    /// The finished stroke, or nil when cancelled (second touch, palm, system).
    var onFinish: ((EngineStroke?) -> Void)?

    /// The stroke being drawn.
    private(set) var builder: StrokeBuilder?
    /// Its frame ledger serial (0 when the ledger is off).
    private(set) var liveSerial: UInt64 = 0
    private var tracked: UITouch?
    // Reused per event so a sample costs no allocation beyond the builder's own arrays.
    private var samples: [InkSample] = []
    private var indices: [Int?] = []
    private var predicted: [InkSample] = []

    private static let signposter = OSSignposter(subsystem: "com.matyasrathonyi.nib", category: "ink")

    static let isCatalyst: Bool = {
        #if targetEnvironment(macCatalyst)
        true
        #else
        false
        #endif
    }()

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        // Touch types are handled here: a resting palm must not lock out the Pencil.
        requiresExclusiveTouchType = false
        samples.reserveCapacity(64)
        indices.reserveCapacity(64)
        predicted.reserveCapacity(16)
        applyTouchTypes()
    }

    private func applyTouchTypes() {
        var types: [UITouch.TouchType] = [.pencil, .indirectPointer]
        if fingerDraws || Self.isCatalyst { types.append(.direct) }
        allowedTouchTypes = types.map { NSNumber(value: $0.rawValue) }
    }

    // MARK: Samples

    /// One UIKit touch as an engine sample. Force only from the Pencil or a force-capable finger
    /// (0 otherwise); altitude and azimuth only from the Pencil.
    static func sample(_ t: UITouch, in view: UIView?, toPage: (CGPoint) -> CGPoint) -> InkSample {
        let p = toPage(t.preciseLocation(in: view))
        let pencil = t.type == .pencil
        let force = pencil || (t.type == .direct && t.maximumPossibleForce > 0) ? Double(t.force) : 0
        return InkSample(x: Double(p.x), y: Double(p.y), t: t.timestamp, force: force,
                         altitude: pencil ? Double(t.altitudeAngle) : .pi / 2,
                         azimuth: pencil ? Double(t.azimuthAngle(in: view)) : 0,
                         roll: pencil ? Double(t.rollAngle) : nil)
    }

    /// A plane with no page width (a whiteboard): the width engine widths are sized for, whatever the view shows.
    var fixedPageWidth: Double?

    /// The page's width in page points: the view's width through `toPage` (the canvas spans its page), or
    /// `fixedPageWidth`.
    var pageWidth: Double {
        if let fixedPageWidth { return fixedPageWidth }
        guard let view else { return 612 }
        let w = Double(toPage(CGPoint(x: view.bounds.width, y: 0)).x - toPage(.zero).x)
        return w.isFinite && w > 0 ? w : 612
    }

    /// Screen points per page point of `toPage` (for recordings).
    var pageScale: Double {
        let o = toPage(.zero), u = toPage(CGPoint(x: 1, y: 0))
        let d = hypot(Double(u.x - o.x), Double(u.y - o.y))
        return d > 0 ? 1 / d : 1
    }

    // MARK: Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        let signpost = Self.signposter.beginInterval("ink.event")
        defer { Self.signposter.endInterval("ink.event", signpost) }
        if let tracked {
            // Already drawing: a finger while the Pencil draws is ignored (a resting hand), anything
            // else cancels.
            for t in touches where t !== tracked {
                if tracked.type == .pencil, t.type == .direct {
                    ignore(t, for: event)
                } else {
                    cancelStroke()
                    return
                }
            }
            return
        }
        let candidates = Array(touches)
        guard candidates.count == 1, let t = candidates.first, let style = styleProvider() else {
            state = .failed
            return
        }
        tracked = t
        let width = pageWidth
        let shaped = InkEngine.style(style, pageWidth: width)
        var tuning = tuningProvider(shaped, width)
        // The finger brush follows its screen speed: the zoom at pen-down.
        tuning.screenScale = pageScale
        builder = StrokeBuilder(style: shaped, tuning: tuning)
        liveSerial = InkFrameLedger.beginLiveStroke()
        #if DEBUG
        InkRecorder.shared?.engineBegan(touch: t, style: shaped, pageScale: pageScale)
        #endif
        state = .began
        consume(.began, t, event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = tracked, touches.contains(t) else { return }
        let signpost = Self.signposter.beginInterval("ink.event")
        defer { Self.signposter.endInterval("ink.event", signpost) }
        consume(.moved, t, event)
        if state == .began || state == .changed { state = .changed }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = tracked, touches.contains(t) else { return }
        let signpost = Self.signposter.beginInterval("ink.event")
        defer { Self.signposter.endInterval("ink.event", signpost) }
        consume(.ended, t, event)
        let stroke = builder?.finish()
        #if DEBUG
        InkRecorder.shared?.end(touch: t, cancelled: false)
        #endif
        if let stroke { InkFrameLedger.alias(live: liveSerial, stroke: InkFrameLedger.strokeID(stroke)) }
        InkFrameLedger.endLiveStroke()
        tracked = nil
        builder = nil
        state = .ended
        onFinish?(stroke)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = tracked, touches.contains(t) else { return }
        cancelStroke()
    }

    override func touchesEstimatedPropertiesUpdated(_ touches: Set<UITouch>) {
        guard builder != nil, let tracked else { return }
        let signpost = Self.signposter.beginInterval("ink.event")
        defer { Self.signposter.endInterval("ink.event", signpost) }
        var newest: TimeInterval = 0
        for t in touches {
            guard let index = t.estimationUpdateIndex?.intValue else { continue }
            // The final update's `estimatedProperties` is empty (seen in a device recording): the update
            // touch's values are the refined ones whatever it lists, so a Pencil update passes them all.
            let pencil = t.type == .pencil
            let s = Self.sample(t, in: view, toPage: toPage)
            builder?.update(estimationIndex: index,
                            force: pencil ? s.force : nil,
                            altitude: pencil ? s.altitude : nil,
                            azimuth: pencil ? s.azimuth : nil)
            newest = max(newest, t.timestamp)
        }
        #if DEBUG
        InkRecorder.shared?.updates(touches, view: view, toPage: toPage)
        #endif
        // The ball pen's radius ignores force and angles: the same pixels, no frame for them.
        if let builder, builder.lateUpdatesChangeShape { onLive?(builder, max(newest, tracked.timestamp)) }
    }

    /// Feeds the coalesced samples of one event (and the predicted tail) into the builder.
    private func consume(_ phase: UITouch.Phase, _ t: UITouch, _ event: UIEvent) {
        let coalesced = event.coalescedTouches(for: t) ?? [t]
        samples.removeAll(keepingCapacity: true)
        indices.removeAll(keepingCapacity: true)
        for c in coalesced {
            samples.append(Self.sample(c, in: view, toPage: toPage))
            indices.append(c.estimatedPropertiesExpectingUpdates.isEmpty ? nil : c.estimationUpdateIndex?.intValue)
        }
        builder?.add(samples, estimationIndex: indices)
        // The lift: no predicted tail or raw tip, so the last live frame is the finished stroke exactly.
        if phase == .ended || phase == .cancelled { builder?.dropPrediction() }
        if usesPrediction, phase != .ended, let future = event.predictedTouches(for: t), !future.isEmpty {
            predicted.removeAll(keepingCapacity: true)
            for p in future { predicted.append(Self.sample(p, in: view, toPage: toPage)) }
            builder?.setPredicted(predicted)
        }
        let newest = coalesced.last?.timestamp ?? t.timestamp
        InkLatency.noteTouch(phase, timestamp: newest)
        if phase == .began { InkLatency.markEngineStroke() }
        #if DEBUG
        InkRecorder.shared?.record(phase, touch: t, event: event, view: view, toPage: toPage,
                                   predicted: usesPrediction)
        #endif
        // Ended too: the live view gets the lift's samples without prediction, so its last frame is
        // the finished stroke exactly.
        if let builder { onLive?(builder, newest) }
    }

    private func cancelStroke() {
        if let t = tracked {
            InkLatency.noteTouch(.cancelled, timestamp: t.timestamp)
            #if DEBUG
            InkRecorder.shared?.end(touch: t, cancelled: true)
            #endif
        }
        tracked = nil
        builder = nil
        InkFrameLedger.endLiveStroke()
        state = .cancelled
        onFinish?(nil)
    }

    override func reset() {
        super.reset()
        // A stroke still in progress here was cut off without an end or cancel (pen input turned off
        // mid-stroke, the recogniser disabled): clear its wet ink, as a cancel does.
        let cutOff = builder != nil
        tracked = nil
        builder = nil
        if cutOff { onFinish?(nil) }
    }

    // MARK: Relations

    /// Drawing never stops the page's scroll view: its pan takes only fingers (two when a finger
    /// draws), so letting it stay possible is what lets a two-finger scroll take over after a cancel.
    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool {
        if preventedGestureRecognizer.view is UIScrollView,
           preventedGestureRecognizer is UIPanGestureRecognizer || preventedGestureRecognizer is UIPinchGestureRecognizer {
            return false
        }
        return super.canPrevent(preventedGestureRecognizer)
    }
}
