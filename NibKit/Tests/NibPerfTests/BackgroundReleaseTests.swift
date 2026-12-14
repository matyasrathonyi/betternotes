import Foundation
import NibPerf
import Synchronization
import Testing

/// `BackgroundRelease`: dropped values are freed on the release queue, not on the caller's thread, and values another
/// owner still shares stay alive.
@Suite struct BackgroundReleaseTests {
    /// Records where it was freed.
    final class Tracked: Sendable {
        let log: Log
        init(_ log: Log) { self.log = log }
        deinit { let onQueue = BackgroundRelease.isOnReleaseQueue; log.freed.withLock { $0.append(onQueue) } }
    }

    /// A value type holding a class reference, as a page's ink holds array storage.
    struct Page: Sendable {
        var payload: [Tracked]
    }

    final class Log: Sendable {
        let freed = Mutex<[Bool]>([])
    }

    @Test func lastReferenceIsFreedOnTheReleaseQueue() async {
        let log = Log()
        var dropped: [Page] = (0..<5).map { _ in Page(payload: [Tracked(log)]) }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            BackgroundRelease.release(&dropped) { c.resume() }
            #expect(dropped.isEmpty)
        }
        let freed = log.freed.withLock { $0 }
        #expect(freed.count == 5)
        #expect(freed.allSatisfy { $0 })
    }

    @Test func sharedValuesStayAlive() async {
        let log = Log()
        let kept = Page(payload: [Tracked(log)])
        var dropped = [kept]
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            BackgroundRelease.release(&dropped) { c.resume() }
        }
        #expect(log.freed.withLock { $0 }.isEmpty)
        #expect(kept.payload.count == 1)
    }

    @Test func emptyCallsDoneAtOnce() async {
        var none: [Page] = []
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            BackgroundRelease.release(&none) { c.resume() }
        }
    }

    /// Paired in one run: the caller's thread CPU time to drop many small arrays (a dense page's strokes) inline,
    /// against handing them to `BackgroundRelease`. Thread CPU time, so a loaded Mac does not change the ratio much.
    @Test func callerPaysAlmostNothing() async {
        func pages() -> [[[Double]]] {
            (0..<40).map { _ in (0..<5_000).map { _ in [Double](repeating: 1, count: 32) } }
        }
        var inline = pages()
        let a = threadCPU()
        inline.removeAll()
        let inlineMs = (threadCPU() - a) * 1000
        var handed = pages()
        let (freed, done) = AsyncStream.makeStream(of: Void.self)
        let b = threadCPU()
        BackgroundRelease.release(&handed) { done.finish() }
        // The release call itself, measured before any await (the task may resume on another thread).
        let handedMs = (threadCPU() - b) * 1000
        for await _ in freed {}
        print("BackgroundRelease: 200k arrays inline \(inlineMs) ms CPU, handed off \(handedMs) ms CPU")
        #expect(inlineMs > 1)
        #expect(handedMs < inlineMs / 4)
    }

    private func threadCPU() -> Double {
        var t = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t)
        return Double(t.tv_sec) + Double(t.tv_nsec) / 1e9
    }
}
