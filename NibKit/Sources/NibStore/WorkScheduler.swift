import Foundation

/// One gate for background work: search indexing,
/// PDF text extraction, sidebar thumbnails, snapshot pruning and, later, handwriting recognition
/// all start through `run`. It starts one item at a time (two on devices with 8 or more cores when
/// cool and not in Low Power Mode), starts nothing new while the pen is down or a page is scrolling,
/// and spaces items out when the device is hot or in Low Power Mode.
///
/// It never stops work that already started: a running item finishes at its own `.utility`
/// priority (or lower when its caller is lower), even when a higher-priority task waits for it.
/// User-started work (export, print, a search the user is waiting for) does not go
/// through here.
///
/// Waiting costs nothing while paused: a waiting item sleeps until a signal that may let it
/// start (pen up, scroll end, an item finished, a heat or Low Power change), with one fallback look
/// every `Policy.fallbackLook` per waiting batch in case a signal is missed.
///
/// Recognition hook: handwriting recognition submits each page as `.recognition` items, so it
/// yields to the pen like everything else without any extra rules.
public actor WorkScheduler {
    public enum Kind: String, Sendable, CaseIterable {
        case indexing, pdfText, thumbnails, snapshots, recognition
    }

    /// The device's state, as the policy sees it.
    public struct Conditions: Sendable, Equatable {
        public enum Thermal: Int, Sendable, Comparable {
            case nominal, fair, serious, critical
            public static func < (a: Thermal, b: Thermal) -> Bool { a.rawValue < b.rawValue }
        }

        public var penDown = false
        public var scrolling = false
        public var lowPower = false
        public var thermal = Thermal.nominal
        /// 8 or more cores (Pro iPads, Macs).
        public var manyCores = false

        public init(penDown: Bool = false, scrolling: Bool = false, lowPower: Bool = false,
                    thermal: Thermal = .nominal, manyCores: Bool = false) {
            self.penDown = penDown
            self.scrolling = scrolling
            self.lowPower = lowPower
            self.thermal = thermal
            self.manyCores = manyCores
        }
    }

    /// Pure rules, tested on the host.
    public enum Policy {
        /// A pen-down signal older than this is treated as lost (a missed touch end never stalls work).
        public static let staleInput: Duration = .seconds(8)

        /// Waiting items look again after this long when no signal came (a missed resume
        /// stalls background work for at most this long). One timer per waiting batch.
        public static let fallbackLook: Duration = .seconds(2)

        /// How long the waiting batch sleeps before its fallback look: `fallback`, or sooner when a
        /// pen or scroll signal turns stale before then (`staleIn`, nil when no pause signal is on).
        public static func nextLook(fallback: Duration, staleIn: Duration?) -> Duration {
            guard let staleIn, staleIn > .zero else { return fallback }
            return min(fallback, staleIn + .milliseconds(1))
        }

        public static func isPaused(_ c: Conditions) -> Bool { c.penDown || c.scrolling }

        public static func limit(_ c: Conditions) -> Int {
            c.manyCores && !c.lowPower && c.thermal <= .fair ? 2 : 1
        }

        /// Wait before each item starts.
        public static func spacing(_ c: Conditions) -> Duration {
            var d: Duration = switch c.thermal {
            case .nominal, .fair: .zero
            case .serious: .seconds(1)
            case .critical: .seconds(5)
            }
            if c.lowPower { d += .milliseconds(500) }
            return d
        }
    }

    public static let shared = WorkScheduler()

    private var input = Conditions()
    private var inputChanged = ContinuousClock.now
    private var running = 0
    /// Items of `Lane.visible` kinds running. They have their own turns: sidebar
    /// thumbnails are on screen and waited for, so they no longer queue behind a notebook's indexing
    /// or PDF text extraction (blank tiles for seconds after an import or a close).
    private var visibleRunning = 0
    private let environment: @Sendable () -> (thermal: Conditions.Thermal, lowPower: Bool, manyCores: Bool)
    /// How long a waiting batch sleeps without a signal before it looks again.
    private let fallback: Duration
    private(set) public var started: [Kind: Int] = [:]
    /// Times a waiting item looked at the conditions (counted by the wake-up benchmark).
    private(set) public var looks = 0
    /// Waiting items, each resumed by the next signal, the fallback timer or its own cancellation.
    private var waiters: [Int: CheckedContinuation<Void, Never>] = [:]
    private var nextWaiter = 0
    private var fallbackTimer: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    public init(fallback: Duration = Policy.fallbackLook,
                environment: (@Sendable () -> (thermal: Conditions.Thermal, lowPower: Bool, manyCores: Bool))? = nil) {
        self.fallback = fallback
        self.environment = environment ?? Self.systemEnvironment
    }

    /// The older name: a waiting item used to sleep `poll` and looked again; it is now the
    /// fallback wait when no signal comes.
    public init(poll: Duration,
                environment: (@Sendable () -> (thermal: Conditions.Thermal, lowPower: Bool, manyCores: Bool))? = nil) {
        self.init(fallback: poll, environment: environment)
    }

    isolated deinit {
        for o in observers { NotificationCenter.default.removeObserver(o) }
    }

    @Sendable private static func systemEnvironment() -> (thermal: Conditions.Thermal, lowPower: Bool, manyCores: Bool) {
        let info = ProcessInfo.processInfo
        let thermal: Conditions.Thermal = switch info.thermalState {
        case .nominal: .nominal
        case .fair: .fair
        case .serious: .serious
        case .critical: .critical
        @unknown default: .serious
        }
        return (thermal, info.isLowPowerModeEnabled, info.activeProcessorCount >= 8)
    }

    /// The current conditions: pen and scroll signals plus the device's heat and power state.
    public var conditions: Conditions {
        var c = input
        if ContinuousClock.now - inputChanged > Policy.staleInput { c.penDown = false; c.scrolling = false }
        let env = environment()
        c.thermal = env.thermal
        c.lowPower = env.lowPower
        c.manyCores = env.manyCores
        return c
    }

    public func setPenDown(_ down: Bool) {
        input.penDown = down
        inputChanged = .now
        if !down { wakeWaiters() }
    }

    public func setScrolling(_ on: Bool) {
        input.scrolling = on
        inputChanged = .now
        if !on { wakeWaiters() }
    }

    /// From the main thread (touch and scroll callbacks): never waits.
    public nonisolated func penDown(_ down: Bool) { Task { await setPenDown(down) } }
    public nonisolated func scrolling(_ on: Bool) { Task { await setScrolling(on) } }

    /// Items running right now (both lanes).
    public var runningCount: Int { running + visibleRunning }

    /// Kinds whose result is on screen (sidebar thumbnails) take turns of their own, with the same
    /// pen, scroll, heat and power rules; the rest share the background turns.
    public static func isVisible(_ kind: Kind) -> Bool { kind == .thumbnails }

    /// Waits for a turn, runs `body`, frees the turn. Cancellation while waiting throws
    /// `CancellationError` and `body` never runs.
    public func run<T: Sendable>(_ kind: Kind, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
        let visible = Self.isVisible(kind)
        try await acquire(visible: visible)
        started[kind, default: 0] += 1
        defer {
            if visible { visibleRunning -= 1 } else { running -= 1 }
            wakeWaiters()
        }
        return try await Self.atMostUtility(body)
    }

    /// Runs `body` in its own task at `.utility` (or the caller's priority when that is
    /// lower, so background maintenance stays background). The caller waits through a continuation,
    /// not `Task.value`: awaiting `.value` from a higher-priority task escalates the awaited task to
    /// that priority, which is what kept started items above utility before. Cancelling the caller
    /// cancels `body`, as when it ran inline. Work that must stay faster (blank sidebar cells)
    /// starts its own higher-priority task inside `body`.
    static func atMostUtility<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) async throws -> T {
        let priority = min(Task.currentPriority, .utility)
        let work = Task.detached(priority: priority) { try await body() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<T, Error>) in
                // A relay at the same priority: nothing waits on `work.value` from above.
                Task.detached(priority: priority) { c.resume(with: await work.result) }
            }
        } onCancel: {
            work.cancel()
        }
    }

    private func acquire(visible: Bool) async throws {
        while true {
            try Task.checkCancellation()
            looks += 1
            let c = conditions
            if !Policy.isPaused(c), (visible ? visibleRunning : running) < Policy.limit(c) {
                if visible { visibleRunning += 1 } else { running += 1 }
                let spacing = Policy.spacing(c)
                if spacing > .zero {
                    do { try await Task.sleep(for: spacing) } catch {
                        if visible { visibleRunning -= 1 } else { running -= 1 }
                        throw error
                    }
                }
                return
            }
            await waitForSignal()
        }
    }

    // MARK: Signals

    /// Suspends until a signal, the batch's fallback timer or cancellation. The caller looks again.
    private func waitForSignal() async {
        observeEnvironment()
        let id = nextWaiter
        nextWaiter += 1
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                // Same actor turn as the caller's look: no signal can slip in between.
                if Task.isCancelled { return c.resume() }
                waiters[id] = c
                armFallback()
            }
        } onCancel: {
            Task { await self.resumeWaiter(id) }
        }
    }

    private func resumeWaiter(_ id: Int) {
        waiters.removeValue(forKey: id)?.resume()
        if waiters.isEmpty { fallbackTimer?.cancel(); fallbackTimer = nil }
    }

    /// Every waiting item looks again (they re-wait when they still cannot start).
    private func wakeWaiters() {
        fallbackTimer?.cancel()
        fallbackTimer = nil
        let all = waiters
        waiters.removeAll()
        for c in all.values { c.resume() }
    }

    private func armFallback() {
        guard fallbackTimer == nil else { return }
        let paused = input.penDown || input.scrolling
        let staleIn = paused ? Policy.staleInput - (ContinuousClock.now - inputChanged) : nil
        let delay = Policy.nextLook(fallback: fallback, staleIn: staleIn)
        fallbackTimer = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.fallbackFired()
        }
    }

    private func fallbackFired() {
        fallbackTimer = nil
        wakeWaiters()
    }

    /// Heat and Low Power changes can raise the limit or shorten the spacing: wake the waiters.
    private func observeEnvironment() {
        guard observers.isEmpty else { return }
        let names = [ProcessInfo.thermalStateDidChangeNotification, Notification.Name.NSProcessInfoPowerStateDidChange]
        observers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                Task { await self?.wakeWaiters() }
            }
        }
    }
}
