import CoreGraphics
import CoreText
import Foundation
import NibFormat
@testable import NibTextLayout
import Testing
#if canImport(AppKit)
import AppKit
#endif

/// Formatting inside table cells (`cellFormats`): the shared heights take runs and alignment, the paginator draws them,
/// and TextKit breaks a formatted cell where the shared rule does.
@Suite struct CellFormatTests {
    let width = PageSetup.a4.bodyRect.width

    @Test func aBiggerFontMakesTheRowTaller() {
        let rows = [["Head", "Head"], ["plain", "big"]]
        let plain = EditorBlockHeights.tableHeights(rows, width: width)
        let big = EditorBlockHeights.tableHeights(rows, formats: [[], [TextCellFormat(), TextCellFormat(runs: [TextRun(start: 0, length: 3, size: 48)])]],
                                                  width: width)
        #expect(big.contentHeights[0] == plain.contentHeights[0])
        #expect(big.contentHeights[1] > plain.contentHeights[1])
        // Out of range sizes and unknown families are kept in the file but measured as the cell face.
        let odd = EditorBlockHeights.tableHeights(rows, formats: [[], [TextCellFormat(), TextCellFormat(runs: [TextRun(start: 0, length: 3, size: 900, font: "Comic Nope")])]],
                                                  width: width)
        #expect(odd.contentHeights == plain.contentHeights)
    }

    @Test func formatsChangeTheReusedRow() {
        let rows = [["Head"], [String(repeating: "word ", count: 30)]]
        let before = EditorBlockHeights.tableHeights(rows, width: 300)
        let formats = [[TextCellFormat()], [TextCellFormat(runs: [TextRun(start: 0, length: 150, size: 30)])]]
        let after = EditorBlockHeights.tableHeights(rows, formats: formats, width: 300, reusing: before)
        #expect(after == EditorBlockHeights.tableHeights(rows, formats: formats, width: 300))
        #expect(after.contentHeights[1] > before.contentHeights[1])
    }

    @Test func alignmentMovesTheLinesInTheirCell() {
        let text = "short"
        let textWidth = 200.0
        func x(_ a: TextAlign?) -> Double {
            EditorBlockHeights.cellLines(text, format: TextCellFormat(align: a), header: false, width: textWidth)[0].x
        }
        #expect(x(nil) == 0)
        #expect(x(.left) == 0)
        #expect(x(.center) > 0 && abs(x(.right) - 2 * x(.center)) < 0.01)
        // Justified is kept but drawn left (TextKit breaks justified narrow lines differently).
        #expect(x(.justified) == 0)
        #expect(EditorBlockHeights.cellAlign(.justified) == .left)
    }

    @Test func thePaginatorDrawsFormattedCells() {
        let doc = TextSamples.cells()
        let result = TextPaginator.paginate(doc, setup: .a4, mode: .splitLines)
        #expect(result.pages.count >= 2)
        // The long table splits, and every slice's rows are the shared rule's rows.
        let table = doc.blocks.lastIndex { $0.type == .table }!
        let slices = result.pages.flatMap { p in p.slices.filter { $0.blockIndex == table } }
        #expect(slices.count >= 2)
        let rule = EditorBlockHeights.tableHeights(doc.blocks[table].rows, formats: doc.blocks[table].cellFormats,
                                                   width: PageSetup.a4.bodyRect.width)
        #expect(abs(result.layout.blocks[table].height - rule.height) < 1e-6)
        let pdf = TextPageRenderer.pdf(result, assets: .none)
        #expect(pdf.count > 1000)
    }

    #if canImport(AppKit)
    /// The editor shows a formatted cell as NibKit's faces in a TextKit 2 view with the cell's alignment and no line
    /// fragment padding; TextKit breaks it where `cellLines` does.
    @MainActor @Test func textKitBreaksFormattedCellsWhereTheRuleDoes() {
        var compared = 0, mismatches: [String] = []
        for doc in [TextSamples.cells()] {
            for block in doc.blocks where block.type == .table {
                let t = EditorBlockHeights.tableHeights(block.rows, formats: block.cellFormats, width: width)
                let textWidth = t.columnWidth - 2 * EditorBlockHeights.tableCellPaddingX
                for (r, row) in t.grid.enumerated() {
                    for (c, text) in row.enumerated() where !text.isEmpty {
                        let format = t.formats[r][c]
                        let ours = EditorBlockHeights.cellLines(text, format: format, header: r == 0, width: textWidth)
                            .map { CTLineGetStringRange($0.line).location }
                        let theirs = Self.textKitLineStarts(text, format: format, header: r == 0, width: textWidth)
                        compared += 1
                        if ours != theirs, mismatches.count < 6 { mismatches.append("\(r).\(c) \(ours) \(theirs)") }
                    }
                }
            }
        }
        print("CELL-FORMAT table cells compared \(compared) mismatches \(mismatches)")
        #expect(compared > 100)
        #expect(mismatches.isEmpty)
    }

    @MainActor static func textKitLineStarts(_ text: String, format: TextCellFormat, header: Bool, width: Double) -> [Int] {
        let p = NSMutableParagraphStyle()
        p.alignment = switch EditorBlockHeights.cellAlign(format.align) {
        case .center: .center
        case .right: .right
        default: .left
        }
        p.lineBreakStrategy = []
        let s = NSMutableAttributedString(string: text, attributes: [.font: EditorBlockHeights.tableCellFont(header: header) as NSFont,
                                                                      .paragraphStyle: p])
        for run in format.runs {
            let len = s.length
            let start = max(0, min(run.start, len)), end = max(start, min(run.start + run.length, len))
            guard end > start else { continue }
            s.addAttribute(.font, value: EditorBlockHeights.tableCellFont(header: header, run: run) as NSFont,
                           range: NSRange(location: start, length: end - start))
        }
        let storage = NSTextContentStorage()
        let manager = NSTextLayoutManager()
        storage.addTextLayoutManager(manager)
        let container = NSTextContainer(size: CGSize(width: width, height: 0))
        container.lineFragmentPadding = 0
        manager.textContainer = container
        storage.attributedString = s
        var starts: [Int] = []
        manager.enumerateTextLayoutFragments(from: manager.documentRange.location, options: [.ensuresLayout]) { frag in
            starts += frag.textLineFragments.filter { $0.characterRange.length > 0 }.map(\.characterRange.location)
            return true
        }
        return starts
    }
    #endif
}
