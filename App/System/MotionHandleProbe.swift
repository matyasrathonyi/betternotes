#if DEBUG
import UIKit

/// `debug.cmd motionhandle`: runs `MotionHandle` through its rules on a scratch view in the
/// window, in the background; `motionhandle?` reads the result once it is done (`ok` or the first rule broken).
/// 1. A motion replaced half way: the old completion gets false, the new one true, and the view ends where the new
///    one goes.
/// 2. A motion reversed half way: completion false, the view back at its start.
/// 3. A motion left alone: completion true, the view at its end.
/// 4. Reduce Motion: moves land at once, the fade still runs.
/// Whether a moving view takes a finger cannot be read here: `hitTest` answers from the model whatever the animation's
/// options (measured), and UIKit's block on animated views sits in event delivery.
@MainActor
enum MotionHandleProbe {
    private(set) static var result = "not run"

    static func start(in window: UIWindow?) -> String {
        guard let window else { return "no window" }
        result = "running"
        let v = UIView(frame: CGRect(x: 40, y: 200, width: 60, height: 60))
        v.backgroundColor = .systemPink
        v.alpha = 0
        window.addSubview(v)
        let h = MotionHandle()
        var log: [String] = []
        func fail(_ s: String) {
            result = "fail: " + s + " (" + log.joined(separator: ",") + ")"
            v.removeFromSuperview()
        }
        let slow = NibMotion.Motion.curve(0.4, NibMotion.pageShift)

        // 1. Replaced half way.
        var first: Bool?, second: Bool?
        h.run(slow, moves: { v.transform = CGAffineTransform(translationX: 300, y: 0) }, fades: { v.alpha = 1 }, completion: { first = $0 })
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            let mid = v.layer.presentation()?.affineTransform().tx ?? -1
            log.append(String(format: "mid %.0f", mid))
            h.run(slow, moves: { v.transform = .identity }, completion: { second = $0 })
            // Stopped where it showed: the model now starts from the middle, not from 300.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                guard first == false else { return fail("replaced completion \(String(describing: first))") }
                guard second == true else { return fail("second completion \(String(describing: second))") }
                guard v.transform == .identity else { return fail("second end \(v.transform.tx)") }
                guard mid > 10, mid < 290 else { return fail("not moving at 150 ms") }
                log.append("replace ok")

                // 2. Reversed half way.
                var rev: Bool?
                h.run(slow, moves: { v.transform = CGAffineTransform(translationX: 300, y: 0) }, completion: { rev = $0 })
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    guard h.reverse(), h.isReversed else { return fail("reverse refused") }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                        guard rev == false else { return fail("reversed completion \(String(describing: rev))") }
                        guard abs(v.transform.tx) < 0.5 else { return fail("reversed end \(v.transform.tx)") }
                        log.append("reverse ok")

                        // 3. Left alone.
                        var done: Bool?
                        h.run(NibMotion.float, moves: { v.transform = CGAffineTransform(translationX: 100, y: 0) },
                              completion: { done = $0 })
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                            guard done == true else { return fail("float completion \(String(describing: done))") }
                            guard abs(v.transform.tx - 100) < 0.5 else { return fail("float end \(v.transform.tx)") }
                            log.append("float ok")

                            // 4. Reduce Motion.
                            var reduced: Bool?
                            h.run(NibMotion.float, reduceMotion: true,
                                  moves: { v.transform = .identity }, fades: { v.alpha = 0.2 }, completion: { reduced = $0 })
                            let movedAtOnce = (v.layer.presentation()?.affineTransform().tx ?? 100) == 0
                                || v.layer.animation(forKey: "transform") == nil
                            let fading = v.layer.animationKeys()?.contains { $0.contains("opacity") } ?? false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                                guard reduced == true else { return fail("reduced completion \(String(describing: reduced))") }
                                guard movedAtOnce, v.transform == .identity else { return fail("reduced move animated") }
                                guard fading, abs(v.alpha - 0.2) < 0.01 else { return fail("reduced fade") }
                                log.append("reduce ok")
                                result = "ok (" + log.joined(separator: ",") + ")"
                                v.removeFromSuperview()
                            }
                        }
                    }
                }
            }
        }
        return "started"
    }
}
#endif
