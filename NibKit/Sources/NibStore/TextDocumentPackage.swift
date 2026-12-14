import Foundation
import NibFormat

/// What a save did. `merged` is set when another writer had changed the file: its blocks were merged with ours
/// (`TextMerge`) and the merge was written; the editor shows `merged.document` from then on.
public struct TextSaveOutcome: Sendable {
    public var wrote: Bool
    public var merged: TextMerge.Result?
    /// With merging off (`TextMergeSwitch`): where the other writer's version was kept, ours having gone to
    /// `document.json`.
    public var theirsKeptAt: String? = nil
}

/// Another writer's `document.json` merged with the editor's document (`TextDocumentPackage.takeRemote`).
public struct TextRemoteMerge: Sendable {
    public var result: TextMerge.Result
    /// The merge differs from the file (the editor had edits the file does not): save it.
    public var needsSave: Bool
}

/// Presenter messages about an open text document, settled (`TextDocumentPackage.remoteDelay`).
public struct TextRemoteNote: Sendable, Equatable {
    /// A conflict version appeared (iCloud): resolve versions before reading the file.
    public var versions: Bool
    public init(versions: Bool) { self.versions = versions }
}

/// Block merge of text documents (FORMAT.md section 11 "Merging"), on by default. The launch argument
/// `-NibTextMergeOff YES` turns it off and brings back the older behaviour, as an escape hatch while
/// two devices on real iCloud are untested: an open document does not follow the other device's writes, a save that
/// finds the file changed by another writer writes ours to `document.json` and keeps theirs beside it
/// (`document.conflict-<8hex>.json`), and an iCloud conflict version of `document.json` becomes a second document.
public enum TextMergeSwitch {
    public static var isOn: Bool { !UserDefaults.standard.bool(forKey: "NibTextMergeOff") }
}

/// A text document package (FORMAT.md section 11): `text/document.json` written whole, with the
/// previous version kept and a hash check against concurrent writers. When another writer changed the file, its
/// blocks are merged with ours (FORMAT.md section 11 "Merging").
public actor TextDocumentPackage {
    public private(set) var url: URL
    public private(set) var manifest: Manifest
    public private(set) var document: TextDocument
    /// Why the document cannot be written (newer format, damaged file read from the backup copy).
    public private(set) var readOnlyReason: ReadOnlyReason?
    /// Versions saved beside `document.json` (`text/document.conflict-*.json`): ours next to a file this package cannot
    /// write over, or, with merging off, the other writer's.
    public private(set) var conflictCopies: [String] = []
    private let io: PackageIO
    private let root: StorageRoot?
    private var manifestBaseline: KindFiles.Baseline
    private var documentBaseline: KindFiles.Baseline
    /// The last `document.json` this package read or wrote, decoded: the base of a three-way merge with a newer file.
    /// Nil when there was none (a new or unreadable file): every block either side has is then kept.
    private var diskBase: TextDocument?
    /// Block runs (`TextBlockSync.rev`) this session started: a changed block in one of them only bumps `seq`.
    private var minted = Set<String>()
    /// The editor's document as the last save or remote read stamped it (`adoptEditorCopies`).
    private var lastStamped: TextDocument?
    /// This session's write run (`writes`): one entry per session, its seq counting the session's writes.
    private var writeRun: String?
    /// The highest seq of `writeRun` this session has put in a write list.
    private var writeSeq = 0
    /// Closed (`closeWatching`): the presenter is never registered again.
    private var watchingClosed = false
    /// The disk state the last conflict file was written for, and its path: later saves against the same unreadable
    /// file rewrite that one file instead of adding one per save.
    private var lastConflict: (disk: KindFiles.Baseline, path: String)?
    private var snapshotTaken = false
    /// The version history's index (TextVersions.swift), read once, then kept by this package's own writes.
    private var versionIndex: [TextVersionInfo]?
    /// The capture started by the last save (version work runs one at a time, after the save it follows).
    private var versionWork: Task<Void, Never>?

    /// Waits for version work started by earlier saves (tests, and before reading the history).
    public func versionsSettled() async { await versionWork?.value }
    private var presenter: NotebookPresenter?
    private var presenterRegistered = false
    private var remotePending: TextRemoteNote?
    private var remoteFirst: ContinuousClock.Instant?
    private var remoteTask: Task<Void, Never>?
    /// Settled presenter messages (after `watchRemoteChanges`). The editor reads the file with `takeRemote`.
    public nonisolated let remoteChanges: AsyncStream<TextRemoteNote>
    private let remoteContinuation: AsyncStream<TextRemoteNote>.Continuation
    /// How long presenter messages must be quiet before they are acted on, and the longest a busy stream waits
    /// (as `NotebookPackage.remoteChangeDelay`).
    public static let remoteDelay: Duration = .milliseconds(500)
    public static let remoteMaxDelay: Duration = .seconds(3)

    public var isReadOnly: Bool { readOnlyReason != nil }
    public var previewPageID: PageID? { manifest.pages.first?.id }

    private init(url: URL, manifest: Manifest, document: TextDocument, manifestBaseline: KindFiles.Baseline,
                 documentBaseline: KindFiles.Baseline, readOnly: ReadOnlyReason?, io: PackageIO, root: StorageRoot?) {
        self.url = url
        self.manifest = manifest
        // Stamps that no longer fit their block (an older build edited the text) are dropped: `document` is what the
        // next save stamps against.
        self.document = TextStamps.clearInvalid(document)
        self.manifestBaseline = manifestBaseline
        self.documentBaseline = documentBaseline
        self.readOnlyReason = readOnly
        self.io = io
        self.root = root
        self.diskBase = documentBaseline == .absent ? nil : document
        (remoteChanges, remoteContinuation) = AsyncStream.makeStream(of: TextRemoteNote.self, bufferingPolicy: .bufferingNewest(1))
    }

    deinit {
        if presenterRegistered { presenter?.unregister() }
        remoteContinuation.finish()
    }

    /// A new text document: an empty title block and an empty paragraph (`Untitled Text Doc` until
    /// the first line is typed).
    public static func create(in folder: URL, title: String = "Untitled Text Doc", document: TextDocument = .empty(),
                              assets: [String: Data] = [:], root: StorageRoot? = nil, gather: GatherState = .gathered,
                              knownNames: Set<String> = [], createdBy: CreatedBy? = nil,
                              io: PackageIO = PackageIO(label: "nib.textdoc")) async throws -> TextDocumentPackage {
        // Written by this build: 1.0.0 opens it read-only (`TextDocument.stampedForWrite`).
        let document = document.stampedForWrite
        let data = try NibJSON.encode(document)
        let manifest = KindFiles.newManifest(kind: .textDocument, title: title, createdBy: createdBy,
                                             pages: [Page(size: .letter, paper: .blank)])
        var files = assets.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        files.append((TextDocument.path, data))
        let (target, hash) = try await KindFiles.createPackage(in: folder, manifest: manifest, files: files,
                                                               gather: gather, knownNames: knownNames, io: io)
        let pkg = TextDocumentPackage(url: target, manifest: manifest, document: document, manifestBaseline: .hash(hash),
                                      documentBaseline: .hash(sha256Hex(data)), readOnly: nil, io: io, root: root)
        await pkg.markCreated()
        return pkg
    }

    private func markCreated() { snapshotTaken = true }

    /// Opens a text document. A `document.json` that does not decode falls back to
    /// `document.prev.json`, read-only; a missing one is a new empty document.
    public static func open(_ url: URL, root: StorageRoot? = nil,
                            io: PackageIO = PackageIO(label: "nib.textdoc")) async throws -> TextDocumentPackage {
        // A locked package opens only after it is unlocked (its key in the ring): FORMAT.md section 8.
        try PackageFiles.checkReadable(url)
        struct Raw: Sendable {
            var manifest: Data?
            var previousManifest: Data?
            var document: Data?
            var documentIsPlaceholder: Bool
            var previous: Data?
        }
        let raw = try await io.read(url, timeout: .seconds(60)) { u -> Raw in
            try KindFiles.checkOpening(u)
            let docURL = u.appending(path: TextDocument.path)
            let ph = docURL.deletingLastPathComponent().appending(path: Placeholder.name(for: docURL.lastPathComponent))
            return Raw(manifest: try? PackageFiles.read(u.appending(path: NibFormat.manifestFileName)),
                       previousManifest: try? PackageFiles.read(u.appending(path: NibFormat.previousManifestFileName)),
                       document: try? PackageFiles.read(docURL),
                       documentIsPlaceholder: FileManager.default.fileExists(atPath: ph.path),
                       previous: try? PackageFiles.read(u.appending(path: TextDocument.previousPath)))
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
        if manifest.kind != .textDocument { readOnly = readOnly ?? .unknownFormat(manifest.kind.rawValue) }

        var document = TextDocument.empty()
        var baseline: KindFiles.Baseline = .absent
        if raw.documentIsPlaceholder {
            throw StoreError.notDownloaded(TextDocument.path)
        } else if let d = raw.document {
            baseline = .hash(sha256Hex(d))
            if let doc = try? NibJSON.decode(TextDocument.self, from: d) {
                document = doc
                if case .readOnly(let why) = doc.access() { readOnly = readOnly ?? why }
            } else if let p = raw.previous, let doc = try? NibJSON.decode(TextDocument.self, from: p) {
                // Read-only: never saved, so never merged.
                document = doc
                readOnly = readOnly ?? .recoveredManifest
            } else {
                throw StoreError.manifestUnreadable(TextDocument.path)
            }
        }
        return TextDocumentPackage(url: url, manifest: manifest, document: document, manifestBaseline: manifestBaseline,
                                   documentBaseline: baseline, readOnly: readOnly, io: io, root: root)
    }

    /// Saves the document if it changed: previous copy, then `document.json`, then the manifest when the title
    /// changed. Returns true if it wrote.
    @discardableResult
    public func save(_ next: TextDocument) async throws -> Bool {
        try await saveMerging(next).wrote
    }

    /// Saves `next` with fresh block stamps. When another writer changed `document.json` since this package last read
    /// or wrote it, the two are merged block by block against that last version (`TextMerge`) and the merge is written
    /// instead: the outcome's `merged` is then what the editor must show. A disk file that does not decode, is from a
    /// newer Nib or is not downloaded is never written over: ours goes beside it as `document.conflict-<8hex>.json`.
    public func saveMerging(_ next: TextDocument) async throws -> TextSaveOutcome {
        if let readOnlyReason { throw StoreError.readOnly(readOnlyReason) }
        await acquire()
        defer { release() }
        var stamped = Self.withVersions(of: document, TextStamps.stamp(next, previous: document, minted: &minted))
        lastStamped = stamped
        // The write lineage is the package's, not the editor's: unchanged content compares equal to the last write.
        stamped.writes = document.writes
        guard KindFiles.Baseline.hash(sha256Hex(try NibJSON.encode(stamped))) != documentBaseline,
              !Self.keepsOlderFile(diskBase, unchangedBy: stamped) else {
            document = stamped
            // A title write that failed earlier is tried again.
            if !stamped.title.isEmpty, stamped.title != manifest.title { try? await setTitle(stamped.title) }
            return TextSaveOutcome(wrote: false, merged: nil)
        }
        // A changed document: this write gets an id of its own (`writes`, newest first), and this build's format
        // versions, so 1.0.0 opens it read-only. A merge with another writer's file keeps the larger versions.
        stamped.writes = nextWrites(document.writes)
        stamped = stamped.stampedForWrite
        let data = try NibJSON.encode(stamped)
        let ours = KindFiles.Baseline.hash(sha256Hex(data))
        if !snapshotTaken, let root {
            snapshotTaken = true
            _ = try? await SnapshotStore(root: root).take(url, notebookID: manifest.id, reason: .sessionStart)
        }
        struct Written: Sendable {
            var document: TextDocument
            var baseline: KindFiles.Baseline
            var merged: TextMerge.Result?
            var copy: String?
            var disk: KindFiles.Baseline = .absent
            var theirsKeptAt: String?
        }
        let baseline = documentBaseline, io = self.io, base = diskBase, reuse = lastConflict, toWrite = stamped
        let mergeOn = TextMergeSwitch.isOn
        let result = try await io.write(url, options: .forMerging, presenter: presenter) { u -> Written in
            try KindFiles.checkPackage(u)
            let file = u.appending(path: TextDocument.path)
            let disk = KindFiles.state(of: file)
            if KindFiles.unchanged(disk, baseline: baseline, ours: ours) || disk == .absent && baseline == .absent {
                if disk != ours {
                    if let old = try? PackageFiles.read(file), !old.isEmpty {
                        try KindFiles.write(old, TextDocument.previousPath, in: u, io: io)
                    }
                    try KindFiles.write(data, TextDocument.path, in: u, io: io)
                }
                return Written(document: toWrite, baseline: ours, merged: nil, copy: nil)
            }
            // Merging off (`TextMergeSwitch`): ours goes to `document.json`, the other writer's version beside it, so both
            // are kept and the editor matches the file.
            if !mergeOn, case .hash = disk, let theirsData = try? PackageFiles.read(file),
               let theirs = try? NibJSON.decode(TextDocument.self, from: theirsData), theirs.access() == .readWrite {
                let beside = KindFiles.conflictPath(for: TextDocument.path, in: u)
                try KindFiles.write(theirsData, beside, in: u, io: io)
                try KindFiles.write(data, TextDocument.path, in: u, io: io)
                return Written(document: toWrite, baseline: ours, merged: nil, copy: nil, theirsKeptAt: beside)
            }
            // Another writer changed the file: merge its blocks with ours.
            if mergeOn, case .hash = disk, let theirsData = try? PackageFiles.read(file),
               let theirs = try? NibJSON.decode(TextDocument.self, from: theirsData), theirs.access() == .readWrite {
                let merged = TextMerge.merge(base: Self.usableBase(base, for: theirs), ours: toWrite, theirs: theirs)
                let mergedData = try NibJSON.encode(merged.document)
                try KindFiles.write(theirsData, TextDocument.previousPath, in: u, io: io)
                try KindFiles.write(mergedData, TextDocument.path, in: u, io: io)
                return Written(document: merged.document, baseline: .hash(sha256Hex(mergedData)), merged: merged, copy: nil)
            }
            // Unreadable, from a newer Nib or not downloaded: never written over, also by later saves (the baseline stays
            // the last one this package saw). Ours goes beside it, one file per state of the disk copy.
            let copy = reuse.flatMap { $0.disk == disk ? $0.path : nil }
                ?? KindFiles.conflictPath(for: TextDocument.path, in: u)
            try KindFiles.write(data, copy, in: u, io: io)
            return Written(document: toWrite, baseline: baseline, merged: nil, copy: copy, disk: disk)
        }
        documentBaseline = result.baseline
        if let kept = result.theirsKeptAt, !conflictCopies.contains(kept) { conflictCopies.append(kept) }
        if let copy = result.copy {
            if !conflictCopies.contains(copy) { conflictCopies.append(copy) }
            lastConflict = (result.disk, copy)
        } else {
            diskBase = result.document
            lastConflict = nil
        }
        let opened = document
        document = result.merged == nil ? result.document : TextStamps.clearInvalid(result.document)
        // Version history: only for a write that took (not a conflict copy), after the save (the save never waits for
        // it), one capture at a time. A failure here never fails the save.
        if result.copy == nil, case .hash(let digest) = result.baseline {
            let saved = document, previous = versionWork
            versionWork = Task { [weak self] in
                await previous?.value
                await self?.captureVersion(after: saved, opened: opened, digest: digest)
            }
        }
        // The document is written: a failed title write must not fail the save (the editor would not show a merge
        // already on disk). It is tried again on the next save.
        let title = result.document.title
        if !title.isEmpty, title != manifest.title { try? await setTitle(title) }
        let merged = result.merged.flatMap { $0.document == stamped ? nil : $0 }
        return TextSaveOutcome(wrote: true, merged: merged, theirsKeptAt: result.theirsKeptAt)
    }

    /// `writes` with this session's run moved to the front at its next seq (a new run on the session's first write).
    /// The seq is one past the highest this session wrote or finds in the list, so it never repeats: the list can hold
    /// the run at a lower seq (a stale file taken in) or not at all (cut at the cap).
    private func nextWrites(_ writes: [String]) -> [String] {
        var list = writes
        if writeRun == nil { writeRun = TextStamps.randomRev() + TextStamps.randomRev() }
        let run = writeRun!
        var seq = writeSeq + 1
        if let i = list.firstIndex(where: { TextMerge.writeEntry($0)?.run == run }) {
            seq = max(seq, (TextMerge.writeEntry(list[i])?.seq ?? 0) + 1)
            list.remove(at: i)
        }
        writeSeq = seq
        list.insert("\(run).\(seq)", at: 0)
        return Array(list.prefix(TextDocument.writesLimit))
    }

    /// Reads `document.json` and, when another writer changed it since this package last read or wrote it, merges it
    /// with `ours` (the editor's document, saved or not) against that last version. Returns the merge, which the editor
    /// shows and saves when it differs from the file; nil when the file is unchanged, unreadable or from a newer Nib.
    /// Writes nothing.
    public func takeRemote(ours: TextDocument) async throws -> TextRemoteMerge? {
        guard readOnlyReason == nil else { return nil }
        await acquire()
        defer { release() }
        let raw = try await io.read(url, presenter: presenter, timeout: .seconds(60)) { u -> (KindFiles.Baseline, Data?) in
            try KindFiles.checkPackage(u)
            let file = u.appending(path: TextDocument.path)
            let state = KindFiles.state(of: file)
            guard case .hash = state else { return (state, nil) }
            return (state, try? PackageFiles.read(file))
        }
        guard case .hash(let h) = raw.0, raw.0 != documentBaseline, let data = raw.1, sha256Hex(data) == h,
              let theirs = try? NibJSON.decode(TextDocument.self, from: data), theirs.access() == .readWrite else { return nil }
        var stamped = Self.withVersions(of: document, TextStamps.stamp(ours, previous: document, minted: &minted))
        lastStamped = stamped
        stamped.writes = document.writes
        var merged = TextMerge.merge(base: Self.usableBase(diskBase, for: theirs), ours: stamped, theirs: theirs)
        // Nothing of ours the file lacks: the file is the result, its writes included (no save, no rewrite ping-pong).
        var withTheirWrites = merged.document
        withTheirWrites.writes = theirs.writes
        // A file an older build may still edit takes no save for stamps alone (`keepsOlderFile`): a 1.0.0 edit read
        // into an editor with no changes of its own leaves the file as 1.0.0 wrote it.
        let needsSave = withTheirWrites != theirs && !Self.keepsOlderFile(theirs, unchangedBy: withTheirWrites)
        if !needsSave { merged.document = theirs }
        diskBase = theirs
        documentBaseline = raw.0
        document = TextStamps.clearInvalid(merged.document)
        lastConflict = nil
        return TextRemoteMerge(result: merged, needsSave: needsSave)
    }

    /// `doc` with the format versions of `package` (the document as last read, written or merged): the versions are the
    /// package's, not the editor's, whose copy can hold a new document's or an earlier save's. A save that changes
    /// nothing then compares equal, and only a write of changed content raises them (`TextDocument.stampedForWrite`).
    static func withVersions(of package: TextDocument, _ doc: TextDocument) -> TextDocument {
        var d = doc
        d.formatVersion = package.formatVersion
        d.minReaderFormatVersion = package.minReaderFormatVersion
        return d
    }

    /// Whether `next` holds what the file this package last read or wrote holds, when that file is one an older build
    /// may still edit (`minReaderFormatVersion` below `TextDocument.writtenMinReader`): compared without block sync
    /// stamps and write ids, which this build adds to every block it saves. Such a save is not written, so a document
    /// 1.0.0 wrote stays editable there after 1.1.0 opened it, or edited it and undid the edit. A file already at this
    /// build's version is compared byte for byte as before (stamp-only changes matter to the block merge there).
    static func keepsOlderFile(_ disk: TextDocument?, unchangedBy next: TextDocument) -> Bool {
        guard let disk, disk.minReaderFormatVersion < TextDocument.writtenMinReader else { return false }
        return withVersions(of: disk, next).versionContent == disk.versionContent
    }

    /// The last version this package read or wrote, when `theirs` was made from it; nil otherwise (iCloud put a version
    /// made from an older file in place: merging against our last write would read our latest edits as removed).
    static func usableBase(_ base: TextDocument?, for theirs: TextDocument) -> TextDocument? {
        guard let base, TextMerge.descends(theirs, from: base) else { return nil }
        return base
    }

    /// "Keep This Version" or "Keep Both" on conflict copies: the kept block's stamp takes in the copies' (`ids`, and
    /// `stamps` for copies the editor shows that this package has not saved yet), so a later merge with a stale version
    /// of either, or of an earlier step of a copy, does not bring a copy back. Takes effect with the next save. Waits
    /// for a save or remote read in progress (it sets `document` when it ends, which would drop this change).
    public func absorbConflict(into id: String, copies ids: [String], stamps: [TextBlockSync] = []) async {
        await acquire()
        defer { release() }
        guard let i = document.blocks.firstIndex(where: { $0.id == id }),
              let kept = TextMerge.valid(document.blocks[i]) else { return }
        // A step forward that includes the block's version and the copies' with their pasts: the other device takes it
        // as newer, and a stale version of a copy no longer comes back.
        var copies = stamps
        for cid in ids {
            guard let c = document.blocks.first(where: { $0.id == cid }), let s = TextMerge.valid(c) else { continue }
            copies.append(s)
        }
        let steps = ["\(kept.rev).\(kept.seq)"] + copies.map { "\($0.rev).\($0.seq)" } + kept.past + copies.flatMap(\.past)
        var seen = Set<String>()
        let rev = TextStamps.randomRev()
        minted.insert(rev)
        document.blocks[i].sync = TextBlockSync(rev: rev, seq: 1,
                                                past: Array(steps.filter { seen.insert($0).inserted }.prefix(TextBlockSync.pastLimit)),
                                                hash: kept.hash)
    }

    /// Conflict copies the editor made when it merged typing onto the last save's or remote read's merge (the editor
    /// changed while the step ran: `TextMerge.merge(base:ours:theirs:)` with the document it gave the step as the base,
    /// its document now as ours and the step's merge as theirs; the copies are that merge's `conflicts`). The package's
    /// document takes each copy in with its stamp, and each copy's block goes back to the version the editor gave the
    /// step, the one the typing was made on. The next save then stamps the block over that version, not over the other
    /// device's (which it does not include), and keeps the copy's stamp: the copy drops as one this package made does,
    /// when a newer version of it arrives or Keep This Version takes it in. Without this the block claimed the other
    /// device's version as its past and the copy got a new run, so it never dropped. Call it
    /// after that step and before the next one.
    public func adoptEditorCopies(_ copies: [TextBlock]) async {
        await acquire()
        defer { release() }
        for copy in copies {
            guard let of = copy.conflict?.of, TextMerge.valid(copy) != nil,
                  let i = document.blocks.firstIndex(where: { $0.id == of }) else { continue }
            if let given = lastStamped?.blocks.first(where: { $0.id == of }), TextMerge.valid(given) != nil {
                document.blocks[i] = given
            } else {
                // No version to stamp over: a new run that claims nothing.
                document.blocks[i].sync = nil
            }
            if let c = document.blocks.firstIndex(where: { $0.id == copy.id }) {
                document.blocks[c] = copy
            } else {
                document.blocks.insert(copy, at: i + 1)
            }
        }
    }

    // MARK: One save, remote read or absorb at a time

    /// Saves and remote reads change `document`, `diskBase` and the baseline across a suspension: a second one started
    /// meanwhile would stamp and merge against stale values (and read its own first write as another device's).
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    private func acquire() async {
        guard busy else { busy = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }

    /// For tests: whether a save, remote read or absorb holds the gate, and how many wait for it.
    var gateState: (busy: Bool, waiting: Int) { (busy, waiters.count) }

    // MARK: Presenter

    /// Registers the presenter and starts publishing `remoteChanges`. Call while the document is open and the app is
    /// in the foreground; `stopWatching` on close and in the background.
    public func watchRemoteChanges() {
        guard !watchingClosed else { return }
        if presenter == nil {
            presenter = NotebookPresenter(url: url, onEvent: { [weak self] event in
                guard let self else { return }
                Task { await self.presenterEvent(event) }
            })
        }
        guard !presenterRegistered, let presenter else { return }
        presenter.register()
        presenterRegistered = true
    }

    /// The document closed: the presenter goes and is never registered again.
    public func closeWatching() {
        watchingClosed = true
        stopWatching()
    }

    public func stopWatching() {
        guard presenterRegistered else { return }
        presenter?.unregister()
        presenterRegistered = false
        remoteTask?.cancel()
        remoteTask = nil
        remotePending = nil
        remoteFirst = nil
    }

    private func presenterEvent(_ event: NotebookPresenter.Event) {
        switch event {
        case .moved(let newURL): url = newURL
        case .remoteChange(let file):
            // Thumbnails and assets are written once or are caches; everything else may be the document.
            let path = RemoteChangePlan.relativePath(of: file, inPackage: url) ?? ""
            guard !path.hasPrefix(NibFormat.thumbsFolder + "/"), !path.hasPrefix(NibFormat.assetsFolder + "/") else { return }
            note(versions: false)
        case .packageChanged: note(versions: false)
        case .versionsChanged: note(versions: true)
        case .deleted, .saveRequested, .evictionRefused: break
        }
    }

    private func note(versions: Bool) {
        guard presenterRegistered else { return }
        var pending = remotePending ?? TextRemoteNote(versions: false)
        pending.versions = pending.versions || versions
        remotePending = pending
        let now = ContinuousClock.now
        let first = remoteFirst ?? now
        remoteFirst = first
        let deadline = min(now + Self.remoteDelay, first + Self.remoteMaxDelay)
        remoteTask?.cancel()
        remoteTask = Task { [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard !Task.isCancelled else { return }
            await self?.publishRemote()
        }
    }

    private func publishRemote() {
        remoteTask = nil
        remoteFirst = nil
        guard let pending = remotePending else { return }
        remotePending = nil
        remoteContinuation.yield(pending)
    }

    /// The document title in the manifest (the library and the tab show it).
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

    /// Copies an image into `assets/` (content-addressed, never modified). Returns its path.
    public func addAsset(_ data: Data, ext: String) async throws -> String {
        if let readOnlyReason { throw StoreError.readOnly(readOnlyReason) }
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

    public func writeThumbnail(_ png: Data) async throws {
        guard let id = previewPageID else { return }
        let io = self.io
        try await io.write(url, options: .forMerging) { u in
            try KindFiles.checkPackage(u)
            try KindFiles.write(png, Page.thumbnailPath(for: id), in: u, io: io)
        }
    }

    public func didMove(to newURL: URL) { url = newURL }

    // MARK: Version history (TextVersions.swift)

    /// The versions, newest first. Read once per open (a listing with a read failure other than a damaged file is not
    /// kept, so the next call reads again), then kept up to date by this package's own writes.
    public func versions() async throws -> [TextVersionInfo] {
        if let versionIndex { return versionIndex }
        let io = self.io
        let (found, complete) = try await io.read(url, timeout: .seconds(60)) { u -> ([TextVersionInfo], Bool) in
            Self.readVersions(in: u, skipping: [])
        }
        let sorted = Self.newestFirst(found)
        if complete { versionIndex = sorted }
        return sorted
    }

    static func newestFirst(_ list: [TextVersionInfo]) -> [TextVersionInfo] {
        list.sorted { $0.created != $1.created ? $0.created > $1.created : $0.id > $1.id }
    }

    /// The version files in `versions/` (not those in `skipping`), and whether every file could be read. A file whose
    /// name is not `<its id>.json` (an iCloud conflict copy) is left out; one that does not decode is skipped.
    static func readVersions(in pkg: URL, skipping: Set<String>) -> ([TextVersionInfo], Bool) {
        let dir = pkg.appending(path: TextVersion.folder)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        var complete = true
        var out: [TextVersionInfo] = []
        // An iCloud placeholder (`.<id>.json.icloud`) is a version not downloaded yet: the listing is not complete.
        if names.contains(where: { $0.hasSuffix(".json.icloud") }) { complete = false }
        for name in names where name.hasSuffix(".json") {
            let id = String(name.dropLast(5))
            guard !skipping.contains(id) else { continue }
            guard let data = try? PackageFiles.read(dir.appending(path: name)) else { complete = false; continue }
            guard let v = try? NibJSON.decode(TextVersion.self, from: data), v.id == id else { continue }
            out.append(v.info(size: data.count))
        }
        return (out, complete)
    }

    /// One version's file.
    public func version(_ id: String) async throws -> TextVersion {
        let io = self.io
        return try await io.read(url, timeout: .seconds(60)) { u in
            try NibJSON.decode(TextVersion.self, from: PackageFiles.read(u.appending(path: TextVersion.path(id))))
        }
    }

    /// Keeps `doc` (the saved document when nil) as a version, then removes what the caps leave no room for. Versions
    /// other devices added since the folder was read are counted too.
    @discardableResult
    public func keepVersion(_ doc: TextDocument? = nil, name: String? = nil, reason: TextVersion.Reason,
                            now: Date = .nibNow()) async throws -> TextVersionInfo {
        if let readOnlyReason { throw StoreError.readOnly(readOnlyReason) }
        let document = doc ?? self.document
        let known = try await versions()
        // Later than the newest (two in one second still sort), unless the newest is from a clock far ahead.
        let newest = known.first?.created ?? .distantPast
        let created = newest > now.addingTimeInterval(86_400) ? now : max(now, newest.addingTimeInterval(1))
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let version = TextVersion(created: created, name: trimmed?.isEmpty == false ? trimmed : nil, reason: reason, document: document)
        let data = try NibJSON.encode(version)
        let info = version.info(size: data.count)
        let io = self.io, rel = TextVersion.path(version.id)
        let knownIDs = Set(known.map(\.id))
        let versionID = version.id
        // Through the presenter: our own version files are not news to this package's remote watch.
        let (others, gone, complete) = try await io.write(url, options: .forMerging, presenter: presenter) { u -> ([TextVersionInfo], Set<String>, Bool) in
            try KindFiles.checkPackage(u)
            let names = Set((try? FileManager.default.contentsOfDirectory(atPath: u.appending(path: TextVersion.folder).path)) ?? [])
            // What is in the folder now: known files another device or an overlapping capture removed do not count.
            let present = known.filter { names.contains("\($0.id).json") }
            let (others, complete) = Self.readVersions(in: u, skipping: knownIDs)
            try KindFiles.write(data, rel, in: u, io: io)
            let excess = TextVersionPolicy.excess(present + others + [info]).filter { $0 != versionID }
            for id in excess { try? FileManager.default.removeItem(at: u.appending(path: TextVersion.path(id))) }
            return (others, Set(excess).union(known.filter { !names.contains("\($0.id).json") }.map(\.id)), complete)
        }
        // Into the index as it is now (another capture may have changed it while this one waited). A listing with
        // unreadable files is not kept, so the next call reads the folder again.
        var index = versionIndex ?? known
        for v in others + [info] where !index.contains(where: { $0.id == v.id }) { index.append(v) }
        let updated = Self.newestFirst(index.filter { !gone.contains($0.id) })
        versionIndex = versionIndex != nil || complete ? updated : nil
        return info
    }

    /// After a save: an automatic version when the policy asks for one. The first time a document with text gets a
    /// version, the document as it was opened is kept first.
    private func captureVersion(after saved: TextDocument, opened: TextDocument, digest _: String) async {
        // Compared by content (no stamps or write ids), as versions store it.
        guard let digest = TextVersion.digest(saved), let index = try? await versions() else { return }
        if index.isEmpty, !opened.plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           TextVersion.digest(opened) != digest {
            _ = try? await keepVersion(opened, reason: .auto)
        }
        // A version from a clock far ahead would stop the time trigger for good: it does not count as the newest.
        let now = Date.nibNow()
        let newest = (try? await versions())?.first { $0.created <= now.addingTimeInterval(86_400) }
        if TextVersionPolicy.shouldCapture(newest: newest, digest: digest, plainLength: (saved.plainText as NSString).length,
                                           now: now) {
            _ = try? await keepVersion(saved, reason: .auto)
        }
    }
}
