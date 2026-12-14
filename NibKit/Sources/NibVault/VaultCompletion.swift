import Foundation

/// `[[` and `#` completion in a Markdown note: `[[` lists notes,
/// `[[Note#` its headings, `[[Note#^` its blocks, `[[Note|` its aliases, `#ta` the vault's tags. Accepting writes
/// plain source text only.
public enum VaultCompletion {
    public enum Kind: Equatable, Sendable {
        case note
        case heading(note: String)
        case block(note: String)
        case alias(note: String)
        case tag
    }

    /// What the caret is completing.
    public struct Context: Equatable, Sendable {
        public var kind: Kind
        /// What is typed so far.
        public var query: String
        /// The text accepting replaces: from the start of the query to the caret (UTF-16).
        public var range: NSRange
        /// After `![[`: attachments are offered too.
        public var embed: Bool
    }

    public struct Suggestion: Equatable, Sendable {
        /// The row.
        public var title: String
        /// A second line: the note's folder, the heading level, or the note an alias belongs to.
        public var detail: String?
        /// What replaces `Context.range`.
        public var insert: String
        /// The link is complete after it: `]]` follows (typed if not there yet) and the caret goes past it.
        public var closes: Bool
    }

    /// The completion the caret is in, or nil. `units` is the note's text; `caret` a collapsed selection.
    public static func context(_ u: [UInt16], caret: Int) -> Context? {
        guard caret > 0, caret <= u.count else { return nil }
        var lineStart = caret
        while lineStart > 0, u[lineStart - 1] != 10, u[lineStart - 1] != 13 { lineStart -= 1 }
        // `[[` before the caret on this line, with no `]]` between.
        var k = caret - 1
        while k > lineStart {
            if u[k] == 93, u[k - 1] == 93 { break }
            if u[k] == 91, u[k - 1] == 91 {
                let start = k + 1
                let q = String(decoding: u[start..<caret], as: UTF16.self)
                let embed = k >= lineStart + 2 && u[k - 2] == 33
                if let bar = q.firstIndex(of: "|") {
                    let note = String(q[..<bar])
                    let after = q.distance(from: q.startIndex, to: q.index(after: bar))
                    return Context(kind: .alias(note: stripSub(note)), query: String(q[q.index(after: bar)...]),
                                   range: NSRange(location: start + utf16(q, after), length: caret - start - utf16(q, after)),
                                   embed: embed)
                }
                if let hash = q.firstIndex(of: "#") {
                    let note = String(q[..<hash])
                    var rest = String(q[q.index(after: hash)...])
                    var offset = utf16(q, q.distance(from: q.startIndex, to: hash)) + 1
                    if rest.hasPrefix("^") {
                        rest.removeFirst()
                        offset += 1
                        return Context(kind: .block(note: note), query: rest,
                                       range: NSRange(location: start + offset, length: caret - start - offset), embed: embed)
                    }
                    return Context(kind: .heading(note: note), query: rest,
                                   range: NSRange(location: start + offset, length: caret - start - offset), embed: embed)
                }
                return Context(kind: .note, query: q, range: NSRange(location: start, length: caret - start), embed: embed)
            }
            k -= 1
        }
        // `#tag`: a `#` at the line start or after white space, then tag characters to the caret.
        var t = caret
        while t > lineStart, isTagChar(u[t - 1]) { t -= 1 }
        guard t > lineStart, u[t - 1] == 35, t < caret else { return nil }
        let hash = t - 1
        guard hash == lineStart || u[hash - 1] == 32 || u[hash - 1] == 9 else { return nil }
        let q = String(decoding: u[t..<caret], as: UTF16.self)
        guard !q.allSatisfy(\.isNumber) else { return nil }
        return Context(kind: .tag, query: q, range: NSRange(location: t, length: caret - t), embed: false)
    }

    private static func utf16(_ s: String, _ characters: Int) -> Int {
        s[s.startIndex..<s.index(s.startIndex, offsetBy: characters)].utf16.count
    }

    private static func stripSub(_ s: String) -> String {
        if let h = s.firstIndex(of: "#") { return String(s[..<h]) }
        return s
    }

    private static func isTagChar(_ c: UInt16) -> Bool {
        if c >= 128 { return !(c == 0x3000 || (c >= 0x2000 && c <= 0x206F)) }
        return (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c == 45 || c == 47
    }

    /// The suggestions for `context`, best first, at most `limit`.
    public static func suggestions(_ context: Context, index: VaultIndex, source: String, limit: Int = 50) -> [Suggestion] {
        switch context.kind {
        case .note:
            var scored: [(Int, Suggestion)] = []
            let paths = Array(index.notes.keys) + (context.embed ? Array(index.attachments) : [])
            for p in paths where p != source || !context.query.isEmpty {
                let title = VaultPath.isNote(p) ? VaultPath.title(of: p) : VaultPath.name(of: p)
                let folder = VaultPath.folder(of: p)
                let text = index.linkText(to: p, from: source)
                if let s = fuzzyScore(context.query, title) ?? fuzzyScore(context.query, p).map({ $0 - 20 }) {
                    scored.append((s, Suggestion(title: title, detail: folder.isEmpty ? nil : folder, insert: text, closes: true)))
                }
                for a in index.notes[p]?.aliases ?? [] where !context.query.isEmpty {
                    if let s = fuzzyScore(context.query, a) {
                        scored.append((s - 1, Suggestion(title: a, detail: title, insert: text + "|" + a, closes: true)))
                    }
                }
            }
            return best(scored, limit)
        case .heading(let name):
            guard let note = target(name, index: index, source: source) else { return [] }
            var scored: [(Int, Suggestion)] = []
            for h in note.headings where !h.text.isEmpty {
                if let s = fuzzyScore(context.query, h.text) {
                    scored.append((s, Suggestion(title: h.text, detail: "H\(h.level)", insert: h.text, closes: true)))
                }
            }
            return best(scored, limit, keepOrder: context.query.isEmpty)
        case .block(let name):
            guard let note = target(name, index: index, source: source) else { return [] }
            var scored: [(Int, Suggestion)] = []
            for b in note.blockIDs {
                if let s = fuzzyScore(context.query, b.id) {
                    scored.append((s, Suggestion(title: "^" + b.id, detail: "Line \(b.line + 1)", insert: b.id, closes: true)))
                }
            }
            return best(scored, limit, keepOrder: context.query.isEmpty)
        case .alias(let name):
            guard let note = target(name, index: index, source: source) else { return [] }
            var scored: [(Int, Suggestion)] = []
            for a in note.aliases {
                if let s = fuzzyScore(context.query, a) { scored.append((s, Suggestion(title: a, detail: nil, insert: a, closes: true))) }
            }
            return best(scored, limit, keepOrder: context.query.isEmpty)
        case .tag:
            var scored: [(Int, Suggestion)] = []
            for (name, count) in index.tagCounts() {
                if let s = fuzzyScore(context.query, name) {
                    scored.append((s, Suggestion(title: "#" + name, detail: count == 1 ? "1 note" : "\(count) notes",
                                                 insert: name, closes: false)))
                }
            }
            return best(scored, limit)
        }
    }

    private static func target(_ name: String, index: VaultIndex, source: String) -> VaultNote? {
        index.resolvePath(name, from: source).flatMap { index.notes[$0] }
    }

    private static func best(_ scored: [(Int, Suggestion)], _ limit: Int, keepOrder: Bool = false) -> [Suggestion] {
        if keepOrder { return Array(scored.prefix(limit).map(\.1)) }
        return Array(scored.enumerated().sorted { a, b in
            if a.element.0 != b.element.0 { return a.element.0 > b.element.0 }
            if a.element.1.title.count != b.element.1.title.count { return a.element.1.title.count < b.element.1.title.count }
            return a.offset < b.offset
        }.prefix(limit).map(\.element.1))
    }

    /// Subsequence match ignoring case and diacritics' composition: nil when `query` is not a subsequence of
    /// `candidate`. Higher is better: a prefix, word starts and runs of matched characters count; gaps cost.
    public static func fuzzyScore(_ query: String, _ candidate: String) -> Int? {
        let q = Array(VaultPath.fold(query))
        if q.isEmpty { return 0 }
        let c = Array(VaultPath.fold(candidate))
        var score = 0
        var qi = 0
        var last = -2
        for (ci, ch) in c.enumerated() where qi < q.count {
            guard ch == q[qi] else { continue }
            var s = 1
            if ci == 0 { s += 8 }
            else if !c[ci - 1].isLetter && !c[ci - 1].isNumber { s += 5 }
            if last == ci - 1 { s += 4 } else if last >= 0 { s -= min(3, ci - last - 1) }
            score += s
            last = ci
            qi += 1
        }
        guard qi == q.count else { return nil }
        return score - c.count / 8
    }
}
