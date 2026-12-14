import Foundation
import NibFormat

/// One document tab of a window: a notebook the user opened in this window's editor.
public struct DocumentTab: Codable, Sendable, Hashable, Identifiable {
    /// Identity of the tab itself (stable while it is open), not of the notebook.
    public var id: String
    /// The notebook's manifest id when known. Survives renames and moves, unlike the path.
    public var notebookID: String?
    /// The package's path relative to the library's Documents folder ("School/Bio.nibnote").
    public var path: String
    public var title: String
    /// The page shown when the tab was last left; the notebook opens there again.
    public var page: PageID?
    /// Where the view was on `page` when the tab was last left (zoom and scroll), so the notebook opens exactly
    /// there again. Nil: at the top of `page`, fitted.
    public var spot: Spot?

    /// A view's zoom and scroll, relative to its page so it survives pages added or removed before it.
    public struct Spot: Codable, Sendable, Hashable {
        /// Times the fitted zoom.
        public var zoom: Double
        /// The view's top-left corner from the page's top-left corner, in page points.
        public var x: Double
        public var y: Double

        public init(zoom: Double, x: Double, y: Double) {
            self.zoom = zoom
            self.x = x
            self.y = y
        }
    }

    public init(id: String = UUID().uuidString, notebookID: String?, path: String, title: String,
                page: PageID? = nil) {
        self.id = id
        self.notebookID = notebookID
        self.path = path
        self.title = title
        self.page = page
    }

    /// Same notebook: by manifest id when both sides know it, otherwise by path (case-insensitive,
    /// as the default file systems are).
    public func isSameNotebook(notebookID other: String?, path otherPath: String) -> Bool {
        if let notebookID, let other { return notebookID == other }
        return path.lowercased() == otherPath.lowercased()
    }

    /// The folder part of `path` ("" for the Documents root).
    public var folderPath: String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }
}

/// The tabs of one window, in order, and which one is active. Pure value: the editor container
/// and the library apply these rules, and the window's list is persisted as JSON (`WindowTabsFile`).
public struct DocumentTabs: Codable, Sendable, Equatable {
    public private(set) var tabs: [DocumentTab] = []
    public private(set) var activeID: String?
    /// The window showed the editor (not Home) when this was saved: a relaunch opens the active tab.
    public var showsEditor = false

    public init() {}

    public var isEmpty: Bool { tabs.isEmpty }
    public var count: Int { tabs.count }

    public var active: DocumentTab? { activeID.flatMap(tab) }
    public var activeIndex: Int? { activeID.flatMap(index) }

    public func tab(_ id: String) -> DocumentTab? { tabs.first { $0.id == id } }
    public func index(of id: String) -> Int? { tabs.firstIndex { $0.id == id } }

    /// The tab that shows this notebook, if any.
    public func tab(notebookID: String?, path: String) -> DocumentTab? {
        tabs.first { $0.isSameNotebook(notebookID: notebookID, path: path) }
    }

    /// Opens `tab` and makes it active. When the notebook already has a tab, that tab is activated
    /// instead (no duplicates) and takes the newer path, title and id; its remembered page is kept
    /// unless `tab.page` asks for another. New tabs go at the end. Returns the id
    /// of the active tab.
    @discardableResult
    public mutating func open(_ tab: DocumentTab) -> String {
        if let i = tabs.firstIndex(where: { $0.isSameNotebook(notebookID: tab.notebookID, path: tab.path) }) {
            tabs[i].path = tab.path
            tabs[i].title = tab.title
            if let id = tab.notebookID { tabs[i].notebookID = id }
            if let page = tab.page {
                tabs[i].page = page
                tabs[i].spot = nil
            }
            activeID = tabs[i].id
        } else {
            tabs.append(tab)
            activeID = tab.id
        }
        return activeID!
    }

    /// Makes `id` the active tab. False when there is no such tab.
    @discardableResult
    public mutating func activate(_ id: String) -> Bool {
        guard index(of: id) != nil else { return false }
        activeID = id
        return true
    }

    /// Removes a tab. Closing the active tab activates its right neighbour, else its left one (as
    /// browsers do); closing another tab keeps the active one. Returns the active id afterwards,
    /// nil when no tab is left.
    @discardableResult
    public mutating func close(_ id: String) -> String? {
        guard let i = index(of: id) else { return activeID }
        tabs.remove(at: i)
        if activeID == id {
            activeID = tabs.isEmpty ? nil : tabs[min(i, tabs.count - 1)].id
        }
        if tabs.isEmpty { showsEditor = false }
        return activeID
    }

    /// Close Other Tabs: only `id` stays, and it becomes active.
    public mutating func closeOthers(keeping id: String) {
        guard let keep = tab(id) else { return }
        tabs = [keep]
        activeID = id
    }

    /// Moves a tab to another position (drag to reorder). Indices are clamped; the active tab stays active.
    public mutating func move(from: Int, to: Int) {
        guard tabs.indices.contains(from) else { return }
        let tab = tabs.remove(at: from)
        tabs.insert(tab, at: max(0, min(to, tabs.count)))
    }

    /// Where a dragged tab lands, as the `to` of `move(from:to:)`: the number of other tabs whose
    /// middle (in the row as laid out before the drag) is left of the dragged tab's middle. `widths`
    /// are the tabs' widths in order, laid out edge to edge from 0.
    public static func dropIndex(widths: [Double], dragging from: Int, midX: Double) -> Int {
        guard widths.indices.contains(from) else { return 0 }
        var x = 0.0
        var target = 0
        for (i, w) in widths.enumerated() {
            if i != from, x + w / 2 < midX { target += 1 }
            x += w
        }
        return target
    }

    /// How far tab `index` slides while tab `from` is dragged towards `to` (a `dropIndex`): the tabs
    /// it passes make room by its width, in the direction it came from. 0 for the dragged tab.
    public static func dragShift(of index: Int, dragging from: Int, to: Int, width: Double) -> Double {
        if index < from, index >= to { return width }
        if index > from, index - 1 < to { return -width }
        return 0
    }

    /// The page in the middle of the screen changed: a spot remembered for another page no longer applies.
    public mutating func setPage(_ page: PageID?, for id: String) {
        guard let i = index(of: id) else { return }
        if tabs[i].page != page { tabs[i].spot = nil }
        tabs[i].page = page
    }

    /// The tab is left on `page` with the view at `spot`.
    public mutating func setPlace(page: PageID, spot: DocumentTab.Spot?, for id: String) {
        guard let i = index(of: id) else { return }
        tabs[i].page = page
        tabs[i].spot = spot
    }

    /// The notebook was renamed, moved or opened (its id and title are now known).
    public mutating func update(_ id: String, notebookID: String? = nil, path: String? = nil, title: String? = nil) {
        guard let i = index(of: id) else { return }
        if let notebookID { tabs[i].notebookID = notebookID }
        if let path { tabs[i].path = path }
        if let title { tabs[i].title = title }
    }

    /// Follows the library after a reload. `locate` returns the notebook's current path and title
    /// (found by manifest id first, then by path), or nil when it is gone (deleted, trashed).
    /// Tabs of notebooks that are gone are dropped, except `protecting` (the tab whose session is
    /// live: it may be in the middle of a move). Returns true when anything changed.
    @discardableResult
    public mutating func reconcile(protecting: String? = nil,
                                   locate: (DocumentTab) -> (path: String, title: String)?) -> Bool {
        let before = self
        var kept: [DocumentTab] = []
        for var tab in tabs {
            if let found = locate(tab) {
                tab.path = found.path
                tab.title = found.title
                kept.append(tab)
            } else if tab.id == protecting {
                kept.append(tab)
            }
        }
        if kept.map(\.id) != tabs.map(\.id) {
            let oldIndex = activeIndex
            tabs = kept
            if let a = activeID, tab(a) == nil {
                // The active notebook went away: its neighbour takes over, like closing it.
                activeID = tabs.isEmpty ? nil : tabs[min(oldIndex ?? 0, tabs.count - 1)].id
            }
            if tabs.isEmpty { showsEditor = false }
        } else {
            tabs = kept
        }
        return self != before
    }

    /// Removes tabs for which `drop` is true (notebooks another window claims after a restore).
    public mutating func removeAll(where drop: (DocumentTab) -> Bool) {
        _ = reconcile(protecting: nil) { drop($0) ? nil : ($0.path, $0.title) }
    }
}

/// Every window's tabs, in `Application Support/Nib/window-tabs.json`, keyed by a window id the
/// window keeps in its scene storage. A window whose scene was not restored (Mac Catalyst without
/// window restoration, a fresh launch) adopts the newest list that no open window uses.
public struct WindowTabsFile: Codable, Sendable, Equatable {
    public struct Entry: Codable, Sendable, Equatable {
        public var tabs: DocumentTabs
        public var savedAt: Date
    }

    public var windows: [String: Entry] = [:]
    /// Lists of windows that are gone are forgotten beyond this many.
    public static let maxWindows = 8

    public init() {}

    public static func load(from url: URL) -> WindowTabsFile {
        guard let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder.tabs.decode(WindowTabsFile.self, from: data) else { return WindowTabsFile() }
        return file
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder.tabs.encode(self).write(to: url, options: .atomic)
    }

    /// Stores a window's list; an empty list removes the window. Keeps at most `maxWindows`, newest first.
    public mutating func set(_ tabs: DocumentTabs, for window: String, now: Date = Date()) {
        if tabs.isEmpty {
            windows[window] = nil
        } else {
            windows[window] = Entry(tabs: tabs, savedAt: now)
        }
        if windows.count > Self.maxWindows {
            let keep = windows.sorted { $0.value.savedAt > $1.value.savedAt }.prefix(Self.maxWindows).map(\.key)
            windows = windows.filter { keep.contains($0.key) }
        }
    }

    /// The tabs for `window`. A window without a list of its own takes over the newest list that no
    /// window in `inUse` owns (the list moves to the new id). Empty when there is none.
    public mutating func restore(for window: String, inUse: Set<String>) -> DocumentTabs {
        if let entry = windows[window] { return entry.tabs }
        guard let orphan = windows.filter({ $0.key != window && !inUse.contains($0.key) })
            .max(by: { $0.value.savedAt < $1.value.savedAt }) else { return DocumentTabs() }
        windows[orphan.key] = nil
        windows[window] = orphan.value
        return orphan.value.tabs
    }
}

/// Notebooks the user switched to Read Only (the toolbar's Editing Mode), by manifest id. Per
/// device, in `Application Support/Nib/read-only-notebooks.json`. This is a viewing choice and is
/// different from a notebook the store opened read-only (newer format, recovered manifest): that
/// one is forced and cannot be switched off here.
public struct ReadOnlyNotebooks: Codable, Sendable, Equatable {
    public private(set) var ids: Set<String> = []

    public init(ids: Set<String> = []) { self.ids = ids }

    public func contains(_ id: String) -> Bool { ids.contains(id) }

    public mutating func set(_ id: String, readOnly: Bool) {
        if readOnly { ids.insert(id) } else { ids.remove(id) }
    }

    public static func load(from url: URL) -> ReadOnlyNotebooks {
        guard let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder.tabs.decode(ReadOnlyNotebooks.self, from: data) else { return ReadOnlyNotebooks() }
        return file
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder.tabs.encode(self).write(to: url, options: .atomic)
    }
}

/// Where each notebook was left (page, zoom and scroll), by manifest id, so opening it from the library goes back
/// there. Per device and never synced, in `Application Support/Nib/notebook-places.json`; nothing goes into the
/// notebook package.
public struct NotebookPlaces: Codable, Sendable, Equatable {
    public struct Place: Codable, Sendable, Equatable {
        public var page: PageID
        /// The page's index when it was left: a page deleted since falls back to the one now at this index.
        public var index: Int
        public var spot: DocumentTab.Spot?
        public var savedAt: Date

        public init(page: PageID, index: Int, spot: DocumentTab.Spot?, savedAt: Date = Date()) {
            self.page = page
            self.index = index
            self.spot = spot
            self.savedAt = savedAt
        }
    }

    public private(set) var places: [String: Place] = [:]
    /// The places of notebooks left longest ago are forgotten beyond this many.
    public static let maxPlaces = 500

    public init() {}

    public func place(for notebookID: String?) -> Place? { notebookID.flatMap { places[$0] } }

    public mutating func set(_ place: Place, for notebookID: String) {
        places[notebookID] = place
        if places.count > Self.maxPlaces {
            let keep = Set(places.sorted { $0.value.savedAt > $1.value.savedAt }.prefix(Self.maxPlaces).map(\.key))
            places = places.filter { keep.contains($0.key) }
        }
    }

    public static func load(from url: URL) -> NotebookPlaces {
        guard let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder.tabs.decode(NotebookPlaces.self, from: data) else { return NotebookPlaces() }
        return file
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder.tabs.encode(self).write(to: url, options: .atomic)
    }
}

/// Text for the tab menu's info rows.
public enum TabInfo {
    /// The tab width: 226 points in a landscape iPad window, 196 in portrait.
    public static func tabWidth(barWidth: Double) -> Double { barWidth < 1000 ? 196 : 226 }

    /// "Documents" for the root, else "Documents › School › Biology".
    public static func location(folderPath: String, rootName: String = "Documents") -> String {
        let parts = folderPath.split(separator: "/").map(String.init)
        return ([rootName] + parts).joined(separator: " \u{203A} ")
    }

    /// "3 of 4" (current page is zero-based).
    public static func pages(current: Int, count: Int) -> String {
        guard count > 0 else { return "0" }
        return "\(min(max(current, 0), count - 1) + 1) of \(count)"
    }
}

extension JSONEncoder {
    static var tabs: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .prettyPrinted]
        e.dateEncodingStrategy = .iso8601
        return e
    }
}

extension JSONDecoder {
    static var tabs: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
