import Foundation
import NibFormat

public enum DownloadState: Sendable, Equatable {
    case current, stale, notDownloaded, downloading, error
}

/// Whether iCloud has this device's version of a notebook. nil on a `LibraryEntry`: not reported by
/// iCloud (device-only library, or a notebook the metadata query has not listed yet).
public enum UploadState: Sendable, Equatable {
    /// In iCloud.
    case uploaded
    /// Being sent now.
    case uploading
    /// Changed here and not sent yet.
    case waiting
    /// The last upload failed (iCloud storage full, network refused, ...). iCloud retries by itself.
    case error
}

/// One notebook or user folder in the library.
public struct LibraryEntry: Sendable, Identifiable, Hashable {
    public enum Kind: Sendable, Hashable { case folder, notebook }
    /// The item's URL. Identity across renames comes from the manifest id, not from here.
    public let id: URL
    public let kind: Kind
    /// Package name without `.nibnote`, or the folder name.
    public var displayName: String
    /// Path relative to the library root, e.g. `Folder A/Physics.nibnote`.
    public var relativePath: String
    /// Path of the containing folder relative to the root, `""` at the top level.
    public var parentPath: String
    public var downloadState: DownloadState
    public var hasConflicts: Bool
    public var modified: Date?
    public var uploadState: UploadState?

    public var url: URL { id }

    /// A Markdown note (a `.md` file) rather than a `.nibnote` package. Both are `.notebook` entries: documents.
    public var isMarkdown: Bool { kind == .notebook && NibFormat.isMarkdownName(relativePath) }

    /// The name the library shows for a file name: without `.nibnote` or `.md`.
    public static func displayName(of fileName: String) -> String {
        let lower = fileName.lowercased()
        for ext in [NibFormat.packageExtension, NibFormat.markdownExtension] where lower.hasSuffix("." + ext) {
            return String(fileName.dropLast(ext.count + 1))
        }
        return fileName
    }

    public init(id: URL, kind: Kind, displayName: String, relativePath: String, parentPath: String,
                downloadState: DownloadState, hasConflicts: Bool, modified: Date?, uploadState: UploadState? = nil) {
        self.id = id
        self.kind = kind
        self.displayName = displayName
        self.relativePath = relativePath
        self.parentPath = parentPath
        self.downloadState = downloadState
        self.hasConflicts = hasConflicts
        self.modified = modified
        self.uploadState = uploadState
    }
}

/// Local-mode library: walks the documents folder, and creates, renames, moves and trashes items.
/// In iCloud mode the listing comes from `LibraryMonitor` (NSMetadataQuery) instead; never use a
/// directory listing as the truth there.
public struct LibraryScanner: Sendable {
    public let root: StorageRoot
    public let trash: TrashStore
    private let io: PackageIO

    public init(root: StorageRoot, io: PackageIO = PackageIO(label: "nib.library")) {
        self.root = root
        self.io = io
        self.trash = TrashStore(root: root, io: io)
    }

    /// Every folder and notebook under the root, recursively, sorted by relative path.
    /// Does not descend into packages. Hidden files are skipped; iCloud placeholders of
    /// packages are listed as not downloaded.
    public func scan() async throws -> [LibraryEntry] {
        let documents = root.documents
        // `.withoutChanges`: a listing needs no unsaved edits, so open documents are not asked to save on every scan.
        return try await io.read(documents, options: .withoutChanges) { u in
            try LibraryScanner.walk(u, relative: "")
        }
    }

    /// Direct children of `folder` (relative path, `""` for the root).
    public func entries(in folder: String = "") async throws -> [LibraryEntry] {
        try await scan().filter { $0.parentPath == folder }
    }

    static func walk(_ folder: URL, relative: String) throws -> [LibraryEntry] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return [] }
        var out: [LibraryEntry] = []
        let ext = "." + NibFormat.packageExtension
        for name in names.sorted() {
            let rel = relative.isEmpty ? name : "\(relative)/\(name)"
            if let real = Placeholder.realName(name) {
                let markdown = NibFormat.isMarkdownName(real)
                guard real.hasSuffix(ext) || markdown else { continue }
                let realRel = relative.isEmpty ? real : "\(relative)/\(real)"
                out.append(LibraryEntry(id: folder.appending(path: real, directoryHint: markdown ? .notDirectory : .isDirectory),
                                        kind: .notebook, displayName: LibraryEntry.displayName(of: real),
                                        relativePath: realRel, parentPath: relative, downloadState: .notDownloaded,
                                        hasConflicts: false, modified: nil))
                continue
            }
            guard !name.hasPrefix(".") else { continue }
            let url = folder.appending(path: name, directoryHint: .isDirectory)
            // A symlink is not a library item: Nib never makes one, and one leads somewhere else (a link to the
            // folder itself would make the walk endless).
            if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true { continue }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if !isDir.boolValue {
                // A Markdown note is a plain file; other files in a library folder (attachments) are not listed.
                guard NibFormat.isMarkdownName(name) else { continue }
                let file = folder.appending(path: name, directoryHint: .notDirectory)
                let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                out.append(LibraryEntry(id: file, kind: .notebook, displayName: LibraryEntry.displayName(of: name),
                                        relativePath: rel, parentPath: relative, downloadState: .current,
                                        hasConflicts: false, modified: modified))
                continue
            }
            let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            if name.hasSuffix(ext) {
                out.append(LibraryEntry(id: url, kind: .notebook, displayName: String(name.dropLast(ext.count)),
                                        relativePath: rel, parentPath: relative, downloadState: .current,
                                        hasConflicts: false, modified: modified))
            } else {
                out.append(LibraryEntry(id: url, kind: .folder, displayName: name, relativePath: rel,
                                        parentPath: relative, downloadState: .current, hasConflicts: false,
                                        modified: modified))
                out += try walk(url, relative: rel)
            }
        }
        return out
    }

    /// Creates a folder, adding ` 2`, ` 3` on a clash. `parent` defaults to the root.
    @discardableResult
    public func createFolder(named name: String, in parent: URL? = nil) async throws -> URL {
        let parent = parent ?? root.documents
        try checkInside(parent, allowRoot: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let base = NameRules.sanitize(name)
        for _ in 0..<50 {
            let fileName = NameRules.uniqueName(base: base, ext: nil, existing: NameRules.existingNames(in: parent))
            let target = parent.appending(path: fileName, directoryHint: .isDirectory)
            do {
                try await io.write(target) { u in
                    try FileManager.default.createDirectory(at: u, withIntermediateDirectories: false)
                }
                return target
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue
            }
        }
        throw StoreError.nameTaken(name)
    }

    /// Renames a notebook (keeping `.nibnote`), a Markdown note (keeping its `.md`) or a folder in place. Throws
    /// `nameTaken` on a clash. The manifest title is separate; the caller may also call `NotebookPackage.setTitle`.
    @discardableResult
    public func rename(_ url: URL, to newName: String) async throws -> URL {
        try checkInside(url, allowRoot: false)
        let isNotebook = url.pathExtension == NibFormat.packageExtension
        let isMarkdown = LibraryScanner.isMarkdownFile(url)
        let base = NameRules.sanitize(newName)
        let fileName = isNotebook ? "\(base).\(NibFormat.packageExtension)" : isMarkdown ? "\(base).\(url.pathExtension)" : base
        let dest = url.deletingLastPathComponent().appending(path: fileName, directoryHint: isMarkdown ? .notDirectory : .isDirectory)
        if dest.lastPathComponent == url.lastPathComponent { return url }
        let existing = NameRules.existingNames(in: url.deletingLastPathComponent())
        // A case-only rename of the same item is allowed.
        let clash = existing.contains { $0.lowercased() == fileName.lowercased() }
            && fileName.lowercased() != url.lastPathComponent.lowercased()
        if clash { throw StoreError.nameTaken(fileName) }
        try await io.move(from: url, to: dest)
        return dest
    }

    /// Moves a notebook or folder into `folder` (the root when nil), adding ` 2` on a clash.
    @discardableResult
    public func move(_ url: URL, to folder: URL? = nil) async throws -> URL {
        let folder = folder ?? root.documents
        try checkInside(url, allowRoot: false)
        try checkInside(folder, allowRoot: true)
        if url.pathExtension != NibFormat.packageExtension, !LibraryScanner.isMarkdownFile(url) {
            // A folder cannot move into itself or below itself.
            if samePath(folder, url) || relativePath(of: folder, in: url) != nil {
                throw StoreError.invalidMove(url.lastPathComponent)
            }
        }
        if samePath(url.deletingLastPathComponent(), folder) { return url }
        let ext = url.pathExtension.isEmpty ? nil : url.pathExtension
        let stem = ext == nil ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
        let dest = uniqueURL(in: folder, stem: stem, ext: ext)
        try await io.move(from: url, to: dest)
        return dest
    }

    /// Moves a notebook or folder to Recently Deleted. Flush and close an open notebook first.
    @discardableResult
    public func delete(_ url: URL) async throws -> TrashItem {
        try checkInside(url, allowRoot: false)
        return try await trash.trash(url)
    }

    /// A Markdown note: a `.md` name that is not a folder on disk (a not-downloaded note has no file yet).
    public static func isMarkdownFile(_ url: URL) -> Bool {
        guard NibFormat.isMarkdown(url) else { return false }
        var isDir: ObjCBool = false
        return !(FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue)
    }

    private func checkInside(_ url: URL, allowRoot: Bool) throws {
        if allowRoot, samePath(url, root.documents) { return }
        guard relativePath(of: url, in: root.documents) != nil else {
            throw StoreError.outsideLibrary(url.lastPathComponent)
        }
    }
}
