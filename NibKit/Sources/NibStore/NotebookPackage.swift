import Foundation
import NibFormat

/// What the editor may do with a page right now.
public enum PageState: Sendable, Equatable {
    /// Not read in this session. Never written until it is.
    case notLoaded
    /// No ink file and `inked == false`: a blank, writable page.
    case blank
    /// Read in this session; writable.
    case loaded
    /// `inked == true` but the file is missing or a placeholder. Read-only.
    case downloading
    /// The file could not be decoded (reported by the editor) or is empty. Read-only; a copy is in Quarantine.
    case unreadable
    /// The page ink file needs a newer Nib (its `minReaderVersion`, or the manifest's `inkContentVersion`, is above
    /// `NibFormat.maxPageInkVersion`). Read-only, never written.
    case newerInk
    /// Someone else changed the page; our version went to a conflict page. Reload from disk.
    case needsReload

    public var isWritable: Bool { self == .blank || self == .loaded || self == .needsReload }
}

/// What the editor may do with a page's objects file (`objects/<pageID>.json`) right now.
/// Tracked apart from the ink: either file can be damaged or downloading on its own.
public enum ObjectsState: Sendable, Equatable {
    /// Not read in this session. Never written until it is.
    case notLoaded
    /// No objects file: the page has only its ink. Writable.
    case absent
    /// Read in this session; writable.
    case loaded
    /// The manifest points at a file that is missing or a placeholder. Read-only.
    case downloading
    /// The file is empty or not valid JSON. Read-only; a copy is in Quarantine.
    case unreadable
    /// Written by a newer Nib (`minReaderFormatVersion` above ours, or another format). Shown, never written.
    case newerFormat
    /// Someone else changed the file; our version went to a conflict page. Reload from disk.
    case needsReload

    public var isWritable: Bool { self == .absent || self == .loaded || self == .needsReload }
}

public enum LoadedPage: Sendable, Equatable {
    case blank
    case ink(Data)
}

/// A page's ink with the validator's decode of those bytes. See `loadPageDecoded`.
public struct DecodedPage: Sendable {
    public let page: LoadedPage
    /// The `InkValidator`'s payload for exactly the bytes in `page`, or nil (blank page, staged bytes,
    /// no validator, or a validator without a payload).
    public let decoded: (any Sendable)?
}

/// A page's ink and objects from one coordinated read. See `loadPageContent`.
public struct LoadedPageContent: Sendable {
    /// What `loadPageDecoded` would have returned or thrown.
    public let ink: Result<DecodedPage, any Error>
    /// What `loadObjects` would have returned or thrown.
    public let objects: Result<PageObjects, any Error>
    /// `objectsState(id)` right after the read.
    public let objectsState: ObjectsState
}

/// Sent to the editor.
public enum PageUpdate: Sendable, Equatable {
    /// Our version of `original` was saved as page `copy` because the disk copy changed under us.
    case conflictCopy(original: PageID, copy: PageID)
    /// Pages brought back from ink files the manifest did not list.
    case recovered([PageID])
}

public struct ConflictCopy: Sendable, Equatable {
    public let original: PageID
    public let copy: PageID
    public let path: String
}

/// One flush that wrote something, timed for the app's field log (`NotebookPackage.flushTimingObserver`). Measured
/// around the steps; it never changes what is saved or when.
public struct FlushTiming: Sendable, Equatable {
    /// The session-start safety copy (first flush only), the deferred ink encodes, the coordinated write.
    public var snapshotMs = 0.0
    public var encodeMs = 0.0
    public var writeMs = 0.0
    public var totalMs = 0.0
    /// Ink and objects bytes written, pages written, pages removed.
    public var bytes = 0
    public var pages = 0
    public var removed = 0
    public var deferredEncodes = 0
    public var manifest = false
    /// Autosave (medium priority encodes) rather than a caller's flush (close, background, presenter).
    public var autosave = false
    /// Page ink (`.nibink`) files written by this flush, the ms spent writing them (inside `writeMs`, each an atomic
    /// temp file and rename), and the ink bytes staged for it.
    public var inkFiles = 0
    public var inkWriteMs = 0.0
    public var inkBytes = 0
}

public struct FlushReport: Sendable, Equatable {
    public var writtenPages: [PageID] = []
    public var conflicts: [ConflictCopy] = []
    public var removedPages: [PageID] = []
    public var manifestWritten = false
    /// The manifest on disk had changed; ours was merged into it.
    public var mergedRemoteManifest = false

    public static let empty = FlushReport()
    public var didWrite: Bool { !writtenPages.isEmpty || !conflicts.isEmpty || !removedPages.isEmpty || manifestWritten }
}

/// Autosave timing: flush `debounce` after the last stage, and no later than `maxDelay` after the first unsaved one.
/// After a failed save (autosave or any `flush()`), retry after `retryDelays[n]` for the n-th failure in a
/// row (the last delay repeats) for as long as unsaved changes exist.
public struct AutosavePolicy: Sendable, Equatable {
    public var debounce: Duration
    public var maxDelay: Duration
    public var retryDelays: [Duration]
    public init(debounce: Duration = .milliseconds(1500), maxDelay: Duration = .seconds(5),
                retryDelays: [Duration] = [.seconds(2), .seconds(5), .seconds(15), .seconds(30), .seconds(60)]) {
        self.debounce = debounce
        self.maxDelay = maxDelay
        self.retryDelays = retryDelays.isEmpty ? [.seconds(60)] : retryDelays
    }
    public static let standard = AutosavePolicy()
}

/// One open notebook. Holds state only (manifest, baseline hashes, dirty pages and generations);
/// all file access goes through `PackageIO` on its serial queue.
///
/// Guards (storage decision, section 1): load before write; compare-and-swap before overwriting a page;
/// ink first, manifest last; orphan ink comes back as pages on open; nothing silently dropped.
public actor NotebookPackage {
    public private(set) var url: URL
    public private(set) var manifest: Manifest
    public private(set) var readOnlyReason: ReadOnlyReason?
    /// The last autosave failure, for the UI to surface. Cleared by a successful flush.
    public private(set) var lastSaveError: StoreError?
    public nonisolated let updates: AsyncStream<PageUpdate>
    /// Save status for a persistent badge. Buffers the newest value; finishes after close.
    public nonisolated let statusUpdates: AsyncStream<SaveStatus>
    public private(set) var saveStatus: SaveStatus

    private let updatesContinuation: AsyncStream<PageUpdate>.Continuation
    private let statusContinuation: AsyncStream<SaveStatus>.Continuation
    /// Remote changes (plan C1): files changed somewhere else that the editor should read again. Silent until
    /// `watchRemoteChanges()`; finishes after close.
    public nonisolated let remoteChanges: AsyncStream<RemoteChangeBatch>
    private let remoteContinuation: AsyncStream<RemoteChangeBatch>.Continuation
    /// Failed saves in a row, for the retry backoff.
    private var failedAttempts = 0
    private var retryScheduled = false
    let io: PackageIO
    private let root: StorageRoot?
    private let snapshots: SnapshotStore?
    private let autosave: AutosavePolicy?
    private let inkValidator: InkValidator?
    /// Why pages were marked unreadable on load (header or decode check).
    private var damage: [PageID: InkDamage] = [:]

    enum Baseline: Sendable, Equatable {
        case absent
        case hash(String)
        /// A placeholder or unreadable state: never equal to anything we saw.
        case unknown
    }

    /// The bytes of a staged ink file. `deferred` holds a producer that captured a value
    /// snapshot of the page at stage time; it runs once, when a flush, `loadPage`, `salvage`,
    /// `discardAndClose` or `deinit` first needs the bytes, and its result replaces it as `data`.
    enum InkPayload: Sendable {
        case data(Data)
        case deferred(@Sendable () -> Data)

        /// The bytes, running the producer if needed. Does not cache; see `stagedInk(_:)` for that.
        func produce() -> Data {
            switch self {
            case .data(let d): d
            case .deferred(let encode): encode()
            }
        }
    }

    struct Staged: Sendable {
        var payload: InkPayload
        var contentVersion: Int
        var generation: UInt64
        /// The page's previous staged payload, kept while `payload` is still deferred, so a producer that
        /// returns no bytes cannot drop an older good generation that never reached disk (one level deep).
        var fallback: Fallback?

        struct Fallback: Sendable {
            var payload: InkPayload
            var contentVersion: Int
        }

        /// The bytes to keep when nothing may be written into the package (`deinit`): the newest generation,
        /// else the fallback, else nil.
        func bytesForSalvage() -> Data? {
            let newest = payload.produce()
            if !newest.isEmpty { return newest }
            if let older = fallback?.payload.produce(), !older.isEmpty { return older }
            return nil
        }
    }

    /// One deferred stage handed to the flush's encode task.
    struct DeferredEncode: Sendable {
        var id: PageID
        var generation: UInt64
        var encode: @Sendable () -> Data
    }

    struct StagedObjects: Sendable {
        var objects: PageObjects
        var data: Data
        var generation: UInt64
    }

    private var baselines: [String: Baseline] = [:]
    private var manifestBaseline: Baseline
    private var states: [PageID: PageState] = [:]
    private var staged: [PageID: Staged] = [:]
    private var highestGeneration: [PageID: UInt64] = [:]
    /// A deferred stage produced no bytes. Thrown by the next flush, after it saved
    /// everything else, so the failure is reported and never silent.
    private var inkEncodeFailure: StoreError?
    /// Producers run so far: for tests and benchmarks.
    public private(set) var inkEncodes = 0
    /// Objects files, tracked like the ink: state per page, staged JSON, highest generation.
    /// Their baselines live in `baselines`, keyed by path like the ink.
    private var objectStates: [PageID: ObjectsState] = [:]
    private var stagedObjects: [PageID: StagedObjects] = [:]
    private var highestObjectsGeneration: [PageID: UInt64] = [:]
    private var pendingRemovals: [PageID: Page] = [:]
    private var manifestDirty = false
    private var manifestEdits: UInt64 = 0
    private var metadataEdits: UInt64 = 0
    private var flushedMetadataEdits: UInt64 = 0
    /// Outline edits since open, and how many of them the last manifest write carried.
    private var outlineEdits: UInt64 = 0
    private var flushedOutlineEdits: UInt64 = 0
    /// Bookmark flags set in this session and not yet in a written manifest. They win in a merge.
    private var pendingBookmarks: [PageID: Bool] = [:]
    /// Page labels set in this session and not yet in a written manifest ("" removes one). They win in a merge.
    private var pendingLabels: [PageID: String] = [:]
    private var localAdded = Set<PageID>()
    private var localRemoved = Set<PageID>()
    /// Pages removed in this session, with their unsaved label and bookmark edits, so `restorePage` can bring
    /// one back under its own id (Undo of Delete Page; links to the page keep working).
    private var removedPages: [PageID: RemovedPage] = [:]
    private struct RemovedPage { var page: Page; var label: String?; var bookmark: Bool? }
    /// Where a restored page's objects file was before a saved removal moved it, for `removedObjects(of:)`.
    private var restoredObjectsPaths: [PageID: String] = [:]
    /// Recovered pages or finished removals from open, written with the next real flush.
    private var recoveryPending = false
    private var currentFlush: Task<FlushReport, any Error>?
    private var snapshotTaken = false
    /// The session snapshot failed (reported once through `saveStatus.snapshotError`).
    private var snapshotError: StoreError?
    private(set) var closed = false
    /// Set when `close()` starts: edits are refused from then on, flushes still run.
    private var closing = false
    /// Generations already copied to `Recovered/`, so a later salvage does not copy them again.
    private var salvagedGenerations: [PageID: UInt64] = [:]
    private var salvagedObjectsGenerations: [PageID: UInt64] = [:]
    /// Per-page checksums: ink written since the last manifest write, so the
    /// manifest's `inkSHA256` lags behind. The next flush with ink writes the manifest too once
    /// `checksumInterval` has passed, and always while closing.
    private var checksumsPending = false
    private var lastManifestWrite = ContinuousClock.now
    public static let checksumInterval: Duration = .seconds(30)
    /// Pages whose ink file did not match the manifest's `inkSHA256` when read. The file was
    /// readable and is used as it is (never treated as damage); listed for the Versions screen.
    public private(set) var checksumMismatches = Set<PageID>()
    private var autosaveTask: Task<Void, Never>?
    private var firstUnsavedStage: ContinuousClock.Instant?
    /// Every coordinator the package uses is created with this presenter, so the package does not
    /// notify itself and a write started from `savePresentedItemChanges` gets priority.
    private(set) var presenter: NotebookPresenter?
    private var presenterRegistered = false
    /// The package folder was not at `url` on the last write, or the presenter reported its deletion.
    private var packageMissing = false
    /// Remote changes (plan C1): published only after `watchRemoteChanges()`.
    private var remoteChangesOn = false
    private var remotePaths = Set<String>()
    private var remoteRescan = false
    private var remoteVersions = false
    private var remoteFirstPending: ContinuousClock.Instant?
    private var remoteTask: Task<Void, Never>?
    /// Files left alone because they had unsaved edits; looked at again after the next save.
    private var remoteLeft = Set<RemoteChangePlan.Target>()
    /// How long presenter messages must be quiet before they are acted on, and the longest a busy stream waits.
    /// A write arrives as several messages (temp name, rename, manifest), sometimes late (Mac host test).
    public static let remoteChangeDelay: Duration = .milliseconds(500)
    public static let remoteChangeMaxDelay: Duration = .seconds(3)

    private init(url: URL, manifest: Manifest, manifestBaseline: Baseline, io: PackageIO,
                 root: StorageRoot?, autosave: AutosavePolicy?, inkValidator: InkValidator?) {
        self.url = url
        self.manifest = manifest
        self.manifestBaseline = manifestBaseline
        self.io = io
        self.root = root
        self.snapshots = root.map { SnapshotStore(root: $0) }
        self.autosave = autosave
        self.inkValidator = inkValidator
        (updates, updatesContinuation) = AsyncStream.makeStream(of: PageUpdate.self)
        (statusUpdates, statusContinuation) = AsyncStream.makeStream(of: SaveStatus.self,
                                                                     bufferingPolicy: .bufferingNewest(1))
        (remoteChanges, remoteContinuation) = AsyncStream.makeStream(of: RemoteChangeBatch.self)
        saveStatus = SaveStatus(state: .saved, hasUnsavedChanges: false, url: url)
        OpenPackages.shared.opened(self, at: url)
    }

    /// A package is only released with unsaved work when no autosave keeps it alive (no
    /// `AutosavePolicy`, read-only, or after a failed close). That work is copied to `Recovered/`
    /// here, synchronously and outside the package, so it is never dropped silently.
    deinit {
        // Last (a deinit may not read stored properties once `self` was used as a value).
        defer { OpenPackages.shared.closed(ObjectIdentifier(self)) }
        if presenterRegistered { presenter?.unregister() }
        guard let root else { return }
        let done = salvagedGenerations
        // Deferred stages are encoded here, synchronously, as the bytes were before deferred encoding.
        let pages = staged.filter { done[$0.key] != $0.value.generation }
            .sorted { $0.key < $1.key }
            .compactMap { s in s.value.bytesForSalvage().map { (s.key, $0) } }
        let doneObjects = salvagedObjectsGenerations
        let objects = stagedObjects.filter { doneObjects[$0.key] != $0.value.generation }
            .sorted { $0.key < $1.key }
            .map { ($0.key, $0.value.data) }
        if !pages.isEmpty || !objects.isEmpty {
            _ = Self.writeRecovered(pages, objects: objects, notebookID: manifest.id, root: root)
        }
    }

    // MARK: Create and open

    /// Creates `<sanitized title>.nibnote` in `folder` with one blank page and writes `manifest.json` only.
    /// Refuses while the first gather is still running. `knownNames` adds gathered entries of the
    /// folder to the on-disk listing for collision checks.
    public static func create(in folder: URL, title: String, root: StorageRoot? = nil,
                              gather: GatherState = .gathered, knownNames: Set<String> = [],
                              defaults: NotebookDefaults = NotebookDefaults(), cover: Cover? = nil,
                              createdBy: CreatedBy? = nil, io: PackageIO = PackageIO(),
                              autosave: AutosavePolicy? = nil,
                              inkValidator: InkValidator? = nil,
                              attachPresenter: Bool = true) async throws -> NotebookPackage {
        guard gather != .gathering else { throw StoreError.gatherPending }
        var manifest = Manifest(title: title, createdBy: createdBy, cover: cover, defaults: defaults)
        manifest.pages = [manifest.makePage()]
        // A notebook with a cover starts with the cover as page 1.
        manifest.addCoverPageIfNeeded()
        let data = try NibJSON.encode(manifest)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        var tried = knownNames
        for _ in 0..<50 {
            let existing = NameRules.existingNames(in: folder).union(tried)
            let name = NameRules.notebookPackageName(title: title, notebookID: manifest.id,
                                                     existing: existing, gather: gather)
            let target = folder.appending(path: name, directoryHint: .isDirectory)
            do {
                try await io.write(target) { u in
                    // Must fail if the name exists (another device or a race).
                    try FileManager.default.createDirectory(at: u, withIntermediateDirectories: false)
                    try io.writeFile(data, to: u.appending(path: NibFormat.manifestFileName))
                }
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                tried.insert(name)
                continue
            }
            let package = NotebookPackage(url: target, manifest: manifest, manifestBaseline: .hash(sha256Hex(data)),
                                          io: io, root: root, autosave: autosave, inkValidator: inkValidator)
            await package.markCreated(attachPresenter: attachPresenter)
            return package
        }
        throw StoreError.nameTaken(title)
    }

    /// A snapshot of the package as it is on disk now, whatever the session's own snapshot did (for
    /// the original ink before page conversion). Nil without a storage root or when the policy skips it.
    public func takeSnapshot(_ reason: SnapshotReason) async throws -> SnapshotInfo? {
        guard let snapshots else { return nil }
        return try await snapshots.take(url, notebookID: manifest.id, reason: reason, presenter: presenter)
    }

    private func markCreated(attachPresenter: Bool) {
        if attachPresenter { installPresenter() }
        for page in manifest.pages {
            states[page.id] = .blank
            baselines[page.ink] = .absent
            objectStates[page.id] = .absent
            baselines[Self.objectsPath(of: page)] = .absent
        }
        // A brand-new notebook has nothing to protect yet.
        snapshotTaken = true
        publishStatus()
    }

    struct RawPackage: Sendable {
        var manifest: Data?
        var manifestIsPlaceholder: Bool
        var previous: Data?
        var inkFiles: [String]
        var removedFiles: [String]
        var objectsFiles: [String]
    }

    /// Opens a package: coordinated read of the manifest (falling back to `manifest.prev.json`, then
    /// a rebuild from `ink/`, both read-only until `confirmRecovery()`), version gate, then orphan recovery.
    /// Recovered pages are written with the next real flush, not now.
    public static func open(_ url: URL, root: StorageRoot? = nil, io: PackageIO = PackageIO(),
                            autosave: AutosavePolicy? = nil,
                            readerVersion: Int = NibFormat.currentVersion,
                            inkValidator: InkValidator? = nil,
                            attachPresenter: Bool = true,
                            exclusive: Bool = false,
                            allowing: Set<ObjectIdentifier> = [],
                            reservation: OpenPackages.Reservation? = nil) async throws -> NotebookPackage {
        // `OpenPackages`: the open counts from here (its read can take long); `exclusive` refuses while the notebook is
        // open or opening in this app (except packages held only by `allowing`). The package joins in its init, before
        // the reservation ends. `reservation`: the caller reserved the key already (and ends it), for an open with
        // steps of its own before this one (iCloud download and conflict resolution).
        var own: OpenPackages.Reservation?
        if reservation == nil { own = try OpenPackages.shared.reserve(url, exclusive: exclusive, allowing: allowing) }
        defer { if let own { OpenPackages.shared.endReservation(own) } }
        let raw = try await io.read(url, timeout: .seconds(60)) { u -> RawPackage in
            let fm = FileManager.default
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue else {
                throw StoreError.notAPackage(u.lastPathComponent)
            }
            try checkUnlocked(u)
            try KindFiles.refuseSymlinks(in: u)
            let manifestURL = u.appending(path: NibFormat.manifestFileName)
            let placeholder = u.appending(path: Placeholder.name(for: NibFormat.manifestFileName))
            func list(_ folder: String) -> [String] {
                let names = (try? fm.contentsOfDirectory(atPath: u.appending(path: folder).path)) ?? []
                let l = Placeholder.listing(names)
                return l.present + l.placeholders
            }
            let manifest = try? Self.readFile(manifestURL)
            // `manifest.prev.json` is needed only when the manifest is missing or does not decode (read below then).
            return RawPackage(manifest: manifest,
                              manifestIsPlaceholder: fm.fileExists(atPath: placeholder.path),
                              previous: manifest == nil
                                  ? try? Self.readFile(u.appending(path: NibFormat.previousManifestFileName)) : nil,
                              inkFiles: list(NibFormat.inkFolder),
                              removedFiles: list(NibFormat.removedFolder),
                              objectsFiles: list(NibFormat.objectsFolder))
        }

        if raw.manifest == nil && raw.manifestIsPlaceholder {
            throw StoreError.notDownloaded(NibFormat.manifestFileName)
        }

        var readOnly: ReadOnlyReason?
        var manifest: Manifest
        // A manifest that does not decode is not a baseline the flush may treat as known valid:
        // `.unknown` differs from its hash, so the flush decodes it, fails, and never copies it to
        // manifest.prev.json, as before. The compare-and-swap outcome is the same as with its hash.
        var manifestBaseline: Baseline = raw.manifest == nil ? .absent : .unknown
        let current = raw.manifest.flatMap { try? NibJSON.decode(Manifest.self, from: $0) }
        var previous = raw.previous
        if current == nil, raw.manifest != nil {
            previous = try? await io.read(url, timeout: .seconds(60)) { u in
                try Self.readFile(u.appending(path: NibFormat.previousManifestFileName))
            }
        }
        if let data = raw.manifest, let m = current {
            manifest = m
            manifestBaseline = .hash(sha256Hex(data))
        } else if let data = previous, let m = try? NibJSON.decode(Manifest.self, from: data) {
            manifest = m
            readOnly = .recoveredManifest
        } else if !raw.inkFiles.isEmpty {
            let title = url.deletingPathExtension().lastPathComponent
            manifest = Manifest(title: title)
            readOnly = .recoveredManifest
        } else {
            throw StoreError.manifestUnreadable(url.lastPathComponent)
        }

        if case .readOnly(let reason) = manifest.access(readerVersion: readerVersion) {
            readOnly = reason
        }
        // A notebook written before the cover was a page gets its cover page in front of page 1
        // (CoverPage.swift). Written with the next save, which `finishOpen` asks for at once.
        let coverPage = readOnly == nil || readOnly == .recoveredManifest ? manifest.addCoverPageIfNeeded() : nil

        let recovery = ManifestMerge.recoverOrphans(manifest, inkFiles: raw.inkFiles, removedFiles: raw.removedFiles,
                                                    objectsFiles: raw.objectsFiles)
        let package = NotebookPackage(url: url, manifest: recovery.manifest,
                                      manifestBaseline: manifestBaseline,
                                      io: io, root: root, autosave: autosave, inkValidator: inkValidator)
        await package.finishOpen(recovery: recovery, readOnly: readOnly, coverPage: coverPage,
                                 attachPresenter: attachPresenter)
        return package
    }

    private func finishOpen(recovery: ManifestMerge.Recovery, readOnly: ReadOnlyReason?, coverPage: PageID? = nil,
                            attachPresenter: Bool) {
        if attachPresenter { installPresenter() }
        readOnlyReason = readOnly
        // Outline items of pages that are gone are dropped (FORMAT.md, Outline); written on the next save.
        manifest.outline = manifest.validOutline
        for page in manifest.pages {
            states[page.id] = (page.inkContentVersion ?? 0) > NibFormat.maxPageInkVersion ? .newerInk : .notLoaded
        }
        if recovery.changed {
            recoveryPending = true
            localAdded.formUnion(recovery.recovered)
            localRemoved.formUnion(recovery.completedRemovals)
            if !recovery.recovered.isEmpty { updatesContinuation.yield(.recovered(recovery.recovered)) }
        }
        if let coverPage {
            // The migrated cover page is ours to add in a merge; it is saved now, before any ink can be
            // written to it, so a crash never leaves cover ink that the manifest does not list.
            if let page = manifest.page(coverPage) {
                states[coverPage] = .blank
                baselines[page.ink] = .absent
                objectStates[coverPage] = .absent
                baselines[Self.objectsPath(of: page)] = .absent
            }
            localAdded.insert(coverPage)
            markManifestEdited()
            if readOnly == nil { scheduleAutosave() }
        }
        publishStatus()
    }

    // MARK: Queries

    public var isReadOnly: Bool { readOnlyReason != nil }
    public var hasUnsavedChanges: Bool {
        !staged.isEmpty || !stagedObjects.isEmpty || !pendingRemovals.isEmpty || manifestDirty
    }

    public func pageState(_ id: PageID) -> PageState {
        states[id] ?? .notLoaded
    }

    /// Why `loadPage` marked a page unreadable, or nil.
    public func damage(of id: PageID) -> InkDamage? {
        damage[id]
    }

    /// After a rebuilt or backup manifest (`readOnlyReason == .recoveredManifest`): the user chose
    /// "Keep recovered version", so it may be written back. Lifts read-only and schedules a save; the
    /// first flush takes the session snapshot of the package as it was before the manifest is replaced.
    public func confirmRecovery() {
        guard readOnlyReason == .recoveredManifest else { return }
        readOnlyReason = nil
        markManifestEdited()
        scheduleAutosave()
    }

    // MARK: Pages

    /// Coordinated read of the page's ink (downloads first in iCloud). Records the baseline hash that
    /// later saves compare against. Returns staged data if the page has unsaved edits.
    ///
    /// A non-empty file that is not a sound `.nibink` (magic, versions, lengths, CRC32C: `PageInkFile`), or one the
    /// `inkValidator` cannot decode, makes the page `.unreadable` (`.newerInk` for a file from a newer reader),
    /// read-only and never overwritten, and keeps a copy in Quarantine; it throws `pageUnreadable`.
    /// `damage(of:)` says why.
    public func loadPage(_ id: PageID) async throws -> LoadedPage {
        try await loadPageDecoded(id).page
    }

    /// `loadPage`, plus the validator's decoded value of the bytes it returns, so the
    /// caller does not decode them again. `decoded` is set only when the bytes came from the file in this
    /// read and the validator passed them: the value was decoded from the same `Data` that was hashed for
    /// the baseline and is returned here. Staged bytes and blank pages come back with `decoded` nil.
    public func loadPageDecoded(_ id: PageID) async throws -> DecodedPage {
        try checkOpen()
        guard let page = manifest.page(id) else { throw StoreError.pageNotFound(id) }
        if staged[id] != nil, let data = stagedInk(id) { return DecodedPage(page: .ink(data), decoded: nil) }

        let fileURL = url.appending(path: page.ink)
        let validator = inkValidator
        let support = root?.support
        let notebookID = manifest.id
        let probe = try await io.read(fileURL, presenter: presenter, timeout: .seconds(60)) { u -> InkProbe in
            try Self.probeInk(at: u, validator: validator, support: support, notebookID: notebookID)
        }
        return try finishInkLoad(id, page: page, probe: probe)
    }

    /// A page's ink and objects in one coordinated read of the package, each checked and
    /// decoded once, with the same states, baselines, quarantine copies and staged-first rule as `loadPage`
    /// and `loadObjects` (which stay for export, indexing and tests). A failure of one file is in its
    /// `Result` and does not hide the other; a failed coordination fails both, as two failed reads did.
    /// Throws only what both entry points throw before reading (closed package, unknown page).
    public func loadPageContent(_ id: PageID) async throws -> LoadedPageContent {
        try checkOpen()
        guard let page = manifest.page(id) else { throw StoreError.pageNotFound(id) }
        let objectsPath = Self.objectsPath(of: page)
        let readObjects = stagedObjects[id] == nil
        let readInk = !(staged[id] != nil && stagedInk(id) != nil)

        var probes = ContentProbes(objects: nil, ink: nil)
        if readObjects || readInk {
            let inkPath = page.ink
            let validator = inkValidator
            let support = root?.support
            let notebookID = manifest.id
            // The package URL, as `open` and `removedObjects` read it: one coordination covers both files.
            probes = try await io.read(url, presenter: presenter, timeout: .seconds(60)) { pkg -> ContentProbes in
                // Objects first, then ink: the order the editor read them in two coordinations.
                ContentProbes(
                    objects: readObjects ? Result {
                        try Self.probeObjects(at: pkg.appending(path: objectsPath), support: support,
                                              notebookID: notebookID)
                    } : nil,
                    ink: readInk ? Result {
                        try Self.probeInk(at: pkg.appending(path: inkPath), validator: validator,
                                          support: support, notebookID: notebookID)
                    } : nil)
            }
        }

        let objects: Result<PageObjects, any Error>
        if let probe = probes.objects {
            objects = Result { try finishObjectsLoad(id, path: objectsPath, probe: probe.get()) }
        } else if let s = stagedObjects[id] {
            objects = .success(s.objects)
        } else {
            // The staged objects were flushed while the ink was read: read the file now (rare).
            do { objects = .success(try await loadObjects(id)) } catch { objects = .failure(error) }
        }
        let ink: Result<DecodedPage, any Error>
        if let probe = probes.ink {
            ink = Result { try finishInkLoad(id, page: page, probe: probe.get()) }
        } else if staged[id] != nil, let data = stagedInk(id) {
            ink = .success(DecodedPage(page: .ink(data), decoded: nil))
        } else {
            // The staged ink was flushed while the objects were read: read the file now (rare).
            do { ink = .success(try await loadPageDecoded(id)) } catch { ink = .failure(error) }
        }
        return LoadedPageContent(ink: ink, objects: objects, objectsState: objectStates[id] ?? .notLoaded)
    }

    struct ContentProbes: Sendable {
        var objects: Result<ObjectsProbe, any Error>?
        var ink: Result<InkProbe, any Error>?
    }

    enum InkProbe: Sendable {
        case data(Data, hash: String, decoded: (any Sendable)?)
        case placeholder, absent
        case damaged(InkDamage)
    }

    /// The ink file at `u`, inside a coordinated read. A damaged file is copied to Quarantine here; the
    /// shared file is never touched.
    static func probeInk(at u: URL, validator: InkValidator?, support: URL?, notebookID: String) throws -> InkProbe {
        let fm = FileManager.default
        if fm.fileExists(atPath: u.path) {
            let data = try Self.readFile(u)
            let check = PageInkFile.check(data, validator: validator)
            if let damage = check.damage {
                if damage != .empty, let support {
                    _ = try? Quarantine.keepCopy(of: u, notebookID: notebookID, support: support)
                }
                return .damaged(damage)
            }
            return .data(data, hash: sha256Hex(data), decoded: check.payload)
        }
        let ph = u.deletingLastPathComponent().appending(path: Placeholder.name(for: u.lastPathComponent))
        return fm.fileExists(atPath: ph.path) ? .placeholder : .absent
    }

    /// After the ink read: the page's state and baseline, as `loadPage` always recorded them. `page` is the
    /// manifest entry from before the read. Staged data that arrived during the read wins.
    private func finishInkLoad(_ id: PageID, page: Page, probe: InkProbe) throws -> DecodedPage {
        // The page may have been removed while we were reading.
        guard manifest.page(id) != nil else { throw StoreError.pageNotFound(id) }
        if staged[id] != nil, let data = stagedInk(id) { return DecodedPage(page: .ink(data), decoded: nil) }

        switch probe {
        case .damaged(let why):
            if case .newerVersion = why { states[id] = .newerInk } else { states[id] = .unreadable }
            baselines[page.ink] = .unknown
            damage[id] = why
            throw StoreError.pageUnreadable(id)
        case .data(let data, let hash, let decoded):
            baselines[page.ink] = .hash(hash)
            if PageChecksum.isMismatch(expected: manifest.page(id)?.inkSHA256, actual: hash) {
                checksumMismatches.insert(id)
            } else {
                checksumMismatches.remove(id)
            }
            states[id] = (page.inkContentVersion ?? 0) > NibFormat.maxPageInkVersion ? .newerInk : .loaded
            if !page.inked, let i = manifest.index(of: id), !manifest.pages[i].inked {
                // A file under an entry that says it has none (an entry written before version 3, whose `.nibink`
                // another device wrote since): the page has ink, so removal moves it to removed/, export and the
                // summary count it, and the manifest says so at the next save.
                manifest.pages[i].inked = true
                markManifestEdited()
            }
            return DecodedPage(page: .ink(data), decoded: decoded)
        case .placeholder:
            states[id] = .downloading
            throw StoreError.pageNotDownloaded(id)
        case .absent:
            if page.inked {
                states[id] = .downloading
                throw StoreError.pageNotDownloaded(id)
            }
            baselines[page.ink] = .absent
            states[id] = .blank
            return DecodedPage(page: .blank, decoded: nil)
        }
    }

    /// The editor could not decode the page. Keeps a local copy in Quarantine and makes the page read-only.
    /// The shared file is never renamed or changed.
    public func markUnreadable(_ id: PageID) async {
        guard let page = manifest.page(id) else { return }
        states[id] = .unreadable
        baselines[page.ink] = .unknown
        staged[id] = nil
        guard let support = root?.support else { return }
        let notebookID = manifest.id
        _ = try? await io.read(url.appending(path: page.ink), presenter: presenter) { u in
            if FileManager.default.fileExists(atPath: u.path) {
                try Quarantine.keepCopy(of: u, notebookID: notebookID, support: support)
            }
        }
    }

    /// Hands the actor the latest ink of a page. Keeps only the highest `editGeneration` per page,
    /// because the order of tasks is not guaranteed. Returns false when the data was stale and ignored.
    @discardableResult
    public func stage(page id: PageID, data: Data, contentVersion: Int, editGeneration: UInt64) throws -> Bool {
        try checkInkStage(id, data: data, contentVersion: contentVersion)
        return applyInkStage(id, payload: .data(data), contentVersion: contentVersion, editGeneration: editGeneration)
    }

    /// Like `stage(page:data:...)`, but the bytes are produced by `encode` only when they are
    /// needed, so N stages of a page between two flushes cost one encode instead of N. The next flush runs
    /// the producers off the actor (`Task.detached`, utility priority; user-initiated while closing);
    /// `loadPage`, `salvage`, `discardAndClose` and `deinit` run them synchronously when they need the bytes
    /// first. `encode` must capture a value snapshot of the page taken now (the app passes
    /// `{ drawing.dataRepresentation() }` over an immutable `PKDrawing`), so running it later yields what
    /// running it now would. Same checks and generation rule as the bytes form, except "not empty", which
    /// is checked when the bytes exist: then the stage falls back to the page's previous staged generation
    /// (or to the file on disk when there is none) and the next flush throws `emptyWrite`.
    @discardableResult
    public func stage(page id: PageID, contentVersion: Int, editGeneration: UInt64,
                      encode: @escaping @Sendable () -> Data) throws -> Bool {
        try checkInkStage(id, data: nil, contentVersion: contentVersion)
        return applyInkStage(id, payload: .deferred(encode), contentVersion: contentVersion,
                             editGeneration: editGeneration)
    }

    /// `data` nil: a deferred stage, whose emptiness is checked when it is encoded.
    private func checkInkStage(_ id: PageID, data: Data?, contentVersion: Int) throws {
        try checkWritable()
        guard let index = manifest.index(of: id) else { throw StoreError.pageNotFound(id) }
        let state = states[id] ?? .notLoaded
        if state == .notLoaded { throw StoreError.pageNotLoaded(id) }
        guard state.isWritable else { throw StoreError.pageReadOnly(id) }
        if let data, data.isEmpty { throw StoreError.emptyWrite(manifest.pages[index].ink) }
        guard contentVersion <= NibFormat.maxPageInkVersion else {
            throw StoreError.contentVersionTooNew(contentVersion)
        }
    }

    private func applyInkStage(_ id: PageID, payload: InkPayload, contentVersion: Int, editGeneration: UInt64) -> Bool {
        guard let index = manifest.index(of: id) else { return false }
        if let last = highestGeneration[id], editGeneration <= last { return false }
        highestGeneration[id] = editGeneration
        var fallback: Staged.Fallback?
        if case .deferred = payload, let previous = staged[id] {
            fallback = Staged.Fallback(payload: previous.payload, contentVersion: previous.contentVersion)
        }
        staged[id] = Staged(payload: payload, contentVersion: contentVersion, generation: editGeneration,
                            fallback: fallback)
        if contentVersion > (manifest.pages[index].inkContentVersion ?? 0) {
            manifest.pages[index].inkContentVersion = contentVersion
            markManifestEdited()
        }
        scheduleAutosave()
        return true
    }

    /// The staged ink of a page as bytes, encoding a deferred stage now (on the actor) and keeping the
    /// result. Nil when nothing is staged or a failed encode left nothing staged.
    private func stagedInk(_ id: PageID) -> Data? {
        guard let s = staged[id] else { return nil }
        guard case .deferred(let encode) = s.payload else { return s.payload.produce() }
        inkEncodes += 1
        return settle(id, generation: s.generation, bytes: encode())
    }

    /// Stores what the producer of `staged[id]` at `generation` returned. Non-empty bytes replace the
    /// producer. Empty bytes are a failed encode: the page falls back to its previous staged payload, kept
    /// under the newest generation so older stages stay refused; without one, the stage is dropped and the
    /// file on disk (the last good save) stays. Either way the next flush throws `emptyWrite`.
    /// Returns the bytes now staged, or nil when none are left. The caller checked the generation.
    private func settle(_ id: PageID, generation: UInt64, bytes: Data) -> Data? {
        guard var s = staged[id], s.generation == generation else { return nil }
        if !bytes.isEmpty {
            s.payload = .data(bytes)
            s.fallback = nil
            staged[id] = s
            return bytes
        }
        inkEncodeFailure = .emptyWrite(manifest.page(id)?.ink ?? Page.inkPath(for: id))
        if let older = s.fallback {
            if case .deferred = older.payload { inkEncodes += 1 }
            let previous = older.payload.produce()
            if !previous.isEmpty {
                staged[id] = Staged(payload: .data(previous), contentVersion: older.contentVersion,
                                    generation: generation, fallback: nil)
                return previous
            }
        }
        staged[id] = nil
        return nil
    }

    // MARK: Objects

    /// The objects file of a page: the manifest's pointer, or `objects/<pageID>.json` before one exists.
    static func objectsPath(of page: Page) -> String {
        page.objects ?? Page.objectsPath(for: page.id)
    }

    public func objectsState(_ id: PageID) -> ObjectsState {
        objectStates[id] ?? .notLoaded
    }

    /// Coordinated read of the page's objects file. Records the baseline hash later saves compare
    /// against. No file and no manifest pointer: `PageObjects.empty` and state `.absent`. Returns the
    /// staged objects if the page has unsaved object edits.
    ///
    /// A pointer to a missing file or a placeholder is `.downloading` (throws `pageNotDownloaded`).
    /// An empty or undecodable file is `.unreadable`: a copy goes to Quarantine, the file is never
    /// written, and `objectsUnreadable` is thrown. A file from a newer Nib is returned for display and
    /// is `.newerFormat` (read-only).
    public func loadObjects(_ id: PageID) async throws -> PageObjects {
        try checkOpen()
        guard let page = manifest.page(id) else { throw StoreError.pageNotFound(id) }
        if let s = stagedObjects[id] { return s.objects }

        let path = Self.objectsPath(of: page)
        let fileURL = url.appending(path: path)
        let support = root?.support
        let notebookID = manifest.id
        let probe = try await io.read(fileURL, presenter: presenter, timeout: .seconds(60)) { u -> ObjectsProbe in
            try Self.probeObjects(at: u, support: support, notebookID: notebookID)
        }
        return try finishObjectsLoad(id, path: path, probe: probe)
    }

    enum ObjectsProbe: Sendable {
        /// The file's bytes and their one decode (validated and decoded once).
        case data(PageObjects, Data)
        case placeholder, absent, damaged
    }

    /// The objects file at `u`, inside a coordinated read. An empty or undecodable file is damaged; a
    /// non-empty one is copied to Quarantine here.
    static func probeObjects(at u: URL, support: URL?, notebookID: String) throws -> ObjectsProbe {
        let fm = FileManager.default
        if fm.fileExists(atPath: u.path) {
            let data = try Self.readFile(u)
            guard !data.isEmpty, let objects = try? NibJSON.decode(PageObjects.self, from: data) else {
                if !data.isEmpty, let support {
                    _ = try? Quarantine.keepCopy(of: u, notebookID: notebookID, support: support)
                }
                return .damaged
            }
            return .data(objects, data)
        }
        let ph = u.deletingLastPathComponent().appending(path: Placeholder.name(for: u.lastPathComponent))
        return fm.fileExists(atPath: ph.path) ? .placeholder : .absent
    }

    /// After the objects read: state and baseline, as `loadObjects` always recorded them. Staged objects
    /// that arrived during the read win.
    private func finishObjectsLoad(_ id: PageID, path: String, probe: ObjectsProbe) throws -> PageObjects {
        guard let current = manifest.page(id) else { throw StoreError.pageNotFound(id) }
        if let s = stagedObjects[id] { return s.objects }

        switch probe {
        case .damaged:
            objectStates[id] = .unreadable
            baselines[path] = .unknown
            throw StoreError.objectsUnreadable(id)
        case .data(let objects, let data):
            baselines[path] = .hash(sha256Hex(data))
            if case .readOnly = objects.access() {
                objectStates[id] = .newerFormat
            } else {
                objectStates[id] = .loaded
            }
            return objects
        case .placeholder:
            objectStates[id] = .downloading
            throw StoreError.pageNotDownloaded(id)
        case .absent:
            if current.objects != nil {
                objectStates[id] = .downloading
                throw StoreError.pageNotDownloaded(id)
            }
            baselines[path] = .absent
            objectStates[id] = .absent
            return .empty(pageId: id, inkPath: current.ink)
        }
    }

    /// Hands the actor the latest objects of a page, like `stage(page:)` for ink: only after
    /// `loadObjects`, only while writable, highest `editGeneration` wins. Returns false when stale.
    @discardableResult
    public func stageObjects(page id: PageID, objects: PageObjects, editGeneration: UInt64) throws -> Bool {
        let data = try checkObjectsStage(id, objects: objects)
        return applyObjectsStage(id, objects: objects, data: data, editGeneration: editGeneration)
    }

    /// Stages one page step's ink and objects together: both halves are checked
    /// first and either both are staged or neither is, in one actor turn, so an autosave never writes
    /// half of a lasso move. Pass nil for a half that did not change. Returns, per half, false when
    /// that half was stale and ignored.
    @discardableResult
    public func stagePage(_ id: PageID, ink: (data: Data, contentVersion: Int)?, objects: PageObjects?,
                          editGeneration: UInt64) throws -> (ink: Bool, objects: Bool) {
        try stagePage(id, payload: ink.map { (.data($0.data), $0.contentVersion) }, objects: objects,
                      editGeneration: editGeneration)
    }

    /// `stagePage` with the ink half produced later, as `stage(page:contentVersion:editGeneration:encode:)`
    /// Both halves are checked and staged in one actor turn, as in the bytes form.
    @discardableResult
    public func stagePage(_ id: PageID, deferredInk ink: (encode: @Sendable () -> Data, contentVersion: Int)?,
                          objects: PageObjects?, editGeneration: UInt64) throws -> (ink: Bool, objects: Bool) {
        try stagePage(id, payload: ink.map { (.deferred($0.encode), $0.contentVersion) }, objects: objects,
                      editGeneration: editGeneration)
    }

    private func stagePage(_ id: PageID, payload ink: (payload: InkPayload, contentVersion: Int)?, objects: PageObjects?,
                           editGeneration: UInt64) throws -> (ink: Bool, objects: Bool) {
        if let ink {
            var data: Data?
            if case .data(let d) = ink.payload { data = d }
            try checkInkStage(id, data: data, contentVersion: ink.contentVersion)
        }
        let objectsData = try objects.map { try checkObjectsStage(id, objects: $0) }
        var staged = (ink: false, objects: false)
        if let ink {
            staged.ink = applyInkStage(id, payload: ink.payload, contentVersion: ink.contentVersion,
                                       editGeneration: editGeneration)
        }
        if let objects, let objectsData {
            staged.objects = applyObjectsStage(id, objects: objects, data: objectsData, editGeneration: editGeneration)
        }
        return staged
    }

    /// Checks an objects stage and returns the encoded file.
    private func checkObjectsStage(_ id: PageID, objects: PageObjects) throws -> Data {
        try checkWritable()
        guard manifest.index(of: id) != nil else { throw StoreError.pageNotFound(id) }
        let state = objectStates[id] ?? .notLoaded
        if state == .notLoaded { throw StoreError.pageNotLoaded(id) }
        guard state.isWritable else { throw StoreError.pageReadOnly(id) }
        guard objects.pageId == id else { throw StoreError.objectsUnreadable(id) }
        let data = try NibJSON.encode(objects)
        guard !data.isEmpty else { throw StoreError.emptyWrite(Page.objectsPath(for: id)) }
        return data
    }

    private func applyObjectsStage(_ id: PageID, objects: PageObjects, data: Data, editGeneration: UInt64) -> Bool {
        if let last = highestObjectsGeneration[id], editGeneration <= last { return false }
        highestObjectsGeneration[id] = editGeneration
        stagedObjects[id] = StagedObjects(objects: objects, data: data, generation: editGeneration)
        scheduleAutosave()
        return true
    }

    /// Adds a blank page after `after` (at the end when nil). Paper and size default to the notebook's.
    @discardableResult
    public func addPage(after: PageID? = nil, paper: Paper? = nil, size: Size? = nil) throws -> PageID {
        let index = after.flatMap { manifest.index(of: $0) }.map { $0 + 1 }
        return try insertPage(at: index, paper: paper, size: size)
    }

    /// Inserts a blank page at `index` (clamped; at the end when nil). The caller may choose the id, so
    /// an undo step registered before the insert runs can already name the page it will remove.
    @discardableResult
    public func insertPage(id: PageID = PageID(), at index: Int?, paper: Paper? = nil,
                           size: Size? = nil, rotation: Int = 0) throws -> PageID {
        try checkWritable()
        guard manifest.index(of: id) == nil, pendingRemovals[id] == nil else {
            throw StoreError.pageExists(id)
        }
        var page = manifest.makePage(id: id, paper: paper, size: size)
        page.rotation = PageRotation.normalized(rotation)
        if let index {
            manifest.pages.insert(page, at: min(max(index, 0), manifest.pages.count))
        } else {
            manifest.pages.append(page)
        }
        states[page.id] = .blank
        baselines[page.ink] = .absent
        objectStates[page.id] = .absent
        baselines[Self.objectsPath(of: page)] = .absent
        localAdded.insert(page.id)
        markManifestEdited()
        scheduleAutosave()
        return page.id
    }

    /// Removes a page from the notebook. Its ink and objects move to `removed/` on the next flush.
    public func removePage(_ id: PageID) throws {
        try checkWritable()
        guard let i = manifest.index(of: id) else { throw StoreError.pageNotFound(id) }
        let page = manifest.pages.remove(at: i)
        var hadObjectsFile = false
        if case .hash = baselines[Self.objectsPath(of: page)] { hadObjectsFile = true }
        if page.inked || staged[id] != nil || page.objects != nil || stagedObjects[id] != nil || hadObjectsFile {
            pendingRemovals[id] = page
        }
        if localAdded.remove(id) == nil { localRemoved.insert(id) }
        removedPages[id] = RemovedPage(page: page, label: pendingLabels[id], bookmark: pendingBookmarks[id])
        pendingBookmarks[id] = nil
        pendingLabels[id] = nil
        manifest.outline = manifest.validOutline
        states[id] = nil
        objectStates[id] = nil
        markManifestEdited()
        scheduleAutosave()
    }

    /// Undo of Delete Page: puts the page `id` removed in this session back at `index` under its own id, with
    /// its label and bookmark, so links to it keep working after the notebook is reopened and in exports.
    /// A removal not saved yet is cancelled and the page's files stay where they are. A saved one moved them
    /// to `removed/`: the page comes back with neither ink nor objects, and the caller stages them again
    /// (`removedObjects(of:)` reads the objects back). Waits for a running flush first, so no save moves the
    /// files meanwhile. Returns the page as restored.
    @discardableResult
    public func restorePage(_ id: PageID, at index: Int) async throws -> Page {
        while let running = currentFlush { _ = try? await running.value }
        try checkWritable()
        guard manifest.index(of: id) == nil else { throw StoreError.pageExists(id) }
        guard let removed = removedPages.removeValue(forKey: id) else { throw StoreError.pageNotFound(id) }
        var page = removed.page
        let objectsPath = Self.objectsPath(of: page)
        if pendingRemovals.removeValue(forKey: id) != nil {
            // Not saved: the files and their baselines are as they were.
            states[id] = page.inked || staged[id] != nil ? .loaded : .blank
            var hasObjectsFile = false
            if case .hash = baselines[objectsPath] { hasObjectsFile = true }
            objectStates[id] = page.objects != nil || stagedObjects[id] != nil || hasObjectsFile ? .loaded : .absent
        } else {
            // Saved (or there was nothing to move): no file of the page is left at its path.
            page.inked = false
            page.inkSHA256 = nil
            page.inkContentVersion = nil
            restoredObjectsPaths[id] = objectsPath
            page.objects = nil
            baselines[page.ink] = .absent
            baselines[objectsPath] = .absent
            states[id] = .blank
            objectStates[id] = .absent
        }
        manifest.pages.insert(page, at: min(max(index, 0), manifest.pages.count))
        if localRemoved.remove(id) == nil { localAdded.insert(id) }
        if let label = removed.label { pendingLabels[id] = label }
        if let bookmark = removed.bookmark { pendingBookmarks[id] = bookmark }
        if page.label != nil { manifest.formatVersion = max(manifest.formatVersion, 2) }
        manifest.outline = manifest.validOutline
        markManifestEdited()
        scheduleAutosave()
        return page
    }

    /// The objects a removed page had, for Undo of Delete Page when the editor never held them
    ///: unsaved staged objects, else the file at its old path (the removal has not
    /// been flushed yet), else the newest `removed/<name>` copy the flush moved it to. Nil when there is
    /// none or it cannot be read.
    public func removedObjects(of id: PageID) async -> PageObjects? {
        if let s = stagedObjects[id] { return s.objects }
        let path = restoredObjectsPaths[id] ?? (pendingRemovals[id] ?? manifest.page(id)).map(Self.objectsPath(of:))
            ?? Page.objectsPath(for: id)
        let name = (path as NSString).lastPathComponent
        let stem = (name as NSString).deletingPathExtension
        let data = try? await io.read(url, presenter: presenter, timeout: .seconds(60)) { pkg -> Data? in
            let fm = FileManager.default
            if let d = try? Self.readFile(pkg.appending(path: path)), !d.isEmpty { return d }
            let removed = pkg.appending(path: NibFormat.removedFolder, directoryHint: .isDirectory)
            let names = (try? fm.contentsOfDirectory(atPath: removed.path)) ?? []
            // uniqueURL names later copies `<stem>-2.json`, `<stem>-3.json`, ...: take the newest.
            func number(_ n: String) -> Int? {
                guard n.hasSuffix(".json") else { return nil }
                let s = String(n.dropLast(5))
                if s == stem { return 1 }
                guard s.hasPrefix(stem + "-"), let k = Int(s.dropFirst(stem.count + 1)) else { return nil }
                return k
            }
            guard let newest = names.compactMap({ n in number(n).map { (n, $0) } }).max(by: { $0.1 < $1.1 }) else {
                return nil
            }
            return try? Self.readFile(removed.appending(path: newest.0))
        }
        guard let data = data ?? nil else { return nil }
        return try? NibJSON.decode(PageObjects.self, from: data)
    }

    /// Moves a page to a new position in the page list.
    public func movePage(_ id: PageID, to index: Int) throws {
        try checkWritable()
        guard let i = manifest.index(of: id) else { throw StoreError.pageNotFound(id) }
        let page = manifest.pages.remove(at: i)
        manifest.pages.insert(page, at: min(max(index, 0), manifest.pages.count))
        markManifestEdited()
        scheduleAutosave()
    }

    /// Changes the paper (template, colour) of one page. Ink is not touched.
    public func setPaper(_ paper: Paper, for id: PageID) throws {
        try checkWritable()
        guard let i = manifest.index(of: id) else { throw StoreError.pageNotFound(id) }
        guard manifest.pages[i].paper != paper else { return }
        manifest.pages[i].paper = paper
        markManifestEdited()
        scheduleAutosave()
    }

    /// Rotate Page: the page's size and paper rotation (FORMAT.md section 2). The caller stages the
    /// turned ink and objects in the same package call chain, so the next flush writes all of it.
    public func setGeometry(of id: PageID, size: Size, rotation: Int) throws {
        try checkWritable()
        guard let i = manifest.index(of: id) else { throw StoreError.pageNotFound(id) }
        let turns = PageRotation.normalized(rotation)
        guard manifest.pages[i].size != size || manifest.pages[i].rotation != turns else { return }
        manifest.pages[i].size = size
        manifest.pages[i].rotation = turns
        markManifestEdited()
        scheduleAutosave()
    }

    /// Writes `thumbs/<pageID>.png`, a regenerable cache. It is not part of a save: the manifest and
    /// the dirty state are not touched, and a failure only means the library draws the paper alone.
    /// A package that is no longer at its place (moved or deleted while this handle was open, as when a
    /// library item is moved while its drag to Finder exports it) gets no thumbnail: the write would
    /// recreate the package folder there, holding only `thumbs/`.
    public func writeThumbnail(_ png: Data, for id: PageID) async throws {
        try checkOpen()
        guard !png.isEmpty else { throw StoreError.emptyWrite(Page.thumbnailPath(for: id)) }
        let io = self.io
        let path = Page.thumbnailPath(for: id)
        try await io.write(url, options: .forMerging, presenter: presenter) { u in
            try KindFiles.checkPackage(u)
            let file = try containedFile(path, in: u)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try io.writeFile(png, to: file)
        }
    }

    public func setTitle(_ title: String) throws {
        try checkWritable()
        guard title != manifest.title else { return }
        manifest.title = title
        markMetadataEdited()
    }

    /// Sets the notebook's cover (the cover page, page 1). A cover updates page 1's look when
    /// page 1 is the cover page (its ink and objects stay), else a new cover page goes in front of
    /// page 1; nil removes the cover page (its ink and objects go to `removed/`, as for any page).
    /// The editor uses its own undoable steps for the same changes (`NotebookSession.setCover`).
    public func setCover(_ cover: Cover?) throws {
        try checkWritable()
        guard cover != manifest.cover else { return }
        if let cover, cover.makesCoverPage {
            if let page = manifest.coverPage {
                try setPaper(.cover(cover), for: page.id)
            } else {
                try insertPage(at: 0, paper: .cover(cover), size: manifest.coverPageSize)
            }
        } else if cover == nil, let page = manifest.coverPage, manifest.pages.count > 1 {
            try removePage(page.id)
        }
        manifest.cover = cover
        manifest.syncCoverWithFirstPage()
        markMetadataEdited()
    }

    // MARK: Outline and bookmarks

    /// Replaces the notebook's outline. Items leading to pages that are not in the notebook are
    /// dropped (their children lifted). Saved with the manifest; in a merge our outline wins as a whole.
    public func setOutline(_ outline: [OutlineEntry]) throws {
        try checkWritable()
        let pruned = OutlineEntry.pruned(outline, keeping: Set(manifest.pages.map(\.id)))
        guard pruned != manifest.outline else { return }
        manifest.outline = pruned
        outlineEdits &+= 1
        manifest.modifiedAt = .nibNow()
        markManifestEdited()
        scheduleAutosave()
    }

    /// Bookmarks a page or removes its bookmark. Saved with the manifest; in a merge our flag wins.
    public func setBookmark(_ bookmarked: Bool, for id: PageID) throws {
        try checkWritable()
        guard let i = manifest.index(of: id) else { throw StoreError.pageNotFound(id) }
        guard manifest.pages[i].bookmarked != bookmarked else { return }
        manifest.pages[i].bookmarked = bookmarked
        pendingBookmarks[id] = bookmarked
        manifest.modifiedAt = .nibNow()
        markManifestEdited()
        scheduleAutosave()
    }

    /// Sets or (nil or blank) removes a page's label (FORMAT.md section 2, version 2). Saved with the manifest;
    /// in a merge our label wins, as bookmarks do.
    public func setLabel(_ label: String?, for id: PageID) throws {
        try checkWritable()
        guard let i = manifest.index(of: id) else { throw StoreError.pageNotFound(id) }
        let value = Page.normalizedLabel(label)
        guard manifest.pages[i].label != value else { return }
        manifest.pages[i].label = value
        pendingLabels[id] = value ?? ""
        if value != nil { manifest.formatVersion = max(manifest.formatVersion, 2) }
        manifest.modifiedAt = .nibNow()
        markManifestEdited()
        scheduleAutosave()
    }

    // MARK: Flush

    /// Saves everything staged. Single-flight: a call during a running flush waits for it, then runs again.
    /// Deferred stages are encoded at user-initiated priority: every caller of `flush()` (close, the app's
    /// background flush, a presenter's save request, quit) waits for it.
    @discardableResult
    public func flush() async throws -> FlushReport {
        try await flush(encodePriority: .userInitiated)
    }

    /// Called after every flush that wrote something, on the package's actor (the app's field log). Set once at launch.
    nonisolated(unsafe) public static var flushTimingObserver: (@Sendable (FlushTiming) -> Void)?

    /// `encodePriority`: the priority of the task that runs the deferred encodes (medium for autosave).
    @discardableResult
    func flush(encodePriority: TaskPriority) async throws -> FlushReport {
        while let running = currentFlush { _ = try? await running.value }
        let task = Task { () async throws -> FlushReport in
            // Cleared inside the task, before waiters resume, so they never spin on a finished task.
            defer { self.currentFlush = nil }
            return try await self.performFlush(encodePriority: encodePriority)
        }
        currentFlush = task
        publishStatus()
        do {
            let report = try await task.value
            lastSaveError = nil
            failedAttempts = 0
            publishStatus()
            return report
        } catch {
            lastSaveError = (error as? StoreError) ?? .coordinationFailed(String(describing: error))
            failedAttempts += 1
            scheduleRetry()
            publishStatus()
            throw error
        }
    }

    /// Stops accepting edits (`stage` and page operations throw `StoreError.closing` from the first
    /// line), then flushes until nothing is unsaved, at most `attempts` times with a short pause between
    /// tries. On success the package is closed and the presenter unregistered.
    ///
    /// When work is still unsaved after that (disk full, read-only, package gone), the unsaved pages are
    /// copied to `Recovered/<notebookID>/` and `CloseFailure` is thrown with a report. The package then
    /// stays open in the closing state: call `close()` again to retry, `cancelClose()` to go back to
    /// editing, or `discardAndClose()` when the user chose to discard.
    @discardableResult
    public func close(attempts: Int = 3) async throws -> CloseReport {
        var report = CloseReport()
        guard !closed else { return report }
        closing = true
        autosaveTask?.cancel()
        autosaveTask = nil
        retryScheduled = false
        publishStatus()
        let pauses: [Duration] = [.milliseconds(250), .seconds(1)]
        for attempt in 0..<max(1, attempts) {
            if attempt > 0 { try? await Task.sleep(for: pauses[min(attempt - 1, pauses.count - 1)]) }
            report.attempts += 1
            do {
                report.add(try await flush())
                report.lastError = nil
            } catch {
                report.lastError = (error as? StoreError) ?? .coordinationFailed(String(describing: error))
            }
            if !hasUnsavedChanges { break }
            // Waiting does not help a read-only notebook.
            if case .readOnly = report.lastError { break }
            if isReadOnly { break }
        }
        // `flush` schedules retries on failure; the closing package must not keep them.
        autosaveTask?.cancel()
        autosaveTask = nil
        retryScheduled = false
        if hasUnsavedChanges {
            report.unsavedPages = Set(staged.keys).union(stagedObjects.keys).sorted()
            report.unsavedPageOperations = manifestDirty || !pendingRemovals.isEmpty
            report.salvaged = salvage()
            publishStatus()
            throw CloseFailure(report: report)
        }
        finishClose()
        return report
    }

    /// After a failed `close()`: accept edits again and resume autosave (the user chose to keep editing).
    public func cancelClose() {
        guard closing, !closed else { return }
        closing = false
        if hasUnsavedChanges { scheduleAutosave() } else { publishStatus() }
    }

    /// After a failed `close()`, when the user chose to discard: copies anything unsaved to
    /// `Recovered/` (if not done yet) and closes without writing. Returns the salvaged files.
    @discardableResult
    public func discardAndClose() -> [URL] {
        guard !closed else { return [] }
        closing = true
        autosaveTask?.cancel()
        autosaveTask = nil
        let salvaged = salvage()
        staged = [:]
        stagedObjects = [:]
        pendingRemovals = [:]
        manifestDirty = false
        finishClose()
        return salvaged
    }

    /// The way out of an orphan (`OpenPackages.orphans`: no session holds it, its save keeps failing), when the user
    /// chose Stop Saving. Writes a new copy of the ink and objects of every page with unsaved edits to `Recovered/`
    /// (earlier copies may not have reached the disk), then closes without writing, only when every copy was written.
    /// Otherwise nothing changes: the package stays open and autosave keeps trying (`.notCopied`). Unsaved page changes
    /// that are not ink (pages added, deleted, moved, renamed) have no copy: `droppedPageChanges` says there were some.
    ///
    /// No autosave starts from its first line, and a flush already writing is waited out first (its write lands before
    /// anything is decided, so nothing of this package writes after it left `OpenPackages`).
    public func stopSaving() async -> StopSavingResult {
        guard !closed else { return .stopped(copies: [], droppedPageChanges: false) }
        let wasClosing = closing
        closing = true
        autosaveTask?.cancel()
        autosaveTask = nil
        retryScheduled = false
        while let running = currentFlush { _ = try? await running.value }
        guard !closed else { return .stopped(copies: [], droppedPageChanges: false) }
        // Nothing changed: back to saving as before.
        func keepTrying() -> StopSavingResult {
            closing = wasClosing
            if !closing, hasUnsavedChanges { scheduleAutosave() }
            return .notCopied
        }
        var pages: [(PageID, Data)] = []
        for id in staged.keys.sorted() {
            guard let data = stagedInk(id) else { return keepTrying() }
            pages.append((id, data))
        }
        let objects = stagedObjects.sorted { $0.key < $1.key }.map { ($0.key, $0.value.data) }
        let expected = pages.filter { !$0.1.isEmpty }.count + objects.filter { !$0.1.isEmpty }.count
        var copies: [URL] = []
        if expected > 0 {
            guard let root else { return keepTrying() }
            copies = Self.writeRecovered(Self.sealedForRecovery(pages, package: url),
                                         objects: Self.sealedForRecovery(objects, package: url),
                                         notebookID: manifest.id, root: root)
            guard copies.count == expected else {
                // A partial copy stays in Recovered (it harms nothing); the package keeps everything and keeps trying.
                return keepTrying()
            }
        }
        let dropped = manifestDirty || !pendingRemovals.isEmpty
        staged = [:]
        stagedObjects = [:]
        pendingRemovals = [:]
        manifestDirty = false
        finishClose()
        return .stopped(copies: copies, droppedPageChanges: dropped)
    }

    private func finishClose() {
        closed = true
        OpenPackages.shared.closed(ObjectIdentifier(self))
        if presenterRegistered { presenter?.unregister() }
        presenterRegistered = false
        presenter = nil
        updatesContinuation.finish()
        stopRemoteChanges()
        publishStatus()
    }

    /// Copies the latest ink of every page with unsaved edits, plus `extraPages` (for example loaded
    /// pages the editor holds when the package is deleted), to `Recovered/<notebookID>/<pageID>.nibink`
    /// on this device, outside the package and outside iCloud. Never touches the package. Unsaved
    /// generations already salvaged are skipped. Returns the files written; empty without a storage root.
    @discardableResult
    public func salvage(extraPages: [PageID: Data] = [:]) -> [URL] {
        guard let root else { return [] }
        var pages: [(PageID, Data)] = []
        for id in staged.keys.sorted() {
            // A deferred stage is encoded here, synchronously.
            guard let generation = staged[id]?.generation, salvagedGenerations[id] != generation,
                  let data = stagedInk(id) else { continue }
            pages.append((id, data))
            salvagedGenerations[id] = generation
        }
        for (id, data) in extraPages.sorted(by: { $0.key < $1.key }) where staged[id] == nil {
            pages.append((id, data))
        }
        var objects: [(PageID, Data)] = []
        for (id, s) in stagedObjects.sorted(by: { $0.key < $1.key }) where salvagedObjectsGenerations[id] != s.generation {
            objects.append((id, s.data))
            salvagedObjectsGenerations[id] = s.generation
        }
        return Self.writeRecovered(Self.sealedForRecovery(pages, package: url), objects: Self.sealedForRecovery(objects, package: url),
                                   notebookID: manifest.id, root: root)
    }

    /// Ink as `<pageID>.nibink`, objects as `<pageID>.json`, in `Recovered/<notebookID>/`.
    static func writeRecovered(_ pages: [(PageID, Data)], objects: [(PageID, Data)] = [],
                               notebookID: String, root: StorageRoot) -> [URL] {
        guard !pages.isEmpty || !objects.isEmpty else { return [] }
        let fm = FileManager.default
        let folder = root.recovered.appending(path: NameRules.sanitize(notebookID), directoryHint: .isDirectory)
        var out: [URL] = []
        do { try fm.createDirectory(at: folder, withIntermediateDirectories: true) } catch { return [] }
        for (id, data) in pages where !data.isEmpty {
            let dest = uniqueURL(in: folder, stem: NameRules.sanitize(id.rawValue), ext: NibFormat.inkExtension, separator: "-")
            if (try? writeChecked(data, to: dest)) != nil { out.append(dest) }
        }
        for (id, data) in objects where !data.isEmpty {
            let dest = uniqueURL(in: folder, stem: NameRules.sanitize(id.rawValue), ext: "json", separator: "-")
            if (try? writeChecked(data, to: dest)) != nil { out.append(dest) }
        }
        return out
    }

    /// Stops the package without saving: for a package that is being deleted (a failed import).
    func abandon() {
        autosaveTask?.cancel()
        autosaveTask = nil
        closed = true
        OpenPackages.shared.closed(ObjectIdentifier(self))
        presenter?.unregister()
        presenter = nil
        updatesContinuation.finish()
        stopRemoteChanges()
    }

    /// Attaches the package's presenter (created by the owner with callbacks into this actor) and
    /// registers it. `create` and `open` already attach one (see `installPresenter`); this replaces it.
    /// Untested on device; see `NotebookPresenter`.
    public func attach(_ presenter: NotebookPresenter) {
        if presenterRegistered { self.presenter?.unregister() }
        self.presenter = presenter
        presenter.register()
        presenterRegistered = true
    }

    /// Storage decision 5.5: unregister after the background flush, register again on foreground
    /// (then reload what changed; notifications were missed meanwhile).
    public func setPresenterRegistered(_ registered: Bool) {
        guard let presenter, !closed, registered != presenterRegistered else { return }
        if registered { presenter.register() } else { presenter.unregister() }
        presenterRegistered = registered
    }

    /// The package moved (presenter `.moved`): use the new URL from now on, and save what waited.
    public func didMove(to newURL: URL) {
        url = newURL
        OpenPackages.shared.moved(ObjectIdentifier(self), to: newURL)
        packageMissing = false
        if hasUnsavedChanges && lastSaveError != nil { scheduleRetryNow() } else { publishStatus() }
    }

    /// The presenter every package gets on create and open: a move updates `url`, a save request
    /// flushes, and a deletion salvages unsaved pages to `Recovered/` and marks the package missing.
    /// Callbacks hold the package weakly and never coordinate.
    private func installPresenter() {
        let p = NotebookPresenter(
            url: url,
            onEvent: { [weak self] event in
                guard let self else { return }
                switch event {
                case .moved: Task { await self.presenterMoved() }
                case .remoteChange(let file): Task { await self.noteRemoteChange(.file(file)) }
                case .packageChanged: Task { await self.noteRemoteChange(.package) }
                case .versionsChanged: Task { await self.noteRemoteChange(.versions) }
                case .deleted, .saveRequested, .evictionRefused: break
                }
            },
            onSave: { [weak self] in try await self?.saveForPresenter() },
            onDelete: { [weak self] in await self?.packageWillBeDeleted() })
        attach(p)
    }

    private func presenterMoved() {
        guard let newURL = presenter?.presentedItemURL, newURL != url else { return }
        didMove(to: newURL)
    }

    /// `savePresentedItemChanges`: someone is about to read the package; write what is staged first.
    private func saveForPresenter() async throws {
        guard !closed, !isReadOnly, !packageMissing, hasUnsavedChanges else { return }
        // A running flush may itself be what the other coordinator waits for; waiting on it here
        // would deadlock until the coordinator times out. Its write goes first anyway.
        guard currentFlush == nil else { return }
        // A failed save must not fail the other process's read: it reads what is on disk, and our
        // edits stay dirty, shown in the status and retried.
        _ = try? await flush()
    }

    /// `accommodatePresentedItemDeletion`: the package is going away. Keep unsaved pages locally.
    /// A write found the package folder gone: show it in the save status like a failed flush does.
    func markPackageMissing() {
        guard !packageMissing else { return }
        packageMissing = true
        publishStatus()
    }

    private func packageWillBeDeleted() {
        packageMissing = true
        _ = salvage()
        autosaveTask?.cancel()
        autosaveTask = nil
        retryScheduled = false
        publishStatus()
    }

    private func scheduleRetryNow() {
        guard autosave != nil else { return publishStatus() }
        failedAttempts = 0
        scheduleAutosave()
    }

    // MARK: Remote changes (plan C1)

    enum RemoteNote: Sendable {
        case file(URL)
        /// The package itself changed: look at every file the editor holds.
        case package
        /// A conflict version appeared: resolve versions first (iCloud), then look at every file.
        case versions
    }

    /// Starts publishing `remoteChanges`. Without it the package acts on presenter messages as before C1: moves,
    /// save requests and deletion only (`-NibRemoteReload NO`).
    public func watchRemoteChanges() {
        guard !closed else { return }
        remoteChangesOn = true
    }

    private func stopRemoteChanges() {
        remoteChangesOn = false
        remoteTask?.cancel()
        remoteTask = nil
        remoteContinuation.finish()
    }

    func noteRemoteChange(_ note: RemoteNote) {
        guard remoteChangesOn, !closed else { return }
        switch note {
        case .file(let file):
            guard let path = RemoteChangePlan.relativePath(of: file, inPackage: url) else { return }
            remotePaths.insert(path)
        case .package: remoteRescan = true
        case .versions: remoteVersions = true
        }
        let now = ContinuousClock.now
        let first = remoteFirstPending ?? now
        remoteFirstPending = first
        let deadline = min(now + Self.remoteChangeDelay, first + Self.remoteChangeMaxDelay)
        remoteTask?.cancel()
        remoteTask = Task { [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard !Task.isCancelled else { return }
            await self?.processRemoteChanges()
        }
    }

    /// The hash of the file at `path` now, nil when absent, a placeholder or unreadable.
    private static func diskHash(_ pkg: URL, _ path: String) -> String? {
        let file = pkg.appending(path: path)
        guard FileManager.default.fileExists(atPath: file.path), let d = try? readFile(file), !d.isEmpty else { return nil }
        return sha256Hex(d)
    }

    private func recordedHash(_ path: String) -> String? {
        if case .hash(let h)? = baselines[path] { return h }
        return nil
    }

    private func path(of target: RemoteChangePlan.Target) -> String? {
        switch target {
        case .manifest: return NibFormat.manifestFileName
        case .ink(let id): return manifest.page(id)?.ink
        case .objects(let id): return manifest.page(id).map(Self.objectsPath(of:))
        }
    }

    /// The package-side half of the plan: which of the noted files changed on disk against what this session read
    /// or wrote, and which of those the editor may reload now. Never writes, except that a new conflict version
    /// (iCloud) is resolved first when nothing is unsaved, as opening the notebook does.
    private func processRemoteChanges() async {
        remoteTask = nil
        remoteFirstPending = nil
        let paths = remotePaths
        var rescan = remoteRescan
        let versions = remoteVersions
        remotePaths = []
        remoteRescan = false
        remoteVersions = false
        guard remoteChangesOn, !closed, !closing else { return }
        while let running = currentFlush { _ = try? await running.value }
        guard remoteChangesOn, !closed, !closing else { return }
        if versions {
            if let root, root.mode == .iCloud, !hasUnsavedChanges {
                _ = try? await CloudVersions.resolveConflicts(at: url, root: root)
            }
            rescan = true
        }
        var targets = Set<RemoteChangePlan.Target>()
        for p in paths { if let t = RemoteChangePlan.target(ofPath: p, in: manifest) { targets.insert(t) } }
        if rescan {
            targets.insert(.manifest)
            for page in manifest.pages {
                if let s = states[page.id], s != .notLoaded { targets.insert(.ink(page.id)) }
                if let s = objectStates[page.id], s != .notLoaded { targets.insert(.objects(page.id)) }
            }
        }
        let wanted = targets.compactMap { t in path(of: t).map { (t, $0) } }
        guard !wanted.isEmpty else { return }
        let filePaths = wanted.map(\.1)
        guard let hashes = try? await io.read(url, presenter: presenter, timeout: .seconds(60), { pkg -> [String: String] in
            var out: [String: String] = [:]
            for p in filePaths { if let h = Self.diskHash(pkg, p) { out[p] = h } }
            return out
        }) else { return }
        guard remoteChangesOn, !closed, !closing else { return }
        var actions: [RemoteChangePlan.Action] = []
        for (target, path) in wanted.sorted(by: { "\($0.0)" < "\($1.0)" }) {
            // The manifest may have changed while the hashes were read (a flush): look the path up again.
            guard self.path(of: target) == path else { continue }
            let input: RemoteChangePlan.Input
            switch target {
            case .manifest:
                input = .init(target: target, diskHash: hashes[path], recordedHash: recordedHash(path),
                              hasUnsavedEdits: hasUnsavedChanges)
            case .ink(let id), .objects(let id):
                let state: Bool = if case .ink = target { (states[id] ?? .notLoaded) != .notLoaded }
                    else { (objectStates[id] ?? .notLoaded) != .notLoaded }
                input = .init(target: target, diskHash: hashes[path], recordedHash: recordedHash(path), isLoaded: state,
                              hasUnsavedEdits: staged[id] != nil || stagedObjects[id] != nil)
            }
            let action = RemoteChangePlan.decide(input)
            switch action {
            case .leave(let t): remoteLeft.insert(t)
            case .ignore: break
            default: actions.append(action)
            }
        }
        if !actions.isEmpty { remoteContinuation.yield(RemoteChangeBatch(actions: actions)) }
    }

    /// Reads a page's ink and objects again after a remote change, through the same checks as a load, and returns
    /// the halves that differ from what this session read or wrote. Changes nothing in the package: the caller
    /// shows the result and then calls `adoptRemotePage`, or drops it. Nil when there is nothing to show, the page
    /// has unsaved edits (the save keeps both versions), or a file cannot be read (what is shown stays).
    public func readRemotePage(_ id: PageID) async -> RemotePageRead? {
        while let running = currentFlush { _ = try? await running.value }
        guard !closed, !closing, let page = manifest.page(id), staged[id] == nil, stagedObjects[id] == nil else {
            if manifest.page(id) != nil, staged[id] != nil || stagedObjects[id] != nil { remoteLeft.insert(.ink(id)) }
            return nil
        }
        let inkPath = page.ink
        let objectsPath = Self.objectsPath(of: page)
        let validator = inkValidator
        let support = root?.support
        let notebookID = manifest.id
        guard let probes = try? await io.read(url, presenter: presenter, timeout: .seconds(60), { pkg -> ContentProbes in
            ContentProbes(
                objects: Result { try Self.probeObjects(at: pkg.appending(path: objectsPath), support: support,
                                                        notebookID: notebookID) },
                ink: Result { try Self.probeInk(at: pkg.appending(path: inkPath), validator: validator,
                                                support: support, notebookID: notebookID) })
        }) else { return nil }
        // A stage that arrived during the read wins: nothing is shown over it.
        guard !closed, !closing, let now = manifest.page(id), now.ink == inkPath,
              Self.objectsPath(of: now) == objectsPath, staged[id] == nil, stagedObjects[id] == nil else { return nil }
        var ink: DecodedPage?
        var inkHash: Baseline?
        if case .data(let data, let hash, let decoded)? = try? probes.ink?.get(), baselines[inkPath] != .hash(hash),
           (now.inkContentVersion ?? 0) <= NibFormat.maxPageInkVersion {
            ink = DecodedPage(page: .ink(data), decoded: decoded)
            inkHash = .hash(hash)
        }
        var objects: PageObjects?
        var objectsHash: Baseline?
        var objectsNewer = false
        if case .data(let o, let data)? = try? probes.objects?.get(), o.pageId == id {
            let h = sha256Hex(data)
            if baselines[objectsPath] != .hash(h) {
                objects = o
                objectsHash = .hash(h)
                if case .readOnly = o.access() { objectsNewer = true }
            }
        }
        guard ink != nil || objects != nil else { return nil }
        return RemotePageRead(id: id, ink: ink, objects: objects, inkPath: inkPath, inkHash: inkHash,
                              objectsPath: objectsPath, objectsHash: objectsHash, objectsNewer: objectsNewer)
    }

    /// The editor shows `read` now: later saves of the page compare against its hashes. Refused (false) when the
    /// page was staged since, was removed, or its files moved; the editor then reads the page again.
    @discardableResult
    public func adoptRemotePage(_ read: RemotePageRead) -> Bool {
        guard !closed, let page = manifest.page(read.id), page.ink == read.inkPath,
              Self.objectsPath(of: page) == read.objectsPath,
              staged[read.id] == nil, stagedObjects[read.id] == nil else { return false }
        if let h = read.inkHash {
            baselines[read.inkPath] = h
            states[read.id] = .loaded
            damage[read.id] = nil
            if case .hash(let hash) = h {
                if PageChecksum.isMismatch(expected: page.inkSHA256, actual: hash) { checksumMismatches.insert(read.id) }
                else { checksumMismatches.remove(read.id) }
            }
            if !page.inked, let i = manifest.index(of: read.id) {
                // In memory only: a reload never writes. The other device's manifest says so when it arrives, and a
                // save of this page writes it anyway (first ink of a page).
                manifest.pages[i].inked = true
            }
        }
        if let h = read.objectsHash {
            baselines[read.objectsPath] = h
            objectStates[read.id] = read.objectsNewer ? .newerFormat : .loaded
        }
        return true
    }

    /// The manifest on disk after a remote change, read without taking it (plan C1): the editor checks that no page
    /// takes input, then `adoptRemoteManifest` takes it in save-chain order. Nil when nothing is to be taken: something
    /// is unsaved (the next save merges it, `FlushReport.mergedRemoteManifest`), the notebook is read-only, the file
    /// is what this session read or wrote, or it cannot be read, is another notebook or needs a newer Nib.
    public func readRemoteManifest() async -> RemoteManifestRead? {
        while let running = currentFlush { _ = try? await running.value }
        guard canTakeRemoteManifest else { return nil }
        guard let data = try? await io.read(url, presenter: presenter, timeout: .seconds(60), { pkg -> Data in
            try Self.readFile(pkg.appending(path: NibFormat.manifestFileName))
        }), !data.isEmpty else { return nil }
        guard canTakeRemoteManifest else { return nil }
        let hash = sha256Hex(data)
        guard manifestBaseline != .hash(hash),
              let remote = try? NibJSON.decode(Manifest.self, from: data),
              remote.id == manifest.id else { return nil }
        // A manifest from a newer Nib: the save path makes the notebook read-only when it meets it; nothing here.
        if case .readOnly = remote.access() { return nil }
        return RemoteManifestRead(manifest: remote, hash: hash, base: manifestBaseline)
    }

    private var canTakeRemoteManifest: Bool {
        if !closed, !closing, readOnlyReason == nil, !recoveryPending, !hasUnsavedChanges { return true }
        if hasUnsavedChanges { remoteLeft.insert(.manifest) }
        return false
    }

    /// Takes a manifest `readRemoteManifest` returned as this session's: page list, order, sizes, paper, title,
    /// bookmarks, labels, outline. Refused (nil) when something became unsaved since, or the manifest this session
    /// holds is no longer the one the read started from (a save wrote or merged meanwhile); the next save merges it
    /// then. Returns the manifest now held.
    public func adoptRemoteManifest(_ read: RemoteManifestRead) -> Manifest? {
        guard canTakeRemoteManifest, manifestBaseline == read.base else { return nil }
        let before = Dictionary(manifest.pages.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        manifest = read.manifest
        if checksumsPending {
            // Checksums of ink this session wrote that no manifest on disk has yet stay: the file on
            // disk is still ours unless another device changed it, and then `adoptRemotePage` puts its hash here.
            for i in manifest.pages.indices {
                let page = manifest.pages[i]
                if let old = before[page.id], old.ink == page.ink, case .hash(let h)? = baselines[page.ink],
                   old.inkSHA256 == h, page.inkSHA256 != h {
                    manifest.pages[i].inkSHA256 = h
                }
            }
        }
        manifest.outline = manifest.validOutline
        manifestBaseline = .hash(read.hash)
        let now = Set(manifest.pages.map(\.id))
        for (id, old) in before where !now.contains(id) {
            states[id] = nil
            objectStates[id] = nil
            baselines[old.ink] = nil
            baselines[Self.objectsPath(of: old)] = nil
        }
        for page in manifest.pages where before[page.id] == nil {
            states[page.id] = .notLoaded
            objectStates[page.id] = .notLoaded
        }
        for page in manifest.pages where (page.inkContentVersion ?? 0) > NibFormat.maxPageInkVersion {
            states[page.id] = .newerInk
        }
        publishStatus()
        return manifest
    }

    /// `readRemoteManifest` and `adoptRemoteManifest` in one step, for callers without input to check (tests).
    /// Returns true when the manifest changed.
    public func reloadManifest() async -> Bool {
        guard let read = await readRemoteManifest() else { return false }
        return adoptRemoteManifest(read) != nil
    }

    /// One page's staged files. Ink and objects are compared and written together: if either changed
    /// on disk, both of our halves go to one conflict page.
    struct PlannedPage: Sendable {
        var id: PageID
        /// Ink path (also names the conflict copy).
        var path: String
        var data: Data?
        var generation: UInt64
        var baseline: Baseline
        var objectsPath: String
        var objects: PageObjects?
        var objectsData: Data?
        var objectsGeneration: UInt64
        var objectsBaseline: Baseline
    }

    struct PlannedRemoval: Sendable {
        var id: PageID
        var paths: [String]
    }

    struct FlushPlan: Sendable {
        var pages: [PlannedPage]
        var removals: [PlannedRemoval]
        var manifest: Manifest
        var writeManifest: Bool
        var manifestBaseline: Baseline
        var localAdded: Set<PageID>
        var localRemoved: Set<PageID>
        var metadataEdited: Bool
        var outlineEdited: Bool
        var bookmarks: [PageID: Bool]
        var labels: [PageID: String] = [:]
    }

    struct Written: Sendable {
        var id: PageID; var path: String; var hash: String; var generation: UInt64; var isObjects = false
    }
    struct Conflicted: Sendable {
        var copy: ConflictCopy
        var generation: UInt64?
        var objectsGeneration: UInt64?
        /// The copy has an ink file / an objects file.
        var copyInked: Bool
        var copyObjectsPath: String?
    }

    struct FlushOutcome: Sendable {
        var written: [Written] = []
        var conflicts: [Conflicted] = []
        var removed: [PageID] = []
        var manifest: Manifest?
        var manifestHash: String?
        var merged = false
        /// The manifest on disk was decoded (skipped when it is the one we wrote).
        var manifestDecoded = false
        /// Page ink files written (not conflict copies) and the time spent writing them, for `FlushTiming`.
        var inkFiles = 0
        var inkWriteMs = 0.0
        /// How `manifest.prev.json` was written, nil when it was not.
        var previousManifest: PackageIO.CopyMethod?
        var remoteNeedsNewerReader: ReadOnlyReason?
        var error: StoreError?
        var otherError: String?
    }

    private func performFlush(encodePriority: TaskPriority) async throws -> FlushReport {
        try checkOpen()
        let hasPageWork = !staged.isEmpty || !stagedObjects.isEmpty || !pendingRemovals.isEmpty
        // Closing with checksums that only the in-memory manifest has: write them now.
        let checksumsOnly = checksumsPending && closing
        guard hasPageWork || manifestDirty || checksumsOnly else {
            // A failed encode on a read (`loadPage`, `salvage`) that left nothing to save is still reported.
            if let failure = inkEncodeFailure {
                inkEncodeFailure = nil
                throw failure
            }
            return .empty
        }
        if isReadOnly { throw StoreError.readOnly(readOnlyReason) }
        let flushStart = ContinuousClock.now
        var timing = FlushTiming()
        timing.autosave = encodePriority != .userInitiated

        if !snapshotTaken, let snapshots {
            snapshotTaken = true
            do {
                _ = try await snapshots.take(url, notebookID: manifest.id, reason: .sessionStart, presenter: presenter)
            } catch {
                // The save goes ahead without its safety copy; the editor shows this once.
                snapshotError = (error as? StoreError) ?? .coordinationFailed(String(describing: error))
                publishStatus()
            }
        }

        // Encode every deferred stage once, off the actor, so loads and new stages are not
        // blocked meanwhile. A page staged again during the encode keeps its newer stage for the next flush;
        // this flush writes the generation it encoded (as a stage arriving during the write always did).
        timing.snapshotMs = Self.ms(since: flushStart)
        let encodeStart = ContinuousClock.now
        var superseded: [PageID: (data: Data, generation: UInt64)] = [:]
        let deferred = staged.compactMap { id, s -> DeferredEncode? in
            guard case .deferred(let encode) = s.payload else { return nil }
            return DeferredEncode(id: id, generation: s.generation, encode: encode)
        }.sorted { $0.id < $1.id }
        if !deferred.isEmpty {
            inkEncodes += deferred.count
            let encoded = await Task.detached(priority: encodePriority) {
                deferred.map { (id: $0.id, generation: $0.generation, bytes: $0.encode()) }
            }.value
            try checkOpen()
            for e in encoded {
                guard let s = staged[e.id] else { continue }
                if s.generation == e.generation {
                    // Only a still-deferred stage takes the bytes (`loadPage` may have encoded it meanwhile).
                    if case .deferred = s.payload { _ = settle(e.id, generation: e.generation, bytes: e.bytes) }
                } else if !e.bytes.isEmpty {
                    superseded[e.id] = (e.bytes, e.generation)
                }
            }
        }

        timing.encodeMs = Self.ms(since: encodeStart)
        timing.deferredEncodes = deferred.count
        // Plan: a snapshot of the dirty state. Edits made while the write runs stay dirty.
        let editsAtStart = manifestEdits
        let metadataAtStart = metadataEdits
        let outlineAtStart = outlineEdits
        var writeManifest = manifestDirty || (recoveryPending && hasPageWork)
        if !staged.isEmpty || checksumsPending,
           closing || ContinuousClock.now - lastManifestWrite >= Self.checksumInterval {
            // The ink written now carries its checksum into the manifest (written last, as always).
            writeManifest = true
        }
        var pages: [PlannedPage] = []
        for id in Set(staged.keys).union(stagedObjects.keys).sorted() {
            guard let page = manifest.page(id) ?? pendingRemovals[id] else {
                staged[id] = nil
                stagedObjects[id] = nil
                continue
            }
            // The newest staged bytes; a stage still deferred (arrived during the encode) waits for the next
            // flush, and this one writes the generation encoded above, if any.
            var s: (data: Data, generation: UInt64)?
            switch staged[id]?.payload {
            case .data(let d)?: s = (d, staged[id]!.generation)
            case .deferred?: s = superseded[id]
            case nil: s = nil
            }
            let o = stagedObjects[id]
            let objectsPath = Self.objectsPath(of: page)
            pages.append(PlannedPage(id: id, path: page.ink, data: s?.data, generation: s?.generation ?? 0,
                                     baseline: baselines[page.ink] ?? .unknown,
                                     objectsPath: objectsPath, objects: o?.objects, objectsData: o?.data,
                                     objectsGeneration: o?.generation ?? 0,
                                     objectsBaseline: baselines[objectsPath] ?? .unknown))
            if s != nil, let i = manifest.index(of: id), !manifest.pages[i].inked {
                // First ink of the page: the manifest must say so, written after the ink.
                manifest.pages[i].inked = true
                manifestDirty = true
                writeManifest = true
            }
            if o != nil, let i = manifest.index(of: id), manifest.pages[i].objects == nil {
                // First objects file: the pointer is set in the written manifest once the file is there.
                writeManifest = true
            }
        }
        let removals = pendingRemovals.values.sorted { $0.id < $1.id }.map { page in
            PlannedRemoval(id: page.id, paths: [page.ink, Self.objectsPath(of: page)])
        }
        let plan = FlushPlan(pages: pages, removals: removals, manifest: manifest, writeManifest: writeManifest,
                             manifestBaseline: manifestBaseline, localAdded: localAdded, localRemoved: localRemoved,
                             metadataEdited: metadataEdits != flushedMetadataEdits,
                             outlineEdited: outlineEdits != flushedOutlineEdits, bookmarks: pendingBookmarks,
                             labels: pendingLabels)

        let io = self.io
        let writeStart = ContinuousClock.now
        let outcome = try await io.write(url, options: .forMerging, presenter: presenter) { u in
            NotebookPackage.execute(plan, in: u, io: io)
        }
        timing.writeMs = Self.ms(since: writeStart)
        let report = try apply(outcome, plan: plan, editsAtStart: editsAtStart, metadataAtStart: metadataAtStart,
                               outlineAtStart: outlineAtStart)
        if let observer = Self.flushTimingObserver {
            timing.totalMs = Self.ms(since: flushStart)
            timing.bytes = pages.reduce(0) { $0 + ($1.data?.count ?? 0) + ($1.objectsData?.count ?? 0) }
            timing.pages = report.writtenPages.count
            timing.removed = report.removedPages.count
            timing.manifest = report.manifestWritten
            timing.inkFiles = outcome.inkFiles
            timing.inkWriteMs = outcome.inkWriteMs
            timing.inkBytes = pages.reduce(0) { $0 + ($1.data?.count ?? 0) }
            observer(timing)
        }
        // Everything else is saved; now report the failed encode, once.
        if let failure = inkEncodeFailure {
            inkEncodeFailure = nil
            throw failure
        }
        return report
    }

    private static func ms(since start: ContinuousClock.Instant) -> Double {
        let d = ContinuousClock.now - start
        return Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
    }

    /// Runs on the IO queue inside one coordinated write of the package. Never throws, so partial
    /// progress (files already written) is always reported back and baselines stay true.
    static func execute(_ plan: FlushPlan, in pkg: URL, io: PackageIO) -> FlushOutcome {
        var out = FlushOutcome()
        let fm = FileManager.default
        func state(of file: URL) -> Baseline {
            if fm.fileExists(atPath: file.path) {
                guard let d = try? Self.readFile(file) else { return .unknown }
                return .hash(sha256Hex(d))
            }
            let ph = file.deletingLastPathComponent().appending(path: Placeholder.name(for: file.lastPathComponent))
            return fm.fileExists(atPath: ph.path) ? .unknown : .absent
        }
        // Never recreate a package that moved or was deleted: `createDirectory` below would bring back
        // a partial ghost with the same manifest id at the old path.
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: pkg.path, isDirectory: &isDir), isDir.boolValue else {
            out.error = .packageMissing(pkg.lastPathComponent)
            return out
        }
        func ok(_ disk: Baseline?, ours: String, baseline: Baseline) -> Bool {
            guard let disk else { return true }
            return disk == .hash(ours) || (disk == baseline && disk != .unknown)
        }
        func write(_ data: Data, _ rel: String) throws {
            let target = try containedFile(rel, in: pkg)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try io.writeFile(data, to: target)
        }
        do {
            // 1. Ink, then objects, compare-and-swap against the baselines.
            for p in plan.pages {
                let inkOurs = p.data.map(sha256Hex)
                let objOurs = p.objectsData.map(sha256Hex)
                let inkDisk = p.data == nil ? nil : state(of: pkg.appending(path: p.path))
                let objDisk = p.objectsData == nil ? nil : state(of: pkg.appending(path: p.objectsPath))
                let inkOK = inkOurs.map { ok(inkDisk, ours: $0, baseline: p.baseline) } ?? true
                let objOK = objOurs.map { ok(objDisk, ours: $0, baseline: p.objectsBaseline) } ?? true
                if inkOK && objOK {
                    if let data = p.data, let hash = inkOurs {
                        // Already on disk when an earlier flush wrote it before failing later.
                        if inkDisk != .hash(hash) {
                            let start = ContinuousClock.now
                            try write(data, p.path)
                            out.inkWriteMs += Self.ms(since: start)
                            out.inkFiles += 1
                        }
                        out.written.append(Written(id: p.id, path: p.path, hash: hash, generation: p.generation))
                    }
                    if let data = p.objectsData, let hash = objOurs {
                        if objDisk != .hash(hash) { try write(data, p.objectsPath) }
                        out.written.append(Written(id: p.id, path: p.objectsPath, hash: hash,
                                                   generation: p.objectsGeneration, isObjects: true))
                    }
                    continue
                }
                // Changed elsewhere: keep theirs, save our version of the whole page beside it as a new
                // page. Halves we did not change come from disk, so the copy is a complete page.
                var copyPath = ManifestMerge.conflictPath(forInk: p.path, tag: randomHex8())
                func taken(_ path: String) -> Bool {
                    let id = ManifestMerge.pageID(forInkFile: (path as NSString).lastPathComponent)
                    return fm.fileExists(atPath: pkg.appending(path: path).path)
                        || fm.fileExists(atPath: pkg.appending(path: Page.objectsPath(for: id)).path)
                }
                while taken(copyPath) { copyPath = ManifestMerge.conflictPath(forInk: p.path, tag: randomHex8()) }
                let copyID = ManifestMerge.pageID(forInkFile: (copyPath as NSString).lastPathComponent)
                var copyInked = false
                if let data = p.data {
                    try write(data, copyPath)
                    copyInked = true
                } else if let disk = try? Self.readFile(pkg.appending(path: p.path)), !disk.isEmpty {
                    try write(disk, copyPath)
                    copyInked = true
                }
                var copyObjects: PageObjects? = p.objects
                if copyObjects == nil, let disk = try? Self.readFile(pkg.appending(path: p.objectsPath)) {
                    copyObjects = try? NibJSON.decode(PageObjects.self, from: disk)
                }
                var copyObjectsPath: String?
                if var objects = copyObjects {
                    objects.pageId = copyID
                    for l in objects.layers.indices {
                        for k in objects.layers[l].items.indices {
                            if case .ink(var item) = objects.layers[l].items[k], item.src == p.path {
                                item.src = copyPath
                                objects.layers[l].items[k] = .ink(item)
                            }
                        }
                    }
                    let rel = Page.objectsPath(for: copyID)
                    try write(try NibJSON.encode(objects), rel)
                    copyObjectsPath = rel
                }
                out.conflicts.append(Conflicted(copy: ConflictCopy(original: p.id, copy: copyID, path: copyPath),
                                                generation: p.data == nil ? nil : p.generation,
                                                objectsGeneration: p.objectsData == nil ? nil : p.objectsGeneration,
                                                copyInked: copyInked, copyObjectsPath: copyObjectsPath))
            }

            // 2. Removed pages: ink and objects move to removed/ (never deleted).
            for r in plan.removals {
                for rel in r.paths {
                    // A path that leads out of the package (a hand-made manifest) is never moved: the page still
                    // goes from the manifest, and whatever the path named stays where it is.
                    guard let src = ContainedPath.url(rel, in: pkg) else { continue }
                    guard fm.fileExists(atPath: src.path) else { continue }
                    let folder = try containedFile(NibFormat.removedFolder, in: pkg)
                    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                    let ext = src.pathExtension
                    let dst = uniqueURL(in: folder, stem: src.deletingPathExtension().lastPathComponent,
                                        ext: ext.isEmpty ? nil : ext, separator: "-")
                    try fm.moveItem(at: src, to: dst)
                }
                out.removed.append(r.id)
            }

            // 3. Manifest last.
            guard plan.writeManifest || !out.conflicts.isEmpty else { return out }
            var final = plan.manifest
            for c in out.conflicts { insertConflict(c, into: &final, plan: plan) }
            // Objects pointers for files that exist now.
            for w in out.written where w.isObjects {
                if let i = final.index(of: w.id), final.pages[i].objects == nil { final.pages[i].objects = w.path }
            }
            // Checksums of the ink files written by this flush.
            for w in out.written where !w.isObjects {
                if let i = final.index(of: w.id), final.pages[i].ink == w.path { final.pages[i].inkSHA256 = w.hash }
            }
            let manifestURL = pkg.appending(path: NibFormat.manifestFileName)
            let current = try? Self.readFile(manifestURL)
            let currentState: Baseline = current.map { .hash(sha256Hex($0)) } ?? state(of: manifestURL)
            // The manifest we wrote, or decoded at open, is known valid and needs no merge: no
            // decode. A baseline is a hash only for bytes that decode (create, flush, `open`).
            let ours = current != nil && currentState == plan.manifestBaseline
            var currentManifest: Manifest?
            if !ours, let current {
                out.manifestDecoded = true
                // Another writer's manifest from before the cover page gets the same cover page ours has.
                currentManifest = (try? NibJSON.decode(Manifest.self, from: current))?.withCoverPage
            }
            if currentState != plan.manifestBaseline, let remote = currentManifest {
                if case .readOnly(let reason) = remote.access() {
                    // Another device upgraded the notebook. Our ink is saved and comes back as pages there.
                    out.remoteNeedsNewerReader = reason
                    return out
                }
                let added = plan.localAdded.union(out.conflicts.map(\.copy.copy))
                final = ManifestMerge.merge(local: final, remote: remote, localAdded: added,
                                            localRemoved: plan.localRemoved,
                                            localMetadataEdited: plan.metadataEdited,
                                            localOutlineEdited: plan.outlineEdited,
                                            localBookmarks: plan.bookmarks, localLabels: plan.labels)
                final.syncCoverWithFirstPage()
                out.merged = true
            }
            let data = try NibJSON.encode(final)
            if let current, ours || currentManifest != nil {
                // An APFS clone of the manifest just read, or its bytes written again.
                out.previousManifest = try io.writeCopy(current, of: manifestURL,
                                                        to: pkg.appending(path: NibFormat.previousManifestFileName))
            }
            try io.writeFile(data, to: manifestURL)
            out.manifest = final
            out.manifestHash = sha256Hex(data)
        } catch let error as StoreError {
            out.error = error
        } catch {
            out.otherError = String(describing: error)
        }
        return out
    }

    /// Lists a conflict copy after its original, with `inked` and `objects` saying which files it has.
    static func insertConflict(_ c: Conflicted, into m: inout Manifest, plan: FlushPlan) {
        let original = plan.pages.first { $0.id == c.copy.original }?.path ?? Page.inkPath(for: c.copy.original)
        ManifestMerge.insertConflictCopy(&m, copyID: c.copy.copy, copyPath: c.copy.path, originalPath: original)
        if let i = m.index(of: c.copy.copy) {
            m.pages[i].inked = c.copyInked
            m.pages[i].objects = c.copyObjectsPath
        }
    }

    private func apply(_ out: FlushOutcome, plan: FlushPlan, editsAtStart: UInt64,
                       metadataAtStart: UInt64, outlineAtStart: UInt64) throws -> FlushReport {
        var report = FlushReport()
        for w in out.written {
            baselines[w.path] = .hash(w.hash)
            if !w.isObjects, let i = manifest.index(of: w.id), manifest.pages[i].ink == w.path,
               manifest.pages[i].inkSHA256 != w.hash {
                // In memory now, on disk with the next manifest write.
                manifest.pages[i].inkSHA256 = w.hash
                if out.manifest == nil { checksumsPending = true }
            }
            if w.isObjects {
                if stagedObjects[w.id]?.generation == w.generation { stagedObjects[w.id] = nil }
                if objectStates[w.id] == .absent { objectStates[w.id] = .loaded }
            } else {
                if staged[w.id]?.generation == w.generation { staged[w.id] = nil }
                if states[w.id] == .blank { states[w.id] = .loaded }
            }
            if !report.writtenPages.contains(w.id) { report.writtenPages.append(w.id) }
        }
        for c in out.conflicts {
            let o = c.copy.original
            if let g = c.generation, staged[o]?.generation == g { staged[o] = nil }
            if let g = c.objectsGeneration, stagedObjects[o]?.generation == g { stagedObjects[o] = nil }
            if states[o] != nil { states[o] = .needsReload }
            if objectStates[o] != nil { objectStates[o] = .needsReload }
            states[c.copy.copy] = .notLoaded
            objectStates[c.copy.copy] = .notLoaded
            report.conflicts.append(c.copy)
            updatesContinuation.yield(.conflictCopy(original: c.copy.original, copy: c.copy.copy))
        }
        for id in out.removed {
            if let page = pendingRemovals.removeValue(forKey: id) {
                baselines[page.ink] = nil
                baselines[Self.objectsPath(of: page)] = nil
            }
            if manifest.page(id) == nil { staged[id] = nil }
            report.removedPages.append(id)
        }
        if let reason = out.remoteNeedsNewerReader {
            readOnlyReason = reason
            autosaveTask?.cancel()
            autosaveTask = nil
        }
        if let final = out.manifest, let hash = out.manifestHash {
            manifestBaseline = .hash(hash)
            lastManifestWrite = .now
            checksumsPending = false
            recoveryPending = false
            report.manifestWritten = true
            report.mergedRemoteManifest = out.merged
            // Bookmark flags written by this flush are settled; ones changed since stay pending.
            let bookmarksSince = pendingBookmarks.filter { plan.bookmarks[$0.key] != $0.value }
            let labelsSince = pendingLabels.filter { plan.labels[$0.key] != $0.value }
            if manifestEdits == editsAtStart {
                manifest = final
                manifestDirty = false
                localAdded = []
                localRemoved = []
                pendingBookmarks = [:]
                pendingLabels = [:]
            } else {
                // Edits arrived while the write ran: keep them on top of what was written.
                let addedSince = localAdded.subtracting(plan.localAdded)
                let removedSince = localRemoved.subtracting(plan.localRemoved)
                manifest = ManifestMerge.merge(local: manifest, remote: final, localAdded: addedSince,
                                               localRemoved: removedSince,
                                               localMetadataEdited: metadataEdits != metadataAtStart,
                                               localOutlineEdited: outlineEdits != outlineAtStart,
                                               localBookmarks: bookmarksSince, localLabels: labelsSince)
                localAdded = addedSince
                localRemoved = removedSince
                pendingBookmarks = bookmarksSince
                pendingLabels = labelsSince
                manifestDirty = true
            }
            flushedMetadataEdits = metadataAtStart
            flushedOutlineEdits = outlineAtStart
            for page in manifest.pages where states[page.id] == nil { states[page.id] = .notLoaded }
        } else if !out.conflicts.isEmpty {
            // Conflict files are on disk but the manifest was not written: list them in memory
            // so the next flush writes them (they would also come back as orphans on open).
            for c in out.conflicts {
                Self.insertConflict(c, into: &manifest, plan: plan)
                localAdded.insert(c.copy.copy)
            }
            markManifestEdited()
        }
        if remoteChangesOn {
            // A merged manifest has pages and settings from elsewhere the editor has not shown yet (plan C1).
            if out.merged { remoteContinuation.yield(RemoteChangeBatch(actions: [.reloadManifest])) }
            // Files left alone because they had unsaved edits: look again now that those are written.
            if !remoteLeft.isEmpty {
                remoteLeft = []
                noteRemoteChange(.package)
            }
        }
        if case .packageMissing = out.error { packageMissing = true } else { packageMissing = false }
        if let error = out.error { throw error }
        if let other = out.otherError { throw StoreError.coordinationFailed(other) }
        if let reason = out.remoteNeedsNewerReader { throw StoreError.readOnly(reason) }
        if hasUnsavedChanges { scheduleAutosave() }
        return report
    }

    // MARK: Autosave

    private func scheduleAutosave() {
        defer { publishStatus() }
        guard let policy = autosave, !closed, !closing else { return }
        let now = ContinuousClock.now
        let first = firstUnsavedStage ?? now
        firstUnsavedStage = first
        let deadline = min(now + policy.debounce, first + policy.maxDelay)
        autosaveTask?.cancel()
        retryScheduled = false
        // Strong on purpose: a package with unsaved work stays alive until its autosave ran, even when
        // the editor dropped it without close(). The task ends after one flush, which breaks the cycle.
        autosaveTask = Task {
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard !Task.isCancelled else { return }
            await self.runAutosave()
        }
    }

    /// After a failed save: try again with backoff while unsaved changes exist. A new stage
    /// replaces a pending retry with the normal debounce.
    private func scheduleRetry() {
        guard let policy = autosave, !closed, !closing, !isReadOnly, hasUnsavedChanges else { return }
        let delay = policy.retryDelays[min(max(failedAttempts - 1, 0), policy.retryDelays.count - 1)]
        autosaveTask?.cancel()
        retryScheduled = true
        // Strong, as in `scheduleAutosave`: the package lives while it keeps retrying unsaved work.
        autosaveTask = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self.runAutosave()
        }
    }

    private func runAutosave() async {
        autosaveTask = nil
        firstUnsavedStage = nil
        retryScheduled = false
        guard !closed, !isReadOnly else { return publishStatus() }
        // Failures are recorded in `lastSaveError` and `saveStatus` and retried by `flush`. An autosave encodes
        // at medium, the priority the session's save chain encoded at before deferred encoding: on a loaded
        // Mac a utility encode took 3.4 s of wall time for 0.1 s of CPU, which would widen what a crash
        // can lose. Lowering it waits for a device trace.
        _ = try? await flush(encodePriority: .medium)
    }

    // MARK: Status

    private func currentStatus() -> SaveStatus {
        let dirty = hasUnsavedChanges
        let state: SaveStatus.State
        if closed {
            state = .closed
        } else if closing {
            state = .closing
        } else if packageMissing {
            state = .packageMissing
        } else if let reason = readOnlyReason {
            state = .readOnly(reason)
        } else if currentFlush != nil {
            state = .saving
        } else if let error = lastSaveError, dirty {
            state = .failed(error, retrying: retryScheduled)
        } else if dirty {
            state = .pending
        } else {
            state = .saved
        }
        return SaveStatus(state: state, hasUnsavedChanges: dirty, snapshotError: snapshotError, url: url)
    }

    private func publishStatus() {
        let next = currentStatus()
        guard next != saveStatus else { return }
        saveStatus = next
        statusContinuation.yield(next)
        if case .closed = next.state { statusContinuation.finish() }
    }

    // MARK: Helpers

    private func markManifestEdited() {
        // `cover` follows page 1 (deleted, moved or re-templated cover page; a page moved to the front).
        if manifest.syncCoverWithFirstPage() { metadataEdits &+= 1 }
        manifestDirty = true
        manifestEdits &+= 1
    }

    private func markMetadataEdited() {
        manifest.modifiedAt = .nibNow()
        metadataEdits &+= 1
        markManifestEdited()
        scheduleAutosave()
    }

    private func checkOpen() throws {
        if closed { throw StoreError.closed }
    }

    func checkWritable() throws {
        try checkOpen()
        if closing { throw StoreError.closing }
        if let reason = readOnlyReason { throw StoreError.readOnly(reason) }
    }
}

/// What `NotebookPackage.stopSaving` did.
public enum StopSavingResult: Sendable, Equatable {
    /// Closed; `copies` in Recovered on this device; unsaved page changes other than ink were dropped.
    case stopped(copies: [URL], droppedPageChanges: Bool)
    /// A copy could not be written (full disk, no storage root): nothing changed, the package keeps trying to save.
    case notCopied
}
