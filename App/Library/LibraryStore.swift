import Foundation
import os
import Observation
import SwiftUI
import NibFormat
import NibMarkdown
import NibSearch
import NibStore
import NibEditing

/// The library's state and file operations. Local mode: the listing comes from `LibraryScanner`.
/// iCloud mode: `LibraryMonitor`'s metadata query combined with the scanner's walk (empty folders,
/// items the query has not indexed yet); nothing is created before the first gather.
@Observable
final class LibraryStore {
    let root: StorageRoot
    let scanner: LibraryScanner
    /// iCloud mode only.
    @ObservationIgnored let monitor: LibraryMonitor?
    /// iCloud mode: the device-only library, offered for migration while it has notebooks.
    let localRoot: StorageRoot?
    /// Notebooks still in the device-only library (iCloud mode).
    private(set) var localNotebookCount = 0
    /// Short note after automatic work (conflicts kept, migration result), shown as a banner.
    var notice: String?
    /// A migration is running.
    private(set) var isMigrating = false
    @ObservationIgnored private var conflictAttempts: Set<URL> = []
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    /// A rename the app makes itself is running (a Markdown note named from its first line): links are not offered for
    /// update (`followMarkdown`).
    @ObservationIgnored var automaticRename = false
    /// Paths (lowercased, relative to Documents) this app just moved or trashed, while the iCloud query still lists them
    /// (`LibraryListing.dropping`), with when they left. Forgotten once the query has caught up, or after
    /// `departedLimit`.
    @ObservationIgnored private var departed: [String: ContinuousClock.Instant] = [:]
    static let departedLimit: Duration = .seconds(30)
    /// Quick Note made from the New panel row's tap, while the panel closes (`startQuickNote`).
    @ObservationIgnored var quickNoteAhead: Task<URL?, Never>?
    /// Documents made in this launch, by path relative to Documents: their manifest id and title, so the editor opens
    /// them at once with the right tab while the library rescan that lists them runs after (`opened(created:)`).
    @ObservationIgnored private var created: [String: (id: String, title: String)] = [:]
    /// Made documents whose library cover is drawn ahead once the rescan lists them (scans, photos).
    @ObservationIgnored private var prewarmAfterListing: Set<String> = []
    #if DEBUG
    /// `-NibCreateWaitsOld YES`: the old order for paired before/after runs (the rescan before the editor opens, the
    /// New Notebook sheet up until the notebook is made).
    static let createWaitsOld = UserDefaults.standard.bool(forKey: "NibCreateWaitsOld")
    /// `-NibCreateRescanOld YES`: the rescan that lists a made document 300 ms after it is made, the older behaviour
    /// (paired runs).
    static let createRescanOld = UserDefaults.standard.bool(forKey: "NibCreateRescanOld")
    /// `-NibCreateCutOld YES`: a new document's editor slides up and the New Notebook keyboard animates away, the
    /// older behaviour (paired runs).
    static let createCutOld = UserDefaults.standard.bool(forKey: "NibCreateCutOld")
    /// `-NibTileMotionOld YES`: library tiles join and leave in one frame, the older behaviour (`listingAnimation`).
    static let tileMotionOld = UserDefaults.standard.bool(forKey: "NibTileMotionOld")
    #endif
    /// A made document waits for its listing rescan until the editor that opens it has its pages (`editorSettled`).
    @ObservationIgnored private var rescanAfterEditor = false
    @ObservationIgnored let io = PackageIO(label: "nib.library-ui")
    /// Library-wide search of page contents. Its index cache lives in `Application Support/Nib/SearchIndex/`.
    @ObservationIgnored let searchEngine: LibrarySearchEngine

    /// Every folder and notebook, recursively.
    private(set) var items: [LibraryItem] = []
    private(set) var trashItems: [TrashEntry] = []
    /// Every device's favourites, merged (`FavoritesBook`); this device writes only its own file in `root.favorites`.
    /// Also holds tags on packages (`FavoritesLog.tags`, LibraryStore+Tags.swift).
    @ObservationIgnored var favoritesBook: FavoritesBook
    /// The starred keys of `favoritesBook`, observed by the views.
    private(set) var favoriteKeys: Set<FavoriteKey> = []
    /// Tags on packages, from `favoritesBook` (LibraryStore+Tags.swift).
    private(set) var packageTags: [FavoriteKey: [String]] = [:]
    /// Tags of Markdown notes by library path, from the notes themselves (`VaultLibrary`'s index of the library).
    var noteTags: [String: [String]] = [:]
    @ObservationIgnored var noteTagsObserver: (any NSObjectProtocol)?
    @ObservationIgnored private let favoritesIO = PackageIO(label: "nib.favorites")
    /// Favourite reads in order (a later read joins what an earlier one found; both only add).
    @ObservationIgnored private var favoritesRead: Task<Void, Never>?
    @ObservationIgnored private var favoritesWrite: Task<Bool, Never>?
    /// iCloud mode: the device-only library's favourites were joined in (once per launch).
    @ObservationIgnored private var favoritesLocalJoined = false
    @ObservationIgnored private var favoritesAwaitGather = false
    /// Notebooks opened from the library, newest first (the empty search page lists them).
    private(set) var recents = RecentDocuments()
    private(set) var hasLoaded = false
    /// The first sync from iCloud on this device, while it runs (`FirstSyncTracker`); nil when there is none.
    private(set) var firstSync: FirstSyncTracker?
    /// Bumped by every reload, so searches run again after notebooks change.
    private(set) var revision = 0

    /// The last failed operation, shown as an alert.
    var errorMessage: String?
    /// The last move from the Move sheet or a drop: the library shows it with Undo.
    var lastMove: LibraryMoveRecord?
    /// Every window's editor seam. A notebook belongs to the one window that has a tab for it.
    @ObservationIgnored private var seams: [WeakSeam] = []
    @ObservationIgnored private var saveTasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private struct WeakSeam { weak var seam: EditorSeam? }

    var sort: LibrarySort {
        didSet { UserDefaults.standard.set(sort.rawValue, forKey: Self.sortKey) }
    }
    /// The sort runs against its natural direction (tap the checked sort row again).
    var sortReversed: Bool {
        didSet { UserDefaults.standard.set(sortReversed, forKey: Self.sortReversedKey) }
    }
    var viewMode: LibraryViewMode {
        didSet { UserDefaults.standard.set(viewMode.rawValue, forKey: Self.viewModeKey) }
    }
    /// The grid's tile size (`LibraryTileSize`): View > Zoom In, Zoom Out and Actual Size. This device's choice.
    private(set) var tileStep: Int {
        didSet {
            UserDefaults.standard.set(tileStep, forKey: LibraryTileSize.defaultsKey)
            CoverRequest.gridScale = Self.coverScale(tileStep)
        }
    }
    /// Covers decode at twice their points, at the largest tile size reached by this step (smaller tiles share the
    /// default's pixels).
    static func coverScale(_ step: Int) -> CGFloat { 2 * max(1, CGFloat(LibraryTileSize.scale(step))) }
    /// The grid's tiles, times the default.
    var tileScale: CGFloat { CGFloat(LibraryTileSize.scale(tileStep)) }

    /// Whether Zoom In, Zoom Out or Actual Size changes the tiles now: the grid only (the list keeps its rows).
    func canChangeTiles(_ change: LibraryTileSize.Change) -> Bool {
        // The iPhone narrows its cells to fit two columns (`LibraryBrowser.gridLayout`): bigger art would overlap.
        viewMode == .grid && !PhoneLayout.isOn && LibraryTileSize.step(after: change, from: tileStep) != nil
    }

    /// Steps the tiles, the cells moving to their new places as the listing's own changes do.
    func changeTiles(_ change: LibraryTileSize.Change) {
        guard canChangeTiles(change), let next = LibraryTileSize.step(after: change, from: tileStep) else { return }
        if let animation = Self.listingAnimation {
            withAnimation(animation) { tileStep = next }
        } else {
            tileStep = next
        }
    }

    static let sortKey = "librarySort"
    static let sortReversedKey = "librarySortReversed"
    static let viewModeKey = "libraryViewMode"

    /// Items in the library's current order.
    func sorted(_ items: [LibraryItem]) -> [LibraryItem] { sort.sorted(items, reversed: sortReversed) }

    /// A sort row was tapped: a new key starts in its natural direction, the checked one flips.
    func selectSort(_ s: LibrarySort) {
        if sort == s {
            sortReversed.toggle()
        } else {
            sort = s
            sortReversed = false
        }
    }

    /// The chevron the checked sort row shows: down for a descending order (newest first, Z to A).
    var sortChevron: String {
        let descending = sort.naturalDescending != sortReversed
        return descending ? "chevron.down" : "chevron.up"
    }

    @ObservationIgnored private var caches = LibraryItemLoader.Caches()
    /// `noteClosed` listings, by relative path, with the count of rescans started before them (`keepClosedNotes`).
    @ObservationIgnored private var closedNotes: [String: (reload: Int, info: NotebookInfo)] = [:]
    @ObservationIgnored private var reloadsStarted = 0
    @ObservationIgnored private var reloadsRunning = Set<Int>()
    @ObservationIgnored private var catalogSaveTask: Task<Void, Never>?
    /// Trashed notebooks' summaries by path, validated by date (the Trash Bin is re-listed on
    /// every reload).
    @ObservationIgnored private var trashCache: [URL: LibraryItemLoader.Cached] = [:]
    /// Recently Deleted purge and snapshot pruning run once per launch, on the first load.
    @ObservationIgnored private var maintenanceDone = false

    /// Migration moves with `FileManager.setUbiquitous` (false only for the DEBUG fake container).
    @ObservationIgnored private let usesUbiquityMove: Bool

    init(root: StorageRoot, monitor: LibraryMonitor? = nil, localRoot: StorageRoot? = nil, usesUbiquityMove: Bool = true) {
        self.root = root
        self.usesUbiquityMove = usesUbiquityMove
        self.monitor = monitor
        self.localRoot = localRoot
        favoritesBook = FavoritesBook(own: FavoritesLog(device: FavoritesFiles.deviceID(support: root.support)))
        scanner = LibraryScanner(root: root)
        searchEngine = LibrarySearchEngine(cacheDirectory: root.support.appending(path: "SearchIndex", directoryHint: .isDirectory),
                                           handwriting: LibraryHandwritingText(supportDirectory: root.support))
        let defaults = UserDefaults.standard
        sort = defaults.string(forKey: Self.sortKey).flatMap(LibrarySort.init(rawValue:)) ?? .modified
        sortReversed = defaults.bool(forKey: Self.sortReversedKey)
        // The phone companion (`PhoneCompanion.library`) lists items until a view is chosen; a choice is remembered.
        viewMode = defaults.string(forKey: Self.viewModeKey).flatMap(LibraryViewMode.init(rawValue:))
            ?? (PhoneCompanion.library ? .list : .grid)
        tileStep = LibraryTileSize.step(stored: defaults.object(forKey: LibraryTileSize.defaultsKey) as? Int)
        CoverRequest.gridScale = Self.coverScale(tileStep)
        LibraryCoverCache.shared.directory = root.support.appending(path: "Covers", directoryHint: .isDirectory)
        if let ms = LibraryPerf.msSinceProcessStart() { LibraryPerf.report("launch.storeCreated", ms: ms) }
        recents = RecentDocuments.load(from: recentsURL)
        if let monitor, !Self.listingWhileHidden {
            monitor.openHere = { [weak self] in self?.openHereKeys() ?? [] }
            // The monitor outlives stores (an account change builds a new one): it starts from this store's state.
            monitor.setLibraryShown(libraryShown)
        }
        reloadFavorites()
        observeNoteTags()
    }

    /// Favourites used to be this device's own, in `favorites.json`; read once into the synced file.
    var oldFavoritesURL: URL { root.support.appending(path: "favorites.json") }
    var recentsURL: URL { root.support.appending(path: "recent-documents.json") }
    /// Each window's document tabs.
    var windowTabsURL: URL { root.support.appending(path: "window-tabs.json") }
    /// Notebooks the user switched to Read Only.
    var readOnlyNotebooksURL: URL { root.support.appending(path: "read-only-notebooks.json") }
    /// Where each notebook was left, on this device.
    var notebookPlacesURL: URL { root.support.appending(path: "notebook-places.json") }
    @ObservationIgnored private lazy var places = NotebookPlaces.load(from: notebookPlacesURL)

    // MARK: Queries

    /// An item's URL from its library path: a Markdown note is a file (no trailing slash).
    func itemURL(_ path: String) -> URL {
        NibFormat.isMarkdownName(path) ? root.documents.appending(path: path, directoryHint: .notDirectory) : folderURL(path)
    }

    func folderURL(_ path: String) -> URL {
        path.isEmpty ? root.documents : root.documents.appending(path: path, directoryHint: .isDirectory)
    }

    func children(of folder: String) -> [LibraryItem] {
        items.filter { $0.entry.parentPath == folder }
    }

    var folders: [LibraryItem] { items.filter(\.isFolder) }

    var favoriteItems: [LibraryItem] {
        items.filter(isFavorite)
    }

    /// Bookmarked pages of every notebook, ordered like the notebooks (by title), then by page.
    var bookmarkedPages: [PageBookmarkItem] {
        LibrarySort.name.sorted(items.filter { !($0.info?.bookmarks.isEmpty ?? true) })
            .flatMap { item in (item.info?.bookmarks ?? []).map { PageBookmarkItem(item: item, page: $0) } }
    }

    /// Folders and notebooks whose title matches (case and accent insensitive, word prefixes). A `#tag` word keeps
    /// only items carrying that tag (or one nested below it), every kind (LibraryStore+Tags.swift).
    func search(_ text: String) -> [LibraryItem] {
        let (tags, rest) = TagQuery.split(text)
        let query = SearchQuery(rest)
        guard !query.isEmpty || !tags.isEmpty else { return [] }
        return items.filter { matches($0, query: query, tags: tags) }
    }

    /// `sorted(search(text))`, from the whole library's order kept between keystrokes: filtering a sorted list keeps
    /// its order, so each keystroke only matches titles (3,000 items: 27 ms a keystroke when it sorted every time).
    func sortedSearch(_ text: String) -> [LibraryItem] {
        let (tags, rest) = TagQuery.split(text)
        let query = SearchQuery(rest)
        guard !query.isEmpty || !tags.isEmpty else { return [] }
        return sortedLibrary().filter { matches($0, query: query, tags: tags) }
    }

    private func matches(_ item: LibraryItem, query: SearchQuery, tags: [String]) -> Bool {
        if !tags.isEmpty {
            let have = self.tags(of: item)
            guard tags.allSatisfy({ t in have.contains { MarkdownTags.matches($0, filter: t) } }) else { return false }
        }
        return query.isEmpty || query.match(item.title) != nil
    }

    /// Every item in the current order; sorted again only when the items or the order change.
    @ObservationIgnored private var sortedCache: (items: [LibraryItem], sort: LibrarySort, reversed: Bool, sorted: [LibraryItem])?
    private func sortedLibrary() -> [LibraryItem] {
        let items = self.items, sort = self.sort, reversed = sortReversed
        if let c = sortedCache, c.sort == sort, c.reversed == reversed, c.items == items { return c.sorted }
        let sorted = sort.sorted(items, reversed: reversed)
        sortedCache = (items, sort, reversed, sorted)
        return sorted
    }

    /// Recently opened notebooks still in the library, newest first.
    func recentItems(limit: Int = 10) -> [LibraryItem] {
        let byID = Dictionary(items.compactMap { item in item.notebookID.map { ($0, item) } },
                              uniquingKeysWith: { a, _ in a })
        return recents.visible(in: Set(byID.keys), count: limit).compactMap { byID[$0] }
    }

    /// The library's Recents (sidebar row, the iPhone's Recents tab), most recent first: documents opened on this
    /// device merged with documents edited on any device (`LibraryRecents`). Locked documents and documents not read
    /// yet stay out; items in the Trash and vault notes are not library items. Meant as the source for the Mac's
    /// File > Open Recent too (`item.title`, `item.url`; open with `open(url:in:)`), which the menu does not read yet.
    /// Worked out again only when the items or the opened list change (the page reads it several times an update).
    func recentLibraryItems(limit: Int = LibraryRecents.cap) -> [LibraryItem] {
        let items = self.items, recents = self.recents
        if let c = recentsCache, c.limit == limit, c.recents == recents, c.items == items { return c.out }
        let candidates = items.indices.map { i in
            LibraryRecents.Candidate(id: i, documentID: items[i].notebookID, modified: items[i].modified,
                                     isDocument: items[i].isNotebook, isLocked: items[i].info?.locked ?? false)
        }
        let out = LibraryRecents.order(candidates, opened: recents, limit: limit).map { items[$0] }
        recentsCache = (items, recents, limit, out)
        return out
    }

    @ObservationIgnored private var recentsCache: (items: [LibraryItem], recents: RecentDocuments, limit: Int, out: [LibraryItem])?

    func clearRecents() {
        recents.clear()
        saveRecents()
    }

    /// A note opened by following a link in its tab counts as opened (recents).
    func recordFollowed(_ notebookID: String) { recordOpened(notebookID) }

    private func recordOpened(_ notebookID: String?) {
        guard let notebookID else { return }
        recents.record(notebookID)
        saveRecents()
    }

    private func saveRecents() {
        do {
            try recents.save(to: recentsURL)
        } catch {
            report(error)
        }
    }

    func isFavorite(_ item: LibraryItem) -> Bool {
        favoriteKey(item).map(favoriteKeys.contains) ?? false
    }

    /// The key a star on `item` is kept under (`FavoriteKey`): folders and Markdown notes by library path, packages by
    /// manifest id.
    func favoriteKey(_ item: LibraryItem) -> FavoriteKey? {
        if item.isFolder { return .folder(item.entry.relativePath) }
        if item.entry.isMarkdown { return .note(item.entry.relativePath) }
        return item.notebookID.map(FavoriteKey.document)
    }

    /// The key for a document id as the editor and recents know it: a Markdown note's id is its absolute path
    /// (`NotebookSummary.markdownID`), which differs per device, so it becomes its library path.
    func favoriteKey(id: String) -> FavoriteKey {
        let prefix = NotebookSummary.markdownID(root.documents) + "/"
        if id.hasPrefix(prefix) { return .note(String(id.dropFirst(prefix.count))) }
        return .document(id)
    }

    func item(at relativePath: String) -> LibraryItem? {
        items.first { $0.entry.relativePath == relativePath }
    }

    // MARK: Loading

    /// The metadata query changed (another device, a download finished): reload soon, once.
    func scheduleReload() {
        monitorReloadTask?.cancel() // this rescan reads the listing too
        reloadTask?.cancel()
        reloadTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await self?.reload()
        }
    }

    // MARK: The iCloud listing while the library is hidden (battery)

    /// `-NibListingWhileHidden YES`: the iCloud listing is read on every metadata batch and the app's own saves rescan
    /// the library, also under an editor, as they used to (paired runs). Release-safe.
    static let listingWhileHidden = UserDefaults.standard.bool(forKey: "NibListingWhileHidden")

    /// A rescan for the listing's changes (`scheduleMonitorReload`), apart from `reloadTask`, whose rescans are for
    /// files on disk and are never skipped.
    @ObservationIgnored private var monitorReloadTask: Task<Void, Never>?
    /// The monitor's revisions (structure, own dates) the last rescan read.
    @ObservationIgnored private var monitorSeen: (structure: Int, ownDates: Int)?
    /// Rescans running that have not read the monitor's listing yet (they will read what it has then).
    @ObservationIgnored private var rescansBeforeListing = 0
    /// Some window shows the library (`ListingPacer.libraryShown`), as last told to the monitor.
    @ObservationIgnored private(set) var libraryShown = true

    /// The documents open in this process (`ClosingPackages.key` of each): open packages, and each window's shown or
    /// kept editor (whiteboards, text documents and notes hold no package). Their saves change only their dates.
    func openHereKeys() -> Set<String> {
        var keys = Set(OpenPackages.shared.files(inside: root.documents))
        for seam in liveSeams {
            for tab in seam.tabs.tabs where (seam.showsEditor && tab.id == seam.tabs.activeID) || seam.keptEditors.contains(tab.id) {
                keys.insert(ClosingPackages.key(url(of: tab)))
            }
        }
        return keys
    }

    /// The last rescan read the listing as it is now (false before any rescan read it).
    private var listingCovered: Bool {
        guard let monitor else { return true }
        guard let seen = monitorSeen else { return false }
        return seen.structure == monitor.structureRevision && seen.ownDates == monitor.ownDatesRevision
    }

    /// Own dates changed since the last rescan.
    private var ownDatesPending: Bool {
        guard let monitor, let seen = monitorSeen else { return false }
        return seen.ownDates != monitor.ownDatesRevision
    }

    /// The listing changed in a way the library must see: a rescan soon, unless one running or done meanwhile reads it
    /// (on return to the library the cover's dismissal rescans: one rescan, not two).
    func scheduleMonitorReload() {
        monitorReloadTask?.cancel()
        monitorReloadTask = Task { [weak self] in
            while true {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled, let self else { return }
                if rescansBeforeListing > 0 { continue }
                if listingCovered { return }
                await reload()
                return
            }
        }
    }

    /// Only the dates of documents open here changed (the app's own saves). Hidden library: nothing now; the return
    /// to it, the background, or a rescan for another reason brings them. Shown (Mac, iPad windows side by side): a
    /// rescan as before, so dates, covers and the order by date follow at once.
    func ownDatesChanged() {
        if libraryShown { scheduleMonitorReload() }
    }

    /// A window's library shows (`true`: not under its editor, its scene not in the background, on the Mac its window
    /// not hidden or covered) or not. The monitor reads per batch only while some window shows it.
    func setLibraryShown(_ shown: Bool, in seam: EditorSeam) {
        seam.showsLibrary = shown
        updateLibraryShown()
    }

    /// The votes of the registered windows (a window not registered yet keeps its vote until it registers).
    private func updateLibraryShown() {
        let shown = ListingPacer.libraryShown(votes: liveSeams.map(\.showsLibrary))
        guard shown != libraryShown else { return }
        libraryShown = shown
        LibraryPerf.report("listing.shown", ms: 0, detail: "shown=\(shown ? 1 : 0)")
        monitor?.setLibraryShown(shown) // a stale listing is read now
        if shown, ownDatesPending { scheduleMonitorReload() }
    }

    /// The app goes to the background: Spotlight, widgets and share lists get the listing as it is now (one read, and a
    /// rescan at once, in background time, when something changed under the editor).
    func listingCatchUp() {
        guard let monitor, !Self.listingWhileHidden else { return }
        monitor.catchUp()
        guard !listingCovered, rescansBeforeListing == 0 else { return }
        monitorReloadTask?.cancel()
        let task = UIApplication.shared.beginBackgroundTask(withName: "Library catch-up")
        Task { [weak self] in
            await self?.reload()
            if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
        }
    }

    /// The monitor's upload states on the listed items, without a rescan, a catalog save or a revision bump.
    func applyUploadStates() {
        guard let monitor else { return }
        var states: [String: UploadState?] = [:]
        for e in monitor.entries { states[e.relativePath.lowercased()] = e.uploadState }
        var next = items
        for i in next.indices {
            guard let state = states[next[i].entry.relativePath.lowercased()], next[i].entry.uploadState != state else { continue }
            next[i].entry.uploadState = state
        }
        if next != items { items = next }
    }

    /// `animated`: the rescan follows the user's own action in the library (delete, move, duplicate, new folder,
    /// import, restore), so tiles that join or leave the listing fade and scale (`LibraryArrival.tileTransition`) and
    /// their neighbours slide over (`listingAnimation`), instead of changing in one frame.
    /// Rescans nobody asked for here (another device, a made notebook listed under its editor, the close of an
    /// editor) stay in one frame: the closed notebook is in place before the slide down, and nothing moves
    /// after it lands.
    func reload(animated: Bool = false) async {
        let start = ContinuousClock.now
        // The Markdown notes' link index follows the library (off the main thread; only changed notes are read).
        VaultLibrary.library(root).refresh()
        reloadsStarted += 1
        let reload = reloadsStarted
        reloadsRunning.insert(reload)
        var listingRead = monitor == nil
        if !listingRead { rescansBeforeListing += 1 }
        defer {
            reloadsRunning.remove(reload)
            if !listingRead { rescansBeforeListing -= 1 }
        }
        do {
            var entries = try await scanner.scan()
            if let monitor {
                monitor.catchUp() // a listing left stale under the editor is read now
                listingRead = true
                rescansBeforeListing -= 1
                monitorSeen = (monitor.structureRevision, monitor.ownDatesRevision)
                entries = LibraryListing.combine(metadata: metadataWithoutDeparted(monitor.entries), scanned: entries)
            }
            // Folder styles, notebook dates and manifests are read off the main thread; unchanged
            // notebooks come from the cache by date.
            let loaded = await LibraryItemLoader.load(entries, caches: caches, io: io, documents: root.documents,
                                                      batchCoordination: root.mode == .local && !Self.legacyLoad)
            caches = loaded.caches
            var next = loaded.items
            if !closedNotes.isEmpty { keepClosedNotes(&next, caches: loaded.caches, reload: reload) }
            LibraryPerf.report("library.load", ms: LibraryPerf.milliseconds(since: start),
                               detail: "entries=\(entries.count) manifestsRead=\(loaded.manifestsRead)")
            LibraryLoadMeter.reload(ms: LibraryPerf.milliseconds(since: start), hidden: !libraryShown)
            if next != items {
                if animated, let animation = Self.listingAnimation, Self.membershipChanged(items, next) {
                    withAnimation(animation) { items = next }
                } else {
                    items = next
                }
            }
            if !created.isEmpty {
                let listed = Set(next.map(\.entry.relativePath))
                let before = created.count
                created = created.filter { !listed.contains($0.key) }
                if created.count < before { FieldPerf.markCreate("listed") }
                // Listed by this rescan: nothing left for `editorSettled` to rescan.
                if created.isEmpty { rescanAfterEditor = false }
                let warm = prewarmAfterListing.intersection(listed)
                prewarmAfterListing.subtract(warm)
                prewarmCovers(warm.map { root.documents.appending(path: $0, directoryHint: .isDirectory) })
            }
            // A rescan that began before a document was made must not drop it from Recents (opened meanwhile).
            let known = Set(next.compactMap(\.notebookID)).union(created.values.map(\.id))
            if recents.prune(keeping: known) { try? recents.save(to: recentsURL) }
            reconcileTabs()
            scheduleCatalogSave()
        } catch {
            report(error)
        }
        await reloadTrash()
        if !hasLoaded {
            // Stored covers of notebooks that left the library (trashed ones keep theirs).
            LibraryCoverCache.shared.prune(keeping: Set(items.compactMap(\.notebookID) + trashItems.compactMap(\.info?.id)))
        }
        hasLoaded = true
        revision += 1
        resolveConflictsInBackground()
        await countLocalNotebooks()
        // Drop cached search indexes of notebooks that are gone (trashed ones keep theirs).
        let ids = Set(items.compactMap(\.notebookID) + trashItems.compactMap(\.info?.id))
        let engine = searchEngine
        Task.detached(priority: .background) { await engine.pruneCache(keeping: ids) }
    }


    /// Marks paths this app just moved or trashed, so the rescan that follows drops them though the iCloud query still
    /// lists them: the tile leaves in that rescan's animation instead of one frame a second later. `arrived`: where a
    /// move put the item, which is not departed any more (an undo puts it back where it left).
    private func markDeparted(_ paths: [String], arrived: String? = nil) {
        let now = ContinuousClock.now
        for p in paths { departed[p.lowercased()] = now }
        if let arrived { departed[arrived.lowercased()] = nil }
    }

    private func metadataWithoutDeparted(_ metadata: [LibraryEntry]) -> [LibraryEntry] {
        guard !departed.isEmpty else { return metadata }
        let now = ContinuousClock.now
        departed = departed.filter { now - $0.value < Self.departedLimit }
        let out = LibraryListing.dropping(departed: Set(departed.keys), from: metadata)
        departed = departed.filter { out.stillListed.contains($0.key) }
        return out.entries
    }

    /// The listing's insert and removal motion: a quick ease-out over `NibMotion.panel`, nil (one frame) with Reduce
    /// Motion. DEBUG `-NibTileMotionOld YES`: one frame, the older behaviour (before/after captures).
    static var listingAnimation: Animation? {
        #if DEBUG
        if tileMotionOld { return nil }
        #endif
        guard !UIAccessibility.isReduceMotionEnabled else { return nil }
        return NibMotion.curve(NibMotion.panel)
    }

    /// Some item joined or left the library (a changed cover, date or upload state does not count).
    nonisolated static func membershipChanged(_ old: [LibraryItem], _ new: [LibraryItem]) -> Bool {
        old.count != new.count || Set(old.map(\.id)) != Set(new.map(\.id))
    }

    var catalogURL: URL { root.support.appending(path: LibraryCatalog.fileName) }

    /// Launch: shows the saved listing before the first scan, so the grid has its items at once.
    /// `reload()` then checks dates in the background and replaces what changed.
    /// `StorageSession.start` awaits it before the library's first frame, with the first screenful's
    /// covers decoded (`LibraryLaunchCovers`); RootView's call then finds the items in place.
    /// DEBUG `-NibLegacyLoad`: launch as before the catalog (no saved listing, one coordinated
    /// read per notebook), for the before/after launch measurement.
    static var legacyLoad: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-NibLegacyLoad")
        #else
        false
        #endif
    }

    func publishCatalog() async {
        guard items.isEmpty, !hasLoaded, !Self.legacyLoad else { return }
        let url = catalogURL, documents = root.documents
        let start = ContinuousClock.now
        let restored = await Task.detached(priority: .userInitiated) { () -> (items: [LibraryItem], caches: LibraryItemLoader.Caches)? in
            guard let catalog = LibraryCatalog.load(from: url, documents: documents) else { return nil }
            return LibraryItemLoader.restore(catalog, documents: documents)
        }.value
        if firstSync == nil {
            firstSync = FirstSyncTracker.make(monitor: monitor, savedListing: restored != nil, realICloud: usesUbiquityMove)
        }
        guard let restored, items.isEmpty, !hasLoaded else { return }
        // The first screenful's covers go into the memory caches before the grid's first frame.
        await LibraryLaunchCovers.preload(items: restored.items, documents: documents)
        guard items.isEmpty, !hasLoaded else { return }
        caches = restored.caches
        items = restored.items
        LibraryPerf.report("library.catalog", ms: LibraryPerf.milliseconds(since: start), detail: "items=\(items.count)")
    }

    /// Writes the saved listing shortly after a reload, off the main thread.
    private func scheduleCatalogSave() {
        catalogSaveTask?.cancel()
        let catalog = LibraryItemLoader.catalog(items, caches: caches, documents: root.documents)
        let url = catalogURL
        catalogSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled, self != nil else { return }
            await Task.detached(priority: .utility) { try? catalog.save(to: url) }.value
        }
    }

    func reloadTrash() async {
        // Local mode: the listing is complete at once. iCloud mode waits for the monitor's first
        // gather, so nothing is purged on the strength of an incomplete listing.
        let gather = monitor?.gather ?? .gathered
        if !maintenanceDone, gather == .gathered {
            // The 30-day purge and snapshot pruning walk every snapshot: after the first listing is
            // on screen, at background priority, then the Trash Bin lists again.
            maintenanceDone = true
            let trash = scanner.trash, snapshots = SnapshotStore(root: root)
            Task { [weak self] in
                let start = ContinuousClock.now
                do {
                    // The work scheduler waits while the pen is down or a list scrolls, and spaces work
                    // out under thermal pressure.
                    _ = try await Task.detached(priority: .background) {
                        try await WorkScheduler.shared.run(.snapshots) {
                            try await LibraryMaintenance.run(gather: gather, trash: trash, snapshots: snapshots)
                        }
                    }.value
                } catch {
                    self?.report(error)
                }
                LibraryPerf.report("library.maintenance", ms: LibraryPerf.milliseconds(since: start))
                await self?.reloadTrash()
            }
        }
        do {
            var next: [TrashEntry] = []
            var cache: [URL: LibraryItemLoader.Cached] = [:]
            for item in try await scanner.trash.items() {
                var info: NotebookInfo?
                if item.kind == .notebook {
                    let url = item.url
                    let date = await Task.detached { NotebookSummary.newestDate(in: url) }.value
                    if let cached = trashCache[url], cached.info != nil, NotebookSummary.sameDate(cached.date, date) {
                        info = cached.info
                    } else {
                        info = await NotebookInfoReader.read(url, io: io)
                    }
                    cache[url] = LibraryItemLoader.Cached(date: date, info: info)
                }
                next.append(TrashEntry(item: item, info: info,
                                       folderColor: item.kind == .folder ? FolderStyle.read(item.url)?.rgba : nil))
            }
            trashCache = cache
            trashItems = next.sorted { ($0.item.record?.trashedAt ?? .distantPast) > ($1.item.record?.trashedAt ?? .distantPast) }
        } catch {
            report(error)
        }
    }

    // MARK: Create

    /// Creates a notebook in `folder` and returns its URL.
    @discardableResult
    func createNotebook(title: String, cover: Cover?, defaults: NotebookDefaults, in folder: String) async -> URL? {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        FieldPerf.beginCreate("notebook", keepsKind: true)
        do {
            let gather = await gathered()
            FieldPerf.mark("gathered")
            let package = try await NotebookPackage.create(in: folderURL(folder), title: name.isEmpty ? "Untitled Notebook" : name,
                                                           root: root, gather: gather, knownNames: knownNames(in: folder),
                                                           defaults: defaults, cover: cover,
                                                           createdBy: Self.createdBy)
            FieldPerf.mark("package")
            let url = await package.url
            let manifest = await package.manifest
            try await package.close()
            FieldPerf.mark("firstSave")
            await made(url, id: manifest.id, title: manifest.title, waitsForEditor: true)
            return url
        } catch {
            report(error)
            return nil
        }
    }

    /// A document was just made: the caller opens it now and the library lists it after one rescan, which runs once
    /// the editor is up instead of before it (before, a full rescan sat between the tap and the
    /// editor). `open(url:)` takes the id and title from here until the rescan lists the document.
    /// `waitsForEditor`: a notebook a notebook editor opens now (its rescan waits for `editorSettled`); whiteboards and
    /// text documents, whose editors do not report it, are listed 300 ms after the make as before.
    func made(_ url: URL, id: String, title: String, prewarmsCover: Bool = false, waitsForEditor: Bool = false) async {
        let path = relativePath(of: url)
        created[path] = (id, title)
        if prewarmsCover { prewarmAfterListing.insert(path) }
        #if DEBUG
        if Self.createWaitsOld { return await reload() }
        if Self.createRescanOld { return scheduleReload() }
        #endif
        guard waitsForEditor else { return scheduleReload() }
        // The rescan (a folder scan off the main thread, then the new list on it, which redraws the library under the
        // editor) waits until the editor has its pages instead of landing in the middle of its open (at
        // 300 ms after the make, it fell between the editor build and the first paper). Until then `created` gives
        // `open(url:)` the id and title, and `knownNames` misses the new name only for a second create in the same
        // folder in that time, where the package's own check on disk still picks a free name. Rename, Move and Lock
        // of the new notebook look it up in `items` and wait for the listing as they did for the 300 ms before
        // (now until about 0.5 s after its pages show). Within `rescanFallback` in any case: a made
        // document that no editor opens (or one that fails to open) is listed too.
        rescanAfterEditor = true
        reloadTask?.cancel()
        reloadTask = Task { [weak self] in
            try? await Task.sleep(for: Self.rescanFallback)
            guard !Task.isCancelled, let self, rescanAfterEditor else { return }
            rescanAfterEditor = false
            await reload()
        }
    }

    /// The longest a made document waits for its listing.
    static let rescanFallback: Duration = .seconds(2)

    /// A notebook editor closed toward the library (Home, or its tab closed): the notebook's tile takes what the
    /// closing session left (`ClosedListing`, read after its close succeeded) now, before the slide down, so the
    /// library shows the notebook's new cover and, sorted by date, its new place in the slide's first frame. Before,
    /// both changed in one frame 0.5 to 1.4 s after the slide, when the rescan behind the cover's dismissal came back.
    /// The date cache is left alone: that rescan reads the notebook's manifest from disk as before and finds the same
    /// summary (nothing changes on screen), or what another device wrote meanwhile. A rescan already running keeps
    /// this listing when it read an older date (`keepClosedNotes`). Nothing is read here but `lock.json`.
    func noteClosed(_ closed: ClosedListing) {
        let id = closed.manifest.id
        // By manifest id (the path may be spelled another way: /private/var); by path when two notebooks share it.
        let same = items.indices.filter { items[$0].isNotebook && items[$0].info?.id == id }
        let url = closed.url.standardizedFileURL
        guard let i = same.count == 1 ? same.first : same.first(where: { items[$0].url.standardizedFileURL == url }),
              let old = items[i].info else { return }
        let locked = LockInfo.read(package: closed.url) != nil
        // A lock set or removed meanwhile (this session, another device): the rescan lists it.
        guard locked == old.locked else { return }
        var info: NotebookInfo
        if locked {
            // Locked: the library shows nothing of its pages; only its date moves.
            info = old
            info.modifiedAt = closed.date
        } else {
            info = NotebookSummary(closed.manifest, modifiedAt: closed.date)
        }
        guard info != old else { return }
        let package = items[i].url
        let before = CoverRequest(info: old, package: package), after = CoverRequest(info: info, package: package)
        let covers = LibraryCoverCache.shared
        // Only for a cover the tile draws from an image (`LibraryCover.request`).
        let drawsImage = !info.locked && (info.cover?.kind != .color || info.coverHasMarks == true)
        if drawsImage, after.key != before.key, covers.cached(after) == nil {
            if let cover = closed.cover, cover.page == info.firstPageID {
                covers.insert(cover.image, for: after) // the first page's new thumbnail, as just written
            } else {
                // Not rendered by this close: decoded from its file now, before the slide (a tile on screen keeps
                // the image it shows until then).
                Task { _ = await covers.image(after) }
            }
        }
        closedNotes[items[i].entry.relativePath] = (reloadsStarted, info)
        items[i].info = info
    }

    /// A rescan that started before `noteClosed` and read an older date for that notebook (its scan ran before the
    /// close's last write) keeps the closed listing instead of putting the old cover and place back. Rescans started
    /// after it read the package themselves; a note goes once no rescan started before it is still running.
    private func keepClosedNotes(_ next: inout [LibraryItem], caches loaded: LibraryItemLoader.Caches, reload: Int) {
        for (key, note) in closedNotes {
            if reload <= note.reload, let noted = note.info.modifiedAt,
               let i = next.firstIndex(where: { $0.entry.relativePath == key }), next[i].info?.id == note.info.id,
               let seen = loaded.notebooks[key]?.date, seen < noted, !NotebookSummary.sameDate(seen, noted) {
                next[i].info = note.info
            }
            if !reloadsRunning.contains(where: { $0 != reload && $0 <= note.reload }) { closedNotes[key] = nil }
        }
    }

    /// An editor placed its pages (`EditorViewController`, open settled): a rescan held for a made document runs now,
    /// a moment later so the page's first paper and ink are not behind it.
    func editorSettled() {
        guard rescanAfterEditor else { return }
        rescanAfterEditor = false
        reloadTask?.cancel()
        reloadTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            await self?.reload()
        }
    }

    /// Makes a notebook from a PDF chosen in the file importer (one page per PDF page, PDF paper),
    /// named after the file, in `folder`. Returns its URL.
    @discardableResult
    func importPDF(from source: URL, in folder: String, reloading: Bool = true) async -> URL? {
        let title = source.deletingPathExtension().lastPathComponent
        FieldPerf.beginCreate("pdfImport", keepsKind: true)
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        do {
            // Coordinated, so a file in iCloud Drive or another provider is downloaded first.
            let data = try await io.read(source, timeout: .seconds(120)) { u in try Data(contentsOf: u, options: .mappedIfSafe) }
            FieldPerf.mark("read")
            FieldPerf.set("bytes", Double(data.count))
            let gather = await gathered()
            let package = try await NotebookPackage.create(fromPDF: data, in: folderURL(folder),
                                                           title: title.isEmpty ? "Imported PDF" : title,
                                                           root: root, gather: gather, knownNames: knownNames(in: folder),
                                                           createdBy: Self.createdBy)
            FieldPerf.mark("package")
            FieldPerf.set("pages", Double(await package.manifest.pages.count))
            let url = await package.url
            try await package.close()
            FieldPerf.mark("firstSave")
            if reloading {
                await reload()
                FieldPerf.mark("listed")
            }
            return url
        } catch {
            report(error)
            return nil
        }
    }

    /// `icon`: an SF Symbol name or an emoji, written with the colour before the one rescan, so the tile
    /// fades in with it (a second rescan would add it unseen under the New Folder page). `animated`: the
    /// tile fades in (`reload(animated:)`); Quick Note's folder, made while its editor comes up, does not.
    func createFolder(name: String, color: RGBA, icon: String? = nil, in folder: String, animated: Bool = true) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            _ = await gathered()
            let url = try await scanner.createFolder(named: trimmed.isEmpty ? "New Folder" : trimmed, in: folderURL(folder))
            try FolderStyle(rgba: color).write(to: url)
            if let icon { try FolderIcon.merge(["icon": icon], into: url) }
            await reload(animated: animated)
        } catch {
            report(error)
        }
    }

    static var createdBy: CreatedBy {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return CreatedBy(app: "Nib", appVersion: version, os: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)")
    }

    // MARK: Item operations

    func rename(_ item: LibraryItem, to newName: String) async {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != item.title else { return }
        guard let hold = await releaseKept([item]) else { return errorMessage = keptRefusal }
        defer { hold.end() }
        // Keep editors: the title is written by a package of its own, which must be the only one (`OpenPackages`): a
        // notebook open in an editor is renamed from that editor's tab menu (`renameOpenNotebook`).
        if KeepEditors.isOn, item.isNotebook, !item.entry.isMarkdown, OpenPackages.shared.count(inside: item.url) > 0 {
            return errorMessage = "\u{201C}\(item.title)\u{201D} is open in the editor. Rename it there, or close it first."
        }
        do {
            let url = try await scanner.rename(item.url, to: name)
            hold.follow(to: url)
            if item.isFolder { followFavoriteFolder(from: item.entry.relativePath, to: relativePath(of: url)) }
            await followMarkdown(from: item, to: url)
            if item.isNotebook, !item.entry.isMarkdown {
                let package = try await NotebookPackage.open(url, root: root, exclusive: KeepEditors.isOn, allowing: hold.ids)
                if await !package.isReadOnly { try await package.setTitle(name) }
                try await package.close()
            }
        } catch {
            report(error)
        }
        relockUnused()
        await reload()
    }

    /// Rename from the editor's tab menu. The open editor has already set the manifest title on its
    /// own live package (a second package on the same files would race it), so only the file is
    /// renamed here; the live package follows the move through its presenter, as with Move. Returns
    /// a message when the name could not be used.
    func renameOpenNotebook(_ item: LibraryItem, to newName: String) async -> String? {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        var message: String?
        do {
            let url = try await scanner.rename(item.url, to: name)
            await followMarkdown(from: item, to: url)
        } catch StoreError.nameTaken(let taken) {
            message = "An item named \u{201C}\(taken)\u{201D} already exists. The title changed, the file name did not."
        } catch {
            message = "The file could not be renamed: \(error.localizedDescription)"
        }
        await reload()
        return message
    }

    /// Copies a notebook next to the original as a new notebook (new manifest id, "<title> 2").
    func duplicate(_ item: LibraryItem) async {
        guard item.isNotebook else { return }
        if item.entry.isMarkdown {
            do {
                _ = try await MarkdownNotes.duplicate(item.url, title: item.title, io: io)
            } catch {
                report(error)
            }
            await reload(animated: true)
            return
        }
        let source = item.url
        let folder = source.deletingLastPathComponent()
        let title = NameRules.uniqueName(base: item.title, ext: nil,
                                         existing: Set(children(of: item.entry.parentPath).map(\.title)))
        let fileName = NameRules.uniqueName(base: NameRules.sanitize(title), ext: NibFormat.packageExtension,
                                            existing: NameRules.existingNames(in: folder))
        let dest = folder.appending(path: fileName, directoryHint: .isDirectory)
        do {
            _ = await gathered()
            // Copied and given its new id in a private staging folder, then moved into place: a failure
            // never leaves a partial copy with the original's id in the library.
            try await NotebookCopy.duplicate(source, to: dest, title: title, root: root, io: io)
        } catch {
            report(error)
        }
        relockUnused()
        await reload(animated: true)
    }

    /// Moves the items into `folder` and remembers how to put them back (`lastMove`, `undoLastMove`).
    func move(_ items: [LibraryItem], to folder: String, name: String? = nil) async {
        guard let hold = await releaseKept(items) else { return errorMessage = keptRefusal }
        defer { hold.end() }
        var undo: [LibraryMoveRecord.Step] = []
        for item in items {
            do {
                let moved = try await scanner.move(item.url, to: folderURL(folder))
                hold.follow(to: moved)
                if moved != item.url { markDeparted([item.entry.relativePath], arrived: relativePath(of: moved)) }
                if item.isFolder { followFavoriteFolder(from: item.entry.relativePath, to: relativePath(of: moved)) }
                if moved != item.url { await followMarkdown(from: item, to: moved) }
                if moved != item.url {
                    undo.append(.init(moved: relativePath(of: moved), parent: item.entry.parentPath,
                                      oldPath: item.entry.relativePath, isFolder: item.isFolder))
                }
            } catch {
                report(error)
            }
        }
        if !undo.isEmpty {
            let title = items.count == 1 ? "\u{201C}\(items[0].title)\u{201D}" : "\(items.count) items"
            let place = name ?? (folder.isEmpty ? "Documents" : (folder as NSString).lastPathComponent)
            lastMove = LibraryMoveRecord(steps: undo, message: "Moved \(title) to \(place)")
        }
        await reload(animated: true)
    }

    /// Puts the items of the last move back where they were (the toast's Undo).
    func undoLastMove() async {
        guard let record = lastMove else { return }
        lastMove = nil
        guard let hold = await releaseKept(urls: record.steps.map { itemURL($0.moved) }) else {
            lastMove = record
            return errorMessage = keptRefusal
        }
        defer { hold.end() }
        for step in record.steps {
            do {
                let source = itemURL(step.moved)
                let back = try await scanner.move(source, to: folderURL(step.parent))
                hold.follow(to: back)
                if back != source { markDeparted([step.moved], arrived: relativePath(of: back)) }
                if step.isFolder { followFavoriteFolder(from: step.moved, to: relativePath(of: back)) }
                if back != source { await followMarkdown(oldPath: step.moved, newPath: relativePath(of: back)) }
            } catch {
                report(error)
            }
        }
        await reload(animated: true)
    }

    func trash(_ items: [LibraryItem]) async {
        // A notebook whose editor is up cannot go: its session would save into Recently Deleted.
        if let open = items.first(where: isLive) {
            errorMessage = "\u{201C}\(open.title)\u{201D} is open in the editor. Close it first."
            return
        }
        guard let hold = await releaseKept(items, allowShown: false) else { return errorMessage = keptRefusal }
        defer { hold.end() }
        // Opened again while the kept editors closed (the release waits): the same refusal as above.
        if let open = items.first(where: isLive) {
            errorMessage = "\u{201C}\(open.title)\u{201D} is open in the editor. Close it first."
            return
        }
        for item in items {
            do {
                try await scanner.delete(item.url)
                markDeparted([item.entry.relativePath])
            } catch {
                report(error)
            }
        }
        await reload(animated: true)
    }

    func toggleFavorite(_ item: LibraryItem) {
        guard let key = favoriteKey(item) else { return }
        favoritesBook.set(key, on: !favoritesBook.isOn(key))
        favoritesChanged()
    }

    /// Reads every device's favourites file again (at launch, after the first iCloud listing, and when iCloud reports
    /// one changed) and joins them in. Also joined, once: the old device-only `favorites.json` of 1.0.0 (`OldFavorites`:
    /// kept for 1.0.0, a copy `favorites.imported.json` marks it read) and, in iCloud mode, this device's stars in the
    /// device-only library (kept there before a move to iCloud Drive). This device's file is written when it lacks
    /// anything this device holds.
    func reloadFavorites() {
        let previous = favoritesRead
        let folder = root.favorites, device = favoritesBook.own.device, io = favoritesIO, old = oldFavoritesURL
        let markdownPrefix = NotebookSummary.markdownID(root.documents) + "/"
        let localFolder = root.mode == .iCloud && !favoritesLocalJoined ? localRoot?.favorites : nil
        favoritesLocalJoined = true
        favoritesRead = Task { [weak self] in
            await previous?.value
            let read = await FavoritesFiles.readAll(folder: folder, device: device, io: io)
            var extra: [FavoritesLog] = []
            if let localFolder { extra += await FavoritesFiles.readAll(folder: localFolder, device: device, io: io).own }
            let imported = Self.importOldFavorites(old, device: device, markdownPrefix: markdownPrefix)
            if let imported { extra.append(imported) }
            guard let self else { return }
            let before = favoritesBook
            favoritesBook.absorb(ownFromDisk: read.own + extra, others: read.others)
            if favoritesBook != before { publishFavorites() }
            // The old file counts as read only once its stars are in this device's file (written now, or already there).
            let needsWrite = !favoritesBook.own.isEmpty && !favoritesBook.own.sameMarks(as: read.ownMain)
            let saved = needsWrite ? await writeFavorites().value : read.ownMain != nil
            if saved, imported != nil { try? OldFavorites.markDone(old) }
        }
    }

    /// The old `favorites.json` as marks stamped with its date, so any change made since on another device wins. Nil
    /// once imported (`OldFavorites.isPending`).
    private static func importOldFavorites(_ url: URL, device: String, markdownPrefix: String) -> FavoritesLog? {
        guard OldFavorites.isPending(url) else { return nil }
        let file = FavoritesFile.load(from: url)
        let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date(timeIntervalSince1970: 0)
        return OldFavorites.log(notebooks: file.notebooks, folders: file.folders, date: date, device: device,
                                markdownPrefix: markdownPrefix)
    }

    private func publishFavorites() {
        let keys = favoritesBook.starred
        if keys != favoriteKeys { favoriteKeys = keys }
        let tags = favoritesBook.tagged
        if tags != packageTags { packageTags = tags }
    }

    /// This device changed a favourite or a tag: show it, then write this device's file.
    func favoritesChanged() {
        publishFavorites()
        writeFavorites()
    }

    /// Writes this device's file after the writes before it, from the log as it is when its turn comes, joined with
    /// what the file holds (`FavoritesFiles.write`). In iCloud mode nothing is written before the first listing
    /// finished (nothing is created in the container before it, `StorageRoot`): the read after the gather writes then.
    @discardableResult
    private func writeFavorites() -> Task<Bool, Never> {
        let previous = favoritesWrite
        let folder = root.favorites, io = favoritesIO, waitsForGather = root.mode == .iCloud
        let task = Task { [weak self] () -> Bool in
            _ = await previous?.value
            guard let self else { return false }
            if waitsForGather, let monitor, monitor.gather != .gathered {
                // Read and write again once it has (a library view also does this on the gather).
                if !favoritesAwaitGather {
                    favoritesAwaitGather = true
                    Task { [weak self] in
                        let state = await monitor.waitForGather()
                        self?.favoritesAwaitGather = false
                        if state == .gathered { self?.reloadFavorites() }
                    }
                }
                return false
            }
            do {
                let written = try await FavoritesFiles.write(favoritesBook.own, folder: folder, io: io)
                let before = favoritesBook
                favoritesBook.absorb(ownFromDisk: [written], others: [])
                if favoritesBook != before { publishFavorites() }
                return true
            } catch {
                // Background sync work: no alert. The stars stay here and are written by the next read that finds
                // the file lacking them (the download finishing, the next change, the next launch).
                Logger(subsystem: "com.matyasrathonyi.nib", category: "Favorites")
                    .error("favorites write: \(error.localizedDescription, privacy: .public)")
                return false
            }
        }
        favoritesWrite = task
        return task
    }

    /// A favourite folder (or one inside it) moved or was renamed: its star follows it.
    /// A Markdown note's id is its path (`NotebookSummary.markdownID`): after Betternotes renames or moves one, or a
    /// folder holding some, its favorite, its recent entry and its open tabs follow to the new path.
    func followMarkdown(from item: LibraryItem, to url: URL) async {
        guard item.entry.isMarkdown || item.isFolder else { return }
        await followMarkdown(oldPath: item.entry.relativePath, newPath: relativePath(of: url))
    }

    private func followMarkdown(oldPath: String, newPath: String) async {
        guard oldPath != newPath else { return }
        let rootID = NotebookSummary.markdownID(root.documents)
        func map(_ id: String) -> String? {
            let old = rootID + "/" + oldPath
            guard id == old || id.hasPrefix(old + "/") else { return nil }
            return rootID + "/" + newPath + id.dropFirst(old.count)
        }
        func newTabPath(_ path: String) -> String? {
            guard NibFormat.isMarkdownName(path), path == oldPath || path.hasPrefix(oldPath + "/") else { return nil }
            return newPath + path.dropFirst(oldPath.count)
        }
        // Stars on the note, or on the folder and everything in it, follow on every device (`FavoritesBook.follow`).
        if favoritesBook.follow(from: oldPath, to: newPath) { favoritesChanged() }
        if recents.rename(map) { saveRecents() }
        for seam in liveSeams {
            var tabs = seam.tabs
            for tab in tabs.tabs {
                guard let path = newTabPath(tab.path) else { continue }
                let id = NotebookSummary.markdownID(root.documents.appending(path: path, directoryHint: .notDirectory))
                tabs.update(tab.id, notebookID: id, path: path)
            }
            if tabs != seam.tabs { seam.tabs = tabs }
        }
        // A kept document (a note that was a text document) follows its note, before anything can look it up.
        await KeptPackages.notesMoved(from: oldPath, to: newPath, root: root, io: io)
        // Links to the note (or to the notes in the folder) follow it, after asking (VaultLinkUpdater). Not for a name
        // the app gave (`automaticRename`): the user renamed nothing, and a new note has no links to it yet.
        if !automaticRename {
            VaultLinkUpdater.moved(from: oldPath, to: newPath, vault: VaultLibrary.library(root))
        }
    }

    /// A document switched kind in place (LibraryStore+KindSwitch.swift): its favorite (on every device) and its recent
    /// entry (this device's own) follow it to its new id.
    func followKindSwitch(from oldID: String, to newID: String) {
        guard oldID != newID else { return }
        if favoritesBook.replace(favoriteKey(id: oldID), with: favoriteKey(id: newID)) { favoritesChanged() }
        followKindSwitchTags(from: favoriteKey(id: oldID), to: favoriteKey(id: newID))
        if recents.rename({ $0 == oldID ? newID : nil }) { saveRecents() }
    }

    /// A folder moved or was renamed: its star, and those of the folders and notes in it, follow it.
    private func followFavoriteFolder(from old: String, to new: String) {
        if favoritesBook.follow(from: old, to: new) { favoritesChanged() }
    }

    func open(_ item: LibraryItem, in seam: EditorSeam) {
        guard item.isNotebook else { return }
        open(url: item.url, in: seam)
    }

    /// Opens a notebook as a tab of this window's editor (or switches to its tab). One window per
    /// notebook: two live sessions on one package would turn each other's saves into conflict
    /// pages, so a notebook with a tab in another window is refused here, naming that window.
    ///
    /// `isNew`: a document just made by New (notebook, Quick Note, whiteboard, text document, an import), already
    /// saved. It slides up like every other open (`LibrarySlide`); only `-NibOpenMotion system` shows it in one frame.
    /// `after`: the editor is presented once this opens (the New Notebook sheet is gone); the notebook opens now,
    /// behind the sheet.
    func open(url: URL, in seam: EditorSeam, page: PageID? = nil, isNew: Bool = false, after gate: PresentGate? = nil) {
        open(url: url, in: seam, at: page.map { OpenPlace(page: $0) }, isNew: isNew, after: gate)
    }

    /// The one way to open an item at a place (a library search hit, a Spotlight result): `place.page` goes on the tab
    /// as `page:` does, and the whole place goes to the tab's editor (`OpenPlaces`), which shows the match its own way.
    func open(url: URL, in seam: EditorSeam, at place: OpenPlace?, isNew: Bool = false, after gate: PresentGate? = nil) {
        let page = place?.page
        FieldPerf.libraryOpen()
        let path = relativePath(of: url)
        let item = items.first { $0.isNotebook && $0.entry.relativePath == path }
        let fresh = item == nil ? created[path] : nil
        let title = item?.title ?? fresh?.title ?? url.deletingPathExtension().lastPathComponent
        // A locked notebook opens only after Face ID or its password.
        if PackageFiles.needsUnlock(url) {
            withUnlocked(url, title: title, in: seam, message: "Enter your password to open it.") { [weak self] in
                self?.open(url: url, in: seam, at: place, isNew: isNew, after: gate)
            }
            return
        }
        let notebookID = item?.notebookID ?? fresh?.id
        if let other = owner(notebookID: notebookID, path: path, except: seam) {
            // Mac: the window that has it open comes to the front, showing it (as a Mac app does with a document that
            // is open in another window). Two windows never edit one document.
            // Only when no third window has it too (the rule broken), so the open never bounces between windows.
            if owner(notebookID: notebookID, path: path, except: other) == nil, MacWindows.focus(other) {
                open(url: url, in: other, at: place)
                return
            }
            // Name the other window by what it shows, unless that is this very notebook.
            let showsIt = other.tabs.active?.isSameNotebook(notebookID: notebookID, path: path) == true
            let place = showsIt ? "another window" : other.windowDescription
            seam.message = "\u{201C}\(title)\u{201D} is already open as a tab in \(place). "
                + "A notebook can be open in one window at a time: close its tab there first."
            return
        }
        recordOpened(notebookID)
        let fromLibrary = !seam.showsEditor
        var tabs = seam.tabs
        var tab = DocumentTab(notebookID: notebookID, path: path, title: title, page: page)
        // A notebook without a tab opens where it was left on this device (a link to a page goes to that page).
        if page == nil, tabs.tab(notebookID: notebookID, path: path) == nil, let place = places.place(for: notebookID) {
            tab.page = place.page
            tab.spot = place.spot
        }
        let id = tabs.open(tab)
        if let place { OpenPlaces.set(place, tab: id) }
        guard fromLibrary else {
            tabs.showsEditor = true
            seam.tabs = tabs
            return
        }
        // From the library: the notebook opens first, with the main thread free (it opens in a few ms but needs the
        // main thread to finish, which building the editor kept busy), and the editor's cover is presented once it is
        // open, or after `openAheadWait`. The editor then places its pages before the cover's first frame (it takes
        // the open notebook in `EditorTabsController.viewDidLoad`): no spinner on a bare page.
        // Not for the first notebook of a launch: its first page views cost hundreds of ms, which would hold the
        // cover back; it slides up at once and the pages follow, as before.
        // Keep editors: a tab whose editor is kept is open already; opening it ahead would be a second session on the
        // package. The editor slides up with it at once.
        if seam.keptEditors.contains(id) {
            seam.openAhead?.closeUnused()
            seam.openAhead = nil
            let show = { [weak seam] in
                guard let seam else { return }
                var now = gate == nil ? tabs : seam.tabs
                if gate != nil { now.open(tab) }
                LibrarySlide.present(seam, isNew: isNew) { $0 = now }
            }
            if let gate { gate.whenOpen(show) } else { show() }
            return
        }
        seam.openAhead?.closeUnused()
        let ahead = Prefetch.openAhead(tabID: id, url: url, root: root)
        seam.openAhead = ahead
        // The window's tabs with this one. Behind a New Notebook sheet (`gate`) the list changes only when the sheet
        // is gone, applied to the list as it is then: before, the library would grow its Open Tabs button while the
        // sheet's dismissal finishes, and a change to the list in that time would be overwritten.
        let placed = tab
        let tabsNow = { [weak seam] in
            guard gate != nil, var now = seam?.tabs else { return tabs }
            now.open(placed)
            return now
        }
        guard PageSlotView.wasBuilt else {
            let show = { [weak seam] in
                guard let seam else { return }
                let now = tabsNow()
                LibrarySlide.present(seam, isNew: isNew) { $0 = now }
            }
            if let gate { gate.whenOpen(show) } else { show() }
            return
        }
        let present = { [weak seam, weak ahead] in
            guard let seam, let ahead, seam.openAhead === ahead, !seam.showsEditor else { return }
            LibrarySlide.present(seam, isNew: isNew) { _ in }
        }
        let whenOpen = { [weak seam, weak ahead] in
            guard let seam, let ahead, seam.openAhead === ahead else { return }
            seam.tabs = tabsNow()
            // `OpenBeforeSlide`: the slide starts now; the package opens off the main thread meanwhile and the editor
            // takes it before its first frame (`Prefetch.claim`).
            if ahead.done || Self.openAheadWait <= 0 || ahead.claimable { return present() }
            ahead.onReady = present
            Task {
                try? await Task.sleep(for: .seconds(Self.openAheadWait))
                present()
            }
        }
        if let gate { gate.whenOpen(whenOpen) } else { whenOpen() }
    }

    /// The longest a library open waits for the notebook before presenting the editor (it then opens behind it).
    /// `-NibOpenAheadMs <ms>` (any build) changes it; 0 presents at once (on the iCloud path the open then waits for
    /// the cover's build, below).
    ///
    /// Kept at 150 ms: presenting at the tap was tried with the slide's hold (`LibrarySlide.holdsForPages`)
    /// and was slower on the path this wait serves (iCloud storage, no open off the main thread): each step of the
    /// open needs the main thread, so the open started only after SwiftUI had built the cover (simulator logs, 100 to
    /// 240 ms after the tap) instead of during this wait, and the page came later. Starting the slide at the tap there
    /// needs the open off the main thread first, as `OpenBeforeSlide` does for local storage.
    static let openAheadWait: TimeInterval = {
        let v = UserDefaults.standard.object(forKey: "NibOpenAheadMs") as? Double
            ?? (UserDefaults.standard.string(forKey: "NibOpenAheadMs")).flatMap(Double.init)
        return (v ?? 150) / 1000
    }()

    /// Where a notebook was left on this device (`NotebookPlaces`).
    func place(of notebookID: String?) -> NotebookPlaces.Place? { places.place(for: notebookID) }

    /// The notebook was left at `place`: the next open from the library goes back there.
    func rememberPlace(_ place: NotebookPlaces.Place, for notebookID: String) {
        guard places.place(for: notebookID).map({ $0.page != place.page || $0.index != place.index || $0.spot != place.spot }) ?? true
        else { return }
        places.set(place, for: notebookID)
        try? places.save(to: notebookPlacesURL)
    }

    /// The window (other than `except`) that has a tab for this notebook.
    func owner(notebookID: String?, path: String, except: EditorSeam?) -> EditorSeam? {
        liveSeams.first { $0 !== except && $0.tabs.tab(notebookID: notebookID, path: path) != nil }
    }

    var liveSeams: [EditorSeam] { seams.compactMap(\.seam) }

    // MARK: Keep editors

    /// Keep editors: a kept editor holds its document open behind Home and behind other tabs. A library operation that
    /// writes, moves or deletes documents first lets the kept editors of `items` (documents, or folders and what is in
    /// them; nil: all) go in every window and waits until their notebooks are closed. Kind editors write nothing on the
    /// way (saved when left, stopped since). A document kind switch uses the same pool call (`EditorSeam.releaseItem`).
    ///
    /// Then the rule, by package identity (`OpenPackages`, `OperationGate`): no package may be open or opening inside
    /// the items but those held by the editors shown now (`allowShown`; the operations handle those as before). A
    /// pinned kept notebook (work not saved), an orphan, another window's kept or opening notebook, or a library job's
    /// own package refuses the operation: nil, with `keptRefusal` naming them. Nothing is discarded, and nothing writes
    /// the files beside the operation.
    ///
    /// `hold`: the items stay held (`OpenPackages.holdForOperation`, checked and taken at once) until the caller ends
    /// the returned hold: no exclusive open (an editor in another window, export, convert) and no other operation runs on
    /// them meanwhile. The caller ends it before it opens the item again itself.
    @discardableResult
    func releaseKept(_ items: [LibraryItem]? = nil, allowShown: Bool = true, hold: Bool = true) async -> KeptHold? {
        await releaseKept(urls: items?.map(\.url), allowShown: allowShown, hold: hold)
    }

    @discardableResult
    func releaseKept(urls: [URL]?, allowShown: Bool = true, hold: Bool = true) async -> KeptHold? {
        keptBlocked = KeptNotebookBusy()
        guard KeepEditors.isOn else { return KeptHold() }
        var busy = KeptNotebookBusy()
        var pinnedFiles: Set<String> = []
        for seam in liveSeams {
            for p in seam.keptEditors.releaseForOperation(items: urls) {
                busy.unsaved.append(p.title)
                pinnedFiles.insert(p.key)
            }
        }
        let checked = urls ?? [root.documents]
        for url in checked {
            for file in OpenPackages.shared.files(inside: url) {
                _ = await ClosingPackages.shared.waitUntilClosed(URL(filePath: file))
            }
        }
        let allowed = allowShown ? KeptEditorPool.shownHolders : []
        var seen: Set<ObjectIdentifier> = []
        for url in checked {
            for e in OperationGate.blockers(OpenPackages.shared.entries(inside: url), allowedHolders: allowed)
            where seen.insert(e.id).inserted {
                if pinnedFiles.contains(e.key) { continue }
                let title = (e.name as NSString).deletingPathExtension
                if e.isOrphan { busy.orphans.append(title) } else { busy.busy.append(title) }
            }
        }
        let taken = KeptHold()
        if busy.isEmpty, hold {
            for url in checked {
                do {
                    taken.reservations.append(try OpenPackages.shared.holdForOperation(url, allowing: allowed.union(taken.ids)))
                } catch let error as PackageBusy {
                    busy.busy.append((error.name as NSString).deletingPathExtension)
                    taken.end()
                    break
                } catch {
                    taken.end()
                    break
                }
            }
        }
        busy.busy = Array(Set(busy.busy)).sorted()
        busy.orphans = Array(Set(busy.orphans)).sorted()
        keptBlocked = busy
        return busy.isEmpty ? taken : nil
    }

    /// A library operation's holds of its items (`releaseKept`), ended by `end` (or when it goes).
    final class KeptHold {
        fileprivate(set) var reservations: [OpenPackages.Reservation] = []
        /// The holds, for the operation's own exclusive opens of what it holds (`OperationGate` lets them through).
        var ids: Set<ObjectIdentifier> { Set(reservations.map(\.id)) }
        func end() {
            for r in reservations { OpenPackages.shared.endReservation(r) }
            reservations = []
        }
        /// The item moved (rename, move): it stays held at its new place too, for the rest of the operation. Best
        /// effort: a package opened there in between (it is not this operation's) keeps the new place unheld.
        func follow(to url: URL) {
            guard KeepEditors.isOn, !reservations.isEmpty else { return }
            if let r = try? OpenPackages.shared.holdForOperation(url, allowing: ids.union(KeptEditorPool.shownHolders)) {
                reservations.append(r)
            }
        }
        deinit { for r in reservations { OpenPackages.shared.endReservation(r) } }
    }

    /// What `releaseKept` found (for `keptRefusal`).
    @ObservationIgnored private(set) var keptBlocked = KeptNotebookBusy()

    /// What the library says when `releaseKept` returned false.
    var keptRefusal: String { keptBlocked.errorDescription ?? "" }

    /// `releaseKept` without waiting (the device-only library switch): the kept editors go at once, notebooks through
    /// their teardown's close (a failed one keeps autosave retrying in the library it belongs to); pinned ones stay
    /// (the caller refuses first while there are any, `pinnedKeptTitles`). Returns the notebook files whose closes
    /// started (registered in `ClosingPackages`).
    @discardableResult
    func releaseKeptNow(_ items: [LibraryItem]? = nil) -> [URL] {
        var files: [URL] = []
        for seam in liveSeams {
            if let items {
                for item in items { files += seam.keptEditors.evict(item: item.url) }
            } else {
                files += seam.keptEditors.releaseAll("library operation")
            }
        }
        return files
    }

    /// Kept notebooks with work not saved, in every window (`KeptEditorPool`, pinned).
    var pinnedKeptTitles: [String] { liveSeams.flatMap(\.keptEditors.pinnedTitles) }

    /// A notebook whose editor is kept in some window (open, hidden): its session resolves its own conflicts.
    private func isKept(_ item: LibraryItem) -> Bool {
        // Keep editors: any package open or opening on it in this app (kept, an orphan, a library job's) resolves its
        // own, or is left alone.
        if KeepEditors.isOn, OpenPackages.shared.count(inside: item.url) > 0 { return true }
        return liveSeams.contains { seam in
            guard let tab = seam.tabs.tab(notebookID: item.notebookID, path: item.entry.relativePath) else { return false }
            return seam.keptEditors.contains(tab.id)
        }
    }

    /// The notebook a tab points at.
    func url(of tab: DocumentTab) -> URL {
        if let url = vaultURL(ofTab: tab.path) { return url } // a note in an opened vault (`OpenVaults`)
        // A Markdown note is a file: a trailing slash would make every read of it fail.
        return root.documents.appending(path: tab.path, directoryHint: NibFormat.isMarkdownName(tab.path) ? .notDirectory : .isDirectory)
    }

    /// The library item of a tab: by manifest id first (renames and moves), then by path.
    func item(for tab: DocumentTab) -> LibraryItem? {
        if let id = tab.notebookID, let hit = items.first(where: { $0.notebookID == id }) { return hit }
        return items.first { $0.isNotebook && $0.entry.relativePath.lowercased() == tab.path.lowercased() }
    }

    /// Path relative to the Documents folder (`Folder/Name.nibnote`).
    func relativePath(of url: URL) -> String {
        let base = root.documents.resolvingSymlinksInPath().standardizedFileURL.path
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        if path.hasPrefix(base + "/") { return String(path.dropFirst(base.count + 1)) }
        if let vault = OpenVaults.shared.tabPath(of: url) { return vault }
        return url.lastPathComponent
    }

    /// Some window shows a notebook (storage mode switches wait until every editor is closed).
    var hasLiveEditor: Bool { liveSeams.contains { $0.showsEditor || $0.openAhead != nil } }

    /// Notebooks whose editor is up in some window (their session is live).
    private func isLive(_ item: LibraryItem) -> Bool {
        liveSeams.contains { seam in
            // Also while it opens ahead of its editor (`openAhead`): its session is open.
            guard seam.showsEditor || seam.openAhead != nil, let active = seam.tabs.active else { return false }
            return active.isSameNotebook(notebookID: item.notebookID, path: item.entry.relativePath)
        }
    }

    // MARK: Window tabs

    /// A window appeared: its tabs come back from window-tabs.json (its own list, or the newest list
    /// no open window uses when the scene was not restored). Tabs of notebooks another window has
    /// open, or that left the library, are dropped.
    func register(_ seam: EditorSeam, windowID: String) {
        seams.removeAll { $0.seam == nil || $0.seam === seam }
        let inUse = Set(liveSeams.map(\.windowID))
        seams.append(WeakSeam(seam: seam))
        updateLibraryShown()
        seam.windowID = windowID
        var file = WindowTabsFile.load(from: windowTabsURL)
        var tabs = file.restore(for: windowID, inUse: inUse)
        tabs.removeAll { owner(notebookID: $0.notebookID, path: $0.path, except: seam) != nil }
        dropLockedTabs(&tabs)
        if hasLoaded { reconcile(&tabs, protecting: nil) }
        // A window that showed its editor comes back to it with the library slide: the library has been on screen
        // since the launch (the catalog and the scan come first).
        if tabs.showsEditor, !seam.showsEditor {
            LibrarySlide.present(seam) { $0 = tabs }
        } else {
            seam.tabs = tabs
        }
        file.set(tabs, for: windowID)
        try? file.save(to: windowTabsURL)
        seam.onTabsChanged = { [weak self, weak seam] in
            guard let self, let seam else { return }
            scheduleTabsSave(seam)
            relockUnused()
        }
    }

    /// Launch: this window's saved tabs (as `register` restores them) show the editor and each names a file that is
    /// there, so `register` may run with the saved listing, before the scan.
    func savedTabsReady(windowID: String) -> Bool {
        var file = WindowTabsFile.load(from: windowTabsURL)
        let tabs = file.restore(for: windowID, inUse: Set(liveSeams.map(\.windowID)))
        guard tabs.showsEditor, !tabs.isEmpty else { return false }
        return tabs.tabs.allSatisfy { FileManager.default.fileExists(atPath: url(of: $0).path) }
    }

    /// Mac: a window closed (its scene disconnected). Its documents are no longer claimed by it, so another window
    /// can open them (before, the closed window's seam stayed listed and every other window refused them as "already
    /// open in another window"). A window the person closed forgets its tabs, as a closed Mac window does; at quit
    /// they stay for the next launch.
    func windowClosed(_ seam: EditorSeam, quitting: Bool) {
        guard seams.contains(where: { $0.seam === seam }) else { return }
        saveTasks[ObjectIdentifier(seam)]?.cancel()
        if quitting || seam.windowID.isEmpty {
            saveTabsNow(seam)
        } else {
            var file = WindowTabsFile.load(from: windowTabsURL)
            file.set(DocumentTabs(), for: seam.windowID)
            try? file.save(to: windowTabsURL)
        }
        seams.removeAll { $0.seam == nil || $0.seam === seam }
        updateLibraryShown()
        // Nothing of the closed window writes its tab list again (its editor's teardown, scene phase and background
        // saves run later), so File > New Window never adopts it.
        saveTasks[ObjectIdentifier(seam)] = nil
        seam.onTabsChanged = nil
        seam.windowID = ""
        seam.openAhead?.closeUnused()
        seam.openAhead = nil
        seam.keptEditors.close("window closed")
    }

    /// Writes a window's tabs shortly after they change (page changes while scrolling come often).
    private func scheduleTabsSave(_ seam: EditorSeam) {
        let key = ObjectIdentifier(seam)
        saveTasks[key]?.cancel()
        saveTasks[key] = Task { [weak self, weak seam] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self, let seam else { return }
            saveTabsNow(seam)
        }
    }

    /// Writes a window's tabs at once (scene going to the background, app quitting).
    func saveTabsNow(_ seam: EditorSeam) {
        guard !seam.windowID.isEmpty else { return }
        var file = WindowTabsFile.load(from: windowTabsURL)
        file.set(seam.tabs, for: seam.windowID)
        try? file.save(to: windowTabsURL)
    }

    /// After a reload: tabs follow renames and moves, and tabs of notebooks that are gone close.
    private func reconcileTabs() {
        for seam in liveSeams {
            var tabs = seam.tabs
            // A notebook opening from the library (`openAhead`, the editor not presented yet) keeps its tab too.
            reconcile(&tabs, protecting: seam.showsEditor ? tabs.activeID : seam.openAhead?.tabID,
                      pinned: seam.keptEditors.pinnedTabIDs)
            // Every tab of a window gone (their notebooks left the library): its editor goes without the slide.
            if tabs != seam.tabs { LibrarySlide.tolerate { seam.tabs = tabs } }
        }
    }

    /// `pinned`: tabs of kept notebooks with work not saved (Keep editors): they stay while their notebook is gone, as
    /// the editor is the only place that work is.
    private func reconcile(_ tabs: inout DocumentTabs, protecting: String?, pinned: Set<String> = []) {
        var kept: [KeptEntry]?
        tabs.reconcile(protecting: protecting) { tab in
            guard let item = item(for: tab) else {
                if pinned.contains(tab.id) { return (tab.path, tab.title) }
                // A note of an opened vault has no library item: its tab stays while its file is there.
                if let url = vaultURL(ofTab: tab.path), FileManager.default.fileExists(atPath: url.path) { return (tab.path, tab.title) }
                // A document switched to a note (here before a relaunch, or on another device): its tab shows the note.
                if let id = tab.notebookID {
                    if kept == nil { kept = KeptPackages.entries(root) }
                    if let entry = kept?.first(where: { $0.record.notebookID == id }),
                       let note = items.first(where: { $0.entry.relativePath == entry.record.markdownPath }) {
                        return (note.entry.relativePath, note.title)
                    }
                }
                return nil
            }
            return (item.entry.relativePath, item.title)
        }
    }

    // MARK: Read Only

    func isReadOnly(notebookID: String) -> Bool {
        ReadOnlyNotebooks.load(from: readOnlyNotebooksURL).contains(notebookID)
    }

    // MARK: Trash

    func restore(_ entries: [TrashEntry]) async {
        for entry in entries {
            do {
                try await scanner.trash.restore(entry.item)
            } catch {
                report(error)
            }
        }
        await reload(animated: true)
    }

    func deletePermanently(_ entries: [TrashEntry]) async {
        for entry in entries {
            do {
                try await scanner.trash.deletePermanently(entry.item)
            } catch {
                report(error)
            }
        }
        await reloadTrash()
    }

    func emptyTrash() async {
        await deletePermanently(trashItems)
    }

    // MARK: iCloud

    /// The first gather state (waits up to 15 s in iCloud mode).
    func gathered() async -> GatherState {
        guard let monitor else { return .gathered }
        return await monitor.waitForGather()
    }

    /// Names the library knows in a folder (gathered iCloud entries, placeholders included), for
    /// the create-name collision check.
    func knownNames(in folder: String) -> Set<String> {
        Set(items.filter { $0.entry.parentPath == folder }.map { $0.entry.relativePath.split(separator: "/").last.map(String.init) ?? "" })
    }

    /// Notebooks with versions from two devices that no window has open: keep every version
    /// (conflict notebook, conflict pages, merged manifest), then resolve. Once per notebook per launch.
    private func resolveConflictsInBackground() {
        guard root.mode == .iCloud, monitor?.gather == .gathered else { return }
        let targets = items.filter {
            $0.isNotebook && $0.entry.hasConflicts && !isLive($0) && !isKept($0) && !conflictAttempts.contains($0.url)
        }
        guard !targets.isEmpty else { return }
        for t in targets { conflictAttempts.insert(t.url) }
        let root = self.root
        Task { [weak self] in
            var kept: [String] = []
            for t in targets {
                if let report = try? await CloudVersions.resolveConflicts(at: t.url, root: root), !report.isEmpty {
                    kept.append(t.title)
                }
            }
            guard let self, !kept.isEmpty else { return }
            notice = "Betternotes kept both versions of " + kept.map { "\u{201C}\($0)\u{201D}" }.joined(separator: ", ") + "."
            await reload()
        }
    }

    private func countLocalNotebooks() async {
        guard let localRoot else { localNotebookCount = 0; return }
        let entries = (try? await LibraryScanner(root: localRoot).scan()) ?? []
        localNotebookCount = entries.filter { $0.kind == .notebook }.count
    }

    /// Moves or copies the device-only library into iCloud Drive. Never deletes local data: a move
    /// is verified (every file's hash) and a local snapshot is taken first; a copy leaves the
    /// device-only library as it was.
    func migrateLocalLibrary(_ mode: LibraryMigration.Mode) async {
        guard let localRoot, root.mode == .iCloud, !isMigrating else { return }
        isMigrating = true
        defer { isMigrating = false }
        guard await gathered() != .gathering else { return }
        await reload()
        do {
            let local = try await LibraryScanner(root: localRoot).scan()
            let steps = LibraryMigration.plan(local: local, existing: Set(items.map(\.entry.relativePath)))
            // Apple's call for moving an item into a ubiquity container (a coordinated write); off main.
            let mover: LibraryMigration.Mover = { from, to in
                try await Task.detached(priority: .userInitiated) {
                    try FileManager.default.setUbiquitous(true, itemAt: from, destinationURL: to)
                }.value
            }
            let result = await LibraryMigration.run(steps, from: localRoot, to: root, mode: mode,
                                                    mover: usesUbiquityMove ? mover : nil)
            let verb = mode == .move ? "Moved" : "Copied"
            if result.problems.isEmpty {
                notice = "\(verb) \(result.notebooksDone) notebook\(result.notebooksDone == 1 ? "" : "s") to iCloud Drive."
            } else {
                let names = result.problems.map { ($0.step.source as NSString).lastPathComponent }.joined(separator: ", ")
                errorMessage = "\(verb) \(result.notebooksDone) notebooks to iCloud Drive. These did not check out "
                    + "and need a look: \(names). Nothing was deleted, and Betternotes kept a copy on this device first."
            }
        } catch {
            report(error)
        }
        await reload()
    }

    func report(_ error: any Error) {
        if let store = error as? StoreError {
            switch store {
            case .nameTaken(let name): errorMessage = "An item named \u{201C}\(name)\u{201D} already exists."
            case .invalidMove(let name): errorMessage = "\u{201C}\(name)\u{201D} cannot be moved into itself."
            case .invalidPDF(let name): errorMessage = "\u{201C}\(name)\u{201D} is not a PDF Betternotes can read."
            case .pdfLocked(let name): errorMessage = "\u{201C}\(name)\u{201D} is protected with a password. Unlock it in another app, then import it again."
            default: errorMessage = "The operation could not be completed. (\(store))"
            }
        } else if let image = error as? ImageImport.Failure {
            switch image {
            case .unreadable(let name): errorMessage = "\u{201C}\(name)\u{201D} is not an image Betternotes can read."
            case .nothingToImport: errorMessage = "There was nothing to import."
            }
        } else {
            errorMessage = error.localizedDescription
        }
    }
}

/// An item in Recently Deleted with what the library needs to draw it.
struct TrashEntry: Identifiable, Hashable {
    let item: TrashItem
    var info: NotebookInfo?
    var folderColor: RGBA?

    var id: URL { item.url }
    var isFolder: Bool { item.kind == .folder }

    var title: String {
        if let t = info?.title.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { return t }
        let name = item.displayName
        if item.kind == .markdown { return (name as NSString).deletingPathExtension }
        let ext = "." + NibFormat.packageExtension
        return name.hasSuffix(ext) ? String(name.dropLast(ext.count)) : name
    }

    /// Whole days left before the item is deleted for good, or nil without a record.
    func daysLeft(now: Date = Date()) -> Int? {
        guard let at = item.record?.trashedAt else { return nil }
        let left = Double(TrashPolicy.retentionDays) - now.timeIntervalSince(at) / 86_400
        return max(0, Int(left.rounded(.up)))
    }
}

/// Builds the library's items from a listing, off the main actor: folder styles (re-read only when
/// the folder's date changed), notebook dates (four `stat`s each) and, for new or changed notebooks
/// only, manifests. Local mode reads the changed manifests inside one coordinated read of the
/// library folder; iCloud mode coordinates per notebook (a placeholder downloads first). Notebooks
/// still in iCloud only are not downloaded to draw their covers; they keep their last known info.
nonisolated enum LibraryItemLoader {
    /// Keyed by relative path, so entries rebuilt from the saved catalog hit the cache.
    struct Cached: Sendable {
        var date: Date?
        var info: NotebookInfo?
    }

    struct FolderCached: Sendable {
        var modified: Date?
        var rgba: RGBA?
        var icon: String?
    }

    struct Caches: Sendable {
        var notebooks: [String: Cached] = [:]
        var folders: [String: FolderCached] = [:]
    }

    struct Result: Sendable {
        var items: [LibraryItem]
        var caches: Caches
        var manifestsRead: Int
    }

    @concurrent
    static func load(_ entries: [LibraryEntry], caches: Caches, io: PackageIO, documents: URL,
                     batchCoordination: Bool) async -> Result {
        var next = Caches()
        var infos: [String: NotebookInfo?] = [:]
        var changed: [LibraryEntry] = []
        for entry in entries {
            let key = entry.relativePath
            switch entry.kind {
            case .folder:
                if let cached = caches.folders[key], NotebookSummary.sameDate(cached.modified, entry.modified) {
                    next.folders[key] = cached
                } else {
                    next.folders[key] = FolderCached(modified: entry.modified, rgba: FolderStyle.read(entry.url)?.rgba,
                                                     icon: FolderIcon.read(entry.url))
                }
            case .notebook:
                let remote = entry.downloadState == .notDownloaded || entry.downloadState == .downloading
                    || entry.downloadState == .error
                if remote {
                    if let cached = caches.notebooks[key] { next.notebooks[key] = cached }
                    infos[key] = caches.notebooks[key]?.info
                    continue
                }
                let date = NotebookSummary.newestDate(in: entry.url)
                if let cached = caches.notebooks[key], cached.info != nil, NotebookSummary.sameDate(cached.date, date) {
                    next.notebooks[key] = cached
                    infos[key] = cached.info
                } else {
                    changed.append(entry)
                }
            }
        }
        if !changed.isEmpty {
            let read: [String: NotebookInfo?]
            if batchCoordination {
                let targets = changed.map { ($0.relativePath, $0.url) }
                read = (try? await io.read(documents, timeout: .seconds(60)) { _ in
                    var out: [String: NotebookInfo?] = [:]
                    for (key, url) in targets { out[key] = NotebookSummary.read(package: url) }
                    return out
                }) ?? [:]
            } else {
                var out: [String: NotebookInfo?] = [:]
                for entry in changed { out[entry.relativePath] = await NotebookInfoReader.read(entry.url, io: io) }
                read = out
            }
            for entry in changed {
                let info = read[entry.relativePath] ?? nil
                infos[entry.relativePath] = info
                next.notebooks[entry.relativePath] = Cached(date: info?.modifiedAt, info: info)
            }
        }
        let items = entries.map { entry in
            LibraryItem(entry: entry, info: entry.kind == .notebook ? (infos[entry.relativePath] ?? nil) : nil,
                        folderColor: entry.kind == .folder ? next.folders[entry.relativePath]?.rgba : nil,
                        folderIcon: entry.kind == .folder ? next.folders[entry.relativePath]?.icon : nil)
        }
        return Result(items: items, caches: next, manifestsRead: changed.count)
    }

    /// The saved listing for these items.
    static func catalog(_ items: [LibraryItem], caches: Caches, documents: URL) -> LibraryCatalog {
        LibraryCatalog(documents: documents, items: items.map { item in
            let key = item.entry.relativePath
            let remote = item.entry.downloadState == .notDownloaded || item.entry.downloadState == .downloading
                || item.entry.downloadState == .error
            return LibraryCatalog.Item(relativePath: key, isFolder: item.isFolder, displayName: item.entry.displayName,
                                       modified: item.entry.modified, checkedDate: caches.notebooks[key]?.date,
                                       remote: remote, notebook: item.info, folderRGBA: item.folderColor,
                                       folderIcon: item.folderIcon)
        })
    }

    /// Items and caches from a saved listing (shown before the first scan).
    static func restore(_ catalog: LibraryCatalog, documents: URL) -> (items: [LibraryItem], caches: Caches) {
        var caches = Caches()
        let entries = catalog.entries(documents: documents)
        var items: [LibraryItem] = []
        items.reserveCapacity(entries.count)
        for (entry, saved) in zip(entries, catalog.items) {
            if saved.isFolder {
                caches.folders[saved.relativePath] = FolderCached(modified: saved.modified, rgba: saved.folderRGBA,
                                                                  icon: saved.folderIcon)
            } else {
                caches.notebooks[saved.relativePath] = Cached(date: saved.checkedDate, info: saved.notebook)
            }
            items.append(LibraryItem(entry: entry, info: saved.notebook, folderColor: saved.folderRGBA,
                                     folderIcon: saved.folderIcon))
        }
        return (items, caches)
    }
}

/// One move the library can undo. Paths are relative to Documents.
struct LibraryMoveRecord: Identifiable, Equatable {
    struct Step: Equatable {
        /// Where the item is now.
        let moved: String
        /// The folder it came from.
        let parent: String
        let oldPath: String
        let isFolder: Bool
    }
    let id = UUID()
    let steps: [Step]
    let message: String
}

/// Opens once. A new notebook's editor waits on one for the New Notebook sheet to be gone: UIKit cannot present the
/// editor's cover before the sheet's dismissal has finished, so the notebook opens in that time instead of after it.
/// The dismissal ends about one frame after the notebook is saved (`SheetRelease`; before, the presenter's dimming
/// animator held it about 200 ms longer with the sheet still on screen).
@MainActor
final class PresentGate {
    private(set) var isOpen = false
    private var waiting: [() -> Void] = []

    func open() {
        guard !isOpen else { return }
        isOpen = true
        let w = waiting
        waiting = []
        w.forEach { $0() }
    }

    /// Opens by itself after `fallback` seconds if nothing opened it (a sheet whose onDismiss never came): the
    /// editor is then presented, or waits for the sheet as SwiftUI queues it, instead of a notebook left open unseen.
    init(fallback: TimeInterval = 1.5) {
        Task {
            try? await Task.sleep(for: .seconds(fallback))
            self.open()
        }
    }

    func whenOpen(_ f: @escaping () -> Void) {
        if isOpen { f() } else { waiting.append(f) }
    }
}
