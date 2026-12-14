import Foundation

/// Paths inside a vault: relative to the root, `/`-separated, with the extension.
public enum VaultPath {
    /// The key names and paths are compared by: Unicode case folding on the precomposed form (APFS keeps names in
    /// the form they were typed; a name typed decomposed elsewhere must still match). Diacritics stay significant.
    public static func fold(_ s: String) -> String {
        s.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive], locale: nil)
    }

    public static func folder(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }

    public static func name(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return path }
        return String(path[path.index(after: slash)...])
    }

    /// The file name without `.md` (other extensions stay: an attachment's title is its full name).
    public static func title(of path: String) -> String {
        let n = name(of: path)
        if isNote(n) { return String(n.dropLast(3)) }
        return n
    }

    public static func isNote(_ path: String) -> Bool { path.lowercased().hasSuffix(".md") }

    public static func join(_ folder: String, _ name: String) -> String { folder.isEmpty ? name : folder + "/" + name }

    /// Folds `.` and `..` components; nil when the path climbs above the root.
    public static func normalize(_ path: String) -> String? {
        var out: [Substring] = []
        for c in path.split(separator: "/", omittingEmptySubsequences: true) {
            if c == "." { continue }
            if c == ".." {
                if out.isEmpty { return nil }
                out.removeLast()
                continue
            }
            out.append(c)
        }
        return out.joined(separator: "/")
    }

    public static func components(_ path: String) -> Int { path.split(separator: "/").count }

    /// Heading text as links compare it: case ignored, and the characters a heading link cannot hold (`#`, `|`, `^`,
    /// `:`, `%`, `[`, `]`) and runs of white space treated as one space.
    public static func headingKey(_ s: String) -> String {
        var out = ""
        var space = false
        for ch in fold(s) {
            if ch.isWhitespace || "#|^:%[]".contains(ch) {
                space = true
                continue
            }
            if space, !out.isEmpty { out.append(" ") }
            space = false
            out.append(ch)
        }
        return out
    }
}
