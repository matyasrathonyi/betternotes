import Foundation

/// Shows and hides a tip at its anchor. The app's tip view (lot L1) behind the editor's hooks (lot L3).
@MainActor public protocol TipPresenter: AnyObject {
    /// Shows `id` at its anchor. Returns false when the anchor is not on screen (the control is hidden from the
    /// toolbar, the editor is gone): the tip is then not shown and nothing is recorded.
    func showTip(_ id: TipID, forced: Bool) -> Bool
    /// Takes the shown tip away (the center decided: pen down, a forced tip, or a `dismiss` call).
    func hideTip(_ id: TipID, reason: TipDismissReason)
}

/// What the app reports about the screen; the center decides from these facts. Pen state goes through
/// `penDown()` and `penUp()`.
public struct TipConditions: Equatable, Sendable {
    /// A popover, sheet, menu or alert is up.
    public var overlayUp = false
    public var keyboardUp = false
    /// The page is scrolling or zooming.
    public var scrolling = false
    /// The onboarding cover is on screen.
    public var onboardingCover = false
    /// A notebook is presented on an external screen.
    public var externalPresentation = false

    public init(overlayUp: Bool = false, keyboardUp: Bool = false, scrolling: Bool = false,
                onboardingCover: Bool = false, externalPresentation: Bool = false) {
        self.overlayUp = overlayUp
        self.keyboardUp = keyboardUp
        self.scrolling = scrolling
        self.onboardingCover = onboardingCover
        self.externalPresentation = externalPresentation
    }
}

/// Why a tip does not show and is dropped. It can trigger again later unless it is `done`.
public enum TipBlock: String, Equatable, Sendable {
    /// Settings > Tips is off, or `-NibTips off`.
    case disabled
    /// A UI test launch (`TipLaunchOptions.underUITests`) without `-NibTips on`.
    case uiTests
    /// Shown or learned before.
    case done
    /// The person came through the notebook import and the tip is one that path skips (`TipID.sameInImportSource`).
    case importPath
    /// A notebook is on an external screen (only `presentLaser` shows then).
    case presenting
    /// A tip already showed in this app session.
    case sessionLimit
    /// Two tips already showed today.
    case dayLimit
    /// The presenter found no anchor.
    case noAnchor
}

/// Why a tip waits. A waiting tip shows when the reason clears, within `TipCenter.pendingLifetime`.
public enum TipWait: String, Equatable, Sendable {
    case onboarding
    case tipOnScreen
    /// The pen is down or was lifted less than `TipCenter.penRest` ago.
    case writing
    case overlay
    case keyboard
    case scrolling
}

public enum TipVerdict: Equatable, Sendable {
    case show
    case wait(TipWait)
    case never(TipBlock)
}

/// A tip record for the field log. The app turns it into an `InkFieldRecorder` event:
/// `InkFieldRecorder.event(record.name, record.fields)`.
public enum TipFieldRecord: Equatable, Sendable {
    /// `trigger` names a trigger that is not the tip's own (`FirstPause.trigger`), nil otherwise.
    case shown(TipID, forced: Bool, trigger: String? = nil)
    case dismissed(TipID, reason: TipDismissReason, after: TimeInterval)
    case learned(TipID)

    public var name: String {
        switch self {
        case .shown: "tip.shown"
        case .dismissed: "tip.dismissed"
        case .learned: "tip.learned"
        }
    }

    public var fields: [String: Any] {
        switch self {
        case .shown(let id, let forced, let trigger):
            if let trigger { ["tip": id.rawValue, "forced": forced, "trigger": trigger] }
            else { ["tip": id.rawValue, "forced": forced] }
        case .dismissed(let id, let reason, let after):
            ["tip": id.rawValue, "reason": reason.rawValue, "seconds": (after * 10).rounded() / 10]
        case .learned(let id): ["tip": id.rawValue]
        }
    }
}

/// Runs `work` on the main actor after `delay` seconds. Tests pass a manual one.
public typealias TipScheduler = @MainActor (_ delay: TimeInterval, _ work: @escaping @MainActor () -> Void) -> Void

/// Decides when a tip shows:
/// - triggered by a situation (`handle(_:)` or `request(_:)`, or the first writing pause, `FirstPause`), never by a
///   timer alone or at launch;
/// - one tip on screen at a time;
/// - at most `perSession` new tips per app session (back in the foreground after `sessionGap` away starts a new
///   one) and `perDay` per calendar day; `-NibTips all` lifts both;
/// - never while writing: it waits until the pen has been up `penRest`, with no overlay, keyboard or scrolling;
///   pen down puts a shown tip away (counts as seen);
/// - never twice: shown once means done, and doing the thing first (`used(_:)`) marks it learned;
/// - not during the onboarding cover, not while presenting on an external screen (except `presentLaser`), not under
///   UI tests unless turned on, not when Settings > Tips is off;
/// - a person who came through the notebook import skips the tips `TipID.sameInImportSource` lists.
@MainActor public final class TipCenter {
    public static let penRest: TimeInterval = 1.5
    public static let sessionGap: TimeInterval = 30 * 60
    public static let perSession = 1
    public static let perDay = 2
    /// A tip that waits longer than this has lost its moment and is dropped (it can trigger again).
    public static let pendingLifetime: TimeInterval = 30

    public static let mainScheduler: TipScheduler = { delay, work in
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            work()
        }
    }

    public weak var presenter: (any TipPresenter)?
    /// Called with every shown, dismissed and learned record (the app writes them to the field log).
    public var onRecord: ((TipFieldRecord) -> Void)?

    /// What the app reports about the screen. A change shows a waiting tip once nothing holds it back.
    public var conditions = TipConditions() {
        didSet { if conditions != oldValue { evaluatePending() } }
    }

    /// The tip on screen.
    public private(set) var current: TipID?
    /// The tip waiting for its moment.
    public private(set) var pending: TipID?
    /// `-NibTip <id>`: the app asks for this tip once its anchor is on screen (`request(_:)` shows it at once).
    public var forced: TipID? { options.forced }
    public let options: TipLaunchOptions
    /// The Pencil seen so far (the app reports it): `FirstPause` offers `pencilSqueeze` only after a Pencil Pro.
    public var pencil: PencilKind = .none

    private let defaults: UserDefaults
    private let now: () -> Date
    private let calendar: Calendar
    private let path: () -> OnboardingPath?
    private let schedule: TipScheduler
    private var triggers = TipTriggers()
    private var penIsDown = false
    private var lastPenUp: Date?
    private var pendingSince: Date?
    private var currentForced = false
    private var currentShownAt: Date?
    private var forcedDone = false
    /// `FirstPause`: pen strokes this session, whether it showed its tip, and the pen down count that cancels a rest.
    private var sessionStrokes = 0
    private var firstPauseDone = false
    private var penDowns = 0
    /// `FirstPause.tips`; tests set their own list.
    var firstPauseTips = FirstPause.tips

    /// - Parameters:
    ///   - path: the onboarding path; by default `OnboardingPath.stored(in: defaults)`.
    public init(defaults: UserDefaults = .standard,
                options: TipLaunchOptions = TipLaunchOptions(arguments: ProcessInfo.processInfo.arguments),
                now: @escaping () -> Date = Date.init,
                calendar: Calendar = .current,
                path: (() -> OnboardingPath?)? = nil,
                schedule: @escaping TipScheduler = TipCenter.mainScheduler) {
        self.defaults = defaults
        self.options = options
        self.now = now
        self.calendar = calendar
        self.path = path ?? { OnboardingPath.stored(in: defaults) }
        self.schedule = schedule
        if options.reset { TipLedger.reset(in: defaults) }
        startSession(launch: true)
    }

    // MARK: App state

    /// The app came to the foreground. After `sessionGap` away a new session starts.
    public func appDidBecomeActive() { startSession(launch: false) }

    /// The app went to the background.
    public func appDidEnterBackground() {
        var ledger = self.ledger
        ledger.awaySince = now()
        save(ledger)
    }

    public func penDown() {
        penIsDown = true
        penDowns += 1
        if current != nil { dismiss(.penDown) }
    }

    public func penUp() {
        penIsDown = false
        lastPenUp = now()
        if pending != nil { schedule(Self.penRest) { [weak self] in self?.evaluatePending() } }
        sessionStrokes += 1
        guard !firstPauseTips.isEmpty, !firstPauseDone, sessionStrokes >= FirstPause.strokes else { return }
        let downs = penDowns
        schedule(FirstPause.rest) { [weak self] in
            guard let self, penDowns == downs, !penIsDown else { return }
            firstPause()
        }
    }

    // MARK: Triggers

    /// Feeds a counted event; any tip it triggers is requested.
    public func handle(_ event: TipEvent) {
        let ledger = self.ledger
        for id in triggers.handle(event, at: now(), isDone: { ledger[$0].isDone }) {
            request(id)
        }
    }

    /// A tip's moment came. Shows it now, keeps it waiting, or drops it; returns which.
    @discardableResult public func request(_ id: TipID) -> TipVerdict {
        if id == options.forced, !forcedDone { return showForced(id) }
        let verdict = verdict(for: id)
        switch verdict {
        case .show:
            return present(id)
        case .wait(let reason):
            if pending != id {
                pending = id
                let since = now()
                pendingSince = since
                // It loses its moment on time, also when nothing changes meanwhile (battery: the editor's overlay
                // watch runs while a tip waits, AUDIT 3.5).
                schedule(Self.pendingLifetime) { [weak self] in self?.expirePending(since: since) }
            }
            if reason == .writing, !penIsDown {
                let left = Self.penRest - now().timeIntervalSince(lastPenUp ?? .distantPast)
                schedule(max(0, left)) { [weak self] in self?.evaluatePending() }
            }
        case .never:
            if pending == id { pending = nil }
        }
        return verdict
    }

    /// The person did what `id` teaches: a shown tip goes away (`usedControl`), an unseen one never shows.
    public func used(_ id: TipID) {
        if current == id {
            dismiss(.usedControl)
            return
        }
        if pending == id { pending = nil }
        var ledger = self.ledger
        guard !ledger[id].isDone else { return }
        ledger[id].learnedAt = now()
        save(ledger)
        onRecord?(.learned(id))
    }

    /// The shown tip goes away ("Got it", a tap outside, its anchor gone). The presenter is told to hide it.
    public func dismiss(_ reason: TipDismissReason) {
        guard let id = current else { return }
        let at = now()
        if !currentForced {
            var ledger = self.ledger
            ledger[id].dismissed = reason
            ledger[id].dismissedAt = at
            save(ledger)
        }
        current = nil
        currentForced = false
        presenter?.hideTip(id, reason: reason)
        onRecord?(.dismissed(id, reason: reason, after: at.timeIntervalSince(currentShownAt ?? at)))
        currentShownAt = nil
        evaluatePending()
    }

    // MARK: Rules

    /// Whether `id` would show now, without changing anything.
    public func verdict(for id: TipID) -> TipVerdict {
        guard TipSettings.isEnabled(in: defaults), !options.off else { return .never(.disabled) }
        guard options.allowsTips else { return .never(.uiTests) }
        let ledger = self.ledger
        if ledger[id].isDone { return .never(.done) }
        if id.sameInImportSource, path() == .imported { return .never(.importPath) }
        if conditions.externalPresentation, !id.showsWhilePresenting { return .never(.presenting) }
        let at = now()
        if !options.noLimits {
            if ledger.shownCount(since: ledger.sessionStart ?? at) >= Self.perSession { return .never(.sessionLimit) }
            if ledger.shownCount(onDayOf: at, calendar: calendar) >= Self.perDay { return .never(.dayLimit) }
        }
        if conditions.onboardingCover { return .wait(.onboarding) }
        if current != nil { return .wait(.tipOnScreen) }
        if penIsDown { return .wait(.writing) }
        if let up = lastPenUp, at.timeIntervalSince(up) < Self.penRest { return .wait(.writing) }
        if conditions.overlayUp { return .wait(.overlay) }
        if conditions.keyboardUp { return .wait(.keyboard) }
        if conditions.scrolling { return .wait(.scrolling) }
        return .show
    }

    /// Forgets every shown and learned tip (Restore Lessons removes the same key).
    public func reset() {
        TipLedger.reset(in: defaults)
        startSession(launch: true)
    }

    /// The stored ledger. Read from UserDefaults each time, so Restore Lessons takes effect at once.
    public var ledger: TipLedger { TipLedger.load(from: defaults) }

    // MARK: Private

    private func save(_ ledger: TipLedger) { ledger.save(to: defaults) }

    private func startSession(launch: Bool) {
        var ledger = self.ledger
        let at = now()
        let away = ledger.awaySince.map { at.timeIntervalSince($0) }
        // At launch an unknown gap (no background seen: a fresh install or a crash) also starts a new session.
        let isNew = ledger.sessionStart == nil || (away.map { $0 >= Self.sessionGap } ?? launch)
        if isNew {
            ledger.sessionStart = at
            triggers.reset()
            sessionStrokes = 0
            firstPauseDone = false
        }
        ledger.awaySince = nil
        save(ledger)
    }

    /// `FirstPause`: the pen rested; the first tip of its list that may show now shows.
    private func firstPause() {
        guard !firstPauseDone, current == nil else { return }
        let ledger = self.ledger
        guard ledger.shownCount(since: ledger.sessionStart ?? now()) == 0 else {
            firstPauseDone = true
            return
        }
        for id in firstPauseTips where id != .pencilSqueeze || pencil == .squeeze {
            guard case .show = verdict(for: id) else { continue }
            if case .show = present(id, trigger: FirstPause.trigger) {
                firstPauseDone = true
                return
            }
        }
    }

    private func present(_ id: TipID, trigger: String? = nil) -> TipVerdict {
        guard let presenter, presenter.showTip(id, forced: false) else {
            if pending == id { pending = nil }
            return .never(.noAnchor)
        }
        let at = now()
        var ledger = self.ledger
        ledger[id].shownAt = at
        save(ledger)
        current = id
        currentForced = false
        currentShownAt = at
        if pending == id { pending = nil }
        onRecord?(.shown(id, forced: false, trigger: trigger))
        return .show
    }

    private func showForced(_ id: TipID) -> TipVerdict {
        pending = nil
        if current != nil { dismiss(.replaced) }
        guard let presenter, presenter.showTip(id, forced: true) else { return .never(.noAnchor) }
        forcedDone = true
        current = id
        currentForced = true
        currentShownAt = now()
        onRecord?(.shown(id, forced: true))
        return .show
    }

    /// The tip that started waiting at `since` and still waits is dropped (it can trigger again).
    private func expirePending(since: Date) {
        guard pending != nil, pendingSince == since else { return }
        pending = nil
    }

    private func evaluatePending() {
        guard let id = pending, current == nil else { return }
        if let since = pendingSince, now().timeIntervalSince(since) > Self.pendingLifetime {
            pending = nil
            return
        }
        request(id)
    }
}
