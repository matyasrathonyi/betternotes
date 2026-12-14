import Foundation
import NibFormat

/// Inline Markdown typing: `**x**`, `*x*`, `_x_`, `~~x~~`, `==x==`, `` `x` `` and `[text](url)`
/// convert when their closing marker is typed; `[`, `(`, `"` and the backtick pair up; a marker typed over a selection
/// wraps it. Pure: plain text in UTF-16 units.
extension MarkdownTyping {
    public enum Inline: Equatable, Sendable {
        case bold, italic, strike, highlight, code
        case link(String)
    }

    public struct InlineMatch: Equatable, Sendable {
        public var kind: Inline
        /// The opening marker (`**`, `[`), the formatted text, and the closing marker (`**`, `](url)`).
        public var open: Range<Int>
        public var content: Range<Int>
        public var close: Range<Int>
        public init(kind: Inline, open: Range<Int>, content: Range<Int>, close: Range<Int>) {
            self.kind = kind
            self.open = open
            self.content = content
            self.close = close
        }
    }

    /// The token whose closing marker ends at `end` in `line` (the paragraph's text with the keystroke in), or nil.
    /// `protected`: ranges that never convert (inline code already there).
    public static func inlineMatch(in line: String, endingAt end: Int, protected: [Range<Int>] = []) -> InlineMatch? {
        let u = Array(line.utf16)
        guard end > 0, end <= u.count else { return nil }
        let match: InlineMatch?
        if u[end - 1] == 0x29 /* ) */ {
            match = linkMatch(u, end: end)
        } else {
            match = delimiterMatch(u, end: end)
        }
        guard let match else { return nil }
        let whole = match.open.lowerBound ..< match.close.upperBound
        if protected.contains(where: { $0.overlaps(whole) }) { return nil }
        // Inside a code span still written out (`` `a *b*` ``, the closing backtick paired ahead of the caret): text.
        if match.kind != .code, codeSpans(u).contains(where: { $0.lowerBound < end && end < $0.upperBound }) { return nil }
        return match
    }

    /// The backtick code spans written out in `u`: a run of backticks to the next run of the same length.
    public static func codeSpans(_ u: [UInt16]) -> [Range<Int>] {
        var spans: [Range<Int>] = []
        var i = 0
        while i < u.count {
            guard u[i] == 0x60 else { i += 1; continue }
            var n = 0
            while i + n < u.count, u[i + n] == 0x60 { n += 1 }
            var j = i + n
            var closed = false
            while j < u.count {
                guard u[j] == 0x60 else { j += 1; continue }
                var m = 0
                while j + m < u.count, u[j + m] == 0x60 { m += 1 }
                if m == n {
                    spans.append(i ..< j + m)
                    i = j + m
                    closed = true
                    break
                }
                j += m
            }
            if !closed { i += n }
        }
        return spans
    }

    private static func isSpace(_ c: UInt16) -> Bool { c == 0x20 || c == 0x09 || c == 0xA0 || c == 0x2028 || c == 0x0A }

    /// Letters and digits of scripts that space their words (a marker after one is inside a word). Not emoji (surrogate
    /// halves) and not Chinese, Japanese or Korean, written without spaces: `中文**粗体**` converts.
    private static func isWordChar(_ c: UInt16) -> Bool {
        guard let s = Unicode.Scalar(c) else { return false }
        switch c {
        case 0x3040 ... 0x30FF, 0x3400 ... 0x4DBF, 0x4E00 ... 0x9FFF, 0xAC00 ... 0xD7AF, 0xF900 ... 0xFAFF, 0xFF00 ... 0xFFEF:
            return false
        default:
            return CharacterSet.alphanumerics.contains(s)
        }
    }

    /// Whether the opening marker at `p` is part of an address (`https://x.org/_a_`, a link's `](url`): no emphasis.
    private static func inAddress(_ u: [UInt16], _ p: Int) -> Bool {
        var start = p
        while start > 0, !isSpace(u[start - 1]) { start -= 1 }
        let word = String(decoding: u[start ..< p], as: UTF16.self)
        if word.contains("://") || word.hasPrefix("www.") { return true }
        // Inside an unclosed link destination: `](` with no `)` after it.
        if let open = word.range(of: "](", options: .backwards), !word[open.upperBound...].contains(")") { return true }
        return false
    }

    private static func delimiterMatch(_ u: [UInt16], end: Int) -> InlineMatch? {
        let c = u[end - 1]
        // The closing run must be complete: no more of the same marker after it.
        if end < u.count, u[end] == c { return nil }
        var k = 0
        while end - 1 - k >= 0, u[end - 1 - k] == c { k += 1 }
        let kind: Inline
        switch (c, k) {
        case (0x2A, 1), (0x5F, 1): kind = .italic       // * _
        case (0x2A, 2), (0x5F, 2): kind = .bold
        case (0x7E, 2): kind = .strike                  // ~
        case (0x3D, 2): kind = .highlight               // =
        case (0x60, 1): kind = .code                    // `
        default: return nil
        }
        let closeStart = end - k
        guard closeStart > 0 else { return nil }
        if kind != .code, isSpace(u[closeStart - 1]) { return nil }
        // The nearest opening run of exactly k markers before it, with text in between.
        var p = closeStart - k - 1
        while p >= 0 {
            if (p ..< p + k).allSatisfy({ u[$0] == c }), p + k < closeStart, (p == 0 || u[p - 1] != c), u[p + k] != c {
                let contentStart = p + k
                guard contentStart < closeStart else { return nil }
                if kind == .code {
                    return InlineMatch(kind: kind, open: p ..< contentStart, content: contentStart ..< closeStart, close: closeStart ..< end)
                }
                // Emphasis starts at a word's start (not inside a word, as in `snake_case` or `a*b*`) and its text does
                // not start with a space (`2 * 3 * 4`).
                guard !isSpace(u[contentStart]), p == 0 || !isWordChar(u[p - 1]), !inAddress(u, p) else { return nil }
                return InlineMatch(kind: kind, open: p ..< contentStart, content: contentStart ..< closeStart, close: closeStart ..< end)
            }
            // Code spans hold anything; emphasis stops at a code span's backtick.
            if kind != .code, u[p] == 0x60 { return nil }
            p -= 1
        }
        return nil
    }

    /// `[text](url)` ending at `end` (just after the `)`); not an image (`![...]`).
    private static func linkMatch(_ u: [UInt16], end: Int) -> InlineMatch? {
        let close = end - 1
        // The `(` of the destination: the nearest before, with no space or bracket in the url.
        var q = close - 1
        while q >= 0, u[q] != 0x28 {
            if isSpace(u[q]) || u[q] == 0x29 || u[q] == 0x5B || u[q] == 0x5D { return nil }
            q -= 1
        }
        guard q >= 1, u[q - 1] == 0x5D /* ] */, close - (q + 1) > 0 else { return nil }
        let bracket = q - 1
        var o = bracket - 1
        while o >= 0, u[o] != 0x5B {
            if u[o] == 0x5D { return nil }
            o -= 1
        }
        guard o >= 0, bracket - (o + 1) > 0 else { return nil }
        if o > 0, u[o - 1] == 0x21 /* ! */ { return nil }
        let url = String(decoding: u[(q + 1) ..< close], as: UTF16.self)
        return InlineMatch(kind: .link(url), open: o ..< o + 1, content: (o + 1) ..< bracket, close: bracket ..< end)
    }

    // MARK: Pairs

    /// What a typed character does to the characters around the caret.
    public enum PairAction: Equatable, Sendable {
        /// Insert the character and its closer, the caret between them.
        case pair(open: String, close: String)
        /// The closer is already after the caret (one this typing put there): step over it.
        case typeThrough
        /// Put the marker before and its closer after the selection, which stays on the same text.
        case wrap(open: String, close: String)
    }

    /// The closer of a pairing character.
    public static func closer(of c: String) -> String? {
        switch c {
        case "[": "]"
        case "(": ")"
        case "\"": "\""
        case "`": "`"
        default: nil
        }
    }

    /// Markers a selection is wrapped in when typed over it (the same character both sides, brackets closed).
    static let wrapping: Set<String> = ["*", "_", "~", "=", "`", "[", "(", "\""]

    /// The pair action for `typed` with `before` and `after` the characters around the caret (nil at a paragraph's
    /// edge) and `selection` whether text is selected. `autoCloserAfter`: the character after the caret is a closer
    /// this typing paired, which a typed closer steps over.
    public static func pairAction(typed: String, before: Character?, after: Character?, selection: Bool,
                                  autoCloserAfter: Bool) -> PairAction? {
        if selection {
            guard wrapping.contains(typed) else { return nil }
            return .wrap(open: typed, close: closer(of: typed) ?? typed)
        }
        if autoCloserAfter, let after, String(after) == typed, ["]", ")", "\"", "`"].contains(typed) { return .typeThrough }
        guard let close = closer(of: typed) else { return nil }
        // Only before a space, the paragraph's end or a closing mark: `[` in front of a word stays single.
        if let after, !(after.isWhitespace || ")]}.,;:!?".contains(after)) { return nil }
        if typed == "\"" || typed == "`" {
            // After a letter a quote or backtick closes something: no pair (`don"t`, `a`b`).
            if let before, before.isLetter || before.isNumber || String(before) == typed { return nil }
        }
        return .pair(open: typed, close: close)
    }

    /// Backspace just after `before` with `after` after the caret: true when it removes an empty pair, both characters.
    public static func deletesPair(before: Character?, after: Character?) -> Bool {
        guard let before, let after, let close = closer(of: String(before)) else { return false }
        return close == String(after)
    }
}

extension MarkdownTyping {
    /// A table cell's text and runs with `match` converted: the markers go, the text between them takes the
    /// formatting (`TextRun` fields; cells have no inline code). Nil for a kind cells do not hold.
    public static func convertingCell(_ text: String, runs: [TextRun], match: InlineMatch,
                                      highlight: RGBA) -> (text: String, runs: [TextRun])? {
        if case .code = match.kind { return nil }
        // The closing marker first, so the opening marker's range still holds.
        var out = TextFind.replacing(match.close, in: text, runs: runs, with: "")
        out = TextFind.replacing(match.open, in: out.text, runs: out.runs, with: "")
        let shift = match.open.count
        let content = (match.content.lowerBound - shift) ..< (match.content.upperBound - shift)
        let formatted = setting(content, in: out.runs, length: (out.text as NSString).length) { run in
            switch match.kind {
            case .bold: run.bold = true
            case .italic: run.italic = true
            case .strike: run.strike = true
            case .highlight: run.highlight = highlight
            case .link(let url): run.link = TextLink(kind: .url, url: url)
            case .code: break
            }
        }
        return (out.text, formatted)
    }

    /// `runs` with `change` applied to every unit in `range` (runs split at its edges; plain units get a run).
    static func setting(_ range: Range<Int>, in runs: [TextRun], length: Int, _ change: (inout TextRun) -> Void) -> [TextRun] {
        guard length > 0 else { return runs }
        // One run per unit (cells are short), changed in the range, then joined again where neighbours match.
        var units: [TextRun?] = Array(repeating: nil, count: length)
        for r in runs {
            for i in max(0, r.start) ..< min(length, r.start + r.length) { units[i] = r }
        }
        for i in max(0, range.lowerBound) ..< min(length, range.upperBound) {
            var r = units[i] ?? TextRun(start: i, length: 1)
            change(&r)
            units[i] = r
        }
        var out: [TextRun] = []
        for i in 0 ..< length {
            guard var r = units[i] else { continue }
            r.start = i
            r.length = 1
            if var last = out.last, last.start + last.length == i, same(last, r) {
                last.length += 1
                out[out.count - 1] = last
            } else {
                out.append(r)
            }
        }
        return out
    }

    private static func same(_ a: TextRun, _ b: TextRun) -> Bool {
        var x = a, y = b
        x.start = 0; x.length = 0; y.start = 0; y.length = 0
        return x == y
    }
}
