import Foundation

/// A folder the person opened as a vault: the pure parts. The app keeps a
/// security-scoped bookmark per folder; here are the tab paths that name its notes, the tree the sidebar shows and the
/// trash rule read from the vault's own settings. Nothing here writes inside a vault.
public enum VaultFolder {
    /// Tab paths of notes in an opened vault: `vault://<id>/<path in the vault>`. A library path never starts so
    /// (library paths are relative and never hold `//`).
    public static let tabPrefix = "vault://"

    public static func tabPath(id: String, path: String) -> String { tabPrefix + id + "/" + path }

    /// The vault id and the path inside it, or nil for a library path.
    public static func parse(tabPath: String) -> (id: String, path: String)? {
        guard tabPath.hasPrefix(tabPrefix) else { return nil }
        let rest = tabPath.dropFirst(tabPrefix.count)
        guard let slash = rest.firstIndex(of: "/"), slash != rest.startIndex else { return nil }
        let path = String(rest[rest.index(after: slash)...])
        guard !path.isEmpty else { return nil }
        return (String(rest[..<slash]), path)
    }

    // MARK: Trash

    /// Where a deleted file goes, as the vault records it in `.obsidian/app.json` (`"trashOption"`): the system
    /// Trash (Obsidian's default), the vault's own `.trash` folder, or nowhere (deleted for good).
    public enum Trash: String, Sendable {
        case system, local, none
    }

    /// The vault's choice; `.system` when the file is missing, unreadable or says nothing.
    public static func trash(appJSON data: Data?) -> Trash {
        guard let data, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let value = object["trashOption"] as? String, let option = Trash(rawValue: value) else { return .system }
        return option
    }

    /// The path in the vault a file moved to `.trash` gets: its name at the top of `.trash`, with a number before the
    /// extension when that name is taken (`Note 2.md`).
    public static func trashPath(for path: String, isFolder: Bool = false, taken: (String) -> Bool) -> String {
        let name = VaultPath.name(of: path)
        let ns = name as NSString
        let ext = isFolder ? "" : ns.pathExtension
        let stem = ext.isEmpty ? name : ns.deletingPathExtension
        var candidate = ".trash/" + name
        var n = 2
        while taken(candidate) {
            candidate = ".trash/" + stem + " \(n)" + (ext.isEmpty ? "" : "." + ext)
            n += 1
        }
        return candidate
    }

    // MARK: Tree

    /// A row of the vault's file tree.
    public struct Node: Hashable, Sendable, Identifiable {
        public var path: String
        public var isFolder: Bool
        public var isNote: Bool
        /// An iCloud placeholder (not downloaded yet).
        public var placeholder: Bool
        /// Folders: their rows; nil for files.
        public var children: [Node]?
        public var id: String { path }
        public var name: String { VaultPath.name(of: path) }
        /// What the row shows: a note without `.md`, anything else with its extension.
        public var title: String { isNote ? VaultPath.title(of: path) : name }
    }

    /// The tree of `root`: folders first, then files, each by name as Finder sorts (case-insensitive, numbers by
    /// value). Skips what the index skips (dot names such as `.obsidian` and `.trash`, symbolic links, notebook
    /// packages); keeps empty folders.
    public static func tree(root: URL) -> [Node] { walk(root, relative: "") }

    private static func walk(_ folder: URL, relative: String) -> [Node] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return [] }
        var folders: [Node] = [], files: [Node] = []
        for name in names {
            if name.hasPrefix("."), name.hasSuffix(".icloud"), name.count > 8 {
                let real = String(name.dropFirst().dropLast(7))
                guard !real.hasPrefix(".") else { continue }
                files.append(Node(path: VaultPath.join(relative, real), isFolder: false, isNote: VaultPath.isNote(real),
                                  placeholder: true, children: nil))
                continue
            }
            guard !name.hasPrefix(".") else { continue }
            let url = folder.appending(path: name)
            guard let type = (try? fm.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType else { continue }
            let rel = VaultPath.join(relative, name)
            if type == .typeDirectory {
                if VaultScanner.packageExtensions.contains((name as NSString).pathExtension.lowercased()) { continue }
                folders.append(Node(path: rel, isFolder: true, isNote: false, placeholder: false,
                                    children: walk(url, relative: rel)))
            } else if type == .typeRegular {
                files.append(Node(path: rel, isFolder: false, isNote: VaultPath.isNote(name), placeholder: false, children: nil))
            }
        }
        let order: (Node, Node) -> Bool = { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return folders.sorted(by: order) + files.sorted(by: order)
    }
}
