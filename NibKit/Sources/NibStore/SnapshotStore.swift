import Foundation
import NibFormat

public enum SnapshotReason: String, Codable, Sendable, CaseIterable {
    case sessionStart, periodic, beforeConflict, beforeMigration, manual
    /// Before a notebook's PencilKit strokes first become Nib Ink strokes: the original ink.
    case beforeInkConversion

    /// Reasons that are skipped when a snapshot from the last 10 minutes exists.
    var isThrottled: Bool { self == .sessionStart || self == .periodic }
}

public struct SnapshotInfo: Sendable, Hashable {
    public let notebookID: String
    /// `Snapshots/<notebookID>/<stamp>-<reason>/`
    public let folder: URL
    /// The copied package inside `folder`.
    public let package: URL
    public let date: Date
    public let reason: SnapshotReason
    public let bytes: Int64
}

/// Retention rules. Pure, unit tested.
public enum SnapshotPolicy {
    public static let minimumInterval: TimeInterval = 10 * 60
    public static let keepLatest = 5
    public static let dailyDays = 7
    public static let byteCap: Int64 = 1 << 30
    /// All notebooks together. Logical sizes: APFS clones share blocks with the live
    /// package until files change, so real disk use is lower.
    public static let globalByteCap: Int64 = 2 << 30

    /// True when a throttled snapshot should be skipped because a recent one exists.
    public static func shouldSkip(_ reason: SnapshotReason, existing: [SnapshotInfo], now: Date) -> Bool {
        guard reason.isThrottled else { return false }
        return existing.contains { now.timeIntervalSince($0.date) < minimumInterval && $0.date <= now }
    }

    /// Snapshots to delete, per notebook: keep the newest `keepLatest`, plus the newest of each UTC day
    /// for `dailyDays` days, then drop the oldest kept ones while the total is over `byteCap`.
    /// Then, across all notebooks, the oldest kept snapshots go while the total is over
    /// `globalByteCap`. The newest snapshot of a notebook is never deleted, nor its newest `beforeInkConversion`
    /// one (the only copy of the ink as PencilKit drew it).
    public static func toDelete(_ snaps: [SnapshotInfo], now: Date, keepLatest: Int = keepLatest,
                                dailyDays: Int = dailyDays, byteCap: Int64 = byteCap,
                                globalByteCap: Int64 = globalByteCap) -> [SnapshotInfo] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        var out: [SnapshotInfo] = []
        var survivors: [SnapshotInfo] = []
        var newest = Set<URL>()
        for (_, group) in Dictionary(grouping: snaps, by: \.notebookID) {
            let sorted = group.sorted { $0.date > $1.date }
            let pinned = sorted.first { $0.reason == .beforeInkConversion }?.folder
            if let pinned { newest.insert(pinned) }
            var keep = Set(sorted.prefix(keepLatest).map(\.folder))
            if let pinned { keep.insert(pinned) }
            var days = Set<DateComponents>()
            for s in sorted where now.timeIntervalSince(s.date) < Double(dailyDays) * 86_400 {
                let day = cal.dateComponents([.year, .month, .day], from: s.date)
                if days.insert(day).inserted { keep.insert(s.folder) }
            }
            var kept = sorted.filter { keep.contains($0.folder) }
            var total = kept.reduce(Int64(0)) { $0 + $1.bytes }
            while total > byteCap, kept.count > 1,
                  let k = kept.indices.dropFirst().last(where: { kept[$0].folder != pinned }) {
                let oldest = kept.remove(at: k)
                keep.remove(oldest.folder)
                total -= oldest.bytes
            }
            out += sorted.filter { !keep.contains($0.folder) }
            survivors += kept
            if let first = sorted.first { newest.insert(first.folder) }
        }
        var total = survivors.reduce(Int64(0)) { $0 + $1.bytes }
        for s in survivors.sorted(by: { $0.date < $1.date }) where total > globalByteCap && !newest.contains(s.folder) {
            out.append(s)
            total -= s.bytes
        }
        return out.sorted { $0.date < $1.date }
    }
}

/// Local copies of notebooks outside iCloud (`Application Support/Nib/Snapshots`).
public actor SnapshotStore {
    public let root: StorageRoot
    private let io: PackageIO

    public init(root: StorageRoot, io: PackageIO = PackageIO(label: "nib.snapshots")) {
        self.root = root
        self.io = io
    }

    /// Copies the package (a clone on APFS). Returns nil when skipped by the 10-minute rule.
    /// `presenter`: the open package's own presenter, so the copy does not ask that package to save
    /// (it may be the package's own flush that takes the snapshot).
    @discardableResult
    public func take(_ package: URL, notebookID: String, reason: SnapshotReason,
                     now: Date = Date(), presenter: NotebookPresenter? = nil) async throws -> SnapshotInfo? {
        if SnapshotPolicy.shouldSkip(reason, existing: list(notebookID: notebookID, sizes: false), now: now) { return nil }
        // A clone costs little on APFS, but under the reserve the snapshot is skipped and the caller
        // says so (the save itself goes ahead).
        try FreeSpace.check(0, at: root.snapshots)
        try root.prepareLocalFolders()
        let base = root.snapshots.appending(path: safeComponent(notebookID), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let folder = uniqueURL(in: base, stem: "\(Stamp.string(now))-\(reason.rawValue)", ext: nil, separator: "-")
        let name = package.lastPathComponent
        let copy = folder.appending(path: name)
        try await io.read(package, presenter: presenter, timeout: .seconds(60)) { src in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: src, to: copy)
        }
        let bytes = directorySize(copy)
        Self.writeSize(bytes, in: folder)
        return SnapshotInfo(notebookID: notebookID, folder: folder, package: copy, date: now,
                            reason: reason, bytes: bytes)
    }

    /// `.snapshot.json` next to the copy: its size, measured once when it was taken,
    /// so listing never walks every file again. Hidden, so it is never taken for the package.
    static let sizeFileName = ".snapshot.json"
    private struct SizeFile: Codable { var bytes: Int64 }

    static func writeSize(_ bytes: Int64, in folder: URL) {
        try? JSONEncoder().encode(SizeFile(bytes: bytes)).write(to: folder.appending(path: sizeFileName), options: .atomic)
    }

    static func readSize(in folder: URL) -> Int64? {
        guard let data = try? Data(contentsOf: folder.appending(path: sizeFileName)) else { return nil }
        return (try? JSONDecoder().decode(SizeFile.self, from: data))?.bytes
    }

    /// `sizes: false` reads names and dates only (bytes is 0), for the 10-minute rule.
    public func list(notebookID: String, sizes: Bool = true) -> [SnapshotInfo] {
        let base = root.snapshots.appending(path: safeComponent(notebookID), directoryHint: .isDirectory)
        return entries(in: base, notebookID: notebookID, sizes: sizes)
    }

    public func listAll() -> [SnapshotInfo] {
        let fm = FileManager.default
        let ids = (try? fm.contentsOfDirectory(atPath: root.snapshots.path)) ?? []
        return ids.filter { !$0.hasPrefix(".") }.flatMap {
            entries(in: root.snapshots.appending(path: $0, directoryHint: .isDirectory), notebookID: $0)
        }
    }

    /// Deletes what `SnapshotPolicy.toDelete` selects. Returns what was deleted.
    @discardableResult
    public func prune(now: Date = Date()) -> [SnapshotInfo] {
        let doomed = SnapshotPolicy.toDelete(listAll(), now: now)
        for s in doomed { try? FileManager.default.removeItem(at: s.folder) }
        return doomed
    }

    private func entries(in base: URL, notebookID: String, sizes: Bool = true) -> [SnapshotInfo] {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: base.path)) ?? []
        return names.compactMap { name -> SnapshotInfo? in
            guard name.count > 16, let date = Stamp.date(name.prefix(15)) else { return nil }
            let rest = name.dropFirst(16).split(separator: "-").first.map(String.init) ?? ""
            guard let reason = SnapshotReason(rawValue: rest) else { return nil }
            let folder = base.appending(path: name, directoryHint: .isDirectory)
            let inner = ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).first { !$0.hasPrefix(".") }
            guard let inner else { return nil }
            let package = folder.appending(path: inner)
            var bytes: Int64 = 0
            if sizes {
                if let stored = Self.readSize(in: folder) {
                    bytes = stored
                } else {
                    // Taken before sizes were stored: measure once and remember.
                    bytes = directorySize(package)
                    Self.writeSize(bytes, in: folder)
                }
            }
            return SnapshotInfo(notebookID: notebookID, folder: folder, package: package, date: date,
                                reason: reason, bytes: bytes)
        }.sorted { $0.date < $1.date }
    }

    private func safeComponent(_ s: String) -> String {
        NameRules.sanitize(s)
    }
}

/// Unreadable files are copied here, never renamed inside the shared package.
public enum Quarantine {
    /// Copies `file` to `Quarantine/<notebookID>/<name>-<stamp>`. Call inside a coordinated read.
    @discardableResult
    public static func keepCopy(of file: URL, notebookID: String, support: URL, now: Date = Date()) throws -> URL {
        let fm = FileManager.default
        let folder = support.appending(path: "Quarantine", directoryHint: .isDirectory)
            .appending(path: NameRules.sanitize(notebookID), directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let dest = uniqueURL(in: folder, stem: "\(file.lastPathComponent)-\(Stamp.string(now))", ext: nil, separator: "-")
        try fm.copyItem(at: file, to: dest)
        return dest
    }
}
