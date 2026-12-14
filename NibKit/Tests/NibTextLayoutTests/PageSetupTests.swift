import CoreGraphics
import NibFormat
import NibTextLayout
import Testing

/// The stored page setup (`TextDocument.page`) drives the paginator and the page view geometry.
@Suite struct PageSetupTests {
    @Test func anEmptyFormatIsTheOldPageViewPaper() {
        #expect(PageSetup(TextPageFormat()) == .a4)
    }

    @Test func aPagelessDocumentExportsThePagesOfItsPageSetup() {
        // Pageless is how the editor shows the document; PDF export paginates with the stored paper, margins and bands.
        var doc = SampleDocs.mixed()
        doc.page = TextPageFormat(paper: .a5, margins: TextPageMargins(all: 54),
                                  footer: TextPageBand(text: TextPageBand.pageField, align: .center))
        let pages = TextExportPages.paginate(doc)
        doc.page.pageless = true
        let pageless = TextExportPages.paginate(doc)
        #expect(pageless.pages.count == pages.pages.count)
        #expect(pageless.setup.paper == pages.setup.paper && pageless.setup.bodyRect == pages.setup.bodyRect)
        #expect(pageless.pages.map { $0.slices.map(\.blockIndex) } == pages.pages.map { $0.slices.map(\.blockIndex) })
        #expect(pageless.setup.footerHeight == pages.setup.footerHeight)
    }

    @Test func formatGivesPaperAndBody() {
        let s = PageSetup(TextPageFormat(paper: .letter, orientation: .landscape, margins: TextPageMargins(top: 36, left: 54, bottom: 90, right: 18)))
        #expect(s.paper == Size(w: 792, h: 612))
        #expect(s.bodyRect == CGRect(x: 54, y: 36, width: 792 - 72, height: 612 - 126))
    }

    @Test func smallerPaperMakesMorePages() {
        let doc = SampleDocs.mixed()
        let a4 = TextPaginator.paginate(doc, setup: PageSetup(TextPageFormat()), mode: .wholeBlocks, style: .pageView)
        let a5 = TextPaginator.paginate(doc, setup: PageSetup(TextPageFormat(paper: .a5)), mode: .wholeBlocks, style: .pageView)
        let wide = TextPaginator.paginate(doc, setup: PageSetup(TextPageFormat(margins: TextPageMargins(all: 18))), mode: .wholeBlocks,
                                          style: .pageView)
        #expect(a5.pages.count > a4.pages.count)
        #expect(wide.pages.count <= a4.pages.count)
        // On a long document narrow margins save pages.
        let sixty = SampleDocs.sixtyPages()
        let sixtyA4 = TextPaginator.paginate(sixty, setup: PageSetup(TextPageFormat()), mode: .wholeBlocks, style: .pageView)
        let sixtyWide = TextPaginator.paginate(sixty, setup: PageSetup(TextPageFormat(margins: TextPageMargins(all: 18))),
                                               mode: .wholeBlocks, style: .pageView)
        #expect(sixtyWide.pages.count < sixtyA4.pages.count)
        // Every block is placed once from its start, whatever the paper.
        for r in [a4, a5, wide] {
            let starts = r.pages.flatMap(\.slices).filter { $0.units.lowerBound == 0 }.map(\.blockIndex)
            #expect(starts == Array(0..<doc.blocks.count))
            for page in r.pages { for s in page.slices { #expect(s.y + s.height <= r.setup.bodyRect.height + 0.5 || s.height > r.setup.bodyRect.height) } }
        }
    }

    @Test func pageViewAgreesOnEveryPaper() {
        for format in [TextPageFormat(paper: .letter), TextPageFormat(paper: .a5, orientation: .landscape),
                       TextPageFormat(paper: .legal, margins: TextPageMargins(top: 36, left: 90, bottom: 36, right: 90))] {
            let setup = PageSetup(format)
            let view = PageViewLayout(setup: setup, gap: 12)
            let result = TextPaginator.paginate(SampleDocs.mixed(), setup: setup, mode: .wholeBlocks, style: .pageView)
            let (_, editor) = pushPasses(result, view: view, passes: 2)
            let report = PageViewCheck.compare(result, view: view, editor: editor)
            #expect(report.pageMismatches == 0, "\(format.paper?.name ?? "A4"): \(report)")
            #expect(report.offsetMismatches == 0, "\(format.paper?.name ?? "A4"): \(report)")
        }
    }
}

/// Headers and footers move the body only when they reach past the margin, and the PDF draws them on every page.
@Suite struct PageBandLayoutTests {
    @Test func aOneLineHeaderFitsTheInchMargin() {
        let s = PageSetup(TextPageFormat(header: TextPageBand(text: "Report"), footer: TextPageBand(text: "{page}", align: .center)))
        #expect(s.headerHeight == 0 && s.footerHeight == 0)
        #expect(s.bodyRect == PageSetup.a4.bodyRect)
        let r = PageBands.rect(.footer, page: 4, pages: 9, setup: s)
        #expect(r != nil && abs(r!.maxY - (s.paper.h - PageBands.edge)) < 0.001)
    }

    @Test func aTallHeaderOrSmallMarginPushesTheBody() {
        let lines = TextPageBand(text: "One\nTwo\nThree\nFour")
        let tall = PageSetup(TextPageFormat(header: lines))
        #expect(tall.headerHeight > 0)
        #expect(tall.bodyRect.minY > 72)
        let small = PageSetup(TextPageFormat(margins: TextPageMargins(all: 18), footer: TextPageBand(text: "{page}")))
        #expect(small.footerHeight > 0)
        #expect(abs(small.bodyRect.maxY - (small.paper.h - PageBands.edge - PageBands.height(TextPageBand(text: "{page}"), width: small.bodyRect.width) - PageBands.gap)) < 0.001)
    }

    @Test func pdfShowsPageNumbersOnEveryPageButTheFirstWhenAsked() throws {
        let format = TextPageFormat(footer: TextPageBand(text: "Page {page} of {pages}"), differentFirstPage: true)
        let result = TextPaginator.paginate(SampleDocs.mixed(), setup: PageSetup(format), mode: .splitLines)
        let pdf = TextPageRenderer.pdf(result)
        let doc = try #require(CGPDFDocument(CGDataProvider(data: pdf as CFData)!))
        #expect(doc.numberOfPages == result.pages.count)
        // Page 2 has ink in the footer band, page 1 none.
        func inkInFooter(_ index: Int) -> Bool {
            guard let img = TextPageRenderer.image(index, of: result, scale: 1) else { return false }
            let r = PageBands.rect(.footer, page: 1, pages: result.pages.count, setup: result.setup)!
            return darkPixels(img, in: r) > 0
        }
        #expect(!inkInFooter(0))
        #expect(inkInFooter(1))
    }
}

/// Pixels darker than mid grey inside `rect` (page points, y down, image at 1 px a point).
func darkPixels(_ image: CGImage, in rect: CGRect) -> Int {
    let w = image.width, h = image.height
    var data = [UInt8](repeating: 0, count: w * h * 4)
    let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    var n = 0
    for y in max(0, Int(rect.minY))..<min(h, Int(rect.maxY.rounded(.up))) {
        for x in max(0, Int(rect.minX))..<min(w, Int(rect.maxX.rounded(.up))) {
            let i = (y * w + x) * 4
            if Int(data[i]) + Int(data[i + 1]) + Int(data[i + 2]) < 3 * 128 { n += 1 }
        }
    }
    return n
}
