import Foundation

/// What Nib remembers about tips, stored as one JSON value in UserDefaults under `key`. Troubleshooting > Restore
/// Lessons removes the key (`Lessons.keys`), which shows every tip again. No migration: there are no users.
public struct TipLedger: Codable, Equatable, Sendable {
    /// The UserDefaults key.
    public static let key = "nib.tips.ledger"

    public struct Entry: Codable, Equatable, Sendable {
        /// When the tip first showed. Shown once means done.
        public var shownAt: Date?
        /// When the person did the thing before the tip showed; the tip never shows then.
        public var learnedAt: Date?
        /// How the shown tip went away.
        public var dismissed: TipDismissReason?
        public var dismissedAt: Date?

        public init(shownAt: Date? = nil, learnedAt: Date? = nil, dismissed: TipDismissReason? = nil,
                    dismissedAt: Date? = nil) {
            self.shownAt = shownAt
            self.learnedAt = learnedAt
            self.dismissed = dismissed
            self.dismissedAt = dismissedAt
        }

        /// Shown or learned: the tip never shows again.
        public var isDone: Bool { shownAt != nil || learnedAt != nil }
    }

    /// Per tip, keyed by `TipID.rawValue` (unknown names from a later build are kept as they are).
    public var entries: [String: Entry] = [:]
    /// When the current app session started (see `TipCenter.sessionGap`).
    public var sessionStart: Date?
    /// When the app last went to the background, nil while it is active.
    public var awaySince: Date?

    public init() {}

    public subscript(_ id: TipID) -> Entry {
        get { entries[id.rawValue] ?? Entry() }
        set { entries[id.rawValue] = newValue }
    }

    /// Tips shown (not forced) at or after `date`.
    public func shownCount(since date: Date) -> Int {
        entries.values.reduce(0) { $0 + (($1.shownAt.map { $0 >= date }) == true ? 1 : 0) }
    }

    /// Tips shown on the calendar day of `date`.
    public func shownCount(onDayOf date: Date, calendar: Calendar) -> Int {
        entries.values.reduce(0) { n, e in
            n + ((e.shownAt.map { calendar.isDate($0, inSameDayAs: date) }) == true ? 1 : 0)
        }
    }

    // MARK: Storage

    public static func load(from defaults: UserDefaults) -> TipLedger {
        guard let data = defaults.data(forKey: key),
              let ledger = try? JSONDecoder().decode(TipLedger.self, from: data) else { return TipLedger() }
        return ledger
    }

    public func save(to defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.key)
    }

    public static func reset(in defaults: UserDefaults) {
        defaults.removeObject(forKey: key)
    }
}

/// The Settings > Tips switch, on by default.
public enum TipSettings {
    /// The UserDefaults key of the switch (a Bool; missing means on).
    public static let enabledKey = "nib.tips.enabled"

    public static func isEnabled(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: enabledKey) as? Bool ?? true
    }
}
