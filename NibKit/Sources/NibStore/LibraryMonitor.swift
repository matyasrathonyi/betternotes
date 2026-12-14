import Foundation
import NibFormat
import Observation

/// What one NSMetadataItem says about a notebook package. Plain values so the mapping is unit tested.
public struct MetadataSnapshot: Sendable, Hashable {
    public var url: URL
    /// `NSMetadataUbiquitousItemDownloadingStatusKey` raw value.
    public var downloadingStatus: String?
    public var isDownloading: Bool
    public var hasUnresolvedConflicts: Bool
    public var hasDownloadError: Bool
    public var modified: Date?
    /// `NSMetadataUbiquitousItemIsUploadedKey`; a missing value counts as not uploaded (never a false "in iCloud").
    public var isUploaded: Bool
    /// `NSMetadataUbiquitousItemIsUploadingKey`.
    public var isUploading: Bool
    /// `NSMetadataUbiquitousItemUploadingErrorKey` is set.
    public var hasUploadError: Bool

    public init(url: URL, downloadingStatus: String?, isDownloading: Bool = false,
                hasUnresolvedConflicts: Bool = false, hasDownloadError: Bool = false, modified: Date? = nil,
                isUploaded: Bool = false, isUploading: Bool = false, hasUploadError: Bool = false) {
        self.url = url
        self.downloadingStatus = downloadingStatus
        self.isDownloading = isDownloading
        self.hasUnresolvedConflicts = hasUnresolvedConflicts
        self.hasDownloadError = hasDownloadError
        self.modified = modified
        self.isUploaded = isUploaded
        self.isUploading = isUploading
        self.hasUploadError = hasUploadError
    }
}

extension UploadState {
    /// Maps ubiquitous item attributes to an upload state. An error wins (iCloud keeps the item marked
    /// uploading while it retries); then uploaded, then uploading, else waiting.
    public static func from(isUploaded: Bool, isUploading: Bool, hasError: Bool) -> UploadState {
        if hasError { return .error }
        if isUploaded { return .uploaded }
        return isUploading ? .uploading : .waiting
    }
}

/// The one status line under the Storage toggle, from the library's notebooks. Pure, unit tested.
public enum UploadSummary: Sendable, Equatable {
    /// Every notebook iCloud reported is uploaded, and it reported all of them.
    case allUploaded
    /// `count` notebooks are being uploaded or waiting to be.
    case uploading(count: Int)
    /// `count` notebooks failed to upload (shown before any uploading count).
    case failed(count: Int)
    /// `count` notebooks iCloud has not reported yet (just made, or the listing is still gathering).
    case checking(count: Int)

    public static func of(_ states: [UploadState?]) -> UploadSummary {
        var failed = 0, pending = 0, unknown = 0
        for s in states {
            switch s {
            case .error: failed += 1
            case .uploading, .waiting: pending += 1
            case nil: unknown += 1
            case .uploaded: break
            }
        }
        if failed > 0 { return .failed(count: failed) }
        if pending > 0 { return .uploading(count: pending) }
        if unknown > 0 { return .checking(count: unknown) }
        return .allUploaded
    }

    /// "All notebooks are in iCloud", "Uploading 3 notebooks", ...
    public var text: String {
        func n(_ c: Int) -> String { c == 1 ? "1 notebook" : "\(c) notebooks" }
        switch self {
        case .allUploaded: return "All notebooks are in iCloud"
        case .uploading(let c): return "Uploading \(n(c))"
        case .failed(let c): return "\(n(c)) could not be uploaded. iCloud will try again."
        case .checking(let c): return "Checking iCloud for \(n(c))"
        }
    }
}

extension DownloadState {
    /// Maps ubiquitous item attributes to a library state. `stale` can stick (forum 785030), so the
    /// opener still calls `startDownloadingUbiquitousItem` for it.
    public static func from(status: String?, isDownloading: Bool, hasError: Bool) -> DownloadState {
        if hasError { return .error }
        if isDownloading { return .downloading }
        switch status {
        case NSMetadataUbiquitousItemDownloadingStatusCurrent: return .current
        case NSMetadataUbiquitousItemDownloadingStatusDownloaded: return .stale
        case NSMetadataUbiquitousItemDownloadingStatusNotDownloaded: return .notDownloaded
        default: return .notDownloaded
        }
    }
}

/// Library entries for the iCloud listing. Pure, unit tested.
public enum LibraryListing {
    /// Notebooks from metadata items under `documents`, plus the folders their paths imply.
    /// Items outside `documents` (Recently Deleted is in the data scope) are skipped.
    /// Empty folders do not appear in a metadata query of packages; the caller adds them from a
    /// coordinated directory read when it needs them.
    public static func entries(from items: [MetadataSnapshot], documents: URL) -> [LibraryEntry] {
        var out: [String: LibraryEntry] = [:]
        let ext = "." + NibFormat.packageExtension
        let prefix = PathPrefix(documents)
        var rels = items.map { prefix.relativePath(of: $0.url) }
        // Nothing matched by path alone: the paths differ by a link other than /private, so resolve each one.
        if !items.isEmpty, rels.allSatisfy({ $0 == nil }) {
            rels = items.map { relativePath(of: $0.url, in: documents) }
        }
        for (item, rel) in zip(items, rels) {
            guard let rel else { continue }
            let markdown = NibFormat.isMarkdownName(rel)
            guard rel.hasSuffix(ext) || markdown else { continue }
            let parts = rel.split(separator: "/").map(String.init)
            // Skip packages nested inside packages, and anything in a hidden folder (`.obsidian`, `.trash`).
            guard !parts.dropLast().contains(where: { $0.hasSuffix(ext) }), !parts.contains(where: { $0.hasPrefix(".") })
            else { continue }
            var parent = ""
            for name in parts.dropLast() {
                let path = parent.isEmpty ? name : "\(parent)/\(name)"
                if out[path] == nil {
                    out[path] = LibraryEntry(id: documents.appending(path: path, directoryHint: .isDirectory), kind: .folder,
                                             displayName: name, relativePath: path, parentPath: parent,
                                             downloadState: .current, hasConflicts: false, modified: nil)
                }
                parent = path
            }
            let name = parts.last!
            out[rel] = LibraryEntry(id: documents.appending(path: rel, directoryHint: markdown ? .notDirectory : .isDirectory),
                                    kind: .notebook, displayName: LibraryEntry.displayName(of: name), relativePath: rel,
                                    parentPath: parent,
                                    downloadState: .from(status: item.downloadingStatus, isDownloading: item.isDownloading,
                                                         hasError: item.hasDownloadError),
                                    hasConflicts: item.hasUnresolvedConflicts, modified: item.modified,
                                    uploadState: .from(isUploaded: item.isUploaded, isUploading: item.isUploading,
                                                       hasError: item.hasUploadError))
        }
        return out.values.sorted { $0.relativePath < $1.relativePath }
    }

    /// The metadata entries without those at paths the app itself just moved or trashed (`departed`, lowercased paths
    /// relative to Documents) or inside them. The query lists an item for a second or more after it left (batching
    /// interval 1 s, then indexing) and `combine` keeps what either side lists, so the rescan right after a move or a
    /// trash still listed the item and the next one dropped it a second later. Also returns the departed paths the
    /// query still lists; the others have caught up and can be forgotten.
    public static func dropping(departed: Set<String>, from metadata: [LibraryEntry])
        -> (entries: [LibraryEntry], stillListed: Set<String>) {
        guard !departed.isEmpty else { return (metadata, []) }
        var still: Set<String> = []
        let kept = metadata.filter { e in
            var path = e.relativePath.lowercased()
            while true {
                if departed.contains(path) { still.insert(path); return false }
                guard let slash = path.lastIndex(of: "/") else { return true }
                path = String(path[..<slash])
            }
        }
        return (kept, still)
    }

    /// The entries as a rescan sees them: everything but the upload state, which changes several times per
    /// notebook while the system uploads a new library and needs no rescan (a whole-library import used to
    /// reload the library about every second for the length of the upload).
    public static func withoutUploadState(_ entries: [LibraryEntry]) -> [LibraryEntry] {
        entries.map { var e = $0; e.uploadState = nil; return e }
    }

    /// The iCloud library: the metadata query's notebooks (with their download and conflict state)
    /// plus what a coordinated directory walk found. The walk adds empty folders, which a package
    /// query never returns, and notebooks the query has not indexed yet (just created or moved).
    /// Nothing is ever dropped because only one side lists it: an item missing from the walk is
    /// usually a placeholder, missing from the query is usually not indexed yet.
    public static func combine(metadata: [LibraryEntry], scanned: [LibraryEntry]) -> [LibraryEntry] {
        var out: [String: LibraryEntry] = [:]
        for e in scanned { out[e.relativePath.lowercased()] = e }
        for e in metadata {
            let key = e.relativePath.lowercased()
            if e.kind == .folder, let existing = out[key], existing.kind == .folder { continue }
            var merged = e
            if merged.modified == nil { merged.modified = out[key]?.modified }
            out[key] = merged
        }
        return out.values.sorted { $0.relativePath < $1.relativePath }
    }
}

/// The library listing for the session's root.
///
/// iCloud mode: exactly one NSMetadataQuery per process, created and started on the main actor,
/// scopes Documents and Data, predicate on `*.nibnote`, batching interval 1 s, results read inside
/// disableUpdates/enableUpdates. Local mode: a coordinated directory walk (`LibraryScanner`), refreshed
/// on `refresh()`.
///
/// While no window shows the library, metadata batches are not read one by one: `ListingPacer` decides when the stale
/// listing is read (`pacer.pausesWhileHidden` false reads every batch, as before).
///
/// Status: the local path is host-tested. The iCloud path compiles but is untested on device.
@MainActor @Observable
public final class LibraryMonitor {
    public private(set) var entries: [LibraryEntry] = []
    /// Bumped when `entries` change in a way a library rescan must see (items added, removed, renamed, downloaded,
    /// conflicts), not when only an upload state changed: the app rescans on this and applies upload states from
    /// `entries` without a rescan.
    public private(set) var structureRevision = 0
    /// Bumped when the only change beyond upload states is the modified date of documents open in this process
    /// (`openHere`): the app's own saves. The app rescans for these when the library shows, not at once.
    public private(set) var ownDatesRevision = 0
    /// Bumped when a synced favourites file (`FavoritesLog`) was added, changed, downloaded or got a conflict: the app
    /// reads the favourites again. iCloud mode only; the files are not library items.
    public private(set) var favoritesRevision = 0
    @ObservationIgnored private var favoritesSignature: [String] = []
    public private(set) var gather: GatherState = .gathering
    public private(set) var root: StorageRoot?

    /// Called after each read of the query's results: main-thread milliseconds, items, how many are not uploaded yet,
    /// and whether the library was shown. For the app's field counts; nothing in the listing depends on it.
    @ObservationIgnored public var onRead: (@MainActor (_ ms: Double, _ items: Int, _ notUploaded: Int, _ shown: Bool) -> Void)?
    /// Called for each metadata batch left unread while the library is hidden (field counts).
    @ObservationIgnored public var onSkip: (@MainActor () -> Void)?
    /// When batches are read (`ListingPacer`). Set once, before `start`.
    @ObservationIgnored public var pacer = ListingPacer()
    /// The documents open in this process, as `ClosingPackages.key`s: batches that only touch these wait longer while
    /// hidden, and their modified dates alone bump `ownDatesRevision` instead of `structureRevision`. Nil: every
    /// change counts as outside (the older behaviour).
    @ObservationIgnored public var openHere: (@MainActor () -> Set<String>)?
    @ObservationIgnored private var catchUpTimer: Task<Void, Never>?
    /// `ClosingPackages.key` of every listed notebook, made when a batch needs it after `entries` changed.
    @ObservationIgnored private var listedKeys: Set<String>?
    @ObservationIgnored private var catchUpDeadline: ContinuousClock.Instant?
    @ObservationIgnored private var query: NSMetadataQuery?
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private var gatherTimer: Task<Void, Never>?
    @ObservationIgnored private var waiters: [CheckedContinuation<GatherState, Never>] = []
    @ObservationIgnored private let gatherTimeout: Duration

    /// Guards the one-query-per-process rule (a second query started off main crashes on iOS 27, forum 853970).
    private static var queryStarted = false

    public init(gatherTimeout: Duration = .seconds(15)) {
        self.gatherTimeout = gatherTimeout
    }

    public func start(root: StorageRoot) {
        stop()
        self.root = root
        switch root.mode {
        case .local:
            gather = .gathered
            Task { await refresh() }
        case .iCloud:
            startQuery()
        }
    }

    public func stop() {
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers = []
        if let query {
            query.stop()
            LibraryMonitor.queryStarted = false
        }
        query = nil
        cancelCatchUp()
        pacer.didRead(now: .now) // nothing stale is left to read from a stopped query
        gatherTimer?.cancel()
        gatherTimer = nil
        gather = .gathering
    }

    /// Re-reads the listing. In local mode this walks the folder; in iCloud mode it re-reads query results.
    public func refresh() async {
        guard let root else { return }
        switch root.mode {
        case .local:
            publish((try? await LibraryScanner(root: root).scan()) ?? entries)
        case .iCloud:
            readResults()
        }
    }

    /// Some window shows the library (`true`), or none does. Showing it reads a stale listing at once, before this
    /// returns.
    public func setLibraryShown(_ shown: Bool) {
        let action = pacer.setLibraryShown(shown)
        if shown { cancelCatchUp() }
        handle(action)
    }

    /// The listing is wanted now (the app goes to the background, a rescan reads it): a stale listing is read at once,
    /// before this returns. Nothing happens when it is current.
    public func catchUp() {
        handle(pacer.catchUp())
    }

    /// Waits until the first gather finished or `timeout` passed (then `.timedOut`, while still listening).
    public func waitForGather(timeout: Duration? = nil) async -> GatherState {
        if gather != .gathering { return gather }
        let limit = timeout ?? gatherTimeout
        let timer = Task { [weak self] in
            try? await Task.sleep(for: limit)
            guard !Task.isCancelled else { return }
            self?.gatherTimedOut()
        }
        defer { timer.cancel() }
        return await withCheckedContinuation { waiters.append($0) }
    }

    // MARK: iCloud query

    private func startQuery() {
        precondition(!LibraryMonitor.queryStarted, "Only one NSMetadataQuery per process")
        LibraryMonitor.queryStarted = true
        let q = NSMetadataQuery()
        q.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope, NSMetadataQueryUbiquitousDataScope]
        q.predicate = NSPredicate(format: "%K LIKE '*.\(NibFormat.packageExtension)' OR %K LIKE[c] '*.\(NibFormat.markdownExtension)'"
                                  + " OR %K LIKE '*.\(FavoritesLog.fileExtension)'",
                                  NSMetadataItemFSNameKey, NSMetadataItemFSNameKey, NSMetadataItemFSNameKey)
        q.notificationBatchingInterval = 1
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: q, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.didFinishGathering() }
        })
        observers.append(center.addObserver(forName: .NSMetadataQueryDidUpdate, object: q, queue: .main) { [weak self] note in
            // The batch's items are read only while batches are paused (shown, or the old behaviour: read every one).
            let paused = MainActor.assumeIsolated { self?.pacer.isPaused ?? false }
            let batch = paused ? Self.batchItems(note) : BatchItems()
            MainActor.assumeIsolated { self?.didUpdate(batch) }
        })
        query = q
        q.start()
        gatherTimer = Task { [weak self, gatherTimeout] in
            try? await Task.sleep(for: gatherTimeout)
            guard !Task.isCancelled else { return }
            self?.gatherTimedOut()
        }
    }

    private func didFinishGathering() {
        readResults()
        gatherTimer?.cancel()
        setGather(.gathered)
        if let root { ensureFolderMarker(root) }
    }

    private func gatherTimedOut() {
        if gather == .gathering { setGather(.timedOut) }
    }

    private func setGather(_ state: GatherState) {
        gather = state
        let w = waiters
        waiters = []
        for c in w { c.resume(returning: state) }
    }

    /// What a metadata batch's notification lists: counts of added and removed items, the changed items' URLs.
    private struct BatchItems: Sendable {
        var added = 0, removed = 0
        var changed: [URL?]?
    }

    /// Read on the notification's queue (main); only the changed items' URLs are read.
    private nonisolated static func batchItems(_ note: Notification) -> BatchItems {
        let info = note.userInfo
        return BatchItems(added: (info?[NSMetadataQueryUpdateAddedItemsKey] as? [Any])?.count ?? 0,
                          removed: (info?[NSMetadataQueryUpdateRemovedItemsKey] as? [Any])?.count ?? 0,
                          changed: (info?[NSMetadataQueryUpdateChangedItemsKey] as? [Any])?.map {
                              ($0 as? NSMetadataItem)?.value(forAttribute: NSMetadataItemURLKey) as? URL
                          })
    }

    /// A metadata batch: read at once while the library shows, else left for the pacer.
    private func didUpdate(_ batch: BatchItems) {
        guard pacer.isPaused else { readResults(); return }
        let action = pacer.batch(batchKind(batch), now: .now)
        if action != .read { onSkip?() }
        handle(action)
    }

    /// What a batch changed.
    private func batchKind(_ batch: BatchItems) -> ListingPacer.Batch {
        guard let openHere else { return .outside }
        let (added, removed, changed) = (batch.added, batch.removed, batch.changed)
        let open = openHere()
        guard !open.isEmpty else { return .outside }
        if listedKeys == nil {
            listedKeys = Set(entries.lazy.filter { $0.kind == .notebook }.map { ClosingPackages.key($0.url) })
        }
        return ListingPacer.classify(added: added, removed: removed, changed: changed, openHere: open, listed: listedKeys ?? [])
    }

    private func handle(_ action: ListingPacer.Action) {
        switch action {
        case .read: readResults()
        case .wait(let until): armCatchUp(until)
        case .none: break
        }
    }

    /// One timer for the next catch-up read while hidden; an earlier deadline replaces a later one.
    private func armCatchUp(_ deadline: ContinuousClock.Instant) {
        if let current = catchUpDeadline, current <= deadline, catchUpTimer != nil { return }
        catchUpTimer?.cancel()
        catchUpDeadline = deadline
        catchUpTimer = Task { [weak self] in
            try? await Task.sleep(until: deadline, tolerance: .seconds(1), clock: .continuous)
            guard !Task.isCancelled, let self else { return }
            catchUpTimer = nil
            catchUpDeadline = nil
            handle(pacer.due(now: .now))
        }
    }

    private func cancelCatchUp() {
        catchUpTimer?.cancel()
        catchUpTimer = nil
        catchUpDeadline = nil
    }

    private func readResults() {
        guard let query, let root else { return }
        pacer.didRead(now: .now)
        cancelCatchUp()
        let shown = pacer.libraryShown
        let start = ContinuousClock.now
        query.disableUpdates()
        var items: [MetadataSnapshot] = []
        var favorites: [String] = []
        let favoritesSuffix = "." + FavoritesLog.fileExtension
        for i in 0..<query.resultCount {
            guard let item = query.result(at: i) as? NSMetadataItem,
                  let url = item.value(forAttribute: NSMetadataItemURLKey) as? URL else { continue }
            if url.lastPathComponent.hasSuffix(favoritesSuffix) {
                let status = item.value(forAttribute: NSMetadataUbiquitousItemDownloadingStatusKey) as? String ?? ""
                let modified = (item.value(forAttribute: NSMetadataItemFSContentChangeDateKey) as? Date)?.timeIntervalSince1970 ?? 0
                let conflicts = (item.value(forAttribute: NSMetadataUbiquitousItemHasUnresolvedConflictsKey) as? Bool) ?? false
                favorites.append("\(url.path)|\(status)|\(modified)|\(conflicts)")
                continue
            }
            items.append(MetadataSnapshot(
                url: url,
                downloadingStatus: item.value(forAttribute: NSMetadataUbiquitousItemDownloadingStatusKey) as? String,
                isDownloading: (item.value(forAttribute: NSMetadataUbiquitousItemIsDownloadingKey) as? Bool) ?? false,
                hasUnresolvedConflicts: (item.value(forAttribute: NSMetadataUbiquitousItemHasUnresolvedConflictsKey) as? Bool) ?? false,
                hasDownloadError: item.value(forAttribute: NSMetadataUbiquitousItemDownloadingErrorKey) != nil,
                modified: item.value(forAttribute: NSMetadataItemFSContentChangeDateKey) as? Date,
                isUploaded: (item.value(forAttribute: NSMetadataUbiquitousItemIsUploadedKey) as? Bool) ?? false,
                isUploading: (item.value(forAttribute: NSMetadataUbiquitousItemIsUploadingKey) as? Bool) ?? false,
                hasUploadError: item.value(forAttribute: NSMetadataUbiquitousItemUploadingErrorKey) != nil))
        }
        query.enableUpdates()
        publish(LibraryListing.entries(from: items, documents: root.documents))
        favorites.sort()
        if favorites != favoritesSignature {
            favoritesSignature = favorites
            favoritesRevision += 1
        }
        if let onRead {
            let d = ContinuousClock.now - start
            let ms = Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
            onRead(ms, items.count, items.filter { !$0.isUploaded }.count, shown)
        }
    }

    /// Assigns `entries` only when they changed (the query reports every second while anything uploads), and bumps
    /// `structureRevision` only for changes beyond upload states, `ownDatesRevision` when those are only the modified
    /// dates of documents open here.
    func publish(_ next: [LibraryEntry]) {
        guard next != entries else { return }
        let change = LibraryListing.change(from: entries, to: next, openHere: openHere)
        entries = next
        listedKeys = nil
        switch change {
        case .rescan: structureRevision += 1
        case .ownDates: ownDatesRevision += 1
        case .none: break
        }
    }

    /// Creates `Documents/` and the hidden `Documents/.nib` so the folder appears in Files and Finder.
    /// Runs only after the first gather.
    private func ensureFolderMarker(_ root: StorageRoot) {
        let documents = root.documents
        Task.detached(priority: .utility) {
            let marker = documents.appending(path: ".nib")
            let io = PackageIO(label: "nib.marker")
            try? await io.write(marker) { u in
                let fm = FileManager.default
                try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
                if !fm.fileExists(atPath: u.path) { try writeChecked(Data("nib\n".utf8), to: u) }
            }
        }
    }
}
