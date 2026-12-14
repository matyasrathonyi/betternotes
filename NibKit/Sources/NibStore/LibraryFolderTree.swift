import Foundation

/// The library's folders as a tree, for the Mac sidebar's folder outline (`-NibMacLibraryTree YES`). Paths are relative
/// to the Documents folder (`""` is the root, `School/Maths` a nested folder), as in `LibraryMoveRules`.
public enum LibraryFolderTree {
    /// The folders directly inside `parent`, by name as the Finder sorts them (numbers by value, case ignored).
    public static func children(of parent: String, in folders: [String]) -> [String] {
        folders.filter { !$0.isEmpty && LibraryMoveRules.parent(of: $0) == parent }
            .sorted { name($0).localizedStandardCompare(name($1)) == .orderedAscending }
    }

    /// The navigation stack that shows `folder`: every folder from the root down to it (`A/B/C` is `A`, `A/B`,
    /// `A/B/C`); empty for the root.
    public static func chain(to folder: String) -> [String] {
        guard !folder.isEmpty else { return [] }
        var out: [String] = []
        var current = ""
        for part in folder.split(separator: "/", omittingEmptySubsequences: true) {
            current = current.isEmpty ? String(part) : current + "/" + part
            out.append(current)
        }
        return out
    }

    /// The folders that must be expanded for `folder` to show in the outline: its ancestors, not itself.
    public static func ancestors(of folder: String) -> [String] { Array(chain(to: folder).dropLast()) }

    /// The last component of a path.
    public static func name(_ path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
    }
}
