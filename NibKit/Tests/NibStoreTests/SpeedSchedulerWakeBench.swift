import Foundation
import Synchronization
import Testing
@testable import NibStore

/// Host benchmark, old against new in the same run.
///
///     NIB_SPEED_BENCH=1 swift test --filter SpeedSchedulerWakeBench
///
/// Skipped without `NIB_SPEED_BENCH=1`. The old waiting loop (look, sleep 150 ms, look again) no longer
/// exists in `WorkScheduler`; `oldPoll` below is a copy of it, kept here only to count its wake-ups
/// against the same scheduler's pause. App code (the recogniser, the thumbnail cache) is not in this
/// package: their old and new paths are emulated by what they call (direct call or inline body
/// against `WorkScheduler.run`). Host numbers only; the effect on ink latency on the iPad is UNKNOWN.
@Suite(.serialized) struct SpeedSchedulerWakeBench {
    static var enabled: Bool { ProcessInfo.processInfo.environment["NIB_SPEED_BENCH"] == "1" }

    static func load() -> String {
        var l = [Double](repeating: 0, count: 3)
        return getloadavg(&l, 3) == 3 ? String(format: "%.2f %.2f %.2f", l[0], l[1], l[2]) : "unknown"
    }

    /// The pre-M12 `acquire` loop, reading the same scheduler's conditions.
    static func oldPoll(_ s: WorkScheduler, looks: Counter) async {
        while !Task.isCancelled {
            await looks.add()
            let c = await s.conditions
            if !WorkScheduler.Policy.isPaused(c) { return }
            try? await Task.sleep(for: .milliseconds(150))
        }
    }

    @Test(.enabled(if: SpeedSchedulerWakeBench.enabled)) func wakeUpsWhilePaused() async throws {
        let items = 4
        let pause: Duration = .seconds(10)
        print("SpeedSchedulerWakeBench host \(ProcessInfo.processInfo.hostName), "
              + "cores \(ProcessInfo.processInfo.activeProcessorCount), load at start \(Self.load())")
        let scheduler = WorkScheduler(environment: { (.nominal, false, false) })
        await scheduler.setPenDown(true)
        let oldLooks = Counter()
        let ran = Counter()
        // Old and new wait side by side on the same pause, same host, same seconds.
        let old = (0..<items).map { _ in Task { await Self.oldPoll(scheduler, looks: oldLooks) } }
        let new = (0..<items).map { _ in Task { try await scheduler.run(.recognition) { await ran.add() } } }
        // Strokes keep the pen signal fresh (as writing does), so the 8 s stale rule never ends the pause.
        let start = ContinuousClock.now
        while ContinuousClock.now - start < pause {
            try await Task.sleep(for: .milliseconds(500))
            await scheduler.setPenDown(true)
        }
        let seconds = Double((ContinuousClock.now - start).components.seconds)
            + Double((ContinuousClock.now - start).components.attoseconds) / 1e18
        let oldCount = await oldLooks.value, newCount = await scheduler.looks
        #expect(await ran.value == 0)
        await scheduler.setPenDown(false)
        for t in old { await t.value }
        for t in new { try await t.value }
        #expect(await ran.value == items)
        let oldRate = Double(oldCount) / seconds / Double(items), newRate = Double(newCount) / seconds / Double(items)
        print(String(format: "M12c wake-ups while paused %.1f s, %d waiting items: old poll %d looks (%.2f /s/item), "
                     + "new signal wait %d looks (%.2f /s/item); load at end %@",
                     seconds, items, oldCount, oldRate, newCount, newRate, Self.load()))
        #expect(newRate < 1)
        #expect(oldRate > 5)
    }

    /// Recognition and sidebar refresh renders asked for while the pen is down: how many start before
    /// pen up, and at which priority the refresh render runs.
    @Test(.enabled(if: SpeedSchedulerWakeBench.enabled)) func startsWhileThePenIsDown() async throws {
        let n = 5
        let scheduler = WorkScheduler(environment: { (.nominal, false, false) })
        await scheduler.setPenDown(true)
        let penDown = Mutex(true)
        let started = Mutex([String: (down: Int, up: Int)]())
        let priorities = Mutex([String: [TaskPriority]]())
        @Sendable func mark(_ arm: String) {
            let down = penDown.withLock { $0 }
            started.withLock { s in
                var v = s[arm] ?? (0, 0)
                if down { v.down += 1 } else { v.up += 1 }
                s[arm] = v
            }
        }
        @Sendable func note(_ arm: String) { priorities.withLock { $0[arm, default: []].append(Task.currentPriority) } }
        var work: [Task<Void, Never>] = []
        for _ in 0..<n {
            // Recognition, old: `recognizer.recognize` called directly from a utility detached task.
            work.append(Task.detached(priority: .utility) { mark("recognition old (direct)") })
            // Recognition, new: `recognizeInBackground` -> `WorkScheduler.run(.recognition)`.
            work.append(Task.detached(priority: .utility) {
                _ = try? await scheduler.run(.recognition) { mark("recognition new (scheduler)") }
            })
            // Sidebar refresh render (the cell shows an older image), from a user-initiated main-actor task.
            work.append(Task(priority: .userInitiated) {
                _ = try? await scheduler.run(.thumbnails) {
                    await Task.detached(priority: .userInitiated) {
                        mark("refresh render old"); note("refresh render old")
                    }.value
                }
            })
            work.append(Task(priority: .userInitiated) {
                _ = try? await scheduler.run(.thumbnails) {
                    await Task.detached(priority: .utility) {
                        mark("refresh render new"); note("refresh render new")
                    }.value
                }
            })
        }
        try await Task.sleep(for: .seconds(1))
        penDown.withLock { $0 = false }
        await scheduler.setPenDown(false)
        for t in work { await t.value }
        let s = started.withLock { $0 }, p = priorities.withLock { $0 }
        for arm in s.keys.sorted() {
            let v = s[arm]!
            let pr = p[arm].map { Set($0.map { "\($0)" }).sorted().joined(separator: ",") } ?? "-"
            print("M12b/a \(arm): requested \(n) while pen down, started before pen up \(v.down), after \(v.up); priority \(pr)")
        }
        #expect(s["recognition new (scheduler)"]?.down == 0)
        #expect(s["recognition new (scheduler)"]?.up == n)
        #expect(s["refresh render new"]?.down == 0)
        #expect(p["refresh render new"]?.allSatisfy { $0 == .utility } == true)
    }

    /// (d): what a started item's body runs at when a user-initiated task waits for it: the old inline
    /// body, the naive fix (`Task(priority: .utility).value`, escalated by the waiter) and the new path.
    @Test(.enabled(if: SpeedSchedulerWakeBench.enabled)) func startedItemPriority() async throws {
        let scheduler = WorkScheduler(environment: { (.nominal, false, false) })
        let inline = await Task(priority: .userInitiated) { Task.currentPriority }.value
        let naive = await Task(priority: .userInitiated) {
            await Task.detached(priority: .utility) {
                try? await Task.sleep(for: .milliseconds(20))
                return Task.currentPriority
            }.value
        }.value
        let new = try await Task(priority: .userInitiated) {
            try await scheduler.run(.indexing) {
                try? await Task.sleep(for: .milliseconds(20))
                return Task.currentPriority
            }
        }.value
        print("M12d body priority under a user-initiated waiter: old inline \(inline), naive utility task \(naive), new \(new)")
        #expect(new == .utility)
    }
}
