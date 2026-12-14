import Foundation

/// Frees large values off the calling thread (measured on device: 354 ms on the main thread freeing the ink arrays of
/// pages the editor dropped far from the current one, `NotebookSession.evictDrawings`).
///
/// `release(_:)` takes the values out of the caller's array (the caller is left with an empty one, so it holds no
/// reference to the buffer) and lets go of them on a serial utility queue. The memory is freed there when nothing else
/// still references it; a value another owner still shares (an undo step, a surface) simply loses one reference.
///
/// Only for values whose deinit is safe on any thread: Sendable value types without main-thread objects inside (Nib's
/// ink and page objects are pure values).
public enum BackgroundRelease {
    private static let key = DispatchSpecificKey<Bool>()
    private static let queue: DispatchQueue = {
        let q = DispatchQueue(label: "nib.release", qos: .utility)
        q.setSpecific(key: key, value: true)
        return q
    }()

    /// True on the release queue (tests check where a value was freed).
    public static var isOnReleaseQueue: Bool { DispatchQueue.getSpecific(key: key) == true }

    /// Moves every element out of `values` (left empty) and releases them on the release queue, in order; then `done`
    /// runs on that queue. With nothing to release, `done` runs at once on the caller's thread.
    public static func release<T: Sendable>(_ values: inout [T], done: (@Sendable () -> Void)? = nil) {
        guard !values.isEmpty else {
            done?()
            return
        }
        let bin = Bin<T>()
        swap(&bin.items, &values)
        queue.async {
            bin.items.removeAll()
            done?()
        }
    }

    /// Holds the values between the caller and the queue. Only the queue touches `items` after the hand-off.
    private final class Bin<T>: @unchecked Sendable {
        var items: [T] = []
    }
}
