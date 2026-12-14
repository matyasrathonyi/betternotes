import CoreGraphics
import Foundation
import NibFormat
@testable import NibTextLayout
import Testing

/// Column widths (`columnWidths`) and the header row repeated on each page a table runs
/// onto (`repeatHeader`).
@Suite struct TableColumnsTests {
    let width = PageSetup.a4.bodyRect.width

    @Test func widthsShareTheTableInProportion() {
        let w = EditorBlockHeights.tableColumnWidths([1, 3], columns: 2, width: 400)
        #expect(w == [100, 300])
        #expect(EditorBlockHeights.tableColumnWidths(nil, columns: 4, width: 400) == [100, 100, 100, 100])
        // A count that is not the table's, or a value that is not positive: equal columns.
        #expect(EditorBlockHeights.tableColumnWidths([1, 2, 3], columns: 2, width: 400) == [200, 200])
        #expect(EditorBlockHeights.tableColumnWidths([1, 0], columns: 2, width: 400) == [200, 200])
    }

    @Test func aNarrowColumnWrapsItsCellAndTheRowGrows() {
        let rows = [["Head", "Head"], [String(repeating: "word ", count: 20), "x"]]
        let equal = EditorBlockHeights.tableHeights(rows, width: width)
        let narrow = EditorBlockHeights.tableHeights(rows, columnWeights: [0.15, 0.85], width: width)
        #expect(narrow.columnWidths[0] < equal.columnWidths[0])
        #expect(narrow.contentHeights[1] > equal.contentHeights[1])
        #expect(abs(narrow.columnWidths.reduce(0, +) - width) < 1e-9)
        // Reuse: other widths measure again.
        #expect(EditorBlockHeights.tableHeights(rows, columnWeights: [0.15, 0.85], width: width, reusing: equal) == narrow)
    }

    @Test func fieldsRoundTripAndBadWidthsReadAsAbsent() throws {
        var t = TextBlock(id: "T", type: .table, rows: [["a", "b"]])
        t.columnWidths = [0.25, 0.75]
        t.repeatHeader = false
        let back = try JSONDecoder().decode(TextBlock.self, from: JSONEncoder().encode(t))
        #expect(back.columnWidths == [0.25, 0.75])
        #expect(back.repeatHeader == false)
        let bad = try JSONDecoder().decode(TextBlock.self, from: Data(#"{"id":"T","type":"table","rows":[["a"]],"columnWidths":[1,-2],"repeatHeader":"yes"}"#.utf8))
        #expect(bad.columnWidths == nil)
        #expect(bad.repeatHeader == nil)
        #expect(EditorBlockHeights.repeatsHeader(bad) == false) // one row: nothing to repeat
        #expect(EditorBlockHeights.repeatsHeader(TextBlock(type: .table, rows: [["h"], ["r"]])))
    }

    /// Every later page of a split table opens with the header row: the slice says how tall, its height includes it,
    /// and the rows below still sum to the table.
    @Test func laterPagesOpenWithTheHeaderRow() {
        for mode in [PaginationMode.splitLines, .wholeBlocks] {
            let doc = TextSamples.cells()
            let result = TextPaginator.paginate(doc, setup: .a4, mode: mode)
            let index = doc.blocks.lastIndex { $0.type == .table }!
            let b = result.layout.blocks[index]
            #expect(b.repeatedHeader == b.unitHeights[0])
            let slices = result.pages.flatMap { $0.slices.filter { $0.blockIndex == index } }
            #expect(slices.count >= 2)
            #expect(slices[0].header == 0)
            for s in slices.dropFirst() {
                #expect(s.header == b.repeatedHeader)
                #expect(abs(s.height - s.header - b.height(of: s.units)) < 1e-9)
                #expect(s.y + s.height <= PageSetup.a4.bodyRect.height + 1e-6)
            }
            #expect(slices.map(\.units.count).reduce(0, +) == b.unitCount)
            // Off: no header on later pages.
            var off = doc
            off.blocks[index].repeatHeader = false
            let plain = TextPaginator.paginate(off, setup: .a4, mode: mode)
            #expect(plain.pages.flatMap(\.slices).filter { $0.blockIndex == index }.allSatisfy { $0.header == 0 })
            #expect(TextPageRenderer.pdf(result).count > 1000)
        }
    }

    /// The page view opens room for the header in the gap before each row that starts a later page.
    @Test func gapsHoldTheRepeatedHeader() {
        let doc = TextSamples.cells()
        let setup = PageSetup.a4
        let result = TextPaginator.paginate(doc, setup: setup, mode: .wholeBlocks, style: .pageView)
        let view = PageViewLayout(setup: setup)
        let gaps = PageViewPushes.tableGaps(result, view: view)
        let index = doc.blocks.lastIndex { $0.type == .table }!
        let b = result.layout.blocks[index]
        let mine = gaps[doc.blocks[index].id] ?? [:]
        #expect(!mine.isEmpty)
        for g in mine.values { #expect(g >= b.repeatedHeader) }
    }

    /// A header row never stands alone at the bottom of a page.
    @Test func theHeaderIsNotLeftAloneAtAPageBottom() {
        let rows = [["Header"]] + (0..<60).map { ["Row \($0)"] }
        var blocks = [TextBlock(type: .title, text: "T")]
        // Fill most of the page so only about one row fits under the paragraphs.
        for _ in 0..<30 { blocks.append(TextBlock(type: .paragraph, text: "Line")) }
        blocks.append(TextBlock(type: .table, rows: rows))
        for extra in 0..<12 {
            var doc = TextDocument(blocks: blocks)
            doc.blocks.insert(contentsOf: Array(repeating: TextBlock(type: .paragraph, text: "More"), count: extra), at: 1)
            let result = TextPaginator.paginate(doc, setup: .a4, mode: .splitLines)
            let index = doc.blocks.count - 1
            let first = result.pages.flatMap(\.slices).first { $0.blockIndex == index }!
            #expect(first.units != 0..<1, "only the header row at a page bottom with \(extra) extra lines")
        }
    }

    /// A heading right before a split table with a repeated header stays on the page of the table's first rows (the
    /// heading used to count only the header row and was left alone when the header moved on).
    @Test func aHeadingBeforeTheTableIsNotLeftAlone() {
        let rows = [["Header"]] + (0..<60).map { ["Row \($0)"] }
        // Fillers, then a paragraph whose space after moves the heading down a point at a time, so some run leaves room
        // for the heading and the header row but not for the next row.
        for extra in 0..<400 {
            var blocks = [TextBlock(type: .title, text: "T")]
            for _ in 0..<(18 + extra / 40) { blocks.append(TextBlock(type: .paragraph, text: "Line")) }
            var spacer = TextBlock(type: .paragraph, text: "Spacer")
            spacer.paragraphFormat.spaceAfter = Double(extra % 40)
            blocks.append(spacer)
            blocks.append(TextBlock(type: .heading2, text: "Before the table"))
            blocks.append(TextBlock(type: .table, rows: rows))
            let doc = TextDocument(blocks: blocks)
            let result = TextPaginator.paginate(doc, setup: .a4, mode: .splitLines)
            let pageOf = { (index: Int) in result.pages.firstIndex { $0.slices.contains { $0.blockIndex == index } } }
            #expect(pageOf(blocks.count - 2) == pageOf(blocks.count - 1), "heading alone with \(extra) extra lines")
        }
    }
}
