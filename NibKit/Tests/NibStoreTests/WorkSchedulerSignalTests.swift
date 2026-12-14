import Foundation
import Synchronization
import Testing
@testable import NibStore

/// M12 (c), (d): the scheduler waits on signals instead of polling, a missed signal is covered by
/// the fallback look, and a started item runs at utility (or lower), never above.
@Suite struct WorkSchedulerSignalTests {
    typealias Env = (thermal: WorkScheduler.Conditions.Thermal, lowPower: Bool, manyCores: Bool)

    /// Polls the test's own condition (not the scheduler's), at most `limit`. The limit only ends a failing
    /// test: in a parallel `swift test` on a loaded Mac a background-priority task waited more than 5 s for a
    /// thread, so the limit is generous and a passing test still returns as soon as the check holds.
    func eventually(_ limit: Duration = .seconds(60), _ check: () async -> Bool) async throws {
        let end = ContinuousClock.now + limit
        while !(await check()) {
            if ContinuousClock.now > end { Issue.record("timed out"); return }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    @Test func fallbackIsTwoSecondsAndHonoursStaleInput() {
        #expect(WorkScheduler.Policy.fallbackLook == .seconds(2))
        let f = WorkScheduler.Policy.fallbackLook
        #expect(WorkScheduler.Policy.nextLook(fallback: f, staleIn: nil) == .seconds(2))
        #expect(WorkScheduler.Policy.nextLook(fallback: f, staleIn: .seconds(5)) == .seconds(2))
        // A pen-down signal turning stale in 0.5 s: look just after it does (the 8 s rule as a timer).
        #expect(WorkScheduler.Policy.nextLook(fallback: f, staleIn: .milliseconds(500)) == .milliseconds(501))
        // Already stale (or no pause at all): never a zero-length busy loop.
        #expect(WorkScheduler.Policy.nextLook(fallback: f, staleIn: .zero) == .seconds(2))
        #expect(WorkScheduler.Policy.nextLook(fallback: f, staleIn: .milliseconds(-3)) == .seconds(2))
    }

    /// While paused, a waiting item looks once and sleeps; strokes (pen down again) do not wake it;
    /// pen up starts it.
    @Test func waitsWithoutPollingAndResumesOnPenUp() async throws {
        let scheduler = WorkScheduler(fallback: .seconds(60), environment: { (.nominal, false, false) })
        await scheduler.setPenDown(true)
        let ran = Counter()
        let items = (0..<3).map { _ in Task { try await scheduler.run(.recognition) { await ran.add() } } }
        try await eventually { await scheduler.looks == 3 }
        for _ in 0..<5 {
            try await Task.sleep(for: .milliseconds(40))
            await scheduler.setPenDown(true)
        }
        #expect(await scheduler.looks == 3)
        #expect(await ran.value == 0)
        #expect(await scheduler.runningCount == 0)
        await scheduler.setPenDown(false)
        for item in items { try await item.value }
        #expect(await ran.value == 3)
        #expect(await scheduler.started[.recognition] == 3)
        #expect(await scheduler.runningCount == 0)
    }

    @Test func resumesOnScrollEnd() async throws {
        let scheduler = WorkScheduler(fallback: .seconds(60), environment: { (.nominal, false, false) })
        await scheduler.setScrolling(true)
        let ran = Counter()
        let item = Task { try await scheduler.run(.thumbnails) { await ran.add() } }
        try await eventually { await scheduler.looks == 1 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(await ran.value == 0)
        await scheduler.setScrolling(false)
        try await item.value
        #expect(await ran.value == 1)
    }

    /// A finished item wakes the next one at once (no fallback needed).
    @Test func aFinishedItemStartsTheNext() async throws {
        let scheduler = WorkScheduler(fallback: .seconds(60), environment: { (.nominal, false, false) })
        let peak = Counter()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<5 {
                group.addTask {
                    try await scheduler.run(.indexing) {
                        await peak.enter()
                        try? await Task.sleep(for: .milliseconds(5))
                        await peak.leave()
                    }
                }
            }
            try await group.waitForAll()
        }
        #expect(await peak.peak == 1)
        #expect(await scheduler.started[.indexing] == 5)
        #expect(await scheduler.runningCount == 0)
    }

    /// A change that sends no signal (here the core-count rule, standing in for any missed resume)
    /// is noticed by the fallback look, and only by it.
    @Test func missedResumeIsCoveredByTheFallback() async throws {
        for (fallback, expectStart) in [(Duration.milliseconds(100), true), (.seconds(60), false)] {
            let many = Mutex(false)
            let env: @Sendable () -> Env = { (.nominal, false, many.withLock { $0 }) }
            let scheduler = WorkScheduler(fallback: fallback, environment: env)
            let gate = Counter()
            let holder = Task {
                try await scheduler.run(.indexing) {
                    while await gate.value == 0 { try? await Task.sleep(for: .milliseconds(2)) }
                }
            }
            try await eventually { await scheduler.runningCount == 1 }
            let second = Counter()
            let waiting = Task { try await scheduler.run(.indexing) { await second.add() } }
            try await eventually { await scheduler.looks == 2 }
            many.withLock { $0 = true }  // limit 1 -> 2, no signal
            let flipped = ContinuousClock.now
            try await Task.sleep(for: .milliseconds(400))
            if expectStart {
                #expect(await second.value == 1, "fallback \(fallback) started the waiting item")
                try await waiting.value
            } else {
                #expect(await second.value == 0, "nothing polls: without the fallback it is still waiting")
                waiting.cancel()
                await #expect(throws: CancellationError.self) { try await waiting.value }
            }
            #expect(ContinuousClock.now - flipped < .seconds(5))
            await gate.add()
            try await holder.value
            #expect(await scheduler.runningCount == 0)
        }
    }

    @Test func cancelledWhileWaitingOnASignalNeverRuns() async throws {
        let scheduler = WorkScheduler(fallback: .seconds(60), environment: { (.nominal, false, false) })
        await scheduler.setPenDown(true)
        let ran = Counter()
        let items = (0..<4).map { _ in Task { try await scheduler.run(.recognition) { await ran.add() } } }
        try await eventually { await scheduler.looks == 4 }
        items[1].cancel()
        items[2].cancel()
        await #expect(throws: CancellationError.self) { try await items[1].value }
        await #expect(throws: CancellationError.self) { try await items[2].value }
        await scheduler.setPenDown(false)
        try await items[0].value
        try await items[3].value
        #expect(await ran.value == 2)
        #expect(await scheduler.started[.recognition] == 2)
        #expect(await scheduler.runningCount == 0)
    }

    /// Nothing the scheduler accepted is lost or run twice while the pen goes up and down.
    @Test func everyItemRunsExactlyOnceThroughPenStrokes() async throws {
        let scheduler = WorkScheduler(fallback: .milliseconds(50), environment: { (.nominal, false, true) })
        let runs = Mutex([Int: Int]())
        let strokes = Task {
            for i in 0..<40 {
                await scheduler.setPenDown(i % 2 == 0)
                try? await Task.sleep(for: .milliseconds(3))
            }
            await scheduler.setPenDown(false)
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for n in 0..<60 {
                let kind: WorkScheduler.Kind = [.indexing, .recognition, .thumbnails, .pdfText][n % 4]
                group.addTask {
                    try await scheduler.run(kind) {
                        runs.withLock { $0[n, default: 0] += 1 }
                        try? await Task.sleep(for: .milliseconds(1))
                    }
                }
            }
            try await group.waitForAll()
        }
        await strokes.value
        let counts = runs.withLock { $0 }
        #expect(counts.count == 60)
        #expect(counts.values.allSatisfy { $0 == 1 })
        #expect(await scheduler.runningCount == 0)
    }

    // MARK: (d) priority

    /// The documented priority: a started item runs at utility even when a user-initiated task
    /// waits for it (awaiting `Task.value` would have escalated it).
    @Test func startedWorkRunsAtUtility() async throws {
        let scheduler = WorkScheduler(environment: { (.nominal, false, false) })
        let seen = try await Task(priority: .userInitiated) {
            try await scheduler.run(.indexing) { Task.currentPriority }
        }.value
        #expect(seen == .utility)
        let high = try await Task(priority: .high) {
            try await scheduler.run(.recognition) { Task.currentPriority }
        }.value
        #expect(high == .utility)
    }

    /// A lower caller stays lower (snapshot maintenance runs at background). The test does not
    /// await the caller's `.value`: that would escalate the caller itself.
    @Test func backgroundCallersStayBackground() async throws {
        let scheduler = WorkScheduler(environment: { (.nominal, false, false) })
        let seen = Mutex<TaskPriority?>(nil)
        _ = Task.detached(priority: .background) {
            let p = try await scheduler.run(.snapshots) { Task.currentPriority }
            seen.withLock { $0 = p }
        }
        try await eventually { seen.withLock { $0 } != nil }
        #expect(seen.withLock { $0 } == .background)
    }

    /// A blank sidebar cell's render starts its own user-initiated task inside the
    /// body (`PageThumbnailCache.pump`); (d) does not lower it.
    @Test func blankCellRenderInsideTheBodyStaysUserInitiated() async throws {
        let scheduler = WorkScheduler(environment: { (.nominal, false, false) })
        let (body, render) = try await Task(priority: .userInitiated) {
            try await scheduler.run(.thumbnails) {
                let render = await Task.detached(priority: .userInitiated) { Task.currentPriority }.value
                return (Task.currentPriority, render)
            }
        }.value
        #expect(body == .utility)
        #expect(render == .userInitiated)
    }

    @Test func cancellingTheCallerCancelsRunningWork() async throws {
        let scheduler = WorkScheduler(environment: { (.nominal, false, false) })
        let started = Counter()
        let caller = Task {
            try await scheduler.run(.indexing) { () -> Bool in
                await started.add()
                let end = ContinuousClock.now + .seconds(5)
                while !Task.isCancelled, ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(2)) }
                return Task.isCancelled
            }
        }
        try await eventually { await started.value == 1 }
        caller.cancel()
        #expect(try await caller.value == true)
        #expect(await scheduler.runningCount == 0)
    }

    @Test func errorsComeBackAndFreeTheTurn() async throws {
        struct Boom: Error {}
        let scheduler = WorkScheduler(environment: { (.nominal, false, false) })
        await #expect(throws: Boom.self) { try await scheduler.run(.pdfText) { throw Boom() } }
        #expect(await scheduler.runningCount == 0)
        #expect(try await scheduler.run(.pdfText) { 7 } == 7)
    }
}
