#if canImport(PDFKit) && os(macOS)
import CoreGraphics
import Foundation
import NibFormat
import NibTextLayout
import PDFKit
import Testing

/// PDF export through the paginator: the PDF has the page view's pages, each page's first block where the page view puts
/// it, and the header and footer with their page numbers.
@Suite struct PDFExportTests {
    static let format = TextPageFormat(paper: .letter, margins: TextPageMargins(top: 72, left: 64, bottom: 72, right: 64),
                                       header: TextPageBand(text: "Course notes", align: .center),
                                       footer: TextPageBand(text: "Page {page} of {pages}", align: .right), differentFirstPage: true)

    @Test(arguments: ["mixed", "sixty", "tables"])
    func pdfMatchesThePageViewPageForPage(sample: String) throws {
        var doc = switch sample {
        case "mixed": SampleDocs.mixed()
        case "sixty": SampleDocs.sixtyPages()
        default: SampleDocs.tables()
        }
        doc.page = Self.format
        let assets = SampleDocs.assets()
        // What the page view lays out (TextPageView: the shown blocks, `.wholeBlocks`, `.pageView`).
        let view = TextPaginator.paginate(doc.shown, setup: PageSetup(doc.page), mode: .wholeBlocks, style: .pageView, assets: assets)
        let data = TextExportPages.pdf(doc, assets: assets, title: "x")
        let pdf = try #require(PDFDocument(data: data))
        #expect(pdf.pageCount == view.pages.count)
        let setup = view.setup
        var checked = 0, worst = 0.0
        for page in view.pages {
            let p = try #require(pdf.page(at: page.index))
            #expect(p.bounds(for: .mediaBox).size == CGSize(width: 612, height: 792))
            let text = p.string ?? ""
            if page.index == 0 {
                #expect(!text.contains("Page 1 of"), "different first page: no footer on page 1")
            } else {
                #expect(text.contains("Page \(page.index + 1) of \(view.pages.count)"), "page \(page.index + 1): \(text.suffix(80))")
                #expect(text.contains("Course notes"))
            }
            // The first text slice that starts a block: its first line, where the page view puts its baseline.
            guard let s = page.slices.first(where: { $0.units.lowerBound == 0 && view.layout.blocks[$0.blockIndex].firstBaseline != nil }),
                  let range = view.layout.blocks[s.blockIndex].lineRanges.first else { continue }
            let block = doc.shown.blocks[s.blockIndex]
            let line = (block.text as NSString).substring(with: NSRange(location: range.lowerBound, length: min(range.count, 24)))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.count >= 4, let sel = p.selection(for: (text as NSString).range(of: line)), !sel.bounds(for: p).isEmpty else { continue }
            let baselineDown = setup.bodyRect.minY + s.y + view.layout.blocks[s.blockIndex].firstBaseline!
            let bounds = sel.bounds(for: p)
            // PDF space is y up: the line's glyph box sits around the baseline.
            let baselineUp = setup.paper.h - baselineDown
            let off = abs(bounds.minY - baselineUp)
            worst = max(worst, off)
            #expect(bounds.minY <= baselineUp + 1 && bounds.maxY >= baselineUp, "page \(page.index + 1) '\(line)': \(bounds) baseline \(baselineUp)")
            checked += 1
        }
        print("PDF-MATCH \(sample): pages \(pdf.pageCount)/\(view.pages.count) lines checked \(checked) worst descent \(String(format: "%.1f", worst))")
        #expect(checked > view.pages.count / 2)
    }

    @Test func collapsedToggleChildrenAreLeftOut() {
        let doc = TextDocument(blocks: [TextBlock(type: .toggle, text: "T", collapsed: true), TextBlock(type: .paragraph, text: "hidden", indent: 1),
                                        TextBlock(type: .paragraph, text: "shown")])
        #expect(doc.shown.blocks.map(\.text) == ["T", "shown"])
    }
}
#endif
