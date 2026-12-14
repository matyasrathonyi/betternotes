import CoreGraphics
import CoreText
import Foundation
import NibFormat
@testable import NibTextLayout
import Testing
#if canImport(AppKit)
import AppKit
#endif

/// The rules the editor and the paginator share in the page view: atomic block heights, the code font and
/// line breaking.
@Suite struct EditorAgreementTests {
    // MARK: Shared heights

    @Test func oneLineTablesKeepTheFortyPointRows() {
        let width = PageSetup.a4.bodyRect.width
        for n in [1, 2, 5, 45] {
            let rows = (0..<n).map { ["Row \($0)", "short"] }
            let t = EditorBlockHeights.tableHeights(rows, width: width)
            #expect(t.contentHeights == Array(repeating: 40, count: n))
            #expect(t.rowHeights.count == n)
            #expect(abs(t.rowHeights.reduce(0, +) - t.height) < 1e-9)
            #expect(t.height == Double(n) * 40 + 2)
        }
        // No rows: the editor's new 2 x 2 table; ragged rows are squared.
        #expect(EditorBlockHeights.tableGrid(nil) == [["", ""], ["", ""]])
        #expect(EditorBlockHeights.tableGrid([]) == [["", ""], ["", ""]])
        #expect(EditorBlockHeights.tableGrid([["a"], ["b", "c"], []]) == [["a", ""], ["b", "c"], ["", ""]])
        #expect(EditorBlockHeights.tableGrid([[]]) == [[""]])
        #expect(EditorBlockHeights.tableHeights(nil, width: width).height == 82)
        #expect(EditorBlockHeights.tocHeight(entries: 0) == 44)
        #expect(EditorBlockHeights.tocHeight(entries: 10) == 296)
    }

    /// Cells wrap and a row is as tall as its tallest cell: the cell's lines plus 10 pt above and below, rounded up.
    @Test func longCellsWrapAndTheRowTakesItsTallestCell() {
        let width = PageSetup.a4.bodyRect.width
        let long = String(repeating: "a long cell that wraps ", count: 8)
        let rows = [["Name", "Notes"], ["one", long], ["two", "short"], [long, long + long]]
        let t = EditorBlockHeights.tableHeights(rows, width: width)
        let textWidth = t.columnWidth - 2 * EditorBlockHeights.tableCellPaddingX
        let body = EditorBlockHeights.tableCellFont(header: false)
        let lines = EditorBlockHeights.cellLines(long, font: body, width: textWidth)
        #expect(lines.count > 2, "the long cell wraps")
        #expect(t.contentHeights[1] == EditorBlockHeights.rowHeight(textHeight: lines.reduce(0) { $0 + $1.height }))
        #expect(t.contentHeights[2] == 40)
        let longer = EditorBlockHeights.cellLines(long + long, font: body, width: textWidth)
        #expect(t.contentHeights[3] == EditorBlockHeights.rowHeight(textHeight: longer.reduce(0) { $0 + $1.height }))
        #expect(t.contentHeights[3] > t.contentHeights[1])
        // Every line of a cell fits inside its row with the padding.
        for (r, row) in t.grid.enumerated() {
            for text in row {
                let h = EditorBlockHeights.cellLines(text, font: EditorBlockHeights.tableCellFont(header: r == 0), width: textWidth)
                    .reduce(0) { $0 + $1.height }
                #expect(h + 2 * EditorBlockHeights.tableCellPaddingY <= t.contentHeights[r] + 1e-9)
            }
        }
        // Narrower tables grow taller.
        #expect(EditorBlockHeights.tableHeights(rows, width: width / 2).height > t.height)
    }

    /// Typing in one cell measures that row again and keeps the others; the result equals a fresh measure.
    @Test func reusedHeightsEqualAFreshMeasure() {
        let width = 451.0
        var rows = TextSamples.tables().blocks.first { $0.type == .table }!.rows!
        let before = EditorBlockHeights.tableHeights(rows, width: width)
        rows[2][2] += " and some more words typed into the cell until it wraps onto another line or two"
        let reused = EditorBlockHeights.tableHeights(rows, width: width, reusing: before)
        #expect(reused == EditorBlockHeights.tableHeights(rows, width: width))
        #expect(reused.contentHeights[2] > before.contentHeights[2])
        // A different width or column count measures everything again.
        #expect(EditorBlockHeights.tableHeights(rows, width: 300, reusing: before) == EditorBlockHeights.tableHeights(rows, width: 300))
        let wider = rows.map { $0 + ["x"] }
        #expect(EditorBlockHeights.tableHeights(wider, width: width, reusing: before) == EditorBlockHeights.tableHeights(wider, width: width))
    }

    @Test func imagesKeepTheirAspectAndFitAPageWhenAsked() {
        let wide = EditorBlockHeights.imageSize(pixelSize: CGSize(width: 800, height: 450), width: 451, maxHeight: nil)
        #expect(wide.width == 451)
        #expect(abs(wide.height - 451 * 450 / 800) < 1e-9)
        let tall = CGSize(width: 600, height: 1600)
        #expect(EditorBlockHeights.imageSize(pixelSize: tall, width: 451, maxHeight: nil).height > 1200)
        let fitted = EditorBlockHeights.imageSize(pixelSize: tall, width: 451, maxHeight: 698)
        #expect(fitted.height == 698)
        #expect(abs(fitted.width - 698 * 600 / 1600) < 1e-9)
        // Small or missing sizes: never wider than the pixels, at least 40 pt tall.
        #expect(EditorBlockHeights.imageSize(pixelSize: CGSize(width: 100, height: 10), width: 451, maxHeight: nil)
            == CGSize(width: 100, height: 40))
        #expect(EditorBlockHeights.imageSize(pixelSize: nil, width: 451, maxHeight: nil).height == 40)
        #expect(EditorBlockHeights.imageSize(pixelSize: CGSize(width: 0, height: 300), width: 451, maxHeight: nil).height == 40)
    }

    /// Every style lays a table out by the editor's rule (cells wrap); the page view's other atomic blocks take the
    /// editor's heights and the print style still wraps the contents.
    @Test func tablesTakeTheEditorsRuleInEveryStyle() {
        let long = String(repeating: "a long cell that wraps ", count: 8)
        var doc = TextDocument(blocks: [TextBlock(id: "t", type: .table, rows: [["Name", "Notes"], ["one", long], ["two", "short"]]),
                                        TextBlock(id: "e", type: .table)])
        doc.blocks.append(TextBlock(id: "toc", type: .toc))
        doc.blocks.append(TextBlock(id: "h", type: .heading1, text: "One heading"))
        doc.blocks.append(TextBlock(id: "h2", type: .heading2, text: String(repeating: "A heading long enough to wrap ", count: 4)))
        let page = TextPaginator.layout(doc, setup: .a4, style: .pageView)
        let width = PageSetup.a4.bodyRect.width
        let rule = EditorBlockHeights.tableHeights(doc.blocks[0].rows, width: width)
        #expect(page.blocks[0].unitHeights == rule.rowHeights)
        #expect(abs(page.blocks[0].height - rule.height) < 1e-9)
        #expect(rule.contentHeights[1] > 40, "the long cell wraps")
        // No rows: the editor's new 2 x 2 table.
        #expect(page.blocks[1].height == EditorBlockHeights.tableHeights(nil, width: width).height)
        #expect(abs(page.blocks[2].height - EditorBlockHeights.tocHeight(entries: 2)) < 1e-9)
        #expect(page.blocks[2].unitCount == 2)

        // TextKit spaces an attachment's paragraph like a plain paragraph: nothing before, 6 pt after.
        for b in page.blocks.prefix(3) { #expect(b.spacingBefore == 0 && b.spacingAfter == 6, "\(b.type)") }

        let print = TextPaginator.layout(doc, setup: .a4, style: .editor)
        #expect(print.blocks[0].spacingBefore == 6 && print.blocks[0].spacingAfter == 10)
        #expect(print.blocks[0].unitHeights == rule.rowHeights)
        #expect(print.blocks[2].unitCount > 2, "the long heading wraps in the printed contents")
    }

    @Test func pageViewColumnsTakeTheEditorsHeight() {
        let left = [TextBlock(type: .heading3, text: "Left"), TextBlock(type: .paragraph, text: String(repeating: "word ", count: 80))]
        let right = [TextBlock(type: .bullet, text: "One")]
        let doc = TextDocument(blocks: [TextBlock(type: .columns, columns: [left, right]),
                                        TextBlock(type: .columns, columns: [[TextBlock(type: .paragraph, text: "x")]])])
        let layout = TextPaginator.layout(doc, setup: .a4, style: .pageView)
        let width = PageSetup.a4.bodyRect.width
        #expect(layout.blocks[0].height == EditorBlockHeights.columnsHeight([left, right], width: width))
        #expect(layout.blocks[0].height > 90, "80 words wrap over several lines in a half-width column")
        #expect(layout.blocks[1].height == 90, "short columns keep the editor's 90 pt minimum")
    }

    @Test func pageViewImagesFitThePageBodyAsTheEditorShowsThem() {
        let doc = TextDocument(blocks: [TextBlock(id: "i", type: .image, asset: "a.png", pixelSize: Size(w: 600, h: 1600))])
        let setup = PageSetup.a4
        let layout = TextPaginator.layout(doc, setup: setup, style: .pageView)
        let editor = EditorBlockHeights.imageSize(pixelSize: CGSize(width: 600, height: 1600), width: setup.bodyRect.width,
                                                  maxHeight: setup.bodyRect.height)
        #expect(abs(layout.blocks[0].height - editor.height) < 1e-9)
    }

    // MARK: Code font

    #if canImport(AppKit)
    /// The paginator's code face is the editor's (`monospacedSystemFont`, SF Mono), not Menlo: the same advances for
    /// the code line that broke 7 characters apart in the mixed sample.
    @Test func codeUsesTheSystemMonospacedFaceWithTheEditorsAdvances() throws {
        let mono = FontCache().font(size: 15, mono: true)
        let system = NSFont.monospacedSystemFont(ofSize: 15, weight: .regular)
        #expect(CTFontCopyPostScriptName(mono) as String == system.fontName)
        #expect(CTFontCopyPostScriptName(mono) as String != "Menlo-Regular")
        let code = try #require(TextSamples.mixed().blocks.first { $0.type == .code }).text
        let line = try #require(code.split(separator: "\n").first.map(String.init))
        let ours = CTLineGetTypographicBounds(
            CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: [.ctFont: mono])), nil, nil, nil)
        let theirs = NSAttributedString(string: line, attributes: [.font: system]).size().width
        #expect(abs(ours - theirs) < 0.01, "paginator \(ours) pt, editor face \(theirs) pt")
        let menlo = CTFontCreateWithName("Menlo" as CFString, 15, nil)
        let menloWidth = CTLineGetTypographicBounds(
            CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: [.ctFont: menlo])), nil, nil, nil)
        #expect(abs(ours - menloWidth) > 1, "the faces differ, so this test would catch a return to Menlo")
    }

    // MARK: Heading face

    /// Headings use the editor's face, the system font at weight bold. The emphasized system face the paginator used
    /// before is semibold on iOS (narrower, so the Section 6 heading broke 7 characters later than in the editor);
    /// this checks the macOS side, the simulator check covers iOS.
    @Test func headingsUseTheSystemFontAtWeightBold() {
        let heading = FontCache().font(size: 32, bold: true, heading: true)
        let bold = NSFont.systemFont(ofSize: 32, weight: .bold)
        #expect(CTFontCopyPostScriptName(heading) as String == CTFontCopyPostScriptName(bold as CTFont) as String)
        #expect(CTFontGetSize(heading) == 32)
        let text = "Section 6: " + String(repeating: "lorem ipsum ", count: 4)
        let ours = CTLineGetTypographicBounds(
            CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.ctFont: heading])), nil, nil, nil)
        let theirs = NSAttributedString(string: text, attributes: [.font: bold]).size().width
        #expect(abs(ours - theirs) < 0.01, "paginator \(ours) pt, editor face \(theirs) pt")
        let emphasized = CTFontCreateUIFontForLanguage(.emphasizedSystem, 32, nil).map { CTFontCopyPostScriptName($0) as String }
        print("EDITOR-AGREEMENT macOS heading \(CTFontCopyPostScriptName(heading)) emphasizedSystem \(emphasized ?? "-")")
    }

    // MARK: Line breaks

    /// TextKit 2 (AppKit's, the closest the package can run to the editor's) breaks every plain text block of both
    /// samples where the paginator does when the paragraph style has no line break strategy (the documented default,
    /// which the page view also sets explicitly). Push-out, an earlier guess, breaks 7 of them elsewhere, and the
    /// iOS editor did not show those 7, so it was not the cause.
    @MainActor @Test func textKitWithoutALineBreakStrategyBreaksWhereThePaginatorDoes() {
        var none = 0, pushOut = 0, compared = 0
        var pushOutExamples: [String] = []
        for (name, doc) in [("sixty", TextSamples.sixtyPages()), ("mixed", TextSamples.mixed())] {
            let layout = TextPaginator.layout(doc, setup: .a4, style: .pageView)
            for (i, block) in doc.blocks.enumerated() where block.runs.isEmpty && !block.text.isEmpty {
                guard let font = Self.editorFont(block.type), !block.text.contains("\n") else { continue }
                let theirs = layout.blocks[i].lineRanges.map(\.lowerBound)
                compared += 1
                if Self.textKitLineStarts(block, font: font, width: PageSetup.a4.bodyRect.width, strategy: []) != theirs { none += 1 }
                if Self.textKitLineStarts(block, font: font, width: PageSetup.a4.bodyRect.width, strategy: .pushOut) != theirs {
                    pushOut += 1
                    if pushOutExamples.count < 4 { pushOutExamples.append("\(name) \(i) \(block.type)") }
                }
            }
        }
        print("EDITOR-AGREEMENT compared \(compared) noneMismatch \(none) pushOutMismatch \(pushOut) \(pushOutExamples)")
        #expect(compared > 40)
        #expect(none == 0)
    }

    /// The editor's cell is a TextKit 2 text view at the column's width less the padding, with no line fragment padding.
    /// TextKit breaks every cell of the table samples where the shared rule does, so the rows the editor shows hold all
    /// their text.
    @MainActor @Test func textKitBreaksTableCellsWhereTheRuleDoes() {
        var compared = 0, mismatches: [String] = []
        let width = PageSetup.a4.bodyRect.width
        for doc in [TextSamples.tables(), TextSamples.mixed(), TextSamples.sixtyPages()] {
            for block in doc.blocks where block.type == .table {
                let t = EditorBlockHeights.tableHeights(block.rows, width: width)
                let textWidth = t.columnWidth - 2 * EditorBlockHeights.tableCellPaddingX
                for (r, row) in t.grid.enumerated() {
                    let ns = NSFont.systemFont(ofSize: 16, weight: r == 0 ? .semibold : .regular)
                    for text in row where !text.isEmpty {
                        let ours = EditorBlockHeights.cellLines(text, font: EditorBlockHeights.tableCellFont(header: r == 0),
                                                                width: textWidth).map { CTLineGetStringRange($0.line).location }
                        let cell = TextBlock(type: .paragraph, text: text)
                        let theirs = Self.textKitLineStarts(cell, font: ns, width: textWidth, strategy: [], plain: true)
                        compared += 1
                        if ours != theirs, mismatches.count < 6 { mismatches.append("\(text.prefix(30)) \(ours) \(theirs)") }
                    }
                }
            }
        }
        print("EDITOR-AGREEMENT table cells compared \(compared) mismatches \(mismatches)")
        #expect(compared > 100)
        #expect(mismatches.isEmpty)
    }

    /// The editor's fonts (App/TextDocument/TextBlocks.swift `TextStyles.font`) for the types compared above.
    static func editorFont(_ type: TextBlockType) -> NSFont? {
        if let named = TextNamedStyles.style(for: type) {
            return .systemFont(ofSize: named.size, weight: named.bold ? .bold : .regular)
        }
        return type == .code ? .monospacedSystemFont(ofSize: 15, weight: .regular) : nil
    }

    /// Where each line of `block` starts in a TextKit 2 layout `width` wide (no line fragment padding, as in the page
    /// view), with the editor's indents and line height multiple.
    /// `plain`: no indents and no line height multiple (a table cell).
    @MainActor static func textKitLineStarts(_ block: TextBlock, font: NSFont, width: Double,
                                             strategy: NSParagraphStyle.LineBreakStrategy, plain: Bool = false) -> [Int] {
        let p = NSMutableParagraphStyle()
        if !plain {
            let insets = TextLayoutStyle.pageView.insets(for: block.type, indent: block.indent)
            p.firstLineHeadIndent = insets.first
            p.headIndent = insets.head
            p.tailIndent = -insets.tail
            p.lineHeightMultiple = TextLayoutStyle.pageView.lineHeightMultiple(for: block.type)
        }
        p.lineBreakStrategy = strategy
        let storage = NSTextContentStorage()
        let manager = NSTextLayoutManager()
        storage.addTextLayoutManager(manager)
        let container = NSTextContainer(size: CGSize(width: width, height: 0))
        container.lineFragmentPadding = 0
        manager.textContainer = container
        storage.attributedString = NSAttributedString(string: block.text, attributes: [.font: font, .paragraphStyle: p])
        var starts: [Int] = []
        manager.enumerateTextLayoutFragments(from: manager.documentRange.location, options: [.ensuresLayout]) { frag in
            starts += frag.textLineFragments.filter { $0.characterRange.length > 0 }.map(\.characterRange.location)
            return true
        }
        return starts
    }
    #endif
}
