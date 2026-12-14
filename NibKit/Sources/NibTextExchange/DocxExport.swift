import Foundation
import NibFormat

/// A text document as a Word file (.docx, WordprocessingML written directly, zipped with `ZipWriter`).
///
/// Kept: title, subtitle, headings, paragraphs and line breaks, bold, italic, underline, strikethrough, font family and size,
/// text colour, highlight, web links, alignment, line spacing, space before and after, paragraph indent, first-line
/// and hanging indents, bullet, numbered and check lists with nesting (each numbered list restarts at 1), quotes, code
/// blocks, dividers, tables (cells with their runs and alignment, column widths, the header row repeating on each
/// page), embedded images with alt text, the table of contents (a Word field),
/// page setup (paper, orientation, margins).
/// Approximated: inline code and equations (Nib character styles in a monospace or math font; Word sees text, not
/// OMML), code block language (dropped), toggles (a list with a triangle; collapsed state lost), columns (a borderless
/// one-row table, read back as columns), check items (a list with a box glyph; Word shows the box but cannot tick it).
/// Dropped: links to pages, notebooks and recordings (the text stays), images without data, unknown run attributes.
///
/// Seams for later: comments and suggested edits would add `word/comments.xml` and `w:ins`/`w:del` around runs
/// through `Package.add(part:)`; headers and footers go in `sectPr` (`Section`).
public enum DocxExport {
    public struct Image: Sendable {
        public var data: Data
        /// `png`, `jpeg`, `gif`, `tiff` or `heic` (the media part's extension).
        public var fileExtension: String
        public var pixelSize: Size?
        public init(data: Data, fileExtension: String, pixelSize: Size?) {
            self.data = data
            self.fileExtension = fileExtension
            self.pixelSize = pixelSize
        }
    }

    /// Paper (already turned for the orientation) and margins in points.
    public struct Section: Sendable, Hashable {
        public var paper: Size
        public var top, left, bottom, right: Double
        public init(paper: Size = .a4, top: Double = 72, left: Double = 72, bottom: Double = 72, right: Double = 72) {
            self.paper = paper
            self.top = top; self.left = left; self.bottom = bottom; self.right = right
        }
        /// The document's page setup (FORMAT.md section 11 `page`; absent is A4 portrait with one-inch margins).
        public init(_ page: TextPageFormat) {
            let m = page.resolvedMargins
            self.init(paper: page.paperSize, top: m.top, left: m.left, bottom: m.bottom, right: m.right)
        }
        public var isLandscape: Bool { paper.w > paper.h }
        public var bodyWidth: Double { max(36, paper.w - left - right) }
    }

    /// `section` overrides the document's own page setup.
    public static func docx(from document: TextDocument, section: Section? = nil,
                            image: (TextBlock) -> Image? = { _ in nil }) -> Data {
        withoutActuallyEscaping(image) { image in
            var writer = Writer(section: section ?? Section(document.page), image: image)
            writer.review = Review(document)
            let body = writer.blocks(document.blocks)
            return writer.package(body: body, title: document.title)
        }
    }

    struct Writer {
        let section: Section
        let image: (TextBlock) -> Image?
        var relationships: [(id: String, type: String, target: String, external: Bool)] = []
        var media: [(path: String, data: Data)] = []
        var numbering = Numbering()
        var drawingID = 0
        var linkIDs: [String: String] = [:]
        /// Comments and tracked changes (DocxReview.swift).
        var review = Review(TextDocument(blocks: []))

        init(section: Section, image: @escaping (TextBlock) -> Image?) {
            self.section = section
            self.image = image
            relationships = [("rId1", WordML.stylesType, "styles.xml", false),
                             ("rId2", WordML.numberingType, "numbering.xml", false),
                             ("rId3", WordML.settingsType, "settings.xml", false)]
        }

        mutating func relationship(type: String, target: String, external: Bool) -> String {
            let id = "rId\(relationships.count + 1)"
            relationships.append((id, type, target, external))
            return id
        }

        // MARK: Blocks

        mutating func blocks(_ blocks: [TextBlock], width: Double? = nil) -> String {
            var out = ""
            // Obsidian frontmatter is the note's properties, not its text: Word leaves it out.
            for block in blocks where !ObsidianSyntax.isFrontmatter(block) {
                numbering.advance(for: block)
                if width == nil { review.enter(block.id) }
                out += self.block(block, width: width ?? section.bodyWidth, all: blocks)
            }
            // Comments still open at the end close in the last paragraph's place (after the body's last block).
            if width == nil, !review.open.isEmpty {
                // After a table or picture there is no paragraph to close in: a last one holds the ends.
                out = out.hasSuffix("</w:p>") ? String(out.dropLast(6)) + review.closeAll() + "</w:p>"
                    : out + "<w:p>" + review.closeAll() + "</w:p>"
            }
            return out
        }

        mutating func block(_ b: TextBlock, width: Double, all: [TextBlock]) -> String {
            switch b.type {
            case .title: return paragraph(b, style: WordML.StyleID.title)
            case .subtitle: return paragraph(b, style: WordML.StyleID.subtitle)
            case .heading1, .heading2, .heading3:
                return paragraph(b, style: WordML.StyleID.heading[(b.type.headingLevel ?? 1) - 1])
            case .quote: return paragraph(b, style: WordML.StyleID.quote, border: Self.quoteBorder)
            case .code: return paragraph(b, style: WordML.StyleID.code, plain: true)
            case .equation: return paragraph(b, style: WordML.StyleID.equation, plain: true)
            case .bullet, .number, .check, .toggle:
                return paragraph(b, style: WordML.StyleID.listParagraph, list: numbering.numID(for: b))
            case .pageBreak:
                return "<w:p><w:r><w:br w:type=\"page\"/></w:r></w:p>"
            case .divider:
                // The border repeats the style's: Apple's DOCX reader draws only direct paragraph borders.
                return "<w:p><w:pPr><w:pStyle w:val=\"\(WordML.StyleID.divider)\"/>\(Self.dividerBorder)</w:pPr></w:p>"
            case .table:
                // Each cell: one paragraph a line, with the cell's runs and alignment.
                let rows = b.rows ?? []
                let cells = rows.enumerated().map { r, row in row.enumerated().map { c, text in
                    cellParagraphs(text, format: b.cellFormat(row: r, column: c))
                } }
                let columns = rows.map(\.count).max() ?? 0
                let weights = b.columnWidths.flatMap { $0.count == columns ? $0 : nil }
                return table(cells, width: width, borders: true, weights: weights,
                             repeatHeader: b.repeatHeader != false && rows.count > 1)
            case .image:
                return imageParagraph(b, width: width)
            case .toc:
                return toc(all)
            case .columns:
                let cols = b.columns ?? []
                guard !cols.isEmpty else { return "" }
                let colWidth = width / Double(cols.count)
                var saved = numbering
                let cells = cols.map { col -> String in
                    numbering = saved
                    let xml = blocks(col, width: colWidth)
                    saved = numbering
                    return xml
                }
                numbering = saved
                return table([cells], width: width, borders: false)
            default:
                return paragraph(b, style: nil)
            }
        }

        /// A cell's text as paragraphs (one a line), each with the runs that fall on it and the cell's alignment.
        mutating func cellParagraphs(_ text: String, format: TextCellFormat) -> String {
            var out = ""
            var start = 0
            for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
                let length = line.utf16.count
                let runs = format.runs.compactMap { run -> TextRun? in
                    let lo = max(run.start, start), hi = min(run.start + run.length, start + length)
                    guard hi > lo else { return nil }
                    var r = run
                    r.start = lo - start
                    r.length = hi - lo
                    return r
                }
                out += paragraph(TextBlock(type: .paragraph, text: String(line), runs: runs,
                                           paragraphFormat: TextParagraphFormat(align: format.align)), style: nil)
                start += length + 1
            }
            return out
        }

        static let quoteBorder = "<w:pBdr><w:left w:val=\"single\" w:sz=\"18\" w:space=\"8\" w:color=\"BFBFBF\"/></w:pBdr>"
        static let dividerBorder = "<w:pBdr><w:bottom w:val=\"single\" w:sz=\"6\" w:space=\"1\" w:color=\"BFBFBF\"/></w:pBdr>"

        mutating func paragraph(_ b: TextBlock, style: String?, list: (num: Int, level: Int)? = nil,
                                plain: Bool = false, border: String? = nil) -> String {
            var ppr = ""
            if let style { ppr += "<w:pStyle w:val=\"\(style)\"/>" }
            if let list {
                ppr += "<w:numPr><w:ilvl w:val=\"\(list.level)\"/><w:numId w:val=\"\(list.num)\"/></w:numPr>"
            }
            if let border { ppr += border }
            let f = b.paragraphFormat
            var spacing = ""
            if let v = f.spaceBefore { spacing += " w:before=\"\(WordML.twips(v))\"" }
            if let v = f.spaceAfter { spacing += " w:after=\"\(WordML.twips(v))\"" }
            if let v = f.lineSpacing { spacing += " w:line=\"\(Int((v * 240).rounded()))\" w:lineRule=\"auto\"" }
            if !spacing.isEmpty { ppr += "<w:spacing\(spacing)/>" }
            // Indents: list items take theirs from the numbering; other blocks 28 pt a level.
            let base = list == nil ? Double(b.indent) * 28 : 0
            let first = f.firstLineIndent ?? 0, hanging = f.hangingIndent ?? 0
            if base > 0 || first > 0 || hanging > 0 {
                let left = base + hanging + (list.map { Double($0.level + 1) * 28 } ?? 0)
                var ind = " w:left=\"\(WordML.twips(left))\""
                if first > hanging { ind += " w:firstLine=\"\(WordML.twips(first - hanging))\"" }
                else if hanging > first { ind += " w:hanging=\"\(WordML.twips(hanging - first))\"" }
                ppr += "<w:ind\(ind)/>"
            }
            if let align = f.align {
                switch align {
                case .center: ppr += "<w:jc w:val=\"center\"/>"
                case .right: ppr += "<w:jc w:val=\"right\"/>"
                case .justified: ppr += "<w:jc w:val=\"both\"/>"
                case .left: ppr += "<w:jc w:val=\"left\"/>"
                default: break
                }
            }
            // Plain blocks (code, equations) keep only their review marks: comments and suggestions.
            let segments = plain ? InlineSegments.segments(text: b.text, runs: b.runs).map { seg in
                var style = InlineStyle.plain
                style.comments = seg.style.comments
                style.suggestInsert = seg.style.suggestInsert
                style.suggestDelete = seg.style.suggestDelete
                return InlineSegment(seg.text, style)
            } : InlineSegments.segments(text: b.text, runs: b.runs)
            return "<w:p>" + (ppr.isEmpty ? "" : "<w:pPr>\(ppr)</w:pPr>") + runs(segments) + "</w:p>"
        }

        mutating func runs(_ segments: [InlineSegment]) -> String {
            var out = ""
            var openLink: String?
            for (i, seg) in segments.enumerated() {
                let starts = review.starts(seg.style.comments)
                if !starts.isEmpty {
                    if openLink != nil { out += "</w:hyperlink>"; openLink = nil }
                    out += starts
                }
                if seg.style.link != openLink {
                    if openLink != nil { out += "</w:hyperlink>" }
                    openLink = seg.style.link
                    if let url = openLink {
                        let id: String
                        if let existing = linkIDs[url] { id = existing } else {
                            id = relationship(type: WordML.hyperlinkType, target: url, external: true)
                            linkIDs[url] = id
                        }
                        out += "<w:hyperlink r:id=\"\(id)\" w:history=\"1\">"
                    }
                }
                if let id = seg.style.suggestDelete {
                    out += review.change("del", id) + run(seg.text, seg.style, deleted: true) + "</w:del>"
                } else if let id = seg.style.suggestInsert {
                    out += review.change("ins", id) + run(seg.text, seg.style) + "</w:ins>"
                } else {
                    out += run(seg.text, seg.style)
                }
                let ends = review.ends(after: seg.style.comments, later: segments[(i + 1)...].map(\.style.comments))
                if !ends.isEmpty {
                    if openLink != nil { out += "</w:hyperlink>"; openLink = nil }
                    out += ends
                }
            }
            if openLink != nil { out += "</w:hyperlink>" }
            return out
        }

        func run(_ text: String, _ s: InlineStyle, deleted: Bool = false) -> String {
            var rpr = ""
            if s.code { rpr += "<w:rStyle w:val=\"\(WordML.StyleID.codeChar)\"/>" }
            else if s.equation { rpr += "<w:rStyle w:val=\"\(WordML.StyleID.equationChar)\"/>" }
            else if s.link != nil { rpr += "<w:rStyle w:val=\"\(WordML.StyleID.hyperlink)\"/>" }
            if let font = s.font {
                let f = WordML.escape(font)
                rpr += "<w:rFonts w:ascii=\"\(f)\" w:hAnsi=\"\(f)\" w:cs=\"\(f)\" w:eastAsia=\"\(f)\"/>"
            }
            if s.bold { rpr += "<w:b/><w:bCs/>" }
            if s.italic { rpr += "<w:i/><w:iCs/>" }
            if s.strike { rpr += "<w:strike/>" }
            if let c = s.color, let hex = Self.rgb(c) { rpr += "<w:color w:val=\"\(hex)\"/>" }
            if let size = s.size {
                let half = max(2, min(3276, Int((size * 2).rounded())))
                rpr += "<w:sz w:val=\"\(half)\"/><w:szCs w:val=\"\(half)\"/>"
            }
            var shade: String?
            if let h = s.highlight, let hex = Self.rgb(h) {
                if let named = WordML.highlightNames.first(where: { $0.hex == hex }) {
                    rpr += "<w:highlight w:val=\"\(named.name)\"/>"
                } else {
                    shade = hex
                }
            }
            if s.underline { rpr += "<w:u w:val=\"single\"/>" }
            if let shade { rpr += "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"\(shade)\"/>" }
            let head = "<w:r>" + (rpr.isEmpty ? "" : "<w:rPr>\(rpr)</w:rPr>")
            var body = ""
            var pending = ""
            func flush() {
                let tag = deleted ? "w:delText" : "w:t"
                if !pending.isEmpty { body += "<\(tag) xml:space=\"preserve\">\(WordML.escape(pending))</\(tag)>" }
                pending = ""
            }
            for c in text {
                switch c {
                case "\n", "\r\n", "\u{2028}": flush(); body += "<w:br/>"
                case "\t": flush(); body += "<w:tab/>"
                default: pending.append(c)
                }
            }
            flush()
            return head + body + "</w:r>"
        }

        static func rgb(_ c: RGBA) -> String? {
            guard c.isValid else { return nil }
            return String(c.hex.dropFirst().prefix(6))
        }

        /// `weights`: the columns' relative widths (`TextBlock.columnWidths`), equal when nil. `repeatHeader`: the first
        /// row is a header row Word repeats on each page (`w:tblHeader`).
        mutating func table(_ rows: [[String]], width: Double, borders: Bool, weights: [Double]? = nil,
                            repeatHeader: Bool = false) -> String {
            let columns = rows.map(\.count).max() ?? 0
            guard columns > 0 else { return "" }
            let total = WordML.twips(width)
            let colTwips: [Int]
            if let weights, weights.count == columns, weights.allSatisfy({ $0 > 0 }) {
                // Each weight over the largest first: huge stored weights never overflow to inf.
                let top = weights.max() ?? 1
                let scaled = weights.map { $0 / top }
                let sum = scaled.reduce(0, +)
                colTwips = scaled.map { max(1, Int((Double(total) * ($0 / sum)).rounded())) }
            } else {
                colTwips = Array(repeating: max(1, total / columns), count: columns)
            }
            var x = "<w:tbl><w:tblPr>"
            if !borders { x += "<w:tblStyle w:val=\"NibColumns\"/>" }
            x += "<w:tblW w:w=\"\(colTwips.reduce(0, +))\" w:type=\"dxa\"/>"
            let line = borders ? "w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"BFBFBF\"" : "w:val=\"nil\""
            x += "<w:tblBorders>" + ["top", "left", "bottom", "right", "insideH", "insideV"].map { "<w:\($0) \(line)/>" }.joined()
                + "</w:tblBorders><w:tblLayout w:type=\"fixed\"/>"
            x += "<w:tblCellMar><w:top w:w=\"60\" w:type=\"dxa\"/><w:left w:w=\"100\" w:type=\"dxa\"/>"
                + "<w:bottom w:w=\"60\" w:type=\"dxa\"/><w:right w:w=\"100\" w:type=\"dxa\"/></w:tblCellMar>"
            x += "<w:tblLook w:val=\"0000\" w:firstRow=\"0\" w:lastRow=\"0\" w:firstColumn=\"0\" w:lastColumn=\"0\" w:noHBand=\"1\" w:noVBand=\"1\"/>"
            x += "</w:tblPr><w:tblGrid>" + colTwips.map { "<w:gridCol w:w=\"\($0)\"/>" }.joined() + "</w:tblGrid>"
            for (r, row) in rows.enumerated() {
                x += "<w:tr><w:trPr><w:cantSplit/>" + (r == 0 && repeatHeader ? "<w:tblHeader/>" : "") + "</w:trPr>"
                for i in 0..<columns {
                    let content = i < row.count ? row[i] : ""
                    // Every cell holds at least one paragraph.
                    x += "<w:tc><w:tcPr><w:tcW w:w=\"\(colTwips[i])\" w:type=\"dxa\"/></w:tcPr>"
                        + (content.contains("<w:p>") || content.contains("<w:p ") ? content : "<w:p/>") + "</w:tc>"
                }
                x += "</w:tr>"
            }
            return x + "</w:tbl>"
        }

        mutating func imageParagraph(_ b: TextBlock, width maxWidth: Double) -> String {
            guard let img = image(b), !img.data.isEmpty else { return "" }
            let ext = img.fileExtension.lowercased() == "jpg" ? "jpeg" : img.fileExtension.lowercased()
            let name = "image\(media.count + 1).\(ext)"
            media.append(("word/media/" + name, img.data))
            let rid = relationship(type: WordML.imageType, target: "media/" + name, external: false)
            let px = img.pixelSize ?? b.pixelSize ?? Size(w: 400, h: 300)
            // Pixels at 96 per inch, no wider than the column.
            var w = max(1, px.w) * 0.75, h = max(1, px.h) * 0.75
            if w > maxWidth { h *= maxWidth / w; w = maxWidth }
            drawingID += 1
            let alt = WordML.escape(b.alt ?? "")
            let cx = WordML.emu(w), cy = WordML.emu(h)
            var ppr = ""
            if let align = b.paragraphFormat.align, align == .center || align == .right {
                ppr = "<w:pPr><w:jc w:val=\"\(align == .center ? "center" : "right")\"/></w:pPr>"
            }
            return "<w:p>\(ppr)<w:r><w:drawing><wp:inline distT=\"0\" distB=\"0\" distL=\"0\" distR=\"0\">"
                + "<wp:extent cx=\"\(cx)\" cy=\"\(cy)\"/><wp:docPr id=\"\(drawingID)\" name=\"Picture \(drawingID)\" descr=\"\(alt)\"/>"
                + "<wp:cNvGraphicFramePr><a:graphicFrameLocks noChangeAspect=\"1\"/></wp:cNvGraphicFramePr>"
                + "<a:graphic><a:graphicData uri=\"http://schemas.openxmlformats.org/drawingml/2006/picture\">"
                + "<pic:pic><pic:nvPicPr><pic:cNvPr id=\"\(drawingID)\" name=\"\(name)\" descr=\"\(alt)\"/><pic:cNvPicPr/></pic:nvPicPr>"
                + "<pic:blipFill><a:blip r:embed=\"\(rid)\"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>"
                + "<pic:spPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"\(cx)\" cy=\"\(cy)\"/></a:xfrm>"
                + "<a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></pic:spPr></pic:pic></a:graphicData></a:graphic>"
                + "</wp:inline></w:drawing></w:r></w:p>"
        }

        /// A Word table of contents field, its shown result filled with the document's headings.
        mutating func toc(_ all: [TextBlock]) -> String {
            let headings = all.filter { $0.type.headingLevel != nil && !$0.text.isEmpty }
            var x = "<w:p><w:pPr><w:pStyle w:val=\"TOC1\"/></w:pPr><w:r><w:fldChar w:fldCharType=\"begin\"/></w:r>"
                + "<w:r><w:instrText xml:space=\"preserve\"> TOC \\o \"1-3\" \\h \\z \\u </w:instrText></w:r>"
                + "<w:r><w:fldChar w:fldCharType=\"separate\"/></w:r>"
            if headings.isEmpty {
                x += "<w:r><w:fldChar w:fldCharType=\"end\"/></w:r></w:p>"
                return x
            }
            for (i, h) in headings.enumerated() {
                if i > 0 { x += "<w:p><w:pPr><w:pStyle w:val=\"TOC\(h.type.headingLevel ?? 1)\"/></w:pPr>" }
                x += run(h.text, .plain)
                if i == headings.count - 1 { x += "<w:r><w:fldChar w:fldCharType=\"end\"/></w:r>" }
                x += "</w:p>"
            }
            return x
        }

        // MARK: Package

        func package(body: String, title: String) -> Data {
            var zip = ZipWriter()
            let sec = section
            let orient = sec.isLandscape ? " w:orient=\"landscape\"" : ""
            let sectPr = "<w:sectPr><w:pgSz w:w=\"\(WordML.twips(sec.paper.w))\" w:h=\"\(WordML.twips(sec.paper.h))\"\(orient)/>"
                + "<w:pgMar w:top=\"\(WordML.twips(sec.top))\" w:right=\"\(WordML.twips(sec.right))\" w:bottom=\"\(WordML.twips(sec.bottom))\""
                + " w:left=\"\(WordML.twips(sec.left))\" w:header=\"720\" w:footer=\"720\" w:gutter=\"0\"/></w:sectPr>"
            let document = Self.xmlHead + "<w:document xmlns:w=\"\(WordML.w)\" xmlns:r=\"\(WordML.r)\""
                + " xmlns:wp=\"http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing\""
                + " xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\""
                + " xmlns:pic=\"http://schemas.openxmlformats.org/drawingml/2006/picture\">"
                + "<w:body>\(body)\(sectPr)</w:body></w:document>"
            var types = Self.xmlHead + "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">"
                + "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>"
                + "<Default Extension=\"xml\" ContentType=\"application/xml\"/>"
            for ext in Set(media.map { ($0.path as NSString).pathExtension }).sorted() {
                types += "<Default Extension=\"\(ext)\" ContentType=\"image/\(ext)\"/>"
            }
            types += "<Override PartName=\"/word/document.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml\"/>"
                + "<Override PartName=\"/word/styles.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml\"/>"
                + "<Override PartName=\"/word/numbering.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.numbering+xml\"/>"
                + "<Override PartName=\"/word/settings.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.settings+xml\"/>"
                + "<Override PartName=\"/docProps/core.xml\" ContentType=\"application/vnd.openxmlformats-package.core-properties+xml\"/>"
                + review.contentTypes
                + "</Types>"
            zip.add("[Content_Types].xml", types)
            zip.add("_rels/.rels", Self.xmlHead + "<Relationships xmlns=\"\(WordML.relsNS)\">"
                    + "<Relationship Id=\"rId1\" Type=\"\(WordML.officeDocumentType)\" Target=\"word/document.xml\"/>"
                    + "<Relationship Id=\"rId2\" Type=\"\(WordML.corePropertiesType)\" Target=\"docProps/core.xml\"/>"
                    + "</Relationships>")
            zip.add("docProps/core.xml", Self.xmlHead + "<cp:coreProperties"
                    + " xmlns:cp=\"http://schemas.openxmlformats.org/package/2006/metadata/core-properties\""
                    + " xmlns:dc=\"http://purl.org/dc/elements/1.1/\"><dc:title>\(WordML.escape(title))</dc:title>"
                    + "</cp:coreProperties>")
            zip.add("word/document.xml", document)
            var rels = Self.xmlHead + "<Relationships xmlns=\"\(WordML.relsNS)\">"
            var all = relationships
            for (type, target) in review.relationships { all.append(("rId\(all.count + 1)", type, target, false)) }
            for r in all {
                rels += "<Relationship Id=\"\(r.id)\" Type=\"\(r.type)\" Target=\"\(WordML.escape(r.target))\""
                    + (r.external ? " TargetMode=\"External\"" : "") + "/>"
            }
            zip.add("word/_rels/document.xml.rels", rels + "</Relationships>")
            zip.add("word/styles.xml", DocxStyles.styles)
            for (path, xml) in review.parts { zip.add(path, xml) }
            zip.add("word/numbering.xml", numbering.xml())
            zip.add("word/settings.xml", Self.xmlHead + "<w:settings xmlns:w=\"\(WordML.w)\"><w:defaultTabStop w:val=\"720\"/>"
                    + "<w:compat><w:compatSetting w:name=\"compatibilityMode\" w:uri=\"http://schemas.microsoft.com/office/word\" w:val=\"15\"/></w:compat>"
                    + "</w:settings>")
            for m in media { zip.add(m.path, m.data, method: .store) }
            return zip.finish()
        }

        static let xmlHead = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
    }

    /// List numbering: fixed `num`s for bullets, boxes and toggles; a new `num` for each numbered list and level.
    struct Numbering {
        var numbered: [(id: Int, level: Int)] = []  // one per numbered list and level
        /// The current numbered list's `num` at each level.
        var current: [Int: Int] = [:]
        var nextID = WordML.ListKind.allCases.count + 1

        mutating func advance(for b: TextBlock) {
            guard b.type.isListItem else {
                // A paragraph nested in a list keeps the list going.
                if !(b.type == .paragraph && b.indent > 0) { current.removeAll() }
                return
            }
            // A new item at a level ends the lists nested below it, and a non-numbered item ends its level's list.
            current = current.filter { $0.key < b.indent || ($0.key == b.indent && b.type == .number) }
        }

        mutating func numID(for b: TextBlock) -> (num: Int, level: Int) {
            let level = min(8, max(0, b.indent))
            switch b.type {
            case .number:
                if let id = current[level] { return (id, level) }
                let id = nextID
                nextID += 1
                current[level] = id
                numbered.append((id, level))
                return (id, level)
            case .check: return (b.checked == true ? WordML.ListKind.checkedBox.rawValue : WordML.ListKind.uncheckedBox.rawValue, level)
            case .toggle: return (WordML.ListKind.toggle.rawValue, level)
            default: return (WordML.ListKind.bullet.rawValue, level)
            }
        }

        func xml() -> String {
            // One abstract definition per numbered list (its own `nsid`), so each starts at 1; Apple's DOCX reader
            // ignores `lvlOverride`/`startOverride`, Word honours both ways.
            func abstract(_ id: Int, _ text: (Int) -> String, format: String) -> String {
                var x = "<w:abstractNum w:abstractNumId=\"\(id)\"><w:nsid w:val=\"\(String(format: "%08X", 0x4E1B_0000 + id))\"/>"
                    + "<w:multiLevelType w:val=\"hybridMultilevel\"/>"
                for l in 0..<9 {
                    x += "<w:lvl w:ilvl=\"\(l)\"><w:start w:val=\"1\"/><w:numFmt w:val=\"\(format)\"/>"
                        + "<w:lvlText w:val=\"\(text(l))\"/><w:lvlJc w:val=\"left\"/>"
                        + "<w:pPr><w:ind w:left=\"\(WordML.twips(Double(l + 1) * 28))\" w:hanging=\"\(WordML.twips(18))\"/></w:pPr></w:lvl>"
                }
                return x + "</w:abstractNum>"
            }
            let decimal: (Int) -> String = { "%\($0 + 1)." }
            var x = DocxExport.Writer.xmlHead + "<w:numbering xmlns:w=\"\(WordML.w)\">"
            x += abstract(WordML.ListKind.bullet.rawValue, { ["\u{2022}", "\u{25E6}", "\u{25AA}"][$0 % 3] }, format: "bullet")
            x += abstract(WordML.ListKind.number.rawValue, decimal, format: "decimal")
            x += abstract(WordML.ListKind.uncheckedBox.rawValue, { _ in "\u{2610}" }, format: "bullet")
            x += abstract(WordML.ListKind.checkedBox.rawValue, { _ in "\u{2612}" }, format: "bullet")
            x += abstract(WordML.ListKind.toggle.rawValue, { _ in "\u{25B8}" }, format: "bullet")
            for n in numbered { x += abstract(n.id, decimal, format: "decimal") }
            for kind in WordML.ListKind.allCases {
                x += "<w:num w:numId=\"\(kind.rawValue)\"><w:abstractNumId w:val=\"\(kind.rawValue)\"/></w:num>"
            }
            for n in numbered {
                x += "<w:num w:numId=\"\(n.id)\"><w:abstractNumId w:val=\"\(n.id)\"/></w:num>"
            }
            return x + "</w:numbering>"
        }
    }
}

/// `word/styles.xml`: Nib's block types as Word styles, sized like the editor (TextLayoutStyle).
enum DocxStyles {
    static func pstyle(_ id: String, _ name: String, basedOn: String? = "Normal", next: String? = "Normal",
                       ppr: String = "", rpr: String = "", outline: Int? = nil) -> String {
        var x = "<w:style w:type=\"paragraph\" w:styleId=\"\(id)\"><w:name w:val=\"\(name)\"/>"
        if let basedOn { x += "<w:basedOn w:val=\"\(basedOn)\"/>" }
        if let next { x += "<w:next w:val=\"\(next)\"/>" }
        x += "<w:qFormat/>"
        var p = ppr
        if let outline { p += "<w:outlineLvl w:val=\"\(outline)\"/>" }
        if !p.isEmpty { x += "<w:pPr>\(p)</w:pPr>" }
        if !rpr.isEmpty { x += "<w:rPr>\(rpr)</w:rPr>" }
        return x + "</w:style>"
    }

    static func sz(_ pt: Double) -> String { "<w:sz w:val=\"\(Int(pt * 2))\"/><w:szCs w:val=\"\(Int(pt * 2))\"/>" }
    static func spacing(_ before: Double, _ after: Double, line: Double = 1) -> String {
        "<w:spacing w:before=\"\(WordML.twips(before))\" w:after=\"\(WordML.twips(after))\" w:line=\"\(Int(line * 240))\" w:lineRule=\"auto\"/>"
    }
    static let mono = "<w:rFonts w:ascii=\"Menlo\" w:hAnsi=\"Menlo\" w:cs=\"Courier New\" w:eastAsia=\"Menlo\"/>"

    static let styles: String = {
        var x = DocxExport.Writer.xmlHead + "<w:styles xmlns:w=\"\(WordML.w)\">"
        x += "<w:docDefaults><w:rPrDefault><w:rPr>\(sz(17))<w:lang w:val=\"en-US\"/></w:rPr></w:rPrDefault>"
            + "<w:pPrDefault><w:pPr>\(spacing(0, 6, line: 1.15))</w:pPr></w:pPrDefault></w:docDefaults>"
        x += "<w:style w:type=\"paragraph\" w:default=\"1\" w:styleId=\"Normal\"><w:name w:val=\"Normal\"/><w:qFormat/></w:style>"
        x += "<w:style w:type=\"character\" w:default=\"1\" w:styleId=\"DefaultParagraphFont\"><w:name w:val=\"Default Paragraph Font\"/><w:uiPriority w:val=\"1\"/><w:semiHidden/></w:style>"
        x += pstyle("Title", "Title", ppr: "<w:keepNext/>" + spacing(0, 11), rpr: "<w:b/><w:bCs/>" + sz(37))
        x += pstyle("Subtitle", "Subtitle", ppr: "<w:keepNext/>" + spacing(0, 11), rpr: "<w:color w:val=\"6B6B73\"/>" + sz(22))
        x += pstyle("Heading1", "heading 1", ppr: "<w:keepNext/>" + spacing(18, 6), rpr: "<w:b/><w:bCs/>" + sz(32), outline: 0)
        x += pstyle("Heading2", "heading 2", ppr: "<w:keepNext/>" + spacing(12, 4), rpr: "<w:b/><w:bCs/>" + sz(24), outline: 1)
        x += pstyle("Heading3", "heading 3", ppr: "<w:keepNext/>" + spacing(12, 4), rpr: "<w:b/><w:bCs/>" + sz(20), outline: 2)
        x += pstyle("Quote", "Quote", ppr: "<w:pBdr><w:left w:val=\"single\" w:sz=\"18\" w:space=\"8\" w:color=\"BFBFBF\"/></w:pBdr>"
                    + spacing(0, 6, line: 1.15) + "<w:ind w:left=\"\(WordML.twips(18))\"/>", rpr: "<w:color w:val=\"595959\"/>")
        x += pstyle("NibCode", "Code", ppr: "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"F2F2F2\"/>" + spacing(8, 8)
                    + "<w:ind w:left=\"\(WordML.twips(14))\" w:right=\"\(WordML.twips(14))\"/>", rpr: mono + sz(15))
        x += pstyle("NibEquation", "Equation", ppr: spacing(8, 8) + "<w:jc w:val=\"center\"/>",
                    rpr: "<w:rFonts w:ascii=\"Cambria Math\" w:hAnsi=\"Cambria Math\"/>" + sz(15))
        x += pstyle("NibDivider", "Divider", ppr: "<w:pBdr><w:bottom w:val=\"single\" w:sz=\"6\" w:space=\"1\" w:color=\"BFBFBF\"/></w:pBdr>"
                    + spacing(6, 12, line: 0.5))
        x += pstyle("ListParagraph", "List Paragraph", ppr: "<w:contextualSpacing/>")
        for l in 1...3 {
            x += pstyle("TOC\(l)", "toc \(l)", ppr: "<w:ind w:left=\"\(WordML.twips(Double(l - 1) * 14))\"/>" + spacing(0, 4))
        }
        x += "<w:style w:type=\"character\" w:styleId=\"NibCodeChar\"><w:name w:val=\"Inline Code\"/><w:rPr>\(mono)"
            + "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"F2F2F2\"/></w:rPr></w:style>"
        x += "<w:style w:type=\"character\" w:styleId=\"NibEquationChar\"><w:name w:val=\"Inline Equation\"/>"
            + "<w:rPr><w:rFonts w:ascii=\"Cambria Math\" w:hAnsi=\"Cambria Math\"/><w:i/></w:rPr></w:style>"
        x += "<w:style w:type=\"character\" w:styleId=\"Hyperlink\"><w:name w:val=\"Hyperlink\"/>"
            + "<w:rPr><w:color w:val=\"0563C1\"/><w:u w:val=\"single\"/></w:rPr></w:style>"
        x += "<w:style w:type=\"table\" w:default=\"1\" w:styleId=\"TableNormal\"><w:name w:val=\"Normal Table\"/>"
            + "<w:tblPr><w:tblInd w:w=\"0\" w:type=\"dxa\"/><w:tblCellMar><w:top w:w=\"0\" w:type=\"dxa\"/><w:left w:w=\"108\" w:type=\"dxa\"/>"
            + "<w:bottom w:w=\"0\" w:type=\"dxa\"/><w:right w:w=\"108\" w:type=\"dxa\"/></w:tblCellMar></w:tblPr></w:style>"
        x += "<w:style w:type=\"table\" w:styleId=\"NibColumns\"><w:name w:val=\"Nib Columns\"/><w:basedOn w:val=\"TableNormal\"/></w:style>"
        return x + "</w:styles>"
    }()
}
