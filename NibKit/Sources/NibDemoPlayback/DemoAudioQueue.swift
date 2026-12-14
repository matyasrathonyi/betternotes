import Dispatch
import Foundation

/// The demo player's audio session calls (`setCategory`, `setActive`) run here, one at a time and in the order they
/// were asked for, never on the caller's thread. They are synchronous calls to the media server: on an iPad they
/// held the main thread for about 0.7 s when Picture in Picture started.
///
/// `run` returns at once. The work runs on one serial queue; `then` runs afterwards on the main actor with the work's
/// result, so the caller can move on (for example make the PiP controller only once the category is set).
public final class DemoAudioQueue: Sendable {
    private let queue: DispatchQueue

    public init(label: String = "com.matyasrathonyi.nib.demo-audio") {
        queue = DispatchQueue(label: label, qos: .userInitiated)
    }

    /// Runs `work` on the audio queue, then `then` on the main actor.
    public func run<T: Sendable>(_ work: @escaping @Sendable () -> T,
                                 then: (@MainActor @Sendable (T) -> Void)? = nil) {
        queue.async {
            let result = work()
            guard let then else { return }
            Task { @MainActor in then(result) }
        }
    }
}
