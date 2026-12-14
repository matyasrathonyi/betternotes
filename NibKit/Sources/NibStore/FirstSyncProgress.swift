import Foundation

/// The library's first sync from iCloud on a device: a progress bar when a user first opens the library, so they know
/// what is going on. Pure and unit tested; the banner only draws `phase`.
///
/// What it can know, and only from the listing it already has (no sync changes):
/// - While the metadata query has not finished its first gather, or while the listing keeps growing, iCloud has not
///   said how many items the library has. The phase is `finding` with the count found so far: an indeterminate bar.
/// - When items are downloading, the total is known: every item listed. The phase is `downloading` with how many of
///   them are on this device: a determinate bar.
/// - When the gather is done, the listing has stopped growing for `growthSettle` and nothing has downloaded for
///   `downloadSettle`, the first sync is over. The phase is `finished` for `finishedShown` (only when the library has
///   items), then `hidden` for good.
///
/// Items iCloud lists but does not download by itself (on iPad and iPhone a notebook downloads when it is opened) do
/// not keep the bar up: the tile's cloud icon says so. A library that gathers empty keeps `finding` for `emptyGrace`,
/// because on a new device the listing can arrive after the first gather.
public struct FirstSyncProgress: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        /// The total is unknown; `found` items listed so far.
        case finding(found: Int)
        /// `done` of `total` listed items are on this device.
        case downloading(done: Int, total: Int)
        /// The first sync just ended with `total` items.
        case finished(total: Int)
        case hidden

        /// 0...1 for a determinate bar, nil for an indeterminate one (or none).
        public var fraction: Double? {
            switch self {
            case .downloading(let done, let total): total > 0 ? min(1, Double(done) / Double(total)) : 0
            case .finished: 1
            case .finding, .hidden: nil
            }
        }

        /// The one line next to the bar.
        public var text: String {
            func items(_ n: Int) -> String { n == 1 ? "1 item" : "\(n) items" }
            switch self {
            case .finding(let found):
                return found == 0 ? "Syncing your library from iCloud" : "Syncing your library from iCloud, \(items(found)) so far"
            case .downloading(let done, let total):
                return "Downloading your library, \(done) of \(items(total))"
            case .finished(let total):
                return "Your library is here, \(items(total))"
            case .hidden:
                return ""
            }
        }

        /// For UI tests: `finding 3`, `downloading 10/120`, `finished 120`, `hidden`.
        public var testValue: String {
            switch self {
            case .finding(let found): "finding \(found)"
            case .downloading(let done, let total): "downloading \(done)/\(total)"
            case .finished(let total): "finished \(total)"
            case .hidden: "hidden"
            }
        }
    }

    /// What the listing says about the library's items (notebooks, text documents, notes; not folders).
    public struct Counts: Sendable, Equatable {
        public var items = 0
        public var onDevice = 0
        public var downloading = 0

        public init(items: Int = 0, onDevice: Int = 0, downloading: Int = 0) {
            self.items = items
            self.onDevice = onDevice
            self.downloading = downloading
        }

        public static func of(_ entries: [LibraryEntry]) -> Counts {
            var c = Counts()
            for e in entries where e.kind == .notebook {
                c.items += 1
                switch e.downloadState {
                case .current, .stale: c.onDevice += 1
                case .downloading: c.downloading += 1
                case .notDownloaded, .error: break
                }
            }
            return c
        }
    }

    public var growthSettle: TimeInterval
    public var downloadSettle: TimeInterval
    public var emptyGrace: TimeInterval
    public var finishedShown: TimeInterval

    public private(set) var phase: Phase = .finding(found: 0)
    private var started: TimeInterval?
    private var gatheredAt: TimeInterval?
    private var lastCount = 0
    private var lastGrowth: TimeInterval?
    private var lastDownload: TimeInterval?
    private var finishedAt: TimeInterval?

    public init(growthSettle: TimeInterval = 5, downloadSettle: TimeInterval = 2, emptyGrace: TimeInterval = 20,
                finishedShown: TimeInterval = 2.5) {
        self.growthSettle = growthSettle
        self.downloadSettle = downloadSettle
        self.emptyGrace = emptyGrace
        self.finishedShown = finishedShown
    }

    /// Whether `update` should be called again later even if the listing does not change (a settle or the finished
    /// line is running out).
    public var needsTick: Bool { phase != .hidden }

    /// Feeds the listing at `now` (seconds on any steady clock) and returns the phase.
    @discardableResult
    public mutating func update(gather: GatherState, counts: Counts, now: TimeInterval) -> Phase {
        if phase == .hidden { return .hidden }
        if started == nil { started = now }
        if let finishedAt {
            if now - finishedAt >= finishedShown { phase = .hidden }
            return phase
        }
        if counts.items > lastCount { lastGrowth = now }
        lastCount = counts.items
        if counts.downloading > 0 { lastDownload = now }

        guard gather == .gathered else {
            phase = .finding(found: counts.items)
            return phase
        }
        if gatheredAt == nil { gatheredAt = now }

        if counts.downloading > 0 {
            phase = .downloading(done: counts.onDevice, total: counts.items)
            return phase
        }
        let growing = lastGrowth.map { now - $0 < growthSettle } ?? false
        let downloadedLately = lastDownload.map { now - $0 < downloadSettle } ?? false
        let emptyWaiting = counts.items == 0 && now - (gatheredAt ?? now) < emptyGrace
        if growing || emptyWaiting {
            phase = .finding(found: counts.items)
            return phase
        }
        if downloadedLately {
            // The last download just ended: hold the bar where it is (no flicker back to finding).
            phase = .downloading(done: counts.onDevice, total: counts.items)
            return phase
        }
        if counts.items == 0 {
            phase = .hidden
        } else {
            finishedAt = now
            phase = .finished(total: counts.items)
        }
        return phase
    }
}

/// DEBUG `-NibSimulateFirstSync <N>`: a first sync of `count` items as a timeline of listings, fed to the same
/// `FirstSyncProgress` the real listing feeds. Times are multiplied by `pace`.
///
/// 0 to 2: gathering, the listing grows to `count`, nothing on the device. 2 to 3.5: gathered, the first items start
/// downloading, none done (0 percent). 3.5 to 8.5: items arrive at an even rate, a few downloading at a time. From 8.5:
/// all on the device.
public struct FirstSyncSimulation: Sendable, Equatable {
    public var count: Int
    public var pace: Double

    public init(count: Int, pace: Double = 1) {
        self.count = max(0, count)
        self.pace = max(0.1, pace)
    }

    public static let gatherEnd = 2.0, downloadsStart = 3.5, downloadsEnd = 8.5
    public var duration: TimeInterval { Self.downloadsEnd * pace }

    /// The gather state and counts `t` seconds after the start.
    public func state(at t: TimeInterval) -> (gather: GatherState, counts: FirstSyncProgress.Counts) {
        let s = t / pace
        if s < Self.gatherEnd {
            let found = Int((Double(count) * max(0, s) / Self.gatherEnd).rounded(.down))
            return (.gathering, .init(items: found))
        }
        let inFlight = min(count, 4)
        if s < Self.downloadsStart {
            return (.gathered, .init(items: count, onDevice: 0, downloading: inFlight))
        }
        if s < Self.downloadsEnd {
            let done = Int((Double(count) * (s - Self.downloadsStart) / (Self.downloadsEnd - Self.downloadsStart)).rounded(.down))
            return (.gathered, .init(items: count, onDevice: done, downloading: min(inFlight, count - done)))
        }
        return (.gathered, .init(items: count, onDevice: count, downloading: 0))
    }
}
