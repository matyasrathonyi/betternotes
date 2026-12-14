import Foundation
import NibFormat

/// Library copies of whole notebooks.
public enum NotebookCopy {
    /// Copies the notebook at `source` to `destination` as a new notebook: a new manifest id, `title`,
    /// fresh dates, and no `manifest.prev.json` or `trash.json` (both would carry the original's state).
    ///
    /// The copy is made and rewritten in `<support>/Staging/<uuid>/` (local, never synced) and only
    /// then moved into place, so a failure (disk full, unreadable manifest) never leaves a partial
    /// copy, or a second notebook with the original's id, in the library. Staging is always removed.
    @discardableResult
    /// `prepare` runs on the staged copy before it is moved in (conflict copies write the losing file there, so
    /// the copy appears complete or not at all).
    public static func duplicate(_ source: URL, to destination: URL, title: String, root: StorageRoot,
                                 io: PackageIO = PackageIO(label: "nib.duplicate"),
                                 prepare: ((URL) throws -> Void)? = nil) async throws -> URL {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: destination.path) else { throw StoreError.nameTaken(destination.lastPathComponent) }
        let staging = root.support.appending(path: "Staging", directoryHint: .isDirectory)
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }

        let copy = staging.appending(path: destination.lastPathComponent, directoryHint: .isDirectory)
        try await io.read(source, timeout: .seconds(60)) { u in try FileManager.default.copyItem(at: u, to: copy) }
        // A symlink in the copy would lead out of the package (Nib never makes one): it goes. A source that is
        // itself a link is refused.
        if (try? copy.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true {
            throw StoreError.outsidePackage(source.lastPathComponent)
        }
        try ContainedPath.removeSymlinks(in: copy)

        // The staged copy is private to this call, so it needs no coordination.
        // A locked notebook is copied locked, with the same key (it must be unlocked to be copied).
        let manifestURL = copy.appending(path: NibFormat.manifestFileName)
        var manifest = try NibJSON.decode(Manifest.self, from: PackageFiles.read(manifestURL))
        manifest.id = UUID().uuidString
        manifest.title = title
        manifest.createdAt = .nibNow()
        manifest.modifiedAt = manifest.createdAt
        try io.writeFile(try NibJSON.encode(manifest), to: manifestURL)
        try DocumentLock.setNotebookID(manifest.id, createdAt: manifest.createdAt, in: copy, io: io)
        for name in [NibFormat.previousManifestFileName, TrashRecord.fileName] {
            let leftover = copy.appending(path: name)
            if fm.fileExists(atPath: leftover.path) { try fm.removeItem(at: leftover) }
        }
        try prepare?(copy)
        try await io.move(from: copy, to: destination)
        return destination
    }

    /// Imports a `.nibnote` package from outside the library (Files, the share sheet, another
    /// device) to `destination`. The package is read once (coordinated, so a file in iCloud Drive
    /// or another provider downloads first), checked to have a readable manifest, and staged before
    /// it is moved in, so a damaged or half-read package never shows up in the library. The source
    /// is never changed.
    ///
    /// When `existingIDs` (the library's manifest ids) already has the package's id, the copy gets
    /// a new id (like Duplicate); otherwise it keeps its id, so favorites and recents of the same
    /// notebook carry over. Returns the manifest title.
    @discardableResult
    public static func importPackage(_ source: URL, to destination: URL, existingIDs: Set<String>, root: StorageRoot,
                                     io: PackageIO = PackageIO(label: "nib.import")) async throws -> String {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: destination.path) else { throw StoreError.nameTaken(destination.lastPathComponent) }
        let staging = root.support.appending(path: "Staging", directoryHint: .isDirectory)
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }

        let copy = staging.appending(path: destination.lastPathComponent, directoryHint: .isDirectory)
        try await io.read(source, timeout: .seconds(120)) { u in try FileManager.default.copyItem(at: u, to: copy) }
        // A symlink in the copy would lead out of the package (Nib never makes one): it goes. A source that is
        // itself a link is refused.
        if (try? copy.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true {
            throw StoreError.outsidePackage(source.lastPathComponent)
        }
        try ContainedPath.removeSymlinks(in: copy)

        let manifestURL = copy.appending(path: NibFormat.manifestFileName)
        var title: String
        if let lock = LockInfo.read(package: copy), PackageFiles.needsUnlock(manifestURL) {
            // A locked package from elsewhere: listed by its lock, opened with its password later.
            // A new id needs the key (the manifest is sealed), so a clash is refused.
            if existingIDs.contains(lock.notebookID) { throw PackageLockError.locked }
            guard fm.fileExists(atPath: manifestURL.path) else { throw StoreError.manifestUnreadable(source.lastPathComponent) }
            title = destination.deletingPathExtension().lastPathComponent
        } else {
            var manifest = try NibJSON.decode(Manifest.self, from: PackageFiles.read(manifestURL))
            if existingIDs.contains(manifest.id) {
                manifest.id = UUID().uuidString
                try io.writeFile(try NibJSON.encode(manifest), to: manifestURL)
                try DocumentLock.setNotebookID(manifest.id, createdAt: manifest.createdAt, in: copy, io: io)
                let prev = copy.appending(path: NibFormat.previousManifestFileName)
                if fm.fileExists(atPath: prev.path) { try fm.removeItem(at: prev) }
            }
            title = manifest.title
        }
        // A package that came out of someone's Trash Bin is a live notebook here.
        let record = copy.appending(path: TrashRecord.fileName)
        if fm.fileExists(atPath: record.path) { try fm.removeItem(at: record) }
        try await io.move(from: copy, to: destination)
        return title
    }
}
