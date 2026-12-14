import UIKit
import NibPerf

/// The field log's `menu` action: from the tap that opens a popover menu to the first frame
/// that shows it with its content laid out. Always on with the other `perf` events (NIB_INK builds), one event per
/// menu shown. Its own timeline, so a menu opened while an open or a page action still waits for its page does not
/// end that action.
///
/// Steps (ms since the tap): `present` (the present call starts: everything before it is the tap's own work),
/// `presented` (the call returned), `laidOut` (the popover's surface laid out with its content), `frame` (the next
/// display frame began: the one that shows it), `filled` (content that fills in after presenting, such as template
/// thumbnails, is in; only for menus that have some). `n.first` is 1 for the first show of that kind in a launch.
@MainActor
enum MenuPerf {
    private static var current: ActionTimeline?
    private static var generation = 0
    private static var shownKinds = Set<String>()
    private static var link: CADisplayLink?
    private static let ticker = Ticker()
    /// Fills that must come in before the event is written (counted down by `filled`).
    private static var pendingFills = 0

    /// The tap that opens the menu `kind` (`penType`, `tabMenu`, `addPage`, ...). A menu presented with no tap mark
    /// before it starts at its present call instead (`presenting`).
    static func tap(_ kind: String) {
        guard FieldPerf.isOn else { return }
        start(kind, at: CACurrentMediaTime())
    }

    /// A menu opened by a finger tap that fired on its lift (`TapClock`): it starts at the touch-down, with
    /// `touchDown` (0), `touchUp` and `tap` (the action) marked. Without a touch, as `tap`.
    static func tap(_ kind: String, touch: TapClock.Touch?) {
        guard FieldPerf.isOn else { return }
        guard let touch else { return tap(kind) }
        start(kind, at: touch.down)
        _ = current?.mark("touchDown", at: touch.down)
        _ = current?.mark("touchUp", at: touch.up)
        _ = current?.mark("tap", at: CACurrentMediaTime())
    }

    private static func start(_ kind: String, at time: CFTimeInterval) {
        finish(.replaced)
        current = ActionTimeline(action: "menu", kind: kind, start: time, ends: ["frame"])
        pendingFills = 0
        if !shownKinds.contains(kind) {
            shownKinds.insert(kind)
            current?.set("first", 1)
        }
        generation += 1
        let g = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            MainActor.assumeIsolated { if generation == g { finish(.timeout) } }
        }
    }

    /// `PopoverMotion.present` is about to present one of Nib's popovers.
    static func presenting(_ controller: UIViewController) {
        guard FieldPerf.isOn else { return }
        if current == nil || current?.has("present") == true { start(kind(of: controller), at: CACurrentMediaTime()) }
        mark("present")
    }

    static func presented() { mark("presented") }

    /// The popover's surface is laid out with its content: the next frame shows it.
    static func laidOut() {
        guard FieldPerf.isOn, current != nil, current?.has("laidOut") == false else { return }
        mark("laidOut")
        guard link == nil else { return }
        let l = CADisplayLink(target: ticker, selector: #selector(Ticker.tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }

    /// Content the menu fills in after presenting: `expectFill` when it starts (before `laidOut`), `filled` when it
    /// is in. The event waits for all of them (or the 5 s timeout).
    static func expectFill() {
        guard FieldPerf.isOn, current != nil else { return }
        pendingFills += 1
        current?.expect(["filled"])
    }

    /// The token of the menu in flight, for a fill that comes in later (`filled(token:)`).
    static var token: Int { generation }

    static func filled(token: Int) {
        guard FieldPerf.isOn, token == generation, current != nil else { return }
        pendingFills -= 1
        if pendingFills <= 0 { mark("filled") }
    }

    /// A fill that was ready at once (a cached thumbnail): counted, not waited for.
    static func filledAtOnce() {
        guard FieldPerf.isOn else { return }
        current?.add("cachedFills")
    }

    private static func mark(_ step: String) {
        guard current != nil else { return }
        _ = current?.mark(step, at: CACurrentMediaTime())
        if current?.isComplete == true { finish(.complete) }
    }

    private static func finish(_ end: ActionTimeline.End) {
        link?.invalidate()
        link = nil
        guard let c = current else { return }
        current = nil
        generation += 1
        let now = CACurrentMediaTime()
        FieldPerf.emit("perf", c.fields(endedAt: now, end: end))
        Perf.record("field.menu.\(c.kind)", c.total(endedAt: now))
    }

    fileprivate static func tick() {
        link?.invalidate()
        link = nil
        #if DEBUG
        if let kind = current?.kind { LongAnimations.log(kind) }
        #endif
        mark("frame")
    }

    final class Ticker: NSObject {
        @objc func tick(_ link: CADisplayLink) {
            MainActor.assumeIsolated { MenuPerf.tick() }
        }
    }

    /// The menu's kind from its root controller's accessibility identifier or class name.
    private static func kind(of controller: UIViewController) -> String {
        let root = (controller as? UINavigationController)?.viewControllers.first ?? controller
        if let id = root.viewIfLoaded?.accessibilityIdentifier, !id.isEmpty { return id }
        return String(describing: type(of: root))
    }
}

#if DEBUG
/// DEBUG: animations of over 0.5 s in the key window at the frame that shows a menu (what holds a presentation's
/// transaction open for seconds), logged as `[NibPerf] menu.anim <kind> <layer> <key> <ms>`.
@MainActor
enum LongAnimations {
    static func log(_ kind: String) {
        guard let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first
        else { return }
        var found = 0
        func walk(_ layer: CALayer, depth: Int) {
            guard found < 12, depth < 60 else { return }
            for key in layer.animationKeys() ?? [] {
                guard let a = layer.animation(forKey: key) else { continue }
                var d = a.duration
                if let s = a as? CASpringAnimation { d = max(d, s.settlingDuration) }
                let repeats = a.repeatCount > 1 || a.repeatDuration > 0
                guard d > 0.5 || repeats else { continue }
                found += 1
                let owner = (layer.delegate as? UIView).map { String(describing: type(of: $0)) } ?? String(describing: type(of: layer))
                NSLog("[NibPerf] menu.anim %@ %@ %@ %.0f ms repeat %.1f", kind, owner, key, d * 1000, a.repeatCount)
            }
            layer.sublayers?.forEach { walk($0, depth: depth + 1) }
        }
        walk(window.layer, depth: 0)
    }
}
#endif
