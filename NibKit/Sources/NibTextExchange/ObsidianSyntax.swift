import Foundation
import NibFormat

/// Obsidian's Markdown additions, read and written so a note survives Markdown -> document -> Markdown.
///
/// Mapped to the editor:
/// - YAML frontmatter at the very top: a code block with the language `frontmatter`, written back between `---` lines
///   byte for byte (left out of Word);
/// - `==highlight==`: highlight;
/// - `$inline$` and `$$block$$` math: the inline equation and the equation block.
///
/// Kept as literal text and written back unescaped, byte for byte: `[[wikilinks]]`, `![[embeds]]`, `#tags`, footnote
/// references and definitions (`[^1]`, `^[inline]`), `%%comments%%` (also over several lines), and callouts
/// (`> [!note]` and their `>` lines, as a quote whose text is the lines without their `>`).
///
/// Before Foundation's Markdown reader sees the text, each of these becomes one private-use character (a token), so the
/// reader cannot split, escape or emphasise inside them; the importer turns the tokens back (`MarkdownImport.Builder`).
public enum ObsidianSyntax {
    /// The code block language that marks a frontmatter block.
    public static let frontmatterLanguage = "frontmatter"

    /// The highlight `==text==` imports as: the editor's own (Format > Highlight, `UIColor.systemYellow` at 0.45).
    public static let highlight = RGBA(red: 1, green: 0.8, blue: 0, alpha: 0.45)

    struct Token {
        enum Kind: Equatable {
            /// Kept as is (wikilink, embed, tag, footnote, comment).
            case literal
            case highlightOpen, highlightClose
            /// The equation source between the dollars.
            case inlineMath(String)
            case blockMath(String)
            /// The callout's lines without their `>` marker.
            case callout(String)
        }

        var kind: Kind
        /// The exact source text the token stands for.
        var source: String
    }

    struct Protected {
        var text: String
        var frontmatter: String?
        var tokens: [Token]

        func token(_ scalar: Unicode.Scalar) -> Token? {
            let i = Int(scalar.value) - Int(ObsidianSyntax.tokenBase)
            return i >= 0 && i < tokens.count ? tokens[i] : nil
        }
    }

    static let tokenBase: UInt32 = 0xF0000
    /// How far a closing marker is looked for: characters on a line, lines for a block.
    static let reach = 2_000
    static let lineReach = 500
    static let maxTokens = 0xFFFD

    static func isToken(_ s: Unicode.Scalar) -> Bool { s.value >= tokenBase && s.value < tokenBase + UInt32(maxTokens) }

    // MARK: Import: protect

    static func protect(_ markdown: String) -> Protected {
        var out = Protected(text: markdown, frontmatter: nil, tokens: [])
        // A file that already holds these private-use characters is read as it is.
        guard !markdown.unicodeScalars.contains(where: isToken) else { return out }
        var lines = markdown.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        // Frontmatter: `---` on the first line, up to the next `---` or `...` line.
        if lines.first.map({ $0.trimmingCharacters(in: .init(charactersIn: "\r")) }) == "---",
           let end = lines.prefix(ObsidianSyntax.lineReach).dropFirst().firstIndex(where: { ["---", "..."].contains($0.trimmingCharacters(in: .init(charactersIn: "\r"))) }) {
            out.frontmatter = lines[1..<end].joined(separator: "\n")
            lines.removeSubrange(0...end)
        }
        var scanner = Scanner()
        out.text = scanner.lines(lines)
        out.tokens = scanner.tokens
        if scanner.overflow { out.text = lines.joined(separator: "\n"); out.tokens = [] }
        return out
    }

    struct Scanner {
        var tokens: [Token] = []
        var overflow = false

        mutating func token(_ kind: Token.Kind, _ source: String) -> String {
            guard tokens.count < ObsidianSyntax.maxTokens, let s = Unicode.Scalar(ObsidianSyntax.tokenBase + UInt32(tokens.count)) else {
                overflow = true
                return source
            }
            tokens.append(Token(kind: kind, source: source))
            return String(Character(s))
        }

        mutating func lines(_ lines: [String]) -> String {
            var out: [String] = []
            var fence: (char: Character, count: Int)?
            var i = 0
            while i < lines.count {
                let line = lines[i]
                let indent = line.prefix(while: { $0 == " " })
                let body = line.dropFirst(indent.count)
                if let f = fence {
                    let run = body.prefix(while: { $0 == f.char })
                    if run.count >= f.count, body.dropFirst(run.count).allSatisfy({ $0 == " " || $0 == "\t" || $0 == "\r" }) { fence = nil }
                    out.append(line)
                    i += 1
                    continue
                }
                if indent.count <= 3, let c = body.first, c == "`" || c == "~" {
                    let run = body.prefix(while: { $0 == c })
                    if run.count >= 3, !(c == "`" && body.dropFirst(run.count).contains("`")) {
                        fence = (c, run.count)
                        out.append(line)
                        i += 1
                        continue
                    }
                }
                // Block math: `$$` lines, or `$$...$$` alone on a line.
                let trimmed = body.trimmingCharacters(in: .whitespaces.union(.init(charactersIn: "\r")))
                if trimmed.hasPrefix("$$") {
                    if trimmed.count > 4, trimmed.hasSuffix("$$") {
                        let inner = String(trimmed.dropFirst(2).dropLast(2))
                        out.append(String(indent) + token(.blockMath(inner), line.dropFirst(indent.count).description))
                        i += 1
                        continue
                    }
                    if trimmed == "$$", let end = lines[(i + 1)..<min(lines.count, i + 1 + ObsidianSyntax.lineReach)].firstIndex(where: {
                        $0.trimmingCharacters(in: .whitespaces.union(.init(charactersIn: "\r"))).hasSuffix("$$")
                    }) {
                        var inner = Array(lines[(i + 1)..<end])
                        let last = lines[end].trimmingCharacters(in: .whitespaces.union(.init(charactersIn: "\r")))
                        if last != "$$" { inner.append(String(last.dropLast(2))) }
                        let source = lines[i...end].joined(separator: "\n")
                        out.append(String(indent) + token(.blockMath(inner.joined(separator: "\n")), String(source.dropFirst(indent.count))))
                        i = end + 1
                        continue
                    }
                }
                // A comment over several lines: `%%` with no closing `%%` on its line.
                if trimmed.hasPrefix("%%"), !trimmed.dropFirst(2).contains("%%"),
                   let end = lines[(i + 1)..<min(lines.count, i + 1 + ObsidianSyntax.lineReach)].firstIndex(where: { $0.contains("%%") }) {
                    let source = lines[i...end].joined(separator: "\n")
                    out.append(String(indent) + token(.literal, String(source.dropFirst(indent.count))))
                    i = end + 1
                    continue
                }
                // A callout: `> [!type]` and the `>` lines under it.
                if indent.count <= 3, body.hasPrefix(">"), Self.isCalloutHead(body) {
                    var end = i
                    while end + 1 < lines.count, lines[end + 1].drop(while: { $0 == " " }).hasPrefix(">") { end += 1 }
                    let content = lines[i...end].map { l -> String in
                        var rest = l.drop(while: { $0 == " " }).dropFirst()
                        if rest.first == " " { rest = rest.dropFirst() }
                        return String(rest)
                    }
                    out.append(String(indent) + "> " + token(.callout(content.joined(separator: "\n")),
                                                             lines[i...end].joined(separator: "\n")))
                    i = end + 1
                    continue
                }
                out.append(inline(line))
                i += 1
            }
            return out.joined(separator: "\n")
        }

        static func isCalloutHead(_ body: Substring) -> Bool {
            var rest = body.dropFirst()
            if rest.first == " " { rest = rest.dropFirst() }
            guard rest.hasPrefix("[!"), let close = rest.firstIndex(of: "]") else { return false }
            let type = rest[rest.index(rest.startIndex, offsetBy: 2)..<close]
            return !type.isEmpty && type.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        }

        /// One line: inline constructs to tokens, outside code spans and link destinations.
        mutating func inline(_ line: String) -> String {
            let c = Array(line)
            var out = ""
            var i = 0
            var highlightClose: Int?
            var highlightOpenToken: Int?
            // Where each closing marker next occurs, built once per line and marker (one pass from the end), so a
            // hostile line of openings without closings stays linear. Closings further than `ObsidianSyntax.reach`
            // do not count.
            var tables: [String: [Int32]] = [:]
            func table(_ needle: String, key: String? = nil, valid: (Int) -> Bool = { _ in true }) -> [Int32] {
                if let t = tables[key ?? needle] { return t }
                let n = Array(needle)
                var t = [Int32](repeating: -1, count: c.count + 1)
                var last: Int32 = -1
                var j = c.count - n.count
                while j >= 0 {
                    var k = 0
                    while k < n.count && c[j + k] == n[k] { k += 1 }
                    if k == n.count && valid(j) { last = Int32(j) }
                    t[j] = last
                    j -= 1
                }
                tables[key ?? needle] = t
                return t
            }
            func find(_ needle: String, from: Int) -> Int? {
                guard from >= 0, from < c.count else { return nil }
                let k = Int(table(needle)[from])
                return k >= 0 && k <= from + ObsidianSyntax.reach ? k : nil
            }
            /// A `==` that can close a highlight: after a non-space, not followed by another `=`.
            func highlightCloser(from: Int) -> Int? {
                guard from >= 1, from < c.count else { return nil }
                let t = table("==", key: "==close") { k in
                    k >= 1 && k + 1 < c.count && c[k + 1] == "=" && !c[k - 1].isWhitespace && (k + 2 >= c.count || c[k + 2] != "=")
                }
                let k = Int(t[from])
                return k >= 0 && k <= from + ObsidianSyntax.reach ? k : nil
            }
            func text(_ a: Int, _ b: Int) -> String { String(c[a..<b]) }
            while i < c.count {
                let ch = c[i]
                if let close = highlightClose, i == close {
                    out += token(.highlightClose, "==")
                    highlightClose = nil
                    i += 2
                    continue
                }
                switch ch {
                case "\\":
                    // An escape: the next character is plain text.
                    out.append(ch)
                    if i + 1 < c.count { out.append(c[i + 1]) }
                    i += 2
                    continue
                case "`":
                    // A code span stays as it is (Foundation reads it).
                    var run = 0
                    while i + run < c.count, c[i + run] == "`" { run += 1 }
                    let fence = String(repeating: "`", count: run)
                    var j = i + run
                    var end: Int?
                    while let k = find(fence, from: j), k <= i + ObsidianSyntax.reach {
                        let after = k + run
                        if (after >= c.count || c[after] != "`") && (k == 0 || c[k - 1] != "`") { end = k; break }
                        j = k + 1
                    }
                    if let end {
                        out += text(i, end + run)
                        i = end + run
                    } else {
                        out += fence
                        i += run
                    }
                    continue
                case "]" where i + 1 < c.count && c[i + 1] == "(":
                    // A link destination stays as it is.
                    if let close = find(")", from: i + 2) {
                        out += text(i, close + 1)
                        i = close + 1
                        continue
                    }
                case "%" where i + 1 < c.count && c[i + 1] == "%":
                    if let close = find("%%", from: i + 2) {
                        out += token(.literal, text(i, close + 2))
                        i = close + 2
                        continue
                    }
                case "!" where i + 2 < c.count && c[i + 1] == "[" && c[i + 2] == "[":
                    if let close = find("]]", from: i + 3), close > i + 3 {
                        out += token(.literal, text(i, close + 2))
                        i = close + 2
                        continue
                    }
                case "[" where i + 1 < c.count && c[i + 1] == "[":
                    if let close = find("]]", from: i + 2), close > i + 2 {
                        out += token(.literal, text(i, close + 2))
                        i = close + 2
                        continue
                    }
                case "[" where i + 1 < c.count && c[i + 1] == "^":
                    if let close = find("]", from: i + 2), close > i + 2,
                       !c[(i + 2)..<close].contains(where: { $0 == "[" || $0.isWhitespace }) {
                        out += token(.literal, text(i, close + 1))
                        i = close + 1
                        continue
                    }
                case "^" where i + 1 < c.count && c[i + 1] == "[":
                    if let close = find("]", from: i + 2), close > i + 2 {
                        out += token(.literal, text(i, close + 1))
                        i = close + 1
                        continue
                    }
                case "#":
                    let before: Character? = i > 0 ? c[i - 1] : nil
                    if before == nil || before!.isWhitespace {
                        var j = i + 1
                        while j < c.count, ObsidianSyntax.isTagCharacter(c[j]) { j += 1 }
                        if j > i + 1, c[(i + 1)..<j].contains(where: { !$0.isNumber }) {
                            out += token(.literal, text(i, j))
                            i = j
                            continue
                        }
                    }
                case "=" where highlightClose == nil && i + 2 < c.count && c[i + 1] == "=" && c[i + 2] != "=" && !c[i + 2].isWhitespace
                    && (i == 0 || c[i - 1] != "="):
                    highlightClose = highlightCloser(from: i + 3)
                    if highlightClose != nil {
                        highlightOpenToken = tokens.count
                        out += token(.highlightOpen, "==")
                        i += 2
                        continue
                    }
                case "$" where i + 1 < c.count && c[i + 1] != "$" && !c[i + 1].isWhitespace && (i == 0 || c[i - 1] != "$"):
                    // Inline math: no space inside the dollars, and the closing one not followed by a digit.
                    var j = i + 1
                    var close: Int?
                    while j < c.count {
                        if c[j] == "\\" { j += 2; continue }
                        // Math does not run into a code span.
                        if c[j] == "`" { break }
                        if c[j] == "$" {
                            if !c[j - 1].isWhitespace, j + 1 >= c.count || (!c[j + 1].isNumber && c[j + 1] != "$") { close = j }
                            break
                        }
                        j += 1
                    }
                    if let close, close > i + 1 {
                        out += token(.inlineMath(text(i + 1, close)), text(i, close + 1))
                        i = close + 1
                        continue
                    }
                default:
                    break
                }
                out.append(ch)
                i += 1
            }
            // A closing `==` that a code span or another token swallowed: the opening one is plain text.
            if highlightClose != nil, let open = highlightOpenToken, open < tokens.count { tokens[open].kind = .literal }
            return out
        }
    }

    static func isTagCharacter(_ c: Character) -> Bool {
        c.isLetter || c.isNumber || c == "_" || c == "-" || c == "/"
    }

    // MARK: Export: what is written as it is

    /// Ranges of `text` that are Obsidian syntax kept literally (wikilinks, embeds, tags, footnotes, comments): the
    /// exporter writes them unescaped. Code spans are the caller's (they are styled, not plain text).
    public static func literalRanges(in text: String) -> [Range<String.Index>] {
        var scanner = Scanner()
        // The same reader as the import, run over the text: every literal token's source is a range here.
        let marked = scanner.inline(text.replacingOccurrences(of: "\n", with: "\u{F8FF}"))
        guard !scanner.tokens.isEmpty else { return [] }
        var ranges: [Range<String.Index>] = []
        var index = text.startIndex
        for ch in marked {
            if let s = ch.unicodeScalars.first, ch.unicodeScalars.count == 1, isToken(s) {
                let t = scanner.tokens[Int(s.value - tokenBase)]
                let source = t.source.replacingOccurrences(of: "\u{F8FF}", with: "\n")
                let end = text.index(index, offsetBy: source.count)
                if t.kind == .literal { ranges.append(index..<end) }
                index = end
            } else {
                index = text.index(after: index)
            }
        }
        return ranges
    }

    /// Whether a `$` in `line` would be read as math (so the exporter escapes the line's dollars).
    static func readsMath(_ line: String) -> Bool {
        guard line.contains("$") else { return false }
        if line.contains("$$") { return true }
        var scanner = Scanner()
        _ = scanner.inline(line)
        return scanner.tokens.contains { if case .inlineMath = $0.kind { true } else { false } }
    }

    /// A quote block that holds a callout (its text starts with `[!type]`).
    public static func isCallout(_ block: TextBlock) -> Bool {
        block.type == .quote && Scanner.isCalloutHead(Substring("> " + block.text))
    }

    public static func isFrontmatter(_ block: TextBlock) -> Bool {
        block.type == .code && block.language == frontmatterLanguage
    }
}
