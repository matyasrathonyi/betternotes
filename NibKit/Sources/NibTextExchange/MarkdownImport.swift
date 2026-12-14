import Foundation
import NibFormat

/// A text document from Markdown (CommonMark and the GitHub extensions), parsed with Foundation's Markdown reader.
///
/// The first block becomes the title when it is a level 1 heading; otherwise the title is `fallbackTitle` (the file
/// name). Later `#` headings are heading 1, `##` heading 2, `###` to `######` heading 3. Lists keep their nesting,
/// `- [ ]` and `- [x]` items become check items, further paragraphs of a list item become indented paragraphs. Raw
/// HTML tags are dropped, except `<u>`/`<ins>` (underline), `<b>`/`<strong>`, `<i>`/`<em>`, `<s>`/`<del>` and `<br>`.
/// Images become image blocks when `resolveImage` finds the file; otherwise a paragraph with the alt text linked to
/// the image's address. Obsidian's additions (ObsidianSyntax.swift): frontmatter becomes a `frontmatter` code block
/// under the title, `==text==` highlight, `$x$` and `$$` equations; wikilinks, embeds, tags, footnotes, comments and
/// callouts stay literal text.
public enum MarkdownImport {
    public struct ResolvedImage: Sendable {
        public var asset: String
        public var pixelSize: Size?
        public init(asset: String, pixelSize: Size?) {
            self.asset = asset
            self.pixelSize = pixelSize
        }
    }

    public static func document(from markdown: String, fallbackTitle: String = "",
                                resolveImage: (String) -> ResolvedImage? = { _ in nil }) -> TextDocument {
        let options = AttributedString.MarkdownParsingOptions(allowsExtendedAttributes: true, interpretedSyntax: .full,
                                                              failurePolicy: .returnPartiallyParsedIfPossible)
        // Obsidian's additions become tokens the reader leaves alone (ObsidianSyntax.swift).
        let protected = ObsidianSyntax.protect(markdown)
        let parsed = (try? AttributedString(markdown: protected.text, options: options))
            ?? AttributedString(protected.text)
        var blocks: [TextBlock] = withoutActuallyEscaping(resolveImage) { resolve in
            var builder = Builder(resolveImage: resolve, protected: protected)
            builder.read(parsed)
            return builder.blocks
        }
        if let first = blocks.first, first.type == .heading1 {
            blocks[0].type = .title
        } else {
            blocks.insert(TextBlock(type: .title, text: fallbackTitle), at: 0)
        }
        // Frontmatter: a code block under the title, written back at the top (MarkdownExport).
        if let frontmatter = protected.frontmatter {
            blocks.insert(TextBlock(type: .code, text: frontmatter, language: ObsidianSyntax.frontmatterLanguage), at: 1)
        }
        if blocks.count == 1 { blocks.append(TextBlock(type: .paragraph)) }
        return TextDocument(blocks: blocks)
    }

    /// One parsed run, reduced to what the builder needs.
    struct Piece {
        var text: String
        var intent: PresentationIntent?
        var inline: InlinePresentationIntent
        var link: String?
        var image: String?
    }

    struct Builder {
        let resolveImage: (String) -> ResolvedImage?
        var protected = ObsidianSyntax.Protected(text: "", frontmatter: nil, tokens: [])
        var blocks: [TextBlock] = []
        var seenListItems = Set<Int>()
        /// Inside `==...==` (ObsidianSyntax): reset at each block and table cell.
        var highlightOn = false

        init(resolveImage: @escaping (String) -> ResolvedImage?,
             protected: ObsidianSyntax.Protected = .init(text: "", frontmatter: nil, tokens: [])) {
            self.resolveImage = resolveImage
            self.protected = protected
        }

        /// `text` with every token back to its source (code, alt text).
        func restored(_ text: String) -> String {
            guard !protected.tokens.isEmpty, text.unicodeScalars.contains(where: ObsidianSyntax.isToken) else { return text }
            var out = ""
            for u in text.unicodeScalars {
                if ObsidianSyntax.isToken(u), let t = protected.token(u) { out += t.source } else { out.unicodeScalars.append(u) }
            }
            return out
        }

        /// The segments `text` makes in `style`: literal tokens back to their text, inline math as equations, and
        /// `==` turning highlight on and off.
        mutating func expand(_ text: String, _ style: InlineStyle) -> [InlineSegment] {
            func styled() -> InlineStyle {
                var s = style
                if highlightOn && !style.code { s.highlight = ObsidianSyntax.highlight }
                return s
            }
            guard !protected.tokens.isEmpty, text.unicodeScalars.contains(where: ObsidianSyntax.isToken) else {
                return [InlineSegment(text, styled())]
            }
            var out: [InlineSegment] = []
            var buffer = ""
            func flush() {
                if !buffer.isEmpty { out.append(InlineSegment(buffer, styled())) }
                buffer = ""
            }
            for u in text.unicodeScalars {
                guard ObsidianSyntax.isToken(u), let t = protected.token(u) else { buffer.unicodeScalars.append(u); continue }
                if style.code { buffer += t.source; continue }
                switch t.kind {
                case .literal, .blockMath: buffer += t.source
                case .callout(let lines): buffer += lines
                case .highlightOpen: flush(); highlightOn = true
                case .highlightClose: flush(); highlightOn = false
                case .inlineMath(let source):
                    flush()
                    var s = styled()
                    s.equation = true
                    out.append(InlineSegment(source, s))
                }
            }
            flush()
            return out
        }

        /// The equation source when the pieces are one `$$` block and nothing else.
        func blockMath(_ pieces: [Piece]) -> String? {
            let text = pieces.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.unicodeScalars.count == 1, let u = text.unicodeScalars.first, ObsidianSyntax.isToken(u),
                  case .blockMath(let source)? = protected.token(u)?.kind else { return nil }
            return source
        }

        mutating func read(_ s: AttributedString) {
            // Group runs by their innermost block (a paragraph, heading, code block, break or table).
            var group: [Piece] = []
            var groupKey: Int?
            var tablePieces: [Piece] = []
            var tableKey: Int?
            func leafKey(_ intent: PresentationIntent?) -> Int? { intent?.components.first?.identity }
            for run in s.runs {
                let piece = Piece(text: String(s[run.range].characters), intent: run.presentationIntent,
                                  inline: run.inlinePresentationIntent ?? [], link: run.link.map(Self.urlString),
                                  image: run.imageURL.map(Self.urlString))
                if let table = piece.intent?.components.first(where: { if case .table = $0.kind { true } else { false } }) {
                    if tableKey != table.identity {
                        flushGroup(&group); groupKey = nil
                        flushTable(&tablePieces)
                        tableKey = table.identity
                    }
                    tablePieces.append(piece)
                    continue
                }
                if tableKey != nil { flushTable(&tablePieces); tableKey = nil }
                let key = leafKey(piece.intent) ?? -1
                if key != groupKey {
                    flushGroup(&group)
                    groupKey = key
                }
                group.append(piece)
            }
            flushGroup(&group)
            flushTable(&tablePieces)
        }

        static func urlString(_ url: URL) -> String { url.absoluteString }

        mutating func flushTable(_ pieces: inout [Piece]) {
            defer { pieces.removeAll() }
            guard !pieces.isEmpty else { return }
            var rows: [[[InlineSegment]]] = []
            var rowKeys: [Int] = []
            var html: [Int: InlineStyle] = [:]
            var columnAligns: [TextAlign?] = []
            var cellKey: [Int] = []
            for p in pieces {
                guard let comps = p.intent?.components,
                      let row = comps.first(where: { if case .tableRow = $0.kind { true } else if case .tableHeaderRow = $0.kind { true } else { false } }),
                      let cell = comps.first(where: { if case .tableCell = $0.kind { true } else { false } }),
                      case .tableCell(let column) = cell.kind else { continue }
                if columnAligns.isEmpty, let table = comps.first(where: { if case .table = $0.kind { true } else { false } }),
                   case .table(let columns) = table.kind {
                    columnAligns = columns.map { c -> TextAlign? in
                        switch c.alignment {
                        case .center: .center
                        case .right: .right
                        default: nil
                        }
                    }
                }
                if rowKeys.last != row.identity {
                    rowKeys.append(row.identity)
                    rows.append([])
                    html = [:]
                }
                if cellKey != [row.identity, column] {
                    cellKey = [row.identity, column]
                    highlightOn = false
                }
                while rows[rows.count - 1].count <= column { rows[rows.count - 1].append([]) }
                var state = html[column] ?? .plain
                defer { html[column] = state }
                if p.inline.contains(.inlineHTML) {
                    if let tag = Self.tag(p.text) {
                        switch tag.name {
                        case "u", "ins": state.underline = !tag.closing
                        case "b", "strong": state.bold = !tag.closing
                        case "i", "em": state.italic = !tag.closing
                        case "s", "del", "strike": state.strike = !tag.closing
                        case "br": rows[rows.count - 1][column].append(InlineSegment("\n"))
                        default: break
                        }
                    }
                    continue
                }
                if p.inline.contains(.lineBreak) || p.inline.contains(.softBreak) {
                    rows[rows.count - 1][column].append(InlineSegment(p.inline.contains(.lineBreak) ? "\n" : " "))
                    continue
                }
                var style = InlineStyle.plain
                style.bold = p.inline.contains(.stronglyEmphasized) || state.bold
                style.italic = p.inline.contains(.emphasized) || state.italic
                style.strike = p.inline.contains(.strikethrough) || state.strike
                style.underline = state.underline
                style.code = p.inline.contains(.code)
                style.link = p.link
                rows[rows.count - 1][column] += expand(p.text, style)
            }
            // A tiny file of one wide header and many short rows must not pad into millions of cells.
            rows = TextImportLimits.capped(rows)
            let width = rows.map(\.count).max() ?? 0
            guard width > 0 else { return }
            var texts: [[String]] = []
            var formats: [[TextCellFormat]] = []
            for row in rows {
                let cells = row + Array(repeating: [], count: width - row.count)
                var t: [String] = []
                var f: [TextCellFormat] = []
                for (c, segs) in cells.enumerated() {
                    let (text, runs) = InlineSegments.textAndRuns(Self.foldEquations(segs))
                    t.append(text)
                    f.append(TextCellFormat(runs: runs, align: c < columnAligns.count ? columnAligns[c] : nil))
                }
                texts.append(t)
                formats.append(f)
            }
            var table = TextBlock(type: .table, rows: texts)
            table.cellFormats = TextCellFormat.normalized(formats)
            blocks.append(table)
        }

        mutating func flushGroup(_ pieces: inout [Piece]) {
            defer { pieces.removeAll() }
            guard let first = pieces.first else { return }
            highlightOn = false
            let comps = first.intent?.components ?? []
            let leaf = comps.first?.kind
            let listItems = comps.filter { if case .listItem = $0.kind { true } else { false } }
            let level = max(0, listItems.count - 1)
            let inQuote = comps.contains { if case .blockQuote = $0.kind { true } else { false } }

            switch leaf {
            case .codeBlock(let language)?:
                var text = restored(pieces.map(\.text).joined())
                if text.hasSuffix("\n") { text.removeLast() }
                if language?.lowercased() == "math" {
                    blocks.append(TextBlock(type: .equation, text: text))
                } else {
                    blocks.append(TextBlock(type: .code, text: text, language: language.flatMap { $0.isEmpty ? nil : $0 }))
                }
                return
            case .thematicBreak?:
                blocks.append(TextBlock(type: .divider))
                return
            default:
                break
            }
            // `$$` math alone in its paragraph or quote line: an equation block.
            if let math = blockMath(pieces), case .paragraph? = leaf, !comps.contains(where: { if case .listItem = $0.kind { true } else { false } }) {
                blocks.append(TextBlock(type: .equation, text: math))
                return
            }

            // Inline content, split around images.
            var segments: [InlineSegment] = []
            var html = InlineStyle.plain
            func emitText(_ type: TextBlockType, indent: Int, checked: Bool?) {
                var segs = Self.foldEquations(segments)
                segments.removeAll()
                var checked = checked
                if type == .bullet, checked == nil, let box = Self.taskBox(&segs) { checked = box }
                let (text, runs) = InlineSegments.textAndRuns(segs)
                if text.isEmpty && type == .paragraph { return }
                var kind = type
                if kind == .bullet && checked != nil { kind = .check }
                blocks.append(TextBlock(type: kind, text: text, runs: runs, indent: indent,
                                        checked: kind == .check ? checked : nil))
            }

            let (blockType, indent): (TextBlockType, Int) = {
                if case .header(let level)? = leaf {
                    switch level {
                    case 1: return (.heading1, 0)
                    case 2: return (.heading2, 0)
                    default: return (.heading3, 0)
                    }
                }
                if let item = listItems.first {
                    let firstParagraph = !seenListItems.contains(item.identity)
                    seenListItems.insert(item.identity)
                    // The list that holds the innermost item.
                    let ordered = comps.first { c in
                        if case .orderedList = c.kind { return true }
                        if case .unorderedList = c.kind { return true }
                        return false
                    }.map { if case .orderedList = $0.kind { true } else { false } } ?? false
                    if firstParagraph { return (ordered ? .number : .bullet, level) }
                    return (.paragraph, level + 1)
                }
                return (inQuote ? .quote : .paragraph, 0)
            }()

            var producedImage = false
            for p in pieces {
                if let image = p.image {
                    // Text before the image is its own block.
                    if !segments.isEmpty { emitText(blockType, indent: indent, checked: nil) }
                    let alt = restored(p.text)
                    if let resolved = resolveImage(image) {
                        blocks.append(TextBlock(type: .image, asset: resolved.asset, pixelSize: resolved.pixelSize,
                                                alt: alt.isEmpty ? nil : alt))
                    } else {
                        var style = InlineStyle.plain
                        style.link = image
                        blocks.append(TextBlock(type: .paragraph, text: alt.isEmpty ? image : alt,
                                                runs: [style.run(start: 0, length: (alt.isEmpty ? image : alt).utf16.count)!]))
                    }
                    producedImage = true
                    continue
                }
                if p.inline.contains(.inlineHTML) || p.inline.contains(.blockHTML) {
                    if let tag = Self.tag(p.text) {
                        switch tag.name {
                        case "u", "ins": html.underline = !tag.closing
                        case "b", "strong": html.bold = !tag.closing
                        case "i", "em": html.italic = !tag.closing
                        case "s", "del", "strike": html.strike = !tag.closing
                        case "br": segments.append(InlineSegment("\n"))
                        default: break
                        }
                    } else if p.inline.contains(.blockHTML) {
                        segments.append(InlineSegment(Self.stripTags(restored(p.text))))
                    }
                    continue
                }
                if p.inline.contains(.lineBreak) {
                    segments.append(InlineSegment("\n"))
                    continue
                }
                if p.inline.contains(.softBreak) {
                    segments.append(InlineSegment(" "))
                    continue
                }
                var style = InlineStyle.plain
                style.bold = p.inline.contains(.stronglyEmphasized) || html.bold
                style.italic = p.inline.contains(.emphasized) || html.italic
                style.strike = p.inline.contains(.strikethrough) || html.strike
                style.underline = html.underline
                style.code = p.inline.contains(.code)
                style.link = p.link
                segments += expand(p.text, style)
            }
            if !segments.isEmpty || !producedImage {
                // Empty list items are kept; empty paragraphs are not.
                if segments.isEmpty && blockType == .paragraph { return }
                emitText(blockType, indent: indent, checked: nil)
            }
        }

        /// `$` + code span + `$` is an inline equation (GitHub's `` $`x`$ ``).
        static func foldEquations(_ input: [InlineSegment]) -> [InlineSegment] {
            var segs = input
            var i = 1
            while i + 1 < segs.count {
                if segs[i].style.code, segs[i - 1].text.hasSuffix("$"), segs[i + 1].text.hasPrefix("$"),
                   !segs[i - 1].style.code, !segs[i + 1].style.code {
                    segs[i - 1].text.removeLast()
                    segs[i + 1].text.removeFirst()
                    segs[i].style.code = false
                    segs[i].style.equation = true
                }
                i += 1
            }
            return segs.filter { !$0.text.isEmpty }
        }

        /// Removes a leading `[ ] ` or `[x] ` task box and returns whether it was checked.
        static func taskBox(_ segs: inout [InlineSegment]) -> Bool? {
            guard let first = segs.first, !first.style.code else { return nil }
            let t = first.text
            let checked: Bool
            if t.hasPrefix("[ ] ") || t == "[ ]" { checked = false }
            else if t.hasPrefix("[x] ") || t.hasPrefix("[X] ") || t == "[x]" || t == "[X]" { checked = true }
            else { return nil }
            segs[0].text = String(t.dropFirst(min(4, t.count)))
            if segs[0].text.isEmpty { segs.removeFirst() }
            return checked
        }

        static func tag(_ raw: String) -> (name: String, closing: Bool)? {
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard t.hasPrefix("<"), t.hasSuffix(">"), !t.dropFirst().dropLast().contains("<") else { return nil }
            var body = t.dropFirst().dropLast()
            let closing = body.hasPrefix("/")
            if closing { body = body.dropFirst() }
            let name = body.prefix(while: { $0.isLetter || $0.isNumber }).lowercased()
            return name.isEmpty ? nil : (name, closing)
        }

        static func isBreakTag(_ raw: String) -> Bool { tag(raw)?.name == "br" }

        static func stripTags(_ raw: String) -> String {
            var out = ""
            var inTag = false
            for c in raw {
                if c == "<" { inTag = true } else if c == ">" && inTag { inTag = false } else if !inTag { out.append(c) }
            }
            return out.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}
