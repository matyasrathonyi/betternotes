import Foundation
import NibFormat
import NibInkFile

/// What a board holds when it is read: every tile file's content (canonical tiles nearest the
/// viewport first, then conflict copies), and the objects of all its object files.
public struct BoardContent: Sendable {
    public var meta: BoardMeta
    /// Ink tile files, nearest the saved viewport first. Strokes are in board coordinates.
    public var ink: [(tile: BoardTile, data: Data)]
    /// Objects of every objects file (ink items left out), in tile order.
    public var objects: [PageItem]
    /// Conflict copies were read: the next save files their items into tiles and removes them.
    public var hadConflictCopies: Bool
    /// Files that failed the checks (empty, not a sound `.nibink`, refused by the ink validator, not JSON). The board
    /// is read-only.
    public var damaged: [String]
    /// The ink validator's decoded value of each tile in `ink` (same order), when `loadBoard` was given a validator:
    /// the app reads its strokes from here instead of decoding the bytes again. Empty without a validator.
    public var inkDecoded: [(any Sendable)?] = []

    public var isWritable: Bool { damaged.isEmpty && !meta.access().isReadOnly }
}

/// What one board save did.
public struct BoardSaveReport: Sendable, Equatable {
    public var written: [String] = []
    public var removed: [String] = []
    /// Our versions of tiles another writer changed, saved beside theirs.
    public var conflicts: [String] = []
    public var didWrite: Bool { !written.isEmpty || !removed.isEmpty || !conflicts.isEmpty }
}

/// What a new whiteboard starts with (Convert to Whiteboard): one board's tiles and the asset files
/// to copy in.
public struct BoardSeed: Sendable {
    public var meta: BoardMeta
    public var ink: [BoardTile: Data]
    public var objects: [BoardTile: [PageItem]]
    /// Package-relative asset path to its bytes.
    public var assets: [String: Data]

    public init(meta: BoardMeta, ink: [BoardTile: Data] = [:], objects: [BoardTile: [PageItem]] = [:],
                assets: [String: Data] = [:]) {
        self.meta = meta
        self.ink = ink
        self.objects = objects
        self.assets = assets
    }
}

/// A whiteboard package (FORMAT.md section 10): the board list (manifest preview pages), each
/// board's metadata, and its tile files, written tile by tile with hash checks.
public actor WhiteboardPackage {
    public private(set) var url: URL
    public private(set) var manifest: Manifest
    public private(set) var boards: [String: BoardMeta] = [:]
    public let readOnlyReason: ReadOnlyReason?
    private let io: PackageIO
    private let root: StorageRoot?
    private var manifestBaseline: KindFiles.Baseline
    private var metaBaselines: [String: KindFiles.Baseline] = [:]
    /// Every tile file read or written in this session, by package-relative path.
    private var tileBaselines: [String: KindFiles.Baseline] = [:]
    private var loaded = Set<String>()
    private var added = Set<PageID>()
    private var removedIDs = Set<PageID>()
    private var titleEdited = false
    private var manifestPending = false
    private var snapshotTaken = false

    public var isReadOnly: Bool { readOnlyReason != nil }

    /// Boards in sidebar order.
    public var boardList: [BoardMeta] {
        manifest.pages.compactMap { boards[$0.id.rawValue] }
    }

    private init(url: URL, manifest: Manifest, baseline: KindFiles.Baseline, io: PackageIO, root: StorageRoot?,
                 readOnly: ReadOnlyReason?) {
        self.url = url
        self.manifest = manifest
        self.manifestBaseline = baseline
        self.io = io
        self.root = root
        self.readOnlyReason = readOnly
    }

    // MARK: Create and open

    /// A new whiteboard with one board (`Board 1`, Dot Grid, White unless given), or the boards of
    /// `seeds` (Convert to Whiteboard). Everything is written before the manifest.
    public static func create(in folder: URL, title: String, background: BoardBackground = BoardBackground(),
                              seeds: [BoardSeed] = [], root: StorageRoot? = nil, gather: GatherState = .gathered,
                              knownNames: Set<String> = [], createdBy: CreatedBy? = nil,
                              io: PackageIO = PackageIO(label: "nib.whiteboard")) async throws -> WhiteboardPackage {
        let all = seeds.isEmpty ? [BoardSeed(meta: BoardMeta(title: "Board 1", background: background))] : seeds
        var files: [(String, Data)] = []
        var assetsDone = Set<String>()
        for seed in all {
            for (path, data) in seed.assets where assetsDone.insert(path).inserted { files.append((path, data)) }
            for (tile, data) in seed.ink.sorted(by: { $0.key < $1.key }) {
                files.append((BoardPaths.ink(seed.meta.id, tile), data))
            }
            for (tile, items) in seed.objects.sorted(by: { $0.key < $1.key }) where !items.isEmpty {
                files.append((BoardPaths.objects(seed.meta.id, tile), try objectsData(board: seed.meta.id, tile: tile, items: items)))
            }
            files.append((BoardPaths.meta(seed.meta.id), try NibJSON.encode(seed.meta)))
        }
        let pages = all.map { previewPage(for: $0.meta) }
        let manifest = KindFiles.newManifest(kind: .whiteboard, title: title, createdBy: createdBy, pages: pages)
        let (target, hash) = try await KindFiles.createPackage(in: folder, manifest: manifest, files: files,
                                                               gather: gather, knownNames: knownNames, io: io)
        let pkg = WhiteboardPackage(url: target, manifest: manifest, baseline: .hash(hash), io: io, root: root, readOnly: nil)
        await pkg.markCreated(all.map(\.meta), files: files)
        return pkg
    }

    private func markCreated(_ metas: [BoardMeta], files: [(String, Data)]) {
        for m in metas {
            boards[m.id] = m
            metaBaselines[m.id] = (try? NibJSON.encode(m)).map { .hash(sha256Hex($0)) } ?? .unknown
        }
        for (path, data) in files where path.hasPrefix(DocumentKind.whiteboardFolder + "/") && !path.hasSuffix(BoardMeta.fileName) {
            tileBaselines[path] = .hash(sha256Hex(data))
        }
        snapshotTaken = true
    }

    /// Opens a whiteboard: the manifest (falling back to `manifest.prev.json`), every board's
    /// `board.json`, and board folders the manifest does not list (added when a writer stopped).
    public static func open(_ url: URL, root: StorageRoot? = nil,
                            io: PackageIO = PackageIO(label: "nib.whiteboard")) async throws -> WhiteboardPackage {
        // A locked package opens only after it is unlocked (its key in the ring): FORMAT.md section 8.
        try PackageFiles.checkReadable(url)
        struct Raw: Sendable {
            var manifest: Data?
            var previous: Data?
            var metas: [String: Data]
        }
        let raw = try await io.read(url, timeout: .seconds(60)) { u -> Raw in
            try KindFiles.checkOpening(u)
            let fm = FileManager.default
            let boardsDir = u.appending(path: DocumentKind.whiteboardFolder, directoryHint: .isDirectory)
            var metas: [String: Data] = [:]
            for name in (try? fm.contentsOfDirectory(atPath: boardsDir.path)) ?? [] where !name.hasPrefix(".") {
                if let d = try? PackageFiles.read(boardsDir.appending(path: name).appending(path: BoardMeta.fileName)) {
                    metas[name] = d
                }
            }
            return Raw(manifest: try? PackageFiles.read(u.appending(path: NibFormat.manifestFileName)),
                       previous: try? PackageFiles.read(u.appending(path: NibFormat.previousManifestFileName)),
                       metas: metas)
        }
        var readOnly: ReadOnlyReason?
        var manifest: Manifest
        var baseline: KindFiles.Baseline = .unknown
        if let d = raw.manifest, let m = try? NibJSON.decode(Manifest.self, from: d) {
            manifest = m
            baseline = .hash(sha256Hex(d))
        } else if let d = raw.previous, let m = try? NibJSON.decode(Manifest.self, from: d) {
            manifest = m
            readOnly = .recoveredManifest
        } else {
            throw StoreError.manifestUnreadable(url.lastPathComponent)
        }
        if case .readOnly(let why) = manifest.access() { readOnly = readOnly ?? why }
        if manifest.kind != .whiteboard { readOnly = readOnly ?? .unknownFormat(manifest.kind.rawValue) }

        let pkg = WhiteboardPackage(url: url, manifest: manifest, baseline: baseline, io: io, root: root, readOnly: readOnly)
        await pkg.finishOpen(raw.metas)
        return pkg
    }

    private func finishOpen(_ metas: [String: Data]) {
        for (id, data) in metas {
            guard let m = try? NibJSON.decode(BoardMeta.self, from: data), m.id == id else { continue }
            boards[id] = m
            metaBaselines[id] = .hash(sha256Hex(data))
        }
        // A listed board without a readable board.json still opens (defaults), so its tiles show.
        for page in manifest.pages where boards[page.id.rawValue] == nil {
            boards[page.id.rawValue] = BoardMeta(id: page.id.rawValue, title: "Board \(manifest.pages.firstIndex(of: page).map { $0 + 1 } ?? 1)")
            metaBaselines[page.id.rawValue] = .absent
        }
        // Board folders no page lists: a board added when the writer stopped.
        let listed = Set(manifest.pages.map(\.id.rawValue))
        for id in boards.keys.sorted() where !listed.contains(id) {
            manifest.pages.append(Self.previewPage(for: boards[id]!))
            added.insert(PageID(id))
            manifestPending = true
        }
    }

    static func previewPage(for meta: BoardMeta) -> Page {
        Page(id: PageID(meta.id), size: .boardPreview, paper: meta.background.paper)
    }

    // MARK: Boards

    /// The tile check `loadBoard` runs when the caller passes none: the whole file decoded (`NibInkFile.decode`), and a
    /// tile whose strokes carry extension blocks refused, since no board can keep them through a save.
    static let tileCheck = InkValidator.decoding { data in
        let strokes = try NibInkFile.decode(data)
        if strokes.contains(where: { !$0.extensions.isEmpty }) {
            throw PageInkFile.NeedsNewerReader(formatVersion: Int(NibInkFile.formatVersion))
        }
        return (strokes.count, nil)
    }

    /// Reads a board's tiles (coordinated, one read of the board folder). Every tile is decoded here, as `loadPage`
    /// decodes a page: a tile that passes the file checks but whose strokes do not decode, or that holds parts a save
    /// would lose, is `damaged` like any other. `inkValidator` replaces the default check (`tileCheck`) and hands its
    /// decoded values back in `inkDecoded`, so the app decodes each tile once (`BoardInkStore.validator`).
    public func loadBoard(_ id: String, inkValidator: InkValidator? = nil) async throws -> BoardContent {
        guard let meta = boards[id] else { throw StoreError.pageNotFound(PageID(id)) }
        struct Raw: Sendable {
            var ink: [(String, Data?, Bool)] = []
            var objects: [(String, Data?, Bool)] = []
        }
        let folder = BoardPaths.folder(id)
        let raw = try await io.read(url, timeout: .seconds(60)) { u -> Raw in
            try KindFiles.checkPackage(u)
            let fm = FileManager.default
            var r = Raw()
            for (sub, isInk) in [(BoardPaths.inkFolder, true), (BoardPaths.objectsFolder, false)] {
                let dir = u.appending(path: folder).appending(path: sub, directoryHint: .isDirectory)
                let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
                let listing = Placeholder.listing(names)
                for name in listing.present where !name.hasPrefix(".") {
                    let rel = "\(folder)/\(sub)/\(name)"
                    let ext = isInk ? NibFormat.boardInkExtension : "json"
                    guard (name as NSString).pathExtension == ext else { continue }
                    let entry = (rel, try? PackageFiles.read(dir.appending(path: name)), false)
                    if isInk { r.ink.append(entry) } else { r.objects.append(entry) }
                }
                for name in listing.placeholders {
                    let entry = ("\(folder)/\(sub)/\(name)", nil as Data?, true)
                    if isInk { r.ink.append(entry) } else { r.objects.append(entry) }
                }
            }
            return r
        }
        var damaged: [String] = []
        var ink: [(BoardTile, Data)] = []
        var conflicts: [(BoardTile, Data)] = []
        var decoded: [String: any Sendable] = [:]
        var hadConflicts = false
        for (rel, data, placeholder) in raw.ink {
            guard let parsed = BoardPaths.tile(ofFile: (rel as NSString).lastPathComponent) else { continue }
            guard let data, !placeholder else {
                tileBaselines[rel] = .unknown
                damaged.append(rel)
                continue
            }
            tileBaselines[rel] = .hash(sha256Hex(data))
            // A tile is Nib's ink file (FORMAT.md sections 10 and 15): magic, versions, lengths and CRC32C, then the
            // full decode (the caller's validator, or `tileCheck`).
            let check = PageInkFile.check(data, validator: inkValidator ?? Self.tileCheck)
            if check.damage != nil {
                damaged.append(rel)
                continue
            }
            if let payload = check.payload { decoded[Self.decodedKey(parsed.tile, parsed.isConflict, data)] = payload }
            if parsed.isConflict { conflicts.append((parsed.tile, data)); hadConflicts = true } else { ink.append((parsed.tile, data)) }
        }
        var objects: [(BoardTile, [PageItem])] = []
        for (rel, data, placeholder) in raw.objects {
            guard let parsed = BoardPaths.tile(ofFile: (rel as NSString).lastPathComponent) else { continue }
            guard let data, !placeholder else {
                tileBaselines[rel] = .unknown
                damaged.append(rel)
                continue
            }
            tileBaselines[rel] = .hash(sha256Hex(data))
            guard let decoded = try? NibJSON.decode(PageObjects.self, from: data) else {
                damaged.append(rel)
                continue
            }
            if case .readOnly = decoded.access() { damaged.append(rel) }
            if parsed.isConflict { hadConflicts = true }
            let items = decoded.layers.flatMap(\.items).filter { if case .ink = $0 { false } else { true } }
            objects.append((parsed.tile, items))
        }
        loaded.insert(id)
        let vp = meta.viewport
        let order = BoardTile.nearestFirst(ink.map(\.0), to: vp?.x ?? 0, vp?.y ?? 0, tileSize: meta.tileSize)
        let byTile = Dictionary(ink, uniquingKeysWith: { a, _ in a })
        let sortedInk = order.compactMap { t in byTile[t].map { (tile: t, data: $0) } }
            + conflicts.sorted { $0.0 < $1.0 }.map { (tile: $0.0, data: $0.1) }
        var content = BoardContent(meta: meta, ink: sortedInk,
                                   objects: objects.sorted { $0.0 < $1.0 }.flatMap(\.1),
                                   hadConflictCopies: hadConflicts, damaged: damaged.sorted())
        if inkValidator != nil {
            let canonical = sortedInk.count - conflicts.count
            content.inkDecoded = sortedInk.enumerated().map { i, t in decoded[Self.decodedKey(t.tile, i >= canonical, t.data)] }
        }
        return content
    }

    /// Key of a tile's decoded value: canonical tiles are unique by tile, conflict copies by their bytes as well.
    private static func decodedKey(_ tile: BoardTile, _ conflict: Bool, _ data: Data) -> String {
        conflict ? "c\(tile.name):\(sha256Hex(data))" : tile.name
    }

    static func objectsData(board: String, tile: BoardTile, items: [PageItem]) throws -> Data {
        var objects = PageObjects.empty(pageId: PageID(board), inkPath: BoardPaths.ink(board, tile))
        objects.formatVersion = max(objects.formatVersion, 2)
        if !objects.layers.isEmpty { objects.layers[0].items.append(contentsOf: items) }
        return try NibJSON.encode(objects)
    }

    /// Saves a board: `ink` and `objects` are its complete content by tile. Only tiles whose bytes
    /// changed are written; tile files no longer wanted (emptied tiles, conflict copies) are removed.
    /// A tile another writer changed keeps their file and gets ours beside it as a conflict copy.
    @discardableResult
    public func saveBoard(_ id: String, ink: [BoardTile: Data], objects: [BoardTile: [PageItem]]) async throws -> BoardSaveReport {
        if let readOnlyReason { throw StoreError.readOnly(readOnlyReason) }
        guard loaded.contains(id) else { throw StoreError.pageNotLoaded(PageID(id)) }
        var wanted: [String: Data] = [:]
        for (tile, data) in ink { wanted[BoardPaths.ink(id, tile)] = data }
        for (tile, items) in objects where !items.isEmpty {
            wanted[BoardPaths.objects(id, tile)] = try Self.objectsData(board: id, tile: tile, items: items)
        }
        let folder = BoardPaths.folder(id) + "/"
        let known = tileBaselines.filter { $0.key.hasPrefix(folder) }
        // Nothing to do when every wanted file is what we last saw and nothing else is known.
        let changed = wanted.filter { known[$0.key] != .hash(sha256Hex($0.value)) }
        let stale = known.filter { wanted[$0.key] == nil && $0.value != .absent }
        if changed.isEmpty && stale.isEmpty { return BoardSaveReport() }
        await takeSnapshotIfNeeded()

        struct Outcome: Sendable {
            var report = BoardSaveReport()
            var baselines: [String: KindFiles.Baseline] = [:]
            var error: StoreError?
        }
        let baselines = known
        let io = self.io
        let inkFirst = changed.sorted { a, b in
            let ai = a.key.hasSuffix(NibFormat.boardInkExtension), bi = b.key.hasSuffix(NibFormat.boardInkExtension)
            return ai != bi ? ai : a.key < b.key
        }
        let staleList = stale.sorted { $0.key < $1.key }
        let out = try await io.write(url, options: .forMerging) { u -> Outcome in
            var o = Outcome()
            do {
                try KindFiles.checkPackage(u)
                for (rel, data) in inkFirst {
                    let ours = KindFiles.Baseline.hash(sha256Hex(data))
                    let disk = KindFiles.state(of: u.appending(path: rel))
                    if KindFiles.unchanged(disk, baseline: baselines[rel] ?? .absent, ours: ours) {
                        if disk != ours { try KindFiles.write(data, rel, in: u, io: io) }
                        o.report.written.append(rel)
                        o.baselines[rel] = ours
                    } else {
                        let copy = KindFiles.conflictPath(for: rel, in: u)
                        try KindFiles.write(data, copy, in: u, io: io)
                        o.report.conflicts.append(copy)
                        o.baselines[copy] = ours
                        o.baselines[rel] = disk
                    }
                }
                for (rel, baseline) in staleList {
                    guard let file = ContainedPath.url(rel, in: u) else { continue }
                    let disk = KindFiles.state(of: file)
                    if disk == .absent { o.baselines[rel] = .absent; continue }
                    // Changed by someone else since we read it: theirs stays.
                    guard KindFiles.unchanged(disk, baseline: baseline) else { continue }
                    try FileManager.default.removeItem(at: file)
                    o.report.removed.append(rel)
                    o.baselines[rel] = .absent
                }
            } catch let e as StoreError {
                o.error = e
            } catch {
                o.error = .coordinationFailed(String(describing: error))
            }
            return o
        }
        for (k, v) in out.baselines { tileBaselines[k] = v }
        if let error = out.error { throw error }
        try await flushManifestIfPending()
        return out.report
    }

    /// Adds a board after `after` (at the end when nil). Writes `board.json`, then the manifest.
    @discardableResult
    public func addBoard(title: String? = nil, background: BoardBackground? = nil, after: String? = nil) async throws -> BoardMeta {
        if let readOnlyReason { throw StoreError.readOnly(readOnlyReason) }
        let meta = BoardMeta(title: title ?? nextBoardTitle(),
                             background: background ?? boardList.last?.background ?? BoardBackground())
        try await writeMeta(meta)
        boards[meta.id] = meta
        loaded.insert(meta.id)
        let page = Self.previewPage(for: meta)
        let index = after.flatMap { a in manifest.pages.firstIndex { $0.id.rawValue == a } }.map { $0 + 1 }
        manifest.pages.insert(page, at: index ?? manifest.pages.count)
        added.insert(page.id)
        try await writeManifest()
        return meta
    }

    /// `Board N` with the first number not in use.
    public func nextBoardTitle() -> String {
        let used = Set(boards.values.map(\.title))
        var n = boards.count + 1
        while used.contains("Board \(n)") { n += 1 }
        return "Board \(n)"
    }

    /// Rename, background or viewport. Background changes also go to the preview page's paper.
    public func updateMeta(_ meta: BoardMeta) async throws {
        if let readOnlyReason { throw StoreError.readOnly(readOnlyReason) }
        guard let old = boards[meta.id] else { throw StoreError.pageNotFound(PageID(meta.id)) }
        guard old != meta else { return }
        try await writeMeta(meta)
        boards[meta.id] = meta
        if old.background != meta.background, let i = manifest.index(of: PageID(meta.id)) {
            manifest.pages[i].paper = meta.background.paper
            try await writeManifest()
        }
    }

    /// Copies a board's files to a new board placed after it.
    @discardableResult
    public func duplicateBoard(_ id: String) async throws -> BoardMeta {
        if let readOnlyReason { throw StoreError.readOnly(readOnlyReason) }
        guard let source = boards[id] else { throw StoreError.pageNotFound(PageID(id)) }
        var meta = source
        meta.id = UUID().uuidString
        meta.title = nextBoardTitle()
        meta.createdAt = .nibNow()
        let newID = meta.id
        let metaData = try NibJSON.encode(meta)
        let io = self.io
        let written = try await io.write(url, options: .forMerging) { u -> [String: String] in
            try KindFiles.checkPackage(u)
            let fm = FileManager.default
            var hashes: [String: String] = [:]
            for sub in [BoardPaths.inkFolder, BoardPaths.objectsFolder] {
                let dir = u.appending(path: BoardPaths.folder(id)).appending(path: sub, directoryHint: .isDirectory)
                for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where !name.hasPrefix(".") {
                    guard var data = try? PackageFiles.read(dir.appending(path: name)), !data.isEmpty else { continue }
                    if sub == BoardPaths.objectsFolder, var objects = try? NibJSON.decode(PageObjects.self, from: data) {
                        objects.pageId = PageID(newID)
                        data = try NibJSON.encode(objects)
                    }
                    let rel = "\(BoardPaths.folder(newID))/\(sub)/\(name)"
                    try KindFiles.write(data, rel, in: u, io: io)
                    hashes[rel] = sha256Hex(data)
                }
            }
            try KindFiles.write(metaData, BoardPaths.meta(newID), in: u, io: io)
            return hashes
        }
        for (k, v) in written { tileBaselines[k] = .hash(v) }
        metaBaselines[newID] = .hash(sha256Hex(metaData))
        boards[newID] = meta
        loaded.insert(newID)
        let page = Self.previewPage(for: meta)
        let index = manifest.pages.firstIndex { $0.id.rawValue == id }.map { $0 + 1 } ?? manifest.pages.count
        manifest.pages.insert(page, at: index)
        added.insert(page.id)
        try await writeManifest()
        return meta
    }

    /// Moves a board in the list.
    public func moveBoard(_ id: String, to index: Int) async throws {
        if let readOnlyReason { throw StoreError.readOnly(readOnlyReason) }
        guard let from = manifest.index(of: PageID(id)) else { return }
        let page = manifest.pages.remove(at: from)
        manifest.pages.insert(page, at: max(0, min(index, manifest.pages.count)))
        try await writeManifest()
    }

    /// Removes a board: the manifest first, then its folder moves to `removed/boards/<id>` (kept).
    /// The last board cannot be removed.
    public func deleteBoard(_ id: String) async throws {
        if let readOnlyReason { throw StoreError.readOnly(readOnlyReason) }
        guard manifest.pages.count > 1, let i = manifest.index(of: PageID(id)) else { return }
        manifest.pages.remove(at: i)
        removedIDs.insert(PageID(id))
        added.remove(PageID(id))
        try await writeManifest()
        boards[id] = nil
        loaded.remove(id)
        let io = self.io
        try await io.write(url, options: .forMerging) { u in
            let fm = FileManager.default
            // A board id from a hand-made manifest that leads out of the package moves nothing.
            guard let src = ContainedPath.url(BoardPaths.folder(id), in: u), fm.fileExists(atPath: src.path) else { return }
            var dst = try containedFile(BoardPaths.removed(id), in: u)
            if fm.fileExists(atPath: dst.path) { dst = u.appending(path: BoardPaths.removed(id) + "-" + randomHex8()) }
            try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: src, to: dst)
        }
        tileBaselines = tileBaselines.filter { !$0.key.hasPrefix(BoardPaths.folder(id) + "/") }
    }

    /// The document title (Rename from the tab menu). The file name is the library's business.
    public func setTitle(_ title: String) async throws {
        if let readOnlyReason { throw StoreError.readOnly(readOnlyReason) }
        guard title != manifest.title else { return }
        manifest.title = title
        titleEdited = true
        try await writeManifest()
    }

    /// The library preview of a board (`thumbs/<id>.png`, a cache).
    public func writeThumbnail(_ png: Data, board id: String) async throws {
        let io = self.io
        try await io.write(url, options: .forMerging) { u in
            try KindFiles.checkPackage(u)
            try KindFiles.write(png, Page.thumbnailPath(for: PageID(id)), in: u, io: io)
        }
    }

    /// Copies an image into `assets/` (content-addressed, shared with notebooks' rules). Returns its path.
    public func addAsset(_ data: Data, ext: String) async throws -> String {
        if let readOnlyReason { throw StoreError.readOnly(readOnlyReason) }
        try FreeSpace.check(Int64(data.count), at: url)
        let rel = "\(NibFormat.assetsFolder)/\(sha256Hex(data)).\(ext.lowercased())"
        let io = self.io
        try await io.write(url, options: .forMerging) { u in
            try KindFiles.checkPackage(u)
            if !FileManager.default.fileExists(atPath: u.appending(path: rel).path) {
                try KindFiles.write(data, rel, in: u, io: io)
            }
        }
        return rel
    }

    /// The package moved (rename, Move): later writes go to the new place.
    public func didMove(to newURL: URL) { url = newURL }

    // MARK: Internals

    private func writeMeta(_ meta: BoardMeta) async throws {
        let data = try NibJSON.encode(meta)
        let io = self.io
        // board.json holds settings only: ours wins over a concurrent edit (FORMAT.md section 10).
        try await io.write(url, options: .forMerging) { u in
            try KindFiles.checkPackage(u)
            try KindFiles.write(data, BoardPaths.meta(meta.id), in: u, io: io)
        }
        metaBaselines[meta.id] = .hash(sha256Hex(data))
    }

    private func flushManifestIfPending() async throws {
        if manifestPending { try await writeManifest() }
    }

    private func writeManifest() async throws {
        let m = manifest, baseline = manifestBaseline, added = self.added, removed = removedIDs
        let titleEdited = self.titleEdited, io = self.io
        let (written, hash) = try await io.write(url, options: .forMerging) { u in
            try KindFiles.checkPackage(u)
            return try KindFiles.writeManifest(m, baseline: baseline, added: added, removed: removed,
                                               titleEdited: titleEdited, in: u, io: io)
        }
        // Boards another device added stay listed (and are written back); `boardList` shows them
        // once their board.json is read on the next open.
        manifest = written
        manifestBaseline = .hash(hash)
        manifestPending = false
    }

    private func takeSnapshotIfNeeded() async {
        guard !snapshotTaken, let root else { return }
        snapshotTaken = true
        _ = try? await SnapshotStore(root: root).take(url, notebookID: manifest.id, reason: .sessionStart)
    }
}
