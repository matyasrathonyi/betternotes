import Foundation
import NibFormat

/// `trash.json`, written inside a trashed item.
public struct TrashRecord: Codable, Sendable, Hashable {
    /// `markdown`: a Markdown note, kept in Recently Deleted inside a folder (`TrashStore.markdownWrapperExtension`)
    /// that holds the `.md` file under its own name and this record.
    public enum Kind: String, Codable, Sendable { case notebook, folder, markdown }
    /// Path relative to the library root, e.g. `Folder A/Biology.nibnote`.
    public var originalPath: String
    public var trashedAt: Date
    public var kind: Kind

    public static let fileName = "trash.json"
}

public struct TrashItem: Sendable, Hashable, Identifiable {
    public var id: URL { url }
    /// Location inside Recently Deleted.
    public let url: URL
    /// Nil when `trash.json` is missing or not downloaded yet; such items are never purged.
    public let record: TrashRecord?
    /// Name to show: the original file name without the trash suffix.
    public var displayName: String {
        if let record { return (record.originalPath as NSString).lastPathComponent }
        return url.lastPathComponent
    }
    public var kind: TrashRecord.Kind {
        if let kind = record?.kind { return kind }
        switch url.pathExtension {
        case NibFormat.packageExtension: return .notebook
        case TrashStore.markdownWrapperExtension: return .markdown
        default: return .folder
        }
    }

    /// A trashed Markdown note's file inside its wrapper folder.
    public var markdownFile: URL? {
        guard kind == .markdown else { return nil }
        // The record's name only when it is one plain name (`trash.json` is read from the item and may be hand-made).
        let name = record.map { ($0.originalPath as NSString).lastPathComponent }.flatMap { ContainedPath.isName($0) ? $0 : nil }
            ?? ((try? FileManager.default.contentsOfDirectory(atPath: url.path))?.first { NibFormat.isMarkdownName($0) })
        return name.map { url.appending(path: $0, directoryHint: .notDirectory) }
    }
}

/// Pure purge rule, unit tested.
public enum TrashPolicy {
    public static let retentionDays = 30
    /// At most this many items are deleted for good per automatic purge; the rest wait for the next one.
    /// Limits the damage when the clock jumped forward, which no check here can detect.
    public static let automaticPurgeLimit = 3
    /// Slack before an item counts as trashed in the future.
    public static let clockTolerance: TimeInterval = 10 * 60

    /// True when `now` cannot be trusted for a purge: an item says it was trashed after `now`
    /// (the clock is behind, or was ahead when the item was trashed).
    public static func clockLooksWrong(_ items: [TrashItem], now: Date) -> Bool {
        items.contains { item in
            guard let at = item.record?.trashedAt else { return false }
            return at.timeIntervalSince(now) > clockTolerance
        }
    }

    /// What an automatic purge may delete: nothing when the clock looks wrong, otherwise the oldest
    /// expired items up to `limit`.
    public static func plan(_ items: [TrashItem], now: Date, days: Int = retentionDays,
                            limit: Int = automaticPurgeLimit) -> TrashPurgeResult {
        var result = TrashPurgeResult()
        if clockLooksWrong(items, now: now) {
            result.refusedClockLooksWrong = true
            return result
        }
        let expired = self.expired(items, now: now, days: days)
            .sorted { ($0.record?.trashedAt ?? .distantFuture) < ($1.record?.trashedAt ?? .distantFuture) }
        result.purged = Array(expired.prefix(max(0, limit)))
        result.deferred = expired.count - result.purged.count
        return result
    }

    /// Items trashed at least `days` days before `now`. Items without a readable record never expire.
    public static func expired(_ items: [TrashItem], now: Date, days: Int = retentionDays) -> [TrashItem] {
        items.filter { item in
            guard let at = item.record?.trashedAt else { return false }
            return now.timeIntervalSince(at) >= Double(days) * 86_400
        }
    }
}

public struct TrashPurgeResult: Sendable, Equatable {
    public var purged: [TrashItem] = []
    /// Expired items left for a later purge because of the per-purge limit.
    public var deferred = 0
    /// Nothing was purged because an item's trash date is in the future.
    public var refusedClockLooksWrong = false
    public init() {}
}

/// Recently Deleted. Items keep their content for 30 days and can be restored to where they were.
public actor TrashStore {
    public let root: StorageRoot
    private let io: PackageIO

    public init(root: StorageRoot, io: PackageIO = PackageIO(label: "nib.trash")) {
        self.root = root
        self.io = io
    }

    /// The folder a trashed Markdown note is kept in, with its record beside the file (a plain file cannot hold
    /// `trash.json`).
    public static let markdownWrapperExtension = "nibtrashmd"

    /// Moves a notebook or folder from the library into Recently Deleted and records where it was.
    /// Flush and close an open notebook first.
    @discardableResult
    public func trash(_ url: URL, now: Date = .nibNow()) async throws -> TrashItem {
        guard let original = relativePath(of: url, in: root.documents) else {
            throw StoreError.outsideLibrary(url.lastPathComponent)
        }
        if LibraryScanner.isMarkdownFile(url) { return try await trashMarkdown(url, original: original, now: now) }
        let ext = url.pathExtension.isEmpty ? nil : url.pathExtension
        let stem = ext == nil ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
        try FileManager.default.createDirectory(at: root.trash, withIntermediateDirectories: true)
        var dest = root.trash.appending(path: [ "\(stem) \(randomHex8())", ext ].compactMap { $0 }.joined(separator: "."))
        while FileManager.default.fileExists(atPath: dest.path) {
            dest = root.trash.appending(path: [ "\(stem) \(randomHex8())", ext ].compactMap { $0 }.joined(separator: "."))
        }
        let kind: TrashRecord.Kind = ext == NibFormat.packageExtension ? .notebook : .folder
        try await io.move(from: url, to: dest)
        let record = TrashRecord(originalPath: original, trashedAt: now, kind: kind)
        let data = try NibJSON.encode(record)
        let io = self.io
        try await io.write(dest) { u in
            try io.writeFile(data, to: u.appending(path: TrashRecord.fileName))
        }
        return TrashItem(url: dest, record: record)
    }

    private func trashMarkdown(_ url: URL, original: String, now: Date) async throws -> TrashItem {
        let stem = url.deletingPathExtension().lastPathComponent
        try FileManager.default.createDirectory(at: root.trash, withIntermediateDirectories: true)
        var wrapper: URL
        repeat {
            wrapper = root.trash.appending(path: "\(stem) \(randomHex8()).\(Self.markdownWrapperExtension)",
                                           directoryHint: .isDirectory)
        } while FileManager.default.fileExists(atPath: wrapper.path)
        let record = TrashRecord(originalPath: original, trashedAt: now, kind: .markdown)
        let data = try NibJSON.encode(record)
        let io = self.io
        // The record first, so a wrapper never holds the note without saying where it came from.
        try await io.write(wrapper) { u in
            try FileManager.default.createDirectory(at: u, withIntermediateDirectories: false)
            try io.writeFile(data, to: u.appending(path: TrashRecord.fileName))
        }
        do {
            try await io.move(from: url, to: wrapper.appending(path: url.lastPathComponent, directoryHint: .notDirectory))
        } catch {
            try? FileManager.default.removeItem(at: wrapper)
            throw error
        }
        return TrashItem(url: wrapper, record: record)
    }

    public func items() async throws -> [TrashItem] {
        let trash = root.trash
        guard FileManager.default.fileExists(atPath: trash.path) else { return [] }
        return try await io.read(trash) { u in
            let names = (try? FileManager.default.contentsOfDirectory(atPath: u.path)) ?? []
            let listing = Placeholder.listing(names)
            return (listing.present + listing.placeholders).sorted().map { name in
                let item = u.appending(path: name)
                let record = (try? Data(contentsOf: item.appending(path: TrashRecord.fileName)))
                    .flatMap { try? NibJSON.decode(TrashRecord.self, from: $0) }
                return TrashItem(url: item, record: record)
            }
        }
    }

    /// Moves the item back to its original path (recreating parent folders), with a ` 2` suffix
    /// on a name clash, and removes `trash.json`. Returns the restored URL.
    @discardableResult
    public func restore(_ item: TrashItem) async throws -> URL {
        if item.kind == .markdown { return try await restoreMarkdown(item) }
        let originalPath = item.record?.originalPath ?? item.url.lastPathComponent
        // `trash.json` travels with the item: a path that leads out of the library is refused, never followed.
        guard let original = ContainedPath.url(originalPath, in: root.documents) else {
            throw StoreError.outsideLibrary(item.displayName)
        }
        let folder = original.deletingLastPathComponent()
        let ext = original.pathExtension.isEmpty ? nil : original.pathExtension
        let stem = ext == nil ? original.lastPathComponent : original.deletingPathExtension().lastPathComponent
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let dest = uniqueURL(in: folder, stem: stem, ext: ext)
        try await io.move(from: item.url, to: dest)
        try await io.write(dest) { u in
            let record = u.appending(path: TrashRecord.fileName)
            if FileManager.default.fileExists(atPath: record.path) {
                try FileManager.default.removeItem(at: record)
            }
        }
        await keptFollow(from: originalPath, to: dest)
        return dest
    }

    /// A note (or folder of notes) restored under another name: a kept document of the note follows it.
    private func keptFollow(from originalPath: String, to dest: URL) async {
        let base = root.documents.resolvingSymlinksInPath().standardizedFileURL.path
        let full = dest.resolvingSymlinksInPath().standardizedFileURL.path
        guard full.hasPrefix(base + "/") else { return }
        let path = String(full.dropFirst(base.count + 1))
        if path != originalPath { await KeptPackages.notesMoved(from: originalPath, to: path, root: root, io: io) }
    }

    private func restoreMarkdown(_ item: TrashItem) async throws -> URL {
        guard let file = item.markdownFile, FileManager.default.fileExists(atPath: file.path) else {
            throw StoreError.outsideLibrary(item.displayName)
        }
        let originalPath = item.record?.originalPath ?? file.lastPathComponent
        guard let original = ContainedPath.url(originalPath, in: root.documents) else {
            throw StoreError.outsideLibrary(item.displayName)
        }
        let folder = original.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let dest = uniqueURL(in: folder, stem: original.deletingPathExtension().lastPathComponent,
                             ext: original.pathExtension.isEmpty ? NibFormat.markdownExtension : original.pathExtension)
        try await io.move(from: file, to: dest)
        // The wrapper now holds only the record.
        try? await io.write(item.url, options: .forDeleting) { u in try FileManager.default.removeItem(at: u) }
        await keptFollow(from: originalPath, to: dest)
        return dest
    }

    public func deletePermanently(_ item: TrashItem) async throws {
        // A note that was a text document keeps that document (`KeptPackages`) only while the note exists. The notes
        // going (this one, or those in this folder) with their paths and creation dates, read before the files go:
        // a creation date tells the note a switch wrote from another one at its path.
        var notes: [(path: String, created: Date?)] = []
        if item.kind == .markdown, let file = item.markdownFile, let path = item.record?.originalPath {
            notes.append((path, KeptPackages.creationDate(file)))
        } else if item.kind == .folder, let path = item.record?.originalPath {
            notes = KeptPackages.notes(in: item.url, prefix: path + "/")
        }
        try await io.write(item.url, options: .forDeleting) { u in
            try FileManager.default.removeItem(at: u)
        }
        for note in notes {
            await KeptPackages.forgetNote(path: note.path, created: note.created, root: root, io: io)
        }
    }

    /// Deletes items past the 30-day window, oldest first and at most `limit` of them, and nothing
    /// when the clock looks wrong (`TrashPolicy.plan`). Does nothing before the first gather finished.
    @discardableResult
    public func purge(now: Date = Date(), gather: GatherState,
                      limit: Int = TrashPolicy.automaticPurgeLimit) async throws -> TrashPurgeResult {
        guard gather == .gathered else { return TrashPurgeResult() }
        let result = TrashPolicy.plan(try await items(), now: now, limit: limit)
        for item in result.purged { try await deletePermanently(item) }
        return result
    }

    /// `purge` returning only what was deleted.
    @discardableResult
    public func purgeExpired(now: Date = Date(), gather: GatherState,
                             limit: Int = TrashPolicy.automaticPurgeLimit) async throws -> [TrashItem] {
        try await purge(now: now, gather: gather, limit: limit).purged
    }
}
