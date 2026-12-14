import Foundation

/// When the iCloud listing is read.
///
/// While a window shows the library, every metadata batch is read, as before. While none does (on the iPad the
/// editor's full-screen cover hides it), a batch is not read: it marks the listing stale, and the stale listing is
/// read later, once:
/// - `hiddenInterval` after the first unread batch (a slow catch-up);
/// - sooner, `outsideSpacing` after the last read, when a batch changed something other than the documents open in
///   this process (another device's rename, a new or removed item, a conflict, a download), so tabs and conflict
///   resolution keep up within seconds;
/// - at once when the library shows again, when the app goes to the background, and when anything asks for a fresh
///   listing (a rescan).
///
/// In a field log, writing in iCloud mode read the listing about 37 times a minute under the
/// editor, about 11 ms of main thread each at 279 items, for the app's own saves. Pure, unit tested; the clock is
/// passed in.
public struct ListingPacer: Sendable, Equatable {
    /// What a metadata batch changed.
    public enum Batch: Sendable, Equatable {
        /// Only documents open in this process (the app's own saves and their uploads).
        case ownOnly
        /// Something else, or the batch did not say what it changed.
        case outside
    }

    public enum Action: Sendable, Equatable {
        /// Read the listing now.
        case read
        /// Nothing to read before this time (arm a timer for it).
        case wait(until: ContinuousClock.Instant)
        /// Nothing to read.
        case none
    }

    public static let hiddenInterval: Duration = .seconds(30)
    public static let outsideSpacing: Duration = .seconds(5)

    /// False: every batch is read, shown or hidden (the older behaviour, `-NibListingWhileHidden YES`).
    public var pausesWhileHidden: Bool
    public private(set) var libraryShown = true
    /// The first batch not read yet; nil while the listing is current.
    public private(set) var staleSince: ContinuousClock.Instant?
    /// An unread batch changed something outside the documents open here.
    public private(set) var outsidePending = false
    public private(set) var lastRead: ContinuousClock.Instant?

    public init(pausesWhileHidden: Bool = true) {
        self.pausesWhileHidden = pausesWhileHidden
    }

    public var isStale: Bool { staleSince != nil }
    /// Batches are left unread now.
    public var isPaused: Bool { pausesWhileHidden && !libraryShown }

    /// A metadata batch arrived.
    public mutating func batch(_ kind: Batch, now: ContinuousClock.Instant) -> Action {
        guard isPaused else { return .read }
        if staleSince == nil { staleSince = now }
        if kind == .outside { outsidePending = true }
        return due(now: now)
    }

    /// The library shows (`true`) in some window, or in none. Showing it with a stale listing reads it at once.
    public mutating func setLibraryShown(_ shown: Bool) -> Action {
        libraryShown = shown
        return shown && isStale ? .read : .none
    }

    /// The listing is wanted now (background, a rescan): read it when stale.
    public func catchUp() -> Action { isStale ? .read : .none }

    /// When the stale listing is to be read: `.read` once that time has come.
    public func due(now: ContinuousClock.Instant) -> Action {
        guard let staleSince else { return .none }
        if !isPaused { return .read }
        var deadline = staleSince + Self.hiddenInterval
        if outsidePending {
            let spaced = lastRead.map { $0 + Self.outsideSpacing } ?? now
            deadline = min(deadline, spaced)
        }
        return now >= deadline ? .read : .wait(until: deadline)
    }

    /// The listing was read (for any reason).
    public mutating func didRead(now: ContinuousClock.Instant) {
        lastRead = now
        staleSince = nil
        outsidePending = false
    }

    /// Whether the library counts as shown, from each registered window's vote. No window registered yet (a launch
    /// before its first window registers) counts as shown, so the listing is read as before until a window says
    /// otherwise.
    public static func libraryShown(votes: [Bool]) -> Bool {
        votes.isEmpty || votes.contains(true)
    }

    /// What a batch changed, from its added, removed and changed items. `changed` nil: the batch did not list its
    /// changes; it, or an item without a URL, counts as outside. `openHere`: the documents open in this process,
    /// `listed`: the notebooks the last read listed (`ClosingPackages.key` of each). A changed item at a path the last
    /// read did not list was renamed or moved (here or on another device): outside, so tabs follow it soon.
    public static func classify(added: Int, removed: Int, changed: [URL?]?, openHere: Set<String>,
                                listed: Set<String>) -> Batch {
        guard added == 0, removed == 0, let changed, !changed.isEmpty else { return .outside }
        let own = changed.allSatisfy { url in
            guard let url else { return false }
            let key = ClosingPackages.key(url)
            return openHere.contains(key) && listed.contains(key)
        }
        return own ? .ownOnly : .outside
    }
}

/// How a new listing differs from the last one, for the library's rescans.
public enum ListingChange: Sendable, Equatable {
    /// Nothing a rescan would see (at most upload states).
    case none
    /// Only the modified dates of documents open in this process: a rescan can wait until the library shows.
    case ownDates
    /// Something a rescan must see now.
    case rescan
}

extension LibraryListing {
    /// `openHere`: the documents open in this process (`ClosingPackages.key` of each), asked only for a change beyond
    /// upload states. `ownDates` is only reported when it is given; without it every structural change is `rescan`
    /// (the older behaviour).
    public static func change(from old: [LibraryEntry], to new: [LibraryEntry],
                              openHere: (() -> Set<String>)? = nil) -> ListingChange {
        let a = withoutUploadState(old), b = withoutUploadState(new)
        if a == b { return .none }
        guard let openHere = openHere?(), !openHere.isEmpty else { return .rescan }
        func undated(_ entries: [LibraryEntry]) -> [LibraryEntry] {
            entries.map { e in
                guard e.kind == .notebook, openHere.contains(ClosingPackages.key(e.url)) else { return e }
                var e = e
                e.modified = nil
                return e
            }
        }
        return undated(a) == undated(b) ? .ownDates : .rescan
    }
}
