import Foundation

/// Inline constructs inside one run of text (a paragraph, a heading's text, one list item or quote line, one
/// table cell). Code spans, comments, math and links are opaque; emphasis-like delimiters (`*`, `_`, `~~`, `==`)
/// pair by CommonMark's delimiter rules, simplified where Obsidian notes do not need more.
struct MDInlineParser {
    let u: [UInt16]
    /// Block start: token ranges are stored relative to it.
    let base: Int

    private struct Delim {
        var ch: UInt16
        var pos: Int
        var count: Int
        let orig: Int
        let canOpen: Bool
        let canClose: Bool
    }

    /// Closers found in one pass over the run, so that a hostile paragraph (thousands of `[`, `(`, backticks,
    /// `]]` or `%%` openers without closers) stays linear: every search is a lookup.
    final class Tables {
        let s: Int
        let e: Int
        /// Matching `]` for each `[` (and `)` for each `(`), same line, escapes skipped; -1 when none.
        var bracket: [Int32] = []
        var paren: [Int32] = []
        /// Next `]]` from here on the same line, -1 when none.
        var wikiClose: [Int32] = []
        /// Next `%%` and `$$` from here (any line), -1 when none.
        var percent2: [Int32] = []
        var dollar2: [Int32] = []
        /// Starts of backtick runs by length.
        var runs: [Int: [Int]] = [:]
        private var built = false

        init(_ s: Int, _ e: Int) {
            self.s = s
            self.e = e
        }

        func build(_ u: [UInt16]) {
            guard !built else { return }
            built = true
            let n = e - s
            bracket = [Int32](repeating: -1, count: n)
            paren = [Int32](repeating: -1, count: n)
            wikiClose = [Int32](repeating: -1, count: n + 1)
            percent2 = [Int32](repeating: -1, count: n + 1)
            dollar2 = [Int32](repeating: -1, count: n + 1)
            var bs: [Int] = [], ps: [Int] = []
            var k = s
            while k < e {
                let c = u[k]
                if C.isLineEnd(c) { bs.removeAll(keepingCapacity: true); ps.removeAll(keepingCapacity: true) }
                if c == C.backslash, k + 1 < e, C.isASCIIPunct(u[k + 1]) { k += 2; continue }
                if c == C.backtick {
                    var m = k
                    while m < e, u[m] == C.backtick { m += 1 }
                    runs[m - k, default: []].append(k)
                    k = m
                    continue
                }
                switch c {
                case C.lbracket: bs.append(k)
                case C.rbracket: if let o = bs.popLast() { bracket[o - s] = Int32(k) }
                case C.lparen: ps.append(k)
                case C.rparen: if let o = ps.popLast() { paren[o - s] = Int32(k) }
                default: break
                }
                k += 1
            }
            var w: Int32 = -1, pc: Int32 = -1, dl: Int32 = -1
            k = e - 1
            while k >= s {
                let c = u[k]
                if C.isLineEnd(c) { w = -1 }
                if k + 1 < e {
                    if c == C.rbracket, u[k + 1] == C.rbracket { w = Int32(k) }
                    if c == C.percent, u[k + 1] == C.percent { pc = Int32(k) }
                    if c == C.dollar, u[k + 1] == C.dollar { dl = Int32(k) }
                }
                wikiClose[k - s] = w
                percent2[k - s] = pc
                dollar2[k - s] = dl
                k -= 1
            }
        }
    }

    @inline(__always) private func rel(_ a: Int, _ b: Int) -> NSRange { NSRange(location: a - base, length: b - a) }

    /// `![...](...)` or `![[...]]`: an image (`MDImageRef`), a note embed (`MDEmbedRef`) or a file embed (a PDF, a
    /// zip) is all syntax, drawn as the picture, the note's text, the PDF's first page or the file's box in Live
    /// Preview until the caret touches it; anything else stays a link shown as written.
    private func imageToken(_ kind: MDTokenKind, _ a: Int, _ b: Int) -> MDToken {
        let text = String(utf16CodeUnits: Array(u[a..<b]), count: b - a)
        guard MDImageRef.parse(text) != nil || (kind == .embed && (MDEmbedRef.parse(text) != nil || MDEmbedRef.isFileEmbed(text)))
        else { return MDToken(kind: kind, range: rel(a, b), syntax: [], reveal: .always) }
        return MDToken(kind: kind, range: rel(a, b), syntax: [rel(a, b)], reveal: .touch)
    }

    func parse(_ r: Range<Int>, into tokens: inout [MDToken]) {
        guard !r.isEmpty else { return }
        parse(r, Tables(r.lowerBound, r.upperBound), depth: 0, into: &tokens)
    }

    /// Link text is parsed again inside the link, to this depth (deeper nesting stays plain inside).
    static let maxDepth = 6

    private func parse(_ r: Range<Int>, _ t: Tables, depth: Int, into tokens: inout [MDToken]) {
        let s = r.lowerBound, e = r.upperBound
        func needTables() -> Tables { t.build(u); return t }
        var delims: [Delim] = []
        var i = s
        while i < e {
            let c = u[i]
            switch c {
            case C.backslash:
                if i + 1 < e, C.isASCIIPunct(u[i + 1]) {
                    // The backslash shows while the caret is on its line.
                    var ls = i, le = i
                    while ls > s, !C.isLineEnd(u[ls - 1]) { ls -= 1 }
                    while le < e, !C.isLineEnd(u[le]) { le += 1 }
                    tokens.append(MDToken(kind: .escape, range: rel(i, i + 2), syntax: [rel(i, i + 1)], reveal: .lines(rel(ls, le))))
                    i += 2
                    continue
                }
            case C.backtick:
                var n = i
                while n < e, u[n] == C.backtick { n += 1 }
                let len = n - i
                if let close = findRun(len, from: n, to: e, needTables()) {
                    tokens.append(MDToken(kind: .code, range: rel(i, close + len),
                                          syntax: [rel(i, n), rel(close, close + len)], reveal: .touch))
                    i = close + len
                } else {
                    i = n
                }
                continue
            case C.percent:
                if i + 1 < e, u[i + 1] == C.percent, let close = next(needTables().percent2, i + 2, e, t) {
                    tokens.append(MDToken(kind: .comment, range: rel(i, close + 2), syntax: [], reveal: .always))
                    i = close + 2
                    continue
                }
            case C.dollar:
                if let end = math(at: i, e, needTables()) {
                    // Typeset in place away from the caret (the app draws it); the source while the caret touches it.
                    tokens.append(MDToken(kind: .math, range: rel(i, end), syntax: [rel(i, end)], reveal: .touch))
                    i = end
                    continue
                }
            case C.bang:
                if i + 2 < e, u[i + 1] == C.lbracket, u[i + 2] == C.lbracket, let close = wikiClose(i + 3, e, needTables()) {
                    tokens.append(imageToken(.embed, i, close + 2))
                    i = close + 2
                    continue
                }
                if i + 1 < e, u[i + 1] == C.lbracket, let l = link(at: i + 1, e, needTables()) {
                    tokens.append(imageToken(.image, i, l.end))
                    i = l.end
                    continue
                }
            case C.lbracket:
                if i + 1 < e, u[i + 1] == C.lbracket, let close = wikiClose(i + 2, e, needTables()) {
                    // `[[target|alias]]`: the target and pipe hide when an alias is shown.
                    var syntax = [rel(i, i + 2)]
                    if let bar = (i + 2..<close).first(where: { u[$0] == C.pipe }) {
                        syntax.append(rel(i + 2, bar + 1))
                    }
                    syntax.append(rel(close, close + 2))
                    tokens.append(MDToken(kind: .wikilink, range: rel(i, close + 2), syntax: syntax, reveal: .touch))
                    i = close + 2
                    continue
                }
                if i + 1 < e, u[i + 1] == C.caret {
                    var j = i + 2
                    while j < e, u[j] != C.rbracket, u[j] != C.lbracket, !C.isWhite(u[j]) { j += 1 }
                    if j > i + 2, j < e, u[j] == C.rbracket {
                        tokens.append(MDToken(kind: .footnoteRef, range: rel(i, j + 1), syntax: [], reveal: .always))
                        i = j + 1
                        continue
                    }
                }
                if let l = link(at: i, e, needTables()) {
                    tokens.append(MDToken(kind: .link, range: rel(i, l.end),
                                          syntax: [rel(i, i + 1), rel(l.textEnd, l.end)], reveal: .touch))
                    if depth < Self.maxDepth { parse(i + 1..<l.textEnd, t, depth: depth + 1, into: &tokens) }
                    i = l.end
                    continue
                }
            case C.caret:
                if i + 1 < e, u[i + 1] == C.lbracket, let close = lookup(needTables().bracket, i + 1, e, t) {
                    tokens.append(MDToken(kind: .inlineFootnote, range: rel(i, close + 1), syntax: [], reveal: .always))
                    i = close + 1
                    continue
                }
                if i > s, C.isSpace(u[i - 1]), let end = blockID(at: i, e) {
                    tokens.append(MDToken(kind: .blockID, range: rel(i, end), syntax: [], reveal: .always))
                    i = end
                    continue
                }
            case C.lt:
                if let end = autolink(at: i, e) {
                    tokens.append(MDToken(kind: .autolink, range: rel(i, end), syntax: [rel(i, i + 1), rel(end - 1, end)],
                                          reveal: .touch))
                    i = end
                    continue
                }
                if let h = html(at: i, e) {
                    tokens.append(MDToken(kind: .html(h.tag), range: rel(i, h.end),
                                          syntax: [rel(i, h.openEnd), rel(h.closeStart, h.end)], reveal: .touch))
                    if depth < Self.maxDepth, h.openEnd < h.closeStart {
                        parse(h.openEnd..<h.closeStart, t, depth: depth + 1, into: &tokens)
                    }
                    i = h.end
                    continue
                }
            case 104: // h
                if i == s || !C.isAlnum(u[i - 1]), let end = bareURL(at: i, e) {
                    tokens.append(MDToken(kind: .url, range: rel(i, end), syntax: [], reveal: .always))
                    i = end
                    continue
                }
            case C.hash:
                if i == s || C.isWhite(u[i - 1]), let end = tag(at: i, e) {
                    tokens.append(MDToken(kind: .tag, range: rel(i, end), syntax: [], reveal: .always))
                    i = end
                    continue
                }
            case C.star, C.underscore, C.tilde, C.equals:
                var n = i
                while n < e, u[n] == c { n += 1 }
                let count = n - i
                if (c == C.tilde || c == C.equals) && count != 2 { i = n; continue }
                let before: UInt16 = i == s ? C.space : u[i - 1]
                let after: UInt16 = n >= e ? C.space : u[n]
                let left = !C.isWhite(after) && (!C.isPunct(after) || C.isWhite(before) || C.isPunct(before))
                let right = !C.isWhite(before) && (!C.isPunct(before) || C.isWhite(after) || C.isPunct(after))
                let canOpen: Bool, canClose: Bool
                if c == C.underscore {
                    canOpen = left && (!right || C.isPunct(before))
                    canClose = right && (!left || C.isPunct(after))
                } else {
                    canOpen = left
                    canClose = right
                }
                if canOpen || canClose {
                    delims.append(Delim(ch: c, pos: i, count: count, orig: count, canOpen: canOpen, canClose: canClose))
                }
                i = n
                continue
            default:
                break
            }
            i += 1
        }
        if !delims.isEmpty { pairDelimiters(&delims, into: &tokens) }
    }

    /// CommonMark's "process emphasis" with a linked list of live delimiters and openers-bottom limits, so it
    /// stays linear in the number of delimiters.
    private func pairDelimiters(_ d: inout [Delim], into tokens: inout [MDToken]) {
        let n = d.count
        var prev = Array(-1..<(n - 1))
        var next = Array(1...n)
        var bottom: [Int: Int] = [:]
        func unlink(_ k: Int) {
            if prev[k] >= 0 { next[prev[k]] = next[k] }
            if next[k] < n { prev[next[k]] = prev[k] }
        }
        var ci = 0
        while ci < n {
            let closer = d[ci]
            guard closer.canClose, closer.count > 0 else { ci = next[ci]; continue }
            let star = closer.ch == C.star || closer.ch == C.underscore
            let key = Int(closer.ch) << 3 | (closer.canOpen ? 4 : 0) | (closer.orig % 3)
            let floor = bottom[key] ?? -1
            var oi = prev[ci]
            var found = -1
            while oi > floor {
                let o = d[oi]
                if o.ch == closer.ch, o.canOpen, o.count > 0 {
                    if star {
                        let odd = (o.canClose || closer.canOpen) && (o.orig + closer.orig) % 3 == 0
                            && !(o.orig % 3 == 0 && closer.orig % 3 == 0)
                        if !odd { found = oi; break }
                    } else if o.count == 2 && closer.count == 2 {
                        found = oi; break
                    }
                }
                oi = prev[oi]
            }
            if found < 0 {
                bottom[key] = prev[ci]
                if !closer.canOpen { unlink(ci) }
                ci = next[ci]
                continue
            }
            let o = d[found]
            let use = star ? ((o.count >= 2 && closer.count >= 2) ? 2 : 1) : 2
            let open = NSRange(location: o.pos + o.count - use - base, length: use)
            let close = NSRange(location: closer.pos - base, length: use)
            let kind: MDTokenKind
            switch closer.ch {
            case C.tilde: kind = .strike
            case C.equals: kind = .highlight
            default: kind = use == 2 ? .strong : .emphasis
            }
            tokens.append(MDToken(kind: kind, range: NSRange(location: open.location, length: close.end - open.location),
                                  syntax: [open, close], reveal: .touch))
            d[found].count -= use
            d[ci].count -= use
            d[ci].pos += use
            // Delimiters between the pair can no longer open or close anything.
            next[found] = ci
            prev[ci] = found
            if d[found].count == 0 { unlink(found) }
            if d[ci].count == 0 {
                let nx = next[ci]
                unlink(ci)
                ci = nx
            }
        }
    }

    // MARK: Scanners

    @inline(__always) private func lookup(_ table: [Int32], _ k: Int, _ e: Int, _ t: Tables) -> Int? {
        guard k >= t.s, k < t.e else { return nil }
        let v = Int(table[k - t.s])
        return v >= 0 && v < e ? v : nil
    }

    @inline(__always) private func next(_ table: [Int32], _ k: Int, _ e: Int, _ t: Tables) -> Int? {
        guard k >= t.s, k <= t.e, k < e else { return nil }
        let v = Int(table[k - t.s])
        return v >= 0 && v + 1 < e ? v : nil
    }

    /// The next backtick run of exactly `len` at or after `from`.
    private func findRun(_ len: Int, from: Int, to e: Int, _ t: Tables) -> Int? {
        guard let starts = t.runs[len] else { return nil }
        var lo = 0, hi = starts.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if starts[mid] < from { lo = mid + 1 } else { hi = mid }
        }
        return lo < starts.count && starts[lo] < e ? starts[lo] : nil
    }

    /// `]]` before the line ends, with something between.
    private func wikiClose(_ from: Int, _ e: Int, _ t: Tables) -> Int? {
        guard let k = next(t.wikiClose, from, e, t), k > from else { return nil }
        return k
    }

    /// `[text](destination "title")` starting at the `[`.
    private func link(at open: Int, _ e: Int, _ t: Tables) -> (textEnd: Int, end: Int)? {
        guard let close = lookup(t.bracket, open, e, t), close + 1 < e, u[close + 1] == C.lparen,
              let end = lookup(t.paren, close + 1, e, t) else { return nil }
        return (close, end + 1)
    }

    private func math(at i: Int, _ e: Int, _ t: Tables) -> Int? {
        if i + 1 < e, u[i + 1] == C.dollar {
            if let close = next(t.dollar2, i + 2, e, t), close > i + 2 { return close + 2 }
            return nil
        }
        guard i + 1 < e, !C.isWhite(u[i + 1]) else { return nil }
        if i > 0, u[i - 1] == C.backslash { return nil }
        var k = i + 1
        while k < e {
            let c = u[k]
            if c == C.lf, k + 1 < e, u[k + 1] == C.lf { return nil }
            if c == C.backslash { k += 2; continue }
            if c == C.dollar {
                if !C.isWhite(u[k - 1]), k + 1 >= e || !C.isDigit(u[k + 1]) { return k + 1 }
                return nil
            }
            k += 1
        }
        return nil
    }

    private func blockID(at i: Int, _ e: Int) -> Int? {
        var k = i + 1
        while k < e, C.isAlnum(u[k]) || u[k] == C.minus { k += 1 }
        guard k > i + 1 else { return nil }
        var t = k
        while t < e, C.isSpace(u[t]) { t += 1 }
        return t == e || C.isLineEnd(u[t]) ? k : nil
    }

    /// `<b>text</b>` and the other `MDHTMLTag` elements on one line: the opening tag (attributes allowed), the first
    /// matching closing tag after it.
    private func html(at i: Int, _ e: Int) -> (tag: MDHTMLTag, openEnd: Int, closeStart: Int, end: Int)? {
        func isLetter(_ c: UInt16) -> Bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) }
        var k = i + 1
        while k < e, isLetter(u[k]) { k += 1 }
        guard k > i + 1, k < e else { return nil }
        let name = String(decoding: u[(i + 1)..<k], as: UTF16.self)
        guard let tag = MDHTMLTag(name: name), u[k] == C.gt || C.isSpace(u[k]) else { return nil }
        while k < e, u[k] != C.gt {
            if C.isLineEnd(u[k]) || u[k] == C.lt { return nil }
            k += 1
        }
        guard k < e else { return nil }
        let openEnd = k + 1
        let close = Array("</\(name.lowercased())>".utf16)
        var j = openEnd
        while j + close.count <= e {
            if C.isLineEnd(u[j]) { return nil }
            if u[j] == C.lt, (0..<close.count).allSatisfy({ m in
                let c = u[j + m]
                return c == close[m] || (c >= 65 && c <= 90 && c + 32 == close[m])
            }) {
                return (tag, openEnd, j, j + close.count)
            }
            j += 1
        }
        return nil
    }

    private func autolink(at i: Int, _ e: Int) -> Int? {
        var k = i + 1
        var sawColon = false, sawAt = false
        while k < e {
            let c = u[k]
            if c == C.gt { return (sawColon || sawAt) && k > i + 1 ? k + 1 : nil }
            if C.isWhite(c) || c == C.lt { return nil }
            if c == C.colon { sawColon = true }
            if c == C.at { sawAt = true }
            k += 1
        }
        return nil
    }

    private static let http: [UInt16] = Array("http://".utf16)
    private static let https: [UInt16] = Array("https://".utf16)

    private func bareURL(at i: Int, _ e: Int) -> Int? {
        func has(_ p: [UInt16]) -> Bool {
            guard i + p.count <= e else { return false }
            for (o, ch) in p.enumerated() where u[i + o] != ch { return false }
            return true
        }
        let start: Int
        if has(Self.https) { start = i + 8 } else if has(Self.http) { start = i + 7 } else { return nil }
        var k = start
        var parens = 0
        while k < e, !C.isWhite(u[k]), u[k] != C.lt {
            if u[k] == C.lparen { parens += 1 }
            if u[k] == C.rparen {
                if parens == 0 { break }
                parens -= 1
            }
            k += 1
        }
        while k > start, [C.dot, C.colon, 44, 59, C.bang, 63, C.quote, 39].contains(u[k - 1]) { k -= 1 }
        return k > start ? k : nil
    }

    private func tag(at i: Int, _ e: Int) -> Int? {
        var k = i + 1
        var allDigits = true
        while k < e {
            let c = u[k]
            if C.isWhite(c) { break }
            if c < 128 {
                if C.isAlnum(c) {
                    if !C.isDigit(c) { allDigits = false }
                } else if c == C.underscore || c == C.minus || c == C.slash {
                    allDigits = false
                } else {
                    break
                }
            } else {
                allDigits = false
            }
            k += 1
        }
        return k > i + 1 && !allDigits ? k : nil
    }
}
