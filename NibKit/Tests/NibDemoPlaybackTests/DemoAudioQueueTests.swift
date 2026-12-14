import Foundation
import Testing
@testable import NibDemoPlayback

/// The audio session calls must never run on the main thread (two 0.7 s hangs when PiP started, in a field
/// log). The old player called `setCategory` and `setActive` inline in `run(effect)` on the main actor.
@Suite struct DemoAudioQueueTests {
    @MainActor @Test func workRunsOffTheMainThreadAndThenOnMain() async {
        let queue = DemoAudioQueue(label: "test.demo-audio.thread")
        let (workOnMain, thenOnMain) = await withCheckedContinuation { (c: CheckedContinuation<(Bool, Bool), Never>) in
            queue.run({ Thread.isMainThread }, then: { workOnMain in
                c.resume(returning: (workOnMain, Thread.isMainThread))
            })
        }
        #expect(!workOnMain)
        #expect(thenOnMain)
    }

    @MainActor @Test func runReturnsBeforeTheWorkFinishes() async {
        let queue = DemoAudioQueue(label: "test.demo-audio.async")
        let gate = DispatchSemaphore(value: 0)
        let started = Date()
        // The work waits on the audio queue (not on a Swift concurrency thread) until the test lets it go.
        queue.run({ _ = gate.wait(timeout: .now() + 5) })
        #expect(Date().timeIntervalSince(started) < 1)
        gate.signal()
    }

    @MainActor @Test func workRunsInTheOrderAsked() async {
        let queue = DemoAudioQueue(label: "test.demo-audio.order")
        let box = OrderBox()
        for i in 0..<20 {
            queue.run({ box.append(i) })
        }
        let order: [Int] = await withCheckedContinuation { (c: CheckedContinuation<[Int], Never>) in
            // Queued after the twenty: runs once they all have.
            queue.run({ box.values }, then: { values in c.resume(returning: values) })
        }
        #expect(order == Array(0..<20))
    }
}

private final class OrderBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Int] = []
    func append(_ i: Int) { lock.withLock { items.append(i) } }
    var values: [Int] { lock.withLock { items } }
}
