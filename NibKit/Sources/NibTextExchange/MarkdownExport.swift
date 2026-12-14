import Foundation
import NibFormat

/// A text document as Markdown (CommonMark with the GitHub extensions: tables, strikethrough, task lists, math).
///
/// Kept: title and headings, paragraphs with line breaks, bold, italic, strikethrough, inline code, web links, bullet,
/// numbered and check lists with nesting, quotes, code blocks with their language, dividers, tables (plain cells),
/// image references, equations (`$x$` inline and a `$$` block, as Obsidian and GitHub read them; `` $`x`$ `` and a
/// `math` fence where the source would not survive dollars), highlight as Obsidian's `==text==`, and the Obsidian
/// syntax the importer keeps (ObsidianSyntax.swift: frontmatter, wikilinks, embeds, tags, footnotes, comments, callouts)
/// written back unescaped.
/// Approximated: underline (`<u>` HTML, which GitHub and most viewers draw), toggles (bullets; collapsed state lost),
/// columns (their blocks one after another), unknown block types (their text as a paragraph), highlight colours (one
/// `==` highlight).
/// Dropped without failing: fonts, sizes, colours, alignment, line and paragraph spacing, first-line and
/// hanging indents, paragraph indents outside lists, links to pages, notebooks and recordings (the text stays), the
/// table of contents block, images without a reference.
public enum MarkdownExport {
    /// `imageReference` gives the path or URL an image block points to (nil: the image is left out). The default is
    /// the block's asset path inside the package (`assets/<sha256>.<ext>`).
    public static func markdown(from document: TextDocument,
                                imageReference: (TextBlock) -> String? = { $0.asset }) -> String {
        withoutActuallyEscaping(imageReference) { reference in
            var writer = Writer(imageReference: reference)
            // Markdown has no comments or tracked changes: the text without pending suggestions.
            writer.write(document.withoutSuggestions.blocks)
            return writer.finish()
        }
    }

    struct Writer {
        let imageReference: (TextBlock) -> String?
        var chunks: [(text: String, tight: Bool)] = []
        /// Content column of the last list item at each nesting level (the next level's items start there).
        var listColumns: [Int] = []
        /// Running numbers of numbered items, per level.
        var counters: [Int] = []

        init(imageReference: @escaping (TextBlock) -> String?) { self.imageReference = imageReference }

        mutating func write(_ blocks: [TextBlock]) {
            // Frontmatter (a `frontmatter` code block at the top, under the title): first, between `---` lines.
            var blocks = blocks
            if let i = blocks.prefix(2).firstIndex(where: ObsidianSyntax.isFrontmatter) {
                let fm = blocks.remove(at: i)
                add("---\n" + (fm.text.isEmpty ? "" : fm.text + "\n") + "---")
            }
            for block in blocks { write(block) }
        }

        mutating func finish() -> String {
            var out = ""
            for (i, chunk) in chunks.enumerated() {
                if i > 0 { out += chunk.tight ? "\n" : "\n\n" }
                out += chunk.text
            }
            return out.isEmpty ? "" : out + "\n"
        }

        var lastWasListItem = false

        mutating func add(_ text: String, tight: Bool = false) {
            chunks.append((text, tight))
            lastWasListItem = false
        }

        mutating func endList() {
            listColumns.removeAll()
            counters.removeAll()
        }

        mutating func write(_ block: TextBlock) {
            switch block.type {
            case .bullet, .number, .check, .toggle:
                writeListItem(block)
                return
            case .paragraph where block.indent > 0 && block.indent <= listColumns.count:
                // A paragraph nested in a list item: continue the item.
                let pad = String(repeating: " ", count: listColumns[block.indent - 1])
                let body = MarkdownInline.render(block, lineBreak: "\\\n" + pad)
                if !body.isEmpty { add(pad + body) }
                return
            default:
                break
            }
            endList()
            switch block.type {
            case .title, .heading1, .heading2, .heading3:
                let level = block.type.headingLevel ?? 1
                let body = MarkdownInline.render(block, context: .heading, lineBreak: " ")
                if !body.isEmpty { add(String(repeating: "#", count: level) + " " + body) }
            case .quote where ObsidianSyntax.isCallout(block):
                // A callout's lines as they were read (ObsidianSyntax).
                add(block.text.split(separator: "\n", omittingEmptySubsequences: false)
                    .map { $0.isEmpty ? ">" : "> " + $0 }.joined(separator: "\n"))
            case .quote:
                let body = MarkdownInline.render(block, lineBreak: "\\\n> ")
                if !body.isEmpty { add("> " + body) }
            case .code:
                add(fenced(block.text, info: block.language ?? ""))
            case .equation:
                // Obsidian's and GitHub's `$$` block; a `math` fence when the source itself holds `$$`.
                add(block.text.contains("$$") ? fenced(block.text, info: "math") : "$$\n" + block.text + "\n$$")
            case .divider:
                add("---")
            case .table:
                if let table = Self.table(block) { add(table) }
            case .image:
                guard let ref = imageReference(block) else { return }
                add("![" + MarkdownInline.escape(block.alt ?? "", context: .imageAlt) + "](" + Self.destination(ref) + ")")
            case .toc:
                return
            case .columns:
                for column in block.columns ?? [] { write(column) }
            default:
                let body = MarkdownInline.render(block, lineBreak: "\\\n")
                if !body.isEmpty { add(body) }
            }
        }

        mutating func writeListItem(_ block: TextBlock) {
            let level = min(block.indent, listColumns.count)
            listColumns = Array(listColumns.prefix(level))
            counters = Array(counters.prefix(level + 1))
            while counters.count <= level { counters.append(0) }
            let pad = level == 0 ? 0 : listColumns[level - 1]
            let marker: String
            switch block.type {
            case .number:
                counters[level] += 1
                marker = "\(counters[level]). "
            case .check:
                counters[level] = 0
                marker = block.checked == true ? "- [x] " : "- [ ] "
            default:
                counters[level] = 0
                marker = "- "
            }
            // Children start under the text, after the marker (the task box is part of the text in CommonMark).
            let column = pad + (block.type == .check ? 2 : marker.count)
            listColumns.append(column)
            let body = MarkdownInline.render(block, lineBreak: "\\\n" + String(repeating: " ", count: column))
            let line = String(repeating: " ", count: pad) + marker + body
            let tight = lastWasListItem
            add(body.isEmpty && block.type != .check ? String(line.dropLast()) : line, tight: tight)
            lastWasListItem = true
        }

        func fenced(_ text: String, info: String) -> String {
            var longest = 0, current = 0
            for c in text { if c == "`" { current += 1; longest = max(longest, current) } else { current = 0 } }
            let fence = String(repeating: "`", count: max(3, longest + 1))
            let cleanInfo = info.replacingOccurrences(of: "`", with: "").replacingOccurrences(of: "\n", with: " ")
            return fence + cleanInfo + "\n" + (text.isEmpty ? "" : text + "\n") + fence
        }

        /// A GitHub table: each cell with its inline formatting, and a column's alignment in the delimiter row when every
        /// cell of the column shares one. Column widths, font, size, colour and highlight have no Markdown form.
        static func table(_ block: TextBlock) -> String? {
            let rows = block.rows ?? []
            let width = rows.map(\.count).max() ?? 0
            guard width > 0 else { return nil }
            func line(_ r: Int) -> String {
                "| " + (0..<width).map { c in
                    let text = c < rows[r].count ? rows[r][c] : ""
                    let segments = InlineSegments.segments(text: text, runs: block.cellFormat(row: r, column: c).runs)
                    return MarkdownInline.render(segments, context: .tableCell, lineBreak: "<br>")
                }.joined(separator: " | ") + " |"
            }
            let delimiters = (0..<width).map { c -> String in
                let aligns = Set(rows.indices.map { block.cellFormat(row: $0, column: c).align ?? .left })
                guard aligns.count == 1, let a = aligns.first else { return " --- |" }
                return switch a {
                case .center: " :---: |"
                case .right: " ---: |"
                default: " --- |"
                }
            }
            var out = [line(0), "|" + delimiters.joined()]
            out += rows.indices.dropFirst().map(line)
            return out.joined(separator: "\n")
        }

        /// A link or image destination: angle brackets when it holds spaces or brackets.
        static func destination(_ url: String) -> String {
            // A pipe would end a table cell; percent-encoded it is the same address anywhere.
            let url = url.replacingOccurrences(of: "|", with: "%7C")
            if url.contains(where: { $0 == " " || $0 == "(" || $0 == ")" || $0 == "<" || $0 == ">" }) {
                return "<" + url.replacingOccurrences(of: "<", with: "%3C").replacingOccurrences(of: ">", with: "%3E") + ">"
            }
            return url
        }
    }
}

/// Inline Markdown for one block: escapes, emphasis, code spans, links, equations.
enum MarkdownInline {
    enum Context { case body, heading, tableCell, imageAlt }

    static func render(_ block: TextBlock, context: Context = .body, lineBreak: String) -> String {
        render(InlineSegments.segments(text: block.text, runs: block.runs), context: context, lineBreak: lineBreak)
    }

    enum Mark: Hashable {
        case link(String), bold(html: Bool), italic(html: Bool), strike(html: Bool), underline, highlight

        var open: String {
            switch self {
            case .link: "["
            case .bold(let html): html ? "<strong>" : "**"
            case .italic(let html): html ? "<em>" : "*"
            case .strike(let html): html ? "<del>" : "~~"
            case .underline: "<u>"
            case .highlight: "=="
            }
        }

        var close: String {
            switch self {
            case .link(let url): "](" + MarkdownExport.Writer.destination(url) + ")"
            case .bold(let html): html ? "</strong>" : "**"
            case .italic(let html): html ? "</em>" : "*"
            case .strike(let html): html ? "</del>" : "~~"
            case .underline: "</u>"
            case .highlight: "=="
            }
        }
    }

    static func render(_ input: [InlineSegment], context: Context, lineBreak: String) -> String {
        let segments = trimEmphasis(input.map { InlineSegment($0.text, $0.style.markdownOnly) })
        let units = Array(segments.map(\.text).joined().unicodeScalars)
        // Which emphasis spans need HTML tags because `**` would not open or close there (CommonMark flanking).
        var htmlSpans: [String: Set<Int>] = [:]
        do {
            var offset = 0
            var starts: [String: Int] = [:]
            var previous = InlineStyle.plain
            for (index, seg) in (segments + [InlineSegment("", .plain)]).enumerated() {
                for (key, was, now) in [("b", previous.bold, seg.style.bold), ("i", previous.italic, seg.style.italic),
                                        ("s", previous.strike, seg.style.strike)] {
                    if now && !was { starts[key] = offset }
                    if was && !now, let s = starts[key] {
                        if !flanks(units, open: s, close: offset) { htmlSpans[key, default: []].insert(s) }
                    }
                }
                if index < segments.count {
                    offset += seg.text.unicodeScalars.count
                    previous = seg.style
                }
            }
        }

        var out = ""
        var stack: [Mark] = []
        var atLineStart = context != .tableCell
        var offset = 0
        var spanStart: [String: Int] = [:]
        var previous = InlineStyle.plain
        for (segIndex, seg) in segments.enumerated() {
            let s = seg.style
            if s.bold && !previous.bold { spanStart["b"] = offset }
            if s.italic && !previous.italic { spanStart["i"] = offset }
            if s.strike && !previous.strike { spanStart["s"] = offset }
            func html(_ key: String) -> Bool { htmlSpans[key]?.contains(spanStart[key] ?? -1) ?? false }
            var wanted: [Mark] = []
            if let link = s.link, context != .imageAlt { wanted.append(.link(link)) }
            if s.bold { wanted.append(.bold(html: html("b"))) }
            if s.italic { wanted.append(.italic(html: html("i"))) }
            if s.strike { wanted.append(.strike(html: html("s"))) }
            if s.underline { wanted.append(.underline) }
            if s.highlight != nil { wanted.append(.highlight) }
            if context == .imageAlt { wanted.removeAll() }
            let keep = stack.firstIndex(where: { !wanted.contains($0) }) ?? stack.count
            for mark in stack[keep...].reversed() { out += mark.close }
            stack.removeSubrange(keep...)
            for mark in wanted where !stack.contains(mark) {
                out += mark.open
                stack.append(mark)
            }
            if (s.code || s.equation) && context != .imageAlt {
                let source = seg.text.replacingOccurrences(of: "\n", with: " ")
                let next = segIndex + 1 < segments.count ? segments[segIndex + 1].text.first : nil
                // Obsidian's `$x$` where it reads back the same; otherwise GitHub's `$`x`$`.
                var span = s.equation && dollarMath(source, next: next) ? source : codeSpan(source)
                // A table row is split at every unescaped pipe before code spans are read (GFM): `\|` keeps it.
                if context == .tableCell { span = span.replacingOccurrences(of: "|", with: "\\|") }
                out += s.equation ? "$" + span + "$" : span
                atLineStart = false
            } else {
                func plain(_ text: Substring) {
                    var first = true
                    // A line break inside the paragraph is a newline or a line separator (Shift-Return in the
                    // editor); both are a hard break.
                    for line in text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\u{2028}" }) {
                        if !first {
                            out += context == .tableCell ? "<br>" : lineBreak
                            atLineStart = context != .tableCell
                        }
                        first = false
                        if !line.isEmpty {
                            out += escape(String(line), context: context, atLineStart: atLineStart)
                            atLineStart = false
                        }
                    }
                }
                // Wikilinks, embeds, tags, footnotes and comments as they are (ObsidianSyntax).
                var cursor = seg.text.startIndex
                for r in context == .imageAlt ? [] : ObsidianSyntax.literalRanges(in: seg.text) {
                    plain(seg.text[cursor..<r.lowerBound])
                    var raw = String(seg.text[r])
                    if context == .tableCell {
                        raw = Self.escapeBarePipes(raw).replacingOccurrences(of: "\n", with: "<br>")
                    }
                    out += raw
                    atLineStart = false
                    cursor = r.upperBound
                }
                plain(seg.text[cursor...])
            }
            offset += seg.text.unicodeScalars.count
            previous = s
        }
        for mark in stack.reversed() { out += mark.close }
        return out
    }

    /// Bold, italic and strikethrough end at the first and last non-space character, so `**` sits next to text.
    static func trimEmphasis(_ segments: [InlineSegment]) -> [InlineSegment] {
        // Work per scalar, then regroup.
        var scalars: [(Unicode.Scalar, InlineStyle)] = []
        for seg in segments { for u in seg.text.unicodeScalars { scalars.append((u, seg.style)) } }
        guard !scalars.isEmpty else { return [] }
        func trim(_ get: (InlineStyle) -> Bool, _ clear: (inout InlineStyle) -> Void) {
            var i = 0
            while i < scalars.count {
                guard get(scalars[i].1) else { i += 1; continue }
                var j = i
                while j < scalars.count && get(scalars[j].1) { j += 1 }
                var lo = i, hi = j
                while lo < hi && scalars[lo].0.properties.isWhitespace { clear(&scalars[lo].1); lo += 1 }
                while hi > lo && scalars[hi - 1].0.properties.isWhitespace { clear(&scalars[hi - 1].1); hi -= 1 }
                i = j
            }
        }
        trim({ $0.bold }, { $0.bold = false })
        trim({ $0.italic }, { $0.italic = false })
        trim({ $0.strike }, { $0.strike = false })
        trim({ $0.highlight != nil }, { $0.highlight = nil })
        var out: [InlineSegment] = []
        for (u, style) in scalars {
            if let last = out.last, last.style == style {
                out[out.count - 1].text.unicodeScalars.append(u)
            } else {
                var s = ""
                s.unicodeScalars.append(u)
                out.append(InlineSegment(s, style))
            }
        }
        return out
    }

    /// Whether `**` at `open` and at `close` would be read as emphasis (left- and right-flanking delimiter runs).
    static func flanks(_ text: [Unicode.Scalar], open: Int, close: Int) -> Bool {
        func punct(_ u: Unicode.Scalar) -> Bool {
            u.properties.generalCategory.isPunctuationOrSymbol
        }
        guard open < close else { return true }
        let first = text[open], last = text[close - 1]
        if open > 0 {
            let before = text[open - 1]
            if punct(first) && !before.properties.isWhitespace && !punct(before) { return false }
        }
        if close < text.count {
            let after = text[close]
            if punct(last) && !after.properties.isWhitespace && !punct(after) { return false }
        }
        return true
    }

    /// Whether `$source$` reads back as this equation (Obsidian's rule: no space just inside the dollars, no dollar
    /// inside, the closing one not followed by a digit).
    static func dollarMath(_ source: String, next: Character?) -> Bool {
        guard let first = source.first, let last = source.last, !first.isWhitespace, !last.isWhitespace,
              last != "\\", !source.contains("$"), !source.contains("`") else { return false }
        return !(next?.isNumber ?? false) && next != "$"
    }

    /// `|` not already escaped, as `\|` (a table cell).
    static func escapeBarePipes(_ text: String) -> String {
        var out = ""
        var previous: Character?
        for c in text {
            if c == "|" && previous != "\\" { out += "\\|" } else { out.append(c) }
            previous = c
        }
        return out
    }

    /// A code span holding `text` verbatim.
    static func codeSpan(_ text: String) -> String {
        var longest = 0, current = 0
        var runs = Set<Int>()
        for c in text {
            if c == "`" { current += 1; longest = max(longest, current) } else { if current > 0 { runs.insert(current) }; current = 0 }
        }
        if current > 0 { runs.insert(current) }
        var n = 1
        while runs.contains(n) { n += 1 }
        let fence = String(repeating: "`", count: n)
        let pad = text.hasPrefix("`") || text.hasSuffix("`") || (text.hasPrefix(" ") && text.hasSuffix(" ") && text.contains(where: { $0 != " " }))
        return fence + (pad ? " " : "") + text + (pad ? " " : "") + fence
    }

    static func escape(_ text: String, context: Context, atLineStart: Bool = false) -> String {
        // A dollar is escaped only where the written line would read as math (`$5 and $10` stays as it is).
        let plain = escape(text, context: context, atLineStart: atLineStart, dollars: false)
        return ObsidianSyntax.readsMath(plain) ? escape(text, context: context, atLineStart: atLineStart, dollars: true) : plain
    }

    static func escape(_ text: String, context: Context, atLineStart: Bool, dollars: Bool) -> String {
        let chars = Array(text)
        var out = ""
        for (i, c) in chars.enumerated() {
            let prev: Character? = i > 0 ? chars[i - 1] : nil
            let next: Character? = i + 1 < chars.count ? chars[i + 1] : nil
            switch c {
            case "\\", "`", "*", "[", "]", "<", "~":
                out += "\\" + String(c)
            case "$":
                out += dollars ? "\\$" : "$"
            case "_":
                let inWord = (prev?.isLetter == true || prev?.isNumber == true) && (next?.isLetter == true || next?.isNumber == true)
                out += inWord ? "_" : "\\_"
            case "|" where context == .tableCell:
                out += "\\|"
            case "#" where context == .heading:
                // Only where it would close the heading: after a space, with nothing but `#` and spaces after it.
                let closes = (prev == nil || prev!.isWhitespace) && chars[(i + 1)...].allSatisfy { $0 == "#" || $0.isWhitespace }
                out += closes ? "\\#" : "#"
            case "&":
                // Only where it would start a character reference.
                let rest = chars[(i + 1)...].prefix(33)
                if let semi = rest.firstIndex(of: ";"), semi > i + 1,
                   rest[..<semi].allSatisfy({ $0 == "#" || $0.isLetter || $0.isNumber }) {
                    out += "\\&"
                } else {
                    out += "&"
                }
            default:
                out.append(c)
            }
        }
        guard atLineStart, let first = out.first else { return out }
        if "#>-+=".contains(first) { return "\\" + out }
        // `1.` or `1)` at the start of a line would start a numbered list.
        let digits = out.prefix(while: { $0.isASCII && $0.isNumber })
        if !digits.isEmpty, digits.count <= 9 {
            let after = out.index(out.startIndex, offsetBy: digits.count)
            if after < out.endIndex, out[after] == "." || out[after] == ")" {
                return String(digits) + "\\" + out[after...]
            }
        }
        // Four spaces or a tab would start a code block; Markdown drops leading spaces anyway.
        return out
    }
}

extension Unicode.GeneralCategory {
    var isPunctuationOrSymbol: Bool {
        switch self {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation,
             .finalPunctuation, .otherPunctuation, .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol:
            true
        default:
            false
        }
    }
}
