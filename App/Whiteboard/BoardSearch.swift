import UIKit
import NibInkFile
import NibFormat
import NibStore
import NibSearch
import NibEditing
import NibInk

/// Search on a whiteboard. The notebook's
/// pieces, used as they are: `NotebookSearchPanel` over the boards sidebar column, the
/// `FindBar` at the bottom of the board, `SearchHighlightView` boxes over the matches.
///
/// Sources: text boxes, sticky notes and shape labels (live for the board on screen, from the
/// package for the others) and handwriting read on the device (`HandwritingRecognizer`, cached by
/// ink hash in `Application Support/Nib/Handwriting/`, the same cache as notebooks). A result row is
/// one board; picking a match switches to its board and centres it. Nothing runs until search opens.

@MainActor
final class BoardSearchController: NSObject, UITableViewDataSource, UITableViewDelegate, UITextFieldDelegate {
    private weak var board: WhiteboardViewController?
    private lazy var panel = NotebookSearchPanel(onClose: { [weak self] in self?.closePanel() })
    private lazy var findBar = FindBar(onClose: { [weak self] in self?.end() },
                                       onPrevious: { [weak self] in self?.step(forward: false) },
                                       onNext: { [weak self] in self?.step(forward: true) })
    private let highlights = SearchHighlightView()

    private(set) var isActive = false
    private(set) var isPanelShown = false
    private var openedSidebar = false

    private var query = SearchQuery("")
    /// A library search hit to make current once the search finds it (`showMatch`); handwriting may be read later.
    private var target: SearchTarget?
    private var results = DocumentSearch.search(SearchQuery(""), entries: [], pages: [])
    private var matches: [DocumentSearch.Match] = []
    private var cursor = MatchCursor(count: 0)
    private var searchTask: Task<Void, Never>?

    private let recognizer = HandwritingRecognizer()
    private let store: HandwritingStore
    /// Typed text of boards that are not on screen, read from the package once per search.
    private var diskText: [String: [IndexEntry]] = [:]
    /// Item frames of those boards, for highlights after switching (board coordinates).
    private var diskItems: [String: [PageItem]] = [:]
    /// Recognised handwriting per board with the hash of the ink it was read from.
    private var handwriting: [String: (key: String, ink: RecognizedInk)] = [:]
    private var recognitionTask: Task<Void, Never>?
    private var recognitionProgress: (done: Int, total: Int)?
    private var inkDebounce: Task<Void, Never>?
    private var offsetWatch: NSKeyValueObservation?
    private var zoomWatch: NSKeyValueObservation?
    private var pendingReveal: DocumentSearch.Match?

    init(board: WhiteboardViewController) {
        self.board = board
        let support = board.root?.support ?? URL.applicationSupportDirectory.appending(path: "Nib", directoryHint: .isDirectory)
        store = HandwritingStore(directory: support.appending(path: "Handwriting", directoryHint: .isDirectory))
        super.init()
    }

    /// Panel over the sidebar column, find bar at the bottom of the board, highlights above the ink.
    func install() {
        guard let board else { return }
        let view = board.view!, column = board.sidebar, canvas = board.boardView
        panel.isHidden = true
        findBar.isHidden = true
        highlights.isHidden = true
        highlights.translatesAutoresizingMaskIntoConstraints = false
        view.insertSubview(highlights, aboveSubview: canvas)
        for v in [panel, findBar] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        NSLayoutConstraint.activate([
            highlights.leadingAnchor.constraint(equalTo: canvas.leadingAnchor),
            highlights.trailingAnchor.constraint(equalTo: canvas.trailingAnchor),
            highlights.topAnchor.constraint(equalTo: canvas.topAnchor),
            highlights.bottomAnchor.constraint(equalTo: canvas.bottomAnchor),
            panel.leadingAnchor.constraint(equalTo: column.leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: column.trailingAnchor),
            panel.topAnchor.constraint(equalTo: column.topAnchor),
            panel.bottomAnchor.constraint(equalTo: column.bottomAnchor),
        ])
        // A square slab glued to the bottom edge read as broken; the find bar floats as a rounded capsule beside the zoom
        // capsule (bottoms level, 16 pt clear of it and of the board's edge), so the zoom capsule stays put.
        let zoom = board.zoomCapsule
        let width = findBar.widthAnchor.constraint(equalToConstant: 620)
        width.priority = .defaultLow
        let centre = findBar.centerXAnchor.constraint(equalTo: canvas.centerXAnchor)
        centre.priority = UILayoutPriority(500)
        if PhoneLayout.isOn {
            // iPhone: the find bar takes the bottom tool row's place (`findBarShown`), across the window.
            NSLayoutConstraint.activate([
                width, centre,
                findBar.leadingAnchor.constraint(greaterThanOrEqualTo: canvas.leadingAnchor, constant: 8),
                findBar.trailingAnchor.constraint(lessThanOrEqualTo: canvas.trailingAnchor, constant: -8),
                findBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -4),
            ])
        } else {
            NSLayoutConstraint.activate([
                width, centre,
                findBar.leadingAnchor.constraint(greaterThanOrEqualTo: zoom.trailingAnchor, constant: 16),
                findBar.trailingAnchor.constraint(lessThanOrEqualTo: canvas.trailingAnchor, constant: -16),
                findBar.bottomAnchor.constraint(equalTo: zoom.bottomAnchor),
            ])
        }
        findBar.layer.cornerRadius = 16
        findBar.layer.cornerCurve = .continuous
        findBar.layer.shadowColor = UIColor.black.cgColor
        findBar.layer.shadowOpacity = 0.18
        findBar.layer.shadowRadius = 10
        findBar.layer.shadowOffset = CGSize(width: 0, height: 3)
        // The search panel, with Notes /
        // Outlines (a board has no outline, so Outlines lists nothing) and "..." in the header.
        panel.scope.addAction(UIAction { [weak self] _ in self?.runSearch(resetCursor: true) }, for: .valueChanged)
        // Weak here too: the inner `[weak self]` alone makes this outer closure hold the controller strongly, and the
        // panel keeps its menu, so every board left kept its search controller (the notebook editor had the same leak).
        panel.moreMenu = UIMenu(children: [UIDeferredMenuElement.nibUncached { [weak self] done in
            let on = EditorPreferences.current.indexHandwriting
            done([UIAction(title: "Search Handwriting", image: NibIcon.image("pen"), state: on ? .on : .off) { [weak self] _ in
                EditorPreferences.update { $0.indexHandwriting = !on }
                self?.handwritingSettingChanged()
            }])
        }])
        panel.accessibilityIdentifier = "board.search.panel"
        panel.field.delegate = self
        panel.field.addAction(UIAction { [weak self] _ in self?.queryChanged() }, for: .editingChanged)
        panel.table.dataSource = self
        panel.table.delegate = self
        offsetWatch = canvas.canvas.observe(\.contentOffset, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.layoutHighlights() }
        }
        zoomWatch = canvas.canvas.observe(\.zoomScale, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.layoutHighlights() }
        }
        updateEmptyState()
    }

    func setChromeStyle(_ style: UIUserInterfaceStyle) {
        panel.overrideUserInterfaceStyle = style
        findBar.overrideUserInterfaceStyle = style
    }

    // MARK: Opening and closing

    func toggle() { if isPanelShown { closePanel() } else { open() } }

    func open() {
        guard let board, board.package != nil else { return }
        isActive = true
        if !isPanelShown {
            isPanelShown = true
            openedSidebar = !board.isSidebarShown
            if openedSidebar { board.setSidebar(shown: true) }
            panel.isHidden = false
            panel.superview?.bringSubviewToFront(panel)
            board.topBar.searchButton.isSelected = true
        }
        panel.field.becomeFirstResponder()
        startIndexing()
        updateChrome()
    }

    func closePanel() {
        guard isPanelShown else { return }
        isPanelShown = false
        panel.field.resignFirstResponder()
        panel.isHidden = true
        board?.topBar.searchButton.isSelected = false
        if openedSidebar { board?.setSidebar(shown: false) }
        openedSidebar = false
        if query.isEmpty { end() } else { updateChrome() }
    }

    /// The sidebar was closed with the panel on it (the sidebar button or its X): the panel goes,
    /// the find bar stays while there is a query.
    func sidebarClosed() {
        guard isPanelShown else { return }
        openedSidebar = false
        closePanel()
    }

    func end() {
        target = nil
        if isPanelShown { closePanel() }
        isActive = false
        panel.field.text = ""
        query = SearchQuery("")
        searchTask?.cancel()
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionProgress = nil
        diskText = [:]
        diskItems = [:]
        results = DocumentSearch.search(query, entries: [], pages: [])
        matches = []
        cursor = MatchCursor(count: 0)
        panel.table.reloadData()
        updateChrome()
    }

    // MARK: Index

    /// Reads the other boards' text from the package, then their handwriting, the board on screen first.
    private func startIndexing() {
        guard recognitionTask == nil, let board, let package = board.package else { return }
        let ids = board.boards.map(\.id)
        let currentID = board.current?.id
        let order = ids.sorted { a, b in (a == currentID ? 0 : 1) < (b == currentID ? 0 : 1) }
        let readInk = EditorPreferences.current.indexHandwriting
        let recognizer = recognizer, store = store
        let caches = !PackageFiles.isLocked(board.url)
        recognitionTask = Task { [weak self] in
            var done = 0
            for id in order {
                guard let self, !Task.isCancelled, let board = self.board else { break }
                recognitionProgress = (done, order.count)
                updateStatus()
                var drawing: NibDrawing?
                if id == board.current?.id {
                    // The recogniser reads Nib's model (stage 5d); the board's, as it shows (stage 5f).
                    if readInk { drawing = board.boardView.boardDrawing }
                } else if let content = try? await package.loadBoard(id) {
                    diskItems[id] = content.objects
                    diskText[id] = Self.textEntries(content.objects, board: id)
                    runSearch(resetCursor: false)
                    if readInk {
                        let files = content.ink.map(\.data)
                        drawing = await Task.detached(priority: .utility) { BoardInkStore.read(files).drawing }.value
                    }
                }
                if let drawing, !drawing.strokes.isEmpty {
                    // Keyed on the board's strokes as one ink file, as pages are keyed (`PageInk.encode`).
                    let data = PageInk.encode(drawing).data
                    let key = HandwritingCacheKey.make(ink: data, recognizer: recognizer.configuration)
                    if handwriting[id]?.key != key {
                        let ink = await Task.detached(priority: .utility) { () -> RecognizedInk in
                            if let cached = await store.value(for: key) { return cached }
                            let ink = await recognizer.recognize(drawing)
                            if caches { await store.store(ink, for: key) }
                            return ink
                        }.value
                        guard !Task.isCancelled else { break }
                        handwriting[id] = (key, ink)
                        if !ink.isEmpty { runSearch(resetCursor: false) }
                    }
                } else {
                    handwriting[id] = nil
                }
                done += 1
            }
            guard let self else { return }
            recognitionTask = nil
            recognitionProgress = nil
            updateStatus()
            updateEmptyState()
        }
    }

    /// The board on screen changed (ink or objects): typed text is searched again now, ink once the
    /// pen has been still for 1.5 s.
    func boardEdited() {
        guard isActive else { return }
        runSearch(resetCursor: false)
        inkDebounce?.cancel()
        inkDebounce = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard let self, !Task.isCancelled, isActive, recognitionTask == nil else { return }
            startIndexing()
        }
    }

    /// Another board is on screen: its typed text comes live from the canvas now.
    func boardShown() {
        guard isActive else { return }
        if let id = board?.current?.id { diskText[id] = nil }
        runSearch(resetCursor: false)
        if let m = pendingReveal {
            pendingReveal = nil
            reveal(m)
        }
    }

    nonisolated static func textEntries(_ items: [PageItem], board id: String) -> [IndexEntry] {
        var out: [IndexEntry] = []
        for item in items {
            switch item {
            case .text(let t) where !t.text.isEmpty:
                out.append(IndexEntry(source: .text, pageId: PageID(id), itemId: t.header.id, text: t.text))
            case .shape(let s):
                if let label = s.label, !label.text.isEmpty {
                    out.append(IndexEntry(source: .text, pageId: PageID(id), itemId: s.header.id, text: label.text))
                }
            default: break
            }
        }
        return out
    }

    private func entries() -> [IndexEntry] {
        guard let board else { return [] }
        var out: [IndexEntry] = []
        let currentID = board.current?.id
        if let currentID { out += Self.textEntries(board.boardView.items, board: currentID) }
        for b in board.boards where b.id != currentID { out += diskText[b.id] ?? [] }
        for b in board.boards {
            if let ink = handwriting[b.id]?.ink, !ink.isEmpty {
                out.append(IndexEntry(source: .handwriting, pageId: PageID(b.id), itemId: ink.engine, text: ink.text))
            }
        }
        return out
    }

    // MARK: Searching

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

    private var currentIndex: Int {
        guard let board, let id = board.current?.id else { return 0 }
        return board.boards.firstIndex { $0.id == id } ?? 0
    }

    private func runSearch(resetCursor: Bool) {
        guard isActive, let board else { return }
        let previous = cursor.position.flatMap { $0 < matches.count ? matches[$0] : nil }
        // Outlines: a board has none, so the list is empty (the notebook's Outlines lists outline titles).
        let outlines = panel.scope.selectedSegmentIndex == 1
        results = DocumentSearch.search(query, entries: outlines ? [] : entries(), pages: board.boards.map { PageID($0.id) },
                                        scope: .notes)
        matches = results.matches
        if resetCursor || previous == nil {
            cursor = MatchCursor(matches, startingAt: currentIndex)
            if resetCursor, let m = cursor.position.map({ matches[$0] }) { reveal(m) }
        } else if let previous {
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

    /// "..." > Search Handwriting (Settings' Index PDF and Handwritten Notes) changed.
    private func handwritingSettingChanged() {
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionProgress = nil
        if !EditorPreferences.current.indexHandwriting { handwriting = [:] }
        if isActive { startIndexing() }
        runSearch(resetCursor: false)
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
        guard let board, board.package != nil else { return }
        searchTask?.cancel()
        isActive = true
        panel.scope.selectedSegmentIndex = 0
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
        findBar.isHidden = !showBar
        board?.findBarShown(showBar)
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
        if let p = recognitionProgress, p.total > 1 || !query.isEmpty {
            parts.append("Reading handwriting: board \(min(p.done + 1, p.total)) of \(p.total)")
        }
        if !query.isEmpty, recognitionProgress == nil, !results.isEmpty { parts.append(results.summary) }
        panel.status.text = parts.joined(separator: "\n")
        panel.status.accessibilityValue = "matches=\(results.matchCount);boards=\(results.pages.count);hw=\(handwriting.count)"
    }

    private func updateEmptyState() {
        // The drawing only for the empty search, never under results.
        panel.setEmptyArt(query.isEmpty)
        if query.isEmpty {
            panel.empty.text = "Search text boxes, sticky notes, shapes and handwriting on every board."
            panel.empty.isHidden = false
        } else if results.isEmpty, panel.scope.selectedSegmentIndex == 1 {
            panel.empty.text = "Boards have no outlines."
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
        let meta = board?.boards.first { $0.id == page.pageId.rawValue }
        let title = meta?.title ?? "Board \(page.pageNumber)"
        cell.pageLabel.text = title
        cell.accessibilityIdentifier = "board.search.result.\(page.pageNumber)"
        cell.accessibilityLabel = title + ", " + page.hits.map(\.snippet.text).joined(separator: ", ")
        if let board, let id = meta?.id {
            let thumb = id == board.current?.id ? board.currentThumbnail() : board.thumbnails[id]
            cell.thumb.image = thumb.map { BoardsSidebar.framed($0, current: false) }
                ?? meta.map { BoardsSidebar.framed(BoardsSidebar.swatch($0.background), current: false) }
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let page = results.pages[indexPath.row]
        if let i = matches.firstIndex(where: { $0.pageId == page.pageId }) {
            cursor.select(i)
            reveal(matches[i])
        }
        // iPhone: the results cover the board; a pick shows it, with the find bar to step through the matches.
        if PhoneLayout.isOn {
            closePanel()
            board?.setSidebar(shown: false)
            return
        }
        updateChrome()
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        searchTask?.cancel()
        query = SearchQuery(textField.text ?? "")
        if matches.isEmpty || query != results.query { runSearch(resetCursor: true) } else { step(forward: true) }
        return false
    }

    // MARK: Navigation and highlights

    /// Shows the match's board, then centres its box (zoom kept between 60% and 150%).
    private func reveal(_ match: DocumentSearch.Match) {
        guard let board else { return }
        if match.pageId.rawValue != board.current?.id {
            guard let meta = board.boards.first(where: { $0.id == match.pageId.rawValue }) else { return }
            pendingReveal = match
            board.sidebarSelect(meta.id)
            return
        }
        let box = boxes(for: match).reduce(CGRect.null) { $0.union($1) }
        guard !box.isNull else { return layoutHighlights() }
        let canvas = board.boardView
        let onScreen = canvas.screenRect(box)
        let inset = canvas.bounds.inset(by: UIEdgeInsets(top: 60, left: 40, bottom: 90, right: 40))
        if !inset.contains(onScreen) {
            let z = min(max(canvas.zoom, 0.6), 1.5)
            canvas.center(on: CGPoint(x: box.midX, y: box.midY), zoom: z, animated: false)
        }
        layoutHighlights()
    }

    func layoutHighlights() {
        // iPhone: the results panel covers the board, and the highlights draw above their siblings (zPosition 50), so
        // they wait until the panel closes (`closePanel` lays them out again).
        guard isActive, !query.isEmpty, !matches.isEmpty, !(PhoneLayout.isOn && isPanelShown), let board,
              let currentID = board.current?.id else {
            highlights.isHidden = true
            return
        }
        highlights.isHidden = false
        let canvas = board.boardView
        var out: [SearchHighlightView.Box] = []
        for (i, m) in matches.enumerated() where m.pageId.rawValue == currentID {
            for b in boxes(for: m) {
                out.append(.init(rect: canvas.screenRect(b), isCurrent: cursor.position == i))
            }
        }
        highlights.show(out)
    }

    /// Where a match is on the board on screen, in board points.
    private func boxes(for match: DocumentSearch.Match) -> [CGRect] {
        guard let board, match.pageId.rawValue == board.current?.id else { return [] }
        switch match.source {
        case .text:
            guard let itemId = match.itemId else { return [] }
            for item in board.boardView.items {
                switch item {
                case .text(let t) where t.header.id == itemId:
                    return Self.textBoxes(t, range: match.range)
                case .shape(let s) where s.header.id == itemId:
                    return [CGRect(s.header.frame)]
                default: continue
                }
            }
            return []
        case .handwriting:
            guard let ink = handwriting[match.pageId.rawValue]?.ink else { return [] }
            return ink.boxes(for: match.range).map { CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.h) }
        default:
            return []
        }
    }

    /// Line rectangles of `range` in a text box (as the notebook search lays them out).
    static func textBoxes(_ t: TextObject, range: Range<Int>) -> [CGRect] {
        guard range.upperBound <= (t.text as NSString).length else { return [CGRect(t.header.frame)] }
        let p = t.style.padding
        let frame = t.header.frame
        let storage = NSTextStorage(attributedString: TextAttributes.attributed(t, scale: 1))
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: max(1, frame.w - 2 * p), height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: range.lowerBound, length: range.count), actualCharacterRange: nil)
        var rects: [CGRect] = []
        layout.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                       in: container) { r, _ in
            rects.append(r.offsetBy(dx: frame.x + p, dy: frame.y + p))
        }
        guard t.header.rotation != 0 else { return rects }
        let c = CGPoint(x: frame.x + frame.w / 2, y: frame.y + frame.h / 2)
        let rot = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: t.header.rotation).translatedBy(x: -c.x, y: -c.y)
        return rects.map { $0.applying(rot) }
    }

    #if DEBUG
    /// Scenes: types `text` into the field as a person would (and steps to the next match).
    func debugType(_ text: String, next: Bool) {
        panel.field.text = text
        panel.field.sendActions(for: .editingChanged)
        guard next else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in self?.step(forward: true) }
    }
    #endif
}
