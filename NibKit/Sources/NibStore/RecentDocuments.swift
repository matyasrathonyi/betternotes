import Foundation
import NibFormat

/// Notebooks opened from the library, newest first, for the empty search page's "Recently Opened
/// Documents". Keyed by manifest id, so renames and moves keep the entry.
/// Per device, in a small JSON file in Application Support; never synced.
public struct RecentDocuments: Codable, Sendable, Equatable {
    public struct Entry: Codable, Sendable, Equatable {
        public var notebookID: String
        public var openedAt: Date

        public init(notebookID: String, openedAt: Date) {
            self.notebookID = notebookID
            self.openedAt = openedAt
        }
    }

    /// The most entries kept.
    public static let limit = 20

    public private(set) var entries: [Entry] = []

    public init(entries: [Entry] = []) {
        self.entries = entries
    }

    /// Ids, newest first.
    public var ids: [String] { entries.map(\.notebookID) }

    /// Puts `id` first (moving it if it is already listed) and drops the oldest past `limit`.
    public mutating func record(_ id: String, at date: Date = Date()) {
        guard !id.isEmpty else { return }
        entries.removeAll { $0.notebookID == id }
        entries.insert(Entry(notebookID: id, openedAt: date), at: 0)
        if entries.count > Self.limit { entries.removeLast(entries.count - Self.limit) }
    }

    /// Drops entries of notebooks no longer in the library. Returns whether anything changed.
    @discardableResult
    public mutating func prune(keeping live: Set<String>) -> Bool {
        let before = entries.count
        entries.removeAll { !live.contains($0.notebookID) }
        return entries.count != before
    }

    public mutating func clear() {
        entries = []
    }

    /// Ids that changed (a Markdown note's id is its path): the entries follow, keeping their order and dates.
    @discardableResult
    public mutating func rename(_ map: (String) -> String?) -> Bool {
        var changed = false
        for i in entries.indices {
            if let new = map(entries[i].notebookID) {
                entries[i].notebookID = new
                changed = true
            }
        }
        return changed
    }

    /// The listed ids that are in `live`, newest first, at most `count`.
    public func visible(in live: Set<String>, count: Int) -> [String] {
        Array(ids.filter(live.contains).prefix(max(0, count)))
    }

    public static func load(from url: URL) -> RecentDocuments {
        guard let data = try? Data(contentsOf: url),
              let file = try? NibJSON.decode(RecentDocuments.self, from: data) else { return RecentDocuments() }
        return file
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try NibJSON.encode(self).write(to: url, options: .atomic)
    }
}

/// Which folders can take dragged library items. Paths are relative to the Documents folder
/// (`""` is the root, `School/Maths` a nested folder).
public enum LibraryMoveRules {
    /// Whether an item at `itemPath` (a folder when `isFolder`) can move into `folder`: not into
    /// the folder it is already in, and a folder never into itself or below itself.
    public static func canMove(itemPath: String, isFolder: Bool, into folder: String) -> Bool {
        guard !itemPath.isEmpty else { return false }
        if parent(of: itemPath) == folder { return false }
        if isFolder, folder == itemPath || folder.hasPrefix(itemPath + "/") { return false }
        return true
    }

    /// The folder an item lives in, `""` at the root.
    public static func parent(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }
}
