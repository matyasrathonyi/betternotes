import Foundation

/// Housekeeping the library runs after it loads (storage decision 5.1.4): the Recently Deleted
/// purge and snapshot pruning. Both wait for the first gather, so nothing is deleted on the
/// strength of an incomplete iCloud listing.
public enum LibraryMaintenance {
    public struct Report: Sendable, Equatable {
        public var purged: [TrashItem] = []
        /// Expired items left for a later launch (per-purge limit).
        public var purgeDeferred = 0
        /// The purge was skipped because the device clock looks wrong.
        public var purgeRefusedClockLooksWrong = false
        public var prunedSnapshots: [SnapshotInfo] = []
        public init() {}
    }

    public static func run(gather: GatherState, trash: TrashStore, snapshots: SnapshotStore,
                           now: Date = Date()) async throws -> Report {
        var report = Report()
        guard gather == .gathered else { return report }
        report.prunedSnapshots = await snapshots.prune(now: now)
        let purge = try await trash.purge(now: now, gather: gather)
        report.purged = purge.purged
        report.purgeDeferred = purge.deferred
        report.purgeRefusedClockLooksWrong = purge.refusedClockLooksWrong
        return report
    }
}
