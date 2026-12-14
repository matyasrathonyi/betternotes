import Foundation

/// A note's frontmatter read as Obsidian's Properties: `key: value` rows with exact UTF-16 ranges into the note, so an
/// edit rewrites only the bytes of the one value (or key, or row) it changes. The YAML is never re-serialised: comments,
/// blank lines, key order, quoting and anything this reader does not understand stay byte for byte.
///
/// The reader covers what Obsidian writes and what people type by hand: plain, single- and double-quoted scalars,
/// `[a, b]` flow lists, `- item` block lists, comments. Anything else under a key (nested maps, `|` and `>` blocks,
/// anchors, multi-line scalars) is a `complex` row, shown as written and changed only as source. A line it cannot place
/// at all makes the frontmatter `valid == false`: Live Preview then shows the raw YAML.
public struct MDFrontmatter: Equatable, Sendable {
    /// The whole block, opening line to after the closing line's terminator (absolute; it starts at 0).
    public var range: NSRange
    /// Between the delimiter lines: from after the opening line's terminator to the closing line's start.
    public var body: NSRange
    public var properties: [MDProperty]
    /// Every line between the delimiters is a property, a blank line or a comment.
    public var valid: Bool

    /// Where the note's text starts (the caret's first place in Live Preview).
    public var bodyStart: Int { range.location + range.length }
}

public struct MDProperty: Equatable, Sendable {
    public enum Quote: Equatable, Sendable { case plain, single, double }

    public struct Scalar: Equatable, Sendable {
        /// The value as YAML reads it (quotes removed, escapes decoded).
        public var text: String
        /// As written, quotes included.
        public var range: NSRange
        public var quote: Quote
        /// A block list item's whole line, terminator included (empty for other scalars).
        public var line: NSRange
        /// A block list item: where its text goes after the dash (for an empty `-`).
        public var afterDash: Int
    }

    public enum Value: Equatable, Sendable {
        /// `key:` and nothing after it.
        case empty
        case scalar(Scalar)
        /// `- item` lines under the key.
        case blockList([Scalar])
        /// `[a, b]` on the key's line; `close` is the offset of `]`.
        case flowList([Scalar], open: Int, close: Int)
        /// Something this reader does not edit: shown as written (`raw`).
        case complex(raw: String)
    }

    public var key: String
    /// As written, quotes included.
    public var keyRange: NSRange
    /// Offset of the `:` after the key.
    public var colon: Int
    /// From the key's line start to after the property's last line (terminator included).
    public var lines: NSRange
    /// The end of the value as written on the key's line or its last item (before a comment and trailing spaces).
    public var valueEnd: Int
    public var value: Value

    /// The values as a list: list items, one scalar, or none. A `tags` scalar splits at commas and spaces (Obsidian).
    public var items: [String] {
        switch value {
        case .empty, .complex: return []
        case .scalar(let s):
            if MDPropertyType.isTagsKey(key) {
                return s.text.split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init)
            }
            return s.text.isEmpty ? [] : [s.text]
        case .blockList(let l), .flowList(let l, _, _): return l.map(\.text).filter { !$0.isEmpty }
        }
    }

    /// A list's items as written, empty ones included (what `setItems` compares against); else `items`.
    public var allItems: [String] {
        switch value {
        case .blockList(let l), .flowList(let l, _, _): return l.map(\.text)
        default: return items
        }
    }

    /// The single value as text (a list's items joined, for display only).
    public var text: String {
        switch value {
        case .empty: return ""
        case .scalar(let s): return s.text
        case .blockList, .flowList: return items.joined(separator: ", ")
        case .complex(let raw): return raw
        }
    }
}

/// Obsidian's property types. `.obsidian/types.json` may name them per key (read only, never written).
public enum MDPropertyType: String, Equatable, Sendable, CaseIterable {
    case text, list = "multitext", number, checkbox, date, datetime, tags, aliases

    static func isTagsKey(_ k: String) -> Bool { ["tags", "tag"].contains(k.lowercased()) }
    static func isAliasesKey(_ k: String) -> Bool { ["aliases", "alias"].contains(k.lowercased()) }

    /// The type a row shows as: the vault's setting for the key, else the key (`tags`, `aliases`, `cssclasses`), else
    /// what the value looks like.
    public static func of(_ p: MDProperty, types: [String: MDPropertyType] = [:]) -> MDPropertyType {
        if let t = types[p.key] ?? types[p.key.lowercased()] { return t }
        if isTagsKey(p.key) { return .tags }
        if isAliasesKey(p.key) { return .aliases }
        if p.key.lowercased() == "cssclasses" { return .list }
        switch p.value {
        case .blockList, .flowList: return .list
        case .empty, .complex: return .text
        case .scalar(let s):
            guard s.quote == .plain else { return .text }
            return inferred(s.text) ?? .text
        }
    }

    /// The type a plain scalar reads as, nil for text.
    static func inferred(_ t: String) -> MDPropertyType? {
        if t == "true" || t == "false" { return .checkbox }
        if MDFrontmatter.isNumber(t) { return .number }
        if MDFrontmatter.isDate(t) { return .date }
        if MDFrontmatter.isDateTime(t) { return .datetime }
        return nil
    }

    /// Reads `.obsidian/types.json` (`{"types": {"key": "number", ...}}`). Unknown names are ignored.
    public static func vaultTypes(json: Data) -> [String: MDPropertyType] {
        guard let obj = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let types = obj["types"] as? [String: String] else { return [:] }
        var out: [String: MDPropertyType] = [:]
        for (k, v) in types { if let t = MDPropertyType(rawValue: v) { out[k] = t } }
        return out
    }
}

extension MDFrontmatter {
    /// The keys suggested in every vault, before the vault's own.
    public static let builtInKeys = ["aliases", "cssclasses", "tags"]

    /// Key suggestions for a new property: `typed` matched by prefix (case ignored), then by containment; keys the
    /// note already has left out. Sorted alphabetically.
    public static func keySuggestions(_ typed: String, known: [String], existing: [String]) -> [String] {
        let have = Set(existing.map { $0.lowercased() })
        var seen = Set<String>()
        let all = (builtInKeys + known).filter { k in
            let l = k.lowercased()
            guard !have.contains(l), !seen.contains(l) else { return false }
            seen.insert(l)
            return true
        }.sorted { $0.lowercased() < $1.lowercased() }
        let q = typed.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return all }
        let prefix = all.filter { $0.lowercased().hasPrefix(q) }
        let inner = all.filter { !$0.lowercased().hasPrefix(q) && $0.lowercased().contains(q) }
        return prefix + inner
    }

    // MARK: Reading

    /// The note's frontmatter, if its first block is one.
    public static func of(_ doc: MarkdownDocument) -> MDFrontmatter? {
        guard let first = doc.blocks.first, first.kind == .frontmatter else { return nil }
        return parse(doc.units, block: first.range)
    }

    struct Line {
        var start: Int, end: Int, next: Int
    }

    static func lines(_ u: [UInt16], _ r: NSRange) -> [Line] {
        var out: [Line] = []
        var i = r.location
        let stop = r.location + r.length
        while i < stop {
            var e = i
            while e < stop, !C.isLineEnd(u[e]) { e += 1 }
            var n = e
            if n < stop, u[n] == C.cr { n += 1 }
            if n < stop, u[n] == C.lf { n += 1 }
            out.append(Line(start: i, end: e, next: n))
            if n == i { break }
            i = n
        }
        return out
    }

    /// Reads a frontmatter block (`block` from the parser: `---` line to after the closing line).
    public static func parse(_ u: [UInt16], block: NSRange) -> MDFrontmatter {
        let ls = lines(u, block)
        let inner = ls.count >= 2 ? Array(ls[1..<(ls.count - 1)]) : []
        let bodyStart = ls.first?.next ?? block.location
        let bodyEnd = ls.count >= 2 ? ls[ls.count - 1].start : bodyStart
        var fm = MDFrontmatter(range: block, body: NSRange(location: bodyStart, length: bodyEnd - bodyStart), properties: [], valid: true)
        func str(_ a: Int, _ b: Int) -> String { String(decoding: u[a..<b], as: UTF16.self) }
        func indent(_ l: Line) -> Int {
            var i = l.start
            while i < l.end, C.isSpace(u[i]) { i += 1 }
            return i - l.start
        }
        func isBlank(_ l: Line) -> Bool { (l.start..<l.end).allSatisfy { C.isSpace(u[$0]) } }
        func isComment(_ l: Line) -> Bool { let i = l.start + indent(l); return i < l.end && u[i] == C.hash }

        var k = 0
        while k < inner.count {
            let l = inner[k]
            if isBlank(l) || isComment(l) { k += 1; continue }
            guard indent(l) == 0, u[l.start] != C.minus || (l.start + 1 < l.end && !C.isSpace(u[l.start + 1])),
                  let key = readKey(u, l.start, l.end) else {
                fm.valid = false
                k += 1
                continue
            }
            // Lines that belong to this key: indented ones, and `- ` items at the key's own column (YAML allows both).
            // Under a block scalar (`|`, `>`) an indented `#` line is text, not a comment.
            let head = trimmedValue(u, key.colon + 1, l.end)
            // So is a line under a quoted value that its own line does not close (a scalar over several lines).
            let blockScalar = head.start < head.end && (u[head.start] == C.pipe || u[head.start] == C.gt
                || ((u[head.start] == C.quote || u[head.start] == 39) && quoted(u, head.start, l.end) == nil))
            var last = k
            var j = k + 1
            while j < inner.count {
                let m = inner[j]
                if isBlank(m) || (isComment(m) && !(blockScalar && indent(m) > 0)) { j += 1; continue }
                let dashAtZero = u[m.start] == C.minus && (m.start + 1 == m.end || C.isSpace(u[m.start + 1]))
                guard indent(m) > 0 || dashAtZero else { break }
                last = j
                j += 1
            }
            let rest = (key.colon + 1, l.end)
            var p = MDProperty(key: key.text, keyRange: NSRange(location: l.start, length: key.end - l.start), colon: key.colon,
                               lines: NSRange(location: l.start, length: inner[last].next - l.start), valueEnd: key.colon + 1,
                               value: .empty)
            let v = trimmedValue(u, rest.0, rest.1)
            if v.start == v.end {
                if last == k {
                    p.value = .empty
                } else {
                    // `- item` lines, else something nested.
                    var items: [MDProperty.Scalar] = []
                    var ok = true
                    for m in inner[(k + 1)...last] where !(isBlank(m) || isComment(m)) {
                        let d = m.start + indent(m)
                        guard u[d] == C.minus, d + 1 == m.end || C.isSpace(u[d + 1]) else { ok = false; break }
                        let iv = trimmedValue(u, d + 1, m.end)
                        if iv.start == iv.end {
                            items.append(.init(text: "", range: NSRange(location: iv.start, length: 0), quote: .plain,
                                               line: NSRange(location: m.start, length: m.next - m.start), afterDash: d + 1))
                            continue
                        }
                        guard var s = scalar(u, iv.start, iv.end), !s.nested else { ok = false; break }
                        s.value.line = NSRange(location: m.start, length: m.next - m.start)
                        s.value.afterDash = d + 1
                        items.append(s.value)
                    }
                    if ok, !items.isEmpty {
                        p.value = .blockList(items)
                        p.valueEnd = items.last!.range.location + items.last!.range.length
                    } else {
                        p.value = .complex(raw: str(inner[k + 1].start, inner[last].end))
                    }
                }
            } else if last != k {
                // A value on the key's line and more lines under it: a multi-line scalar or a block (`|`, `>`).
                p.value = .complex(raw: str(v.start, inner[last].end))
            } else if u[v.start] == C.lbracket {
                if let f = flow(u, v.start, v.end) {
                    p.value = .flowList(f, open: v.start, close: v.end - 1)
                    p.valueEnd = v.end
                } else {
                    p.value = .complex(raw: str(v.start, v.end))
                }
            } else if let s = scalar(u, v.start, v.end), !s.nested {
                p.value = .scalar(s.value)
                p.valueEnd = v.end
            } else {
                p.value = .complex(raw: str(v.start, v.end))
            }
            fm.properties.append(p)
            k = last + 1
        }
        return fm
    }

    struct Key { var text: String; var end: Int; var colon: Int }

    /// `key:` at `a` (plain or quoted), the colon followed by a space or the line end.
    static func readKey(_ u: [UInt16], _ a: Int, _ e: Int) -> Key? {
        if u[a] == C.quote || u[a] == 39 {
            guard let q = quoted(u, a, e), q.end < e, u[q.end] == C.colon, q.end + 1 == e || C.isSpace(u[q.end + 1]) else { return nil }
            return Key(text: q.text, end: q.end, colon: q.end)
        }
        var i = a
        while i < e {
            if u[i] == C.colon, i + 1 == e || C.isSpace(u[i + 1]) {
                var z = i
                while z > a, C.isSpace(u[z - 1]) { z -= 1 }
                guard z > a else { return nil }
                return Key(text: String(decoding: u[a..<z], as: UTF16.self), end: z, colon: i)
            }
            if u[i] == C.hash, i > a, C.isSpace(u[i - 1]) { return nil }
            i += 1
        }
        return nil
    }

    /// The value between `a` and `e` without surrounding spaces and without a trailing ` # comment` (outside quotes).
    static func trimmedValue(_ u: [UInt16], _ a: Int, _ e: Int) -> (start: Int, end: Int) {
        var s = a
        while s < e, C.isSpace(u[s]) { s += 1 }
        var z = e
        var i = s
        var q: UInt16 = 0
        // A quote opens a quoted scalar only as the value's first character or a flow list item's (after `[` or `,`):
        // `Rock 'n roll # best` is plain, and its comment stays a comment.
        let flow = s < e && u[s] == C.lbracket
        var lastNonSpace: UInt16 = 0
        while i < e {
            let c = u[i]
            defer { if !C.isSpace(c) { lastNonSpace = c } }
            if q != 0 {
                if c == q {
                    if q == 39, i + 1 < e, u[i + 1] == 39 { i += 2; continue }
                    q = 0
                } else if q == C.quote, c == C.backslash { i += 2; continue }
            } else if c == C.quote || c == 39, i == s || (flow && (lastNonSpace == C.lbracket || lastNonSpace == 44)) {
                q = c
            } else if c == C.hash, i == s || C.isSpace(u[i - 1]) {
                z = i
                break
            }
            i += 1
        }
        while z > s, C.isSpace(u[z - 1]) { z -= 1 }
        return (s, z)
    }

    struct Quoted { var text: String; var end: Int }

    /// A quoted scalar starting at `a` (`'` or `"`), closed before `e`.
    static func quoted(_ u: [UInt16], _ a: Int, _ e: Int) -> Quoted? {
        let q = u[a]
        var out: [UInt16] = []
        var i = a + 1
        while i < e {
            let c = u[i]
            if q == 39 {
                if c == 39 {
                    if i + 1 < e, u[i + 1] == 39 { out.append(39); i += 2; continue }
                    return Quoted(text: String(decoding: out, as: UTF16.self), end: i + 1)
                }
                out.append(c)
                i += 1
                continue
            }
            if c == C.quote { return Quoted(text: String(decoding: out, as: UTF16.self), end: i + 1) }
            if c == C.backslash, i + 1 < e {
                let n = u[i + 1]
                switch n {
                case 110: out.append(C.lf); i += 2
                case 116: out.append(C.tab); i += 2
                case 114: out.append(C.cr); i += 2
                case 48: out.append(0); i += 2
                case C.quote, C.backslash, C.slash, C.space: out.append(n); i += 2
                case 117 where i + 5 < e:
                    guard let v = UInt16(String(decoding: u[(i + 2)..<(i + 6)], as: UTF16.self), radix: 16) else { return nil }
                    out.append(v)
                    i += 6
                default: return nil
                }
                continue
            }
            out.append(c)
            i += 1
        }
        return nil
    }

    /// One scalar exactly filling `a..<e`. `nested`: it is a map or block (`a: b`, `{...}`, `|`), not a scalar.
    static func scalar(_ u: [UInt16], _ a: Int, _ e: Int) -> (value: MDProperty.Scalar, nested: Bool)? {
        let range = NSRange(location: a, length: e - a)
        let c = u[a]
        if c == C.quote || c == 39 {
            guard let q = quoted(u, a, e), q.end == e else { return nil }
            return (.init(text: q.text, range: range, quote: c == 39 ? .single : .double, line: NSRange(location: a, length: 0), afterDash: a), false)
        }
        // Indicators that start something other than a plain scalar.
        if [123, C.lbracket, C.pipe, C.gt, 38, C.star, C.bang, C.percent, C.at, C.backtick].contains(c) { return nil }
        var nested = false
        for i in a..<e where u[i] == C.colon && (i + 1 == e || C.isSpace(u[i + 1])) { nested = true }
        return (.init(text: String(decoding: u[a..<e], as: UTF16.self), range: range, quote: .plain,
                      line: NSRange(location: a, length: 0), afterDash: a), nested)
    }

    /// `[a, b]` on one line: its items (quoted or plain), nil for nesting or anything unbalanced.
    static func flow(_ u: [UInt16], _ a: Int, _ e: Int) -> [MDProperty.Scalar]? {
        guard e - a >= 2, u[a] == C.lbracket, u[e - 1] == C.rbracket else { return nil }
        var items: [MDProperty.Scalar] = []
        var i = a + 1
        let stop = e - 1
        while true {
            while i < stop, C.isSpace(u[i]) { i += 1 }
            if i == stop { return items.isEmpty ? items : nil }  // `[]`, or a trailing comma
            var z: Int
            if u[i] == C.quote || u[i] == 39 {
                guard let q = quoted(u, i, stop) else { return nil }
                z = q.end
            } else {
                z = i
                while z < stop, u[z] != 44 {
                    if [C.lbracket, C.rbracket, 123, 125].contains(u[z]) { return nil }
                    z += 1
                }
                while z > i, C.isSpace(u[z - 1]) { z -= 1 }
            }
            guard z > i, let s = scalar(u, i, z), !s.nested else { return nil }
            items.append(s.value)
            i = z
            while i < stop, C.isSpace(u[i]) { i += 1 }
            if i == stop { return items }
            guard u[i] == 44 else { return nil }
            i += 1
        }
    }

    static func isNumber(_ t: String) -> Bool {
        guard !t.isEmpty, t.first != "+", !t.hasPrefix("."), !t.hasSuffix("."), Double(t) != nil else { return false }
        return t.allSatisfy { $0.isASCII && ($0.isNumber || $0 == "." || $0 == "-" || $0 == "e" || $0 == "E") }
    }

    static func isDate(_ t: String) -> Bool {
        let c = Array(t.utf8)
        guard c.count == 10, c[4] == 45, c[7] == 45 else { return false }
        return [0, 1, 2, 3, 5, 6, 8, 9].allSatisfy { c[$0] >= 48 && c[$0] <= 57 }
    }

    static func isDateTime(_ t: String) -> Bool {
        let c = Array(t.utf8)
        guard c.count == 16 || c.count == 19, isDate(String(decoding: c[0..<10], as: UTF8.self)), c[10] == 84, c[13] == 58 else { return false }
        let digits = c.count == 16 ? [11, 12, 14, 15] : [11, 12, 14, 15, 17, 18]
        if c.count == 19, c[16] != 58 { return false }
        return digits.allSatisfy { c[$0] >= 48 && c[$0] <= 57 }
    }
}

// MARK: Writing

extension MDFrontmatter {
    /// A scalar written so YAML reads it back as `text` and as the same type: in the quote style it had when that
    /// still works, plain when that is safe, else double-quoted.
    public static func encode(_ text: String, as type: MDPropertyType, keeping quote: MDProperty.Quote = .plain,
                              inFlow: Bool = false) -> String {
        // Inside `[...]` a comma or bracket would end or split the item.
        if inFlow, quote == .plain, text.contains(where: { ",[]{}#".contains($0) }) { return doubleQuoted(text) }
        switch quote {
        case .double: return doubleQuoted(text)
        case .single where !text.contains(where: { $0 == "\n" || $0 == "\r" }):
            return "'" + text.replacingOccurrences(of: "'", with: "''") + "'"
        default: break
        }
        if isPlainSafe(text, as: type) { return text }
        return doubleQuoted(text)
    }

    static func doubleQuoted(_ s: String) -> String {
        var out = "\""
        for ch in s.unicodeScalars {
            switch ch {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if ch.value < 0x20 { out += String(format: "\\u%04X", ch.value) } else { out.unicodeScalars.append(ch) }
            }
        }
        return out + "\""
    }

    static func isPlainSafe(_ t: String, as type: MDPropertyType) -> Bool {
        guard let f = t.first, let l = t.last, !f.isWhitespace, !l.isWhitespace else { return false }
        if "-?:,[]{}#&*!|>'\"%@`".contains(f) {
            // `-5` is a number; `-x` is fine too, but `- x` is a list.
            if f == "-", t.count > 1, !t.dropFirst().first!.isWhitespace, !t.hasPrefix("---") {} else { return false }
        }
        if t.contains(": ") || t.contains(" #") || l == ":" { return false }
        if t.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "\t" }) { return false }
        if ["null", "~", "yes", "no", "on", "off", "y", "n"].contains(t.lowercased()) { return false }
        // Text that would read back as another type keeps its quotes.
        if type == .text || type == .list || type == .tags || type == .aliases {
            if let inferred = MDPropertyType.inferred(t) { return inferred == type }
            if ["true", "false"].contains(t.lowercased()) { return false }
        }
        return true
    }

    /// A key written so YAML reads it back.
    public static func encodeKey(_ key: String) -> String {
        let k = key.trimmingCharacters(in: .whitespaces)
        if isPlainSafe(k, as: .number), !k.contains(":") { return k }
        return doubleQuoted(k)
    }

    /// The line ending the frontmatter uses (its opening line's), else `fallback`.
    func lineEnding(_ u: [UInt16], fallback: String) -> String {
        let l = Self.lines(u, range).first
        guard let l, l.next > l.end else { return fallback }
        return String(decoding: u[l.end..<l.next], as: UTF16.self)
    }

    /// Where the selection goes through `changes` (applied from the end backwards, as `MDEdit` lists them).
    static func map(_ sel: NSRange, _ changes: [MDEdit.Change]) -> NSRange {
        var a = sel.location, b = sel.location + sel.length
        for c in changes {
            let d = c.text.utf16.count - c.range.length
            func m(_ x: Int) -> Int { x >= c.range.location + c.range.length ? x + d : (x > c.range.location ? c.range.location + c.text.utf16.count : x) }
            a = m(a)
            b = m(b)
        }
        return NSRange(location: a, length: max(0, b - a))
    }

    /// The changes from the end of the text backwards (each range holds in the text before any of them). At one
    /// offset the deletion goes first, so text inserted there survives it.
    func made(_ changes: [MDEdit.Change], selection: NSRange) -> MDEdit {
        let sorted = changes.sorted {
            $0.range.location != $1.range.location ? $0.range.location > $1.range.location : $0.range.length > $1.range.length
        }
        return MDEdit(changes: sorted, selection: Self.map(selection, sorted))
    }

    /// Where a property's value ends as written: a list's last line (before its terminator), else the value on the
    /// key's line (a comment after it stays).
    static func valueSpanEnd(_ p: MDProperty, _ u: [UInt16]) -> Int {
        if case .blockList = p.value { return p.lines.location + p.lines.length - terminatorLength(u, p.lines) }
        return p.valueEnd
    }

    /// Sets a scalar property (text, number, date, datetime, checkbox) to `text`. An empty text leaves `key:`.
    public func setValue(_ index: Int, _ text: String, type: MDPropertyType, units u: [UInt16], selection: NSRange) -> MDEdit? {
        guard properties.indices.contains(index) else { return nil }
        let p = properties[index]
        let after = p.colon + 1
        switch p.value {
        case .complex:
            return nil
        case .empty:
            guard !text.isEmpty else { return nil }
            return made([.init(NSRange(location: after, length: 0), " " + Self.encode(text, as: type))], selection: selection)
        case .scalar(let s):
            if s.text == text { return nil }
            if text.isEmpty {
                return made([.init(NSRange(location: after, length: s.range.location + s.range.length - after), "")], selection: selection)
            }
            return made([.init(s.range, Self.encode(text, as: type, keeping: s.quote))], selection: selection)
        case .blockList, .flowList:
            // A list becomes one value: the list's lines give way to it.
            let end = Self.valueSpanEnd(p, u)
            let new = text.isEmpty ? "" : " " + Self.encode(text, as: type)
            return made([.init(NSRange(location: after, length: end - after), new)], selection: selection)
        }
    }

    static func terminatorLength(_ u: [UInt16], _ r: NSRange) -> Int {
        var e = r.location + r.length
        var n = 0
        while e > r.location, C.isLineEnd(u[e - 1]) { e -= 1; n += 1 }
        return n
    }

    /// Replaces a list property's items with `items` through the fewest changes: items kept stay byte for byte, a
    /// removed item's line goes, a new item is a line like the last one. A scalar or empty value becomes a block list
    /// as Obsidian writes it (`key:` then `  - item` lines).
    public func setItems(_ index: Int, _ items: [String], type: MDPropertyType, units u: [UInt16], lineEnding fallback: String,
                         selection: NSRange) -> MDEdit? {
        guard properties.indices.contains(index) else { return nil }
        let p = properties[index]
        let le = lineEnding(u, fallback: fallback)
        let after = p.colon + 1
        switch p.value {
        case .complex:
            return nil
        case .blockList(let old) where !items.isEmpty:
            let kept = Self.keptItems(old.map(\.text), items)
            let keptOld = Set(kept.map(\.old))
            // Removed items: their lines go.
            var changes: [MDEdit.Change] = old.indices.filter { !keptOld.contains($0) }.map { .init(old[$0].line, "") }
            // New items: lines like their neighbour's, after the kept item before them (or where the first line starts).
            func insert(_ group: [String], after prev: Int?) {
                let model = old[prev ?? 0]
                let prefix = String(decoding: u[model.line.location..<model.afterDash], as: UTF16.self)
                let at = prev.map { old[$0].line.location + old[$0].line.length } ?? old[0].line.location
                changes.append(.init(NSRange(location: at, length: 0), group.map { prefix + " " + Self.encode($0, as: type) + le }.joined()))
            }
            var prev: Int?
            var group: [String] = []
            var next = 0
            for (j, item) in items.enumerated() {
                if next < kept.count, kept[next].new == j {
                    if !group.isEmpty { insert(group, after: prev) }
                    group = []
                    prev = kept[next].old
                    next += 1
                } else {
                    group.append(item)
                }
            }
            if !group.isEmpty { insert(group, after: prev) }
            return changes.isEmpty ? nil : made(changes, selection: selection)
        case .flowList(let old, let open, let close) where !items.isEmpty:
            let texts = old.map(\.text)
            if texts == items { return nil }
            func written(_ k: Int) -> String {
                String(decoding: u[old[k].range.location..<(old[k].range.location + old[k].range.length)], as: UTF16.self)
            }
            // Items added at the end: inserted before `]`.
            if items.count > texts.count, Array(items.prefix(texts.count)) == texts {
                let added = items.dropFirst(texts.count).map { Self.encode($0, as: type, inFlow: true) }.joined(separator: ", ")
                let at = old.last.map { $0.range.location + $0.range.length } ?? close
                return made([.init(NSRange(location: at, length: 0), (old.isEmpty ? "" : ", ") + added)], selection: selection)
            }
            // One item removed: it goes with the separator before it (after it, for the first).
            if items.count + 1 == texts.count, let k = (0..<texts.count).first(where: { Array(texts[..<$0] + texts[($0 + 1)...]) == items }) {
                let a = k == 0 ? old[k].range.location : old[k - 1].range.location + old[k - 1].range.length
                let b = k == 0 ? (old.count > 1 ? old[1].range.location : close) : old[k].range.location + old[k].range.length
                return made([.init(NSRange(location: a, length: b - a), "")], selection: selection)
            }
            // Otherwise the inside is written again, kept items as they were written.
            var byNew: [Int: Int] = [:]
            for pair in Self.keptItems(texts, items) { byNew[pair.new] = pair.old }
            let parts = items.indices.map { j in byNew[j].map(written) ?? Self.encode(items[j], as: type, inFlow: true) }
            return made([.init(NSRange(location: open + 1, length: close - open - 1), parts.joined(separator: ", "))], selection: selection)
        default:
            // Empty, a scalar, or a list emptied: written as Obsidian writes lists.
            let end = Self.valueSpanEnd(p, u)
            if items.isEmpty {
                if end == after { return nil }
                return made([.init(NSRange(location: after, length: end - after), "")], selection: selection)
            }
            if case .scalar(let s) = p.value, items == [s.text] { return nil }
            let text = items.map { le + "  - " + Self.encode($0, as: type) }.joined()
            return made([.init(NSRange(location: after, length: end - after), text)], selection: selection)
        }
    }

    /// The longest run of items kept in order (old index, new index), by text.
    static func keptItems(_ old: [String], _ new: [String]) -> [(old: Int, new: Int)] {
        let n = old.count, m = new.count
        var t = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                t[i][j] = old[i] == new[j] ? t[i + 1][j + 1] + 1 : max(t[i + 1][j], t[i][j + 1])
            }
        }
        var out: [(Int, Int)] = []
        var i = 0, j = 0
        while i < n, j < m {
            if old[i] == new[j] { out.append((i, j)); i += 1; j += 1 } else if t[i + 1][j] >= t[i][j + 1] { i += 1 } else { j += 1 }
        }
        return out.map { (old: $0.0, new: $0.1) }
    }

    /// Renames a property: only the key's bytes change.
    public func rename(_ index: Int, to key: String, selection: NSRange) -> MDEdit? {
        guard properties.indices.contains(index) else { return nil }
        let k = key.trimmingCharacters(in: .whitespaces)
        guard !k.isEmpty, k != properties[index].key else { return nil }
        // Another property has that name: YAML forbids the same key twice.
        guard !properties.indices.contains(where: { $0 != index && properties[$0].key.lowercased() == k.lowercased() }) else { return nil }
        return made([.init(properties[index].keyRange, Self.encodeKey(k))], selection: selection)
    }

    /// Removes a property: its lines go, nothing else.
    public func remove(_ index: Int, selection: NSRange) -> MDEdit? {
        guard properties.indices.contains(index) else { return nil }
        return made([.init(properties[index].lines, "")], selection: selection)
    }

    /// Adds `key:` (and a value, if given) as the last property, before the closing line. A frontmatter holding only
    /// blank lines has them replaced.
    public func add(key: String, value: String? = nil, type: MDPropertyType = .text, units u: [UInt16], lineEnding fallback: String,
                    selection: NSRange) -> MDEdit? {
        let k = key.trimmingCharacters(in: .whitespaces)
        guard !k.isEmpty else { return nil }
        let le = lineEnding(u, fallback: fallback)
        let line = Self.encodeKey(k) + ":" + (value.map { $0.isEmpty ? "" : " " + Self.encode($0, as: type) } ?? "") + le
        let blankBody = (body.location..<(body.location + body.length)).allSatisfy { C.isWhite(u[$0]) }
        if blankBody, body.length > 0 { return made([.init(body, line)], selection: selection) }
        return made([.init(NSRange(location: body.location + body.length, length: 0), line)], selection: selection)
    }

    /// A note without frontmatter gets one, holding `key:`, at its very start (as Obsidian writes it).
    public static func create(key: String, value: String? = nil, type: MDPropertyType = .text, lineEnding le: String,
                              selection: NSRange) -> MDEdit? {
        let k = key.trimmingCharacters(in: .whitespaces)
        guard !k.isEmpty else { return nil }
        let text = "---" + le + encodeKey(k) + ":" + (value.map { $0.isEmpty ? "" : " " + encode($0, as: type) } ?? "") + le + "---" + le
        let c = [MDEdit.Change(NSRange(location: 0, length: 0), text)]
        return MDEdit(changes: c, selection: map(selection, c))
    }
}

// MARK: Live Preview

public enum MarkdownProperties {
    /// Whether Live Preview shows the note's frontmatter as the Properties block (valid YAML this reader can place).
    public static func showsBlock(_ doc: MarkdownDocument) -> MDFrontmatter? {
        guard let fm = MDFrontmatter.of(doc), fm.valid else { return nil }
        return fm
    }

    /// The selection Live Preview allows: the caret never sits in frontmatter drawn as Properties (it goes to
    /// the start of the text below), unless the person chose to edit the YAML as source (`source`).
    public static func liveSelection(_ doc: MarkdownDocument, _ sel: NSRange, source: Bool = false) -> NSRange {
        guard !source, let first = doc.blocks.first, first.kind == .frontmatter, sel.location < first.range.length,
              showsBlock(doc) != nil else { return sel }
        let start = first.range.length
        let end = max(sel.location + sel.length, start)
        return NSRange(location: start, length: end - start)
    }

    /// Typing the third `-` of a first line `---` (no frontmatter yet) completes the block: a blank
    /// line and the closing `---` below, the caret on the blank line. `opensProperties` asks Live Preview for a new
    /// property's key.
    public static func opening(_ typed: String, _ doc: MarkdownDocument, selection s: NSRange, lineEnding le: String) -> MDEdit? {
        guard typed == "-", s.length == 0, s.location == 2, doc.length >= 2 else { return nil }
        let u = doc.units
        guard u[0] == C.minus, u[1] == C.minus, doc.length == 2 || C.isLineEnd(u[2]) else { return nil }
        if let first = doc.blocks.first, first.kind == .frontmatter { return nil }
        // A closing line already below would make it frontmatter as soon as the third dash lands: nothing to add.
        var probe = doc
        probe.replace(NSRange(location: 2, length: 0), with: "-")
        if probe.blocks.first?.kind == .frontmatter { return nil }
        let atEnd = doc.length == 2
        let text = "-" + le + le + "---" + (atEnd ? le : "")
        var e = MDEdit(changes: [.init(NSRange(location: 2, length: 0), text)],
                       selection: NSRange(location: 3 + le.utf16.count, length: 0))
        e.opensProperties = true
        return e
    }
}
