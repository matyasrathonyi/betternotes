import Foundation
import NibFormat
import NibMarkdown

/// Export of a Markdown note as Word and PDF (the note's Share menu, File > Export As on the Mac): the note as it reads
/// in Live Preview, not its syntax. The note's source is first rewritten into plain Markdown (`presentation`), which
/// `MarkdownImport` turns into a text document; Word (`DocxExport`) and PDF (`TextExportPages`) are written from that
/// document by the same writers as a rich text document's export. Nothing in the note or the library changes.
///
/// What the rewrite does, construct by construct:
/// - frontmatter (properties) and `%%comments%%` are left out;
/// - a callout is a quote whose first line is its title in bold (the type's name when it has none);
/// - footnote references (`[^id]`, `^[inline]`) become superscript numbers, in the order they first appear, and the
///   notes are listed, numbered, under a rule at the end;
/// - inline HTML: `<b>`, `<i>`, `<s>`, `<mark>`, `<code>` become the Markdown that means the same, `<u>` stays (the
///   importer reads it), `<sup>` and `<sub>` become superscript and subscript characters when every character has
///   one (digits, `+`, `-`, `=`, parentheses), otherwise plain text;
/// - wikilinks show their display text (`[[Note|alias]]` is "alias", `[[Note#Part]]` is "Note > Part");
/// - block ids (`^id`) are left out;
/// - images (`![](path)` and `![[name.png]]`) are resolved by the caller (`Image`); web images are not fetched and
///   show as their linked text;
/// - a note embed alone on its line (`![[Note]]`, `![[Note#Heading]]`, `![[Note#^id]]`) is replaced by that part of
///   the other note, rewritten the same way, one level deep (embeds inside it show their names), as Live Preview does;
///   elsewhere in a line, or when the caller cannot read it, it shows its name;
/// - math stays `$...$` and `$$...$$`: the importer makes equations of them, and `typesetEquations` turns equation
///   blocks into pictures when the caller can draw them (inline math stays its TeX source).
public enum MarkdownNoteExport {
    /// An image the rewritten Markdown points to (`![alt](nib-image:<index>)`).
    public struct Image: Sendable, Equatable {
        public var ref: MDImageRef
        /// The embedded note the image came from (its embed reference), nil for the exported note itself: relative
        /// paths are resolved from that note's folder.
        public var embed: MDEmbedRef?
    }

    public struct Presentation: Sendable {
        public var markdown: String
        public var images: [Image]
    }

    /// The prefix of the image addresses the rewritten Markdown uses.
    public static let imageScheme = "nib-image:"

    /// The note's source rewritten for export. `embed` returns the text of an embedded note's part (already cut to
    /// the heading or block it names), nil when it cannot be read.
    public static func presentation(_ source: String, embed: (MDEmbedRef) -> String? = { _ in nil }) -> Presentation {
        let (out0, notes, images) = withoutActuallyEscaping(embed) { embed in
            var w = Writer(embed: embed)
            let text = w.rewrite(source, depth: 0, from: nil)
            return (text, w.notesSection(), w.images)
        }
        var out = out0
        if !notes.isEmpty {
            while out.hasSuffix("\n\n") { out.removeLast() }
            if !out.hasSuffix("\n") { out += "\n" }
            out += "\n---\n\n" + notes
        }
        return Presentation(markdown: out, images: images)
    }

    /// The text document for `presentation`: the first `#` heading is the title; with none there is no title (the file
    /// name is not text of the note). `resolve` gets the index into `presentation.images`.
    public static func document(_ presentation: Presentation,
                                resolve: (Int) -> MarkdownImport.ResolvedImage?) -> TextDocument {
        var doc = MarkdownImport.document(from: presentation.markdown, fallbackTitle: "") { address in
            guard address.hasPrefix(imageScheme), let i = Int(address.dropFirst(imageScheme.count)),
                  presentation.images.indices.contains(i) else { return nil }
            guard var hit = resolve(i) else { return nil }
            // A size the note gives (`|300`, `|300x200`) scales the picture as Live Preview shows it.
            let ref = presentation.images[i].ref
            if let w = ref.width, let px = hit.pixelSize, px.w > 0 {
                let h = ref.height.map(Double.init) ?? px.h * Double(w) / px.w
                hit.pixelSize = Size(w: Double(w), h: h)
            }
            return hit
        }
        if let first = doc.blocks.first, first.type == .title, first.text.isEmpty { doc.blocks.removeFirst() }
        if doc.blocks.isEmpty { doc.blocks.append(TextBlock(type: .paragraph)) }
        return doc
    }

    /// Equation blocks drawn as pictures: `draw` returns the picture for a block's TeX (nil keeps the block's source, as
    /// for a formula the typesetter cannot read). The picture block is centred and keeps the TeX as its alt text.
    public static func typesetEquations(_ doc: inout TextDocument, draw: (String) -> MarkdownImport.ResolvedImage?) {
        for i in doc.blocks.indices where doc.blocks[i].type == .equation {
            let tex = doc.blocks[i].text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !tex.isEmpty, let picture = draw(tex) else { continue }
            var block = TextBlock(type: .image, asset: picture.asset, pixelSize: picture.pixelSize, alt: tex)
            block.id = doc.blocks[i].id
            var format = block.paragraphFormat
            format.align = .center
            block.paragraphFormat = format
            doc.blocks[i] = block
        }
    }

    // MARK: Rewrite

    struct Writer {
        let embed: (MDEmbedRef) -> String?
        var images: [Image] = []
        /// Footnote ids in the order of their first reference, and the number each got.
        var numbers: [String: Int] = [:]
        var order: [String] = []
        /// Definitions by id (their text, rewritten), and inline footnotes by number.
        var definitions: [String: String] = [:]
        var definitionOrder: [String] = []
        var inline: [Int: String] = [:]
        var count = 0

        init(embed: @escaping (MDEmbedRef) -> String?) { self.embed = embed }

        mutating func number(_ id: String) -> Int {
            let key = id.lowercased()
            if let n = numbers[key] { return n }
            count += 1
            numbers[key] = count
            order.append(key)
            return count
        }

        func notesSection() -> String {
            var lines: [(Int, String)] = []
            for key in order { if let n = numbers[key] { lines.append((n, definitions[key] ?? "")) } }
            for (n, text) in inline { lines.append((n, text)) }
            var next = count
            for key in definitionOrder where numbers[key] == nil {
                next += 1
                lines.append((next, definitions[key] ?? ""))
            }
            return lines.sorted { $0.0 < $1.0 }.map { "\($0.0). \($0.1.isEmpty ? " " : $0.1)" }.joined(separator: "\n")
                + (lines.isEmpty ? "" : "\n")
        }

        mutating func rewrite(_ source: String, depth: Int, from base: MDEmbedRef?) -> String {
            let doc = MarkdownDocument(source)
            let ns = source as NSString
            var out = ""
            for block in doc.blocks {
                switch block.kind {
                case .frontmatter, .comment:
                    continue
                case .footnoteDefinition:
                    guard let label = block.tokens.first(where: { $0.kind == .footnoteLabel }) else { break }
                    let labelText = ns.substring(with: label.range.shifted(block.range.location))
                    let id = Self.footnoteID(labelText)
                    let lineEnd = Self.contentEnd(ns, block.range)
                    let start = block.range.location + label.range.location + label.range.length
                    let bodyRange = NSRange(location: start, length: max(0, lineEnd - start))
                    let body = rewriteSpan(ns, doc: block, span: bodyRange, depth: depth, base: base)
                    let key = id.lowercased()
                    if definitions[key] == nil { definitionOrder.append(key) }
                    definitions[key] = body.trimmingCharacters(in: .whitespaces)
                    continue
                default:
                    break
                }
                if depth == 0, let embedded = wholeLineEmbed(ns, block) {
                    out += embedded
                    continue
                }
                out += rewriteSpan(ns, doc: block, span: block.range, depth: depth, base: base)
            }
            return out
        }

        /// A paragraph that is one note embed and nothing else: the embedded part, rewritten, between blank lines.
        mutating func wholeLineEmbed(_ ns: NSString, _ block: MDBlock) -> String? {
            guard block.kind == .paragraph, block.lineCount == 1, block.tokens.count == 1, block.tokens[0].kind == .embed
            else { return nil }
            let r = block.tokens[0].range.shifted(block.range.location)
            let line = ns.substring(with: NSRange(location: block.range.location, length: Self.contentEnd(ns, block.range) - block.range.location))
            let written = ns.substring(with: r)
            guard line.trimmingCharacters(in: .whitespaces) == written, MDImageRef.parse(written) == nil,
                  let ref = MDEmbedRef.parse(written), let text = embed(ref) else { return nil }
            var inner = rewrite(text, depth: 1, from: ref)
            while inner.hasSuffix("\n") { inner.removeLast() }
            return "\n" + inner + "\n\n"
        }

        /// The text of `span` (absolute) of `block` with every token in it rewritten.
        mutating func rewriteSpan(_ ns: NSString, doc block: MDBlock, span: NSRange, depth: Int, base: MDEmbedRef?) -> String {
            var edits: [(NSRange, String)] = []
            let b = block.range.location
            let lineEnd = Self.contentEnd(ns, block.range)
            for t in block.tokens {
                let r = t.range.shifted(b)
                guard r.location >= span.location, r.location + r.length <= span.location + span.length else { continue }
                let text = ns.substring(with: r)
                switch t.kind {
                case .footnoteRef:
                    edits.append((r, Self.superscript(String(number(Self.footnoteID(text))))))
                case .inlineFootnote:
                    count += 1
                    inline[count] = String(text.dropFirst(2).dropLast())
                    edits.append((r, Self.superscript(String(count))))
                case .comment, .blockID:
                    edits.append((r, ""))
                case .wikilink:
                    edits.append((r, Self.escaped(Self.display(text))))
                case .image:
                    if let ref = MDImageRef.parse(text) { edits.append((r, image(ref, base))) }
                case .embed:
                    if let ref = MDImageRef.parse(text) {
                        edits.append((r, image(ref, base)))
                    } else if let ref = MDEmbedRef.parse(text) {
                        edits.append((r, Self.escaped(Self.display(ref))))
                    }
                case .html(let tag):
                    guard t.syntax.count == 2 else { break }
                    let open = t.syntax[0].shifted(b), close = t.syntax[1].shifted(b)
                    let innerRange = NSRange(location: open.location + open.length, length: close.location - open.location - open.length)
                    let inner = ns.substring(with: innerRange)
                    switch tag {
                    case .strong: edits += [(open, "**"), (close, "**")]
                    case .emphasis: edits += [(open, "*"), (close, "*")]
                    case .underline: edits += [(open, "<u>"), (close, "</u>")]
                    case .strike: edits += [(open, "~~"), (close, "~~")]
                    case .highlight: edits += [(open, "=="), (close, "==")]
                    case .code:
                        if inner.contains("`") { edits += [(open, ""), (close, "")] } else { edits += [(open, "`"), (close, "`")] }
                    case .superscript, .subscripted:
                        let mapped = tag == .superscript ? Self.superscriptChars(inner) : Self.subscriptChars(inner)
                        if let mapped { edits.append((r, mapped)) } else { edits += [(open, ""), (close, "")] }
                    }
                case .calloutHeader:
                    // `[!type]` (and `+` or `-`) and the title after it: the title in bold, or the type's name.
                    let marker = text
                    let type = Self.calloutType(marker)
                    var titleStart = r.location + r.length
                    while titleStart < lineEnd, ns.character(at: titleStart) == 32 || ns.character(at: titleStart) == 9 { titleStart += 1 }
                    var headerEnd = r.location + r.length
                    while headerEnd < lineEnd, ns.character(at: headerEnd) != 10, ns.character(at: headerEnd) != 13 { headerEnd += 1 }
                    var titleEnd = headerEnd
                    while titleEnd > titleStart, ns.character(at: titleEnd - 1) == 32 || ns.character(at: titleEnd - 1) == 9 { titleEnd -= 1 }
                    // A body below: the title is a paragraph of its own in the quote (an empty quote line between).
                    var lineStart = r.location
                    while lineStart > b, ns.character(at: lineStart - 1) != 10, ns.character(at: lineStart - 1) != 13 { lineStart -= 1 }
                    let prefix = ns.substring(with: NSRange(location: lineStart, length: r.location - lineStart))
                        .replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "\t", with: "")
                    let gap = headerEnd < lineEnd ? "\n" + prefix : ""
                    if titleEnd > titleStart {
                        edits.append((NSRange(location: r.location, length: titleStart - r.location), "**"))
                        edits.append((NSRange(location: titleEnd, length: 0), "**" + gap))
                    } else {
                        edits.append((NSRange(location: r.location, length: titleEnd - r.location),
                                      "**" + Self.escaped(MDCalloutKind.defaultTitle(type)) + "**" + gap))
                    }
                default:
                    break
                }
            }
            // Apply from the end; an edit overlapping one already taken (a token inside a replaced one) is dropped.
            edits.sort { $0.0.location != $1.0.location ? $0.0.location < $1.0.location : $0.0.length < $1.0.length }
            var kept: [(NSRange, String)] = []
            var reach = span.location
            for e in edits {
                if e.0.location < reach, e.0.length > 0 || e.0.location < reach { continue }
                kept.append(e)
                reach = max(reach, e.0.location + e.0.length)
            }
            var out = ""
            var cursor = span.location
            for (r, s) in kept {
                out += ns.substring(with: NSRange(location: cursor, length: r.location - cursor))
                out += s
                cursor = r.location + r.length
            }
            out += ns.substring(with: NSRange(location: cursor, length: span.location + span.length - cursor))
            return out
        }

        mutating func image(_ ref: MDImageRef, _ base: MDEmbedRef?) -> String {
            if case .web(let address) = ref.source {
                // Not fetched: the alt text (or the address) linked to it.
                let label = ref.alt.isEmpty ? address : ref.alt
                return "[\(Self.escaped(label))](<\(address)>)"
            }
            images.append(Image(ref: ref, embed: base))
            return "![\(Self.escaped(ref.alt))](\(imageScheme)\(images.count - 1))"
        }

        // MARK: Pieces

        /// Where a block's last line's text ends (before its line break).
        static func contentEnd(_ ns: NSString, _ r: NSRange) -> Int {
            var e = r.location + r.length
            while e > r.location, ns.character(at: e - 1) == 10 || ns.character(at: e - 1) == 13 { e -= 1 }
            return e
        }

        /// `[^id]` or `[^id]: ` to `id`.
        static func footnoteID(_ s: String) -> String {
            var t = Substring(s)
            if t.hasPrefix("[^") { t = t.dropFirst(2) }
            if let close = t.firstIndex(of: "]") { t = t[..<close] }
            return String(t)
        }

        static func calloutType(_ marker: String) -> String {
            var t = Substring(marker)
            if t.hasPrefix("[!") { t = t.dropFirst(2) }
            if let close = t.firstIndex(of: "]") { t = t[..<close] }
            return String(t)
        }

        /// `[[Note]]` is "Note", `[[Note|alias]]` "alias", `[[Note#Part]]` "Note > Part", `[[#Part]]` "Part".
        static func display(_ wikilink: String) -> String {
            var inner = wikilink
            if inner.hasPrefix("[[") { inner = String(inner.dropFirst(2)) }
            if inner.hasSuffix("]]") { inner = String(inner.dropLast(2)) }
            if let bar = inner.firstIndex(of: "|") { return String(inner[inner.index(after: bar)...]).trimmingCharacters(in: .whitespaces) }
            return pathDisplay(inner)
        }

        static func display(_ ref: MDEmbedRef) -> String {
            pathDisplay(ref.target + (ref.subpath.map { "#" + $0 } ?? ""))
        }

        static func pathDisplay(_ s: String) -> String {
            var parts = s.split(separator: "#", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            if var name = parts.first {
                name = name.split(separator: "/").last.map(String.init) ?? name
                if name.lowercased().hasSuffix(".md") { name = String(name.dropLast(3)) }
                parts[0] = name
            }
            return parts.filter { !$0.isEmpty }.map { $0.hasPrefix("^") ? String($0.dropFirst()) : $0 }.joined(separator: " > ")
        }

        /// Text that Markdown would read as syntax, with that syntax escaped.
        static func escaped(_ s: String) -> String {
            var out = ""
            for ch in s {
                if "\\`*_[]<#|~=$".contains(ch) { out.append("\\") }
                out.append(ch)
            }
            return out
        }

        static let superMap: [Character: Character] = [
            "0": "\u{2070}", "1": "\u{00B9}", "2": "\u{00B2}", "3": "\u{00B3}", "4": "\u{2074}", "5": "\u{2075}",
            "6": "\u{2076}", "7": "\u{2077}", "8": "\u{2078}", "9": "\u{2079}", "+": "\u{207A}", "-": "\u{207B}",
            "=": "\u{207C}", "(": "\u{207D}", ")": "\u{207E}", "n": "\u{207F}", "i": "\u{2071}",
        ]
        static let subMap: [Character: Character] = [
            "0": "\u{2080}", "1": "\u{2081}", "2": "\u{2082}", "3": "\u{2083}", "4": "\u{2084}", "5": "\u{2085}",
            "6": "\u{2086}", "7": "\u{2087}", "8": "\u{2088}", "9": "\u{2089}", "+": "\u{208A}", "-": "\u{208B}",
            "=": "\u{208C}", "(": "\u{208D}", ")": "\u{208E}",
        ]

        static func superscript(_ digits: String) -> String { superscriptChars(digits) ?? digits }

        static func superscriptChars(_ s: String) -> String? {
            guard !s.isEmpty else { return nil }
            var out = ""
            for ch in s { guard let m = superMap[ch] else { return nil }; out.append(m) }
            return out
        }

        static func subscriptChars(_ s: String) -> String? {
            guard !s.isEmpty else { return nil }
            var out = ""
            for ch in s { guard let m = subMap[ch] else { return nil }; out.append(m) }
            return out
        }
    }
}

private extension NSRange {
    func shifted(_ by: Int) -> NSRange { NSRange(location: location + by, length: length) }
}
