import Foundation
@testable import NibTips

/// A clock the test moves by hand.
@MainActor final class TestClock {
    var now: Date
    init(_ start: Date = Date(timeIntervalSince1970: 1_800_000_000)) { now = start }
    func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
}

/// A scheduler that runs work only when the test says time has passed.
@MainActor final class TestScheduler {
    private var jobs: [(at: Date, work: @MainActor () -> Void)] = []
    let clock: TestClock
    init(clock: TestClock) { self.clock = clock }

    var schedule: TipScheduler {
        { [unowned self] delay, work in jobs.append((clock.now.addingTimeInterval(delay), work)) }
    }

    /// Moves the clock and runs every job now due.
    func advance(_ seconds: TimeInterval) {
        clock.advance(seconds)
        let due = jobs.filter { $0.at <= clock.now }
        jobs.removeAll { $0.at <= clock.now }
        for job in due { job.work() }
    }
}

@MainActor final class TestPresenter: TipPresenter {
    var anchors: Set<TipID>? = nil // nil: every anchor is on screen
    var shown: [(TipID, Bool)] = []
    var hidden: [(TipID, TipDismissReason)] = []

    func showTip(_ id: TipID, forced: Bool) -> Bool {
        guard anchors?.contains(id) ?? true else { return false }
        shown.append((id, forced))
        return true
    }

    func hideTip(_ id: TipID, reason: TipDismissReason) { hidden.append((id, reason)) }
    var shownIDs: [TipID] { shown.map(\.0) }
}

/// A center on a fresh defaults suite, with a clock, a scheduler and a presenter.
@MainActor struct Rig {
    let defaults: UserDefaults
    let clock: TestClock
    let scheduler: TestScheduler
    let presenter = TestPresenter()
    let center: TipCenter
    var records: [TipFieldRecord] { recorder.records }
    private let recorder = Recorder()

    final class Recorder { var records: [TipFieldRecord] = [] }

    init(arguments: [String] = [], path: OnboardingPath? = nil, defaults: UserDefaults? = nil,
         clock: TestClock = TestClock(), calendar: Calendar = Rig.utc) {
        let defaults = defaults ?? UserDefaults(suiteName: "NibTipsTests-\(UUID().uuidString)")!
        self.defaults = defaults
        self.clock = clock
        scheduler = TestScheduler(clock: clock)
        if let path { defaults.set(path.rawValue, forKey: OnboardingPath.key) }
        center = TipCenter(defaults: defaults, options: TipLaunchOptions(arguments: arguments),
                           now: { [clock] in clock.now }, calendar: calendar, schedule: scheduler.schedule)
        center.presenter = presenter
        let recorder = recorder
        center.onRecord = { recorder.records.append($0) }
    }

    /// A new launch on the same defaults and clock. The center holds its presenter weakly: keep the returned rig
    /// alive while the center is used (`withExtendedLifetime`).
    func relaunch(arguments: [String] = []) -> Rig {
        Rig(arguments: arguments, defaults: defaults, clock: clock)
    }

    static var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }
}
