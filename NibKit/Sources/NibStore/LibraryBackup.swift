import Foundation
import NibFormat

/// Whole-library backups: one `.zip` of the library folder, and a restore that
/// never overwrites anything.
///
/// - Backup: the system zips the library folder (`NSFileCoordinator` `.forUploading`, which also waits
///   for iCloud downloads and open packages' saves) and the archive is moved to `destination`.
/// - Restore: entries are checked (no absolute paths, no `..`), sizes and free space are checked first,
///   everything is extracted into `<support>/Staging/`, then each notebook is copied into the library
///   with a new manifest id (`NotebookCopy`) inside a new folder `Restored <date>`, so a restored
///   notebook never collides with the one still in the library. Markdown notes (plain `.md` files) and the other
///   plain files beside them (their pictures and attachments) come back byte for byte, under the same names. The
///   restored folder is built in staging and moved in at the end, all or nothing. Staging is always removed.
public enum LibraryBackup {
    public enum BackupError: LocalizedError, Equatable {
        case notEnoughSpace(needed: Int64, available: Int64)
        case notAnArchive
        case unsupported(String)
        case damaged(String)
        case nothingToRestore

        public var errorDescription: String? {
            let f = ByteCountFormatter()
            switch self {
            case .notEnoughSpace(let n, let a):
                return "Not enough free space. This needs \(f.string(fromByteCount: n)); \(f.string(fromByteCount: a)) is free."
            case .notAnArchive: return "This file is not a Betternotes backup (.zip)."
            case .unsupported(let s): return "This backup uses a format Betternotes cannot read (\(s))."
            case .damaged(let s): return "The backup is damaged (\(s))."
            case .nothingToRestore: return "The backup contains no notes."
            }
        }
    }

    public struct RestoreReport: Sendable, Equatable {
        /// The new folder in the library, relative to the library root.
        public let folder: String
        /// `.nibnote` packages: notebooks, whiteboards, Documents, Hybrid Documents, study sets.
        public let notebooks: Int
        public let folders: Int
        /// Markdown notes (`.md` files).
        public var markdownNotes: Int = 0
        /// Other plain files in the library's folders (a Markdown note's pictures and attachments).
        public var files: Int = 0

        /// Notebooks and files that could not be copied (damaged in the backup): the rest came back without them.
        public var skipped: Int = 0

        /// Every note restored, of any kind.
        public var notes: Int { notebooks + markdownNotes }
    }

    /// Margin kept free on top of what a backup or restore needs.
    public static let spaceMargin: Int64 = 200 * 1024 * 1024

    /// Free space for important data on the volume holding `url`.
    public static func availableSpace(at url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey,
                                                       .volumeAvailableCapacityKey])
        if let v = values?.volumeAvailableCapacityForImportantUsage, v > 0 { return v }
        return Int64(values?.volumeAvailableCapacity ?? Int.max)
    }

    /// The archive name for a date: `Betternotes Backup 2026-11-06.zip`.
    public static func archiveName(_ date: Date = Date()) -> String {
        "Betternotes Backup \(day(date)).zip"
    }

    static func day(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    // MARK: Backup

    /// Zips the library folder `documents` into `destination` (a file URL that must not exist).
    /// `space` is the free space check (a parameter for tests).
    public static func makeArchive(of documents: URL, to destination: URL,
                                   space: (URL) -> Int64 = availableSpace) async throws {
        let size = directorySize(documents)
        let needed = size + spaceMargin
        let available = space(destination.deletingLastPathComponent())
        guard available >= needed else { throw BackupError.notEnoughSpace(needed: needed, available: available) }
        try await PackageIO(label: "nib.backup").read(documents, options: .forUploading,
                                                     timeout: .seconds(600)) { zipped in
            let fm = FileManager.default
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            // The zipped copy is only valid inside this block.
            try fm.copyItem(at: zipped, to: destination)
        }
    }

    // MARK: Restore

    /// Restores `archive` into the library: a new folder `Restored <date>` in `root.documents`.
    public static func restore(_ archive: URL, root: StorageRoot, now: Date = Date(),
                               space: (URL) -> Int64 = availableSpace) async throws -> RestoreReport {
        let fm = FileManager.default
        let reader = try ZipReader(url: archive)
        let total = reader.entries.reduce(Int64(0)) { $0 + Int64(clamping: $1.uncompressedSize) }
        // Staging copy plus the library copy (a clone on APFS, but plan for two).
        let needed = total * 2 + spaceMargin
        let available = space(root.support)
        guard available >= needed else { throw BackupError.notEnoughSpace(needed: needed, available: available) }

        let staging = root.support.appending(path: "Staging", directoryHint: .isDirectory)
            .appending(path: "restore-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        try reader.extractAll(to: staging.appending(path: "archive", directoryHint: .isDirectory))

        // An archive of the library folder has one top folder (the library folder itself): look inside it, once, so a
        // library that holds a single folder keeps that folder.
        var base = staging.appending(path: "archive", directoryHint: .isDirectory)
        let top = visibleItems(in: base)
        if top.count == 1, let only = top.first, isDirectory(only), !isPackage(only) {
            base = only
        }

        // The whole restored tree is built in staging first and moved into the library in one coordinated move at the
        // end, so a restore that fails (a damaged notebook, a full disk) or has nothing to restore never leaves a
        // half-filled folder in the library or starts an upload.
        let out = staging.appending(path: "out", directoryHint: .isDirectory)
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        var notebooks = 0, folders = 0, markdownNotes = 0, files = 0, skipped = 0
        var firstError: (any Error)?
        func copy(_ src: URL, into dest: URL) async throws {
            for item in visibleItems(in: src) {
                if isPackage(item) {
                    let title = (try? NibJSON.decode(Manifest.self, from: Data(contentsOf: item.appending(path: NibFormat.manifestFileName))))?.title
                        ?? item.deletingPathExtension().lastPathComponent
                    let copied = uniqueURL(in: dest, stem: item.deletingPathExtension().lastPathComponent,
                                           ext: NibFormat.packageExtension)
                    do {
                        try await NotebookCopy.duplicate(item, to: copied, title: title, root: root)
                        notebooks += 1
                    } catch {
                        // One damaged notebook does not stop the rest from coming back.
                        skipped += 1
                        firstError = firstError ?? error
                    }
                } else if isDirectory(item) {
                    folders += 1
                    let sub = dest.appending(path: item.lastPathComponent, directoryHint: .isDirectory)
                    try fm.createDirectory(at: sub, withIntermediateDirectories: true)
                    // Folder colour and icon travel with the folder.
                    for meta in (try? fm.contentsOfDirectory(atPath: item.path)) ?? [] where meta.hasPrefix(".nibfolder") {
                        try? fm.copyItem(at: item.appending(path: meta), to: sub.appending(path: meta))
                    }
                    try await copy(item, into: sub)
                } else if isPlainFile(item) {
                    // A Markdown note, or a file next to one (its pictures): moved unchanged, so the note's bytes and its
                    // links to pictures by name stay as they were in the backup. Both sides are private staging.
                    do {
                        try fm.moveItem(at: item, to: dest.appending(path: item.lastPathComponent))
                        if NibFormat.isMarkdownName(item.lastPathComponent) { markdownNotes += 1 } else { files += 1 }
                    } catch {
                        skipped += 1
                        firstError = firstError ?? error
                    }
                }
            }
        }
        try await copy(base, into: out)
        guard notebooks + markdownNotes > 0 else { throw firstError ?? BackupError.nothingToRestore }
        let target = uniqueURL(in: root.documents, stem: "Restored \(day(now))", ext: nil)
        try await PackageIO(label: "nib.restore").move(from: out, to: target)
        return RestoreReport(folder: target.lastPathComponent, notebooks: notebooks, folders: folders,
                             markdownNotes: markdownNotes, files: files, skipped: skipped)
    }

    static func visibleItems(in folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
            .filter { !$0.lastPathComponent.hasPrefix(".") && $0.lastPathComponent != "__MACOSX" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// A notebook package (any kind but Markdown notes), by its extension in any case.
    static func isPackage(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == NibFormat.packageExtension && isDirectory(url)
    }

    /// A regular file, not a folder, package or symbolic link.
    static func isPlainFile(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        return values?.isRegularFile == true && values?.isSymbolicLink != true
    }

    static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
    }

    // MARK: Rotation

    /// Old automatic backups to delete in `folder`: archives named `Betternotes Backup <date>.zip` beyond the
    /// newest `keep` (by name, which sorts by date).
    public static func archivesToPrune(in names: [String], keep: Int) -> [String] {
        let ours = names.filter { $0.hasPrefix("Betternotes Backup ") && $0.hasSuffix(".zip") }.sorted(by: >)
        return Array(ours.dropFirst(max(0, keep)))
    }
}

// MARK: Zip reading

/// The backup restore's ZIP reader: `NibFormat.ZipArchive` (moved there so the notebook importer can read
/// ZIPs without NibStore) with its errors reported as `LibraryBackup.BackupError`, as before the move.
public struct ZipReader: Sendable {
    public typealias Entry = ZipArchive.Entry

    let archive: ZipArchive
    public var url: URL { archive.url }
    public var entries: [Entry] { archive.entries }

    public init(url: URL) throws {
        archive = try Self.mapped { try ZipArchive(url: url) }
    }

    /// A safe relative path for an entry, or nil (absolute, `..`, empty).
    public static func safePath(_ path: String) -> String? { ZipArchive.safePath(path) }

    /// Extracts every entry under `folder`. Unsafe paths fail the whole restore.
    public func extractAll(to folder: URL) throws {
        try Self.mapped { try archive.extractAll(to: folder) }
    }

    private static func mapped<T>(_ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let error as ZipArchive.ZipError {
            switch error {
            case .notAnArchive: throw LibraryBackup.BackupError.notAnArchive
            case .unsupported(let s): throw LibraryBackup.BackupError.unsupported(s)
            case .damaged(let s), .tooLarge(let s): throw LibraryBackup.BackupError.damaged(s)
            }
        }
    }
}
