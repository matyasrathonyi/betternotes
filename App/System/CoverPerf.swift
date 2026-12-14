import UIKit
import NibPerf

/// The touch-down of the last finger tap in a library window (`TapWitness`), for actions that a SwiftUI tap
/// fires on the lift (a library cover, `+ New`, a New panel row): the user's wait starts at the touch-down, and the
/// lift-to-action gap shows whether a gesture (the cover's drag) held the tap back. Field log only (NIB_INK builds).
@MainActor
enum TapClock {
    struct Touch {
        /// `UITouch.timestamp` of the touch-down and the lift (the `CACurrentMediaTime` clock).
        let down: CFTimeInterval
        let up: CFTimeInterval
    }

    private static var down: CFTimeInterval?
    private static var up: CFTimeInterval?
    /// Views whose touches are not watched (the editor's view: its canvas takes finger ink).
    private static let excluded = NSHashTable<UIView>.weakObjects()

    static func exclude(_ view: UIView) { excluded.add(view) }

    fileprivate static func isExcluded(_ view: UIView?) -> Bool {
        guard excluded.count > 0 else { return false }
        var v = view
        while let a = v {
            if excluded.contains(a) { return true }
            v = a.superview
        }
        return false
    }

    fileprivate static func began(at t: TimeInterval) {
        down = t
        up = nil
    }

    fileprivate static func ended(at t: TimeInterval) { up = t }

    /// The tap that fires an action now: its touch-down and lift, when that touch ended within 1 s and was down under
    /// 1.5 s (a longer hold is a drag or a menu). Taken once: a later action does not reuse it. Nil for an action with
    /// no such touch (keyboard, a scripted call, Handoff).
    static func take(now: CFTimeInterval = CACurrentMediaTime()) -> Touch? {
        defer { down = nil; up = nil }
        guard let d = down, let u = up, d <= u, u <= now, now - u < 1, u - d < 1.5 else { return nil }
        return Touch(down: d, up: u)
    }

    /// Puts a witness on every window that becomes key (library windows and their popovers). Once, at launch.
    static func install() {
        guard FieldPerf.isOn, !installed else { return }
        installed = true
        NotificationCenter.default.addObserver(forName: UIWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
            nonisolated(unsafe) let window = note.object as? UIWindow
            MainActor.assumeIsolated {
                guard let w = window, !(w.gestureRecognizers ?? []).contains(where: { $0 is TapWitness }) else { return }
                w.addGestureRecognizer(TapWitness())
            }
        }
    }

    private static var installed = false
}

/// Notes the touch-down and lift of finger touches in a window (`TapClock`) and never recognizes: it cannot delay,
/// cancel or win against any control or gesture. It receives no Pencil touch and nothing inside an editor (the editor's
/// view is excluded), so the pen and finger ink paths never meet it.
final class TapWitness: UIGestureRecognizer, UIGestureRecognizerDelegate {
    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if let t = touches.first { TapClock.began(at: t.timestamp) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if let t = touches.first { TapClock.ended(at: t.timestamp) }
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = .failed
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard touch.type == .direct else { return false }
        return !TapClock.isExcluded(touch.view)
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer) -> Bool { false }
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { false }
}

/// The field log's `cover` event: the editor's full-screen cover from `viewWillAppear` to its
/// end, standalone, so it survives the open or create that presented it completing first (an open ends on its page,
/// usually before the slide does). Records the cover's clock (the speed-up applied, the container layer's speed) and
/// the animations running on the way up from the editor's view, at the frame after the start and at the end.
@MainActor
enum CoverPerf {
    private static var current: ActionTimeline?
    private static var generation = 0
    private static weak var view: UIView?
    private static weak var container: CALayer?

    /// The cover starts to appear (`viewWillAppear`). `speed`: the clock speed-up applied (1: none), `animated`: the
    /// presentation slides.
    /// `window`: the presenting window's layer, for the clock lags when there is no animated container.
    static func willAppear(_ v: UIView, container c: CALayer?, animated: Bool, window: CALayer? = nil,
                           speed: Float, tabs: Int) {
        guard FieldPerf.isOn else { return }
        finish(.replaced)
        let now = CACurrentMediaTime()
        let kind = animated ? "slide" : "instant"
        var t = ActionTimeline(action: "cover", kind: kind, start: now, ends: ["didAppear"])
        t.set("speed", Double(speed))
        t.set("tabs", Double(tabs))
        if let c { t.set("containerSpeed", Double(c.speed)) }
        // How far the container's parent clock is behind the global clock (ms; 0 normally). The speed-up's beginTime is
        // in the parent's time: a parent that lags would hold the slide back by that much.
        // Without an animated container (an open's own motion): the window's clock, where the cover will be.
        if let parent = c?.superlayer ?? window { t.set("parentLagMs", ((now - parent.convertTime(now, from: nil)) * 1000).rounded()) }
        // The top layer (the window's): its own clock against the global one.
        var top = c ?? window ?? v.layer
        while let up = top.superlayer { top = up }
        t.set("windowLagMs", ((now - top.convertTime(now, from: nil)) * 1000).rounded())
        if let since = FieldPerf.actionAge(now: now) { t.set("actionMs", since.rounded()) }
        current = t
        view = v
        container = c
        generation += 1
        let g = generation
        // Animations are added after viewWillAppear, in the same pass: read them on the next frame.
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard generation == g else { return }
                record("start")
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            MainActor.assumeIsolated { if generation == g { record("at500") } }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            MainActor.assumeIsolated { if generation == g { finish(.timeout) } }
        }
    }

    /// The animated presentation's transition completion will run: the event waits for it too.
    static func expectTransitionEnd() { current?.expect(["transitionEnd"]) }

    /// The presentation's transition completion ran (animated covers).
    static func transitionEnded() { mark("transitionEnd") }

    /// A number on the cover event (`n.<name>`).
    static func note(_ name: String, _ value: Double) { current?.set(name, value) }

    static func didAppear() {
        guard current != nil else { return }
        record("end")
        mark("didAppear")
    }

    /// The open or create in flight drew its first paper tile (`FieldPerf`).
    static func firstTile() {
        guard current?.has("firstTile") == false else { return }
        mark("firstTile")
    }

    private static func mark(_ step: String) {
        guard current != nil else { return }
        _ = current?.mark(step, at: CACurrentMediaTime())
        if current?.isComplete == true { finish(.complete) }
    }

    /// `<prefix>Anims` (animations on the editor's view and its ancestors), `<prefix>AnimMs` (the longest one's
    /// duration, a spring's settling time, -1 for a repeating one), `<prefix>Speed` (product of layer speeds up).
    private static func record(_ prefix: String) {
        guard current != nil, let v = view else { return }
        var count = 0
        var longest = 0.0
        var speed: Float = 1
        var layer: CALayer? = v.layer
        while let l = layer {
            speed *= l.speed
            for key in l.animationKeys() ?? [] {
                guard let a = l.animation(forKey: key) else { continue }
                count += 1
                var d = a.duration
                if let s = a as? CASpringAnimation { d = max(d, s.settlingDuration) }
                if a.repeatCount > 1 || a.repeatDuration > 0 { d = .infinity }
                longest = max(longest, d)
            }
            layer = l.superlayer
        }
        current?.set(prefix + "Anims", Double(count))
        current?.set(prefix + "AnimMs", longest.isInfinite ? -1 : (longest * 1000).rounded())
        current?.set(prefix + "Speed", Double(speed))
        if let c = container { current?.set(prefix + "ContainerSpeed", Double(c.speed)) }
    }

    private static func finish(_ end: ActionTimeline.End) {
        guard let c = current else { return }
        if end == .timeout { record("end") }
        current = nil
        generation += 1
        let now = CACurrentMediaTime()
        FieldPerf.emit("perf", c.fields(endedAt: now, end: end))
        Perf.record("field.cover.\(c.kind)", c.total(endedAt: now))
    }
}
