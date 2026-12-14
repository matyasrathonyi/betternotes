import Foundation
import ImageIO
import NibFormat

/// A text document from a Word file (.docx). Reads what `DocxExport` writes and what Word, Google Docs, Pages and
/// LibreOffice write for the same features; skips everything else without failing.
///
/// Read: the Title style (the first becomes the title, later ones Title paragraphs; otherwise `fallbackTitle`), the
/// Subtitle style, headings (by style name or outline
/// level; 4 and deeper become heading 3), quotes, code and equation styles, paragraphs, line breaks and tabs, bold,
/// italic, underline, strikethrough, font family, size, colour, highlight and shading, web links (also HYPERLINK
/// fields), alignment, line spacing (multiples), space before and after, indents, bullet, numbered, check-box and
/// toggle lists with nesting, tables (cell text with its runs and the cell's alignment, column widths from the grid, the
/// header row when it repeats; merged cells as empty cells), Nib's column tables, embedded images
/// with alt text, inline images split out of their paragraph, the table of contents field, OMML equations (as their
/// text), page setup (paper, orientation, margins of the last section).
/// Skipped: deleted text in tracked changes (insertions are kept as plain text), comments, footnotes, headers and
/// footers, text boxes, charts, page and section breaks, exact line heights, empty paragraphs.
public enum DocxImport {
    public enum Failure: Error, Equatable {
        /// Not a ZIP, or a ZIP without a Word document part.
        case notAWordDocument
        /// The document part could not be read at all.
        case damaged
        /// The document part holds more than `TextImportLimits.maxXMLElements` elements.
        case tooLarge
    }

    public static let maxPartBytes: UInt64 = 64 << 20
    public static let maxImageBytes: UInt64 = 50 << 20
    /// All embedded images together; past this, further images are left out.
    public static let maxTotalImageBytes: UInt64 = 512 << 20

    /// `storeImage` copies an embedded image into the package and returns its asset path (nil: the image is left out).
    public static func document(at url: URL, fallbackTitle: String = "",
                                storeImage: (Data, String) -> MarkdownImport.ResolvedImage? = { _, _ in nil }) throws -> TextDocument {
        let zip: ZipArchive
        do { zip = try ZipArchive(url: url, limits: ZipArchive.Limits(maxDirectoryBytes: 16 << 20, maxEntries: 20_000)) }
        catch { throw Failure.notAWordDocument }
        func part(_ path: String) -> Data? {
            guard let e = zip.entry(named: path) ?? zip.entries.first(where: { $0.path.lowercased() == path.lowercased() }),
                  e.uncompressedSize <= maxPartBytes else { return nil }
            return try? zip.data(of: e, limit: maxPartBytes)
        }
        // The main part, from the package relationships.
        var mainPath = "word/document.xml"
        if let rels = part("_rels/.rels").flatMap({ XNode.parse($0).root }) {
            for r in rels.children where r.name == "Relationship" {
                if r.attr("Type")?.hasSuffix("/officeDocument") == true, let t = r.attr("Target") {
                    mainPath = t.hasPrefix("/") ? String(t.dropFirst()) : t
                }
            }
        }
        guard let main = part(mainPath) else { throw Failure.notAWordDocument }
        let parsed = XNode.parse(main)
        if case XNode.XMLTreeError.tooLarge? = parsed.error { throw Failure.tooLarge }
        guard let root = parsed.root, let body = root.child(WordML.w, "body") ?? (parsed.error == nil ? nil : root.descendant(WordML.w, "body")) else {
            throw Failure.damaged
        }
        let folder = (mainPath as NSString).deletingLastPathComponent
        let relsPath = (folder.isEmpty ? "" : folder + "/") + "_rels/" + (mainPath as NSString).lastPathComponent + ".rels"
        let rels = part(relsPath).flatMap { XNode.parse($0).root }.map(Relationships.init) ?? Relationships()
        let styles = part(folder + "/styles.xml").flatMap { XNode.parse($0).root }.map(Styles.init) ?? Styles()
        let numbering = part(folder + "/numbering.xml").flatMap { XNode.parse($0).root }.map(Numbering.init) ?? Numbering()

        // Comments (DocxReview.swift): word/comments.xml and the reply threads of word/commentsExtended.xml.
        func relPart(_ type: String) -> XNode? {
            guard let target = rels.byID.values.first(where: { $0.type == type && !$0.external })?.target else { return nil }
            return part(Reader.resolve(target, folder: folder)).flatMap { XNode.parse($0).root }
        }
        let wordComments = WordComments(comments: relPart(WordReview.commentsType),
                                        extended: relPart(WordReview.commentsExtendedType))

        return withoutActuallyEscaping(storeImage) { store in
            var reader = Reader(styles: styles, numbering: numbering, rels: rels, folder: folder, part: part, storeImage: store)
            reader.wordComments = wordComments
            reader.body(body)
            var blocks = reader.blocks
            if let i = blocks.firstIndex(where: { $0.type == .title }) {
                let title = blocks.remove(at: i)
                blocks.insert(title, at: 0)
            } else {
                blocks.insert(TextBlock(type: .title, text: fallbackTitle), at: 0)
            }
            if blocks.count == 1 { blocks.append(TextBlock(type: .paragraph)) }
            var doc = TextDocument(blocks: blocks, page: pageFormat(body.child(WordML.w, "sectPr")))
            doc.comments = wordComments.records(in: doc)
            doc.suggestions = reader.suggestionRecords
            doc.suggestions = doc.prunedSuggestionRecords()
            return doc.droppingOrphanCommentMarks()
        }
    }

    /// The last section's paper, orientation and margins as Nib's page setup. Papers Nib does not offer read as A4
    /// (the margins are kept); a missing value reads as Nib's default.
    static func pageFormat(_ sectPr: XNode?) -> TextPageFormat {
        var page = TextPageFormat()
        guard let sectPr else { return page }
        if let size = sectPr.child(WordML.w, "pgSz"), let w = size.attr("w").flatMap(Double.init),
           let h = size.attr("h").flatMap(Double.init), w > 0, h > 0 {
            let short = min(w, h) / 20, long = max(w, h) / 20
            if let paper = TextPaper.allCases.first(where: { abs($0.size.w - short) < 3 && abs($0.size.h - long) < 3 }),
               paper != .a4 {
                page.paper = paper
            }
            if size.attr("orient") == "landscape" || w > h { page.orientation = .landscape }
        }
        if let mar = sectPr.child(WordML.w, "pgMar") {
            func side(_ k: String) -> Double {
                guard let v = mar.attr(k).flatMap(Double.init) else { return TextPageFormat.defaultMargin }
                let pt = abs(v) / 20
                return TextPageFormat.marginRange.contains(pt) ? (pt * 100).rounded() / 100 : TextPageFormat.defaultMargin
            }
            let m = TextPageMargins(top: side("top"), left: side("left"), bottom: side("bottom"), right: side("right"))
            if m != TextPageMargins(all: TextPageFormat.defaultMargin) { page.margins = m }
        }
        return page
    }

    /// Pixel size of encoded image data (ImageIO), for `storeImage` callers.
    public static func pixelSize(of data: Data) -> Size? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Double, let h = props[kCGImagePropertyPixelHeight] as? Double
        else { return nil }
        return Size(w: w, h: h)
    }

    // MARK: Package parts

    struct Relationships {
        var byID: [String: (type: String, target: String, external: Bool)] = [:]
        init() {}
        init(_ root: XNode) {
            for r in root.children where r.name == "Relationship" {
                guard let id = r.attr("Id"), let target = r.attr("Target") else { continue }
                byID[id] = (r.attr("Type") ?? "", target, r.attr("TargetMode") == "External")
            }
        }
    }

    struct Style {
        var name = ""
        var basedOn: String?
        var outline: Int?
        var numID: Int?
        var numLevel: Int?
        var rPr: XNode?
    }

    struct Styles {
        var byID: [String: Style] = [:]
        init() {}
        init(_ root: XNode) {
            for s in root.children(WordML.w, "style") {
                guard let id = s.attr("styleId") else { continue }
                var style = Style()
                style.name = s.child(WordML.w, "name")?.val ?? id
                style.basedOn = s.child(WordML.w, "basedOn")?.val
                let ppr = s.child(WordML.w, "pPr")
                style.outline = ppr?.child(WordML.w, "outlineLvl")?.val.flatMap(Int.init)
                if let num = ppr?.child(WordML.w, "numPr") {
                    style.numID = num.child(WordML.w, "numId")?.val.flatMap(Int.init)
                    style.numLevel = num.child(WordML.w, "ilvl")?.val.flatMap(Int.init)
                }
                style.rPr = s.child(WordML.w, "rPr")
                byID[id] = style
            }
        }

        /// The style and those it is based on, nearest first (cycles stop).
        func chain(_ id: String?) -> [(id: String, style: Style)] {
            var out: [(String, Style)] = []
            var seen = Set<String>()
            var next = id
            while let n = next, !seen.contains(n), let s = byID[n], out.count < 16 {
                seen.insert(n)
                out.append((n, s))
                next = s.basedOn
            }
            return out
        }
    }

    struct Numbering {
        struct Level { var format: String; var text: String }
        var abstracts: [Int: [Int: Level]] = [:]
        var nums: [Int: Int] = [:]
        init() {}
        init(_ root: XNode) {
            for a in root.children(WordML.w, "abstractNum") {
                guard let id = a.attr("abstractNumId").flatMap(Int.init) else { continue }
                var levels: [Int: Level] = [:]
                for l in a.children(WordML.w, "lvl") {
                    guard let i = l.attr("ilvl").flatMap(Int.init) else { continue }
                    levels[i] = Level(format: l.child(WordML.w, "numFmt")?.val ?? "decimal",
                                      text: l.child(WordML.w, "lvlText")?.val ?? "")
                }
                abstracts[id] = levels
            }
            for n in root.children(WordML.w, "num") {
                guard let id = n.attr("numId").flatMap(Int.init),
                      let a = n.child(WordML.w, "abstractNumId")?.val.flatMap(Int.init) else { continue }
                nums[id] = a
            }
        }

        func kind(numID: Int, level: Int) -> TextBlockType? {
            guard numID != 0 else { return nil }
            guard let a = nums[numID], let lvl = abstracts[a]?[level] ?? abstracts[a]?[0] else { return .bullet }
            switch lvl.format {
            case "none": return nil
            case "bullet":
                if lvl.text.contains("\u{25B8}") || lvl.text.contains("\u{25B6}") { return .toggle }
                if lvl.text.contains(where: { "\u{2610}\u{2611}\u{2612}\u{2713}\u{2714}".contains($0) }) { return .check }
                return .bullet
            default: return .number
            }
        }

        func checked(numID: Int, level: Int) -> Bool {
            guard let a = nums[numID], let lvl = abstracts[a]?[level] ?? abstracts[a]?[0] else { return false }
            return lvl.text.contains(where: { "\u{2611}\u{2612}\u{2713}\u{2714}".contains($0) })
        }
    }

    // MARK: Body

    struct Reader {
        let styles: Styles
        let numbering: Numbering
        let rels: Relationships
        let folder: String
        let part: (String) -> Data?
        let storeImage: (Data, String) -> MarkdownImport.ResolvedImage?
        var blocks: [TextBlock] = []
        /// Inside a table of contents field: its shown result is skipped until the field ends.
        var inTOC = false
        var fieldStack: [Field] = []
        var images = 0
        /// Comments and tracked changes being read (DocxReview.swift).
        var wordComments = WordComments(comments: nil, extended: nil)
        var openComments: [String] = []
        var change: (insert: Bool, id: String)?
        var suggestionRecords: [String: TextSuggestion] = [:]
        var changeKeys: [String: String] = [:]
        var lastChangeKey: String?
        var imageBytes: UInt64 = 0

        struct Field {
            var instruction = ""
            var separated = false
            var link: String?
            var isTOC: Bool { instruction.trimmingCharacters(in: .whitespaces).uppercased().hasPrefix("TOC") }
        }

        init(styles: Styles, numbering: Numbering, rels: Relationships, folder: String, part: @escaping (String) -> Data?,
             storeImage: @escaping (Data, String) -> MarkdownImport.ResolvedImage?) {
            self.styles = styles
            self.numbering = numbering
            self.rels = rels
            self.folder = folder
            self.part = part
            self.storeImage = storeImage
        }

        mutating func body(_ e: XNode, depth: Int = 0) {
            guard depth < 32 else { return }
            for c in e.children where c.ns == WordML.w {
                switch c.name {
                case "p": paragraph(c)
                case "tbl": table(c, depth: depth)
                case "sdt": if let content = c.child(WordML.w, "sdtContent") { body(content, depth: depth + 1) }
                case "customXml", "ins", "moveTo", "smartTag": body(c, depth: depth + 1)
                // A comment range may start or end between paragraphs.
                case "commentRangeStart":
                    if let id = c.attr("id").flatMap({ wordComments.thread[$0] }), !openComments.contains(id) { openComments.append(id) }
                case "commentRangeEnd":
                    if let id = c.attr("id").flatMap({ wordComments.thread[$0] }), wordComments.parentWordID[id] == c.attr("id") {
                        openComments.removeAll { $0 == id }
                    }
                default: break
                }
            }
        }

        // MARK: Paragraphs

        mutating func paragraph(_ p: XNode) {
            let ppr = p.child(WordML.w, "pPr")
            let styleID = ppr?.child(WordML.w, "pStyle")?.val
            let chain = styles.chain(styleID)
            var type = blockType(styleID: styleID, chain: chain)
            if type == .other("toc-entry") {
                // A contents entry outside a field: its text only.
                type = .paragraph
            }

            // List membership: direct numPr wins over the style's.
            var numID: Int?, level = 0
            if let num = ppr?.child(WordML.w, "numPr") {
                numID = num.child(WordML.w, "numId")?.val.flatMap(Int.init)
                level = num.child(WordML.w, "ilvl")?.val.flatMap(Int.init) ?? 0
            } else if let s = chain.first(where: { $0.style.numID != nil }) {
                numID = s.style.numID
                level = s.style.numLevel ?? 0
            }
            var checked: Bool?
            if let numID, type == .paragraph, let kind = numbering.kind(numID: numID, level: level) {
                type = kind
                if kind == .check { checked = numbering.checked(numID: numID, level: level) }
            }

            var segments: [InlineSegment] = []
            var pending: [TextBlock] = []
            var hadTOC = false
            collect(p, into: &segments, images: &pending, link: nil, tocStarted: &hadTOC)
            if hadTOC {
                blocks.append(TextBlock(type: .toc))
            }

            let format = paragraphFormat(ppr, isList: type.isListItem)
            var indent = type.isListItem ? max(0, min(8, level)) : format.indent

            if type == .paragraph, !inTOC || hadTOC, segments.isEmpty, pending.isEmpty,
               ppr?.child(WordML.w, "pBdr")?.child(WordML.w, "bottom") != nil {
                type = .divider
            }
            if inTOC && !hadTOC { return }

            if case .other = type { type = .paragraph }
            // A later Title paragraph stays one (Nib's Title style, `TextNamedStyles`).
            if type == .divider {
                blocks.append(TextBlock(type: .divider))
                return
            }
            if type == .code || type == .equation {
                // Plain text blocks keep no marks: Word's accepted view (pending deletions left out).
                let text = Self.acceptedView(segments).map(\.text).joined()
                if text.isEmpty && pending.isEmpty { return }
                // Consecutive code paragraphs (Word writes one per line) form one block.
                if let last = blocks.last, last.type == type, type == .code, lastWasCode {
                    blocks[blocks.count - 1].text += "\n" + text
                } else {
                    blocks.append(TextBlock(type: type, text: text))
                }
                lastWasCode = type == .code
                blocks += pending
                return
            }
            lastWasCode = false
            var paragraphFormat = format.format
            if type == .paragraph, numID == nil, let manual = Self.manualListItem(&segments) {
                // TextEdit and textutil type list markers as text: "\t1.\t", "\t•\t".
                type = manual
                let left = ppr?.child(WordML.w, "ind")?.attr("left").flatMap(Double.init) ?? 720
                indent = max(0, min(8, Int((left / 720).rounded()) - 1))
                paragraphFormat.firstLineIndent = nil
                paragraphFormat.hangingIndent = nil
            }
            let (text, runs) = InlineSegments.textAndRuns(segments)
            if type.headingLevel != nil || type == .title || type == .subtitle { indent = 0 }
            if !text.isEmpty || type == .title || (type.isListItem && pending.isEmpty) {
                var block = TextBlock(type: type, text: text, runs: runs, indent: indent,
                                      checked: type == .check ? (checked ?? false) : nil)
                block.paragraphFormat = paragraphFormat
                blocks.append(block)
            }
            blocks += pending
        }

        var lastWasCode = false

        /// A list marker typed as text at the start of a paragraph: removes it and returns the list type.
        static func manualListItem(_ segs: inout [InlineSegment]) -> TextBlockType? {
            let text = segs.map(\.text).joined()
            var rest = Substring(text)
            if rest.hasPrefix("\t") { rest = rest.dropFirst() }
            guard let tab = rest.firstIndex(of: "\t") else { return nil }
            var marker = rest[..<tab]
            guard !marker.isEmpty, marker.count <= 5 else { return nil }
            let type: TextBlockType
            if marker.count == 1, "\u{2022}\u{25E6}\u{25AA}\u{2023}\u{2043}-*\u{25AB}\u{25A0}\u{25CF}\u{25CB}\u{2013}".contains(marker.first!) {
                type = .bullet
            } else {
                if marker.last == "." || marker.last == ")" { marker = marker.dropLast() }
                guard !marker.isEmpty, marker.allSatisfy({ $0.isNumber || ($0.isLetter && $0.isASCII) }),
                      marker.allSatisfy(\.isNumber) || marker.count <= 3 else { return nil }
                type = .number
            }
            var drop = text.distance(from: text.startIndex, to: tab) + 1
            // Remove `drop` characters from the front of the segments.
            while drop > 0, !segs.isEmpty {
                let n = segs[0].text.count
                if n <= drop { segs.removeFirst(); drop -= n }
                else { segs[0].text = String(segs[0].text.dropFirst(drop)); drop = 0 }
            }
            return type
        }

        func blockType(styleID: String?, chain: [(id: String, style: Style)]) -> TextBlockType {
            // A style the file names but does not define is read by its id.
            let chain = chain.isEmpty ? styleID.map { [($0, Style(name: $0))] } ?? [] : chain
            for (id, style) in chain {
                let name = style.name.lowercased()
                let lid = id.lowercased()
                if lid == "title" || name == "title" { return .title }
                if lid == "subtitle" || name == "subtitle" { return .subtitle }
                if lid == WordML.StyleID.code.lowercased() || name == "code" || name == "html preformatted"
                    || name == "source code" || name == "plain text" || lid == "sourcecode" { return .code }
                if lid == WordML.StyleID.equation.lowercased() { return .equation }
                if lid == WordML.StyleID.divider.lowercased() { return .divider }
                if name == "quote" || name == "intense quote" || name == "block text" || lid == "blockquote" { return .quote }
                if name.hasPrefix("toc ") || lid.hasPrefix("toc") && lid.count == 4 { return .other("toc-entry") }
                if let level = Self.headingLevel(name: name, id: lid, outline: style.outline) {
                    return level == 1 ? .heading1 : level == 2 ? .heading2 : .heading3
                }
            }
            return .paragraph
        }

        static func headingLevel(name: String, id: String, outline: Int?) -> Int? {
            for prefix in ["heading ", "heading"] {
                for s in [name, id] where s.hasPrefix(prefix) {
                    if let n = Int(s.dropFirst(prefix.count)), n >= 1 { return min(3, n) }
                }
            }
            if let outline, outline >= 0, outline < 9 { return min(3, outline + 1) }
            return nil
        }

        struct Format { var format = TextParagraphFormat(); var indent = 0 }

        func paragraphFormat(_ ppr: XNode?, isList: Bool) -> Format {
            var out = Format()
            guard let ppr else { return out }
            if let jc = ppr.child(WordML.w, "jc")?.val {
                switch jc {
                case "center": out.format.align = .center
                case "right", "end": out.format.align = .right
                case "both", "distribute", "lowKashida", "mediumKashida", "highKashida", "thaiDistribute":
                    out.format.align = .justified
                case "left", "start": out.format.align = .left
                default: break
                }
            }
            if let sp = ppr.child(WordML.w, "spacing") {
                func pt(_ k: String) -> Double? { sp.attr(k).flatMap(Double.init).map { $0 / 20 } }
                if let v = pt("before"), sp.attr("beforeAutospacing") != "1" { out.format.spaceBefore = clamp(v, TextParagraphFormat.spaceRange) }
                if let v = pt("after"), sp.attr("afterAutospacing") != "1" { out.format.spaceAfter = clamp(v, TextParagraphFormat.spaceRange) }
                if let line = sp.attr("line").flatMap(Double.init), (sp.attr("lineRule") ?? "auto") == "auto" {
                    out.format.lineSpacing = clamp(line / 240, TextParagraphFormat.lineSpacingRange)
                }
            }
            if !isList, let ind = ppr.child(WordML.w, "ind") {
                func pt(_ keys: String...) -> Double { keys.lazy.compactMap { ind.attr($0).flatMap(Double.init) }.first.map { $0 / 20 } ?? 0 }
                let left = pt("left", "start")
                // textutil writes the pre-standard `first-line`, negative for a hanging indent.
                let legacy = ind.attr("first-line").flatMap(Double.init).map { $0 / 20 } ?? 0
                let first = pt("firstLine") + max(0, legacy)
                let hanging = pt("hanging") + max(0, -legacy)
                let base = max(0, left - hanging)
                out.indent = max(0, min(8, Int((base / 28).rounded())))
                if first > 0 { out.format.firstLineIndent = clamp(first, TextParagraphFormat.indentRange) }
                if hanging > 0 { out.format.hangingIndent = clamp(hanging, TextParagraphFormat.indentRange) }
            }
            return out
        }

        func clamp(_ v: Double, _ r: ClosedRange<Double>) -> Double { min(max(v, r.lowerBound), r.upperBound) }

        // MARK: Runs

        /// Walks a paragraph's content in order: runs, links, fields, tracked changes, equations, images.
        mutating func collect(_ e: XNode, into segs: inout [InlineSegment], images: inout [TextBlock],
                              link: String?, tocStarted: inout Bool, depth: Int = 0) {
            guard depth < 32 else { return }
            for c in e.children {
                if c.ns == WordML.math {
                    if c.name == "oMath" || c.name == "oMathPara" {
                        let text = c.descendants(WordML.math, "t").map(\.text).joined()
                        if !text.isEmpty && !inTOC { segs.append(InlineSegment(text, InlineStyle(equation: true))) }
                    }
                    continue
                }
                if c.ns == WordML.markupCompatibility && c.name == "AlternateContent" {
                    // Prefer the branch that holds a picture; else the fallback.
                    let branches = c.children
                    let pick = branches.first { $0.descendant(WordML.drawingMain, "blip") != nil || $0.descendant(WordML.vml, "imagedata") != nil }
                        ?? branches.first { $0.name == "Fallback" }
                    if let pick { collect(pick, into: &segs, images: &images, link: link, tocStarted: &tocStarted, depth: depth + 1) }
                    continue
                }
                guard c.ns == WordML.w else { continue }
                switch c.name {
                case "r":
                    run(c, into: &segs, images: &images, link: link, tocStarted: &tocStarted)
                case "hyperlink":
                    var target: String?
                    if let id = c.attr("id", prefix: "r"), let rel = rels.byID[id], rel.external { target = rel.target }
                    collect(c, into: &segs, images: &images, link: target ?? link, tocStarted: &tocStarted, depth: depth + 1)
                case "fldSimple":
                    let instr = c.attr("instr") ?? ""
                    collect(c, into: &segs, images: &images, link: Self.hyperlinkTarget(instr) ?? link,
                            tocStarted: &tocStarted, depth: depth + 1)
                case "ins", "del", "moveTo", "moveFrom":
                    // A tracked change: a pending suggestion. Neighbouring changes of one kind, author and date are one.
                    // A pending move is a deletion where it was and an insertion where it goes.
                    let insert = c.name == "ins" || c.name == "moveTo"
                    let key = "\(c.name)|\(c.attr("author") ?? "")|\(c.attr("date") ?? "")"
                    let id: String
                    if let existing = changeKeys[key], lastChangeKey == key { id = existing } else {
                        id = UUID().uuidString
                        changeKeys[key] = id
                        suggestionRecords[id] = TextSuggestion(created: WordReview.parseDate(c.attr("date")),
                                                               author: c.attr("author").flatMap { $0.isEmpty ? nil : $0 })
                    }
                    lastChangeKey = key
                    let saved = change
                    change = (insert, id)
                    collect(c, into: &segs, images: &images, link: link, tocStarted: &tocStarted, depth: depth + 1)
                    change = saved
                case "commentRangeStart":
                    if let id = c.attr("id").flatMap({ wordComments.thread[$0] }), !openComments.contains(id) { openComments.append(id) }
                case "commentRangeEnd":
                    if let id = c.attr("id").flatMap({ wordComments.thread[$0] }), wordComments.parentWordID[id] == c.attr("id") {
                        openComments.removeAll { $0 == id }
                    }
                case "smartTag", "customXml", "bdo", "dir":
                    collect(c, into: &segs, images: &images, link: link, tocStarted: &tocStarted, depth: depth + 1)
                case "sdt":
                    if let content = c.child(WordML.w, "sdtContent") {
                        collect(content, into: &segs, images: &images, link: link, tocStarted: &tocStarted, depth: depth + 1)
                    }
                default:
                    break // del, moveFrom, bookmarks, comment ranges, proofing marks
                }
            }
        }

        /// Word's accepted view of text Nib keeps no review marks in (code and equation blocks, table cells, columns):
        /// pending deletions left out, pending insertions kept as plain text, no comment anchors.
        static func acceptedView(_ segments: [InlineSegment]) -> [InlineSegment] {
            segments.compactMap { seg in
                guard seg.style.suggestDelete == nil else { return nil }
                var s = seg
                s.style.suggestInsert = nil
                s.style.comments = []
                return s
            }
        }

        static func acceptedView(_ block: TextBlock) -> TextBlock {
            guard block.runs.contains(where: { $0.suggestInsert != nil || $0.suggestDelete != nil || !$0.commentIDs.isEmpty }) else { return block }
            let doc = TextDocument(blocks: [block]).resolvingSuggestions(accept: true)
            var b = doc.blocks.first ?? block
            b.runs = b.runs.map { r in var r = r; r.extra["comments"] = nil; return r }
            return b
        }

        static func hyperlinkTarget(_ instr: String) -> String? {
            let t = instr.trimmingCharacters(in: .whitespaces)
            guard t.uppercased().hasPrefix("HYPERLINK") else { return nil }
            // HYPERLINK "url" [switches]; a \l switch is a bookmark inside the document.
            if t.contains("\\l ") && !t.contains("://") { return nil }
            guard let q1 = t.firstIndex(of: "\""), let q2 = t[t.index(after: q1)...].firstIndex(of: "\"") else { return nil }
            let url = String(t[t.index(after: q1)..<q2])
            return url.isEmpty ? nil : url
        }

        var fieldLink: String? { fieldStack.last(where: { $0.separated && $0.link != nil })?.link }

        mutating func run(_ r: XNode, into segs: inout [InlineSegment], images: inout [TextBlock], link: String?,
                          tocStarted: inout Bool) {
            var style = runStyle(r.child(WordML.w, "rPr"))
            style.comments = openComments.sorted()
            if let change { if change.insert { style.suggestInsert = change.id } else { style.suggestDelete = change.id } }
            if change == nil { lastChangeKey = nil }
            let activeLink = link ?? fieldLink
            if let activeLink {
                style.link = activeLink
                // Link colour and underline belong to the link, not the text.
                style.underline = false
                style.color = nil
            }
            func add(_ s: String) {
                guard !inTOC, !s.isEmpty else { return }
                // Fields whose instruction is still being read show nothing.
                if let f = fieldStack.last, !f.separated { return }
                segs.append(InlineSegment(s, style))
            }
            for c in r.children {
                if c.ns == WordML.markupCompatibility && c.name == "AlternateContent" {
                    let pick = c.children.first { $0.descendant(WordML.drawingMain, "blip") != nil || $0.descendant(WordML.vml, "imagedata") != nil }
                    if change?.insert != false, let pick, let img = image(in: pick) { images.append(img) }
                    continue
                }
                guard c.ns == WordML.w else { continue }
                switch c.name {
                case "t": add(c.text)
                case "delText": if change?.insert == false { add(c.text) }
                case "tab", "ptab": add("\t")
                case "br":
                    let type = c.attr("type") ?? "textWrapping"
                    if type == "textWrapping" { add("\n") }
                case "cr": add("\n")
                case "noBreakHyphen": add("-")
                case "sym":
                    if let hex = c.attr("char"), let v = UInt32(hex, radix: 16) {
                        // Symbol-font code points (F0xx) map to their ASCII position.
                        let code = v >= 0xF000 && v <= 0xF0FF ? v - 0xF000 : v
                        if let u = Unicode.Scalar(code) { add(String(Character(u))) }
                    }
                case "fldChar":
                    switch c.attr("fldCharType") {
                    case "begin": fieldStack.append(Field())
                    case "separate":
                        if var f = fieldStack.popLast() {
                            f.separated = true
                            f.link = Self.hyperlinkTarget(f.instruction)
                            if f.isTOC && !inTOC {
                                inTOC = true
                                tocStarted = true
                            }
                            fieldStack.append(f)
                        }
                    case "end":
                        if let f = fieldStack.popLast(), f.isTOC {
                            inTOC = false
                            // A TOC field with no separate part still marks a contents block.
                            if !f.separated { tocStarted = true }
                        }
                    default: break
                    }
                case "instrText":
                    if !fieldStack.isEmpty { fieldStack[fieldStack.count - 1].instruction += c.text }
                case "drawing", "pict", "object":
                    // A picture inside a pending deletion is left out (Nib does not suggest blocks).
                    if !inTOC, change?.insert != false, let img = image(in: c) { images.append(img) }
                case "commentReference":
                    // A comment whose range end is missing ends at its reference.
                    if let wid = c.attr("id"), let id = wordComments.thread[wid], wordComments.parentWordID[id] == wid {
                        openComments.removeAll { $0 == id }
                    }
                default:
                    break // delText, footnote references, comment references, page markers
                }
            }
        }

        func runStyle(_ rpr: XNode?) -> InlineStyle {
            var s = InlineStyle()
            // Character style first, direct formatting on top.
            var layers: [XNode] = []
            if let id = rpr?.child(WordML.w, "rStyle")?.val {
                let chain = styles.chain(id)
                for (sid, st) in chain {
                    let l = sid.lowercased(), n = st.name.lowercased()
                    if l == WordML.StyleID.codeChar.lowercased() || n.contains("code") || n == "verbatim char"
                        || n == "html typewriter" || n == "html keyboard" {
                        s.code = true
                    }
                    if l == WordML.StyleID.equationChar.lowercased() { s.equation = true }
                }
                // Only the character style's own look; Hyperlink's blue underline is not text formatting.
                if !s.code && !s.equation {
                    layers += chain.reversed().compactMap { $0.id.lowercased() == "hyperlink" ? nil : $0.style.rPr }
                }
            }
            if let rpr { layers.append(rpr) }
            for l in layers { Self.apply(l, to: &s) }
            if s.code || s.equation {
                // Their font is the style's, not a choice.
                s.font = nil
            }
            return s
        }

        static func on(_ e: XNode?) -> Bool? {
            guard let e else { return nil }
            guard let v = e.val else { return true }
            return !(v == "0" || v == "false" || v == "off" || v == "none")
        }

        static func apply(_ rpr: XNode, to s: inout InlineStyle) {
            if let v = on(rpr.child(WordML.w, "b")) { s.bold = v }
            if let v = on(rpr.child(WordML.w, "i")) { s.italic = v }
            if let v = on(rpr.child(WordML.w, "strike")) ?? on(rpr.child(WordML.w, "dstrike")) { s.strike = v }
            if let u = rpr.child(WordML.w, "u") { s.underline = (u.val ?? "single") != "none" }
            if let f = rpr.child(WordML.w, "rFonts"), let name = f.attr("ascii") ?? f.attr("hAnsi"), !name.isEmpty {
                s.font = name
            }
            if let v = rpr.child(WordML.w, "sz")?.val.flatMap(Double.init), v > 0 { s.size = v / 2 }
            if let c = rpr.child(WordML.w, "color")?.val, c.lowercased() != "auto", let rgba = RGBA(hex: "#" + c) {
                s.color = rgba
            }
            if let h = rpr.child(WordML.w, "highlight")?.val {
                if h == "none" { s.highlight = nil }
                else if let named = WordML.highlightNames.first(where: { $0.name.lowercased() == h.lowercased() }) {
                    s.highlight = RGBA(hex: "#" + named.hex)
                }
            }
            if let fill = rpr.child(WordML.w, "shd")?.attr("fill"), fill.lowercased() != "auto",
               let rgba = RGBA(hex: "#" + fill), s.highlight == nil {
                s.highlight = rgba
            }
        }

        // MARK: Images

        mutating func image(in e: XNode) -> TextBlock? {
            guard images < 2000 else { return nil }
            let rid = e.descendant(WordML.drawingMain, "blip")?.attr("embed", prefix: "r")
                ?? e.descendant(WordML.vml, "imagedata")?.attr("id", prefix: "r")
            guard let rid, let rel = rels.byID[rid], !rel.external else { return nil }
            let path = Self.resolve(rel.target, folder: folder)
            guard let data = part(path), !data.isEmpty, UInt64(data.count) <= DocxImport.maxImageBytes,
                  imageBytes + UInt64(data.count) <= DocxImport.maxTotalImageBytes else { return nil }
            imageBytes += UInt64(data.count)
            let ext = (path as NSString).pathExtension.lowercased()
            guard let stored = storeImage(data, ext.isEmpty ? "png" : ext) else { return nil }
            images += 1
            let docPr = e.descendant(WordML.wordDrawing, "docPr")
            let alt = [docPr?.attr("descr"), docPr?.attr("title")].compactMap { $0 }.first { !$0.isEmpty }
            return TextBlock(type: .image, asset: stored.asset, pixelSize: stored.pixelSize, alt: alt)
        }

        static func resolve(_ target: String, folder: String) -> String {
            if target.hasPrefix("/") { return String(target.dropFirst()) }
            var parts = folder.split(separator: "/").map(String.init)
            for p in target.split(separator: "/") {
                if p == ".." { if !parts.isEmpty { parts.removeLast() } } else if p != "." { parts.append(String(p)) }
            }
            return parts.joined(separator: "/")
        }

        // MARK: Tables

        mutating func table(_ t: XNode, depth: Int) {
            let styleID = t.child(WordML.w, "tblPr")?.child(WordML.w, "tblStyle")?.val
            let rows = t.children(WordML.w, "tr")
            if styleID == "NibColumns", rows.count == 1 {
                var columns: [[TextBlock]] = []
                for tc in rows[0].children(WordML.w, "tc") {
                    var sub = self
                    sub.blocks = []
                    sub.body(tc, depth: depth + 1)
                    images = sub.images
                    imageBytes = sub.imageBytes
                    // A comment range that ends inside a column ends here too.
                    openComments = sub.openComments
                    columns.append(sub.blocks.map(Self.acceptedView))
                }
                blocks.append(TextBlock(type: .columns, columns: columns))
                return
            }
            var out: [[String]] = []
            var formats: [[TextCellFormat]] = []
            var cellImages: [TextBlock] = []
            for tr in rows {
                var row: [String] = []
                var rowFormats: [TextCellFormat] = []
                for tc in tr.children where tc.is(WordML.w, "tc") || tc.is(WordML.w, "sdt") {
                    let cell = tc.name == "sdt" ? (tc.child(WordML.w, "sdtContent")?.child(WordML.w, "tc") ?? tc) : tc
                    let props = cell.child(WordML.w, "tcPr")
                    let span = max(1, min(64, props?.child(WordML.w, "gridSpan")?.val.flatMap(Int.init) ?? 1))
                    let merged = props?.child(WordML.w, "vMerge").map { ($0.val ?? "continue") == "continue" } ?? false
                    if merged {
                        row.append("")
                        rowFormats.append(TextCellFormat())
                    } else {
                        let content = cellContent(cell, images: &cellImages)
                        row.append(content.text)
                        rowFormats.append(content.format)
                    }
                    row += Array(repeating: "", count: span - 1)
                    rowFormats += Array(repeating: TextCellFormat(), count: span - 1)
                    if row.count >= TextImportLimits.maxTableColumns { break }
                }
                if !row.isEmpty {
                    out.append(row)
                    formats.append(rowFormats)
                }
            }
            // A tiny file of one wide row and many short ones must not pad into millions of cells.
            out = TextImportLimits.capped(out)
            formats = TextImportLimits.capped(formats)
            let width = out.map(\.count).max() ?? 0
            guard width > 0 else { return }
            var table = TextBlock(type: .table, rows: out.map { $0 + Array(repeating: "", count: width - $0.count) })
            table.cellFormats = TextCellFormat.normalized(formats)
            // Column widths from the grid, when it has one positive width a column.
            let grid = t.child(WordML.w, "tblGrid")?.children(WordML.w, "gridCol").compactMap { $0.attr("w").flatMap(Double.init) } ?? []
            if grid.count == width, grid.allSatisfy({ $0 > 0 }), Set(grid).count > 1 {
                let sum = grid.reduce(0, +)
                // Three decimals: a width survives Word's whole twips on every round trip.
                // A sliver column (Word leaves them around merged cells) keeps a width above 0.
                table.columnWidths = grid.map { max(0.001, ($0 / sum * 1000).rounded() / 1000) }
            }
            // The header row repeats when the file marks the first row as one (`w:tblHeader`).
            let header = rows.first?.child(WordML.w, "trPr")?.child(WordML.w, "tblHeader")
            let repeats = header.map { Self.on($0) ?? true } ?? false
            if !repeats && out.count > 1 { table.repeatHeader = false }
            blocks.append(table)
            // A Nib table holds text only: pictures in its cells follow it.
            blocks += cellImages
        }

        /// A cell's paragraphs as one text (paragraphs joined by line breaks) with their runs, and the first
        /// paragraph's alignment. Pictures go to `images`; nested tables give their text.
        mutating func cellContent(_ tc: XNode, images cellImages: inout [TextBlock]) -> (text: String, format: TextCellFormat) {
            var paragraphs: [XNode] = []
            func walk(_ e: XNode, depth: Int) {
                guard depth < 32 else { return }
                for c in e.children where c.ns == WordML.w {
                    switch c.name {
                    case "p": paragraphs.append(c)
                    case "tbl", "tr", "tc", "sdt", "sdtContent", "customXml": walk(c, depth: depth + 1)
                    default: break
                    }
                }
            }
            walk(tc, depth: 0)
            var segments: [InlineSegment] = []
            var align: TextAlign?
            var lines: [[InlineSegment]] = []
            for (i, p) in paragraphs.enumerated() {
                var segs: [InlineSegment] = []
                var toc = false
                collect(p, into: &segs, images: &cellImages, link: nil, tocStarted: &toc)
                if i == 0 { align = paragraphFormat(p.child(WordML.w, "pPr"), isList: false).format.align }
                lines.append(segs)
            }
            while lines.count > 1, lines.last?.allSatisfy({ $0.text.isEmpty }) == true { lines.removeLast() }
            for (i, line) in lines.enumerated() {
                if i > 0 { segments.append(InlineSegment("\n")) }
                segments += line
            }
            let (text, runs) = InlineSegments.textAndRuns(Self.acceptedView(segments))
            // Left is a cell's own alignment: not stored.
            return (text, TextCellFormat(runs: runs, align: align == .left ? nil : align))
        }
    }
}

extension WordML {
    static let math = "http://schemas.openxmlformats.org/officeDocument/2006/math"
    static let markupCompatibility = "http://schemas.openxmlformats.org/markup-compatibility/2006"
    static let drawingMain = "http://schemas.openxmlformats.org/drawingml/2006/main"
    static let wordDrawing = "http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing"
    static let vml = "urn:schemas-microsoft-com:vml"
}
