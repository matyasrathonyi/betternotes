import SwiftUI
import UIKit
import NibFormat
import NibSearch
import NibStore

/// The library while a search is typed: a
/// "Titles" section with the matching notebooks and folders (matched words highlighted), then the
/// page matches grouped by notebook, each row with the page number, where the text was found, a
/// snippet with the match highlighted and a
/// small page thumbnail. Tapping a page opens the notebook at that page.
struct LibrarySearchResults: View {
    let store: LibraryStore
    let query: SearchQuery
    let titles: [LibraryItem]
    let pages: [NotebookSearchResult]
    let searching: Bool
    let columns: [GridItem]
    let compact: Bool
    let actions: ItemActions
    let selecting: Bool
    let selection: Set<URL>
    let tapItem: (LibraryItem) -> Void
    let openHit: (NotebookSearchResult, SearchHit) -> Void
    /// The scroll view's height above the keyboard (`LibrarySearchPage.scrollSpace`), for the no-results state.
    var visibleHeight: CGFloat = .infinity

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !titles.isEmpty {
                header("Titles", identifier: "search.titles")
                // Small covers, title and "24 minutes ago" left-aligned under each.
                LazyVGrid(columns: [GridItem(.adaptive(minimum: SearchTitleCell.width, maximum: SearchTitleCell.width),
                                             spacing: 24, alignment: .topLeading)],
                          alignment: .leading, spacing: 24) {
                    ForEach(titles) { item in
                        SearchTitleCell(item: item, highlight: query) { tapItem(item) }
                    }
                }
                .padding(.horizontal, 34)
                .padding(.bottom, 24)
            }
            // Study sets' card matches get their own "Cards" group after the pages.
            let sets = pages.filter { Self.isStudySet($0.url) }
            let notebooks = pages.filter { !Self.isStudySet($0.url) }
            if !notebooks.isEmpty {
                header("Pages", identifier: "search.pages")
                hitGroups(notebooks, cards: false)
            }
            if !sets.isEmpty {
                header("Cards", identifier: "search.cards")
                hitGroups(sets, cards: true)
            }
            if searching && pages.isEmpty && query.searchesContent {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Searching pages\u{2026}").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, titles.isEmpty ? 80 : 8)
                .accessibilityIdentifier("search.progress")
            } else if titles.isEmpty && pages.isEmpty {
                LibrarySearchNone(text: query.text, visibleHeight: visibleHeight)
            }
        }
    }

    private func hitGroups(_ results: [NotebookSearchResult], cards: Bool) -> some View {
        LazyVStack(alignment: .leading, spacing: 18) {
            ForEach(results) { result in
                NotebookHitsGroup(result: result, modified: modified(result), cards: cards) { hit in openHit(result, hit) }
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 40)
    }

    /// A study set package has its `cards` folder (FORMAT.md section 13): one stat, no read.
    static func isStudySet(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.appending(path: DocumentKind.studySetFolder).path(percentEncoded: false))
    }

    /// "Titles" 18 pt semibold, 32 pt in, its caps 31 pt under the field.
    private func header(_ title: String, identifier: String) -> some View {
        Text(title)
            .font(.system(size: 18, weight: .semibold))
            .padding(.horizontal, 32)
            .padding(.top, 6)
            .padding(.bottom, 26)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier(identifier)
    }

    private func modified(_ result: NotebookSearchResult) -> Date? {
        store.items.first { $0.url.standardizedFileURL == result.url }?.modified
    }
}

/// No results: the system search wording over a Line and wash still, a magnifier
/// over a blank sheet. With the keyboard up the title and the line stay whole above it: the drawing scales down
/// (aspect kept) to the room left and is left out below `minArtHeight`, so it is never cut off.
private struct LibrarySearchNone: View {
    let text: String
    let visibleHeight: CGFloat
    /// The view's top in the scroll view, and its height without the drawing (title, line, the system's padding).
    @State private var top: CGFloat = 0
    @State private var rest: CGFloat?

    private static let art = CGSize(width: 200, height: 150)
    private static let minArtHeight: CGFloat = 60
    private static let spacing: CGFloat = 18
    private static let bottomMargin: CGFloat = 12

    /// The drawing's height: full until the room above the keyboard runs short, 0 when it is left out.
    private var artHeight: CGFloat {
        guard let rest, visibleHeight.isFinite else { return Self.art.height }
        let room = visibleHeight - top - rest - Self.spacing - Self.bottomMargin
        let height = min(Self.art.height, room.rounded(.down))
        return height >= Self.minArtHeight ? height : 0
    }

    var body: some View {
        let artHeight = artHeight
        ContentUnavailableView {
            VStack(spacing: artHeight > 0 ? Self.spacing : 0) {
                if artHeight > 0 {
                    InkStill("libsearch-search-none", accessibilityLabel: "")
                        .frame(width: Self.art.width * artHeight / Self.art.height, height: artHeight)
                }
                Text("No Results for \u{201C}\(text)\u{201D}")
                    .font(.title2.bold())
            }
        } description: {
            Text("Check the spelling or try a new search.")
        }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(LibrarySearchPage.scrollSpace)) } action: { frame in
                top = frame.minY
                rest = frame.height - (artHeight > 0 ? artHeight + Self.spacing : 0)
            }
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("search.none")
            .padding(.top, 80)
    }
}

/// A title match, a compact search card: the cover in a 76 x 98 box, then
/// the title (13 pt semibold, matched words highlighted, two lines) and the relative date (11 pt),
/// all left-aligned. No star and no menu chevron.
struct SearchTitleCell: View {
    let item: LibraryItem
    let highlight: SearchQuery
    let onTap: () -> Void

    static let width: CGFloat = 96
    static let coverBox = CGSize(width: 76, height: 98)

    private var artSize: CGSize {
        if item.isFolder { return CGSize(width: 82, height: 68) }
        let s = item.info?.firstPageSize ?? .letter
        let aspect = s.h > 0 ? CGFloat(s.w / s.h) : 612.0 / 792.0
        let w = min(Self.coverBox.width, Self.coverBox.height * aspect)
        return CGSize(width: w, height: w / aspect)
    }

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 0) {
                Group {
                    if item.isFolder {
                        FolderGlyph(rgba: item.folderColor, icon: item.folderIcon)
                    } else {
                        LibraryCover(title: item.title, info: item.info, url: item.url, size: artSize)
                    }
                }
                .frame(width: artSize.width, height: artSize.height)
                .frame(height: Self.coverBox.height, alignment: .bottomLeading)
                .padding(.bottom, 12)
                // 14 pt on a 17.5 pt line, the matched words semibold, the rest regular.
                titleText
                    .font(.system(size: 14))
                    .lineSpacing(0.8)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Text(LibraryDate.relative(item.modified))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.top, 7.5)
                    .accessibilityIdentifier("\(itemIdentifier(item)).date")
            }
            .frame(width: Self.width, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.title)
        .accessibilityValue(itemAccessibilityValue(item))
        .accessibilityHint(item.isFolder ? "Opens the folder" : "Opens the notebook")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier(itemIdentifier(item))
    }

    private var titleText: Text {
        if let match = highlight.match(item.title) { return Text(highlighted(match, bold: true)) }
        return Text(item.title)
    }
}

/// One notebook's page matches: the title with a count, then one row per hit.
struct NotebookHitsGroup: View {
    let result: NotebookSearchResult
    let modified: Date?
    /// A study set's matches: its icon, and rows that say "Card" (all its cards are one indexed page).
    var cards = false
    let open: (SearchHit) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(nib: cards ? "studyset" : "notebook")
                    .foregroundStyle(.secondary)
                Text(result.title)
                    .font(.headline)
                    .lineLimit(1)
                Text(result.hits.count == 1 ? "1 result" : "\(result.hits.count) results")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.bottom, 8)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("search.notebook.\(result.title)")

            VStack(spacing: 0) {
                ForEach(Array(result.hits.enumerated()), id: \.element.id) { offset, hit in
                    if offset > 0 { Divider().padding(.leading, 16) }
                    SearchHitRow(result: result, hit: hit, modified: modified, card: cards) { open(hit) }
                }
            }
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemBackground)))
        }
    }
}

/// "Page N", the source, the snippet with the match highlighted, and the page thumbnail at the right.
struct SearchHitRow: View {
    let result: NotebookSearchResult
    let hit: SearchHit
    let modified: Date?
    var card = false
    let onTap: () -> Void

    static let thumbWidth: CGFloat = 52

    var sourceLabel: String {
        switch hit.source {
        case .title: "Title"
        case .outline: "Outline"
        case .text: "Text box"
        case .pdf: "PDF text"
        case .handwriting: "Handwriting"
        }
    }

    /// A Markdown note's hit: "Line N" and no page thumbnail (a note has no pages).
    var markdownLine: String? {
        NibFormat.isMarkdown(result.url) ? hit.itemId : nil
    }

    var thumbSize: CGSize {
        let s = hit.page.size
        let aspect = s.h > 0 ? CGFloat(s.w / s.h) : 612.0 / 792.0
        let w = aspect > 1 ? Self.thumbWidth * 1.3 : Self.thumbWidth
        return CGSize(width: w, height: w / aspect)
    }

    var body: some View {
        Button(action: onTap) {
            // A card row centres its two lines on the short card thumbnail (top
            // aligned, they sat high next to it); page rows keep the top alignment of a tall page.
            HStack(alignment: card ? .center : .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(card ? "Card" : markdownLine.map { "Line \($0)" } ?? "Page \(hit.pageNumber)")
                            .font(.subheadline.weight(.semibold))
                        if !card, markdownLine == nil {
                            Text(sourceLabel)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text(highlighted(hit.snippet))
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if markdownLine == nil {
                PageThumbnailImage(url: result.url,
                                   page: BookmarkedPage(id: hit.pageId, number: hit.pageNumber,
                                                        paper: hit.page.paper, size: hit.page.size),
                                   modified: modified)
                    .frame(width: thumbSize.width, height: thumbSize.height)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.primary.opacity(0.15), lineWidth: 0.5))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(card ? "Card in \(result.title): \(hit.snippet.text)"
                            : markdownLine.map { "Line \($0) of \(result.title): \(hit.snippet.text)" } ?? "Page \(hit.pageNumber) of \(result.title), \(sourceLabel): \(hit.snippet.text)")
        .accessibilityHint("Opens the notebook at this page")
        .accessibilityIdentifier("search.hit.\(result.title).\(hit.pageNumber).\(hit.source.rawValue)")
    }
}

/// The snippet with its matches on an orange tint.
func highlighted(_ snippet: Snippet, bold: Bool = false) -> AttributedString {
    var out = AttributedString()
    for part in snippet.parts {
        var piece = AttributedString(part.text)
        if part.highlighted {
            piece.backgroundColor = Color.orange.opacity(0.35)
            if bold { piece.inlinePresentationIntent = .stronglyEmphasized }
        }
        out += piece
    }
    return out
}

/// The empty search page: the search field is active but nothing is typed
/// yet, so the notebooks opened most recently show, with Clear to forget them.
struct RecentlyOpenedSection: View {
    let store: LibraryStore
    let columns: [GridItem]
    let compact: Bool
    let clear: () -> Void
    let open: (LibraryItem) -> Void

    var body: some View {
        let recents = store.recentItems()
        VStack(alignment: .leading, spacing: 0) {
            // The heading 18 pt semibold 17 pt in, Clear 16 pt 16.5 pt from the edge.
            HStack(alignment: .firstTextBaseline) {
                Text("Recently Opened Documents")
                    .font(.system(size: 18, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if !recents.isEmpty {
                    Button("Clear", action: clear)
                        .font(.system(size: 16))
                        .tint(Color.nibAccentText)
                        .accessibilityLabel("Clear Recently Opened Documents")
                        .accessibilityIdentifier("search.recents.clear")
                }
            }
            .padding(.leading, 17)
            .padding(.trailing, 16.5)
            .padding(.top, 4)
            .padding(.bottom, 14)
            .accessibilityIdentifier("search.recents")

            if recents.isEmpty {
                // A small Line and wash still: a notebook and a clock.
                VStack(alignment: .leading, spacing: 12) {
                    InkStill("libsearch-recents-empty", accessibilityLabel: "")
                        .frame(width: 120, height: 94)
                    Text("Notebooks you open appear here.")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("search.recents.empty")
                }
                .padding(.horizontal, 20)
            } else {
                // Five covers to a row in landscape on a 174.5 pt pitch, packed from the
                // left (the library grid spreads four), the first cover 30 pt in.
                LazyVGrid(columns: [GridItem(.adaptive(minimum: RecentCell.pitch, maximum: RecentCell.pitch),
                                             spacing: 0, alignment: .top)],
                          alignment: .leading, spacing: 20) {
                    ForEach(recents) { item in
                        RecentCell(item: item) { open(item) }
                    }
                }
                .padding(.horizontal, 7)
                .padding(.bottom, 40)
            }
        }
    }
}

/// A cover and its title in the Recently Opened row (no star, no menu).
/// On the 11 inch: covers 129 x 163 pt (the page edge included), titles 15 pt on two
/// lines at most, centred in a two-line box 24 pt under the cover.
struct RecentCell: View {
    let item: LibraryItem
    let onTap: () -> Void

    static let pitch: CGFloat = 174.5
    static let coverBox = CGSize(width: 129, height: 163)

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 24) {
                LibraryCover(title: item.title, info: item.info, url: item.url,
                             size: LibraryCover.size(for: item.info, fitting: Self.coverBox))
                    .frame(width: Self.pitch, height: Self.coverBox.height, alignment: .bottom)
                Text(item.title)
                    .font(.system(size: 15))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(width: Self.pitch - 14, height: 36)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.title)
        .accessibilityValue(itemAccessibilityValue(item))
        .accessibilityHint("Opens the notebook")
        .accessibilityIdentifier("search.recent.\(item.title)")
    }
}

/// The search page: pushed from the Search button, a back button, the
/// field 44 tall across the content (850 wide in landscape with the sidebar), the keyboard up.
/// Empty: Recently Opened Documents with Clear. Typed: title matches, then page matches.
/// Searches the whole library from any folder.
struct LibrarySearchPage: View {
    let store: LibraryStore
    @Binding var path: [String]
    /// The phone companion's Search tab (`PhoneCompanion.library`): the field sits at the bottom, above the tab bar
    /// and then the keyboard, in reach of a thumb (HIG Search fields: "Place search at the bottom").
    var fieldAtBottom = false
    @Environment(EditorSeam.self) private var seam
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var text = LibrarySearchPage.takeInitialText()
    @State private var focusRequest = false
    @State private var titles: [LibraryItem] = []
    /// Page matches of the current search, grouped by notebook.
    @State private var pageResults: [NotebookSearchResult] = []
    @State private var searchingPages = false

    /// DEBUG scenes: `-NibSearchText` starts the page with this text (read once by RootView).
    static var initialText = ""
    private static func takeInitialText() -> String {
        defer { initialText = "" }
        return initialText
    }

    private var query: SearchQuery { SearchQuery(text) }
    private var isSearching: Bool { !query.isEmpty }
    /// The scroll view's coordinate space; its height (the GeometryReader's, which ends at the keyboard) is
    /// the room the no-results state fits in.
    static let scrollSpace = "librarySearch.scroll"

    private func columns(width: CGFloat) -> [GridItem] {
        let layout = LibraryBrowser.gridLayout(width: width)
        return Array(repeating: GridItem(.fixed(layout.cell), spacing: layout.spacing, alignment: .top),
                     count: layout.columns)
    }

    var body: some View {
        ItemActionsScope(store: store, open: open) { actions in
            // The columns come from the scroll view's width read during layout, as on
            // the library page (a width kept in @State could keep a stale value after rotating).
            GeometryReader { proxy in
            let columns = columns(width: proxy.size.width)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if !fieldAtBottom {
                        field
                            .padding(.horizontal, 20)
                            .padding(.bottom, 20)
                    }
                    if isSearching {
                        LibrarySearchResults(store: store, query: query, titles: titles, pages: pageResults,
                                             searching: searchingPages, columns: columns, compact: sizeClass == .compact,
                                             actions: actions, selecting: false, selection: [],
                                             tapItem: open, openHit: { result, hit in
                                                 store.open(url: result.url, in: seam, at: OpenPlace(hit: hit, query: text))
                                             }, visibleHeight: proxy.size.height)
                    } else {
                        // The phone's library has no sidebar: its tags, with their counts, head the Search tab.
                        // A tap searches for that tag.
                        if fieldAtBottom, !store.tagRows.isEmpty {
                            SearchTagsSection(rows: store.tagRows) { text = "#" + $0 + " " }
                        }
                        RecentlyOpenedSection(store: store, columns: columns, compact: sizeClass == .compact,
                                              clear: { store.clearRecents() }) { item in
                            store.open(item, in: seam)
                        }
                    }
                }
                // Exactly the offered width; the fixed-width grid cannot widen the page.
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .environment(\.libraryCellWidth, LibraryBrowser.gridLayout(width: proxy.size.width).cell)
            }
            .coordinateSpace(.named(Self.scrollSpace))
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if fieldAtBottom {
                // A solid row down to the screen's bottom: no result rests under the field or the tab pill.
                field
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Color(.systemBackground).ignoresSafeArea(edges: .bottom))
            }
        }
        .background(Color(.systemBackground))
        .navigationTitle(fieldAtBottom ? "Search" : "")
        .navigationBarTitleDisplayMode(fieldAtBottom ? .large : .inline)
        .onAppear {
            focusRequest = true
            searchTitles()
        }
        .background {
            // The Mac: Command-F puts the keyboard back in the search field.
            if InputStyleMode.isPointerFirst {
                Button("Search") { focusRequest = true }
                    .keyboardShortcut("f", modifiers: .command)
                    .frame(width: 0, height: 0)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
        }
        .onChange(of: text) { searchTitles() }
        .onChange(of: store.revision) { searchTitles() }
        .task(id: pageSearchKey) { await searchPages() }
    }

    private var field: some View {
        HStack(spacing: 8) {
            Image(nib: "search")
                .font(.system(size: 17))
                .foregroundStyle(.secondary)
            // Lower-case keyboard, no shortcut or suggestion bar above it,
            // the plain return key; results update as you type.
            LibraryTextField(text: $text, focused: $focusRequest)
                .frame(height: 22)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 17, weight: .light))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear text")
                .accessibilityIdentifier("search.clear")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .background(Capsule().fill(Color(.tertiarySystemFill)))
    }

    /// Titles of folders and notebooks, every keystroke (under 50 ms for 500 notebooks).
    private func searchTitles() {
        guard isSearching else {
            titles = []
            return
        }
        let q = text
        let started = CACurrentMediaTime()
        titles = LibraryPerf.measure("search.titles", detail: "items=\(store.items.count)") {
            store.sortedSearch(q)
        }
        FieldPerf.titleSearch(ms: (CACurrentMediaTime() - started) * 1000)
    }

    // MARK: Page search

    /// What the page search depends on: the words typed, the notebooks searched, and the library's
    /// revision (a notebook was edited, added or removed).
    private struct PageSearchKey: Hashable {
        var query: SearchQuery
        var packages: [URL]
        var revision: Int
    }

    private var pageSearchKey: PageSearchKey {
        let query = self.query
        guard query.searchesContent else { return PageSearchKey(query: query, packages: [], revision: 0) }
        // Locked notebooks are never searched from the library, even while unlocked. iCloud notebooks
        // that are not on this device are skipped: building their index would download them.
        let notebooks = store.items.filter { $0.isNotebook && $0.info?.locked != true && $0.entry.downloadState.isSearchable }
        return PageSearchKey(query: query, packages: notebooks.map(\.url), revision: store.revision)
    }

    /// Runs after a short pause in typing; a newer key cancels it. Indexes are built off the main
    /// thread by `LibrarySearchEngine`.
    private func searchPages() async {
        let key = pageSearchKey
        guard key.query.searchesContent, !key.packages.isEmpty else {
            pageResults = []
            searchingPages = false
            return
        }
        searchingPages = true
        try? await Task.sleep(for: .milliseconds(200))
        guard !Task.isCancelled else { return }
        let start = ContinuousClock.now
        let results = await store.searchEngine.search(key.query, in: key.packages)
        guard !Task.isCancelled else { return }
        LibraryPerf.report("search.pages", ms: LibraryPerf.milliseconds(since: start),
                           detail: "notebooks=\(key.packages.count) hits=\(results.reduce(0) { $0 + $1.hits.count })")
        FieldPerf.pageSearch(ms: LibraryPerf.milliseconds(since: start), notebooks: key.packages.count,
                             hits: results.reduce(0) { $0 + $1.hits.count }, results: results.filter { !$0.hits.isEmpty }.count,
                             queryLength: text.count)
        pageResults = results.filter { !$0.hits.isEmpty }
        searchingPages = false
    }

    private func open(_ item: LibraryItem) {
        if item.isFolder {
            path.append(item.entry.relativePath)
        } else {
            store.open(item, in: seam)
        }
    }
}

extension LibraryDate {
    /// Search results: "24 minutes ago", "2 days ago".
    static func relative(_ date: Date?) -> String {
        guard let date else { return "" }
        return date.formatted(.relative(presentation: .named, unitsStyle: .wide))
    }
}

/// A plain `UITextField` for the library's search field and the document menu's name field:
/// SwiftUI's `TextField` cannot drop the keyboard's shortcut and suggestion bar (undo, redo, paste,
/// predictions). No
/// capitals, no autocorrection, the plain return key. `focused` set to true makes it first responder
/// once; `onEditing` reports begin and end of editing, `onSubmit` the return key.
struct LibraryTextField: UIViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    var placeholder = "Search"
    var identifier = "search.field"
    var font: UIFont = .systemFont(ofSize: 17)
    var onEditing: (Bool) -> Void = { _ in }
    var onSubmit: () -> Void = {}
    /// The Mac: Up, Down, Command-Up and Command-Down for a list under the field (a single-line field has no use for
    /// them), as `UIKeyCommand.inputUpArrow` or `inputDownArrow` and whether Command was held. Nil: the field keeps
    /// them.
    var onListKey: ((String, Bool) -> Void)? = nil

    func makeUIView(context: Context) -> UITextField {
        let field = ListKeyField()
        field.placeholder = placeholder
        field.font = font
        field.tintColor = NibPalette.accent // Violet cursor, not system blue
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.returnKeyType = .default
        field.inputAssistantItem.leadingBarButtonGroups = []
        field.inputAssistantItem.trailingBarButtonGroups = []
        field.accessibilityIdentifier = identifier
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.parent = self
        (field as? ListKeyField)?.onListKey = onListKey
        if field.text != text { field.text = text }
        if focused {
            DispatchQueue.main.async {
                if field.window != nil { field.becomeFirstResponder() }
                focused = false
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    @MainActor final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: LibraryTextField
        init(parent: LibraryTextField) { self.parent = parent }

        @objc func changed(_ field: UITextField) { parent.text = field.text ?? "" }

        func textFieldDidBeginEditing(_ field: UITextField) { parent.onEditing(true) }
        func textFieldDidEndEditing(_ field: UITextField) { parent.onEditing(false) }

        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            parent.onSubmit()
            field.resignFirstResponder()
            return true
        }
    }
}

/// `LibraryTextField`'s field: hands Up and Down (and with Command) to the list under it when asked to. Caught as key
/// presses: the text system takes arrow keys in a field before any key command, and passes on the ones a single-line
/// field does not use. Return stays the field's (`onSubmit`).
final class ListKeyField: UITextField {
    var onListKey: ((String, Bool) -> Void)?

    private func listInput(_ presses: Set<UIPress>) -> (String, Bool)? {
        guard onListKey != nil, presses.count == 1, let key = presses.first?.key else { return nil }
        let flags = key.modifierFlags.intersection([.command, .shift, .alternate, .control])
        guard flags.isEmpty || flags == .command else { return nil }
        switch key.keyCode {
        case .keyboardUpArrow: return (UIKeyCommand.inputUpArrow, flags == .command)
        case .keyboardDownArrow: return (UIKeyCommand.inputDownArrow, flags == .command)
        default: return nil
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if let (input, command) = listInput(presses) { return onListKey?(input, command) ?? () }
        super.pressesBegan(presses, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if listInput(presses) != nil { return }
        super.pressesEnded(presses, with: event)
    }
}

/// The phone's Search tab before anything is typed: the library's tags, each with its count, in rows;
/// a tap puts `#tag` in the field (LibraryStore `#tag` search).
private struct SearchTagsSection: View {
    let rows: [TagRow]
    let pick: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Tags")
                .font(.system(size: 18, weight: .semibold))
                .padding(.leading, 17)
                .padding(.top, 4)
                .padding(.bottom, 8)
                .accessibilityAddTraits(.isHeader)
            ForEach(rows) { row in
                Button { pick(row.name) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "number").foregroundStyle(.secondary)
                        Text(row.name).foregroundStyle(.primary).lineLimit(1)
                        Spacer(minLength: 8)
                        Text("\(row.count)").foregroundStyle(.secondary).monospacedDigit()
                    }
                    .font(.system(size: 17))
                    .padding(.horizontal, 17)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("#\(row.name), \(row.count) \(row.count == 1 ? "item" : "items")")
                .accessibilityIdentifier("search.tag.\(row.name)")
            }
        }
        .padding(.bottom, 20)
    }
}
