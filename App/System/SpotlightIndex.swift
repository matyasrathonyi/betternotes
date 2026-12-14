import CoreSpotlight
import CryptoKit
import Foundation
import NibEditing
import NibFormat
import NibSearch
import NibStore
import UniformTypeIdentifiers

/// The library in the system's search (Spotlight on iPhone, iPad and Mac). Every
/// document kind goes in with its text: Markdown notes, documents and Hybrid documents, study sets, notebooks and
/// whiteboards (typed text, outline, PDF text and the handwriting the app recognises), one result per page or board
/// with text, so a result opens that page. What goes in is decided in NibKit (`SystemSearch`); the text comes from
/// library search's own index (`LibrarySearchEngine.systemIndex`), so nothing is read or recognised twice.
///
/// Private by construction: the index is Core Spotlight's on this device (a named index, file protection complete,
/// so it is unreadable while the device is locked); locked documents and the Trash Bin are never in it, and
/// "Index PDF and Handwritten Notes" off leaves handwriting and PDF text out. Nothing of the text is logged. The
/// state file (`spotlight-state.json` in the library's Application Support) holds hashes only.
///
/// Work: a few seconds after the library's list settles, off the main thread, through `WorkScheduler` (it yields to
/// the pen, scrolling, heat and Low Power Mode), `batchSize` items at a time. Only items whose change mark moved are
/// read again; items gone from the list are removed. A missing or older state, or another library, rebuilds.
/// Test libraries (`-NibStorageRoot`, `-NibFakeICloud`, `-NibICloudTestFolder`) are indexed only with
/// `-NibSpotlightTest YES`, in a domain of their own. One sweep runs at a time, never cancelled, each planned
/// against the state the one before it saved, so an older sweep never writes over a later removal.
@MainActor
final class SpotlightIndex: NSObject, CSSearchableIndexDelegate {
    static let shared = SpotlightIndex()

    nonisolated static let indexName = "Betternotes"
    nonisolated static let realBase = "com.matyasrathonyi.nib.library"
    nonisolated static let testBase = "com.matyasrathonyi.nib.testlibrary"
    /// The titles-only domain of older builds (default index); removed once.
    nonisolated static let oldDomain = "com.matyasrathonyi.nib.notebooks"
    /// Changes are gathered this long before Spotlight is updated (a library import changes the list for every item).
    static let settle: Duration = .seconds(5)
    nonisolated static let batchSize = 6

    /// Core Spotlight's index objects are thread-safe (Apple: "you can use the index from any thread").
    nonisolated(unsafe) static let sharedIndex = CSSearchableIndex(name: indexName, protectionClass: .complete)

    /// `-NibSpotlightTest YES`: index a test library (UI tests, launch measurements).
    nonisolated static var indexesTestLibrary: Bool {
        UserDefaults.standard.bool(forKey: "NibSpotlightTest")
    }

    /// Any test library: a forced local root, the fake iCloud container or an iCloud test folder.
    nonisolated static var isTestLibrary: Bool {
        let args = ProcessInfo.processInfo.arguments
        // StorageSession.rootArgument, fakeICloudArgument and testFolderArgument.
        return ["-NibStorageRoot", "-NibFakeICloud", "-NibICloudTestFolder"].contains { args.contains($0) }
    }

    /// The domain this run's records live in.
    nonisolated static var base: String { isTestLibrary ? testBase : realBase }

    /// Set once the titles-only records of older builds are gone (retried every sweep until the delete succeeds).
    nonisolated static let oldDomainGoneKey = "NibSpotlightOldDomainRemoved"

    private var runner: Task<Void, Never>?
    private var pending: Job?

    /// The newest job after `settle`; nil (and the runner ends) when none is waiting.
    private func nextJob() async -> Job? {
        try? await Task.sleep(for: Self.settle)
        guard let job = pending else {
            runner = nil
            return nil
        }
        pending = nil
        return job
    }
    private var watch: Task<Void, Never>?
    private weak var lastStore: LibraryStore?
    private var lastInkAndPDF: Bool?
    /// Keys of the items open in an editor at the last sweep.
    private var openKeys: Set<String> = []

    /// Done items of the last sweep, for UI tests and the perf log (counts only).
    private(set) var lastSweep: (written: Int, removed: Int)?
    /// The last Core Spotlight failure as error domain and code (never content), for the Debug probe.
    nonisolated(unsafe) static var lastFailure: String?
    /// The longest `update` on the main thread so far (ms), for the Debug probe.
    nonisolated(unsafe) static var slowestUpdateMs = 0.0
    /// Where the sweep is (no content), for the Debug probe. Every change is also kept with its time in `stages`.
    nonisolated(unsafe) static var stage = "idle" {
        didSet { note(stage) }
    }
    /// The last stages with seconds since the process started (no content), for the Debug probe.
    nonisolated static var stages: [String] { stagesLock.withLock { stageLines } }
    nonisolated(unsafe) private static var stageLines: [String] = []
    nonisolated private static let stagesLock = NSLock()
    nonisolated private static let processStart = ContinuousClock.now

    nonisolated static func note(_ step: String) {
        let s = (ContinuousClock.now - processStart).components
        let line = String(format: "%.1f ", Double(s.seconds) + Double(s.attoseconds) / 1e18) + step
        stagesLock.withLock {
            stageLines.append(line)
            if stageLines.count > 60 { stageLines.removeFirst(stageLines.count - 60) }
        }
    }

    nonisolated static func failed(_ step: String, _ error: any Error) {
        let e = error as NSError
        lastFailure = "\(step): \(e.domain) \(e.code)"
    }

    /// Called whenever the library was listed again (`LibraryStore.revision`). A sweep reads only change marks, so
    /// it runs every time: an edit that reached the files without changing the list (another device) is caught too.
    func update(_ store: LibraryStore, from caller: String = "listing") {
        let start = ContinuousClock.now
        defer {
            // The main thread's share of Spotlight work (the sweep runs off it): counts and time only.
            let ms = LibraryPerf.milliseconds(since: start)
            Self.slowestUpdateMs = max(Self.slowestUpdateMs, ms)
            LibraryPerf.report("spotlight.update", ms: ms, detail: "items=\(store.items.count)")
        }
        Self.stage = "called from \(caller)"
        guard CSSearchableIndex.isIndexingAvailable() else { Self.stage = "indexing unavailable"; return }
        let test = Self.isTestLibrary
        guard !test || Self.indexesTestLibrary else { Self.stage = "test library not indexed"; return }
        if lastStore == nil {
            Self.sharedIndex.indexDelegate = self
            // Turning "Index PDF and Handwritten Notes" on or off rewrites the index at once.
            NotificationCenter.default.addObserver(forName: EditorPreferences.didChange, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    let shared = SpotlightIndex.shared
                    guard EditorPreferences.current.indexHandwriting != shared.lastInkAndPDF, let store = shared.lastStore
                    else { return }
                    shared.update(store)
                }
            }
        }
        lastStore = store
        let inkAndPDF = EditorPreferences.current.indexHandwriting
        lastInkAndPDF = inkAndPDF
        let open = Self.openKeys(store)
        openKeys = open
        let items = store.items.compactMap { item -> SystemSearch.Item? in
            // Locked documents stay out of Spotlight, as they stay out of library search.
            guard item.isNotebook, item.info?.locked != true, let key = Self.key(item) else { return nil }
            let entry = item.entry
            let folder = (entry.relativePath as NSString).deletingLastPathComponent
            // An item open in an editor is read once it closes (its pages change under the pen; recognising them
            // while writing would compete with the pen): until then it keeps what Spotlight has, or its title.
            return SystemSearch.Item(key: key, url: item.url, kind: entry.isMarkdown ? .markdown : .notebook,
                                     title: item.title, folder: folder, modified: item.modified,
                                     readable: entry.downloadState.isSearchable && !open.contains(key))
        }
        let job = Job(items: items, inkAndPDF: inkAndPDF, engine: store.searchEngine,
                      base: test ? Self.testBase : Self.realBase,
                      identity: (test ? Self.testBase : Self.realBase) + "#" + Self.libraryID(store.root)
                          + (inkAndPDF ? "#ink" : "#no-ink"),
                      stateURL: store.root.support.appending(path: "spotlight-state.json"))
        // One runner: it waits `settle`, takes the newest job, sweeps, and goes on while a newer job came meanwhile.
        // A newer listing never cancels or restarts a sweep (a library that is listed every few seconds would never
        // get one), and sweeps never overlap, so each one plans against the state the one before it saved.
        pending = job
        Self.stage = "scheduled"
        guard runner == nil else { return }
        runner = Task {
            while let job = await self.nextJob() {
                let result = await Task.detached(priority: .utility) { await job.run() }.value
                self.lastSweep = result
            }
        }
        // While something is open, look every few seconds (no disk work) whether it closed, then sweep again.
        watch?.cancel()
        guard !open.isEmpty else { return }
        watch = Task { [weak self, weak store] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled, let self, let store else { return }
                if Self.openKeys(store) != self.openKeys {
                    self.update(store)
                    return
                }
            }
        }
    }

    /// The item's key (`SystemSearch.Item.key`), nil when it has no manifest id yet.
    static func key(_ item: LibraryItem) -> String? {
        item.entry.isMarkdown ? SystemSearch.Item.markdownKey(path: item.entry.relativePath) : item.notebookID
    }

    /// Keys of the items that have a tab in some window.
    static func openKeys(_ store: LibraryStore) -> Set<String> {
        let seams = store.liveSeams
        guard !seams.isEmpty else { return [] }
        var out: Set<String> = []
        for item in store.items where item.isNotebook {
            guard let key = key(item),
                  seams.contains(where: { $0.tabs.tab(notebookID: item.notebookID, path: item.entry.relativePath) != nil })
            else { continue }
            out.insert(key)
        }
        return out
    }

    /// Spotlight lost its index (restore, rebuild): forget what was sent and write everything again. The request is
    /// acknowledged at once; the sweep that follows writes everything.
    nonisolated func searchableIndex(_ searchableIndex: CSSearchableIndex,
                                     reindexAllSearchableItemsWithAcknowledgementHandler handler: @escaping () -> Void) {
        handler()
        Task { @MainActor in SpotlightIndex.shared.reindexAll() }
    }

    nonisolated func searchableIndex(_ searchableIndex: CSSearchableIndex,
                                     reindexSearchableItemsWithIdentifiers identifiers: [String],
                                     acknowledgementHandler handler: @escaping () -> Void) {
        handler()
        Task { @MainActor in SpotlightIndex.shared.reindexAll() }
    }

    private func reindexAll() {
        guard let store = lastStore else { return }
        try? FileManager.default.removeItem(at: store.root.support.appending(path: "spotlight-state.json"))
        update(store)
    }


    /// A hash of the library's location: a library switch (local to iCloud) starts over.
    nonisolated static func libraryID(_ root: StorageRoot) -> String {
        let path = root.documents.standardizedFileURL.path
        return String(SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined().prefix(16))
    }

    // MARK: The sweep

    /// One sweep over the library, off the main thread.
    nonisolated struct Job: Sendable {
        let items: [SystemSearch.Item]
        let inkAndPDF: Bool
        let engine: LibrarySearchEngine
        let base: String
        let identity: String
        let stateURL: URL

        func run() async -> (written: Int, removed: Int) {
            let start = ContinuousClock.now
            SpotlightIndex.stage = "marks"
            let result = await sweep()
            SpotlightIndex.stage = "done \(result.written)/\(result.removed)"
            // Counts only: never a title or text.
            LibraryPerf.report("spotlight.sweep", ms: LibraryPerf.milliseconds(since: start),
                               detail: "items=\(items.count) written=\(result.written) removed=\(result.removed)")
            return result
        }

        private func sweep() async -> (written: Int, removed: Int) {
            let index = SpotlightIndex.sharedIndex
            // Kinds from the packages (a folder test, no manifest read) and the change marks.
            var items = items
            var marks: [String: String] = [:]
            for i in items.indices {
                guard !Task.isCancelled else { return (0, 0) }
                if items[i].kind != .markdown, items[i].readable {
                    items[i].kind = Self.kind(DocumentKind.of(package: items[i].url))
                }
                let change = items[i].readable
                    ? LibrarySearchEngine.changeMark(items[i].url, readsInk: inkAndPDF) : nil
                marks[items[i].key] = SystemSearch.mark(of: items[i], changeMark: change, inkAndPDF: inkAndPDF)
            }
            // The state file and Spotlight agree only while Spotlight still holds the marker written at the last
            // rebuild (the index's client state): an index lost while the app was closed is rebuilt.
            SpotlightIndex.stage = "client state"
            let marker = Data(identity.utf8)
            let held = try? await index.fetchLastClientState()
            let stored = held == marker ? SystemSearch.State.load(stateURL) : nil
            let plan = SystemSearch.plan(items: items, marks: marks, stored: stored, identity: identity)
            if base == SpotlightIndex.realBase { await Self.removeOldDomain() }
            guard !plan.isEmpty else { return (0, 0) }
            var state = plan.rebuild ? SystemSearch.State(identity: identity) : stored ?? SystemSearch.State(identity: identity)
            if plan.rebuild {
                SpotlightIndex.stage = "rebuild"
                do {
                    try await index.deleteSearchableItems(withDomainIdentifiers: [base])
                    try state.save(to: stateURL)
                    index.beginBatch()
                    try await index.endBatch(withClientState: marker)
                } catch {
                    SpotlightIndex.failed("rebuild", error)
                    return (0, 0)
                }
            }
            var removed = 0
            if !plan.removed.isEmpty, !Task.isCancelled {
                let domains = plan.removed.map { "\(base).\($0)" }
                if (try? await index.deleteSearchableItems(withDomainIdentifiers: domains)) != nil {
                    for key in plan.removed { state.items[key] = nil }
                    removed = plan.removed.count
                    try? state.save(to: stateURL)
                }
            }
            // Most recently changed first: what was just written is findable soonest.
            let order = plan.changed.sorted { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }
            var written = 0
            SpotlightIndex.stage = "writing \(order.count)"
            for batch in SystemSearch.batches(order, size: SpotlightIndex.batchSize) {
                guard !Task.isCancelled else { break }
                SpotlightIndex.note("turn wait \(batch.count)")
                let done: [String]? = try? await WorkScheduler.shared.run(.indexing) {
                    await self.write(batch)
                }
                SpotlightIndex.note("batch done \(done?.count ?? -1)")
                guard let done else { break }
                for key in done {
                    let hashed = SystemSearch.hashedKey(key)
                    state.items[hashed] = plan.marks[hashed]
                }
                written += done.count
                try? state.save(to: stateURL)
            }
            return (written, removed)
        }

        /// Writes the records of `batch`; returns the keys written.
        func write(_ batch: [SystemSearch.Item]) async -> [String] {
            let index = SpotlightIndex.sharedIndex
            var records: [SystemSearch.Record] = []
            var keys: [String] = []
            var stale: [String] = []
            SpotlightIndex.note("turn")
            for item in batch {
                guard !Task.isCancelled else { break }
                SpotlightIndex.note("read \(item.kind)")
                // Locked since the list was taken: left out (the next sweep removes what it had).
                guard item.kind == .markdown || !PackageFiles.isLocked(item.url) else { continue }
                var text: NotebookIndex?
                if item.readable {
                    text = try? await engine.systemIndex(for: item.url, handwriting: inkAndPDF)
                    // Unreadable now (damaged, mid-download): its title only, written again when its files change.
                }
                records += SystemSearch.records(for: item, index: text, inkAndPDF: inkAndPDF, base: base)
                keys.append(item.key)
                stale.append(SystemSearch.domain(of: item.key, base: base))
            }
            // A sweep cancelled while it read writes nothing: a newer one has the newer list.
            guard !keys.isEmpty, !Task.isCancelled else { return [] }
            do {
                // Pages that are gone leave no record behind: the item's domain is emptied before it is written.
                SpotlightIndex.note("delete")
                try await index.deleteSearchableItems(withDomainIdentifiers: stale)
                SpotlightIndex.note("index \(records.count)")
                try await index.indexSearchableItems(records.map(Self.searchable))
                return keys
            } catch {
                SpotlightIndex.failed("write", error)
                return []
            }
        }

        /// The titles-only records of older builds, in the default index: removed until a delete succeeds.
        static func removeOldDomain() async {
            guard !UserDefaults.standard.bool(forKey: SpotlightIndex.oldDomainGoneKey) else { return }
            if (try? await CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [SpotlightIndex.oldDomain]))
                != nil {
                UserDefaults.standard.set(true, forKey: SpotlightIndex.oldDomainGoneKey)
            }
        }

        static func kind(_ kind: DocumentKind) -> SystemSearch.Kind {
            switch kind {
            case .whiteboard: .whiteboard
            case .textDocument: .document
            case .studySet: .studySet
            case .markdown: .markdown
            case .notebook, .other: .notebook
            }
        }

        static func searchable(_ record: SystemSearch.Record) -> CSSearchableItem {
            let type: UTType = record.kind == .markdown ? .plainText : .content
            let a = CSSearchableItemAttributeSet(contentType: type)
            a.title = record.title
            a.displayName = record.title
            a.contentDescription = record.subtitle
            a.textContent = record.text
            a.containerTitle = record.container
            a.contentModificationDate = record.modified
            let item = CSSearchableItem(uniqueIdentifier: record.identifier, domainIdentifier: record.domain,
                                        attributeSet: a)
            // Kept until removed: the library is the truth, not a cache that expires.
            item.expirationDate = .distantFuture
            return item
        }
    }
}
