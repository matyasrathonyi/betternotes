import Foundation
import NibFormat
@testable import NibTextExchange
import Testing

/// Named styles and table features through DOCX and Markdown: Subtitle and later Title paragraphs, cell runs and
/// alignment, column widths and the repeated header row, as far as each format can carry them.
@Suite struct StylesAndTablesExchangeTests {
    static func document() -> TextDocument {
        var formatted = TextBlock(type: .table, rows: [["Item", "Note"], ["Bold and italic", "Centred"], ["Plain", "Right"]])
        formatted.setCellFormat(TextCellFormat(runs: [TextRun(start: 0, length: 4, bold: true), TextRun(start: 9, length: 6, italic: true)]),
                                row: 1, column: 0)
        formatted.setCellFormat(TextCellFormat(align: .center), row: 1, column: 1)
        formatted.setCellFormat(TextCellFormat(runs: [TextRun(start: 0, length: 5, size: 20, font: "Georgia")], align: .right), row: 2, column: 1)
        formatted.columnWidths = [0.3, 0.7]
        var plainHeader = TextBlock(type: .table, rows: [["A", "B"], ["c", "d"]])
        plainHeader.repeatHeader = false
        return TextDocument(blocks: [
            TextBlock(type: .title, text: "Doc"),
            TextBlock(type: .subtitle, text: "A subtitle"),
            TextBlock(type: .paragraph, text: "Body"),
            TextBlock(type: .title, text: "Second title"),
            formatted,
            plainHeader,
        ])
    }

    // MARK: DOCX

    @Test func docxCarriesStylesCellsWidthsAndTheHeaderRow() throws {
        let data = DocxExport.docx(from: Self.document())
        let xml = String(decoding: try DocxExportTests.parts(data)["word/document.xml"]!, as: UTF8.self)
        #expect(xml.contains("<w:pStyle w:val=\"Subtitle\"/>"))
        #expect(xml.components(separatedBy: "<w:tblHeader/>").count == 2, "only the first table repeats its header")
        let back = try DocxImportTests.read(data)
        #expect(back.blocks.map(\.type) == [.title, .subtitle, .paragraph, .title, .table, .table])
        #expect(back.blocks[3].text == "Second title")
        let t = back.blocks[4]
        #expect(t.cellFormat(row: 1, column: 0).runs.contains { $0.bold == true && $0.start == 0 && $0.length == 4 })
        #expect(t.cellFormat(row: 1, column: 0).runs.contains { $0.italic == true && $0.start == 9 && $0.length == 6 })
        #expect(t.cellFormat(row: 1, column: 1).align == .center)
        let right = t.cellFormat(row: 2, column: 1)
        #expect(right.align == .right)
        #expect(right.runs.first?.font == "Georgia")
        #expect(right.runs.first?.size == 20)
        #expect(t.columnWidths.map { abs($0[0] - 0.3) < 0.001 && abs($0[1] - 0.7) < 0.001 } == true)
        #expect(t.repeatHeader == nil, "the header row repeats")
        #expect(back.blocks[5].repeatHeader == false)
        #expect(back.blocks[5].columnWidths == nil, "equal columns stay equal")
        // A second trip is the same.
        let again = try DocxImportTests.read(DocxExport.docx(from: back))
        #expect(again.blocks.map(\.cellFormats) == back.blocks.map(\.cellFormats))
        #expect(zip(again.blocks, back.blocks).allSatisfy { a, b in
            a.columnWidths?.count == b.columnWidths?.count
                && zip(a.columnWidths ?? [], b.columnWidths ?? []).allSatisfy { abs($0 - $1) < 0.0015 }
        })
        #expect(again.blocks.map(\.repeatHeader) == back.blocks.map(\.repeatHeader))
    }

    /// A table as Word writes it: a grid with widths, a repeating header row, a centred bold cell, a two-line cell, a
    /// picture in a cell (it follows the table).
    @Test func wordTablesKeepTheirFormatting() throws {
        typealias D = DocxImportTests
        let cell = { (inner: String) in "<w:tc><w:tcPr><w:tcW w:w=\"1000\" w:type=\"dxa\"/></w:tcPr>\(inner)</w:tc>" }
        let body = D.p(D.r("Title"), style: "Title")
            + "<w:tbl><w:tblPr/><w:tblGrid><w:gridCol w:w=\"1000\"/><w:gridCol w:w=\"3000\"/></w:tblGrid>"
            + "<w:tr><w:trPr><w:tblHeader/></w:trPr>" + cell(D.p(D.r("H1"))) + cell(D.p(D.r("H2"))) + "</w:tr>"
            + "<w:tr>" + cell(D.p(D.r("bold", "<w:b/>"), ppr: "<w:jc w:val=\"center\"/>"))
            + cell(D.p(D.r("one")) + D.p(D.r("two", "<w:i/>"))) + "</w:tr></w:tbl>"
            + D.p(D.r("Sub"), style: "Subtitle")
        let doc = try D.read(D.docx(body: body, styles: "<w:style w:type=\"paragraph\" w:styleId=\"Subtitle\"><w:name w:val=\"Subtitle\"/></w:style>"))
        let t = try #require(doc.blocks.first { $0.type == .table })
        #expect(t.rows == [["H1", "H2"], ["bold", "one\ntwo"]])
        #expect(t.cellFormat(row: 1, column: 0).align == .center)
        #expect(t.cellFormat(row: 1, column: 0).runs.first?.bold == true)
        #expect(t.cellFormat(row: 1, column: 1).runs.first.map { $0.start == 4 && $0.length == 3 && $0.italic == true } == true)
        #expect(t.columnWidths == [0.25, 0.75])
        #expect(t.repeatHeader == nil)
        #expect(doc.blocks.last?.type == .subtitle)
        // Without tblHeader the header row does not repeat, as in Word.
        let plain = try D.read(D.docx(body: "<w:tbl><w:tr>" + cell(D.p(D.r("a"))) + "</w:tr><w:tr>" + cell(D.p(D.r("b"))) + "</w:tr></w:tbl>"))
        #expect(plain.blocks.first { $0.type == .table }?.repeatHeader == false)
    }

    // MARK: Markdown

    @Test func markdownTablesKeepInlineFormattingAndColumnAlignment() {
        var t = TextBlock(type: .table, rows: [["Name", "Mid", "End"], ["not bold", "b", "c"], ["x", "y", "z"]])
        t.setCellFormat(TextCellFormat(runs: [TextRun(start: 4, length: 4, bold: true)]), row: 1, column: 0)
        for r in 0..<3 { t.setCellFormat(TextCellFormat(align: .center), row: r, column: 1) }
        t.setCellFormat(TextCellFormat(align: .right), row: 1, column: 2) // not every cell: no column alignment
        let doc = TextDocument(blocks: [TextBlock(type: .title, text: "T"), TextBlock(type: .subtitle, text: "Sub"), t])
        let md = MarkdownExport.markdown(from: doc)
        #expect(md.contains("| --- | :---: | --- |"))
        #expect(md.contains("| not **bold** |"))
        #expect(md.contains("\nSub\n"), "a subtitle is a plain paragraph in Markdown")
        let back = MarkdownImport.document(from: md)
        let table = back.blocks.first { $0.type == .table }!
        #expect(table.rows == t.rows)
        #expect(table.cellFormat(row: 1, column: 0).runs.contains { $0.bold == true && $0.start == 4 && $0.length == 4 })
        #expect((0..<3).allSatisfy { table.cellFormat(row: $0, column: 1).align == .center })
        #expect(table.cellFormat(row: 1, column: 2).align == nil)
    }

    /// A pipe in a cell's code or link stays in its cell.
    @Test func pipesInCodeAndLinksStayInTheirCell() {
        var t = TextBlock(type: .table, rows: [["Head", "More"], ["a|b", "link"]])
        var code = TextRun(start: 0, length: 3)
        code.extra["code"] = .bool(true)
        t.setCellFormat(TextCellFormat(runs: [code]), row: 1, column: 0)
        var link = TextRun(start: 0, length: 4)
        link.link = TextLink(kind: .url, url: "https://example.com/a|b")
        t.setCellFormat(TextCellFormat(runs: [link]), row: 1, column: 1)
        let md = MarkdownExport.markdown(from: TextDocument(blocks: [TextBlock(type: .title, text: "T"), t]))
        #expect(md.contains("`a\\|b`"), "\(md)")
        let back = MarkdownImport.document(from: md).blocks.first { $0.type == .table }
        #expect(back?.rows == t.rows)
    }

    /// Huge stored widths export without trapping, and a sliver grid column imports above 0.
    @Test func extremeWidthsStaySafe() throws {
        var t = TextBlock(type: .table, rows: [["a", "b"], ["c", "d"]])
        t.columnWidths = [1e308, 1e308]
        #expect(!DocxExport.docx(from: TextDocument(blocks: [t])).isEmpty)
        typealias D = DocxImportTests
        let cell = { (s: String) in "<w:tc>" + D.p(D.r(s)) + "</w:tc>" }
        let body = "<w:tbl><w:tblPr/><w:tblGrid><w:gridCol w:w=\"4\"/><w:gridCol w:w=\"9000\"/></w:tblGrid>"
            + "<w:tr>" + cell("x") + cell("y") + "</w:tr><w:tr>" + cell("z") + cell("w") + "</w:tr></w:tbl>"
        let doc = try D.read(D.docx(body: body))
        let widths = try #require(doc.blocks.first { $0.type == .table }?.columnWidths)
        #expect(widths.allSatisfy { $0 > 0 })
    }
}
