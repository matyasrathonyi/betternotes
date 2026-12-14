import Foundation
import NibFormat

/// A study set package (FORMAT.md section 13): `cards/set.json` written whole with the previous
/// version kept, content-addressed ink and images, and a three-way merge when another writer changed
/// the set since it was read. Reads and writes go through `PackageFiles` and `PackageIO`, so a
/// locked set (section 8) stays sealed.
public actor StudySetPackage {
    public private(set) var url: URL
    public private(set) var manifest: Manifest
    public private(set) var set: StudySet
    /// The set as last read or written (the merge base).
    private var base: StudySet
    public private(set) var readOnlyReason: ReadOnlyReason?
    private let io: PackageIO
    private let root: StorageRoot?
    private var manifestBaseline: KindFiles.Baseline
    private var setBaseline: KindFiles.Baseline
    private var snapshotTaken = false
    /// How many saves merged another writer's changes (tests, diagnostics).
    public private(set) var mergeCount = 0

    public var isReadOnly: Bool { readOnlyReason != nil }
    public var previewPageID: PageID? { manifest.pages.first?.id }

    private init(url: URL, manifest: Manifest, set: StudySet, manifestBaseline: KindFiles.Baseline,
                 setBaseline: KindFiles.Baseline, readOnly: ReadOnlyReason?, io: PackageIO, root: StorageRoot?) {
        self.url = url
        self.manifest = manifest
        self.set = set
        self.base = set
        self.manifestBaseline = manifestBaseline
        self.setBaseline = setBaseline
        self.readOnlyReason = readOnly
        self.io = io
        self.root = root
    }

    /// The preview page: a 3:2 card-shaped page, so the library's card shows the set's cover.
    public static let previewSize = Size(w: 612, h: 792)

    /// A new study set (`Untitled Study Set` from + New). `files` are extra package files (ink and
    /// images of seeded cards), written before `set.json`.
    public static func create(in folder: URL, title: String = "Untitled Study Set", set: StudySet = StudySet(),
                              files: [String: Data] = [:], root: StorageRoot? = nil, gather: GatherState = .gathered,
                              knownNames: Set<String> = [], createdBy: CreatedBy? = nil,
                              io: PackageIO = PackageIO(label: "nib.studyset")) async throws -> StudySetPackage {
        let data = try NibJSON.encode(set)
        let manifest = KindFiles.newManifest(kind: .studySet, title: title, createdBy: createdBy,
                                             pages: [Page(size: previewSize, paper: .blank)])
        var all = files.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        all.append((StudySet.path, data))
        let (target, hash) = try await KindFiles.createPackage(in: folder, manifest: manifest, files: all,
                                                               gather: gather, knownNames: knownNames, io: io)
        let written = try NibJSON.decode(StudySet.self, from: data)
        let pkg = StudySetPackage(url: target, manifest: manifest, set: written, manifestBaseline: .hash(hash),
                                  setBaseline: .hash(sha256Hex(data)), readOnly: nil, io: io, root: root)
        await pkg.markCreated()
        return pkg
    }

    private func markCreated() { snapshotTaken = true }

    /// Opens a study set. A `set.json` that does not decode falls back to `set.prev.json`, read-only;
    /// a missing one is an empty set.
    public static func open(_ url: URL, root: StorageRoot? = nil,
                            io: PackageIO = PackageIO(label: "nib.studyset")) async throws -> StudySetPackage {
        try PackageFiles.checkReadable(url)
        struct Raw: Sendable {
            var manifest: Data?
            var previousManifest: Data?
            var set: Data?
            var setIsPlaceholder: Bool
            var previous: Data?
        }
        let raw = try await io.read(url, timeout: .seconds(60)) { u -> Raw in
            try KindFiles.checkOpening(u)
            let file = u.appending(path: StudySet.path)
            let ph = file.deletingLastPathComponent().appending(path: Placeholder.name(for: file.lastPathComponent))
            return Raw(manifest: try? PackageFiles.read(u.appending(path: NibFormat.manifestFileName)),
                       previousManifest: try? PackageFiles.read(u.appending(path: NibFormat.previousManifestFileName)),
                       set: try? PackageFiles.read(file),
                       setIsPlaceholder: FileManager.default.fileExists(atPath: ph.path),
                       previous: try? PackageFiles.read(u.appending(path: StudySet.previousPath)))
        }
        var readOnly: ReadOnlyReason?
        let manifest: Manifest
        var manifestBaseline: KindFiles.Baseline = .unknown
        if let d = raw.manifest, let m = try? NibJSON.decode(Manifest.self, from: d) {
            manifest = m
            manifestBaseline = .hash(sha256Hex(d))
        } else if let d = raw.previousManifest, let m = try? NibJSON.decode(Manifest.self, from: d) {
            manifest = m
            readOnly = .recoveredManifest
        } else {
            throw StoreError.manifestUnreadable(url.lastPathComponent)
        }
        if manifest.kind != .studySet { readOnly = readOnly ?? .unknownFormat(manifest.kind.rawValue) }

        var set = StudySet()
        var baseline: KindFiles.Baseline = .absent
        if raw.setIsPlaceholder {
            throw StoreError.notDownloaded(StudySet.path)
        } else if let d = raw.set {
            baseline = .hash(sha256Hex(d))
            if let s = try? NibJSON.decode(StudySet.self, from: d) {
                set = s
                if case .readOnly(let why) = s.access() { readOnly = readOnly ?? why }
            } else if let p = raw.previous, let s = try? NibJSON.decode(StudySet.self, from: p) {
                set = s
                readOnly = readOnly ?? .recoveredManifest
            } else {
                throw StoreError.manifestUnreadable(StudySet.path)
            }
        }
        return StudySetPackage(url: url, manifest: manifest, set: set, manifestBaseline: manifestBaseline,
                               setBaseline: baseline, readOnly: readOnly, io: io, root: root)
    }

    /// Saves the set if it changed: previous copy, then `set.json`. If another writer changed the
    /// file since it was read, the two are merged (`StudySet.merge`) and the result is written; the
    /// merged set is returned so the editor can show their cards too. Nil when nothing was written.
    @discardableResult
    public func save(_ next: StudySet) async throws -> StudySet? {
        if let readOnlyReason { throw StoreError.readOnly(readOnlyReason) }
        let data = try NibJSON.encode(next)
        let ours = KindFiles.Baseline.hash(sha256Hex(data))
        guard ours != setBaseline else {
            set = next
            return nil
        }
        if !snapshotTaken, let root {
            snapshotTaken = true
            _ = try? await SnapshotStore(root: root).take(url, notebookID: manifest.id, reason: .sessionStart)
        }
        let baseline = setBaseline, io = self.io, base = self.base
        let result = try await io.write(url, options: .forMerging) { u -> (Data, Bool) in
            try KindFiles.checkPackage(u)
            let file = u.appending(path: StudySet.path)
            let disk = KindFiles.state(of: file)
            var out = data
            var merged = false
            if !(KindFiles.unchanged(disk, baseline: baseline, ours: ours) || disk == .absent && baseline == .absent) {
                guard disk != .unknown, let theirsData = try? PackageFiles.read(file),
                      let theirs = try? NibJSON.decode(StudySet.self, from: theirsData) else {
                    // Not downloaded or not readable: never write over it.
                    throw StoreError.notDownloaded(StudySet.path)
                }
                if case .readOnly(let why) = theirs.access() { throw StoreError.readOnly(why) }
                out = try NibJSON.encode(StudySet.merge(base: base, ours: next, theirs: theirs))
                merged = true
            }
            if disk != .hash(sha256Hex(out)) {
                if let old = try? PackageFiles.read(file), !old.isEmpty {
                    try KindFiles.write(old, StudySet.previousPath, in: u, io: io)
                }
                try KindFiles.write(out, StudySet.path, in: u, io: io)
            }
            return (out, merged)
        }
        let written = try NibJSON.decode(StudySet.self, from: result.0)
        setBaseline = .hash(sha256Hex(result.0))
        if result.1 { mergeCount += 1 }
        set = written
        self.base = written
        return written
    }

    /// Reads `set.json` again when another writer changed it and this side has nothing unsaved (the
    /// caller saves first otherwise, which merges). Returns the new set, nil when unchanged.
    public func refresh() async throws -> StudySet? {
        let io = self.io
        let data = try await io.read(url, timeout: .seconds(30)) { u in try? PackageFiles.read(u.appending(path: StudySet.path)) }
        guard let data, KindFiles.Baseline.hash(sha256Hex(data)) != setBaseline,
              let fresh = try? NibJSON.decode(StudySet.self, from: data) else { return nil }
        setBaseline = .hash(sha256Hex(data))
        set = fresh
        base = fresh
        if case .readOnly(let why) = fresh.access() { readOnlyReason = readOnlyReason ?? why }
        return fresh
    }

    /// The set title in the manifest (the library and the tab show it).
    public func setTitle(_ title: String) async throws {
        if let readOnlyReason { throw StoreError.readOnly(readOnlyReason) }
        guard title != manifest.title else { return }
        var edited = manifest
        edited.title = title
        let m = edited
        let baseline = manifestBaseline, io = self.io
        let (written, hash) = try await io.write(url, options: .forMerging) { u in
            try KindFiles.checkPackage(u)
            return try KindFiles.writeManifest(m, baseline: baseline, added: [], removed: [], titleEdited: true,
                                               in: u, io: io)
        }
        manifest = written
        manifestBaseline = .hash(hash)
    }

    /// Stores a side's handwriting: `cards/ink/<sha256>.nibink` (Nib's ink file, FORMAT.md section 15), written once.
    /// Returns its path.
    public func addInk(_ data: Data) async throws -> String {
        try await addFile(data, rel: "\(StudySet.inkFolder)/\(sha256Hex(data)).\(NibFormat.cardInkExtension)")
    }

    /// Copies an image into `assets/` (content-addressed, never modified). Returns its path.
    public func addAsset(_ data: Data, ext: String) async throws -> String {
        try await addFile(data, rel: "\(NibFormat.assetsFolder)/\(sha256Hex(data)).\(ext.lowercased())")
    }

    private func addFile(_ data: Data, rel: String) async throws -> String {
        if let readOnlyReason { throw StoreError.readOnly(readOnlyReason) }
        let io = self.io
        try await io.write(url, options: .forMerging) { u in
            try KindFiles.checkPackage(u)
            if !FileManager.default.fileExists(atPath: u.appending(path: rel).path) {
                try KindFiles.write(data, rel, in: u, io: io)
            }
        }
        return rel
    }

    /// Reads a file the set refers to (ink or image), through the lock layer.
    public func readFile(_ rel: String) async throws -> Data {
        let io = self.io
        return try await io.read(url, timeout: .seconds(30)) { u in try PackageFiles.read(u.appending(path: rel)) }
    }

    public func writeThumbnail(_ png: Data) async throws {
        guard let id = previewPageID else { return }
        let io = self.io
        try await io.write(url, options: .forMerging) { u in
            try KindFiles.checkPackage(u)
            try KindFiles.write(png, Page.thumbnailPath(for: id), in: u, io: io)
        }
    }

    public func didMove(to newURL: URL) { url = newURL }
}

extension StudySetPackage {
    /// Adds cards to the set at `url` without an editor (lasso > Create Card from a notebook). The
    /// files (ink, images) are written first, then the set; a concurrent editor's changes merge.
    public static func append(_ cards: [StudyCard], files: [String: Data], to url: URL, root: StorageRoot? = nil) async throws {
        let pkg = try await open(url, root: root)
        for (rel, data) in files.sorted(by: { $0.key < $1.key }) {
            _ = try await pkg.addFile(data, rel: rel)
        }
        var next = await pkg.set
        next.cards += cards
        try await pkg.save(next)
    }
}
