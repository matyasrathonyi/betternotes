/// File > Open Recent on the Mac (Apple's menu bar guideline: "lists recently opened documents and files", "the order
/// people last opened them, with the most recently opened document first", "don't display file paths", and a Clear
/// Menu item). Fed by the app's own recents (`RecentDocuments`, the same list as the empty search page). Pure data;
/// `App/System/MacMenuBar.swift` turns the rows into menu items.
public enum OpenRecentMenu {
    /// The most rows shown (the Mac's default for Open Recent is 10).
    public static let limit = 10

    public static let title = "Open Recent"
    public static let clearTitle = "Clear Menu"

    /// A document the library still has.
    public struct Document: Sendable, Equatable {
        public let id: String
        public let title: String
        /// The folder it is in, relative to the library ("" at the top), to tell two of the same name apart.
        public let folder: String

        public init(id: String, title: String, folder: String) {
            self.id = id
            self.title = title
            self.folder = folder
        }
    }

    public struct Row: Sendable, Equatable {
        public let id: String
        public let title: String
    }

    /// The rows for `recentIDs` (newest first) that are still in `documents`, at most `limit`. Two rows with the same
    /// title get their folder's name after it, as the Mac does for files of the same name; never a whole path.
    public static func rows(recentIDs: [String], documents: [Document], limit: Int = limit) -> [Row] {
        let byID = Dictionary(documents.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var seen = Set<String>()
        let picked = recentIDs.compactMap { id -> Document? in
            guard seen.insert(id).inserted else { return nil }
            return byID[id]
        }.prefix(max(0, limit))
        var count: [String: Int] = [:]
        for d in picked { count[d.title, default: 0] += 1 }
        return picked.map { d in
            guard count[d.title, default: 0] > 1 else { return Row(id: d.id, title: d.title) }
            let name = d.folder.split(separator: "/").last.map(String.init) ?? ""
            return Row(id: d.id, title: "\(d.title) (\(name.isEmpty ? "Documents" : name))")
        }
    }
}
