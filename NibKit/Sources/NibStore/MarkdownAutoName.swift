import Foundation

/// A new Markdown note takes its name from its first line (the file name follows the title), instead of
/// staying `Untitled`. A name the user gave is never replaced.
public enum MarkdownAutoName {
    /// Longest automatic name, in characters (cut at a word where it can be).
    public static let limit = 60
    /// Only the start of a note is read for its name (a properties block and a few lines fit easily).
    public static let readLimit = 4000

    /// The line the name comes from: its range in `text` (UTF-16, without the line break) and the name it gives.
    public struct TitleLine: Equatable, Sendable {
        public let range: NSRange
        public let title: String
    }

    /// The name the note's first line gives, with that line's range: the first line with text after any properties
    /// block at the top, skipping code fences and rules, without its heading, list, task, quote or callout marker, with
    /// links reduced to their text, and without characters a file name or a wikilink cannot hold. Nil when the note has
    /// no such line yet.
    public static func titleLine(in fullText: String) -> TitleLine? {
        let ns = String(fullText.prefix(readLimit)) as NSString
        var lines: [NSRange] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byLines, .substringNotRequired]) { _, r, _, _ in
            lines.append(r)
        }
        func trimmed(_ r: NSRange) -> String { ns.substring(with: r).trimmingCharacters(in: .whitespaces) }
        var start = 0
        if let first = lines.first, trimmed(first) == "---",
           let end = lines.dropFirst().firstIndex(where: { trimmed($0) == "---" }) {
            start = end + 1
        }
        for r in lines.dropFirst(start) {
            let line = trimmed(r)
            if line.isEmpty || line.hasPrefix("```") || line.hasPrefix("~~~") { continue }
            if line.range(of: #"^([-*_]\s*){3,}$"#, options: .regularExpression) != nil { continue }
            guard let title = clean(line) else { continue }
            return TitleLine(range: r, title: title)
        }
        return nil
    }

    public static func title(fromText text: String) -> String? { titleLine(in: text)?.title }

    static func clean(_ line: String) -> String? {
        var s = line
        for pattern in [#"^#{1,6}\s+"#, #"^(>\s*)+"#, #"^\[![^\]]*\][+-]?\s*"#, #"^([-*+]|\d+[.)])\s+"#, #"^\[[ xX]\]\s+"#] {
            if let r = s.range(of: pattern, options: .regularExpression) { s.removeSubrange(r) }
        }
        // Links and embeds name their text: `[text](url)` keeps `text`, `[[target|alias]]` the alias, `![[x.png]]` `x`.
        s = s.replacingOccurrences(of: #"!?\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\[\[[^\]|]*\|([^\]]*)\]\]"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"!\[\[([^\]]*?)(\.[A-Za-z0-9]{2,5})?\]\]"#, with: "$1", options: .regularExpression)
        // Obsidian refuses these in a note's name (they break links), and a file name refuses some of them.
        let refused = CharacterSet(charactersIn: "*\"\\/<>:|?#^[]`")
        s = String(s.unicodeScalars.map { refused.contains($0) ? " " : Character($0) })
        s = s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while s.hasPrefix(".") { s.removeFirst() }
        while s.lowercased().hasSuffix(".md") { s.removeLast(3) }
        s = s.trimmingCharacters(in: .whitespaces)
        if s.count > limit {
            let cut = String(s.prefix(limit))
            if let space = cut.lastIndex(of: " "), cut.distance(from: cut.startIndex, to: space) >= limit / 2 {
                s = String(cut[..<space])
            } else {
                s = cut
            }
        }
        s = NameRules.sanitize(s)
        return s.isEmpty || s.lowercased() == "untitled" || s.allSatisfy({ "-_.".contains($0) }) ? nil : s
    }

    /// `stem` is `base`, or `base` with a clash number (` 2`, ` 3`, ...; digits only).
    static func matches(_ stem: String, base: String) -> Bool {
        guard stem.count >= base.count, stem.lowercased().hasPrefix(base.lowercased()) else { return false }
        let rest = stem.dropFirst(base.count)
        if rest.isEmpty { return true }
        guard rest.hasPrefix(" ") else { return false }
        let digits = rest.dropFirst()
        guard !digits.isEmpty, !digits.hasPrefix("0"), digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber),
              let n = Int(digits), n >= 2 else { return false }
        return true
    }

    /// The quick test before reading the note: `Untitled` (with a clash number), or the name given here.
    public static func mayFollow(stem: String, given: String?) -> Bool {
        matches(stem, base: "Untitled") || given.map { matches(stem, base: $0) } == true
    }

    /// True when a note whose file is named `stem` (no extension) still has an automatic name, so it may follow its
    /// first line: `Untitled` (`Untitled 2`, ...), the name this editor gave it last (`given`, with a number on a
    /// clash), or the name its first line gives now. Any other name was given by the user and stays.
    public static func followsFirstLine(stem: String, text: String, given: String? = nil) -> Bool {
        if matches(stem, base: "Untitled") { return true }
        if let given, matches(stem, base: given) { return true }
        if let now = title(fromText: text), matches(stem, base: now) { return true }
        return false
    }

    /// The new name (without a clash number) for a note named `stem` holding `text`, or nil to leave it: not an
    /// automatic name, no first line yet, or the name already follows the first line.
    public static func rename(stem: String, text: String, given: String? = nil) -> String? {
        guard followsFirstLine(stem: stem, text: text, given: given), let title = title(fromText: text) else { return nil }
        // The name given here, with a number of its own (`Chapter 3`), follows a first line without it.
        if let given, stem.lowercased() == given.lowercased() { return title.lowercased() == given.lowercased() ? nil : title }
        // `Plan 2` already follows `Plan` (the number came from a clash).
        if matches(stem, base: title) { return nil }
        return title
    }
}
