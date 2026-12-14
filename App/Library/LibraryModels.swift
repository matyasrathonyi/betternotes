import Foundation
import Observation
import UIKit
import NibFormat
import NibStore
import NibEditing

/// What the library shows of a notebook (NibStore, so the saved catalog can hold it).
typealias NotebookInfo = NotebookSummary
/// A bookmarked page as the library shows it.
typealias BookmarkedPage = NotebookSummary.Bookmark

/// One bookmarked page of one notebook, for the Favorites page list.
struct PageBookmarkItem: Identifiable, Hashable {
    let item: LibraryItem
    let page: BookmarkedPage
    var id: String { "\(item.url.path)#\(page.id.rawValue)" }
}

/// Favorites in the grid: favourite documents and bookmarked pages in one list. By date
/// (modified or created, a page counts with its notebook's date) the two kinds mix;
/// by name or type the documents come first, then the pages.
enum FavoriteEntry: Identifiable {
    case item(LibraryItem)
    case page(PageBookmarkItem)

    var id: String {
        switch self {
        case .item(let item): "item:\(item.id.path)"
        case .page(let page): "page:\(page.id)"
        }
    }

    static func merged(_ items: [LibraryItem], _ pages: [PageBookmarkItem], sort: LibrarySort,
                       reversed: Bool) -> [FavoriteEntry] {
        let documents = items.map(FavoriteEntry.item)
        let bookmarks = pages.map(FavoriteEntry.page)
        func date(_ e: FavoriteEntry) -> Date {
            let item: LibraryItem = switch e {
            case .item(let i): i
            case .page(let p): p.item
            }
            return (sort == .created ? item.created : item.modified) ?? .distantPast
        }
        guard sort == .modified || sort == .created else { return documents + bookmarks }
        // Stable: documents keep their order among equal dates, and come before their own pages.
        let all = Array((documents + bookmarks).enumerated())
        return all.sorted { a, b in
            let x = date(a.element), y = date(b.element)
            if x != y { return reversed ? x < y : x > y }
            return a.offset < b.offset
        }.map(\.element)
    }
}

/// One notebook or folder as the library shows it.
nonisolated struct LibraryItem: Identifiable, Hashable, Sendable {
    /// `var` for the upload state only (`LibraryStore.applyUploadStates`).
    var entry: LibraryEntry
    /// Notebooks: the manifest, or nil when it could not be read (not downloaded, damaged).
    var info: NotebookInfo?
    /// Folders: the chosen color.
    var folderColor: RGBA?
    /// Folders: the chosen icon (an SF Symbol name or one emoji), nil for none.
    var folderIcon: String? = nil

    var id: URL { entry.id }
    var url: URL { entry.url }
    var isFolder: Bool { entry.kind == .folder }
    var isNotebook: Bool { entry.kind == .notebook }

    /// Manifest title for notebooks (the file name when the manifest has none), folder name for folders.
    var title: String {
        if let t = info?.title.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { return t }
        return entry.displayName
    }

    var modified: Date? { info?.modifiedAt ?? entry.modified }
    var created: Date? { info?.createdAt ?? entry.modified }
    var notebookID: String? { info?.id }
}

/// How the library orders items. Folders and notebooks sort together.
enum LibrarySort: String, CaseIterable, Identifiable {
    case created, modified, name, type
    var id: String { rawValue }

    var title: String {
        switch self {
        case .modified: "Date Edited"
        case .created: "Date Created"
        case .name: "Name"
        case .type: "Kind"
        }
    }

    /// The natural direction: dates newest first, names A to Z. The checked row shows a down chevron
    /// for the natural direction and flips it when the row is tapped again.
    var naturalDescending: Bool { self == .modified || self == .created }

    /// Type: folders first, then notebooks, each by name. `reversed` flips the whole order.
    /// The sort moves indices, not items (an item with its summary is large to copy, and sorting items copied two
    /// per comparison), and reads titles and dates once per item. Same order as comparing the items themselves.
    func sorted(_ items: [LibraryItem], reversed: Bool = false) -> [LibraryItem] {
        let titles = items.map(\.title)
        let dates: [Date] = switch self {
        case .modified: items.map { $0.modified ?? .distantPast }
        case .created: items.map { $0.created ?? .distantPast }
        case .type, .name: []
        }
        let order = items.indices.sorted { i, j in
            switch self {
            case .type:
                if items[i].isFolder != items[j].isFolder { return items[i].isFolder }
            case .modified, .created:
                if dates[i] != dates[j] { return dates[i] > dates[j] }
            case .name:
                break
            }
            let order = titles[i].localizedStandardCompare(titles[j])
            if order != .orderedSame { return order == .orderedAscending }
            return items[i].entry.relativePath < items[j].entry.relativePath
        }
        return reversed ? order.reversed().map { items[$0] } : order.map { items[$0] }
    }
}

enum LibraryViewMode: String, CaseIterable, Identifiable {
    case grid, list
    var id: String { rawValue }
}

enum LibraryFilter: String, CaseIterable, Identifiable {
    case all, notebooks, pages, folders
    var id: String { rawValue }

    /// `All`, `Documents`, `Folders`; Favorites adds `Pages`
    /// (bookmarked pages).
    var title: String {
        switch self {
        case .all: "All"
        case .notebooks: "Documents"
        case .pages: "Pages"
        case .folders: "Folders"
        }
    }

    /// The filters a page offers, in order.
    static func options(favorites: Bool) -> [LibraryFilter] {
        favorites ? [.all, .notebooks, .pages, .folders] : [.all, .notebooks, .folders]
    }

    func includes(_ item: LibraryItem) -> Bool {
        switch self {
        case .all: true
        case .notebooks: item.isNotebook
        case .pages: false
        case .folders: item.isFolder
        }
    }

    /// Bookmarked pages show under All and Pages.
    var includesPages: Bool { self == .all || self == .pages }
}

/// One window's editor seam: its document tabs and whether its full-screen editor is up. Per scene,
/// so closing the editor in one window never dismisses (and drops the unsaved ink of) another
/// window's editor. The tab list is persisted per window by `LibraryStore` (window-tabs.json).
@Observable
final class EditorSeam {
    /// A kind switch is about to move or remove the item at `url` (`LibraryStore.releaseItem`): whatever this window
    /// keeps open of it besides the active editor goes now, synchronously, so nothing writes after the move: its kept
    /// editors (Keep editors, `KeptEditorPool.evict(item:)`; notebooks register their closes in `ClosingPackages`, kind
    /// editors write nothing) and a notebook opening ahead of its editor and not taken yet.
    func releaseItem(_ url: URL) {
        keptEditors.evict(item: url, "kind switch")
        guard KeepEditors.isOn else { return }
        let item = ClosingPackages.key(url)
        if let ahead = openAhead, let at = ahead.url, OpenPackages.isInside(ClosingPackages.key(at), item: item) {
            ahead.closeUnused()
            openAhead = nil
        }
    }

    /// This window's document tabs, in order, and the active one.
    var tabs = DocumentTabs() {
        didSet {
            guard tabs != oldValue else { return }
            // Tab pictures (`PaperPicture.pin`): a closed tab's kept page pictures go.
            let open = Set(tabs.tabs.map(\.id))
            for id in oldValue.tabs.map(\.id) where !open.contains(id) { PaperPicture.unpin(id) }
            // The editor shows or hides only through the library slide.
            LibrarySlide.check(was: oldValue.showsEditor, now: tabs.showsEditor)
            // SwiftUI reads these, not `tabs`: a tab switch, a page turn or a scroll changes `tabs`, and every view
            // reading it rendered again, the whole library grid under the editor included.
            // Assigned only when they change, so their readers update only then.
            if editorShown != tabs.showsEditor { editorShown = tabs.showsEditor }
            let labels = tabs.tabs.map { TabLabel(id: $0.id, title: $0.title, path: $0.path) }
            if tabLabels != labels { tabLabels = labels }
            let active = tabs.active.map { TabLabel(id: $0.id, title: $0.title, path: $0.path) }
            if activeTab != active { activeTab = active }
            // Keep editors: a kept editor whose tab closed or now names another document goes.
            keptEditors.tabsChanged(tabs)
            onTabsChanged?()
            editorObserver?()
        }
    }
    /// The editor is showing the active tab (false: Home, the library).
    var showsEditor: Bool {
        get { editorShown }
        set { tabs.showsEditor = newValue }
    }
    /// `tabs.showsEditor`, the tabs' names and the active tab's, kept in step by `tabs` (see there). Views read these.
    private(set) var editorShown = false
    private(set) var tabLabels: [TabLabel] = []
    private(set) var activeTab: TabLabel?

    struct TabLabel: Equatable, Identifiable {
        let id: String
        let title: String
        let path: String
    }
    /// Why a notebook could not be opened in this window.
    var message: String?
    /// A locked notebook (or the master password) waiting for Face ID or the password in this window.
    var unlockRequest: UnlockRequest?
    /// The window's id in its scene storage, the key of its tab list.
    @ObservationIgnored var windowID = ""
    /// Mac: the window's scene (its title, and bringing it to the front).
    @ObservationIgnored weak var windowScene: UIWindowScene?
    /// The notebook tapped in the library, opening ahead of its editor (taken by `EditorTabsController`).
    @ObservationIgnored var openAhead: Prefetch?
    /// Keep editors (`-NibKeepEditors YES`): this window's editors of tabs not on screen, open and saved.
    @ObservationIgnored lazy var keptEditors: KeptEditorPool = {
        let pool = KeptEditorPool()
        // A pinned kept editor's tab closed: it comes back, the active tab unchanged.
        pool.restoreTab = { [weak self] tab in
            guard let self, self.tabs.tab(tab.id) == nil else { return }
            var t = self.tabs
            let active = t.activeID
            _ = t.open(tab)
            if let active { t.activate(active) }
            self.tabs = t
        }
        return pool
    }()
    /// This window shows its library (`LibraryStore.setLibraryShown`): the iCloud listing is read per batch only while
    /// some window does.
    @ObservationIgnored var showsLibrary = true
    /// Persistence (set by `LibraryStore.register`).
    @ObservationIgnored var onTabsChanged: (() -> Void)?
    /// The open editor follows tab changes made elsewhere (library reconcile, launch hooks).
    @ObservationIgnored var editorObserver: (() -> Void)?

    /// How another window names this one when it refuses a notebook.
    var windowDescription: String {
        if showsEditor, let title = tabs.active?.title { return "the window showing \u{201C}\(title)\u{201D}" }
        return "another window"
    }
}

/// Reads the bits of a notebook package the library needs, off the main actor.
nonisolated enum NotebookInfoReader {
    /// One coordinated read of the manifest (iCloud mode: a placeholder downloads first).
    static func read(_ url: URL, io: PackageIO) async -> NotebookInfo? {
        try? await io.read(url) { u in NotebookSummary.read(package: u) }
    }

    static func newestDate(in package: URL) -> Date? { NotebookSummary.newestDate(in: package) }
}

/// Folder look, stored in a hidden `.nibfolder.json` inside the folder so it moves, syncs and
/// goes to Recently Deleted together with the folder. The scanner skips hidden files.
nonisolated struct FolderStyle: Codable, Sendable, Hashable {
    var rgba: RGBA?

    static let fileName = ".nibfolder.json"

    static func read(_ folder: URL) -> FolderStyle? {
        guard let data = try? Data(contentsOf: folder.appending(path: fileName)) else { return nil }
        return try? NibJSON.decode(FolderStyle.self, from: data)
    }

    func write(to folder: URL) throws {
        try NibJSON.encode(self).write(to: folder.appending(path: Self.fileName), options: .atomic)
    }
}

/// The old device-only favourites file (`Application Support/Nib/favorites.json`): notebooks by
/// manifest id, Markdown notes by their absolute id, folders by path. Read once into the synced favourites
/// (`LibraryStore.reloadFavorites`); the debug seeds still write it.
struct FavoritesFile: Codable, Sendable, Equatable {
    var notebooks: [String] = []
    var folders: [String] = []

    init(notebooks: [String] = [], folders: [String] = []) {
        self.notebooks = notebooks
        self.folders = folders
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        notebooks = try c.decodeIfPresent([String].self, forKey: .notebooks) ?? []
        folders = try c.decodeIfPresent([String].self, forKey: .folders) ?? []
    }

    static func load(from url: URL) -> FavoritesFile {
        guard let data = try? Data(contentsOf: url),
              let file = try? NibJSON.decode(FavoritesFile.self, from: data) else { return FavoritesFile() }
        return file
    }

    func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try NibJSON.encode(self).write(to: url, options: .atomic)
    }
}
