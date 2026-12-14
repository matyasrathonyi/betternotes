import UIKit

/// Act before dismiss: a choice that closes a popover runs as soon as the popover is gone
/// (`dismissAtOnce`), not after a closing animation. DEBUG only: the time from the tap to the choice's action and to
/// the next display frame after it, as lines in the console and in `<tmp>/act-timing.log` in the app's container;
/// `-NibActAfterDismiss` brings back the old waits for paired numbers from one binary.
@MainActor
enum ActTiming {
    /// Runs `dismiss` (a non-animated dismissal) and then `action` once, as soon as the presenter is free: nothing
    /// presented on it and no transition running. The action is checked for one turn of the run loop after the call,
    /// again on the next display frame, and the completion is the fallback; so it never presents over a controller
    /// that is still being dismissed (an alert presented right in the call was lost on the simulator).
    ///
    /// Why the presenter stayed busy: a popover dims the tint of the views
    /// behind it, and UIKit gives them their tint back during the dismissal with 0.2 s animators even when the
    /// dismissal is not animated; the transition ends, and the presenter is free, only when those end (about 250 ms
    /// on the simulator, 200 ms on the iPad for the New panel). `snapTint` gives the presenter's views their tint back
    /// at once, just before the dismissal, so no animator is made and the presenter is free in about 40 ms.
    static func dismissAtOnce(_ controller: UIViewController, place: String, using dismiss: (@escaping () -> Void) -> Void,
                              then action: @escaping () -> Void) {
        let presenter = controller.presentingViewController
        let restoreTint = snapTint(of: presenter)
        var ran = false
        let once = {
            guard !ran else { return }
            ran = true
            restoreTint()
            acted(place)
            action()
        }
        #if DEBUG
        let call = CACurrentMediaTime()
        #endif
        dismiss(once)
        #if DEBUG
        note(String(format: "state place=%@ dismissCall=%.0f ms presenterFree=%d", place, (CACurrentMediaTime() - call) * 1000,
                    presenter?.presentedViewController == nil ? 1 : 0))
        #endif
        guard let presenter else { return }
        func free() -> Bool { presenter.presentedViewController == nil && presenter.transitionCoordinator == nil }
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if free() { return once() }
                NextFrame.after { _ in if free() { once() } }
            }
        }
    }

    /// The old path for the tint (UIKit's 0.2 s tint animators after a dismissal, so the presenter stays busy), in
    /// any build: launch argument `-NibDismissTintOld YES`.
    static let tintOld = UserDefaults.standard.bool(forKey: "NibDismissTintOld")

    /// Gives the views of `presenter` their normal tint now, without animation, before a non-animated dismissal of
    /// what it presents: UIKit then has no dimmed tint to bring back with its 0.2 s animators, which kept the
    /// transition (and the presenter) busy. The popover or sheet goes in the same frame, so its dimmed tint going at
    /// once matches it. Returns the step that hands the tint back to UIKit for when the presenter is free; by then
    /// nothing over it dims it, so nothing changes on screen. UIKit dims by setting the presenter's view to `.dimmed`
    /// while it presents, so that value is never written back (it left the library dimmed after a Quick Note).
    static func snapTint(of presenter: UIViewController?) -> () -> Void {
        guard !tintOld, let view = presenter?.viewIfLoaded, view.window != nil else { return {} }
        let before: UIView.TintAdjustmentMode = view.tintAdjustmentMode == .dimmed ? .automatic : view.tintAdjustmentMode
        UIView.performWithoutAnimation { view.tintAdjustmentMode = .normal }
        var restored = false
        return {
            guard !restored else { return }
            restored = true
            // Unless something changed it since (another popover's own snap).
            guard view.tintAdjustmentMode == .normal else { return }
            UIView.performWithoutAnimation { view.tintAdjustmentMode = before }
        }
    }

    #if DEBUG
    static let oldLogic = ProcessInfo.processInfo.arguments.contains("-NibActAfterDismiss")
    private static var taps: [String: CFTimeInterval] = [:]

    static func tap(_ place: String) { taps[place] = CACurrentMediaTime() }

    static func acted(_ place: String) {
        guard let t = taps.removeValue(forKey: place) else { return }
        let actMs = (CACurrentMediaTime() - t) * 1000
        NextFrame.after { now in
            let line = String(format: "act place=%@ act=%.0f frame=%.0f old=%d\n", place, actMs, (now - t) * 1000,
                              oldLogic ? 1 : 0)
            note(line)
        }
    }

    static func note(_ text: String) {
        let line = text.hasSuffix("\n") ? text : text + "\n"
        NSLog("%@", line)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("act-timing.log")
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile()
            h.write(Data(line.utf8))
            try? h.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }

    #else
    static let oldLogic = false
    static func note(_ text: String) {}
    static func tap(_ place: String) {}
    static func acted(_ place: String) {}
    #endif

    /// One display frame after now: `done` gets the frame's start time.
    @MainActor
    private final class NextFrame: NSObject {
        private var link: CADisplayLink?
        private let done: (CFTimeInterval) -> Void

        private init(_ done: @escaping (CFTimeInterval) -> Void) { self.done = done }

        static func after(_ done: @escaping (CFTimeInterval) -> Void) {
            let f = NextFrame(done)
            let l = CADisplayLink(target: f, selector: #selector(tick(_:)))
            f.link = l
            l.add(to: .main, forMode: .common)
        }

        @objc private func tick(_ l: CADisplayLink) {
            l.invalidate()
            link = nil
            done(CACurrentMediaTime())
        }
    }
}
