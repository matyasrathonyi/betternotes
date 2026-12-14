import UIKit

/// Nib's popovers (`PopoverPage.popover`, `PanelPopover.present`; every one whose delegate is
/// `PopoverInstantDismiss`) are system popovers, and UIKit's popover animation cannot be timed. So they are presented
/// without it and grow in here: from 90 % at the side that faces their button (the arrow) to full size, fading in, on
/// one short spring (`openDuration`, little overshoot). The presentation itself is over at once, so the popover's
/// controls take touches from the first frame, while it still grows. Closing never waits either: the popover goes
/// at once and a picture of it fades out over it (`closeDuration`), so the next popover (a tap on another button)
/// opens straight away, and a row's action runs at once instead of after UIKit's close.
///
/// DEBUG `-NibPopoverSystemMotion` brings back UIKit's animations (open and the animated closes), for before and after
/// numbers from one binary; the `popmotion` debug verb reads the last open and close.
@MainActor
enum PopoverMotion {
    /// The open spring's length and damping (overshoot under 1 %), and the scale it grows from.
    static let openDuration: TimeInterval = 0.15
    static let openDamping: CGFloat = 0.86
    static let openScale: CGFloat = 0.9
    /// The closing picture's fade (faster than the open).
    static let closeDuration: TimeInterval = 0.09

    #if DEBUG
    static let systemMotion = ProcessInfo.processInfo.arguments.contains("-NibPopoverSystemMotion")
    #else
    static let systemMotion = false
    #endif

    /// One of Nib's popovers (the kind this file times).
    static func isNibPopover(_ controller: UIViewController) -> Bool {
        controller.modalPresentationStyle == .popover
            && controller.popoverPresentationController?.delegate is PopoverInstantDismiss
    }

    /// Presents `controller` on `presenter`: one of Nib's popovers with this file's motion, anything else as before
    /// (UIKit's animated presentation). A popover still closing over `presenter` (the tap on another button that
    /// closed it) is let go first, so the new one never fails to present behind it.
    static func present(_ controller: UIViewController, on presenter: UIViewController, completion: (() -> Void)? = nil) {
        guard isNibPopover(controller) else {
            presenter.present(controller, animated: true, completion: completion)
            return
        }
        if let closing = presenter.presentedViewController, closing.isBeingDismissed,
           let coordinator = presenter.transitionCoordinator {
            coordinator.animate(alongsideTransition: nil) { _ in
                MainActor.assumeIsolated {
                    guard presenter.presentedViewController == nil else { return }
                    present(controller, on: presenter, completion: completion)
                }
            }
            return
        }
        let start = CACurrentMediaTime()
        MenuPerf.presenting(controller)
        #if DEBUG
        let label = probeLabel(controller)
        #endif
        guard !systemMotion else {
            presenter.present(controller, animated: true) {
                #if DEBUG
                Probe.open = .init(label: label, presentMs: Probe.presentMs, settledMs: (CACurrentMediaTime() - start) * 1000,
                                   animMs: Probe.lastAnimMs, system: true)
                #endif
                completion?()
            }
            MenuPerf.presented()
            MenuPerf.laidOut()
            #if DEBUG
            Probe.presentMs = (CACurrentMediaTime() - start) * 1000
            // UIKit's own animations, read from the popover's layers once they are added (next turn of the run loop).
            DispatchQueue.main.async { Probe.lastAnimMs = Probe.longestAnimation(in: controller) }
            #endif
            return
        }
        // UIKit may add the popover's views later in this turn of the run loop (no container yet when `present`
        // returns). On board Add, growing in from the completion was too late. A popover dims the tint behind
        // it with 0.2 s animators even when it is not animated, and the completion waits for them, so the panel was on
        // screen at full size for about 250 ms (the field log's `laidOut`, 245 to 263 ms on every board Add open) and
        // then blinked out and grew in. Now it grows in just before the first frame that shows it (`beforeCommit`), and
        // the completion is only the fallback.
        var grown = false
        let grow = {
            guard !grown, surface(of: controller) != nil else { return }
            grown = true
            growIn(controller, start: start)
        }
        presenter.present(controller, animated: false) {
            if !grown {
                grown = true
                growIn(controller, start: start)  // also with no surface: it marks the menu laid out
            }
            completion?()
        }
        MenuPerf.presented()
        #if DEBUG
        Probe.presentMs = (CACurrentMediaTime() - start) * 1000
        Probe.early = false
        #endif
        grow()
        if !grown { beforeCommit(grown: { grown }, grow) }
        #if DEBUG
        // Whether a frame showed the popover before it grew in (a blink): checked right after each commit until it grew.
        afterCommit(until: { grown }) { if !grown, surface(of: controller) != nil { Probe.early = true } }
        #endif
    }

    /// Runs `grow` just before Core Animation's commit of this and the next few turns of the run loop (its layout and
    /// the frame it renders), until `grown` says it ran.
    private static func beforeCommit(grown: @escaping () -> Bool, _ grow: @escaping () -> Void) {
        var turns = 0
        // Core Animation commits in a before-waiting observer of order 2000000; this one runs just before it.
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 1_999_000) { o, _ in
            MainActor.assumeIsolated {
                grow()
                turns += 1
                if grown() || turns > 3 { CFRunLoopRemoveObserver(CFRunLoopGetMain(), o, .commonModes) }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    #if DEBUG
    private static func afterCommit(until done: @escaping () -> Bool, _ check: @escaping () -> Void) {
        var turns = 0
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 2_000_100) { o, _ in
            MainActor.assumeIsolated {
                check()
                turns += 1
                if done() || turns > 3 { CFRunLoopRemoveObserver(CFRunLoopGetMain(), o, .commonModes) }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }
    #endif

    /// The popover's own view (its surface, arrow and content): the container's child that holds the controller's view.
    private static func surface(of controller: UIViewController) -> UIView? {
        guard let container = controller.presentationController?.containerView,
              var v: UIView = controller.viewIfLoaded else { return nil }
        while let parent = v.superview, parent !== container { v = parent }
        return v.superview === container ? v : nil
    }

    /// The point of `view` (in its superview) that faces the popover's button: its frame's point nearest the source.
    private static func anchorPoint(of view: UIView, for controller: UIViewController) -> CGPoint {
        let f = view.frame
        guard let p = controller.popoverPresentationController, let source = p.sourceView, let parent = view.superview else {
            return CGPoint(x: f.midX, y: f.minY)
        }
        let rect = p.sourceRect.isEmpty || p.sourceRect.isNull ? source.bounds : p.sourceRect
        let s = source.convert(CGPoint(x: rect.midX, y: rect.midY), to: parent)
        return CGPoint(x: min(max(s.x, f.minX), f.maxX), y: min(max(s.y, f.minY), f.maxY))
    }

    /// Scale `s` about `anchor` (superview coordinates) for a view whose centre is `center`.
    private static func scale(_ s: CGFloat, about anchor: CGPoint, center: CGPoint) -> CGAffineTransform {
        CGAffineTransform(translationX: (anchor.x - center.x) * (1 - s), y: (anchor.y - center.y) * (1 - s)).scaledBy(x: s, y: s)
    }

    private static func growIn(_ controller: UIViewController, start: CFTimeInterval) {
        guard let view = surface(of: controller) else {
            MenuPerf.laidOut()
            #if DEBUG
            Probe.open = .init(label: probeLabel(controller), presentMs: Probe.presentMs, settledMs: Probe.presentMs, animMs: 0,
                               system: false)
            #endif
            return
        }
        view.layoutIfNeeded()
        MenuPerf.laidOut()
        let reduce = UIAccessibility.isReduceMotionEnabled
        view.alpha = 0
        if !reduce { view.transform = scale(openScale, about: anchorPoint(of: view, for: controller), center: view.center) }
        let a = UIViewPropertyAnimator(duration: reduce ? closeDuration : openDuration,
                                       timingParameters: UISpringTimingParameters(dampingRatio: openDamping))
        a.isUserInteractionEnabled = true
        a.addAnimations {
            view.alpha = 1
            view.transform = .identity
        }
        #if DEBUG
        let label = probeLabel(controller)
        a.addCompletion { _ in
            Probe.open = .init(label: label, presentMs: Probe.presentMs, settledMs: (CACurrentMediaTime() - start) * 1000,
                               animMs: openDuration * 1000, system: false)
        }
        #endif
        a.startAnimation()
    }

    /// Closes the popover `controller` is in (or presented over it) and runs `completion` at once: the popover goes
    /// now and its picture fades out over the page. A controller that is not in one of Nib's popovers closes as before.
    static func dismiss(_ controller: UIViewController, completion: (() -> Void)? = nil) {
        guard let popover = nibPopover(from: controller), !systemMotion else {
            #if DEBUG
            let start = CACurrentMediaTime()
            let label = nibPopover(from: controller).map(probeLabel) ?? "other"
            controller.dismiss(animated: true) {
                Probe.close = .init(label: label, ms: (CACurrentMediaTime() - start) * 1000, system: true)
                completion?()
            }
            #else
            controller.dismiss(animated: true, completion: completion)
            #endif
            return
        }
        fadeOutPicture(of: popover)
        #if DEBUG
        Probe.close = .init(label: probeLabel(popover), ms: closeDuration * 1000, system: false)
        #endif
        controller.dismiss(animated: false, completion: completion)
    }

    /// An outside tap is closing `controller` (UIKit closes it without animation, `PopoverInstantDismiss`): its picture
    /// fades out over the page as on every other close.
    static func closing(_ controller: UIViewController) {
        guard isNibPopover(controller), !systemMotion else { return }
        fadeOutPicture(of: controller)
        #if DEBUG
        Probe.close = .init(label: probeLabel(controller), ms: closeDuration * 1000, system: false)
        #endif
    }

    /// The Nib popover `controller` is in, or the one presented over it.
    private static func nibPopover(from controller: UIViewController) -> UIViewController? {
        if let presented = controller.presentedViewController, isNibPopover(presented), !presented.isBeingDismissed {
            return presented
        }
        var vc: UIViewController? = controller
        while let c = vc {
            if isNibPopover(c), c.presentingViewController != nil { return c.isBeingDismissed ? nil : c }
            vc = c.parent
        }
        return nil
    }

    /// A picture of the popover over the window that fades and shrinks a little toward its button, then goes. It takes
    /// no touches, so the page and the next popover answer at once.
    private static func fadeOutPicture(of controller: UIViewController) {
        guard let view = surface(of: controller), let window = view.window,
              view.alpha > 0.01, let picture = view.snapshotView(afterScreenUpdates: false) else { return }
        let anchor = anchorPoint(of: view, for: controller)
        picture.frame = view.convert(view.bounds, to: window)
        picture.isUserInteractionEnabled = false
        picture.isAccessibilityElement = false
        picture.accessibilityElementsHidden = true
        window.addSubview(picture)
        let a = view.superview.map { $0.convert(anchor, to: window) } ?? CGPoint(x: picture.frame.midX, y: picture.frame.minY)
        let end = UIAccessibility.isReduceMotionEnabled ? .identity : scale(0.96, about: a, center: picture.center)
        let animator = UIViewPropertyAnimator(duration: closeDuration, curve: .easeIn) {
            picture.alpha = 0
            picture.transform = end
        }
        animator.addCompletion { _ in picture.removeFromSuperview() }
        animator.startAnimation()
    }

    #if DEBUG
    /// The last open and close, for the `popmotion` debug verb.
    enum Probe {
        struct Open { var label: String; var presentMs: Double; var settledMs: Double; var animMs: Double; var system: Bool }
        struct Close { var label: String; var ms: Double; var system: Bool }
        static var open: Open?
        static var close: Close?
        static var presentMs: Double = 0
        static var lastAnimMs: Double = 0
        /// The last open showed the popover before it grew in (`present`'s completion came late).
        static var early = false

        /// `open=<label>,present <ms>,anim <ms>,settled <ms>,system|nib,early 0|1;close=<label>,<ms>,system|nib` (`early`: a frame
        /// showed the popover before it grew in). `present`: the
        /// present call (the popover's views built and laid out); `anim`: the open animation's own length (UIKit's,
        /// read from its layers, or this file's spring); `settled`: from the present call to the end of the open.
        static var summary: String {
            let o = open.map { String(format: "open=%@,present %.0f,anim %.0f,settled %.0f,%@", $0.label, $0.presentMs,
                                      $0.animMs, $0.settledMs, $0.system ? "system" : "nib") } ?? "open=-"
            let c = close.map { String(format: "close=%@,%.0f,%@", $0.label, $0.ms, $0.system ? "system" : "nib") } ?? "close=-"
            return o + ",early \(early ? 1 : 0);" + c
        }

        /// The longest animation running in the popover's container (its begin offset plus its length; a spring's
        /// settling time), in ms.
        static func longestAnimation(in controller: UIViewController) -> Double {
            guard let container = controller.presentationController?.containerView else { return -1 }
            var longest = 0.0
            func walk(_ layer: CALayer) {
                for key in layer.animationKeys() ?? [] {
                    guard let a = layer.animation(forKey: key) else { continue }
                    var d = a.duration
                    if let s = a as? CASpringAnimation { d = max(d, s.settlingDuration) }
                    let offset = a.beginTime > 0 ? max(0, a.beginTime - layer.convertTime(CACurrentMediaTime(), from: nil)) : 0
                    longest = max(longest, (offset + d) * 1000)
                }
                layer.sublayers?.forEach(walk)
            }
            walk(container.layer)
            return longest
        }
    }

    private static func probeLabel(_ controller: UIViewController) -> String {
        let root = (controller as? UINavigationController)?.viewControllers.first ?? controller
        return root.viewIfLoaded?.accessibilityIdentifier ?? String(describing: type(of: root))
    }
    #endif
}
