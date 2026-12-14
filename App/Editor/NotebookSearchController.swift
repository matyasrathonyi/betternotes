import UIKit
import PDFKit
import NibInk
import NibFormat
import NibRender
import NibEditing
import NibSearch
import NibTips

/// In-document search: the Search panel in the sidebar column, the
/// find bar under the pages, highlights on the pages, Find Next / Previous.
///
/// Sources, in order of value: text boxes (live from the session, so unsaved edits are
/// found), PDF page text (the library's cached `NotebookIndex`, PDFKit), outline titles (Outlines
/// tab), and handwriting (`HandwritingRecognizer`, cached by ink hash in
/// `Application Support/Nib/Handwriting/`). Handwriting is read page by page in the background
/// while search is open; results update as pages finish. Nothing here runs while the user draws
/// unless search is open, and even then recognition waits until the ink has been still for a moment.
@MainActor
final class NotebookSearchController: NSObject, UITableViewDataSource, UITableViewDelegate, UITextFieldDelegate {
    struct Host {
        var session: () -> NotebookSession?
        var outline: () -> [OutlineEntry]
        /// The package folder now (it can move while open).
        var packageURL: () -> URL
        var supportDirectory: URL
        /// Shows or hides the sidebar column the panel sits in.
        var showColumn: (Bool) -> Void
        var isColumnShown: () -> Bool
        var currentPage: () -> Int
        /// After the find bar appears or goes (the page pill makes room).
        var findBarShown: (Bool) -> Void
        /// The panel covers the sidebar column (or stopped covering it).
        var panelShown: (Bool) -> Void
        var searchButton: UIButton
    }

    private let host: Host
    private let stack: PageStackView
    private lazy var panel = NotebookSearchPanel(onClose: { [weak self] in self?.closePanel() })
    private lazy var findBar = FindBar(onClose: { [weak self] in self?.end() },
                                       onPrevious: { [weak self] in self?.step(forward: false) },
                                       onNext: { [weak self] in self?.step(forward: true) })
    private let highlights = SearchHighlightView()
    private let thumbnails = PageThumbnailCache()

    /// Light or dark with the editor's chrome (`EditorViewController.chromeStyle`).
    func setChromeStyle(_ style: UIUserInterfaceStyle) {
        panel.overrideUserInterfaceStyle = style
        findBar.overrideUserInterfaceStyle = style
    }

    /// Search is on (panel shown, or find bar with a query).
    private(set) var isActive = false
    private(set) var isPanelShown = false
    /// The panel opened the sidebar column, so closing it hides the column again.
    private var openedColumn = false

    private var query = SearchQuery("")
    /// A library search hit to make current once the search finds it (`showMatch`); handwriting may be read later.
    private var target: SearchTarget?
    /// A match revealed before its page's text boxes were read: revealed again, with its box, once they are.
    private var revealWhenLoaded: DocumentSearch.Match?
    private var scope = DocumentSearch.Scope.notes
    private var results = DocumentSearch.search(SearchQuery(""), entries: [], pages: [])
    private var matches: [DocumentSearch.Match] = []
    private var cursor = MatchCursor(count: 0)
    private var searchTask: Task<Void, Never>?

    // Index state.
    private let engine: LibrarySearchEngine
    /// PDF text and text boxes of pages the session has not loaded, from the package files.
    private var diskEntries: [IndexEntry] = []
    private var diskTask: Task<Void, Never>?
    private let recognizer = HandwritingRecognizer()
    private let store: HandwritingStore
    /// Recognised handwriting per page, with the session revision it was read at.
    private var handwriting: [PageID: (revision: UInt64, ink: RecognizedInk)] = [:]
    private var recognitionTask: Task<Void, Never>?
    private var recognitionProgress: (done: Int, total: Int)?
    /// M12 (b): new handwriting results search again at most once per `resultSearchSpacing` during a
    /// pass (each search walks every page on the main thread).
    private static let resultSearchSpacing: Duration = .milliseconds(250)
    private var lastResultSearch = ContinuousClock.now - .seconds(1)
    private var resultSearch: Task<Void, Never>?
    private var undoObserver: NSObjectProtocol?
    private var inkDebounce: Task<Void, Never>?

    // Highlight geometry caches.
    private var pdfDocuments: [String: PDFDocument?] = [:]

    /// The handwriting cache folder, shared with the PDF export's text layer.
    var handwritingCacheDirectory: URL { host.supportDirectory.appending(path: "Handwriting", directoryHint: .isDirectory) }

    init(host: Host, stack: PageStackView) {
        self.host = host
        self.stack = stack
        engine = LibrarySearchEngine(cacheDirectory: host.supportDirectory.appending(path: "SearchIndex", directoryHint: .isDirectory),
                                     maxConcurrentBuilds: 1)
        store = HandwritingStore(directory: host.supportDirectory.appending(path: "Handwriting", directoryHint: .isDirectory))
        super.init()
    }

    /// Adds the panel over the sidebar column, the find bar under the pages and the highlight layer.
    /// `above`: the subview the panel and find bar go right above (nil: on top).
    func install(in view: UIView, column: UIView, above: UIView? = nil) {
        panel.isHidden = true
        findBar.isHidden = true
        var below = above
        for v in [panel, findBar] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            if let b = below, b.superview === view { view.insertSubview(v, aboveSubview: b) } else { view.addSubview(v) }
            below = v
        }
        NSLayoutConstraint.activate([
            panel.leadingAnchor.constraint(equalTo: column.leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: column.trailingAnchor),
            panel.topAnchor.constraint(equalTo: column.topAnchor),
            panel.bottomAnchor.constraint(equalTo: column.bottomAnchor),
            findBar.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            findBar.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            findBar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        // The find bar runs to the bottom edge, its row in the top 50 pt
        // above the home indicator, as on boards.
        for c in findBar.constraints where c.firstAttribute == .height && c.secondItem == nil { c.isActive = false }
        findBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -50).isActive = true
        // "..." in the panel header, as on boards: Search Handwriting is Settings'
        // Index PDF and Handwritten Notes.
        // Weak here too: the inner `[weak self]` alone makes this outer closure hold the controller strongly, and the
        // panel keeps its menu, so every editor left kept its search controller and, through it, its page stack and
        // slots (a tab memory leak).
        panel.moreMenu = UIMenu(children: [UIDeferredMenuElement.nibUncached { [weak self] done in
            let on = EditorPreferences.current.indexHandwriting
            done([UIAction(title: "Search Handwriting", image: NibIcon.image("pen"), state: on ? .on : .off) { [weak self] _ in
                EditorPreferences.update { $0.indexHandwriting = !on }
                self?.handwritingSettingChanged()
            }])
        }])
        panel.field.delegate = self
        panel.field.addAction(UIAction { [weak self] _ in self?.queryChanged() }, for: .editingChanged)
        panel.scope.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            scope = panel.scope.selectedSegmentIndex == 1 ? .outlines : .notes
            runSearch(resetCursor: true)
        }, for: .valueChanged)
        panel.table.dataSource = self
        panel.table.delegate = self
        highlights.isHidden = true
        stack.content.addSubview(highlights)
        updateEmptyState()
    }

    // MARK: Opening and closing

    /// The toolbar Search button and Cmd-F: opens the panel and focuses the field (a second tap closes it).
    func toggle() {
        if isPanelShown { closePanel() } else { open() }
    }

    func open() {
        guard host.session() != nil else { return }
        isActive = true
        if !isPanelShown {
            isPanelShown = true
            openedColumn = !host.isColumnShown()
            if openedColumn { host.showColumn(true) }
            panel.isHidden = false
            panel.superview?.bringSubviewToFront(panel)
            host.searchButton.isSelected = true
            host.panelShown(true)
        }
        panel.field.becomeFirstResponder()
        startIndexing()
        updateChrome()
        AppTips.center.used(.searchInk) // tip 8: search is in use (onboarding L3)
    }

    /// The panel's X: the panel goes; the find bar and highlights stay while there is a query.
    func closePanel() {
        guard isPanelShown else { return }
        isPanelShown = false
        panel.field.resignFirstResponder()
        panel.isHidden = true
        host.searchButton.isSelected = false
        if openedColumn { host.showColumn(false) }
        host.panelShown(false)
        openedColumn = false
        if query.isEmpty { end() } else { updateChrome() }
    }

    /// The sidebar button while the panel covers the column: back to the pages, column stays.
    func yieldColumn() {
        guard isPanelShown else { return }
        openedColumn = false
        closePanel()
    }

    /// Find bar Close: search ends, highlights go, background recognition stops.
    func end() {
        target = nil
        if isPanelShown {
            openedColumn = openedColumn && host.isColumnShown()
            closePanel()
        }
        isActive = false
        panel.field.text = ""
        query = SearchQuery("")
        searchTask?.cancel()
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionProgress = nil
        results = DocumentSearch.search(query, entries: [], pages: [])
        matches = []
        cursor = MatchCursor(count: 0)
        panel.table.reloadData()
        updateChrome()
    }

    // MARK: Index

    private func startIndexing() {
        if diskTask == nil {
            let url = host.packageURL()
            diskTask = Task { [weak self, engine] in
                let index = try? await engine.index(for: url)
                guard let self else { return }
                diskEntries = index?.entries.filter { [.pdf, .text].contains($0.source) } ?? []
                runSearch(resetCursor: false)
            }
        }
        if undoObserver == nil, let session = host.session() {
            undoObserver = NotificationCenter.default.addObserver(
                forName: .NSUndoManagerDidCloseUndoGroup, object: session.undoManager, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.inkMayHaveChanged() }
                }
            for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
                NotificationCenter.default.addObserver(forName: name, object: session.undoManager, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.inkMayHaveChanged() }
                }
            }
        }
        recognizeHandwriting()
    }

    /// An edit closed an undo group (ink, text box, outline). While search is on, search again for
    /// typed changes now and read changed ink once the pen has been still for 1.5 s.
    private func inkMayHaveChanged() {
        guard isActive else { return }
        runSearch(resetCursor: false)
        inkDebounce?.cancel()
        inkDebounce = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard let self, !Task.isCancelled, isActive else { return }
            recognizeHandwriting()
        }
    }

    /// Reads every page whose ink changed since it was last read (all pages the first time), one at
    /// a time, the page on screen first. Cached results come back without recognising again.
    private func recognizeHandwriting() {
        // Settings > Handwriting Recognition > Index PDF and Handwritten Notes: off means no
        // handwriting is read for search; typed text and PDF text are still found.
        guard EditorPreferences.current.indexHandwriting else { return }
        guard recognitionTask == nil, let session = host.session() else { return }
        let start = host.currentPage()
        let ids = session.pages.map(\.id)
        let order = ids.indices.sorted { abs($0 - start) < abs($1 - start) }
        // Recognised text of a locked notebook stays in memory (document lock).
        let recognizer = recognizer, store = store, caches = !PackageFiles.isLocked(host.packageURL())
        recognitionTask = Task { [weak self] in
            var done = 0
            for i in order {
                guard let self, !Task.isCancelled, let session = host.session(), i < session.pages.count else { break }
                let id = session.pages[i].id
                if handwriting[id]?.revision == session.revision(of: id), handwriting[id] != nil {
                    done += 1
                    continue
                }
                recognitionProgress = (done, order.count)
                updateStatus()
                guard let drawing = await session.loadedInk(i), let index = session.index(of: id) else {
                    done += 1
                    continue
                }
                let revision = session.revision(of: session.pages[index].id)
                let work = Task.detached(priority: .utility) { () -> RecognizedInk? in
                    // Keyed on the page's file bytes as a save writes them, as library search keys them.
                    let key = HandwritingCacheKey.make(ink: PageInk.encode(drawing).data, recognizer: recognizer.configuration)
                    if let cached = await store.value(for: key) { return cached }
                    // M12 (b): Vision through the background scheduler, so it never starts while the
                    // pen is down and spaces out when hot or in Low Power Mode. Nil: cancelled while
                    // waiting, or handwriting indexing was turned off.
                    guard let ink = await recognizer.recognizeInBackground(drawing) else { return nil }
                    if caches { await store.store(ink, for: key) }
                    return ink
                }
                // Search closed: the page waiting for its turn is dropped, not read later.
                let ink = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
                guard !Task.isCancelled else { break }
                guard let ink else {
                    done += 1
                    continue
                }
                handwriting[id] = (revision, ink)
                done += 1
                if !ink.isEmpty { searchForNewResults() }
            }
            guard let self else { return }
            recognitionTask = nil
            recognitionProgress = nil
            updateStatus()
            // Ink changed while this pass ran: go again for those pages.
            if isActive, let session = host.session(),
               session.pages.contains(where: { handwriting[$0.id]?.revision != session.revision(of: $0.id) && $0.ink != nil }) {
                inkMayHaveChanged()
            }
        }
    }

    /// Everything searchable now: live text boxes and outline, PDF text and unloaded pages' text
    /// boxes from the package index, and the handwriting read so far.
    private func entries() -> [IndexEntry] {
        guard let session = host.session() else { return [] }
        var out: [IndexEntry] = []
        var live = Set<PageID>()
        for page in session.pages {
            guard let objects = page.objects else { continue }
            live.insert(page.id)
            for layer in objects.layers {
                for case .text(let box) in layer.sortedItems where !box.text.isEmpty {
                    out.append(IndexEntry(source: .text, pageId: page.id, itemId: box.header.id, text: box.text))
                }
            }
        }
        for entry in diskEntries {
            if entry.source == .text, let id = entry.pageId, live.contains(id) { continue }
            out.append(entry)
        }
        func outline(_ items: [OutlineEntry]) {
            for item in items {
                out.append(IndexEntry(source: .outline, pageId: item.pageId, itemId: item.id, text: item.title))
                outline(item.children)
            }
        }
        outline(host.outline())
        for page in session.pages {
            if let ink = handwriting[page.id]?.ink, !ink.isEmpty {
                out.append(IndexEntry(source: .handwriting, pageId: page.id, itemId: ink.engine, text: ink.text))
            }
        }
        return out
    }

    // MARK: Searching

    /// Pages were added, removed or reordered: indices in the results are stale.
    func pagesChanged() {
        guard isActive else { return }
        runSearch(resetCursor: false)
        inkMayHaveChanged()
    }

    private func queryChanged() {
        target = nil
        searchTask?.cancel()
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard let self, !Task.isCancelled else { return }
            query = SearchQuery(panel.field.text ?? "")
            runSearch(resetCursor: true)
        }
    }

    /// Search Handwriting was turned on or off from the panel's "..." menu.
    private func handwritingSettingChanged() {
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionProgress = nil
        if !EditorPreferences.current.indexHandwriting { handwriting = [:] }
        recognizeHandwriting()
        runSearch(resetCursor: false)
    }

    /// M12 (b): a recognised page searches again now, or once `resultSearchSpacing` after the last
    /// such search when pages come in quickly (cached results of a whole notebook).
    private func searchForNewResults() {
        guard resultSearch == nil else { return }
        let wait = Self.resultSearchSpacing - (ContinuousClock.now - lastResultSearch)
        guard wait > .zero else {
            lastResultSearch = .now
            return runSearch(resetCursor: false)
        }
        resultSearch = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard let self else { return }
            resultSearch = nil
            lastResultSearch = .now
            runSearch(resetCursor: false)
        }
    }

    private func runSearch(resetCursor: Bool) {
        guard isActive, let session = host.session() else { return }
        let previous = cursor.position.map { matches[$0] }
        results = DocumentSearch.search(query, entries: entries(), pages: session.pages.map(\.id), scope: scope)
        matches = results.matches
        if resetCursor || previous == nil {
            cursor = MatchCursor(matches, startingAt: host.currentPage())
            if resetCursor, let m = cursor.position.map({ matches[$0] }) { reveal(m) }
        } else if let previous {
            // Keep the current match when new pages come in; else the nearest one after it.
            let same = matches.firstIndex { $0.pageId == previous.pageId && $0.source == previous.source && $0.range == previous.range }
            cursor = MatchCursor(count: matches.count, position: same ?? matches.firstIndex { $0.pageIndex >= previous.pageIndex } ?? 0)
        }
        if let t = target, Date() >= t.until { target = nil }
        if let t = target, let i = matches.firstIndex(where: t.isMatch) {
            target = nil
            cursor.select(i)
            reveal(matches[i])
        }
        panel.table.reloadData()
        updateChrome()
    }

    private func step(forward: Bool) {
        target = nil
        guard !matches.isEmpty else { return }
        if forward { cursor.next() } else { cursor.previous() }
        if let p = cursor.position { reveal(matches[p]) }
        updateChrome()
    }

    /// A library search hit (`OpenPlace`): searches for its words with the find bar and highlights, without the panel,
    /// and makes the hit's own match current (on `page`, in its text box when known).
    func showMatch(_ match: OpenPlace.Match, page: PageID?) {
        guard host.session() != nil else { return }
        searchTask?.cancel()
        isActive = true
        scope = match.source == .outline ? .outlines : .notes
        panel.scope.selectedSegmentIndex = scope == .outlines ? 1 : 0
        panel.field.text = match.query
        query = SearchQuery(match.query)
        target = page.map { SearchTarget(page: $0, source: match.source, itemId: match.itemId,
                                         until: Date().addingTimeInterval(3)) }
        startIndexing()
        runSearch(resetCursor: true)
    }

    func findNext() { if isActive { step(forward: true) } else { open() } }
    func findPrevious() { if isActive { step(forward: false) } else { open() } }

    // MARK: Chrome

    private func updateChrome() {
        let showBar = isActive && !query.isEmpty
        if findBar.isHidden == showBar {
            findBar.isHidden = !showBar
            // iPhone: the find bar comes over the bottom tool row (as Safari's does) until it is closed.
            if showBar, PhoneLayout.isOn { findBar.superview?.bringSubviewToFront(findBar) }
            host.findBarShown(showBar)
        }
        stack.bottomInset = showBar ? 70 : PageStackView.baseBottomInset
        if showBar {
            var count = results.summary
            if let label = cursor.label, matches.count > 1 { count = "\(label), " + count }
            findBar.update(query: query.text.trimmingCharacters(in: .whitespaces), count: count, canMove: !matches.isEmpty)
        }
        updateStatus()
        updateEmptyState()
        layoutHighlights()
    }

    private func updateStatus() {
        var parts: [String] = []
        // Once there are results the line says what was found, not that
        // handwriting is still being read (it stayed over the results until the last page was read).
        // Later pages still add their matches to the list and the summary as they are read.
        if !query.isEmpty, !results.isEmpty {
            parts.append(results.summary)
        } else if let p = recognitionProgress {
            parts.append("Reading handwriting: page \(min(p.done + 1, p.total)) of \(p.total)")
        }
        panel.status.text = parts.joined(separator: "\n")
        #if DEBUG
        // For GUI checks: which engine read how many pages.
        var engineCounts: [String: Int] = [:]
        for (_, value) in handwriting where !value.ink.isEmpty { engineCounts[value.ink.engine, default: 0] += 1 }
        let engines = engineCounts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
        let texts = handwriting.values.filter { !$0.ink.isEmpty }.map { "[\($0.ink.engine):\($0.ink.text.prefix(80))]" }.joined()
        panel.status.accessibilityValue = "matches=\(results.matchCount);pages=\(results.pages.count);hw=\(handwriting.count);engines=\(engines);text=\(texts)"
        #endif
    }

    private func updateEmptyState() {
        panel.setEmptyArt(query.isEmpty)  // the empty-search drawing
        if query.isEmpty {
            panel.empty.text = "Search text boxes, handwriting, PDF text and outlines."
            panel.empty.isHidden = false
        } else if results.isEmpty, recognitionProgress == nil {
            panel.empty.text = "No results for \u{201C}\(query.text)\u{201D}"
            panel.empty.isHidden = false
        } else {
            panel.empty.isHidden = true
        }
    }

    // MARK: Table

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { results.pages.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: SearchResultCell.reuseID, for: indexPath) as! SearchResultCell
        let page = results.pages[indexPath.row]
        cell.configure(page)
        loadThumbnail(page.pageId, into: cell)
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let page = results.pages[indexPath.row]
        if let i = matches.firstIndex(where: { $0.pageId == page.pageId }) {
            cursor.select(i)
            reveal(matches[i])
        } else {
            stack.scrollTo(page: page.pageIndex)
        }
        // iPhone: the results cover the page; a pick shows it, with the find bar to step through the matches.
        if PhoneLayout.isOn {
            openedColumn = true
            closePanel()
            return
        }
        updateChrome()
    }

    private func loadThumbnail(_ id: PageID, into cell: SearchResultCell) {
        guard let session = host.session(), let i = session.index(of: id) else { return }
        let page = session.pages[i]
        let key = ThumbnailKey(page: id, revision: session.revision(of: id),
                               pixelWidth: ThumbnailKey.pixelWidth(pointWidth: SearchResultCell.thumbBox.width,
                                                                   screenScale: cell.traitCollection.displayScale))
        if let image = thumbnails.image(for: key) { return cell.thumb.image = image }
        cell.thumb.image = thumbnails.placeholder(for: id)
        if page.ink == nil { session.ensureLoaded(i) }
        thumbnails.request(key, paper: page.paper, size: page.size, rotation: page.rotation, drawing: page.ink,
                           objects: page.objects,
                           assetRoot: host.packageURL()) { [weak cell] _, image in
            guard let cell, cell.pageId == id else { return }
            cell.thumb.image = image
        }
    }

    // MARK: UITextFieldDelegate

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        // Return: next match, as in a find bar.
        searchTask?.cancel()
        query = SearchQuery(textField.text ?? "")
        if matches.isEmpty || query != results.query { runSearch(resetCursor: true) } else { step(forward: true) }
        return false
    }

    // MARK: Navigation and highlights

    /// Scrolls so the match is on screen: its box when known, else the top of its page.
    private func reveal(_ match: DocumentSearch.Match) {
        guard match.pageIndex < stack.layout.rects.count else { return }
        let boxes = pageBoxes(for: match)
        let page = stack.layout.rects[match.pageIndex]
        guard let box = boxes.first else {
            if match.source == .text, let pages = host.session()?.pages, pages.indices.contains(match.pageIndex),
               pages[match.pageIndex].objects == nil { revealWhenLoaded = match }
            stack.scrollTo(page: match.pageIndex)
            return layoutHighlights()
        }
        revealWhenLoaded = nil
        let s = stack.scale
        let target = CGRect(x: (page.minX + box.minX) * s, y: (page.minY + box.minY) * s,
                            width: box.width * s, height: box.height * s)
        let visible = stack.scroll.convert(stack.scroll.bounds, to: stack.content)
            .inset(by: UIEdgeInsets(top: stack.topInset, left: 0, bottom: 80, right: 0))
        if !visible.contains(target) {
            let scroll = stack.scroll
            let y = target.midY * scroll.zoomScale - scroll.bounds.height / 2
            let maxY = max(-scroll.adjustedContentInset.top, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
            var x = scroll.contentOffset.x
            let tx = target.midX * scroll.zoomScale
            if tx < x || tx > x + scroll.bounds.width {
                x = min(max(-scroll.adjustedContentInset.left, tx - scroll.bounds.width / 2),
                        max(0, scroll.contentSize.width - scroll.bounds.width))
            }
            scroll.setContentOffset(CGPoint(x: x, y: min(max(-scroll.adjustedContentInset.top, y), maxY)), animated: false)
            stack.updateVisible()
        }
        layoutHighlights()
    }

    /// A page's ink and text boxes were read: its matches can be drawn now, and a match revealed before it was read
    /// is revealed again with its box (a library search hit opens the notebook at a page not read yet).
    func pageLoaded(_ index: Int) {
        guard isActive else { return }
        if let m = revealWhenLoaded, m.pageIndex == index, let p = cursor.position, p < matches.count, matches[p] == m {
            revealWhenLoaded = nil
            return reveal(m)
        }
        layoutHighlights()
    }

    /// Called when the pages scrolled or zoomed (and baked): boxes move with the baked scale.
    func stackDidScroll() {
        if isActive { layoutHighlights() }
    }

    func layoutHighlights() {
        guard isActive, !query.isEmpty, !matches.isEmpty, host.session() != nil else {
            highlights.isHidden = true
            return
        }
        highlights.isHidden = false
        highlights.frame = stack.content.bounds
        stack.content.bringSubviewToFront(highlights)
        let visible = stack.scroll.convert(stack.scroll.bounds, to: stack.content).insetBy(dx: -200, dy: -400)
        let s = stack.scale
        var boxes: [SearchHighlightView.Box] = []
        for (i, m) in matches.enumerated() {
            guard m.pageIndex < stack.layout.rects.count else { continue }
            let page = stack.layout.rects[m.pageIndex]
            let pageRect = CGRect(x: page.minX * s, y: page.minY * s, width: page.width * s, height: page.height * s)
            guard pageRect.intersects(visible) else { continue }
            for b in pageBoxes(for: m) {
                boxes.append(.init(rect: CGRect(x: (page.minX + b.minX) * s, y: (page.minY + b.minY) * s,
                                                width: b.width * s, height: b.height * s),
                                   isCurrent: cursor.position == i))
            }
        }
        highlights.show(boxes)
    }

    /// Where a match is on its page, in page points. Empty when unknown (outline titles).
    private func pageBoxes(for match: DocumentSearch.Match) -> [CGRect] {
        guard let session = host.session(), let index = session.index(of: match.pageId) else { return [] }
        let page = session.pages[index]
        let hits = results.pages.first { $0.pageId == match.pageId }?.hits ?? []
        guard match.hit < hits.count else { return [] }
        switch match.source {
        case .text:
            return textBoxes(page: page, itemId: match.itemId, range: match.range)
        case .pdf:
            return pdfBoxes(page: page, range: match.range)
        case .handwriting:
            guard let ink = handwriting[page.id]?.ink else { return [] }
            return ink.boxes(for: match.range).map { CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.h) }
        case .outline, .title:
            return []
        }
    }

    private func textBoxes(page: EditorPage, itemId: String?, range: Range<Int>) -> [CGRect] {
        guard let objects = page.objects, let itemId else { return [] }
        var object: TextObject?
        for layer in objects.layers {
            for case .text(let box) in layer.items where box.header.id == itemId { object = box }
        }
        guard let t = object, range.upperBound <= (t.text as NSString).length else { return [] }
        let p = t.style.padding
        let frame = t.header.frame
        let storage = NSTextStorage(attributedString: TextAttributes.attributed(t, scale: 1))
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: max(1, frame.w - 2 * p), height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: range.lowerBound, length: range.count),
                                       actualCharacterRange: nil)
        var rects: [CGRect] = []
        layout.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                       in: container) { r, _ in
            rects.append(r.offsetBy(dx: frame.x + p, dy: frame.y + p))
        }
        guard t.header.rotation != 0 else { return rects }
        // Rotated box: the rotated rectangles' bounds (about the box centre).
        let c = CGPoint(x: frame.x + frame.w / 2, y: frame.y + frame.h / 2)
        let rot = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: t.header.rotation).translatedBy(x: -c.x, y: -c.y)
        return rects.map { $0.applying(rot) }
    }

    private func pdfBoxes(page: EditorPage, range: Range<Int>) -> [CGRect] {
        guard page.paper.kind == .pdf, let asset = page.paper.asset, let pageIndex = page.paper.pageIndex else { return [] }
        if pdfDocuments[asset] == nil {
            let doc = PackageFiles.isLocked(host.packageURL().appending(path: asset)) ? (try? PackageFiles.read(host.packageURL().appending(path: asset))).flatMap(PDFDocument.init(data:)) : PDFDocument(url: host.packageURL().appending(path: asset))
            if let doc, doc.isLocked { _ = doc.unlock(withPassword: "") }
            pdfDocuments[asset] = doc
        }
        guard let doc = pdfDocuments[asset] ?? nil, let pdfPage = doc.page(at: pageIndex), let ref = pdfPage.pageRef,
              let transform = PDFPaperRenderer.pageTransform(for: ref, box: PDFPaperRenderer.box(for: page.paper), pageSize: page.size),
              let selection = pdfPage.selection(for: NSRange(location: range.lowerBound, length: range.count))
        else { return [] }
        let lines = selection.selectionsByLine()
        return (lines.isEmpty ? [selection] : lines).map { $0.bounds(for: pdfPage).applying(transform) }.filter { !$0.isEmpty }
    }
}
