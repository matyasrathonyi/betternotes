import Foundation
import NibFormat
import NibInkFile

/// The user-facing side of the safety copies: list snapshots and recovered pages,
/// and bring them back as new notebooks. Nothing here changes or replaces a notebook in the library.
public enum RecoveryBrowser {
    /// Pages salvaged into `Recovered/<notebookID>/` (unsaved ink of a failed close, a deleted package...).
    public struct RecoveredGroup: Sendable, Hashable, Identifiable {
        public let notebookID: String
        public let folder: URL
        /// `<pageID>.nibink` files, oldest first. A `.pkdrawing` from before format version 3 is not listed (no
        /// converter); it stays in the folder until the group is deleted.
        public let inkFiles: [URL]
        /// `<pageID>.json` object files.
        public let objectFiles: [URL]
        public let newest: Date
        public let bytes: Int64
        public var id: String { notebookID }
    }

    /// Every notebook with recovered pages, newest first.
    public static func recoveredGroups(root: StorageRoot) -> [RecoveredGroup] {
        let fm = FileManager.default
        let ids = ((try? fm.contentsOfDirectory(atPath: root.recovered.path)) ?? []).filter { !$0.hasPrefix(".") }
        return ids.compactMap { id -> RecoveredGroup? in
            let folder = root.recovered.appending(path: id, directoryHint: .isDirectory)
            let files = ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])) ?? [])
            func date(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
            let ink = files.filter { $0.pathExtension == NibFormat.inkExtension }.sorted { date($0) < date($1) }
            let objects = files.filter { $0.pathExtension == "json" }
            guard !ink.isEmpty || !objects.isEmpty else { return nil }
            let bytes = files.reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
            return RecoveredGroup(notebookID: id, folder: folder, inkFiles: ink, objectFiles: objects,
                                  newest: files.map(date).max() ?? .distantPast, bytes: bytes)
        }.sorted { $0.newest > $1.newest }
    }

    /// The title stored in a snapshot's copied manifest, or nil.
    public static func title(of snapshot: SnapshotInfo) -> String? {
        let url = snapshot.package.appending(path: NibFormat.manifestFileName)
        // A sealed snapshot of a locked notebook has a title only while that notebook is unlocked.
        return (try? NibJSON.decode(Manifest.self, from: PackageFiles.read(url)))?.title
    }

    /// Copies a snapshot into the library root as a new notebook `<title> (Snapshot <date>)`, with a new
    /// manifest id so it never collides with the notebook it came from.
    @discardableResult
    public static func restore(_ snapshot: SnapshotInfo, title: String, root: StorageRoot) async throws -> URL {
        // Free space first: a clone is cheap on APFS but not on every volume.
        try FreeSpace.check(snapshot.bytes, at: root.documents)
        let name = "\(title) (Snapshot \(LibraryBackup.day(snapshot.date)))"
        let dest = uniqueURL(in: root.documents, stem: NameRules.sanitize(name), ext: NibFormat.packageExtension)
        try FileManager.default.createDirectory(at: root.documents, withIntermediateDirectories: true)
        return try await NotebookCopy.duplicate(snapshot.package, to: dest, title: name, root: root)
    }

    /// Makes a new notebook `Recovered Pages, <title>` in the library root with one page per recovered
    /// ink file (page size and paper are the defaults; objects stay in the recovered folder).
    /// Files that are not sound `.nibink` files this build may write (`NibInkFile.header`) are skipped.
    @discardableResult
    public static func restore(_ group: RecoveredGroup, title: String, root: StorageRoot) async throws -> URL {
        let inks: [(Data, Int)] = group.inkFiles.compactMap { url in
            // Only ink files this build may write (the store refuses newer ink anyway).
            guard let data = try? Data(contentsOf: url), !data.isEmpty, let header = try? NibInkFile.header(data),
                  Int(header.minReaderVersion) <= NibFormat.maxPageInkVersion else { return nil }
            return (data, Int(header.minReaderVersion))
        }
        guard !inks.isEmpty else { throw LibraryBackup.BackupError.nothingToRestore }
        try FreeSpace.check(inks.reduce(Int64(0)) { $0 + Int64($1.0.count) }, at: root.documents)
        let package = try await NotebookPackage.create(in: root.documents, title: "Recovered Pages, \(title)", root: root)
        var pages = await package.manifest.pages.map(\.id)
        for (i, ink) in inks.enumerated() {
            if i >= pages.count { pages.append(try await package.addPage()) }
            let id = pages[i]
            _ = try await package.loadPage(id)
            try await package.stage(page: id, data: ink.0, contentVersion: ink.1, editGeneration: 1)
        }
        let url = await package.url
        _ = try await package.close()
        return url
    }

    /// Files Nib could not read, copied to `Quarantine/<notebookID>/` before anything else touched them.
    /// Listed for support and the curious; they are never restored as pages (they failed to decode).
    public struct QuarantinedFile: Sendable, Hashable, Identifiable {
        public let notebookID: String
        public let file: URL
        public let date: Date
        public let bytes: Int64
        public var id: URL { file }
    }

    /// Every quarantined file, newest first.
    public static func quarantinedFiles(root: StorageRoot) -> [QuarantinedFile] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        let ids = ((try? fm.contentsOfDirectory(atPath: root.quarantine.path)) ?? []).filter { !$0.hasPrefix(".") }
        var out: [QuarantinedFile] = []
        for id in ids {
            let folder = root.quarantine.appending(path: id, directoryHint: .isDirectory)
            for file in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? [] {
                let v = try? file.resourceValues(forKeys: Set(keys))
                guard v?.isRegularFile == true, !file.lastPathComponent.hasPrefix(".") else { continue }
                out.append(QuarantinedFile(notebookID: id, file: file, date: v?.contentModificationDate ?? .distantPast,
                                           bytes: Int64(v?.fileSize ?? 0)))
            }
        }
        return out.sorted { $0.date > $1.date }
    }

    /// Deletes a group of recovered pages (after the user restored or dismissed them).
    public static func delete(_ group: RecoveredGroup) throws {
        try FileManager.default.removeItem(at: group.folder)
    }
}
