import SwiftUI
import UIKit

/// The one place Nib's own animation timings live. Animations are fast
/// everywhere, so each token sits under the target for its kind (in brackets): every curve is
/// a quick ease-out, never a bounce. Only timing lives here: no call site changes what it animates or where things end up.
/// System presentations Nib cannot time (UIKit sheets, menus, popovers, UIScrollView's own zoom and
/// scroll) keep the system's timing.
enum NibMotion {
    /// Small control feedback: a fade in, a colour change, a lifted tab (0.12 s).
    static let control: TimeInterval = 0.10
    /// Popovers, panels, sub-bars, toasts, coach tips, rows that expand (0.18 s).
    static let panel: TimeInterval = 0.14
    /// Sidebars and pages that slide in inside a sheet (0.22 s).
    static let sidebar: TimeInterval = 0.18
    /// Board zoom steps and page zoom transitions (0.25 s).
    static let zoom: TimeInterval = 0.20
    /// A transient indicator (page number pill, ruler angle) fading away after its hold.
    static let fadeAway: TimeInterval = 0.25
    /// A view cross-fading in place to another look: an onboarding drawing's finished state over its animation, Reduce
    /// Motion's panel page and onboarding screen changes (these were literal 0.2 s).
    static let dissolve: TimeInterval = 0.2
    /// A study card turning over (a 3D turn reads better slightly longer than a slide).
    static let flip: TimeInterval = 0.25

    /// The page column scrolling to a page that was just added (Add Page, Pull to Add Page), on
    /// `landing`. 0.2 s, for quicker editor motion.
    static let pageLand: TimeInterval = 0.2
    /// The column moving to a page added from Add Page (the panel's template cards, the toolbar shortcut, the menus):
    /// shorter than `pageLand`, so the new page is at rest sooner. Undo: set it back to
    /// `pageLand`.
    static let addPageLand: TimeInterval = 0.15
    /// Pages sidebar: the page shifting over (ease-out). 0.18 s:
    /// at 0.24 s the page landed 40 ms after the 0.2 s panel; the page leads.
    static let sidebarPage: TimeInterval = 0.18
    /// Pages sidebar: the 373 pt panel sliding in or out (S-curve).
    /// 0.2 s, for quicker editor motion.
    static let sidebarPanel: TimeInterval = 0.2
    /// Study card turning over in Practice.
    static let cardTurn: TimeInterval = 0.34
    /// Study card thrown to the back of the deck.
    static let cardDeal: TimeInterval = 0.48
    /// A progress thumb sliding to its new value.
    static let progress: TimeInterval = 0.13
    /// The card editor's Front / Back switch (a quicker turn than Practice's).
    static let cardEditorTurn: TimeInterval = 0.26

    // Toolbar motion.
    /// The tool row's selected tile and coloured icon cross-fading to another tool, on `pageShift`. It never
    /// slides.
    static let toolSelect: TimeInterval = 0.21
    /// The options bar sliding behind the tool row while the next tool's bar comes out from under it, both at
    /// once on UIKit's ease-out. 0.2 s,
    /// for quicker editor motion.
    static let subBarSlide: TimeInterval = 0.2
    /// The options bar changing in place (another writing tool, pen type, width or colour preset): its old look
    /// fades out over the new one on `pageShift`.
    static let subBarFade: TimeInterval = 0.21
    /// Reduce Motion: a bar fades where it stands instead of sliding.
    static let subBarDissolve: TimeInterval = 0.15

    /// The scroll-to-new-page curve: 27% after one frame, half way at about 80 ms, 90% at
    /// about 260 ms of 470.
    static let landing = UnitCurve(x1: 0.05, y1: 0.45, x2: 0.4, y2: 1)
    /// UIKit's ease-out (`.curveEaseOut`), for the snap zoom driven frame by frame.
    static let zoomCurve = UnitCurve(x1: 0, y1: 0, x2: 0.58, y2: 1)
    /// The sidebar panel's S-curve (1, 7, 16, 30, 49, ... 364, 370, 373 pt).
    static let panelSlide = UnitCurve(x1: 0.45, y1: 0, x2: 0.6, y2: 1)
    /// The page's quick ease-out under the sidebar (15, 35, 52, 66, 77, 85, 93% per frame).
    static let pageShift = UnitCurve(x1: 0.2, y1: 0.25, x2: 0.3, y2: 1)

    /// A cubic Bezier timing curve that can be evaluated (for display-link driven motion) or handed
    /// to UIKit.
    struct UnitCurve: Sendable {
        var x1: Double, y1: Double, x2: Double, y2: Double

        /// Progress (0 to 1) at time fraction `x` (0 to 1).
        func value(at x: Double) -> Double {
            guard x > 0 else { return 0 }
            guard x < 1 else { return 1 }
            var lo = 0.0, hi = 1.0, t = x
            for _ in 0..<30 {
                t = (lo + hi) / 2
                let bx = 3 * (1 - t) * (1 - t) * t * x1 + 3 * (1 - t) * t * t * x2 + t * t * t
                if bx < x { lo = t } else { hi = t }
            }
            return 3 * (1 - t) * (1 - t) * t * y1 + 3 * (1 - t) * t * t * y2 + t * t * t
        }

        var timing: UICubicTimingParameters {
            UICubicTimingParameters(controlPoint1: CGPoint(x: x1, y: y1), controlPoint2: CGPoint(x: x2, y: y2))
        }

        var animation: (TimeInterval) -> Animation {
            { d in .timingCurve(x1, y1, x2, y2, duration: d) }
        }
    }

    /// UIKit: `duration` on `curve`.
    @MainActor
    static func animate(_ duration: TimeInterval, curve: UnitCurve, animations: @escaping () -> Void,
                        completion: ((Bool) -> Void)? = nil) {
        let a = UIViewPropertyAnimator(duration: duration, timingParameters: curve.timing)
        a.addAnimations(animations)
        if let completion { a.addCompletion { completion($0 == .end) } }
        a.startAnimation()
    }

    /// Cross-fades `view` from how it shows now to how it shows after `change`: a picture of it, taken before
    /// the change, fades out over it on `curve`. For views whose changing parts sit on their own opaque surface
    /// (the options capsule, a sub-tool chip). A cross-fade that starts while another runs puts its picture under
    /// the running one, so what shows never jumps however fast the taps come; the picture takes no touches, so
    /// the view under it answers at once. Without a window (or for a hidden view) `change` just runs.
    @MainActor
    static func crossFade(_ view: UIView, duration: TimeInterval, curve: UnitCurve = pageShift, change: () -> Void) {
        guard duration > 0, view.window != nil, !view.isHidden, view.alpha > 0.01, !view.bounds.isEmpty,
              let superview = view.superview, let picture = view.snapshotView(afterScreenUpdates: false) else {
            change()
            return
        }
        picture.frame = view.frame
        picture.isUserInteractionEnabled = false
        picture.accessibilityElementsHidden = true
        picture.isAccessibilityElement = false
        superview.insertSubview(picture, aboveSubview: view)
        change()
        animate(duration, curve: curve, animations: { picture.alpha = 0 }, completion: { _ in picture.removeFromSuperview() })
    }

    /// The editor's full-screen cover: iOS 26's slide spring settles 600 ms after it starts (the field `cover` event's
    /// `startAnimMs`, on the simulator). Its container clock runs 2.75x, so the slide lasts about 220 ms (it was 2x,
    /// about 300 ms, which made library opens feel too slow). `-NibCoverSpeed 2` brings back the old pace,
    /// `-NibCoverSpeed 1` the system's.
    static let coverSpeed: Float = 2.75

    /// The cover clock in use: `coverSpeed`, or the launch argument `-NibCoverSpeed <x>` (any build; `1` turns the
    /// speed-up off, for paired runs of the cover experiment).
    #if DEBUG
    /// DEBUG `-NibCoverClockOld YES`: the speed-up's beginTime on the global clock, the older behaviour.
    static let coverClockOld = UserDefaults.standard.bool(forKey: "NibCoverClockOld")

    /// DEBUG `-NibClockLag <ms>`: the window's clock runs that far behind the global clock (as an ancestor clock after
    /// a return from the background may), set once before the first sped-up cover, to check the speed-up with it.
    static func applyDebugClockLag(to layer: CALayer?) {
        let ms = UserDefaults.standard.double(forKey: "NibClockLag")
        guard ms > 0, let layer, layer.timeOffset == 0 else { return }
        layer.timeOffset = -ms / 1000
    }
    #endif

    static let coverSpeedInUse: Float = {
        let v = UserDefaults.standard.double(forKey: "NibCoverSpeed")
        return v > 0 ? Float(v) : coverSpeed
    }()

    /// What every `animate` adds to its caller's options, so no animation blocks input: views keep taking touches while they move, and a new animation of the same property starts from
    /// where it shows now instead of jumping to the old one's end. A view that fades out on its way to removal turns
    /// its own `isUserInteractionEnabled` off when the fade starts.
    static let interruptible: UIView.AnimationOptions = [.allowUserInteraction, .beginFromCurrentState]

    /// UIKit: `duration` with a quick ease-out (or the curve `options` names), interruptible (`interruptible`).
    @MainActor
    static func animate(_ duration: TimeInterval, delay: TimeInterval = 0,
                        options: UIView.AnimationOptions = [],
                        animations: @escaping () -> Void, completion: ((Bool) -> Void)? = nil) {
        // The caller's curve when it names one (the curve options are a 4-bit field; a union with ease-out would turn
        // ease-in into linear), else the quick ease-out.
        let curveBits = UIView.AnimationOptions(rawValue: 0xF << 16)
        let curve: UIView.AnimationOptions = options.isDisjoint(with: curveBits) ? .curveEaseOut : []
        UIView.animate(withDuration: duration, delay: delay, options: options.union(interruptible).union(curve),
                       animations: animations, completion: completion)
    }

    // MARK: Floating UI

    /// Floating UI opening or closing (popovers, cards, palettes, panels that float over the page): a critically
    /// damped spring (no overshoot, no bounce) that is about settled after `duration`. The same length as a popover's
    /// open (`PopoverMotion.openDuration`), so similar motions read alike.
    static let float = Motion.spring(0.15)

    /// Reduce Motion: what moves gets there at once and only the fade animates, on this.
    static let reducedFade: TimeInterval = 0.15

    /// One timing for a `MotionHandle`: a cubic curve or a critically damped spring.
    struct Motion: Sendable {
        enum Kind: Sendable { case curve(UnitCurve), spring(damping: CGFloat) }
        var duration: TimeInterval
        var kind: Kind

        static func curve(_ duration: TimeInterval, _ curve: UnitCurve = pageShift) -> Motion {
            Motion(duration: duration, kind: .curve(curve))
        }

        /// `damping` 1 is critically damped: the fastest settle with no overshoot.
        static func spring(_ duration: TimeInterval, damping: CGFloat = 1) -> Motion {
            Motion(duration: duration, kind: .spring(damping: damping))
        }

        var timing: any UITimingCurveProvider {
            switch kind {
            case .curve(let c): return c.timing
            case .spring(let d): return UISpringTimingParameters(dampingRatio: d)
            }
        }
    }
}

/// A motion that can be turned around or replaced while it runs. Hold one per thing that
/// moves (a palette's open and close, a card's show and hide); each `run` starts from what shows now:
/// - A `run` while another is under way stops the old one where it shows (its completion gets `false`) and goes on
///   from there to the new end: a close tapped half way through an open shrinks back from half way, never jumps.
/// - `reverse()` sends the running motion back to its start on the same curve; its completion then gets `false`.
/// - The completion gets `true` only when the motion reached its end. Tear down (remove a view, hide it) only on
///   `true`: on `false` another motion owns the views now.
/// Reduce Motion: `moves` (frames, transforms) apply at once, and only `fades` (alpha, colours) animate, on
/// `NibMotion.reducedFade`.
/// Views keep taking touches while they move (`isUserInteractionEnabled` of the animator).
@MainActor
final class MotionHandle {
    private var animator: UIViewPropertyAnimator?
    /// Bumped by every `run`, so a stopped animator's completion knows it was replaced.
    private var generation = 0

    init() {}

    /// A motion is under way (started, not yet at its end or back at its start).
    var isRunning: Bool { animator?.state == .active }

    /// Whether the running motion is headed back to its start (`reverse()`).
    var isReversed: Bool { animator?.isReversed ?? false }

    /// How far the running motion is (0 to 1 of its time; 0 when none runs).
    var fraction: CGFloat { animator?.fractionComplete ?? 0 }

    /// Animates from what shows now to the state `moves` and `fades` set, on `motion`. A motion still running stops
    /// where it shows first (its completion gets `false`). `reduceMotion` defaults to the system setting.
    func run(_ motion: NibMotion.Motion = NibMotion.float,
             reduceMotion: Bool = UIAccessibility.isReduceMotionEnabled,
             moves: (() -> Void)? = nil, fades: (() -> Void)? = nil,
             completion: ((Bool) -> Void)? = nil) {
        stop()
        generation += 1
        let mine = generation
        let a: UIViewPropertyAnimator
        if reduceMotion {
            UIView.performWithoutAnimation { moves?() }
            a = UIViewPropertyAnimator(duration: NibMotion.reducedFade, curve: .easeOut)
            if let fades { a.addAnimations(fades) }
        } else {
            a = UIViewPropertyAnimator(duration: motion.duration, timingParameters: motion.timing)
            if let moves { a.addAnimations(moves) }
            if let fades { a.addAnimations(fades) }
        }
        a.isUserInteractionEnabled = true
        a.isInterruptible = true
        // An animator with no animations never runs its completion; give it one that changes nothing.
        if moves == nil || reduceMotion, fades == nil { a.addAnimations {} }
        a.addCompletion { [weak self] position in
            MainActor.assumeIsolated {
                guard let self else {
                    completion?(position == .end)
                    return
                }
                let replaced = mine != self.generation
                if !replaced { self.animator = nil }
                completion?(!replaced && position == .end)
            }
        }
        animator = a
        a.startAnimation()
    }

    /// Sends the running motion back to its start from where it shows, on the same curve. False when nothing runs
    /// (the caller then `run`s the opposite motion).
    @discardableResult
    func reverse() -> Bool {
        guard let a = animator, a.state == .active else { return false }
        a.isReversed.toggle()
        if !a.isRunning { a.startAnimation() }
        return true
    }

    /// Stops the running motion where it shows (its completion gets `false`).
    func stop() {
        guard let a = animator else { return }
        animator = nil
        generation += 1
        guard a.state == .active else { return }
        a.stopAnimation(false)
        a.finishAnimation(at: .current)
    }

    /// Jumps the running motion to its end (its completion gets `true`).
    func finish() {
        guard let a = animator, a.state == .active else { return }
        if a.isRunning { a.pauseAnimation() }
        a.isReversed = false
        a.stopAnimation(false)
        a.finishAnimation(at: .end)
    }
}

extension NibMotion {

    /// SwiftUI: `duration` with a quick ease-out.
    static func curve(_ duration: TimeInterval) -> Animation { .easeOut(duration: duration) }

    /// SwiftUI: a critically damped spring (no bounce) that settles in about `duration`.
    static func spring(_ duration: TimeInterval) -> Animation { .spring(duration: duration, bounce: 0) }
}
