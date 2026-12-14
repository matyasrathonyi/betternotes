import CoreGraphics
import CoreText
import Foundation
import NibFormat

/// Generated documents for the paginator tests and the editor's page view checks (`-NibTextSample`). Deterministic:
/// no UUIDs, no randomness beyond a fixed-seed LCG.
public enum TextSamples {
    struct LCG {
        var state: UInt64
        mutating func next(_ n: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % UInt64(n))
        }
    }

    static let words = """
    lorem ipsum dolor sit amet consectetur adipiscing elit sed do eiusmod tempor incididunt ut labore et dolore \
    magna aliqua enim ad minim veniam quis nostrud exercitation ullamco laboris nisi aliquip ex ea commodo \
    consequat duis aute irure in reprehenderit voluptate velit esse cillum fugiat nulla pariatur excepteur sint \
    occaecat cupidatat non proident sunt culpa qui officia deserunt mollit anim id est laborum page layout table \
    paragraph heading margin column printer notebook pencil document chapter
    """.split(separator: " ").map(String.init)

    static func sentence(_ r: inout LCG, words count: Int) -> String {
        var out: [String] = []
        for i in 0..<count { out.append(words[r.next(words.count)]) ; if i == 0 { out[0] = out[0].capitalized } }
        return out.joined(separator: " ") + "."
    }

    static func paragraph(_ r: inout LCG, sentences: Int) -> String {
        (0..<sentences).map { _ in sentence(&r, words: 6 + r.next(10)) }.joined(separator: " ")
    }

    /// A few runs of every inline style over `text`.
    static func runs(for text: String, _ r: inout LCG) -> [TextRun] {
        let n = text.utf16.count
        guard n > 40 else { return [] }
        let red = RGBA(hex: "#C0392B")!
        return [
            TextRun(start: 0, length: 5, bold: true),
            TextRun(start: 10, length: 8, italic: true),
            TextRun(start: 20, length: 6, underline: true),
            TextRun(start: 28, length: 5, strike: true),
            TextRun(start: n - 12, length: 10, rgba: red),
        ]
    }

    static func block(_ id: inout Int, _ type: TextBlockType, _ text: String = "", runs: [TextRun] = [], indent: Int = 0,
                      checked: Bool? = nil, rows: [[String]]? = nil, asset: String? = nil, pixelSize: Size? = nil,
                      columns: [[TextBlock]]? = nil) -> TextBlock {
        id += 1
        return TextBlock(id: String(format: "b%05d", id), type: type, text: text, runs: runs, indent: indent, checked: checked,
                         rows: rows, asset: asset, pixelSize: pixelSize, alt: asset.map { "Image \($0)" }, columns: columns)
    }

    /// About 60 A4 pages: 15 sections of headings, paragraphs with inline styles, nested lists, checklists, quotes, code,
    /// 5 tables (one long enough to split by rows), 10 images (one taller than a page) and dividers.
    public static func sixtyPages() -> TextDocument {
        var r = LCG(state: 42)
        var id = 0
        var b: [TextBlock] = [block(&id, .title, "Paginator sample, sixty pages"), block(&id, .toc)]
        var tables = 0, images = 0
        for s in 1...15 {
            b.append(block(&id, .heading1, "Section \(s): " + sentence(&r, words: 4)))
            for _ in 0..<3 {
                let t = paragraph(&r, sentences: 4 + r.next(5))
                b.append(block(&id, .paragraph, t, runs: runs(for: t, &r)))
            }
            b.append(block(&id, .heading2, "Lists in section \(s)"))
            for i in 0..<6 {
                b.append(block(&id, i % 3 == 2 ? .number : .bullet, sentence(&r, words: 8 + r.next(14)), indent: i % 3 == 1 ? 1 : 0))
            }
            for i in 0..<4 { b.append(block(&id, .number, sentence(&r, words: 6 + r.next(8)), indent: i == 2 ? 1 : 0)) }
            for i in 0..<3 { b.append(block(&id, .check, sentence(&r, words: 5 + r.next(6)), checked: i == 0)) }
            b.append(block(&id, .quote, paragraph(&r, sentences: 2)))
            if s % 2 == 0 {
                b.append(block(&id, .code, "func page(_ n: Int) -> Int {\n    let lines = \(s * 7)\n    return n * lines / 2\n}"))
            }
            b.append(block(&id, .heading3, "Notes \(s)"))
            for _ in 0..<2 {
                let t = paragraph(&r, sentences: 3 + r.next(6))
                b.append(block(&id, .paragraph, t, runs: runs(for: t, &r)))
            }
            if s % 4 == 1, tables < 5 {
                tables += 1
                let rowCount = tables == 3 ? 45 : 5 + tables
                let rows = (0..<rowCount).map { row in
                    (0..<4).map { c in row == 0 ? "Column \(c + 1)" : sentence(&r, words: 1 + r.next(c == 3 ? 9 : 3)) }
                }
                b.append(block(&id, .table, rows: rows))
            }
            if s == 15, tables < 5 {
                while tables < 5 {
                    tables += 1
                    b.append(block(&id, .table, rows: [["Key", "Value"], ["alpha", "1"], ["beta", "2"]]))
                }
            }
            for _ in 0..<(s % 3 == 0 ? 2 : 0) where images < 10 {
                images += 1
                let size = images == 5 ? Size(w: 600, h: 1600) : Size(w: 800, h: 450 + Double(images * 30))
                b.append(block(&id, .image, asset: "assets/img\(images).png", pixelSize: size))
            }
            if s == 15 {
                while images < 10 {
                    images += 1
                    b.append(block(&id, .image, asset: "assets/img\(images).png", pixelSize: Size(w: 640, h: 360)))
                }
            }
            b.append(block(&id, .divider))
        }
        return TextDocument(blocks: b)
    }

    /// One of every block kind and inline style, with a long paragraph that crosses the first page break.
    public static func mixed() -> TextDocument {
        var r = LCG(state: 7)
        var id = 0
        var b: [TextBlock] = []
        b.append(block(&id, .title, "Mixed document"))
        b.append(block(&id, .heading1, "Inline styles"))
        let styled = "Bold text, italic text, underlined text, struck text, red text, highlighted text, a link, and code()."
        func range(_ s: String) -> (Int, Int) {
            let r = (styled as NSString).range(of: s)
            return (r.location, r.length)
        }
        var runs: [TextRun] = []
        var (s, l) = range("Bold text"); runs.append(TextRun(start: s, length: l, bold: true))
        (s, l) = range("italic text"); runs.append(TextRun(start: s, length: l, italic: true))
        (s, l) = range("underlined text"); runs.append(TextRun(start: s, length: l, underline: true))
        (s, l) = range("struck text"); runs.append(TextRun(start: s, length: l, strike: true))
        (s, l) = range("red text"); runs.append(TextRun(start: s, length: l, rgba: RGBA(hex: "#D0021B")))
        (s, l) = range("highlighted text"); runs.append(TextRun(start: s, length: l, highlight: RGBA(hex: "#FFE066")))
        (s, l) = range("a link")
        runs.append(TextRun(start: s, length: l, link: TextLink(kind: .url, url: "https://example.com/nib")))
        (s, l) = range("code()"); runs.append(TextRun(start: s, length: l, extra: ["code": .bool(true)]))
        b.append(block(&id, .paragraph, styled, runs: runs))
        b.append(block(&id, .heading2, "Lists"))
        b.append(block(&id, .bullet, "First bullet"))
        b.append(block(&id, .bullet, "Nested bullet", indent: 1))
        b.append(block(&id, .bullet, "Second bullet"))
        b.append(block(&id, .number, "First step"))
        b.append(block(&id, .number, "Second step"))
        b.append(block(&id, .number, "Nested step a", indent: 1))
        b.append(block(&id, .number, "Nested step b", indent: 1))
        b.append(block(&id, .number, "Third step"))
        b.append(block(&id, .check, "Done item", checked: true))
        b.append(block(&id, .check, "Open item", checked: false))
        b.append(block(&id, .toggle, "A toggle"))
        b.append(block(&id, .heading2, "Quote, code, equation"))
        b.append(block(&id, .quote, "A quotation that runs over more than one line so the bar beside it is visibly taller than a single line."))
        b.append(block(&id, .code, "let pages = TextPaginator.paginate(doc, setup: .a4)\nprint(pages.pages.count)"))
        b.append(block(&id, .equation, "E = mc^2"))
        b.append(block(&id, .divider))
        b.append(block(&id, .heading2, "Table and image"))
        b.append(block(&id, .table, rows: [["Name", "Kind", "Notes"], ["Title", "Block", "37 pt bold"],
                                           ["Body", "Block", "17 pt, line height 1.15, wraps inside its cell when long"],
                                           ["Table", "Atomic", "Rows split across pages"]]))
        b.append(block(&id, .image, asset: "assets/img1.png", pixelSize: Size(w: 800, h: 400)))
        b.append(block(&id, .heading2, "A long paragraph"))
        b.append(block(&id, .paragraph, paragraph(&r, sentences: 30)))
        b.append(block(&id, .heading2, "Contents and columns"))
        b.append(block(&id, .toc))
        let left = [block(&id, .heading3, "Left column"), block(&id, .paragraph, paragraph(&r, sentences: 3))]
        let right = [block(&id, .heading3, "Right column"), block(&id, .bullet, "One"), block(&id, .bullet, "Two")]
        b.append(block(&id, .columns, columns: [left, right]))
        b.append(block(&id, .paragraph, "The end."))
        return TextDocument(blocks: b)
    }

    /// Every paragraph and character format of FORMAT.md section 11: alignments, line spacings, space before and after,
    /// first-line and hanging indents, indent levels, every font family of `TextFonts` and several sizes, on paragraphs,
    /// headings and list items. About three A4 pages.
    public static func formatting() -> TextDocument {
        var r = LCG(state: 11)
        var id = 0
        var b: [TextBlock] = []
        func add(_ type: TextBlockType, _ text: String, runs: [TextRun] = [], indent: Int = 0, _ f: TextParagraphFormat = TextParagraphFormat()) {
            var block = block(&id, type, text, runs: runs, indent: indent)
            block.paragraphFormat = f
            b.append(block)
        }
        add(.title, "Formatting sample", TextParagraphFormat(align: .center))
        add(.heading1, "Alignment", TextParagraphFormat(align: .center))
        add(.paragraph, "Left: " + paragraph(&r, sentences: 3), TextParagraphFormat(align: .left))
        add(.paragraph, "Centre: " + paragraph(&r, sentences: 3), TextParagraphFormat(align: .center))
        add(.paragraph, "Right: " + paragraph(&r, sentences: 3), TextParagraphFormat(align: .right))
        add(.paragraph, "Justified: " + paragraph(&r, sentences: 5), TextParagraphFormat(align: .justified))
        add(.heading2, "Line spacing", TextParagraphFormat(align: .right))
        for (title, v) in [("Single", 1.0), ("1.15", 1.15), ("1.5", 1.5), ("Double", 2.0), ("Custom 1.3", 1.3)] {
            add(.paragraph, "\(title): " + paragraph(&r, sentences: 2), TextParagraphFormat(lineSpacing: v))
        }
        add(.heading2, "Space before and after")
        add(.paragraph, "Thirty points before, none after. " + paragraph(&r, sentences: 2), TextParagraphFormat(spaceBefore: 30, spaceAfter: 0))
        add(.paragraph, "Twenty-four after. " + paragraph(&r, sentences: 2), TextParagraphFormat(spaceAfter: 24))
        add(.paragraph, "Default spacing. " + paragraph(&r, sentences: 2))
        add(.heading2, "Indents")
        add(.paragraph, "First line: " + paragraph(&r, sentences: 4), TextParagraphFormat(firstLineIndent: 36))
        add(.paragraph, "Hanging: " + paragraph(&r, sentences: 4), TextParagraphFormat(hangingIndent: 36))
        add(.paragraph, "Indent level one. " + paragraph(&r, sentences: 2), indent: 1)
        add(.paragraph, "Indent level two, justified, first line 20. " + paragraph(&r, sentences: 3), indent: 2,
            TextParagraphFormat(align: .justified, firstLineIndent: 20))
        add(.bullet, "A centred bullet item", TextParagraphFormat(align: .center))
        add(.number, "A numbered item with a hanging indent that is long enough to wrap onto a second line of the page body.",
            TextParagraphFormat(hangingIndent: 18))
        add(.quote, "A right-aligned quotation on two lines, so the bar beside it shows where the editor draws it.",
            TextParagraphFormat(align: .right, lineSpacing: 1.5))
        add(.heading2, "Fonts and sizes")
        for family in TextFonts.families {
            let text = "\(family): " + sentence(&r, words: 9)
            let n = text.utf16.count
            // The family's name in bold, the rest of the line regular, all in that family.
            let name = family.utf16.count
            add(.paragraph, text, runs: [TextRun(start: 0, length: name, bold: true, font: family),
                                         TextRun(start: name, length: n - name, font: family)])
        }
        let sized = "Twelve point, twenty-four point, thirty point italic Georgia, and back to the body size."
        func range(_ part: String) -> (Int, Int) { let x = (sized as NSString).range(of: part); return (x.location, x.length) }
        var runs: [TextRun] = []
        var (s, l) = range("Twelve point"); runs.append(TextRun(start: s, length: l, size: 12))
        (s, l) = range("twenty-four point"); runs.append(TextRun(start: s, length: l, size: 24))
        (s, l) = range("thirty point italic Georgia"); runs.append(TextRun(start: s, length: l, italic: true, size: 30, font: "Georgia"))
        add(.paragraph, sized, runs: runs, TextParagraphFormat(lineSpacing: 1.15))
        add(.heading3, "A heading in Palatino", runs: [TextRun(start: 13, length: 8, font: "Palatino")], TextParagraphFormat(align: .center))
        add(.paragraph, "The end.", TextParagraphFormat(align: .right, spaceBefore: 18))
        return TextDocument(blocks: b)
    }

    /// Tables with long cells: rows that wrap to several lines, a wrapping header, a short cell beside a long one, empty
    /// cells, a table right after a heading, and long tables that cross page breaks in the page view.
    public static func tables() -> TextDocument {
        var r = LCG(state: 11)
        var id = 0
        var b: [TextBlock] = [block(&id, .title, "Tables with long cells")]
        b.append(block(&id, .paragraph, paragraph(&r, sentences: 3)))
        b.append(block(&id, .heading2, "Notes that wrap"))
        b.append(block(&id, .table, rows: [["Name", "Kind", "Notes"]] + (0..<6).map { i in
            [sentence(&r, words: 1 + r.next(2)), sentence(&r, words: 1), paragraph(&r, sentences: 1 + i % 3)]
        }))
        b.append(block(&id, .paragraph, paragraph(&r, sentences: 4)))
        b.append(block(&id, .heading2, "A header that wraps"))
        b.append(block(&id, .table, rows: [
            ["A first column header long enough to wrap onto a second line", "Short", "Third", "Fourth column header"],
            ["", "Empty cell on the left", "", sentence(&r, words: 12)],
            [sentence(&r, words: 20), "x", "y", "z"],
        ]))
        for t in 0..<4 {
            b.append(block(&id, .heading3, "Long table \(t + 1)"))
            let rowCount = [12, 18, 8, 24][t]
            let columns = 2 + t % 3
            b.append(block(&id, .table, rows: (0..<rowCount).map { row in
                (0..<columns).map { c in
                    row == 0 ? "Column \(c + 1)" : sentence(&r, words: c == columns - 1 ? 3 + r.next(14) : 1 + r.next(4))
                }
            }))
            b.append(block(&id, .paragraph, paragraph(&r, sentences: 2 + t)))
        }
        b.append(block(&id, .paragraph, "The end."))
        return TextDocument(blocks: b)
    }

    /// Tables with formatted cells (bold, italic, underline, strikethrough, colour, highlight, fonts, sizes, alignment) and
    /// a long table that splits across pages in the page view, with formatted cells on both sides of the break.
    public static func cells() -> TextDocument {
        var r = LCG(state: 23)
        var id = 0
        let red = RGBA(hex: "#C0392B")!, yellow = RGBA(hex: "#F7DC6F")!
        var b: [TextBlock] = [block(&id, .title, "Tables with formatted cells")]
        b.append(block(&id, .subtitle, "Named styles and formatted cells, one sample for the page view check"))
        b.append(block(&id, .paragraph, paragraph(&r, sentences: 3)))
        b.append(block(&id, .title, "A second title inside the document"))
        b.append(block(&id, .subtitle, sentence(&r, words: 14)))
        b.append(block(&id, .heading2, "Formatted cells"))
        var t = block(&id, .table, rows: [
            ["Style", "Example", "Notes"],
            ["Bold and italic", "Bold words then italic words", sentence(&r, words: 9)],
            ["Colour", "Red text on a yellow highlight", sentence(&r, words: 12)],
            ["Fonts", "Georgia then Menlo at 20 pt", sentence(&r, words: 14)],
            ["Aligned", "Centred", "Right aligned text that wraps onto more than one line in its column"],
        ])
        t.cellFormats = [
            [TextCellFormat(), TextCellFormat(runs: [TextRun(start: 0, length: 7, italic: true)]), TextCellFormat(align: .right)],
            [TextCellFormat(), TextCellFormat(runs: [TextRun(start: 0, length: 10, bold: true), TextRun(start: 16, length: 12, italic: true)]),
             TextCellFormat(runs: [TextRun(start: 0, length: 6, underline: true), TextRun(start: 8, length: 6, strike: true)])],
            [TextCellFormat(), TextCellFormat(runs: [TextRun(start: 0, length: 8, rgba: red), TextRun(start: 14, length: 16, highlight: yellow)]),
             TextCellFormat(runs: [TextRun(start: 0, length: 30, size: 22)])],
            [TextCellFormat(), TextCellFormat(runs: [TextRun(start: 0, length: 7, font: "Georgia"), TextRun(start: 13, length: 14, size: 20, font: "Menlo")]),
             TextCellFormat(runs: [TextRun(start: 0, length: 20, font: "Times New Roman")], align: .justified)],
            [TextCellFormat(), TextCellFormat(align: .center), TextCellFormat(align: .right)],
        ]
        // Dragged columns: a narrow first column and a wide middle one.
        t.columnWidths = [0.2, 0.5, 0.3]
        b.append(t)
        b.append(block(&id, .paragraph, paragraph(&r, sentences: 6)))
        b.append(block(&id, .heading2, "A long table"))
        var long = block(&id, .table, rows: (0..<40).map { row in
            row == 0 ? ["Item", "Status", "Notes"]
                     : [sentence(&r, words: 1 + r.next(3)), sentence(&r, words: 1), sentence(&r, words: 4 + r.next(16))]
        })
        long.cellFormats = (0..<40).map { row in
            [row % 3 == 1 ? TextCellFormat(runs: [TextRun(start: 0, length: 4, bold: true)]) : TextCellFormat(),
             TextCellFormat(runs: row % 4 == 2 ? [TextRun(start: 0, length: 3, size: 24)] : [], align: .center),
             row % 5 == 3 ? TextCellFormat(runs: [TextRun(start: 0, length: 12, italic: true, size: 18)], align: .right) : TextCellFormat()]
        }
        b.append(long)
        b.append(block(&id, .paragraph, paragraph(&r, sentences: 4)))
        b.append(block(&id, .paragraph, "The end."))
        return TextDocument(blocks: b)
    }

    /// Synthetic images: a coloured field with a darker diagonal band, sized from the asset's number.
    public static func assets() -> TextAssets {
        TextAssets(size: { _ in nil }, image: { asset in
            let n = Int(asset.filter(\.isNumber)) ?? 1
            let w = 400, h = n == 5 ? 1000 : 240
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            let hue = Double(n % 10) / 10
            ctx.setFillColor(CGColor(srgbRed: 0.4 + 0.5 * hue, green: 0.6, blue: 0.9 - 0.5 * hue, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.setFillColor(CGColor(srgbRed: 0.1, green: 0.2, blue: 0.3, alpha: 0.5))
            ctx.move(to: .zero); ctx.addLine(to: CGPoint(x: w / 3, y: 0)); ctx.addLine(to: CGPoint(x: w, y: h))
            ctx.addLine(to: CGPoint(x: w * 2 / 3, y: h)); ctx.closePath(); ctx.fillPath()
            return ctx.makeImage()
        })
    }
}
