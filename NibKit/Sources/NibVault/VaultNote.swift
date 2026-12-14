import Foundation
import NibMarkdown

/// A UTF-16 range that can be stored in the index cache.
public struct VaultRange: Hashable, Sendable, Codable {
    public var location: Int
    public var length: Int
    public init(_ location: Int, _ length: Int) {
        self.location = location
        self.length = length
    }
    public init(_ r: NSRange) { self.init(r.location, r.length) }
    public var ns: NSRange { NSRange(location: location, length: length) }
    public var end: Int { location + length }
}

/// One link in a note. Ranges are UTF-16 offsets into the note's text.
public struct VaultLink: Hashable, Sendable, Codable {
    public enum Kind: String, Hashable, Sendable, Codable {
        /// `[[target#subpath|alias]]`
        case wikilink
        /// `![[target#subpath|alias]]`
        case embed
        /// `[text](target.md#subpath)`, a local destination.
        case markdown
    }

    public var kind: Kind
    /// The whole construct.
    public var range: VaultRange
    /// The target as written (for Markdown links: percent-encoded, as in the file). Rename replaces exactly these
    /// characters and nothing else.
    public var targetRange: VaultRange
    /// The target, decoded (percent-decoding for Markdown links), without subpath or alias.
    public var target: String
    /// After the first `#`, without it: `Heading`, `^blockid`, `A#B`. nil when there is no `#`.
    public var subpath: String?
    /// After the first `|` (wikilinks and embeds), or the link text (Markdown links).
    public var alias: String?
    /// 0-based line of the link's start.
    public var line: Int
}

public struct VaultHeading: Hashable, Sendable, Codable {
    public var level: Int
    public var text: String
    public var line: Int
    /// UTF-16 location of the heading's line start.
    public var location: Int
}

public struct VaultBlockID: Hashable, Sendable, Codable {
    /// Without the `^`.
    public var id: String
    public var line: Int
    public var location: Int
}

public struct VaultTag: Hashable, Sendable, Codable {
    /// Without `#`, as written (`project/alpha`).
    public var name: String
    public var line: Int
    /// nil for a tag from frontmatter.
    public var location: Int?
}

/// Size and modification date: a note whose stamp did not change is not read again.
public struct VaultStamp: Hashable, Sendable, Codable {
    public var size: Int
    public var modified: Double
    public init(size: Int, modified: Double) {
        self.size = size
        self.modified = modified
    }
}

/// What the index knows about one `.md` file.
public struct VaultNote: Hashable, Sendable, Codable {
    /// Relative to the vault root, `/`-separated, with the extension.
    public var path: String
    public var aliases: [String]
    public var headings: [VaultHeading]
    public var blockIDs: [VaultBlockID]
    public var links: [VaultLink]
    public var tags: [VaultTag]
    public var stamp: VaultStamp?
    /// The note's text was not read (an iCloud placeholder): it resolves by name, but has no links, tags or headings.
    public var unread: Bool

    public init(path: String, aliases: [String] = [], headings: [VaultHeading] = [], blockIDs: [VaultBlockID] = [],
                links: [VaultLink] = [], tags: [VaultTag] = [], stamp: VaultStamp? = nil, unread: Bool = false) {
        self.path = path
        self.aliases = aliases
        self.headings = headings
        self.blockIDs = blockIDs
        self.links = links
        self.tags = tags
        self.stamp = stamp
        self.unread = unread
    }

    /// The file name without `.md`: what a wikilink names.
    public var title: String { VaultPath.title(of: path) }

    /// Reads a note's text. Links, tags and ids come from `MarkdownDocument`'s tokens, so nothing inside code, math,
    /// comments or frontmatter counts.
    public init(path: String, text: String, stamp: VaultStamp? = nil) {
        self.init(path: path, document: MarkdownDocument(text), stamp: stamp)
    }

    public init(path: String, document d: MarkdownDocument, stamp: VaultStamp? = nil) {
        self.init(path: path, stamp: stamp)
        let u = d.units
        // Line starts, for line numbers.
        var lineStarts = [0]
        var i = 0
        while i < u.count {
            if u[i] == 13 {
                if i + 1 < u.count, u[i + 1] == 10 { i += 1 }
                lineStarts.append(i + 1)
            } else if u[i] == 10 {
                lineStarts.append(i + 1)
            }
            i += 1
        }
        func line(of loc: Int) -> Int {
            var lo = 0, hi = lineStarts.count - 1
            while lo < hi {
                let mid = (lo + hi + 1) / 2
                if lineStarts[mid] <= loc { lo = mid } else { hi = mid - 1 }
            }
            return lo
        }
        func str(_ a: Int, _ b: Int) -> String { String(decoding: u[a..<b], as: UTF16.self) }
        func trimmed(_ a: Int, _ b: Int) -> String { str(a, b).trimmingCharacters(in: .whitespacesAndNewlines) }

        for b in d.blocks {
            let base = b.range.location
            switch b.kind {
            case .frontmatter:
                let fm = VaultFrontmatter(str(base, b.range.upperBound))
                aliases = fm.list("aliases") + fm.list("alias")
                for t in fm.list("tags") + fm.list("tag") {
                    let name = t.hasPrefix("#") ? String(t.dropFirst()) : t
                    if !name.isEmpty { tags.append(VaultTag(name: name, line: 0, location: nil)) }
                }
                continue
            case .heading(let level):
                let markers = b.tokens.filter { if case .headingMarker = $0.kind { return true } else { return false } }
                if let open = markers.first {
                    var lineEnd = b.range.upperBound
                    while lineEnd > base, u[lineEnd - 1] == 10 || u[lineEnd - 1] == 13 { lineEnd -= 1 }
                    let close = markers.count > 1 ? base + markers[1].range.location : lineEnd
                    let start = base + open.range.upperBound
                    headings.append(VaultHeading(level: level, text: start < close ? trimmed(start, close) : "",
                                                 line: line(of: base), location: base))
                }
            case .setextHeading(let level):
                if let under = b.tokens.first(where: { if case .setextUnderline = $0.kind { return true } else { return false } }) {
                    let text = trimmed(base, base + under.range.location)
                        .split(whereSeparator: { $0 == "\n" || $0 == "\r" }).map { $0.trimmingCharacters(in: .whitespaces) }
                        .joined(separator: " ")
                    headings.append(VaultHeading(level: level, text: text, line: line(of: base), location: base))
                }
            default:
                break
            }
            for t in b.tokens {
                let a = base + t.range.location, z = base + t.range.upperBound
                switch t.kind {
                case .wikilink, .embed:
                    let open = t.kind == .embed ? 3 : 2
                    guard z - a >= open + 2 else { continue }
                    if let l = Self.wikilink(u, from: a + open, to: z - 2, whole: VaultRange(a, z - a),
                                             kind: t.kind == .embed ? .embed : .wikilink, line: line(of: a)) {
                        links.append(l)
                    }
                case .link:
                    if let l = Self.markdownLink(u, from: a, to: z, line: line(of: a)) { links.append(l) }
                case .image:
                    // `![alt](path)`: a local image is a link to that file (moves keep its path working).
                    if z - a > 1, var l = Self.markdownLink(u, from: a + 1, to: z, line: line(of: a)) {
                        l.range = VaultRange(a, z - a)
                        links.append(l)
                    }
                case .tag:
                    tags.append(VaultTag(name: str(a + 1, z), line: line(of: a), location: a))
                case .blockID:
                    blockIDs.append(VaultBlockID(id: str(a + 1, z), line: line(of: a), location: a))
                default:
                    break
                }
            }
        }
    }

    /// `target#subpath|alias` between `from` and `to`.
    static func wikilink(_ u: [UInt16], from: Int, to: Int, whole: VaultRange, kind: VaultLink.Kind, line: Int) -> VaultLink? {
        var bar = to
        for k in from..<to where u[k] == 124 { bar = k; break }
        // In a table the alias bar is written `\|`: the backslash is not part of the target.
        let targetEnd = bar < to && bar > from && u[bar - 1] == 92 ? bar - 1 : bar
        var hash = targetEnd
        for k in from..<targetEnd where u[k] == 35 { hash = k; break }
        // The target range leaves out padding (`[[ Note ]]`), so a rename keeps it.
        var ts = from, te = hash
        while ts < te, u[ts] == 32 || u[ts] == 9 { ts += 1 }
        while te > ts, u[te - 1] == 32 || u[te - 1] == 9 { te -= 1 }
        let target = String(decoding: u[ts..<te], as: UTF16.self)
        let subpath = hash < targetEnd ? String(decoding: u[(hash + 1)..<targetEnd], as: UTF16.self) : nil
        let alias = bar < to ? String(decoding: u[(bar + 1)..<to], as: UTF16.self) : nil
        return VaultLink(kind: kind, range: whole, targetRange: VaultRange(ts, te - ts), target: target,
                         subpath: subpath, alias: alias, line: line)
    }

    /// `[text](destination "title")` with a local destination (no scheme, not only a fragment).
    static func markdownLink(_ u: [UInt16], from a: Int, to z: Int, line: Int) -> VaultLink? {
        // The text closes at the `](` that the parser paired: the last `](` whose `(` opens the destination.
        var close = -1
        var depth = 0
        var k = a + 1
        while k < z {
            let c = u[k]
            if c == 92 { k += 2; continue }
            if c == 91 { depth += 1 }
            if c == 93 {
                if depth == 0 { close = k; break }
                depth -= 1
            }
            k += 1
        }
        guard close > a, close + 1 < z, u[close + 1] == 40 else { return nil }
        var ds = close + 2
        while ds < z - 1, u[ds] == 32 || u[ds] == 9 { ds += 1 }
        var de: Int
        if ds < z, u[ds] == 60 { // <destination>
            ds += 1
            de = ds
            while de < z - 1, u[de] != 62 { de += 1 }
        } else {
            // Everything to the closing parenthesis (the parser accepts spaces), less a
            // trailing `"title"`, `'title'` or `(title)` after white space.
            de = z - 1
            while de > ds, u[de - 1] == 32 || u[de - 1] == 9 { de -= 1 }
            if de > ds, [34, 39, 41].contains(u[de - 1]) {
                let closeMark = u[de - 1]
                let openMark: UInt16 = closeMark == 41 ? 40 : closeMark
                var t = de - 2
                while t > ds, u[t] != openMark { t -= 1 }
                if t > ds, u[t - 1] == 32 || u[t - 1] == 9 {
                    de = t
                    while de > ds, u[de - 1] == 32 || u[de - 1] == 9 { de -= 1 }
                }
            }
        }
        guard de > ds else { return nil }
        let dest = String(decoding: u[ds..<de], as: UTF16.self)
        // Not local: a scheme (`https:`, `mailto:`, `obsidian:`) or a bare fragment.
        if dest.hasPrefix("#") { return nil }
        if let colon = dest.firstIndex(of: ":"), !dest[..<colon].contains("/") { return nil }
        var hash = de
        for p in ds..<de where u[p] == 35 { hash = p; break }
        let raw = String(decoding: u[ds..<hash], as: UTF16.self)
        let target = raw.removingPercentEncoding ?? raw
        let subpathRaw = hash < de ? String(decoding: u[(hash + 1)..<de], as: UTF16.self) : nil
        let subpath = subpathRaw.map { $0.removingPercentEncoding ?? $0 }
        let text = String(decoding: u[(a + 1)..<close], as: UTF16.self)
        return VaultLink(kind: .markdown, range: VaultRange(a, z - a), targetRange: VaultRange(ds, hash - ds),
                         target: target, subpath: subpath, alias: text, line: line)
    }
}

/// The YAML Obsidian writes for properties, read for `aliases` and `tags` only: `key: value`, `key: [a, b]`, and
/// `key:` followed by `- item` lines. Anything else is ignored. Never written.
struct VaultFrontmatter {
    private var values: [String: [String]] = [:]

    init(_ block: String) {
        var lines = block.components(separatedBy: CharacterSet.newlines)
        // Drop the opening and closing delimiter lines.
        if let f = lines.first, f.trimmingCharacters(in: .whitespaces) == "---" { lines.removeFirst() }
        while let l = lines.last, l.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        if let l = lines.last, ["---", "..."].contains(l.trimmingCharacters(in: .whitespaces)) { lines.removeLast() }
        var current: String?
        for raw in lines {
            let indented = raw.first == " " || raw.first == "\t"
            let l = raw.trimmingCharacters(in: .whitespaces)
            if l.isEmpty || l.hasPrefix("#") { continue }
            if l.hasPrefix("- "), let key = current, indented || values[key] != nil {
                values[key, default: []].append(Self.scalar(String(l.dropFirst(2))))
                continue
            }
            if l == "-", current != nil { continue }
            guard !indented, let colon = l.firstIndex(of: ":") else { current = nil; continue }
            let key = l[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = l[l.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            current = key
            if value.isEmpty {
                values[key] = []
            } else if value.hasPrefix("["), value.hasSuffix("]") {
                values[key] = value.dropFirst().dropLast().split(separator: ",").map { Self.scalar(String($0)) }
                    .filter { !$0.isEmpty }
                current = nil
            } else {
                // `tags: a, b` and `tags: a b` both list tags; a single alias may hold spaces.
                values[key] = [Self.scalar(value)]
                current = nil
            }
        }
    }

    static func scalar(_ s: String) -> String {
        var v = s.trimmingCharacters(in: .whitespaces)
        if v.count >= 2, (v.hasPrefix("\"") && v.hasSuffix("\"")) || (v.hasPrefix("'") && v.hasSuffix("'")) {
            v = String(v.dropFirst().dropLast())
        }
        return v
    }

    func list(_ key: String) -> [String] {
        let v = values[key] ?? []
        if key == "tags" || key == "tag" {
            return v.flatMap { $0.split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init) }.filter { !$0.isEmpty }
        }
        return v.filter { !$0.isEmpty }
    }
}

extension VaultNote {
    /// The target of a `[[target#subpath|alias]]` token (its absolute range over `units`), as the index resolves it:
    /// empty for a link into the same note (`[[#Heading]]`), nil when the token is not a wikilink.
    public static func wikilinkTarget(_ units: [UInt16], token r: NSRange) -> String? {
        let a = r.location, z = r.location + r.length
        guard a >= 0, z <= units.count, z - a >= 4 else { return nil }
        return wikilink(units, from: a + 2, to: z - 2, whole: VaultRange(a, z - a), kind: .wikilink, line: 0)?.target
    }
}
