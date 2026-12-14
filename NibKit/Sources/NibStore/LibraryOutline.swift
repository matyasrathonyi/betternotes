import Foundation

/// The Mac library sidebar's outline (`MacLibraryTree`): Documents with its folders as a tree, then Favorites, Recents,
/// Vaults (while a vault is open) and Trash, then (while any item has a tag) a Tags heading and a row per tag with its
/// count, as Finder's and Notes' sidebars end with their tags. Which folders are open is the person's own (the disclosure arrows, Right and
/// Left), not tied to the folder shown; showing a folder only opens its ancestors so its row is visible.
/// Folder paths are relative to Documents (`""` is Documents itself), as in `LibraryFolderTree`.
public enum LibraryOutline {
    public enum Row: Hashable, Sendable {
        case documents
        case folder(String)
        case favorites
        case recents
        case vaults
        case trash
        /// The Tags heading: a label, never selected; the arrows pass over it.
        case tagsHeader
        /// One tag (without `#`): the items carrying it.
        case tag(String)

        /// The folder path a row stands for in the tree (Documents is `""`), or nil for the other rows.
        public var folderPath: String? {
            switch self {
            case .documents: ""
            case .folder(let path): path
            default: nil
            }
        }

        /// The row of a folder path (`""` is Documents).
        public static func of(folder: String) -> Row { folder.isEmpty ? .documents : .folder(folder) }
    }

    /// One visible line of the outline.
    public struct Line: Hashable, Sendable {
        public let row: Row
        /// 0 for Documents, Favorites, Recents, Vaults and Trash; a folder directly in Documents is 1.
        public let depth: Int
        public let hasChildren: Bool
        public let isExpanded: Bool
        /// A tag row's number of items.
        public var count: Int? = nil
    }

    /// The visible lines, top to bottom: folders inside closed folders are left out. `tags` (name and count, in the
    /// order shown) add the Tags heading and their rows after Trash.
    public static func lines(folders: [String], expanded: Set<String>, showsVaults: Bool,
                             tags: [(name: String, count: Int)] = []) -> [Line] {
        var out: [Line] = []
        let rootChildren = LibraryFolderTree.children(of: "", in: folders)
        let rootOpen = expanded.contains("")
        out.append(Line(row: .documents, depth: 0, hasChildren: !rootChildren.isEmpty, isExpanded: rootOpen))
        func walk(_ children: [String], _ depth: Int) {
            for child in children {
                let grand = LibraryFolderTree.children(of: child, in: folders)
                let open = expanded.contains(child)
                out.append(Line(row: .folder(child), depth: depth, hasChildren: !grand.isEmpty, isExpanded: open))
                if open { walk(grand, depth + 1) }
            }
        }
        if rootOpen { walk(rootChildren, 1) }
        out.append(Line(row: .favorites, depth: 0, hasChildren: false, isExpanded: false))
        out.append(Line(row: .recents, depth: 0, hasChildren: false, isExpanded: false))
        if showsVaults { out.append(Line(row: .vaults, depth: 0, hasChildren: false, isExpanded: false)) }
        out.append(Line(row: .trash, depth: 0, hasChildren: false, isExpanded: false))
        if !tags.isEmpty {
            out.append(Line(row: .tagsHeader, depth: 0, hasChildren: false, isExpanded: false))
            for t in tags { out.append(Line(row: .tag(t.name), depth: 0, hasChildren: false, isExpanded: false, count: t.count)) }
        }
        return out
    }

    /// The row that stands for `row` among `lines`: itself when visible, else its nearest visible ancestor (a closed
    /// folder hides the folder shown).
    public static func visible(_ row: Row, in lines: [Line]) -> Row? {
        if lines.contains(where: { $0.row == row }) { return row }
        guard case .folder(let path) = row else { return nil }
        for ancestor in LibraryFolderTree.ancestors(of: path).reversed() where lines.contains(where: { $0.row == .folder(ancestor) }) {
            return .folder(ancestor)
        }
        return lines.contains(where: { $0.row == .documents }) ? .documents : nil
    }

    /// `expanded` with every ancestor of `folder` open, so its row shows (the folder itself keeps its state).
    public static func revealing(_ folder: String, in expanded: Set<String>) -> Set<String> {
        guard !folder.isEmpty else { return expanded }
        return expanded.union([""] + LibraryFolderTree.ancestors(of: folder))
    }

    public enum Key: Sendable { case up, down, left, right }

    /// What an arrow key does in the outline.
    public struct Move: Equatable, Sendable {
        /// The row to select, or nil when the selection stays.
        public var select: Row?
        /// The open folders after the key.
        public var expanded: Set<String>
    }

    /// An arrow key on `from` (Finder's and the system outline's keys): Up and Down move a visible line; Right opens a
    /// closed folder that has folders, or goes to the first one of an open folder; Left closes an open folder, or goes
    /// to the folder it is in (Documents for a top folder).
    public static func key(_ key: Key, from: Row, folders: [String], expanded: Set<String>, showsVaults: Bool,
                           tags: [(name: String, count: Int)] = []) -> Move {
        // The Tags heading is a label: Up and Down pass over it.
        let lines = lines(folders: folders, expanded: expanded, showsVaults: showsVaults, tags: tags).filter { $0.row != .tagsHeader }
        let stay = Move(select: nil, expanded: expanded)
        guard let current = visible(from, in: lines), let i = lines.firstIndex(where: { $0.row == current }) else {
            return Move(select: lines.first?.row, expanded: expanded)
        }
        // A hidden folder's arrows start from the row that shows it.
        let line = lines[i]
        switch key {
        case .up:
            if current != from { return Move(select: current, expanded: expanded) }
            return i > 0 ? Move(select: lines[i - 1].row, expanded: expanded) : stay
        case .down:
            if current != from { return Move(select: current, expanded: expanded) }
            return i + 1 < lines.count ? Move(select: lines[i + 1].row, expanded: expanded) : stay
        case .right:
            guard let path = current.folderPath, line.hasChildren else { return stay }
            if !line.isExpanded { return Move(select: current == from ? nil : current, expanded: expanded.union([path])) }
            return Move(select: lines[i + 1].row, expanded: expanded)
        case .left:
            if let path = current.folderPath, line.hasChildren, line.isExpanded {
                return Move(select: current == from ? nil : current, expanded: expanded.subtracting([path]))
            }
            guard case .folder(let path) = current else { return current == from ? stay : Move(select: current, expanded: expanded) }
            return Move(select: .of(folder: LibraryFolderTree.parent(of: path)), expanded: expanded)
        }
    }

    /// A folder renamed or moved from `old` to `new`: open folders inside it follow.
    public static func renamed(_ expanded: Set<String>, from old: String, to new: String) -> Set<String> {
        Set(expanded.map { LibraryFolderTree.replacingPrefix(old, with: new, in: $0) ?? $0 })
    }
}

extension LibraryFolderTree {
    /// The folder a path is in (`""` for a top folder).
    public static func parent(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }

    /// `path` with its leading folder `old` replaced by `new` (`old` itself, or a path inside it), or nil when `path`
    /// is not `old` or inside it.
    public static func replacingPrefix(_ old: String, with new: String, in path: String) -> String? {
        guard !old.isEmpty else { return nil }
        if path == old { return new }
        guard path.hasPrefix(old + "/") else { return nil }
        return new + path.dropFirst(old.count)
    }
}
