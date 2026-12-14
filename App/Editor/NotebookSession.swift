import Foundation
import UIKit
import Synchronization
import QuartzCore
import NibInk
import NibStroke
import NibFormat
import NibStore
import NibEditing
import NibInkFile
import NibPerf

/// One page as the editor sees it.
struct EditorPage {
    let id: PageID
    var size: Size
    var paper: Paper
    /// Quarter turns clockwise of the paper (Rotate Page); `size` is already the turned size.
    var rotation = 0
    /// The page's ink, nil until it has been read: Nib's own model (`NibDrawing`), exactly
    /// what the page's file holds (`.nibink` decodes straight into it and encodes straight from it).
    var ink: NibDrawing?
    var state: PageState
    /// Text boxes and images; nil until read (or when the objects file could not be read).
    var objects: PageObjects?
    var objectsState: ObjectsState = .notLoaded
    var isLoading = false
    /// The whole notebook is read-only (newer format, recovered manifest).
    var notebookReadOnly = false
    /// The user switched the notebook to Read Only (Editing Mode). Not forced, unlike `notebookReadOnly`.
    var viewOnly = false

    /// A notebook page: `ink` is its model (nil until read).
    init(id: PageID, size: Size, paper: Paper, rotation: Int = 0, ink: NibDrawing?, state: PageState,
         notebookReadOnly: Bool = false, viewOnly: Bool = false) {
        self.id = id
        self.size = size
        self.paper = paper
        self.rotation = rotation
        self.ink = ink
        self.state = state
        self.notebookReadOnly = notebookReadOnly
        self.viewOnly = viewOnly
    }

    var isWritable: Bool { ink != nil && state.isWritable && !notebookReadOnly && !viewOnly }
    /// Objects can be added, moved or edited.
    var objectsWritable: Bool { objects != nil && objectsState.isWritable && !notebookReadOnly && !viewOnly }

    /// A short note shown over pages that cannot be edited.
    var note: String? {
        switch state {
        case .downloading: "Downloading"
        case .unreadable: "This page could not be read"
        case .newerInk: "Needs a newer version of Betternotes"
        case .notLoaded, .blank, .loaded, .needsReload: nil
        }
    }
}

/// The open notebook: page models, the one notebook undo stack, and saving through `NotebookPackage`.
///
/// Saving: every ink change bumps an edit generation and stages the page's
/// data with the package actor, which autosaves 1.5 s after the last change and within 5 s of the
/// first unsaved one. The owner also flushes on scene background and on close.
@MainActor
final class NotebookSession {
    let package: NotebookPackage
    /// The manifest id; stable across renames and moves.
    let notebookID: String
    /// The package path this session was opened at: the key its close registers under (`ClosingPackages`), so an open of
    /// this notebook made while the close runs waits for it.
    let openedURL: URL
    private(set) var title: String
    private(set) var pages: [EditorPage] = []
    private(set) var isReadOnly: Bool
    /// Read Only chosen by the user with Editing Mode (per notebook, remembered by the editor).
    /// `isReadOnly` is the store's forced state (newer format, recovered manifest); both stop edits.
    private(set) var isViewOnly = false
    /// Pages, ink and objects may change.
    var isEditable: Bool { !isReadOnly && !isViewOnly }
    /// The notebook's default paper, for pages added next to a PDF page.
    private(set) var defaultPaper: Paper
    let undoManager = UndoManager()

    /// The page list changed (count, order, sizes).
    var onPagesChanged: (() -> Void)?
    /// One page's drawing or state changed. `reveal` is true when an undo or redo changed it.
    var onPageChanged: ((_ index: Int, _ reveal: Bool) -> Void)?
    /// A page operation the user asked for failed; the message is for the user. Save failures do not
    /// come here: they show in the save badge through `onStatus`.
    var onError: ((String) -> Void)?
    /// The package's save status changed (persistent badge, read-only, closing).
    var onStatus: ((SaveStatus) -> Void)?
    /// The whole notebook became read-only or writable again; every page's `isWritable` changed.
    var onReadOnlyChanged: (() -> Void)?
    /// Something worth a short non-modal note happened (a conflict copy was made).
    var onNotice: ((String) -> Void)?
    private(set) var status: SaveStatus?

    private var generation: UInt64 = 0
    /// Package calls (stages and page operations) run one after another in the order they were
    /// made, so the package's page list follows ours and close can wait for the last one.
    private var chain: Task<Void, Never>?
    /// Bumped on every change that shows in a thumbnail (ink, paper, size).
    private var revisions: [PageID: UInt64] = [:]
    /// Pages that came back under a new id (undo of a delete): older undo steps still find them.
    private var aliases: [PageID: PageID] = [:]
    /// Something was changed in this session (the library thumbnail is rewritten on close).
    private(set) var didEdit = false
    /// Pages this session changed (ink, objects, paper, geometry, added). Their drawings are never
    /// evicted: unsaved edits and undo steps point at them (memory governance).
    private var editedPages = Set<PageID>()
    /// Pages whose look the user changed in this session (ink, objects, paper, geometry, added, undo and
    /// redo). Unlike `editedPages`, loading a page and the automatic ink conversion do not count. Close
    /// re-renders a library thumbnail only for these (`LibraryThumbnailPlan`).
    private(set) var changedPages = Set<PageID>()
    /// The pages that had a library thumbnail when the session opened (first page, bookmarked pages).
    private(set) var thumbnailPagesAtOpen = Set<PageID>()
    /// What the library shows of this notebook, set only by a close that succeeded (after `package.close()`): the
    /// library updates its tile from it before the slide down instead of after its rescan (`LibraryStore.noteClosed`).
    private(set) var closedListing: ClosedListing?
    /// The first page's thumbnail the running close rendered (`writeLibraryThumbnail`), for `closedListing`.
    var closingCover: (page: PageID, image: UIImage)?
    private var updatesTask: Task<Void, Never>?
    private var statusTask: Task<Void, Never>?
    /// Remote changes (plan C1): see `NotebookSession+RemoteChanges.swift`.
    var remoteTask: Task<Void, Never>?
    var remoteRetry: Task<Void, Never>?
    /// Pages changed elsewhere that wait to be read again (a stroke was down, the page was loading).
    var pendingRemote = Set<PageID>()
    /// A page-list change from elsewhere waits for input to end: nil none, false follow the package's manifest
    /// (a save merged one), true read the manifest on disk first.
    var pendingManifestSync: Bool?
    /// Bumped on every change this session makes to a page (`touch` with `changed`), so a page read after a remote
    /// change is shown only when nothing was done to the page since the read was asked for.
    var editMarks: [PageID: UInt64] = [:]
    /// Bumped on every page list change (add, remove, move, paper, size), for the same check on the manifest.
    var pageListMark: UInt64 = 0
    /// The editor says whether a page takes input now (a stroke or erase down, a lift not yet in the model, a
    /// selection or text edit on it). A remote change is never applied then.
    var isPageBusy: ((PageID) -> Bool)?
    /// Undo steps of a page's ink and objects are registered on its own target, so a remote reload can drop them.
    private var undoTargets: [PageID: PageUndoTarget] = [:]
    private(set) var isClosed = false
    /// `close()` started and was not cancelled: page changes are refused, because
    /// the package would refuse to stage them and they would be lost without a word.
    private(set) var isClosing = false

    /// `exclusive`, `allowing`: `NotebookPackage.open` (Keep editors: one writer per notebook, `OpenPackages`).
    static func open(url: URL, root: StorageRoot?, exclusive: Bool = false,
                     allowing: Set<ObjectIdentifier> = []) async throws -> NotebookSession {
        // One live handle per notebook: an earlier close of this notebook still
        // running is waited for first; opened during that close's save, the page could be read before the save wrote it
        // and show without its last strokes. No close running: returns at once.
        // Checked here first, without a suspension: `waitUntilClosed` is a nonisolated async method of NibStore, so calling
        // it at all leaves the main thread and queues the rest of the open behind main-thread work.
        if ClosingPackages.shared.isClosing(url) {
            let gateStart = CFAbsoluteTimeGetCurrent()
            await ClosingPackages.shared.waitUntilClosed(url)
            FieldPerf.wait("closeBeforeOpen", ms: (CFAbsoluteTimeGetCurrent() - gateStart) * 1000, outcome: "closed")
        }
        PagePerfLog.openStarted(url.deletingPathExtension().lastPathComponent)
        let started = CFAbsoluteTimeGetCurrent()
        defer {
            let ms = (CFAbsoluteTimeGetCurrent() - started) * 1000
            PagePerfLog.event("session", String(format: "%@ opened in %.0f ms", url.lastPathComponent, ms),
                          ms: ms, as: "session.open")
        }
        // Field event `sessionOpen`: where an open's time goes, sent also when it fails.
        var steps: [String: Any] = ["icloud": root?.mode == .iCloud ? 1 : 0, "outcome": "failed"]
        if let action = FieldPerf.action { steps["action"] = action }
        var mark = CACurrentMediaTime()
        func step(_ name: String) {
            let now = CACurrentMediaTime()
            steps[name] = ActionTimeline.json((now - mark) * 1000)
            mark = now
        }
        defer {
            steps["totalMs"] = ActionTimeline.json((CFAbsoluteTimeGetCurrent() - started) * 1000)
            FieldPerf.emit("sessionOpen", steps)
        }
        // Keep editors (`exclusive`): the key is reserved before the download and the conflict resolution below, which
        // write into the package too (`OpenPackages`).
        var reservation: OpenPackages.Reservation?
        if exclusive { reservation = try OpenPackages.shared.reserve(url, exclusive: true, allowing: allowing) }
        defer { if let reservation { OpenPackages.shared.endReservation(reservation) } }
        if let root, root.mode == .iCloud {
            // Download on open: ask iCloud for the package, also when it
            // looks stale, and wait for a usable local copy. Then keep every version from another
            // device before anything is written (5.6): conflict pages, a merged manifest or a
            // "(conflict ...)" notebook next to this one.
            steps["cloudBefore"] = CloudDownload.state(of: url).map { "\($0)" } ?? "none"
            let polls = PollCount()
            try await CloudDownload.ensureDownloaded(url) { state in polls.saw(state) }
            let seen = polls.result
            steps["cloudPolls"] = seen.count
            if let first = seen.first { steps["cloudWaited"] = "\(first)" }
            step("cloudMs")
            _ = try? await CloudVersions.resolveConflicts(at: url, root: root)
            step("conflictsMs")
        }
        let package = try await NotebookPackage.open(url, root: root, autosave: autosavePolicy,
                                                     inkValidator: .nibInk, exclusive: exclusive, allowing: allowing,
                                                     reservation: reservation)
        step("packageMs")
        let manifest = await package.manifest
        let readOnly = await package.isReadOnly
        step("manifestMs")
        steps["pages"] = manifest.pages.count
        steps["outcome"] = "open"
        return NotebookSession(package: package, manifest: manifest, readOnly: readOnly, url: url)
    }

    /// The package part of `open`, made off the main thread for a library open (`Prefetch.openAhead`,
    /// `OpenBeforeSlide`): the main thread turns it into the session with `adopt`, at once and exactly once.
    nonisolated struct OpenedPackage: Sendable {
        let package: NotebookPackage
        let manifest: Manifest
        let readOnly: Bool
        let url: URL
    }

    /// `open` without its main-thread part, for a notebook in local storage (an iCloud notebook downloads and resolves
    /// its versions first and opens through `open`). The same package open: one `NotebookPackage` per call.
    /// `validator`: `InkValidator.nibInk`, read on the main actor by the caller (it is the app target's, so reading it
    /// here made the open wait for the main thread). `note`: field log steps (`pkgOpen` the package is open, `pkgRead`
    /// its manifest read back).
    @concurrent
    nonisolated static func openPackage(url: URL, root: StorageRoot?, autosave: AutosavePolicy, validator: InkValidator,
                                        exclusive: Bool = false,
                                        note: @Sendable (String) -> Void = { _ in }) async throws -> OpenedPackage {
        let package = try await NotebookPackage.open(url, root: root, autosave: autosave, inkValidator: validator,
                                                     exclusive: exclusive)
        note("pkgOpen")
        let opened = OpenedPackage(package: package, manifest: await package.manifest,
                                   readOnly: await package.isReadOnly, url: await package.url)
        note("pkgRead")
        return opened
    }

    /// The session of a package `openPackage` opened. Called once per package (`Prefetch.claim`).
    static func adopt(_ opened: OpenedPackage) -> NotebookSession {
        NotebookSession(package: opened.package, manifest: opened.manifest, readOnly: opened.readOnly, url: opened.url)
    }

    /// The standard autosave. DEBUG `-NibAutosaveSeconds <s>` delays it (TabMemoryUITests: ink drawn right before a
    /// tab switch must reach the disk through the close, not through an autosave).
    static var autosavePolicy: AutosavePolicy {
        #if DEBUG
        if let v = LaunchArguments.value("-NibAutosaveSeconds", in: ProcessInfo.processInfo.arguments), let s = Double(v), s > 0 {
            return AutosavePolicy(debounce: .seconds(s), maxDelay: .seconds(s))
        }
        #endif
        return .standard
    }

    private init(package: NotebookPackage, manifest: Manifest, readOnly: Bool, url: URL) {
        self.package = package
        self.notebookID = manifest.id
        self.openedURL = url
        self.title = manifest.title
        self.isReadOnly = readOnly
        self.defaultPaper = manifest.defaults.paper
        undoManager.groupsByEvent = false
        undoManager.levelsOfUndo = 200
        pages = manifest.pages.map(makePage)
        thumbnailPagesAtOpen = Set(LibraryThumbnailPlan.pages(first: manifest.pages.first?.id,
                                                              bookmarked: manifest.bookmarkedPages.map(\.id)))
        updatesTask = Task { [weak self, package] in
            for await update in package.updates {
                await self?.handle(update)
            }
        }
        statusTask = Task { [weak self, package] in
            for await status in package.statusUpdates {
                self?.statusChanged(status)
            }
        }
        startRemoteChanges()
        LiveObjects.add("sessions", self)
        // `OpenPackages`: this session holds its package until it finishes or goes. A session that goes with its
        // package still open (a failed close left saving by autosave) leaves an orphan, which blocks opens and library
        // operations until it closes or the user stops it (`OpenPackages.orphans`).
        OpenPackages.shared.hold(ObjectIdentifier(package), by: ObjectIdentifier(self))
    }

    /// This session as a holder in `OpenPackages`.
    var holderID: ObjectIdentifier { ObjectIdentifier(self) }

    deinit {
        // Last (a deinit may not read stored properties once `self` was used as a value).
        defer { OpenPackages.shared.release(ObjectIdentifier(package), by: ObjectIdentifier(self)) }
        updatesTask?.cancel()
        statusTask?.cancel()
        remoteTask?.cancel()
        remoteRetry?.cancel()
    }

    /// Follows the package's save status. A save can turn the notebook read-only (another device
    /// upgraded it) and `confirmRecovery()` makes it writable again: pages follow at once.
    private func statusChanged(_ status: SaveStatus) {
        self.status = status
        let readOnly: Bool
        switch status.state {
        case .readOnly: readOnly = true
        case .saved, .pending, .saving, .failed: readOnly = false
        case .packageMissing, .closing, .closed: readOnly = isReadOnly
        }
        if readOnly != isReadOnly {
            isReadOnly = readOnly
            for i in pages.indices { pages[i].notebookReadOnly = readOnly }
            onReadOnlyChanged?()
        }
        onStatus?(status)
    }

    private func makePage(_ p: Page) -> EditorPage {
        EditorPage(id: p.id, size: p.size, paper: p.paper, rotation: p.rotation, ink: nil, state: .notLoaded,
                   notebookReadOnly: isReadOnly, viewOnly: isViewOnly)
    }

    /// Editing Mode: Read Only on or off. Every page's `isWritable` follows.
    func setViewOnly(_ on: Bool) {
        guard on != isViewOnly else { return }
        isViewOnly = on
        for i in pages.indices { pages[i].viewOnly = on }
    }

    func index(of id: PageID) -> Int? {
        let id = resolve(id)
        return pages.firstIndex { $0.id == id }
    }

    private func resolve(_ id: PageID) -> PageID {
        var current = id
        var hops = 0
        while let next = aliases[current], hops < 64 { current = next; hops += 1 }
        return current
    }

    /// Thumbnail revision of a page.
    func revision(of id: PageID) -> UInt64 { revisions[id] ?? 0 }

    /// `changed`: false for a load or the ink conversion, which leave the page's look as it was.
    func touch(_ id: PageID, changed: Bool = true) {
        revisions[id, default: 0] &+= 1
        if changed {
            changedPages.insert(id)
            editMarks[id, default: 0] &+= 1
        }
    }

    var strokeCount: Int { pages.reduce(0) { $0 + ($1.ink?.count ?? 0) } }

    // MARK: Loading

    func ensureLoaded(_ index: Int) {
        guard pages.indices.contains(index), pages[index].ink == nil, !pages[index].isLoading else { return }
        let id = pages[index].id
        pages[index].isLoading = true
        startLoad(id)
    }

    /// Page loads running, by page: `loadedDrawing` awaits the one already running instead of polling for it.
    private var loads: [PageID: Task<Void, Never>] = [:]

    private func startLoad(_ id: PageID) {
        let task = Task { await load(id) }
        loads[id] = task
        Task {
            await task.value
            if loads[id] == task { loads[id] = nil }
        }
    }

    private func load(_ id: PageID) async {
        #if DEBUG
        if let wait = EditorTestHooks.slowPageLoad { try? await Task.sleep(for: .seconds(wait)) }
        #endif
        var drawing: NibDrawing?
        let kind = index(of: id).map { PageInkStorage.kind(pages[$0].paper) } ?? "unknown"
        var objects: PageObjects?
        // Ink and objects in one coordinated read, each decoded once, the ink by the
        // package's validator off the main actor.
        let ink: Result<DecodedPage, any Error>
        let objectsState: ObjectsState
        do {
            let content = try await package.loadPageContent(id)
            // Unreadable, downloading or gone: the package recorded the state; objects stay nil.
            objects = try? content.objects.get()
            objectsState = content.objectsState
            ink = content.ink
        } catch {
            objectsState = await package.objectsState(id)
            ink = .failure(error)
        }
        do {
            let loaded = try ink.get()
            switch loaded.page {
            case .blank:
                drawing = NibDrawing()
            case .ink(let data):
                if let decoded = loaded.decoded as? LoadedPageInk {
                    drawing = decoded.page.model
                    PageInkStorage.loaded(decoded.page, bytes: decoded.bytes, decodeMs: decoded.decodeMs, kind: kind,
                                          source: "file")
                } else if let decoded = await Task.detached(priority: .userInitiated, operation: { () -> LoadedPageInk? in
                    let start = CFAbsoluteTimeGetCurrent()
                    guard let page = try? PageInk.decode(data) else { return nil }
                    return LoadedPageInk(page: page, decodeMs: (CFAbsoluteTimeGetCurrent() - start) * 1000,
                                         bytes: data.count)
                }).value {
                    // Staged bytes (no validator decode): decoded once, off the main actor.
                    drawing = decoded.page.model
                    PageInkStorage.loaded(decoded.page, bytes: decoded.bytes, decodeMs: decoded.decodeMs, kind: kind,
                                          source: "staged")
                } else {
                    await package.markUnreadable(id)
                }
            }
        } catch StoreError.pageNotFound {
            return
        } catch {
            // Not downloaded or unreadable: the package has recorded the state.
        }
        let state = await package.pageState(id)
        guard let i = index(of: id) else { return }
        pages[i].isLoading = false
        // The page got a drawing while the read ran (Add Page, undo of a delete): that one is newer
        // than anything on disk, so the late result is dropped.
        guard pages[i].ink == nil else { return }
        pages[i].state = state
        if let drawing, state != .unreadable {
            pages[i].ink = drawing
        }
        if pages[i].objects == nil {
            pages[i].objects = objects
            pages[i].objectsState = objectsState
        }
        touch(id, changed: false)
        onPageChanged?(i, false)
    }

    /// Loads a page now and returns its ink (nil when it cannot be read).
    func loadedInk(_ index: Int) async -> NibDrawing? {
        guard pages.indices.contains(index) else { return nil }
        if let d = pages[index].ink { return d }
        let id = pages[index].id
        if !pages[index].isLoading {
            pages[index].isLoading = true
            startLoad(id)
            await loads[id]?.value
        } else if let running = loads[id] {
            // Another load is running: its result, as soon as it lands (this polled every 40 ms for up to 2 s).
            let waited = CACurrentMediaTime()
            await running.value
            let ms = (CACurrentMediaTime() - waited) * 1000
            if ms > 100 { FieldPerf.wait("pageLoad", ms: ms, outcome: "awaited") }
        } else {
            // Loading without a task of its own (none today); wait for it a little.
            let waited = CACurrentMediaTime()
            for _ in 0..<50 where self.index(of: id).flatMap({ pages[$0].ink }) == nil {
                try? await Task.sleep(for: .milliseconds(40))
            }
            // Field log: this wait gives up after 2 s (the page then shows without its ink until it loads).
            let ms = (CACurrentMediaTime() - waited) * 1000
            if ms > 100 {
                FieldPerf.wait("pageLoad", ms: ms, outcome: self.index(of: id).flatMap({ pages[$0].ink }) == nil ? "timeout" : "loaded")
            }
        }
        return self.index(of: id).flatMap { pages[$0].ink }
    }

    // MARK: Memory

    /// Drops the in-memory ink and objects of pages more than `window` pages from `center`, so reading
    /// a long notebook end to end does not keep every page. Only pages this session
    /// never changed are dropped: nothing staged or unsaved and no undo step can point at them, and
    /// they read back from disk through `ensureLoaded`. `protected` (live slots, a selection) stay.
    /// Returns how many pages were dropped.
    ///
    /// The dropped ink and objects are freed on a background queue (`BackgroundRelease`): freeing a dense page's
    /// arrays on the main thread took 354 ms in a field log. DEBUG `-NibEvictReleaseOnMain` frees them
    /// here as before, for paired runs. Field event `evict` (`dropped` pages, `mainMs` this call's main thread time).
    @discardableResult
    func evictDrawings(around center: Int, window: Int, protected: Set<PageID>) -> Int {
        guard !pages.isEmpty else { return 0 }
        let start = CACurrentMediaTime()
        var dropped = 0
        var inks: [NibDrawing] = []
        var objects: [PageObjects] = []
        for i in pages.indices where abs(i - center) > window {
            let p = pages[i]
            guard p.ink != nil || p.objects != nil, !p.isLoading, !protected.contains(p.id),
                  !editedPages.contains(p.id) else { continue }
            switch p.state {
            case .loaded, .blank: break
            default: continue
            }
            if let ink = pages[i].ink.take() { inks.append(ink) }
            if let o = pages[i].objects.take() { objects.append(o) }
            pages[i].objectsState = .notLoaded
            pages[i].state = .notLoaded
            dropped += 1
        }
        guard dropped > 0 else { return 0 }
        #if DEBUG
        let onMain = UserDefaults.standard.bool(forKey: "NibEvictReleaseOnMain")
        #else
        let onMain = false
        #endif
        if onMain {
            inks.removeAll()
            objects.removeAll()
        } else {
            BackgroundRelease.release(&objects)
            // `evictFree`: how long the background free of the dropped ink took (`ms`, release queue).
            let handed = CACurrentMediaTime(), count = dropped
            BackgroundRelease.release(&inks) {
                FieldPerf.emit("evictFree", ["dropped": count, "ms": ActionTimeline.json((CACurrentMediaTime() - handed) * 1000)])
            }
        }
        FieldPerf.emit("evict", ["dropped": dropped, "window": window, "onMain": onMain ? 1 : 0,
                                 "mainMs": ActionTimeline.json((CACurrentMediaTime() - start) * 1000)])
        return dropped
    }

    /// Whether the session would keep page `id` in memory regardless of distance (it was changed).
    func isEdited(_ id: PageID) -> Bool { editedPages.contains(resolve(id)) }

    // MARK: Editing

    /// The user changed a page's ink on its canvas.
    func userChanged(_ id: PageID, to new: NibDrawing) {
        guard let i = index(of: id), let old = pages[i].ink, pages[i].isWritable, old != new else { return }
        let id = pages[i].id
        pages[i].ink = new
        touch(id)
        registerUndo(id, restoring: old, actionName: "Ink")
        stage(id)
    }

    /// A change made by the app (test hooks, later lasso actions): applied, undoable and saved.
    func commit(_ id: PageID, to new: NibDrawing, actionName: String) {
        guard let i = index(of: id), let old = pages[i].ink, pages[i].isWritable else { return }
        let id = pages[i].id
        pages[i].ink = new
        touch(id)
        onPageChanged?(i, true)
        registerUndo(id, restoring: old, actionName: actionName)
        stage(id)
    }

    /// One page-level step (lasso move, resize, colour, delete; add or edit text; add image): ink and
    /// objects change together and undo together. Pass nil for a half that does not change.
    /// Returns false when the page cannot take the change (not loaded, read-only).
    @discardableResult
    func commitPage(_ id: PageID, ink drawing: NibDrawing?, objects: PageObjects?, actionName: String) -> Bool {
        guard !isClosing, !isClosed, let i = index(of: id) else { return false }
        if drawing != nil, !pages[i].isWritable { return false }
        if objects != nil, !pages[i].objectsWritable { return false }
        guard drawing != nil || objects != nil else { return false }
        let id = pages[i].id
        let oldDrawing = drawing == nil ? nil : pages[i].ink
        let oldObjects = objects == nil ? nil : pages[i].objects
        if let drawing { pages[i].ink = drawing }
        if let objects { pages[i].objects = objects }
        touch(id)
        onPageChanged?(i, true)
        registerPageUndo(id, drawing: oldDrawing, objects: oldObjects, actionName: actionName)
        stagePage(id, ink: drawing != nil, objects: objects != nil)
        return true
    }

    private func registerPageUndo(_ id: PageID, drawing: NibDrawing?, objects: PageObjects?,
                                  actionName: String) {
        guard let i = index(of: id) else { return }
        let currentDrawing = drawing == nil ? nil : pages[i].ink
        let currentObjects = objects == nil ? nil : pages[i].objects
        register(actionName, page: id) { session in
            guard let j = session.index(of: id) else { return }
            let pid = session.pages[j].id
            if let drawing, session.pages[j].isWritable { session.pages[j].ink = drawing }
            if let objects, session.pages[j].objectsWritable { session.pages[j].objects = objects }
            session.touch(pid)
            session.onPageChanged?(j, true)
            session.stagePage(pid, ink: drawing != nil, objects: objects != nil)
            session.registerPageUndo(pid, drawing: currentDrawing, objects: currentObjects, actionName: actionName)
        }
    }

    /// Stages the halves of one page step in a single package call, so an autosave never writes one
    /// half without the other.
    private func stagePage(_ id: PageID, ink: Bool, objects: Bool) {
        guard let i = index(of: id) else { return }
        let id = pages[i].id
        editedPages.insert(id)
        let drawing = ink ? pages[i].ink : nil
        let kind = PageInkStorage.kind(pages[i].paper)
        var staged = objects ? pages[i].objects : nil
        staged?.pageId = id
        guard drawing != nil || staged != nil else { return }
        didEdit = true
        generation += 1
        let gen = generation
        let objectsHalf = staged
        // Encoded once per save, by the package's next flush or read, off the main thread: the
        // producer captures this immutable NibDrawing value, a Sendable snapshot of the page now.
        enqueue("save this page") { package in
            let inkHalf = drawing.map { d in
                (encode: { @Sendable in PageInkStorage.encode(d, kind: kind) }, contentVersion: PageInk.contentVersion)
            }
            try await package.stagePage(id, deferredInk: inkHalf, objects: objectsHalf, editGeneration: gen)
        }
    }

    private func stageObjects(_ id: PageID) {
        guard let i = index(of: id), var objects = pages[i].objects else { return }
        let id = pages[i].id
        editedPages.insert(id)
        objects.pageId = id
        didEdit = true
        generation += 1
        let gen = generation
        let staged = objects
        enqueue("save this page") { package in
            try await package.stageObjects(page: id, objects: staged, editGeneration: gen)
        }
    }

    private func registerUndo(_ id: PageID, restoring drawing: NibDrawing, actionName: String) {
        guard let current = index(of: id).flatMap({ pages[$0].ink }) else { return }
        register(actionName, page: id) { session in
            session.applyUndo(id, drawing: drawing)
            session.registerUndo(id, restoring: current, actionName: actionName)
        }
    }

    /// Registers one undo step. groupsByEvent is off, so each change is its own group;
    /// while undoing or redoing the manager has a group open already.
    /// `page`: a step that puts back a page's ink or objects; registered on the page's own target so a remote
    /// reload of the page can drop it (`dropUndo(of:)`), as its base is gone.
    private func register(_ actionName: String, page: PageID? = nil,
                          _ handler: @escaping @MainActor (NotebookSession) -> Void) {
        didEdit = true
        let um = undoManager
        let wrap = !um.isUndoing && !um.isRedoing
        if wrap { um.beginUndoGrouping() }
        if let page {
            // The undo manager does not retain its targets: the session keeps them.
            let key = resolve(page)
            let target = undoTargets[key] ?? PageUndoTarget()
            undoTargets[key] = target
            um.registerUndo(withTarget: target) { [weak self] _ in
                MainActor.assumeIsolated { if let self { handler(self) } }
            }
        } else {
            um.registerUndo(withTarget: self) { session in
                MainActor.assumeIsolated { handler(session) }
            }
        }
        um.setActionName(actionName)
        if wrap { um.endUndoGrouping() }
    }

    /// Drops every undo and redo step of a page's ink and objects (a remote reload replaced them).
    func dropUndo(of id: PageID) {
        let key = resolve(id)
        guard let target = undoTargets.removeValue(forKey: key) else { return }
        undoManager.removeAllActions(withTarget: target)
    }

    private func applyUndo(_ id: PageID, drawing: NibDrawing) {
        guard let i = index(of: id), pages[i].isWritable else { return }
        pages[i].ink = drawing
        touch(pages[i].id)
        onPageChanged?(i, true)
        stage(pages[i].id)
    }

    private func stage(_ id: PageID) {
        guard let i = index(of: id), let drawing = pages[i].ink else { return }
        let id = pages[i].id
        let kind = PageInkStorage.kind(pages[i].paper)
        editedPages.insert(id)
        didEdit = true
        generation += 1
        let gen = generation
        // Encoded once per save, by the package's next flush or read, off the main thread, so
        // the stroke that just landed costs the main thread nothing here and later strokes before the save
        // cost no encode. The producer captures this immutable NibDrawing value (a Sendable snapshot).
        enqueue("save this page") { package in
            try await package.stage(page: id, contentVersion: PageInk.contentVersion, editGeneration: gen) {
                PageInkStorage.encode(drawing, kind: kind)
            }
        }
    }

    /// Runs a package call after the ones before it. A failed page operation resyncs the page list
    /// from the package, so the editor never shows pages the store does not have.
    ///
    /// The chain runs off the main actor and never waits for it, so a blocking flush on quit can
    /// wait for the chain without deadlocking. Failures are reported to the main actor afterwards.
    func enqueue(_ what: String, resyncOnError: Bool = false,
                         _ op: @escaping @Sendable (NotebookPackage) async throws -> Void) {
        let previous = chain
        chain = Task.detached { [package, weak self] in
            await previous?.value
            do {
                try await op(package)
            } catch {
                let message = "Betternotes could not \(what): \(Self.describe(error))"
                Task { @MainActor in self?.operationFailed(message, error: error, resync: resyncOnError) }
            }
        }
    }

    private func operationFailed(_ message: String, error: any Error, resync: Bool) {
        // Saving, read-only, closing and a missing package show in the save badge; an alert would
        // only pile up behind other alerts.
        if !Self.isSaveStateError(error) { onError?(message) }
        if resync {
            undoManager.removeAllActions()
            Task { await syncPages() }
        }
    }

    nonisolated private static func isSaveStateError(_ error: any Error) -> Bool {
        switch error as? StoreError {
        case .readOnly, .closing, .closed, .packageMissing, .pageNotLoaded, .pageReadOnly: true
        default: false
        }
    }

    nonisolated static func describe(_ error: any Error) -> String {
        if let e = error as? StoreError { return SaveBadge.describe(e) }
        return error.localizedDescription
    }

    // MARK: Pages

    /// Adds a blank page at `index` with the given paper and size. Undoable. Returns the new index.
    @discardableResult
    func addPage(at index: Int, paper: Paper, size: Size) -> Int? {
        guard isEditable else { return nil }
        return insertUndoably(PageID(), replacing: nil, at: index, paper: paper, size: size,
                              drawing: NibDrawing(), actionName: "Add Page")
    }

    /// Adds a copy of page `index` (paper and ink) right after it. Undoable. Returns the copy's index.
    func duplicatePage(_ index: Int) async -> Int? {
        guard isEditable, pages.indices.contains(index) else { return nil }
        let id = pages[index].id
        guard let drawing = await loadedInk(index), let i = self.index(of: id) else {
            onError?("This page cannot be duplicated until it has loaded.")
            return nil
        }
        let newID = PageID()
        // Objects of the copy get new ids (ids are stable forever and links point at them).
        let objects = pages[i].objects.map { PageObjectEditing.copy($0, to: newID) }
        return insertUndoably(newID, replacing: nil, at: i + 1, paper: pages[i].paper, size: pages[i].size,
                              rotation: pages[i].rotation, drawing: drawing, objects: objects,
                              actionName: "Duplicate Page")
    }

    /// Deletes page `index`; its ink goes to the package's `removed/` folder on the next save.
    /// Undo brings it back (under a new id) with its ink.
    func deletePage(_ index: Int) async {
        guard isEditable, pages.indices.contains(index), PagePlanning.canRemove(count: pages.count) else { return }
        let id = pages[index].id
        _ = await loadedInk(index)
        removeUndoably(id, actionName: "Delete Page")
    }

    /// Moves a page to `index` in the page list. Undoable.
    func movePage(from: Int, to: Int) {
        guard isEditable, pages.indices.contains(from), from != to else { return }
        moveUndoably(pages[from].id, to: min(max(to, 0), pages.count - 1), actionName: "Move Page")
    }

    // MARK: Several pages at once (the Mac's page grid, `PageGridView`)

    /// Puts the pages in `order` (the same page ids in another order) as one undo step: a drop or a keyboard move in
    /// the page grid. The change is made of single page moves (`PageReorder.moves`), each saved as today's Move Page.
    func reorderPages(_ order: [PageID], actionName: String) {
        guard isEditable else { return }
        let current = pages.map(\.id)
        guard order.count == current.count, Set(order) == Set(current), order != current else { return }
        let steps = PageReorder.moves(from: current, to: order)
        // One step; the name is set while the group is open (`groupsByEvent` is off).
        undoManager.beginUndoGrouping()
        for step in steps { moveUndoably(step.id, to: step.to, actionName: actionName) }
        undoManager.setActionName(actionName)
        undoManager.endUndoGrouping()
    }

    /// A copy of each of `ids` (paper, ink and objects) right after its page, as one undo step. Every page is
    /// loaded first; when one cannot be (or its objects are still downloading or unreadable), nothing is copied, as
    /// Move Pages refuses. Returns the copies' ids.
    func duplicatePages(_ ids: [PageID]) async -> [PageID] {
        guard isEditable, !isClosing, !isClosed else { return [] }
        let ids = Self.unique(ids)
        var inks: [PageID: NibDrawing] = [:]
        for id in ids {
            guard let i = index(of: id), let drawing = await loadedInk(i) else {
                onError?("These pages cannot be duplicated until they have loaded.")
                return []
            }
            inks[id] = drawing
        }
        // The awaits above may have let the notebook close or turn read-only.
        guard isEditable, !isClosing, !isClosed else { return [] }
        for id in ids {
            guard let i = index(of: id) else { continue }
            guard pages[i].objectsState == .loaded || pages[i].objectsState == .absent else {
                onError?("Page \(i + 1) cannot be duplicated until all of its content has loaded.")
                return []
            }
        }
        var copies: [PageID] = []
        let name = ids.count == 1 ? "Duplicate Page" : "Duplicate Pages"
        undoManager.beginUndoGrouping()
        for id in ids {
            guard let drawing = inks[id], let i = index(of: id) else { continue }
            let newID = PageID()
            // Objects of the copy get new ids (ids are stable forever and links point at them).
            let objects = pages[i].objects.map { PageObjectEditing.copy($0, to: newID) }
            insertUndoably(newID, replacing: nil, at: i + 1, paper: pages[i].paper, size: pages[i].size,
                           rotation: pages[i].rotation, drawing: drawing, objects: objects, actionName: name)
            copies.append(newID)
        }
        undoManager.setActionName(name)
        undoManager.endUndoGrouping()
        return copies
    }

    /// Deletes `ids` as one undo step (each as Delete Page: to `removed/` on the next save, back with its ink on
    /// undo). Every page is loaded first so undo can bring each one back; when one cannot be, nothing is deleted. At
    /// least one page stays: a request for every page does nothing.
    func deletePages(_ ids: [PageID]) async {
        guard isEditable, !isClosing, !isClosed else { return }
        let ids = Self.unique(ids).filter { index(of: $0) != nil }
        guard !ids.isEmpty, ids.count < pages.count else { return }
        var inks: [PageID: NibDrawing] = [:]
        for id in ids {
            guard let i = index(of: id), let drawing = await loadedInk(i) else {
                onError?("These pages cannot be deleted until they have loaded.")
                return
            }
            inks[id] = drawing
        }
        let present = ids.filter { index(of: $0) != nil }
        guard isEditable, !isClosing, !isClosed, !present.isEmpty, present.count < pages.count else { return }
        let name = present.count == 1 ? "Delete Page" : "Delete Pages"
        undoManager.beginUndoGrouping()
        // The ink loaded above goes with each page, in case it was let go of during the awaits.
        for id in present { removeUndoably(id, actionName: name, ink: inks[id]) }
        undoManager.setActionName(name)
        undoManager.endUndoGrouping()
    }

    /// `ids` without repeats, in their order.
    private static func unique(_ ids: [PageID]) -> [PageID] {
        var seen: Set<PageID> = []
        return ids.filter { seen.insert($0).inserted }
    }

    /// Changes the paper of page `index`. Undoable.
    func setPaper(_ paper: Paper, forPage index: Int) {
        guard isEditable, pages.indices.contains(index), pages[index].paper != paper else { return }
        setPaperUndoably(pages[index].id, paper: paper, actionName: "Change Template")
    }

    /// Inserts the pages of a PDF after page `index` (at the end when nil). Not undoable yet.
    /// Runs on the package chain so it lands after earlier page operations. Returns the first new index.
    func insertPDF(_ data: Data, after index: Int?, name: String) async -> Int? {
        await insertPDF(data, at: index.map { $0 + 1 }, name: name)
    }

    /// Inserts the pages of a PDF starting at page list index `index` (at the end when nil):
    /// Add Page > Before, After or Last Page > Import. Returns the first new index.
    func insertPDF(_ data: Data, at index: Int?, name: String) async -> Int? {
        guard isEditable else { return nil }
        let at = index.map { min(max($0, 0), pages.count) }
        pageListMark &+= 1
        let previous = chain
        let work = Task { [package] () async throws -> [PageID] in
            await previous?.value
            return try await package.insertPDF(data, at: at, name: name)
        }
        chain = Task { _ = try? await work.value }
        do {
            let ids = try await work.value
            didEdit = true
            await syncPages()
            return ids.first.flatMap { self.index(of: $0) }
        } catch {
            onError?("Betternotes could not insert the PDF: \(Self.describe(error))")
            return nil
        }
    }

    // MARK: Clear, copy, rotate

    /// Clear Page (More > Clear Page and the eraser's Clear Page): removes every stroke,
    /// text box and image of page `index` as one undo step. The paper and a PDF background stay.
    /// Loads the page first when needed. Returns false when the page cannot be changed.
    @discardableResult
    func clearPage(_ index: Int) async -> Bool {
        guard isEditable, pages.indices.contains(index) else { return false }
        let id = pages[index].id
        guard await loadedInk(index) != nil, let i = self.index(of: id), pages[i].isWritable else {
            onError?("This page cannot be cleared until it has loaded.")
            return false
        }
        let hasInk = !(pages[i].ink?.isEmpty ?? true)
        var objects: PageObjects?
        if var o = pages[i].objects, pages[i].objectsWritable, PageObjectEditing.hasObjects(o) {
            let ids = PageObjectEditing.drawable(o).compactMap { PageObjectEditing.header(of: $0.item)?.id }
            PageObjectEditing.remove(Set(ids), from: &o)
            objects = o
        }
        guard hasInk || objects != nil else { return true }
        return commitPage(pages[i].id, ink: hasInk ? NibDrawing() : nil, objects: objects, actionName: "Clear Page")
    }

    /// More > Delete Specific Items: removes the strokes and objects of `categories`
    /// from page `index` in one undo step. Strokes are sorted by their ink: pencil, highlighter
    /// (marker) and everything else as pen. Returns false when the page could not be edited.
    func deleteItems(_ index: Int, categories: Set<PageItemCategory>) async -> Bool {
        guard isEditable, pages.indices.contains(index), !categories.isEmpty else { return false }
        let id = pages[index].id
        guard await loadedInk(index) != nil, let i = self.index(of: id), pages[i].isWritable else {
            onError?("This page cannot be changed until it has loaded.")
            return false
        }
        var drawing: NibDrawing?
        if let d = pages[i].ink, !d.isEmpty {
            let kept = d.filtered { _, s, _ in !categories.contains(Self.category(of: s)) }
            if kept.count != d.count { drawing = kept }
        }
        var objects: PageObjects?
        if var o = pages[i].objects, pages[i].objectsWritable {
            // A filled ink shape is one thing: its fill goes with its outline's type and stays
            // while the outline stays (a Pencil shape's fill went with Pen, and stayed with Pencil).
            let (keep, gone) = Self.fillsFollowingOutlines(o, before: pages[i].ink, after: drawing)
            var changed = PageItemCategory.remove(categories, from: &o, keeping: keep)
            if !gone.isEmpty { PageObjectEditing.remove(gone, from: &o); changed = true }
            if changed { objects = o }
        }
        guard drawing != nil || objects != nil else { return true }
        return commitPage(pages[i].id, ink: drawing, objects: objects, actionName: "Delete Page Items")
    }

    /// The tagged fills on a page whose outline was in `before`: those whose outline is still in `after` (nil: the
    /// ink did not change) and those whose outline is all gone.
    static func fillsFollowingOutlines(_ o: PageObjects, before: NibDrawing?, after: NibDrawing?)
        -> (keep: Set<String>, gone: Set<String>) {
        let fills = InkFills.fills(in: o).filter { InkFills.outlineDate($0) != nil }
        guard !fills.isEmpty, let before else { return ([], []) }
        let b = ObjectsController.fillRuleStrokes(before, fills: fills)
        let a = after.map { ObjectsController.fillRuleStrokes($0, fills: fills) } ?? b
        var keep = Set<String>(), gone = Set<String>()
        for f in fills where !InkFills.outline(of: f, in: b).isEmpty {
            if InkFills.outline(of: f, in: a).isEmpty { gone.insert(f.header.id) } else { keep.insert(f.header.id) }
        }
        return (keep, gone)
    }

    /// Erase by Type's category of a stroke: its tool as the eraser filter sees it.
    static func category(of stroke: EngineStroke) -> PageItemCategory {
        switch stroke.tool.filterTool {
        case .pencil: .pencil
        case .highlighter: .highlighter
        default: .pen
        }
    }

    /// Copy Page: everything needed to paste the page here or into another notebook.
    func copyPage(_ index: Int) async -> CopiedPage? {
        guard pages.indices.contains(index) else { return nil }
        let id = pages[index].id
        guard let drawing = await loadedInk(index), let i = self.index(of: id) else {
            onError?("This page cannot be copied until it has loaded.")
            return nil
        }
        let p = pages[i]
        return CopiedPage(paper: p.paper, size: p.size, rotation: p.rotation, drawing: drawing,
                          objects: p.objects, sourcePackage: await package.url)
    }

    /// Paste Page: inserts copies of `copied` at `index`, one undo step each. Assets (a PDF
    /// background, images) from another notebook are copied into this one first; an image whose file
    /// cannot be read is left out rather than pointing at a file this notebook lacks.
    func pastePages(_ copied: [CopiedPage], at index: Int) async -> Int? {
        guard isEditable, !copied.isEmpty else { return nil }
        let here = await package.url
        var at = min(max(index, 0), pages.count)
        var first: Int?
        for page in copied {
            let newID = PageID()
            var objects = page.objects.map { PageObjectEditing.copy($0, to: newID) }
            if page.sourcePackage.standardizedFileURL != here.standardizedFileURL {
                // Assets are content-addressed (`assets/<sha256>.<ext>`), so a copied file keeps its path.
                var missing = Set<String>()
                var paths = objects.map { PageObjectEditing.assets(of: PageObjectEditing.drawable($0)) } ?? []
                if let asset = page.paper.asset { paths.append(asset) }
                for path in paths {
                    guard let data = try? await NotebookPackage.readAsset(path, inPackageAt: page.sourcePackage),
                          (try? await package.importAsset(data, ext: (path as NSString).pathExtension)) == path
                    else { missing.insert(path); continue }
                }
                if let asset = page.paper.asset, missing.contains(asset) {
                    onError?("The page's PDF background could not be copied, so the page was not pasted.")
                    continue
                }
                if var o = objects, !missing.isEmpty {
                    let gone = PageObjectEditing.drawable(o).compactMap { entry -> String? in
                        guard case .image(let img) = entry.item, missing.contains(img.asset) else { return nil }
                        return img.header.id
                    }
                    PageObjectEditing.remove(Set(gone), from: &o)
                    objects = o
                }
            }
            let paper = page.paper
            let drawing = page.drawing
            guard let i = insertUndoably(newID, replacing: nil, at: at, paper: paper, size: page.size,
                                         rotation: page.rotation, drawing: drawing, objects: objects,
                                         actionName: "Paste Page") else { continue }
            if first == nil { first = i }
            at = i + 1
        }
        return first
    }

    /// Move to...: copies of the pages at `indices` are written into
    /// the closed notebook `destination` names (appended at its end) or into a new notebook, saved and
    /// read back there; only then do the pages leave this notebook, in one undo step (`Move Pages`).
    /// Undo brings them back here; the copies in the other notebook stay, so nothing is ever lost. At
    /// least one page stays. Returns the target URL, or nil after reporting through `onError`.
    func movePages(_ indices: [Int], to destination: PageMoveDestination, root: StorageRoot?) async -> URL? {
        guard isEditable, !indices.isEmpty else { return nil }
        let ids = indices.sorted().compactMap { pages.indices.contains($0) ? pages[$0].id : nil }
        guard !ids.isEmpty, ids.count < pages.count else {
            onError?("A notebook keeps at least one page, so not every page can be moved out of it.")
            return nil
        }
        let here = await package.url
        var transfers: [PageTransfer] = []
        for id in ids {
            guard let i0 = index(of: id), let drawing = await loadedInk(i0), let i = index(of: id) else {
                onError?("A page cannot be moved until it has loaded.")
                return nil
            }
            let p = pages[i]
            // Objects that are downloading or unreadable would be left behind: refuse instead.
            guard p.state == .loaded || p.state == .blank,
                  p.objectsState == .loaded || p.objectsState == .absent else {
                onError?("Page \(i + 1) cannot be moved until all of its content has downloaded.")
                return nil
            }
            let newID = PageID()
            let objects = p.objects.flatMap { PageObjectEditing.hasObjects($0) ? PageObjectEditing.copy($0, to: newID) : nil }
            var assets = objects.map { PageObjectEditing.assets(of: PageObjectEditing.drawable($0)) } ?? []
            if let asset = p.paper.asset { assets.insert(asset, at: 0) }
            let ink = drawing.isEmpty ? nil
                : (data: PageInkStorage.encode(drawing, kind: PageInkStorage.kind(p.paper)),
                   contentVersion: PageInk.contentVersion)
            transfers.append(PageTransfer(id: newID, paper: p.paper, size: p.size, rotation: p.rotation, ink: ink,
                                          objects: objects, assets: assets, sourcePackage: here))
        }
        let target: URL
        do {
            switch destination {
            case .notebook(let url):
                guard url.standardizedFileURL != here.standardizedFileURL else { return nil }
                // Keep editors: never beside another package of the target (an orphan's autosave would write its
                // manifest over the appended pages, `OpenPackages`).
                try await NotebookPackage.appendPages(transfers, toPackageAt: url, root: root, exclusive: KeepEditors.isOn)
                target = url
            case .newNotebook(let title, let folder, let gather, let knownNames):
                target = try await NotebookPackage.createNotebook(with: transfers, title: title, in: folder, root: root,
                                                                  gather: gather, knownNames: knownNames,
                                                                  defaults: NotebookDefaults(paper: defaultPaper))
            }
        } catch {
            onError?("The pages were not moved: \(Self.describe(error))")
            return nil
        }
        // Saved in the other notebook: now they leave this one, as one undo step.
        // One undo step; the name is set while the group is open (`groupsByEvent` is off, so there is
        // no group to name after it closed).
        let um = undoManager
        um.beginUndoGrouping()
        for id in ids {
            if let i = index(of: id) { removeUndoably(pages[i].id, actionName: "Move Pages") }
        }
        um.setActionName("Move Pages")
        um.endUndoGrouping()
        return target
    }

    /// Rotate Page by `turns` quarter turns clockwise (menu: Clockwise 90°, Counter Clockwise
    /// 90°, 180°). Ink and objects turn with the page, the size swaps for a quarter turn, and the paper
    /// keeps a rotation (FORMAT.md section 2). One undo step that restores the exact previous page.
    @discardableResult
    func rotatePage(_ index: Int, turns: Int) async -> Bool {
        let turns = PageRotation.normalized(turns)
        guard turns != 0, isEditable, pages.indices.contains(index) else { return false }
        let id = pages[index].id
        guard await loadedInk(index) != nil, let i = self.index(of: id), pages[i].isWritable else {
            onError?("This page cannot be rotated until it has loaded.")
            return false
        }
        let p = pages[i]
        let old = PageGeometryState(size: p.size, rotation: p.rotation, drawing: p.ink ?? NibDrawing(),
                                    objects: p.objectsWritable ? p.objects : nil)
        let new = PageGeometryState(
            size: PageRotation.rotatedSize(p.size, turns: turns),
            rotation: PageRotation.normalized(p.rotation + turns),
            drawing: old.drawing.transformed(using: PageTurn.transform(turns: turns, pageSize: p.size)),
            objects: old.objects.map { PageTurn.rotated($0, turns: turns, pageSize: p.size) })
        applyGeometry(p.id, new, undo: old, actionName: "Rotate Page")
        return true
    }

    /// Change Template from the template sheet: new paper and, when the size changed, the new page
    /// size (ink and objects keep their place from the top left). One undo step. Returns false when
    /// the page could not be changed.
    func changeTemplate(_ index: Int, paper: Paper, size: Size) async -> Bool {
        guard isEditable, pages.indices.contains(index) else { return false }
        let id = pages[index].id
        if pages[index].size != size {
            guard await loadedInk(index) != nil, let i = self.index(of: id), pages[i].isWritable else {
                onError?("This page's template cannot be changed until it has loaded.")
                return false
            }
            let p = pages[i]
            let old = PageGeometryState(size: p.size, rotation: p.rotation, drawing: p.ink ?? NibDrawing(),
                                        objects: p.objectsWritable ? p.objects : nil)
            var new = old
            new.size = size
            undoManager.beginUndoGrouping()
            applyGeometry(id, new, undo: old, actionName: "Change Template")
            if let j = self.index(of: id), pages[j].paper != paper {
                setPaperUndoably(id, paper: paper, actionName: "Change Template")
            }
            // Named while open: with `groupsByEvent` off, naming a closed group throws.
            undoManager.setActionName("Change Template")
            undoManager.endUndoGrouping()
            return true
        }
        guard let i = self.index(of: id) else { return false }
        setPaper(paper, forPage: i)
        return true
    }

    /// The notebook's cover: the look of page 1 when page 1 is the cover page, else nil.
    var cover: Cover? { pages.first?.paper.coverValue }

    /// Sets the notebook's cover (template sheet, Cover tab). The cover is page 1, so a new
    /// look changes that page's paper (its ink and objects stay), a cover on a notebook without one
    /// goes in as a new page 1, and No Cover removes the cover page. One undo step each; the package
    /// keeps `manifest.cover` in step with page 1.
    func setCover(_ cover: Cover?) async {
        guard isEditable else { return }
        let coverPage = pages.first.flatMap { $0.paper.isCover ? $0 : nil }
        if let cover, cover.makesCoverPage {
            let paper = Paper.cover(cover)
            if let coverPage {
                if coverPage.paper != paper { setPaperUndoably(coverPage.id, paper: paper, actionName: "Change Cover") }
            } else {
                let size = pages.first.map { PageRotation.rotatedSize($0.size, turns: -$0.rotation) } ?? .letter
                insertUndoably(PageID(), replacing: nil, at: 0, paper: paper, size: size, drawing: NibDrawing(),
                               actionName: "Add Cover")
            }
        } else if cover == nil, let coverPage, PagePlanning.canRemove(count: pages.count) {
            // Its ink is loaded first so Undo brings the cover page back whole.
            _ = await loadedInk(0)
            if let i = index(of: coverPage.id) { removeUndoably(pages[i].id, actionName: "Remove Cover") }
        }
    }

    private struct PageGeometryState {
        var size: Size
        var rotation: Int
        var drawing: NibDrawing
        var objects: PageObjects?
    }

    private func applyGeometry(_ id: PageID, _ state: PageGeometryState, undo: PageGeometryState, actionName: String) {
        guard let i = index(of: id), pages[i].isWritable else { return }
        pageListMark &+= 1
        let pid = pages[i].id
        editedPages.insert(pid)
        pages[i].size = state.size
        pages[i].rotation = state.rotation
        pages[i].ink = state.drawing
        if let o = state.objects, pages[i].objectsWritable { pages[i].objects = o }
        touch(pid)
        let size = state.size, rotation = state.rotation
        enqueue("rotate the page", resyncOnError: true) { package in
            try await package.setGeometry(of: pid, size: size, rotation: rotation)
        }
        stagePage(pid, ink: true, objects: state.objects != nil)
        register(actionName, page: pid) { session in session.applyGeometry(pid, undo, undo: state, actionName: actionName) }
        onPagesChanged?()
    }

    @discardableResult
    private func insertUndoably(_ id: PageID, replacing old: PageID?, at index: Int, paper: Paper, size: Size,
                                rotation: Int = 0, drawing: NibDrawing, objects: PageObjects? = nil,
                                restoreObjectsOf removed: PageID? = nil, actionName: String) -> Int? {
        pageListMark &+= 1
        let i = min(max(index, 0), pages.count)
        if let old { aliases[old] = id }
        var page = EditorPage(id: id, size: size, paper: paper, rotation: rotation, ink: drawing,
                              state: drawing.isEmpty ? .blank : .loaded, notebookReadOnly: isReadOnly,
                              viewOnly: isViewOnly)
        page.isLoading = false
        // The ink item's `src` follows the page to its new id.
        let pageObjects = PageObjectEditing.moved(objects ?? .empty(pageId: id), to: id)
        let restoring = objects == nil && removed != nil
        if restoring {
            // The deleted page's objects were never loaded: they come back from the package below,
            // and the page takes no object edits until then.
            page.objects = nil
            page.objectsState = .notLoaded
        } else {
            page.objects = pageObjects
            page.objectsState = .absent
        }
        let objectsToStage = !restoring && PageObjectEditing.hasObjects(pageObjects) ? pageObjects : nil
        pages.insert(page, at: i)
        touch(id)
        editedPages.insert(id)
        let data = drawing.isEmpty ? nil : PageInkStorage.encode(drawing, kind: PageInkStorage.kind(paper))
        let version = PageInk.contentVersion
        if data != nil { generation += 1 }
        let gen = generation
        if objectsToStage != nil { generation += 1 }
        let objectsGen = generation
        let restoresPage = removed == id
        enqueue("add a page", resyncOnError: true) { package in
            if restoresPage {
                try await package.restorePage(id, at: i)
            } else {
                try await package.insertPage(id: id, at: i, paper: paper, size: size, rotation: rotation)
            }
            if let data {
                try await package.stage(page: id, data: data, contentVersion: version, editGeneration: gen)
            }
            if let objectsToStage {
                try await package.stageObjects(page: id, objects: objectsToStage, editGeneration: objectsGen)
            }
        }
        if restoring, let removed {
            enqueue("restore the page's text and images") { [weak self] package in
                let found = await package.removedObjects(of: removed)
                await self?.restoredObjects(found, for: id)
            }
        }
        register(actionName) { session in session.removeUndoably(id, actionName: actionName) }
        onPagesChanged?()
        return i
    }

    /// The objects of a deleted page, read back for its undo. Unreadable or missing: the page's
    /// objects stay read-only for this session and the file stays in `removed/`.
    private func restoredObjects(_ objects: PageObjects?, for id: PageID) {
        guard let i = index(of: id), pages[i].objects == nil else { return }
        let pid = pages[i].id
        guard let objects else {
            pages[i].objectsState = .unreadable
            onPageChanged?(i, false)
            onError?("The text boxes and images of this page could not be brought back. They are kept in the notebook's removed pages.")
            return
        }
        pages[i].objects = PageObjectEditing.moved(objects, to: pid)
        pages[i].objectsState = .absent
        touch(pid)
        onPageChanged?(i, false)
        if PageObjectEditing.hasObjects(objects) { stageObjects(pid) }
    }

    /// `ink`: the page's ink when the caller loaded it and the page may have let go of it since (`deletePages`).
    private func removeUndoably(_ id: PageID, actionName: String, ink held: NibDrawing? = nil) {
        guard let i = index(of: id) else { return }
        pageListMark &+= 1
        let page = pages[i]
        let pid = page.id
        pages.remove(at: i)
        revisions[pid] = nil
        enqueue("delete the page", resyncOnError: true) { package in try await package.removePage(pid) }
        // Only a page whose ink we hold can come back; others stay in removed/ only.
        if let drawing = page.ink ?? held {
            // The page comes back under its own id, with its label and bookmark, so links to it keep working
            // after reopening and in exports. Objects come back with it; ones the
            // editor never held are read back from the package.
            let objects = page.objects
            register(actionName) { session in
                session.insertUndoably(pid, replacing: nil, at: i, paper: page.paper, size: page.size,
                                       rotation: page.rotation, drawing: drawing, objects: objects, restoreObjectsOf: pid,
                                       actionName: actionName)
            }
        } else {
            didEdit = true
        }
        onPagesChanged?()
    }

    private func moveUndoably(_ id: PageID, to index: Int, actionName: String) {
        guard let from = self.index(of: id) else { return }
        pageListMark &+= 1
        let pid = pages[from].id
        let page = pages.remove(at: from)
        let to = min(max(index, 0), pages.count)
        pages.insert(page, at: to)
        enqueue("move the page", resyncOnError: true) { package in try await package.movePage(pid, to: to) }
        register(actionName) { session in session.moveUndoably(pid, to: from, actionName: actionName) }
        onPagesChanged?()
    }

    private func setPaperUndoably(_ id: PageID, paper: Paper, actionName: String) {
        guard let i = index(of: id) else { return }
        pageListMark &+= 1
        let pid = pages[i].id
        let old = pages[i].paper
        pages[i].paper = paper
        touch(pid)
        editedPages.insert(pid)
        enqueue("change the template", resyncOnError: true) { package in try await package.setPaper(paper, for: pid) }
        register(actionName) { session in session.setPaperUndoably(pid, paper: old, actionName: actionName) }
        onPagesChanged?()
    }

    /// Rebuilds the page list from the package manifest, keeping loaded pages.
    func syncPages() async {
        let manifest = await package.manifest
        isReadOnly = await package.isReadOnly
        syncPages(from: manifest)
    }

    /// The page list from `manifest`, keeping the pages already held (their ink, objects and state).
    /// `remote`: the change came from another device; it is not an edit made here (`touch` without `changed`).
    func syncPages(from manifest: Manifest, remote: Bool = false) {
        var old: [PageID: EditorPage] = [:]
        for p in pages { old[p.id] = p }
        pages = manifest.pages.map { p in
            var page = old[p.id] ?? makePage(p)
            if page.size != p.size || page.paper != p.paper || page.rotation != p.rotation { touch(p.id, changed: !remote) }
            page.size = p.size
            page.paper = p.paper
            page.rotation = p.rotation
            page.notebookReadOnly = isReadOnly
            page.viewOnly = isViewOnly
            return page
        }
        onPagesChanged?()
    }

    private func handle(_ update: PageUpdate) async {
        switch update {
        case .recovered:
            await syncPages()
        case .conflictCopy(let original, _):
            // Our version was saved as a new page; the original reloads from disk. Undo steps that
            // point at the old content would be wrong now, so the stack is cleared.
            undoManager.removeAllActions()
            await syncPages()
            if let i = index(of: original) {
                changedPages.insert(pages[i].id)
                // A kept editor's leave (`saveForKeep`) takes a thumbnail as current only if its page's mark did not move.
                if KeepEditors.isOn { editMarks[pages[i].id, default: 0] &+= 1 }
                pages[i].ink = nil
                pages[i].state = .notLoaded
                pages[i].objects = nil
                pages[i].objectsState = .notLoaded
                onPageChanged?(i, false)
                ensureLoaded(i)
            }
            onNotice?("This page was changed somewhere else. Your version was kept as a new page next to it.")
        }
    }

    // MARK: Saving

    /// Saves everything staged so far. A failure shows in the save badge and is retried by the package.
    func flush() async {
        await chain?.value
        _ = try? await package.flush()
    }

    /// Mac Catalyst quit or window close: an async save cannot outlive `willTerminate`, so this blocks
    /// the main thread for at most `timeout` while the chain and a flush run off it.
    /// Returns true when the flush finished in time.
    @discardableResult
    func flushBlocking(timeout: TimeInterval) -> Bool {
        guard !isClosed else { return true }
        let chain = self.chain
        let package = self.package
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            await chain?.value
            _ = try? await package.flush()
            done.signal()
        }
        let finished = done.wait(timeout: .now() + timeout) == .success
        if !finished { FieldPerf.wait("flushBlocking", ms: timeout * 1000, outcome: "timeout") }
        return finished
    }

    enum CloseResult {
        case closed
        /// Work is still unsaved; the package stays open in the closing state (edits refused) until
        /// `close()` again, `cancelClose()` or `discardAndClose()`.
        case failed(CloseReport)
    }

    /// Registers a close of this notebook (`ClosingPackages`) under the path it was opened at and, when it moved since
    /// (rename, the package's save status carries its path now), under that path too. Synchronous: no suspension before
    /// the registration. Pair with `endClosing`.
    func beginClosing() -> [ClosingPackages.Ticket] {
        let gates = ClosingPackages.shared
        var tickets = [gates.begin(openedURL)]
        if let now = status?.url, ClosingPackages.key(now) != ClosingPackages.key(openedURL) { tickets.append(gates.begin(now)) }
        return tickets
    }

    func endClosing(_ tickets: [ClosingPackages.Ticket]) {
        for t in tickets { ClosingPackages.shared.end(t) }
    }

    /// Final save. On `.closed` the session must not be used afterwards.
    ///
    /// Registered as a close of this notebook from its first line until it returns (`beginClosing`): an open of the same
    /// notebook meanwhile waits (`open`). A failed close ends the registration too: the session then stays open in the
    /// closing state or back to editing, and a notebook whose save cannot succeed (disk full, package gone) is not held
    /// closed for opens; its unsaved ink is in Recovered.
    func close() async -> CloseResult {
        guard !isClosed else { return .closed }
        let tickets = beginClosing()
        defer { endClosing(tickets) }
        isClosing = true
        closedListing = nil
        closingCover = nil
        defer { closingCover = nil }
        await chain?.value
        // The user's work is written before the library thumbnails render. A failure here is
        // retried by `package.close()` below, which still decides the result as before.
        _ = try? await package.flush()
        await writeLibraryThumbnail()
        do {
            _ = try await package.close()
            // The listing as written (a failed close or Discard leaves none: the library rescans as before).
            let url = await package.url
            closedListing = ClosedListing(url: url, manifest: await package.manifest,
                                          date: NotebookSummary.newestDate(in: url), cover: closingCover)
            finish()
            return .closed
        } catch let failure as CloseFailure {
            return .failed(failure.report)
        } catch {
            var report = CloseReport()
            report.lastError = (error as? StoreError) ?? .coordinationFailed(error.localizedDescription)
            return .failed(report)
        }
    }

    /// Keep editors (`-NibKeepEditors YES`): the writes of `close()` at the same moment (the staged work, then the
    /// library thumbnails, then the flush `package.close()` starts with), without closing the package:
    /// it stays open and idle as before the leave, presenter and autosave as they were. True when nothing is unsaved;
    /// false sends the caller to `close()`, whose failure path (Not Saved, Recovered) is today's.
    /// `closedListing` is set as a close sets it.
    func saveForKeep() async -> Bool {
        guard !isClosed, !isClosing else { return false }
        closedListing = nil
        closingCover = nil
        defer { closingCover = nil }
        await chain?.value
        _ = try? await package.flush()
        let rendered = await writeLibraryThumbnail()
        // The flush `close()` starts with (the thumbnails are written by then). Anything still unsaved: `close()`, with
        // its retries and its failure path, exactly as before; no retries here, so a failing save is reported as soon.
        _ = try? await package.flush()
        guard !(await package.hasUnsavedChanges), !isClosed else { return false }
        // The thumbnails written now are current: the next leave renders only pages changed after them, as the new
        // session of a reopen would.
        for (id, mark) in rendered where (editMarks[id] ?? 0) == mark {
            changedPages.remove(id)
            thumbnailPagesAtOpen.insert(id)
        }
        let url = await package.url
        closedListing = ClosedListing(url: url, manifest: await package.manifest,
                                      date: NotebookSummary.newestDate(in: url), cover: closingCover)
        return true
    }

    /// After a failed close: back to editing, autosave resumes.
    func cancelClose() async {
        await package.cancelClose()
        isClosing = false
    }

    /// Closes in a new task (Home or a window going away without the editor's own close, a notebook opened ahead and not
    /// used), registered as a close from now, before the task runs: an open of this notebook made in between waits too.
    /// A failed close keeps autosave retrying, as before.
    func closeInBackground() {
        let tickets = beginClosing()
        Task {
            if case .failed = await close() { await cancelClose() }
            endClosing(tickets)
        }
    }

    /// After a failed close, when the user chose Discard: unsaved ink is copied to Recovered on this
    /// device (if not done yet), nothing more is written, the package closes. Returns those copies.
    func discardAndClose() async -> [URL] {
        let urls = await package.discardAndClose()
        finish()
        return urls
    }

    private func finish() {
        isClosed = true
        OpenPackages.shared.release(ObjectIdentifier(package), by: holderID)
        updatesTask?.cancel()
        statusTask?.cancel()
        remoteTask?.cancel()
        remoteRetry?.cancel()
        // The undo manager does not retain its targets (this session): nothing may undo into it once it is gone.
        undoManager.removeAllActions()
    }

    /// Copies the latest ink of every unsaved page, plus every loaded page, to Recovered on this
    /// device (outside the package). For a notebook that turned read-only or went missing.
    func saveCopyOfPages() async -> [URL] {
        var extra: [PageID: Data] = [:]
        for p in pages {
            if let d = p.ink, !d.isEmpty { extra[p.id] = PageInkStorage.encode(d, kind: PageInkStorage.kind(p.paper)) }
        }
        return await package.salvage(extraPages: extra)
    }

    /// "Keep Recovered Version": the rebuilt or backup page list may be written back.
    func confirmRecovery() async {
        await package.confirmRecovery()
    }

    /// Background: register the presenter only while in the foreground.
    func setPresenterRegistered(_ registered: Bool) async {
        await package.setPresenterRegistered(registered)
    }
}

/// A page on the in-app page clipboard (Copy Page). Plain values, so it can be pasted into any
/// open notebook; `sourcePackage` is where its assets are read from for another notebook.
struct CopiedPage: Sendable {
    var paper: Paper
    var size: Size
    var rotation: Int
    /// The page's ink as the editor held it (in memory for this app session only, never stored: a pasted page is saved
    /// like any other page).
    var drawing: NibDrawing
    var objects: PageObjects?
    var sourcePackage: URL
}

/// Copy Page and Paste Page between notebooks in this app session.
@MainActor
enum PageClipboard {
    static var pages: [CopiedPage] = []
}

/// Where Move to... puts pages: an existing notebook that is not open, or a new notebook.
enum PageMoveDestination: Sendable {
    case notebook(URL)
    case newNotebook(title: String, folder: URL, gather: GatherState, knownNames: Set<String>)
}

/// The target of a page's ink and objects undo steps (`NotebookSession.register(_:page:_:)`).
private final class PageUndoTarget {}

// MARK: - Remote changes (plan C1)

/// A page or the page list changed on another device (or in another process) while the notebook is open: the
/// session shows it without a reopen. The rules:
/// - The package says which files changed against what this session read or wrote (`RemoteChangePlan`), after the
///   presenter's messages settled (0.5 s).
/// - A page is read again through the save chain, so every edit made before is staged first; a page with unsaved
///   edits is never read over (the next save keeps both versions as a conflict page).
/// - The new content is shown only if nothing was done to the page since the read was asked for (`editMarks`) and
///   the page takes no input now (`isPageBusy`: a stroke down is applied at the lift). Then the page's undo steps
///   go (their base is gone) and later saves compare against the new file (`adoptRemotePage`).
/// - The scroll position stays: the page's slot is refreshed in place.
/// - A reload never writes. `-NibRemoteReload NO` turns all of it off (the notebook then ignores remote changes
///   until it is reopened, as before).
extension NotebookSession {
    static var remoteReloadEnabled: Bool {
        let d = UserDefaults.standard
        return d.object(forKey: "NibRemoteReload") == nil ? true : d.bool(forKey: "NibRemoteReload")
    }

    func startRemoteChanges() {
        guard Self.remoteReloadEnabled else { return }
        let package = self.package
        remoteTask = Task { [weak self, package] in
            await package.watchRemoteChanges()
            for await batch in package.remoteChanges {
                self?.remoteChanged(batch)
            }
        }
    }

    private func remoteChanged(_ batch: RemoteChangeBatch) {
        guard !isClosed, !isClosing else { return }
        FieldPerf.emit("remoteChange", ["pages": batch.pages.count, "manifest": batch.manifest ? 1 : 0])
        if batch.manifest { syncManifestFromRemote(reload: true) }
        pendingRemote.formUnion(batch.pages)
        applyPendingRemote()
    }

    /// Some page held here takes input now (a stroke, an erase, a lift not yet in the model, a selection, a text
    /// edit, the Zoom Window): a page-list change could remove the page under the pen, so it waits.
    private var anyPageTakesInput: Bool {
        guard let busy = isPageBusy else { return false }
        return pages.contains { ($0.ink != nil || $0.objects != nil) && busy($0.id) }
    }

    /// The page list from elsewhere: the manifest on disk (`reload`, read without taking it), or the package's own
    /// after a save merged another device's. Never while a page takes input (it waits, as page reloads do). The disk
    /// manifest is read in save-chain order, then taken in a later chain step only if the page list was not changed
    /// here meanwhile, and the package refuses it if anything became unsaved (the next save merges it instead).
    private func syncManifestFromRemote(reload: Bool) {
        guard !isClosed, !isClosing else { return }
        if anyPageTakesInput {
            pendingManifestSync = reload || (pendingManifestSync ?? false)
            scheduleRemoteRetry()
            return
        }
        let mark = pageListMark
        let previous = chain
        let work = Task.detached { [package] () -> RemoteManifestRead? in
            await previous?.value
            return reload ? await package.readRemoteManifest() : nil
        }
        chain = Task.detached { _ = await work.value }
        Task { [weak self] in
            let read = await work.value
            guard let self, !isClosed, !isClosing else { return }
            guard pageListMark == mark, !anyPageTakesInput else { return syncManifestFromRemote(reload: reload) }
            takeManifest(read)
        }
    }

    /// Step two: in chain order, the package takes `read` (or nothing, when following a merge) and hands back its
    /// manifest; shown if the page list still was not changed here.
    private func takeManifest(_ read: RemoteManifestRead?) {
        let mark = pageListMark
        let marks = editMarks
        let previous = chain
        let work = Task.detached { [package] () -> (Manifest, Bool)? in
            await previous?.value
            if let read, await package.adoptRemoteManifest(read) == nil { return nil }
            return (await package.manifest, await package.isReadOnly)
        }
        chain = Task.detached { _ = await work.value }
        Task { [weak self] in
            guard let (manifest, readOnly) = await work.value else { return }
            guard let self, !isClosed, !isClosing else { return }
            // Changed here after the package took it: show the package's list as it is now.
            guard pageListMark == mark else { return syncManifestFromRemote(reload: false) }
            title = manifest.title
            if readOnly != isReadOnly {
                isReadOnly = readOnly
                onReadOnlyChanged?()
            }
            // A page removed elsewhere that was written on here after the package took the list (the stroke started
            // after this step was queued, so its save came too late): its ink goes to Recovered, never lost.
            let kept = Set(manifest.pages.map(\.id))
            var extra: [PageID: Data] = [:]
            for p in pages where !kept.contains(p.id) && (editMarks[p.id] ?? 0) != (marks[p.id] ?? 0) {
                if let d = p.ink, !d.isEmpty { extra[p.id] = PageInkStorage.encode(d, kind: PageInkStorage.kind(p.paper)) }
            }
            if !extra.isEmpty {
                let package = self.package
                Task { _ = await package.salvage(extraPages: extra) }
                onNotice?("A page was removed on another device while you wrote on it. Your writing on it was kept in Recovered.")
            }
            let before = pages.map { ($0.id, $0.paper, $0.size, $0.rotation) }
            syncPages(from: manifest, remote: true)
            // Held pages that left the notebook are gone (their undo steps find no page and do nothing); pages whose
            // paper or size changed elsewhere show it.
            guard pages.count == before.count else { return }
            for (i, p) in pages.enumerated() where before[i].0 == p.id
                && (before[i].1 != p.paper || before[i].2 != p.size || before[i].3 != p.rotation) {
                onPageChanged?(i, false)
            }
        }
    }

    /// Reads every waiting page that is held here and takes no input now; the rest wait.
    func applyPendingRemote() {
        guard !isClosed, !isClosing else { pendingRemote = []; pendingManifestSync = nil; return }
        if let reload = pendingManifestSync {
            pendingManifestSync = nil
            syncManifestFromRemote(reload: reload)
        }
        var waiting = false
        for id in pendingRemote.sorted() {
            guard let i = index(of: id), pages[i].ink != nil || pages[i].objects != nil else {
                // Not held: its next load reads the disk as it is. A page shown as downloading loads now that its
                // file is here.
                pendingRemote.remove(id)
                if let i = index(of: id), pages[i].state == .downloading, !pages[i].isLoading { ensureLoaded(i) }
                continue
            }
            if pages[i].isLoading || isPageBusy?(pages[i].id) == true {
                waiting = true
                continue
            }
            pendingRemote.remove(id)
            readRemote(pages[i].id)
        }
        if waiting { scheduleRemoteRetry() }
    }

    /// A stroke, erase or selection is on a waiting page: look again shortly (the lift ends it).
    private func scheduleRemoteRetry() {
        guard remoteRetry == nil else { return }
        remoteRetry = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self, !Task.isCancelled else { return }
            remoteRetry = nil
            applyPendingRemote()
        }
    }

    private func readRemote(_ id: PageID) {
        let mark = editMarks[id] ?? 0
        let previous = chain
        let work = Task.detached { [package] () -> RemotePageRead? in
            await previous?.value
            return await package.readRemotePage(id)
        }
        chain = Task.detached { _ = await work.value }
        Task { [weak self] in
            guard let read = await work.value else { return }
            var drawing: NibDrawing?
            if let ink = read.ink {
                // Decoded off the main thread; a file that does not decode leaves what is shown.
                guard let d = await Self.decodeRemote(ink) else { return }
                drawing = d
            }
            guard let self else { return }
            showRemote(read, drawing: drawing, mark: mark)
        }
    }

    nonisolated private static func decodeRemote(_ page: DecodedPage) async -> NibDrawing? {
        if let decoded = page.decoded as? LoadedPageInk { return decoded.page.model }
        guard case .ink(let data) = page.page else { return nil }
        return await Task.detached(priority: .userInitiated) { try? PageInk.decode(data).model }.value
    }

    private func showRemote(_ read: RemotePageRead, drawing: NibDrawing?, mark: UInt64) {
        guard !isClosed, !isClosing, let i = index(of: read.id), pages[i].id == read.id else { return }
        let id = read.id
        // Changed here since the read was asked for: not shown, and not adopted, so the next save keeps both.
        guard (editMarks[id] ?? 0) == mark else { return }
        if isPageBusy?(id) == true {
            pendingRemote.insert(id)
            scheduleRemoteRetry()
            return
        }
        if let drawing {
            pages[i].ink = drawing
            pages[i].state = .loaded
        }
        if let objects = read.objects {
            pages[i].objects = objects
            pages[i].objectsState = read.objectsNewer ? .newerFormat : .loaded
        }
        dropUndo(of: id)
        touch(id, changed: false)
        onPageChanged?(i, false)
        FieldPerf.emit("remoteReload", ["ink": drawing != nil ? 1 : 0, "objects": read.objects != nil ? 1 : 0])
        // In chain order, before any edit made on the page from now on: saves compare against these files.
        enqueue("show the page changed elsewhere") { [weak self] package in
            if await !package.adoptRemotePage(read) {
                // Staged or moved meanwhile (not expected): read it again; a save keeps both versions anyway.
                await self?.retryRemote(id)
            }
        }
    }

    private func retryRemote(_ id: PageID) {
        pendingRemote.insert(id)
        applyPendingRemote()
    }
}

/// `sessionOpen`: the download states an iCloud open waited on (one per poll), from `CloudDownload`'s progress.
nonisolated final class PollCount: Sendable {
    private let seen = Mutex<[DownloadState]>([])
    func saw(_ state: DownloadState) { seen.withLock { $0.append(state) } }
    var result: (count: Int, first: DownloadState?) { seen.withLock { ($0.count, $0.first) } }
}
