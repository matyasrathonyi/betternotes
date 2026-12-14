import UIKit
import NibEditing

/// A surface that zooms or turns pages with Mac trackpad and mouse gestures UIKit does not deliver: Command-scroll
/// and Option-scroll zoom, smart zoom (a two-finger double tap) and mouse wheel page turns. Points are in
/// `pointerView`'s coordinates.
@MainActor
protocol PointerZoomTarget: AnyObject {
    /// The view whose hover tracks the pointer; the points below are in its coordinates.
    var pointerView: UIView { get }
    /// Zoom by `factor`, keeping the content under `point` where it is.
    func pointerZoom(by factor: CGFloat, at point: CGPoint)
    /// The two-finger double tap.
    func smartZoom(at point: CGPoint)
    /// A mouse wheel notch with no modifier (`delta` along the wheel's axis, AppKit's sign). True when the surface
    /// used it; the scroll view then never sees it.
    func wheelNotch(delta: CGFloat, at time: TimeInterval) -> Bool
    /// False while the surface has nothing to zoom (a text document without pages): its events pass through.
    var acceptsPointerZoom: Bool { get }
}

extension PointerZoomTarget {
    var acceptsPointerZoom: Bool { true }
}

/// The Mac app's AppKit event hook for pointer gestures. UIKit on the Mac passes two-finger scrolls to
/// scroll views and pinches to their zoom, but has no smart zoom and no zoom on a modified scroll, and a mouse wheel
/// cannot turn pages that lie side by side. A local AppKit event monitor (read through the Objective-C runtime:
/// Catalyst has no AppKit headers) sees those events first and hands them to the surface under the pointer, found
/// by a hover recogniser on each surface. Every other event passes through untouched. Nothing here runs on the iPad
/// or the iPhone.
@MainActor
enum MacPointerEvents {
    private static weak var hovered: PointerZoomTarget?
    /// The pointer in window coordinates. It used to be kept in the surface's own coordinates, which for a scroll
    /// view (the pages) include the content offset at the last hover; once a Command-scroll zoom moved the offset, the
    /// next events zoomed about a point that was no longer under the pointer (up to 322 pt off in one gesture).
    private static var hoverPoint = CGPoint.zero
    /// The pointer in `target.pointerView`'s coordinates now.
    private static func point(in target: PointerZoomTarget) -> CGPoint {
        target.pointerView.convert(hoverPoint, from: nil)
    }
    private static var installed = false
    /// A trackpad scroll that began with Command or Option held zooms to its end and through its momentum, even when
    /// the key is let go in between.
    private static var zoomGesture = false
    private static var monitor: AnyObject?

    // MARK: One zoom step per display frame

    /// Pinch zoom on the Mac was jittery. On the iPad UIKit hands a frame's
    /// touches to the pinch once, before that frame's commit, so the zoom moves once per display frame. On the Mac a
    /// trackpad sends its pinch (magnify) events at about the display's rate but out of phase with it, and UIKit
    /// applies each one when it arrives, between two frames: on a 120 Hz panel the display link then skipped about one
    /// frame in five during a pinch, with the main thread idle (a Mac, real window-server events, ZoomTrace).
    /// So pinch events are held here and handed on together at the start of the next display frame (same build, 120 Hz
    /// pinch events: frames longer than one refresh 22.1 per 100 before, 4.6 after). Command-scroll zoom stays per event:
    /// adding its steps up per frame did not help (7.3 and 9.9 per 100). `-NibMagnifyPerFrame NO` keeps the old delivery.
    static let perFrame: Bool = {
        #if targetEnvironment(macCatalyst)
        // A launch argument arrives as the string "NO"; `bool(forKey:)` reads both forms.
        return UserDefaults.standard.object(forKey: "NibMagnifyPerFrame") == nil || UserDefaults.standard.bool(forKey: "NibMagnifyPerFrame")
        #else
        return false
        #endif
    }()
    /// Gesture events held for the next frame, in arrival order.
    private static var held: [NSObject] = []
    /// Counts releases, so the 50 ms fallback releases only the batch it was armed for.
    private static var heldBatch = 0
    /// True while the held events go back through AppKit (the monitor lets them pass).
    private static var releasing = false
    private static var frameLink: CADisplayLink?
    private static var idleFrames = 0
    #if DEBUG
    /// Per gesture: events seen and the most handed on in one frame (`[magnify]` log line at the gesture's end).
    private static var heldCount = 0, mostInFrame = 0, doubled = 0
    #endif

    /// Tracks the pointer over `target` (call once per surface, at its creation).
    static func track(_ target: PointerZoomTarget) {
        #if targetEnvironment(macCatalyst)
        install()
        let tracker = HoverTracker(target: target)
        let hover = UIHoverGestureRecognizer(target: tracker, action: #selector(HoverTracker.hovered(_:)))
        hover.name = "pointer.zoom.hover"
        target.pointerView.addGestureRecognizer(hover)
        // The recogniser does not keep its target: the view does.
        objc_setAssociatedObject(target.pointerView, &HoverTracker.key, tracker, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        #endif
    }

    /// `point`: window coordinates.
    fileprivate static func hover(_ target: PointerZoomTarget, at point: CGPoint, inside: Bool) {
        if inside {
            hovered = target
            hoverPoint = point
        } else if hovered === target {
            hovered = nil
        }
    }

    // NSEvent values (AppKit headers): types, masks, modifier flags, phases.
    private static let scrollWheel: UInt = 22, smartMagnify: UInt = 32, magnify: UInt = 30, gesture: UInt = 29
    private static let beginGesture: UInt = 19, endGesture: UInt = 20
    private static let maskScrollWheel: UInt64 = 1 << 22, maskSmartMagnify: UInt64 = 1 << 32, maskMagnify: UInt64 = 1 << 30
    private static let maskGesture: UInt64 = 1 << 29, maskBeginGesture: UInt64 = 1 << 19, maskEndGesture: UInt64 = 1 << 20
    private static let command: UInt = 1 << 20, option: UInt = 1 << 19
    private static let phaseBegan: UInt = 1, phaseEnded: UInt = 8, phaseCancelled: UInt = 16, phaseMayBegin: UInt = 32

    private static func install() {
        #if targetEnvironment(macCatalyst)
        guard !installed else { return }
        installed = true
        typealias Handler = @convention(block) (NSObject) -> NSObject?
        typealias Add = @convention(c) (AnyClass, Selector, UInt64, Handler) -> AnyObject?
        let sel = NSSelectorFromString("addLocalMonitorForEventsMatchingMask:handler:")
        guard let cls = NSClassFromString("NSEvent"), let method = class_getClassMethod(cls, sel) else { return }
        let add = unsafeBitCast(method_getImplementation(method), to: Add.self)
        let handler: Handler = { event in
            // AppKit calls local monitors on the main thread.
            nonisolated(unsafe) let e = event
            let used = MainActor.assumeIsolated { hold(e) || handle(e) }
            return used ? nil : event
        }
        var mask = maskScrollWheel | maskSmartMagnify
        if perFrame { mask |= maskMagnify | maskGesture | maskBeginGesture | maskEndGesture }
        monitor = add(cls, sel, mask, handler)
        #endif
    }

    /// A pinch event (or a gesture event behind one already held, so the order stays) is held for the next frame.
    private static func hold(_ event: NSObject) -> Bool {
        guard perFrame, !releasing else { return false }
        let type = (event.value(forKey: "type") as? UInt) ?? 0
        guard type == magnify || (!held.isEmpty && [gesture, beginGesture, endGesture].contains(type)) else { return false }
        held.append(event)
        #if DEBUG
        if type == magnify { heldCount += 1 }
        #endif
        if held.count == 1 {
            // No display frame within 50 ms (the window hidden or its display asleep mid-gesture): the events go
            // on anyway, so a pinch never stays open.
            let batch = heldBatch
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                MainActor.assumeIsolated { if heldBatch == batch { releaseHeld() } }
            }
        }
        startFrames()
        return true
    }

    private static func startFrames() {
        idleFrames = 0
        guard frameLink == nil else { return }
        let link = CADisplayLink(target: FrameTicker.shared, selector: #selector(FrameTicker.tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        frameLink = link
    }

    /// The start of a display frame: the held pinch events go to UIKit together; the link stops after 30 idle frames.
    fileprivate static func frame() {
        if !held.isEmpty { releaseHeld() }
        idleFrames += 1
        if idleFrames > 30 {
            frameLink?.invalidate()
            frameLink = nil
        }
    }

    /// The held events go back through AppKit, in their order, to UIKit's pinch.
    private static func releaseHeld() {
        guard !held.isEmpty else { return }
        heldBatch &+= 1
        let events = held
        held = []
        idleFrames = 0
        #if DEBUG
        let pinches = events.filter { (($0.value(forKey: "type") as? UInt) ?? 0) == magnify }
        mostInFrame = max(mostInFrame, pinches.count)
        if pinches.count > 1 { doubled += 1 }
        #endif
        if let app = NSClassFromString("NSApplication")?.value(forKey: "sharedApplication") as? NSObject {
            releasing = true
            let send = NSSelectorFromString("sendEvent:")
            for e in events { _ = app.perform(send, with: e) }
            releasing = false
        }
        #if DEBUG
        // `phase` only on the pinch events themselves (AppKit raises for it on some other event types).
        if pinches.contains(where: { (($0.value(forKey: "phase") as? UInt) ?? 0) & (phaseEnded | phaseCancelled) != 0 }) {
            NSLog("[magnify] held %d, frames with more than one %d, most in one frame %d", heldCount, doubled, mostInFrame)
            heldCount = 0; mostInFrame = 0; doubled = 0
        }
        #endif
    }

    /// True when the event was used (AppKit then drops it).
    private static func handle(_ event: NSObject) -> Bool {
        guard let target = hovered, target.pointerView.window != nil, target.acceptsPointerZoom else { return false }
        let type = (event.value(forKey: "type") as? UInt) ?? 0
        if type == smartMagnify {
            target.smartZoom(at: point(in: target))
            return true
        }
        guard type == scrollWheel else { return false }
        let flags = (event.value(forKey: "modifierFlags") as? UInt) ?? 0
        let phase = (event.value(forKey: "phase") as? UInt) ?? 0
        let momentum = (event.value(forKey: "momentumPhase") as? UInt) ?? 0
        let precise = (event.value(forKey: "hasPreciseScrollingDeltas") as? Bool) ?? false
        let dy = CGFloat((event.value(forKey: "scrollingDeltaY") as? Double) ?? 0)
        let dx = CGFloat((event.value(forKey: "scrollingDeltaX") as? Double) ?? 0)
        let modified = flags & (command | option) != 0
        if phase == phaseBegan || phase == phaseMayBegin { zoomGesture = modified }
        if momentum != 0 {
            // A zoom's momentum: dropped (the zoom stops when the fingers lift); a scroll's goes to the scroll view.
            if zoomGesture, momentum == phaseEnded || momentum == phaseCancelled { zoomGesture = false; return true }
            return zoomGesture
        }
        if phase != 0 {
            // A trackpad or Magic Mouse gesture: zoom while it began modified.
            guard zoomGesture else { return false }
            if dy != 0 { target.pointerZoom(by: PointerZoom.factor(deltaY: dy, precise: precise), at: point(in: target)) }
            return true
        }
        // No phase: a mouse wheel notch.
        if modified {
            target.pointerZoom(by: PointerZoom.factor(deltaY: dy != 0 ? dy : dx, precise: precise), at: point(in: target))
            return true
        }
        guard !precise else { return false }
        let delta = dy != 0 ? dy : dx
        let time = (event.value(forKey: "timestamp") as? Double) ?? ProcessInfo.processInfo.systemUptime
        return target.wheelNotch(delta: delta, at: time)
    }
}

private final class FrameTicker: NSObject {
    static let shared = FrameTicker()
    @MainActor @objc func tick() { MacPointerEvents.frame() }
}

private final class HoverTracker: NSObject {
    nonisolated(unsafe) static var key = 0
    weak var target: PointerZoomTarget?

    init(target: PointerZoomTarget) { self.target = target }

    @MainActor @objc func hovered(_ g: UIHoverGestureRecognizer) {
        guard let target else { return }
        let inside = g.state == .began || g.state == .changed
        MacPointerEvents.hover(target, at: g.location(in: nil), inside: inside)
    }
}
