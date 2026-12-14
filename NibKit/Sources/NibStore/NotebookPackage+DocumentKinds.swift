import Foundation
import NibFormat

/// Shared plumbing of the whiteboard and text document stores (FORMAT.md sections 8 to 10): create a
/// package with a kind, read and write files with hash baselines, merge the manifest.
///
/// These packages are `.nibnote` folders, so the library code works on them unchanged; their content
/// lives in `boards/` and `text/`, which `NotebookPackage` never reads or writes.
enum KindFiles {
    enum Baseline: Sendable, Equatable {
        case absent
        case hash(String)
        /// A placeholder or unreadable file: never equal to anything we saw.
        case unknown
    }

    static func state(of file: URL) -> Baseline {
        let fm = FileManager.default
        if fm.fileExists(atPath: file.path) {
            guard let d = try? PackageFiles.read(file) else { return .unknown }
            return .hash(sha256Hex(d))
        }
        let ph = file.deletingLastPathComponent().appending(path: Placeholder.name(for: file.lastPathComponent))
        return fm.fileExists(atPath: ph.path) ? .unknown : .absent
    }

    /// The disk copy is the one we last saw (or already ours): safe to replace.
    static func unchanged(_ disk: Baseline, baseline: Baseline, ours: Baseline? = nil) -> Bool {
        if let ours, disk == ours { return true }
        return disk == baseline && disk != .unknown
    }

    static func write(_ data: Data, _ rel: String, in pkg: URL, io: PackageIO) throws {
        let target = try containedFile(rel, in: pkg)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try io.writeFile(data, to: target)
    }

    /// `<stem>.conflict-<8hex>.<ext>` next to `rel`, not taken yet.
    static func conflictPath(for rel: String, in pkg: URL) -> String {
        let ns = rel as NSString
        let ext = ns.pathExtension
        let stem = (ns.lastPathComponent as NSString).deletingPathExtension
        let dir = ns.deletingLastPathComponent
        while true {
            let name = "\(stem).conflict-\(randomHex8()).\(ext)"
            let path = dir.isEmpty ? name : "\(dir)/\(name)"
            if !FileManager.default.fileExists(atPath: pkg.appending(path: path).path) { return path }
        }
    }

    /// `checkPackage`, and no symlink anywhere in the package (`refuseSymlinks`): run once when a package opens.
    static func checkOpening(_ pkg: URL) throws {
        try checkPackage(pkg)
        try refuseSymlinks(in: pkg)
    }

    /// A package holding a symlink is refused (`StoreError.outsidePackage`): Nib never makes one, and one put there
    /// could lead reads and writes out of the package. A package copied in loses its links (`NotebookCopy`); one
    /// placed in the library folder by other means is refused here when it opens.
    static func refuseSymlinks(in pkg: URL) throws {
        if let link = ContainedPath.firstSymlink(in: pkg) { throw StoreError.outsidePackage(link) }
    }

    static func checkPackage(_ pkg: URL) throws {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: pkg.path, isDirectory: &isDir), isDir.boolValue else {
            throw StoreError.packageMissing(pkg.lastPathComponent)
        }
    }

    /// Writes `manifest` (after copying the current one to `manifest.prev.json`). If the disk copy
    /// changed since `baseline`, merges first: the other writer's manifest, plus preview pages we
    /// added, minus pages we removed, plus our title when we changed it. Returns what was written.
    static func writeManifest(_ manifest: Manifest, baseline: Baseline, added: Set<PageID>, removed: Set<PageID>,
                              titleEdited: Bool, in pkg: URL, io: PackageIO) throws -> (Manifest, String) {
        let url = pkg.appending(path: NibFormat.manifestFileName)
        var out = manifest
        let disk = state(of: url)
        if !unchanged(disk, baseline: baseline), let data = try? PackageFiles.read(url),
           let theirs = try? NibJSON.decode(Manifest.self, from: data), theirs.id == manifest.id {
            var merged = theirs
            merged.pages.removeAll { removed.contains($0.id) }
            for page in manifest.pages where added.contains(page.id) && !merged.pages.contains(where: { $0.id == page.id }) {
                merged.pages.append(page)
            }
            // Preview papers follow our boards' backgrounds.
            for i in merged.pages.indices {
                if let ours = manifest.page(merged.pages[i].id) { merged.pages[i].paper = ours.paper }
            }
            if titleEdited { merged.title = manifest.title }
            merged.kind = manifest.kind
            out = merged
        }
        if let old = try? PackageFiles.read(url), !old.isEmpty {
            try io.writeFile(old, to: pkg.appending(path: NibFormat.previousManifestFileName))
        }
        let data = try NibJSON.encode(out)
        try io.writeFile(data, to: url)
        return (out, sha256Hex(data))
    }

    /// Creates `<sanitized title>.nibnote` in `folder` with `manifest` and the extra `files`
    /// (package-relative path to bytes), all inside one coordinated write. Fails over to ` 2`, ` 3`
    /// names like `NotebookPackage.create`.
    static func createPackage(in folder: URL, manifest: Manifest, files: [(String, Data)], gather: GatherState,
                              knownNames: Set<String>, io: PackageIO) async throws -> (URL, String) {
        guard gather != .gathering else { throw StoreError.gatherPending }
        let data = try NibJSON.encode(manifest)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var tried = knownNames
        for _ in 0..<50 {
            let existing = NameRules.existingNames(in: folder).union(tried)
            let name = NameRules.notebookPackageName(title: manifest.title, notebookID: manifest.id,
                                                     existing: existing, gather: gather)
            let target = folder.appending(path: name, directoryHint: .isDirectory)
            do {
                try await io.write(target) { u in
                    try FileManager.default.createDirectory(at: u, withIntermediateDirectories: false)
                    do {
                        // Content first, manifest last: a crash leaves no manifest pointing at missing files.
                        for (rel, bytes) in files { try write(bytes, rel, in: u, io: io) }
                        try io.writeFile(data, to: u.appending(path: NibFormat.manifestFileName))
                    } catch {
                        // The package was made just now (never an existing one): a failed write takes it away again,
                        // so no half-made package stays under the title. Not a name clash, so no next name is tried.
                        try? FileManager.default.removeItem(at: u)
                        throw (error as? StoreError) ?? StoreError.coordinationFailed(String(describing: error))
                    }
                }
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                tried.insert(name)
                continue
            }
            return (target, sha256Hex(data))
        }
        throw StoreError.nameTaken(manifest.title)
    }

    /// Info for a new document's manifest.
    static func newManifest(kind: DocumentKind, title: String, createdBy: CreatedBy?, pages: [Page]) -> Manifest {
        var m = Manifest(title: title, createdBy: createdBy, pages: pages)
        m.kind = kind
        return m
    }
}

extension NotebookPackage {
    /// The kind of an existing package, read with one coordinated read of its manifest.
    public static func documentKind(of url: URL, io: PackageIO = PackageIO()) async -> DocumentKind {
        (try? await io.read(url, timeout: .seconds(20)) { u in DocumentKind.of(package: u) }) ?? DocumentKind.of(package: url)
    }
}
