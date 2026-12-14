import CoreGraphics
import Foundation
import NibFormat
import NibTextLayout
import Testing

/// Manual page breaks (`pageBreak` blocks): the block after one opens the next page, in every mode, in the page view
/// model and in the PDF.
@Suite struct PageBreakTests {
    private func doc() -> TextDocument {
        TextDocument(blocks: [TextBlock(type: .title, text: "Breaks"), TextBlock(type: .paragraph, text: "Page one."),
                              TextBlock(type: .pageBreak), TextBlock(type: .heading1, text: "Page two"),
                              TextBlock(type: .paragraph, text: "More."), TextBlock(type: .pageBreak), TextBlock(type: .pageBreak),
                              TextBlock(type: .paragraph, text: "Page four.")])
    }

    @Test(arguments: [PaginationMode.wholeBlocks, .splitLines])
    func theBlockAfterABreakOpensTheNextPage(mode: PaginationMode) {
        let r = TextPaginator.paginate(doc(), setup: .a4, mode: mode, style: .pageView)
        #expect(r.pages.count == 4)
        #expect(r.pages[1].slices.first?.blockIndex == 3)
        #expect(r.pages[1].slices.first?.y == 0)
        #expect(r.pages[2].slices.map(\.blockIndex) == [6])
        #expect(r.pages[3].slices.first?.blockIndex == 7)
    }

    @Test func aBreakAtTheEndMakesNoEmptyPage() {
        let d = TextDocument(blocks: [TextBlock(type: .paragraph, text: "x"), TextBlock(type: .pageBreak)])
        #expect(TextPaginator.paginate(d, setup: .a4, mode: .wholeBlocks).pages.count == 1)
        // As the editor saves it: an empty paragraph after the last break, for the caret.
        let saved = TextDocument(blocks: [TextBlock(type: .paragraph, text: "x"), TextBlock(type: .pageBreak),
                                          TextBlock(type: .paragraph)])
        #expect(TextExportPages.paginate(saved).pages.count == 1)
        let typed = TextDocument(blocks: [TextBlock(type: .paragraph, text: "x"), TextBlock(type: .pageBreak),
                                          TextBlock(type: .paragraph, text: "y")])
        #expect(TextExportPages.paginate(typed).pages.count == 2)
    }

    @Test func aHeadingBeforeABreakStays() {
        // A heading near the page bottom with a break after it: the break ends the page, so the heading need not move.
        var blocks = [TextBlock(type: .title, text: "T")]
        for i in 0..<60 { blocks.append(TextBlock(type: .paragraph, text: "Line \(i)")) }
        let probe = TextPaginator.paginate(TextDocument(blocks: blocks), setup: .a4, mode: .wholeBlocks, style: .pageView)
        let lastOnFirst = probe.pages[0].slices.last!.blockIndex
        // Put a heading as the last block that still fits on page 1, then a break.
        blocks.insert(TextBlock(type: .heading2, text: "Heading"), at: lastOnFirst)
        blocks.insert(TextBlock(type: .pageBreak), at: lastOnFirst + 1)
        let r = TextPaginator.paginate(TextDocument(blocks: blocks), setup: .a4, mode: .wholeBlocks, style: .pageView)
        let headingPage = r.pages.firstIndex { $0.slices.contains { $0.blockIndex == lastOnFirst } }
        let breakPage = r.pages.firstIndex { $0.slices.contains { $0.blockIndex == lastOnFirst + 1 } }
        #expect(headingPage == breakPage)
    }

    @Test func pageViewModelAgreesWithBreaks() {
        let view = PageViewLayout(setup: .a4, gap: 12)
        let r = TextPaginator.paginate(doc(), setup: .a4, mode: .wholeBlocks, style: .pageView)
        let (_, editor) = pushPasses(r, view: view, passes: 1)
        let report = PageViewCheck.compare(r, view: view, editor: editor)
        #expect(report.pageMismatches == 0, "\(report)")
        #expect(report.offsetMismatches == 0, "\(report)")
        #expect(report.overflowPages == 0, "\(report)")
    }

    @Test func storedTypeRoundTrips() throws {
        let back = try JSONDecoder().decode(TextDocument.self, from: JSONEncoder().encode(doc()))
        #expect(back.blocks[2].type == .pageBreak)
        #expect(back.blocks[2].type.isAtomic)
        let json = String(decoding: try JSONEncoder().encode(TextBlock(id: "P", type: .pageBreak)), as: UTF8.self)
        #expect(json.contains("\"pageBreak\""))
        #expect(!json.contains("\"text\""))
    }
}
