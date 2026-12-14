import Foundation
import NibFormat
import NibMarkdown

/// What a star sits on, as the synced favourites files name it. Stable on every device:
/// - `id:<manifest id>`: a package (notebook, whiteboard, text document, PDF, study set). The id lives in the
///   package's own manifest, so the star follows the package through renames and moves on any device, by any app.
/// - `note:<path>`: a Markdown note, by its path relative to the library's `Documents` folder. A note's bytes are its
///   source, so nothing is written into it; the star follows renames and moves made in Betternotes on any device.
/// - `folder:<path>`: a folder, by its path relative to `Documents`, the same way.
/// A key of a kind this build does not know is kept as it is (a newer build's kind).
public struct FavoriteKey: Hashable, Sendable, Comparable, CustomStringConvertible {
    public let raw: String

    public init(raw: String) { self.raw = raw }

    public static func document(_ manifestID: String) -> FavoriteKey { FavoriteKey(raw: "id:" + manifestID) }
    public static func note(_ path: String) -> FavoriteKey { FavoriteKey(raw: "note:" + path) }
    public static func folder(_ path: String) -> FavoriteKey { FavoriteKey(raw: "folder:" + path) }

    /// The library path of a `note:` or `folder:` key; nil for the others.
    public var path: String? {
        if raw.hasPrefix("note:") { return String(raw.dropFirst(5)) }
        if raw.hasPrefix("folder:") { return String(raw.dropFirst(7)) }
        return nil
    }

    public var isFolder: Bool { raw.hasPrefix("folder:") }

    /// The same kind of key at another path (`note:` stays `note:`).
    func moved(to path: String) -> FavoriteKey { isFolder ? .folder(path) : .note(path) }

    public static func < (a: FavoriteKey, b: FavoriteKey) -> Bool { a.raw < b.raw }
    public var description: String { raw }
}

/// One device's last word on one key: starred or not, and when, in milliseconds since 1970 (JSON dates here are whole
/// seconds, too coarse to order two changes).
public struct FavoriteMark: Codable, Sendable, Equatable {
    public var on: Bool
    public var at: Int64

    public init(on: Bool, at: Int64) {
        self.on = on
        self.at = at
    }

    /// The merge rule: the later change wins; on a tie, the star wins (a star is never lost to a clock tie).
    public func wins(over other: FavoriteMark) -> Bool {
        at != other.at ? at > other.at : (on && !other.on)
    }

    public static func ms(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded(.down)) }
}

/// One device's favourites file, `<Favorites>/<device id>.nibfavorites`. Only that device writes it: each device
/// keeps its own changes (stars and unstars, unstars kept as marks so they reach the others), and every device reads
/// every file and merges them (`FavoritesBook`). The file also carries tags on packages (`tags`):
/// per item key, per tag, the same kind of mark (on or off, and when), merged the same way. With one writer per file, two devices changing favourites offline
/// never write the same file; an iCloud conflict version of a file (the same device id writing from two places) is
/// read and merged like another file.
public struct FavoritesLog: Codable, Sendable, Equatable {
    public static let formatName = "nib.favorites"
    public static let fileExtension = "nibfavorites"

    public var format: String = FavoritesLog.formatName
    public var version: Int = 1
    public var device: String
    public var marks: [String: FavoriteMark]
    /// Tags on items: item key (`FavoriteKey.raw`, `id:` for packages) to tag as written (without `#`) to this device's
    /// last mark on it. Untags are kept as marks so they reach the other devices. Markdown notes keep their tags in the
    /// note itself, never here. A file without `tags` (written by an older build) has none.
    public var tags: [String: [String: FavoriteMark]]

    public init(device: String, marks: [String: FavoriteMark] = [:], tags: [String: [String: FavoriteMark]] = [:]) {
        self.device = device
        self.marks = marks
        self.tags = tags
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decode(String.self, forKey: .format)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        device = try c.decodeIfPresent(String.self, forKey: .device) ?? ""
        marks = try c.decodeIfPresent([String: FavoriteMark].self, forKey: .marks) ?? [:]
        tags = try c.decodeIfPresent([String: [String: FavoriteMark]].self, forKey: .tags) ?? [:]
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(format, forKey: .format)
        try c.encode(version, forKey: .version)
        try c.encode(device, forKey: .device)
        try c.encode(marks, forKey: .marks)
        // Left out when empty, so a device that never tagged writes the file it wrote before.
        if !tags.isEmpty { try c.encode(tags, forKey: .tags) }
    }

    private enum CodingKeys: String, CodingKey { case format, version, device, marks, tags }

    /// Whether this log holds every mark `other` holds, the same (what a write would add nothing to).
    public func sameMarks(as other: FavoritesLog?) -> Bool {
        guard let other else { return marks.isEmpty && tags.isEmpty }
        return marks == other.marks && tags == other.tags
    }

    public var isEmpty: Bool { marks.isEmpty && tags.isEmpty }

    /// Per key, the winning mark of all the logs (`FavoriteMark.wins`). Commutative, associative and idempotent: the
    /// order logs arrive in, and reading one twice, never change the result.
    public static func join(_ logs: [[String: FavoriteMark]]) -> [String: FavoriteMark] {
        var out: [String: FavoriteMark] = [:]
        for marks in logs {
            for (key, mark) in marks {
                if let have = out[key], !mark.wins(over: have) { continue }
                out[key] = mark
            }
        }
        return out
    }

    /// Per item key and tag, the winning mark of all the logs: `join` for each item's tags.
    public static func joinTags(_ logs: [[String: [String: FavoriteMark]]]) -> [String: [String: FavoriteMark]] {
        var out: [String: [String: FavoriteMark]] = [:]
        for tags in logs {
            for (key, marks) in tags {
                out[key] = join([out[key] ?? [:], marks])
            }
        }
        return out
    }
}

/// The merged favourites of every device, plus this device's own log (the only one it writes).
public struct FavoritesBook: Sendable, Equatable {
    public private(set) var own: FavoritesLog
    /// Other devices' marks as last read; joined with `own` into `merged`.
    public private(set) var others: [String: FavoriteMark]
    public private(set) var merged: [String: FavoriteMark]
    /// Other devices' tag marks as last read, and all devices' joined (`FavoritesLog.tags`).
    public private(set) var otherTags: [String: [String: FavoriteMark]]
    public private(set) var mergedTags: [String: [String: FavoriteMark]]

    public init(own: FavoritesLog, others: [FavoritesLog] = []) {
        self.own = own
        self.others = FavoritesLog.join(others.map(\.marks))
        merged = FavoritesLog.join([own.marks, self.others])
        otherTags = FavoritesLog.joinTags(others.map(\.tags))
        mergedTags = FavoritesLog.joinTags([own.tags, otherTags])
    }

    /// Every starred key.
    public var starred: Set<FavoriteKey> {
        Set(merged.compactMap { $0.value.on ? FavoriteKey(raw: $0.key) : nil })
    }

    public func isOn(_ key: FavoriteKey) -> Bool { merged[key.raw]?.on ?? false }

    /// Files just read from disk: this device's own file (and its conflict versions) join `own`, the other devices'
    /// files replace `others`. Joining never drops a change made here since the read started.
    public mutating func absorb(ownFromDisk: [FavoritesLog], others newOthers: [FavoritesLog]) {
        own.marks = FavoritesLog.join([own.marks] + ownFromDisk.map(\.marks))
        // Others are only ever replaced by a later read of the same files; joining the old ones in as well keeps a
        // mark that a file briefly missing from a listing (downloading, being replaced) carried.
        others = FavoritesLog.join([others] + newOthers.map(\.marks))
        merged = FavoritesLog.join([own.marks, others])
        own.tags = FavoritesLog.joinTags([own.tags] + ownFromDisk.map(\.tags))
        otherTags = FavoritesLog.joinTags([otherTags] + newOthers.map(\.tags))
        mergedTags = FavoritesLog.joinTags([own.tags, otherTags])
    }

    // MARK: Tags

    /// The tags on `key`, one per spelling that folds the same (`MarkdownTags.fold`; the alphabetically first spelling
    /// is shown), sorted.
    public func tags(_ key: FavoriteKey) -> [String] {
        Self.onTags(mergedTags[key.raw] ?? [:])
    }

    /// Every item key with at least one tag, and its tags.
    public var tagged: [FavoriteKey: [String]] {
        var out: [FavoriteKey: [String]] = [:]
        for (key, marks) in mergedTags {
            let on = Self.onTags(marks)
            if !on.isEmpty { out[FavoriteKey(raw: key)] = on }
        }
        return out
    }

    static func onTags(_ marks: [String: FavoriteMark]) -> [String] {
        var seen = Set<String>()
        return marks.filter(\.value.on).map(\.key).sorted().filter { seen.insert(MarkdownTags.fold($0)).inserted }
    }

    /// Tags or untags `key` with `tag` now (`tag` without `#`, as `MarkdownTags.normalized` makes it). Untagging marks
    /// every spelling that folds the same as off; tagging a key that already carries the tag in any spelling changes
    /// nothing. Stamped after every mark this device has seen for that tag on that key, as `set` does. Returns whether
    /// anything changed.
    @discardableResult
    public mutating func setTag(_ tag: String, on: Bool, for key: FavoriteKey, now: Date = Date()) -> Bool {
        let folded = MarkdownTags.fold(tag)
        let marks = mergedTags[key.raw] ?? [:]
        let spellings = marks.filter { MarkdownTags.fold($0.key) == folded }
        if on {
            guard !spellings.contains(where: \.value.on) else { return false }
            // The spelling given, stamped after every mark of any spelling of it.
            let seen = spellings.values.map(\.at).max() ?? Int64.min
            put(FavoriteMark(on: true, at: max(FavoriteMark.ms(now), seen &+ 1)), tag: tag, key: key)
            return true
        }
        var changed = false
        for (spelling, mark) in spellings where mark.on {
            put(FavoriteMark(on: false, at: max(FavoriteMark.ms(now), mark.at &+ 1)), tag: spelling, key: key)
            changed = true
        }
        return changed
    }

    private mutating func put(_ mark: FavoriteMark, tag: String, key: FavoriteKey) {
        own.tags[key.raw, default: [:]][tag] = mark
        mergedTags[key.raw, default: [:]][tag] = mark
    }

    /// Stars or unstars `key` now. The mark is stamped after every mark this device has seen for the key, so it wins
    /// over them even when this device's clock runs behind another's. Returns whether anything changed.
    @discardableResult
    public mutating func set(_ key: FavoriteKey, on: Bool, now: Date = Date()) -> Bool {
        guard isOn(key) != on else { return false }
        let at = max(FavoriteMark.ms(now), (merged[key.raw]?.at ?? Int64.min) &+ 1)
        let mark = FavoriteMark(on: on, at: at)
        own.marks[key.raw] = mark
        merged[key.raw] = mark
        return true
    }

    /// Betternotes renamed or moved the note or folder at `oldPath` to `newPath`: every starred `note:` and `folder:`
    /// key at or under the old path moves to the new one (unstar the old, star the new). Returns whether anything changed.
    @discardableResult
    public mutating func follow(from oldPath: String, to newPath: String, now: Date = Date()) -> Bool {
        guard oldPath != newPath, !oldPath.isEmpty else { return false }
        var changed = false
        for key in starred.sorted() {
            guard let path = key.path, path == oldPath || path.hasPrefix(oldPath + "/") else { continue }
            let next = key.moved(to: newPath + path.dropFirst(oldPath.count))
            changed = set(key, on: false, now: now) || changed
            changed = set(next, on: true, now: now) || changed
        }
        return changed
    }

    /// A document switched kind in place and has a new key: a star moves with it.
    @discardableResult
    public mutating func replace(_ old: FavoriteKey, with new: FavoriteKey, now: Date = Date()) -> Bool {
        guard old != new else { return false }
        var changed = false
        if isOn(old) {
            set(old, on: false, now: now)
            set(new, on: true, now: now)
            changed = true
        }
        // Its tags move with it too, between packages (a Markdown note keeps its tags in the note: the app carries them
        // across a switch to or from a note, `LibraryStore.followKindSwitch`).
        for tag in tags(old) where old.path == nil && new.path == nil {
            setTag(tag, on: false, for: old, now: now)
            setTag(tag, on: true, for: new, now: now)
            changed = true
        }
        return changed
    }
}

public extension StorageRoot {
    /// The synced favourites files (`FavoritesLog`): beside Recently Deleted, like `kept`. In the iCloud container it
    /// syncs and sits outside `Documents/`, so the library, search, Files and Finder never list it; `<test> Favorites`
    /// for a test library; `Application Support/Nib/Favorites` in local mode.
    var favorites: URL {
        let name = trash.lastPathComponent
        let folder = name.hasSuffix("Recently Deleted") ? String(name.dropLast("Recently Deleted".count)) + "Favorites" : "Favorites"
        return trash.deletingLastPathComponent().appending(path: folder, directoryHint: .isDirectory)
    }
}

/// A favourites write that waits for this device's file to download first.
public enum FavoritesWriteError: Error, Sendable {
    case notDownloaded
}

/// Reading and writing the favourites files. Coordinated, because iCloud writes into the container too.
public enum FavoritesFiles {
    /// This install's device id, made once and kept in the never-synced support folder.
    public static func deviceID(support: URL) -> String {
        let url = support.appending(path: "favorites-device")
        if let data = try? Data(contentsOf: url), let s = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines), isValidDevice(s) {
            return s
        }
        let id = UUID().uuidString
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try? Data(id.utf8).write(to: url, options: .atomic)
        return id
    }

    static func isValidDevice(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 64 && s.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
    }

    public static func fileURL(folder: URL, device: String) -> URL {
        folder.appending(path: "\(device).\(FavoritesLog.fileExtension)", directoryHint: .notDirectory)
    }

    /// What one read of the folder found.
    public struct Read: Sendable {
        /// This device's file and its conflict versions.
        public var own: [FavoritesLog] = []
        /// This device's file alone, when it was read: the store writes when it holds something this lacks.
        public var ownMain: FavoritesLog?
        /// Every other device's file and their conflict versions.
        public var others: [FavoritesLog] = []
    }

    /// Reads every favourites file in `folder`. A file not downloaded yet is asked to download and skipped (the iCloud
    /// listing reports it again once it is here); a file that does not decode is skipped. Never throws.
    public static func readAll(folder: URL, device: String, io: PackageIO) async -> Read {
        let fm = FileManager.default
        var out = Read()
        let ownName = "\(device).\(FavoritesLog.fileExtension)"
        let suffix = "." + FavoritesLog.fileExtension
        for name in ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() {
            // An iCloud placeholder (`.<name>.icloud`): ask for the file and read it on a later pass.
            if name.hasPrefix("."), name.hasSuffix(suffix + ".icloud") {
                let real = String(name.dropFirst().dropLast(".icloud".count))
                try? fm.startDownloadingUbiquitousItem(at: folder.appending(path: real))
                continue
            }
            guard !name.hasPrefix("."), name.hasSuffix(suffix) else { continue }
            let url = folder.appending(path: name, directoryHint: .notDirectory)
            let isOwn = name == ownName
            if !isDownloaded(url) {
                try? fm.startDownloadingUbiquitousItem(at: url)
                continue
            }
            if let log = await read(url, io: io) {
                if isOwn {
                    out.own.append(log)
                    out.ownMain = log
                } else {
                    out.others.append(log)
                }
            }
            for version in NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? [] {
                guard let log = await read(version.url, io: io) else { continue }
                if isOwn { out.own.append(log) } else { out.others.append(log) }
            }
        }
        return out
    }

    /// Writes this device's log joined with what its file already holds, in one coordinated write that brings the
    /// file down first (`.forMerging`): a write never drops a mark the file had, even one this device could not read
    /// before (another Mac with the same device id). A file that is not downloaded is asked for and the write throws
    /// `FavoritesWriteError.notDownloaded`; a read error throws too. Every conflict version of the file is read and
    /// joined in the same write, then marked resolved. A file whose bytes do not decode is kept beside it as
    /// `<device>.nibfavorites.unreadable-<ms>` (never read again) before the write. Returns the log written.
    @discardableResult
    public static func write(_ log: FavoritesLog, folder: URL, io: PackageIO) async throws -> FavoritesLog {
        let url = fileURL(folder: folder, device: log.device)
        return try await io.write(url, options: .forMerging, timeout: .seconds(30)) { u in
            let fm = FileManager.default
            try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            var logs = [log.marks]
            var tagLogs = [log.tags]
            // Not here yet (an iCloud placeholder, or evicted): ask for it and write once it is (the listing reports the
            // download and the store reads and writes again). Never written over unseen.
            let placeholder = u.deletingLastPathComponent().appending(path: ".\(u.lastPathComponent).icloud")
            if fm.fileExists(atPath: placeholder.path) || (fm.fileExists(atPath: u.path) && !isDownloaded(u)) {
                try? fm.startDownloadingUbiquitousItem(at: u)
                throw FavoritesWriteError.notDownloaded
            }
            if fm.fileExists(atPath: u.path) {
                // A read error throws (the file stays as it is); only bytes that do not decode are set aside.
                let data = try Data(contentsOf: u)
                if let disk = try? NibJSON.decode(FavoritesLog.self, from: data), disk.format == FavoritesLog.formatName {
                    logs.append(disk.marks)
                    tagLogs.append(disk.tags)
                } else {
                    let aside = u.deletingLastPathComponent()
                        .appending(path: u.lastPathComponent + ".unreadable-\(FavoriteMark.ms(Date()))")
                    try fm.moveItem(at: u, to: aside)
                }
            }
            var joined: [NSFileVersion] = []
            for v in NSFileVersion.unresolvedConflictVersionsOfItem(at: u) ?? [] {
                guard let data = try? Data(contentsOf: v.url),
                      let other = try? NibJSON.decode(FavoritesLog.self, from: data),
                      other.format == FavoritesLog.formatName else { continue }
                logs.append(other.marks)
                tagLogs.append(other.tags)
                joined.append(v)
            }
            let out = FavoritesLog(device: log.device, marks: FavoritesLog.join(logs), tags: FavoritesLog.joinTags(tagLogs))
            try writeChecked(NibJSON.encode(out), to: u)
            for v in joined { v.isResolved = true }
            if (NSFileVersion.unresolvedConflictVersionsOfItem(at: u) ?? []).isEmpty {
                try? NSFileVersion.removeOtherVersionsOfItem(at: u)
            }
            return out
        }
    }

    static func read(_ url: URL, io: PackageIO) async -> FavoritesLog? {
        guard let data = try? await io.read(url, timeout: .seconds(10), { u in try Data(contentsOf: u) }),
              let log = try? NibJSON.decode(FavoritesLog.self, from: data),
              log.format == FavoritesLog.formatName else { return nil }
        return log
    }

    /// Local files and downloaded iCloud files read at once; a file iCloud has not downloaded would block the read.
    static func isDownloaded(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
              values.isUbiquitousItem == true else { return true }
        return values.ubiquitousItemDownloadingStatus == .current || values.ubiquitousItemDownloadingStatus == .downloaded
    }
}

/// The device-only favourites file of 1.0.0 (`Application Support/Nib/favorites.json`: notebooks by manifest id,
/// Markdown notes by absolute id, folders by path), read once into this device's synced file. The file itself stays:
/// 1.0.0 reads only it, so a device that goes back to 1.0.0 keeps its stars. A copy beside it
/// (`favorites.imported.json`) marks the import as done, so stars removed later are not brought back at the next launch.
public enum OldFavorites {
    /// The copy that marks the import of `old` as done. Builds before 1.1.0's release renamed the old file to this name.
    public static func doneURL(for old: URL) -> URL {
        old.deletingPathExtension().appendingPathExtension("imported.json")
    }

    /// Whether `old` still has to be read in: it exists and was not imported before.
    public static func isPending(_ old: URL) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: old.path) && !fm.fileExists(atPath: doneURL(for: old).path)
    }

    /// The import is in this device's synced file: copies `old` to `doneURL(for:)`. `old` is never changed or removed.
    public static func markDone(_ old: URL) throws {
        let done = doneURL(for: old)
        let data = try Data(contentsOf: old)
        try data.write(to: done, options: .atomic)
    }

    /// The old file's entries as marks stamped `date` (its modification date), so any change made since on any device
    /// wins. Markdown note ids outside `markdownPrefix` (another library) are dropped. Nil when nothing is left.
    public static func log(notebooks: [String], folders: [String], date: Date, device: String,
                           markdownPrefix: String) -> FavoritesLog? {
        let mark = FavoriteMark(on: true, at: FavoriteMark.ms(date))
        var marks: [String: FavoriteMark] = [:]
        for id in notebooks {
            if id.hasPrefix("md:") {
                guard id.hasPrefix(markdownPrefix) else { continue }
                marks[FavoriteKey.note(String(id.dropFirst(markdownPrefix.count))).raw] = mark
            } else {
                marks[FavoriteKey.document(id).raw] = mark
            }
        }
        for path in folders { marks[FavoriteKey.folder(path).raw] = mark }
        return marks.isEmpty ? nil : FavoritesLog(device: device, marks: marks)
    }
}
