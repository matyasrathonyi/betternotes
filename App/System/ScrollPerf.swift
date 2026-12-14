import UIKit
import NibPerf

/// Always-on `scroll` field event (NIB_INK builds: Debug and the field install; no launch flag), one per finger drag of
/// the page stack.
///
/// Why: the black-box bench (iPad Pro 11 M4) found Nib's pages start moving 260 to 370 ms late under
/// an injected two-finger drag, and a quick 300 ms swipe barely moved them.
/// The bench cannot tell whether the touches reached Nib late, the pan was recognised late, or the first move was drawn
/// late. This event times each step from inside the app, from the first finger of the gesture landing on the pages:
///
/// - `downToMoveMs`: to the first touch move UIKit delivered (`moves` counts touch moves until the content moved).
/// - `downToPanMs`: to the scroll view's pan beginning (`scrollViewWillBeginDragging`).
/// - `downToScrollMs`: to the first content offset change of the drag (the page moved).
/// - `fingers`: touches down when the pan began. `dragMs`: pan began to lift; `distance` (pt) the drag moved the
///   content; `velocity` (pt/s, vertical) handed to the deceleration at the lift; `decelMs` deceleration to rest.
/// - `end`: `rest` (came to rest), `replaced` (a new drag began first), `timeout` (10 s after the first touch).
///
/// Cost: a few stored Doubles and an Int per touch event on the pages; nothing on the pen or ink frame path.
@MainActor
enum ScrollPerf {
    private struct Run {
        var down: CFTimeInterval
        var firstMove: CFTimeInterval?
        var moves = 0
        var pan: CFTimeInterval?
        var fingers = 0
        var startOffset: CGPoint?
        var scroll: CFTimeInterval?
        var lift: CFTimeInterval?
        var velocity: CGFloat?
        var lastOffset: CGPoint?
    }

    /// The gesture being timed: from its first touch until it rests.
    private static var run: Run?
    /// Touches since the first one of this gesture went down, before a pan began (nil: no gesture down).
    private static var pending: Run?
    private static var generation = 0
    private static var debugLog: [String] = []
    /// Test hook command `scrollperf?`: this launch's last scroll events as JSON, joined by " | ".
    static var debugEvents: String { debugLog.isEmpty ? "none" : debugLog.joined(separator: " | ") }

    /// The first finger of a gesture landed on the pages (`timestamp`: the touch's, on CACurrentMediaTime's clock).
    static func firstTouchDown(at timestamp: TimeInterval) {
        guard FieldPerf.isOn else { return }
        AXSnapshotProbe.install()
        pending = Run(down: timestamp)
    }

    /// Touches moved on the pages.
    static func touchesMoved(at timestamp: TimeInterval) {
        guard pending != nil || (run != nil && run?.scroll == nil && run?.lift == nil) else { return }
        if pending != nil {
            if pending?.firstMove == nil { pending?.firstMove = timestamp }
            pending?.moves += 1
        } else {
            if run?.firstMove == nil { run?.firstMove = timestamp }
            run?.moves += 1
        }
    }

    /// Every touch on the pages lifted: a gesture that never panned is not a scroll.
    static func allUp() {
        pending = nil
    }

    /// The scroll view's pan began (`scrollViewWillBeginDragging`).
    static func panBegan(offset: CGPoint, fingers: Int) {
        guard FieldPerf.isOn else { return }
        if run != nil { finish("replaced") }
        var r = pending ?? Run(down: CACurrentMediaTime())
        pending = nil
        r.pan = CACurrentMediaTime()
        r.fingers = fingers
        r.startOffset = offset
        r.lastOffset = offset
        run = r
        generation += 1
        let g = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
            MainActor.assumeIsolated { if generation == g, run != nil { finish("timeout") } }
        }
    }

    /// The content offset changed (`scrollViewDidScroll`) while a timed drag runs.
    static func scrolled(offset: CGPoint) {
        guard let r = run else { return }
        if r.scroll == nil, let s = r.startOffset, abs(offset.y - s.y) > 0.01 || abs(offset.x - s.x) > 0.01 {
            run?.scroll = CACurrentMediaTime()
        }
        run?.lastOffset = offset
    }

    /// The fingers lifted (`scrollViewWillEndDragging`): `velocity` in points per millisecond, UIKit's unit.
    static func lifted(velocity: CGPoint) {
        guard run != nil, run?.lift == nil else { return }
        run?.lift = CACurrentMediaTime()
        run?.velocity = velocity.y * 1000
    }

    /// The drag came to rest (end of dragging without deceleration, or end of deceleration).
    static func rested() {
        guard run != nil else { return }
        if run?.lift == nil { run?.lift = CACurrentMediaTime() }
        finish("rest")
    }

    private static func finish(_ end: String) {
        guard let r = run else { return }
        run = nil
        generation += 1
        let now = CACurrentMediaTime()
        let ms = { (a: CFTimeInterval?, b: CFTimeInterval?) -> Any? in
            guard let a, let b else { return nil }
            return ActionTimeline.json((b - a) * 1000)
        }
        var f: [String: Any] = ["end": end, "moves": r.moves, "fingers": r.fingers]
        f["downToMoveMs"] = ms(r.down, r.firstMove)
        f["downToPanMs"] = ms(r.down, r.pan)
        f["downToScrollMs"] = ms(r.down, r.scroll)
        f["dragMs"] = ms(r.pan, r.lift)
        f["decelMs"] = ms(r.lift, now)
        if let v = r.velocity { f["velocity"] = ActionTimeline.json(Double(v)) }
        if let a = r.startOffset, let b = r.lastOffset {
            f["distance"] = ActionTimeline.json(Double(hypot(b.x - a.x, b.y - a.y)))
        }
        let ax = AXSnapshotProbe.before(r.down)
        if ax.count > 0 { f["axBefore"] = ax.count; f["axBeforeMs"] = ActionTimeline.json(ax.ms) }
        FieldPerf.emit("scroll", f)
        #if NIB_INK
        #if DEBUG
        // Test hook only: absolute times (CACurrentMediaTime) to line the app's steps up with a test runner's clock.
        f["absDown"] = r.down
        if let p = r.pan { f["absPan"] = p }
        if let s = r.scroll { f["absScroll"] = s }
        if let m = r.firstMove { f["absMove"] = m }
        #endif
        if let d = InkSafeJSON.data(f) {
            debugLog.append(String(decoding: d, as: UTF8.self))
            if debugLog.count > 8 { debugLog.removeFirst() }
        }
        #endif
    }
}
