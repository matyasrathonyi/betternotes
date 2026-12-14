import CoreGraphics
import Foundation
import ImageIO
import NibFormat
import NibTextLayout
import Testing
#if canImport(PDFKit)
import PDFKit
#endif

/// CPU time of the calling thread. Tests that use it are synchronous, so the whole measure runs on one thread.
func threadCPUSeconds() -> Double {
    var ts = timespec()
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
    return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1e9
}

/// Every block's slices, in page order.
func slicesByBlock(_ pages: [TextPage]) -> [Int: [(page: Int, slice: PageSlice)]] {
    var out: [Int: [(page: Int, slice: PageSlice)]] = [:]
    for p in pages { for s in p.slices { out[s.blockIndex, default: []].append((p.index, s)) } }
    return out
}

@Suite struct TextPaginatorTests {
    static let setups: [(String, PageSetup)] = [("A4", .a4), ("Letter", .letter)]

    @Test func sixtyPageDocumentLandsNearSixtyA4Pages() {
        let doc = SampleDocs.sixtyPages()
        let result = TextPaginator.paginate(doc, setup: .a4, mode: .splitLines, assets: SampleDocs.assets())
        print("paginator: \(doc.blocks.count) blocks, A4 splitLines \(result.pages.count) pages")
        #expect((58...66).contains(result.pages.count))   // 62 on a Mac, macOS 27
    }

    @Test(arguments: [PaginationMode.splitLines, .wholeBlocks])
    func pageBreaksAreStableAcrossRuns(mode: PaginationMode) {
        let doc = SampleDocs.sixtyPages()
        for (_, setup) in Self.setups {
            let a = TextPaginator.paginate(doc, setup: setup, mode: mode, assets: SampleDocs.assets())
            let b = TextPaginator.paginate(doc, setup: setup, mode: mode, assets: SampleDocs.assets())
            #expect(a.pages == b.pages)
            // Paginating the same measured layout again gives the same pages too.
            #expect(TextPaginator.paginate(a.layout, mode: mode) == a.pages)
        }
    }

    @Test(arguments: [PaginationMode.splitLines, .wholeBlocks])
    func noBlockIsLostOrDuplicated(mode: PaginationMode) {
        for doc in [SampleDocs.sixtyPages(), SampleDocs.mixed()] {
            for (name, setup) in Self.setups {
                let result = TextPaginator.paginate(doc, setup: setup, mode: mode, assets: SampleDocs.assets())
                let byBlock = slicesByBlock(result.pages)
                #expect(byBlock.count == doc.blocks.count, "\(name): \(byBlock.count) of \(doc.blocks.count) blocks placed")
                // Blocks appear in document order and pages are numbered in order.
                let order = result.pages.flatMap { $0.slices.map(\.blockIndex) }
                #expect(order == order.sorted())
                #expect(result.pages.map(\.index) == Array(result.pages.indices))
                for (i, slices) in byBlock {
                    let layout = result.layout.blocks[i]
                    #expect(slices.allSatisfy { $0.slice.blockID == doc.blocks[i].id })
                    // The slices' units cover 0..<unitCount exactly once, in order, on consecutive pages.
                    var next = 0
                    for (k, item) in slices.enumerated() {
                        #expect(item.slice.units.lowerBound == next, "\(name) block \(i)")
                        next = item.slice.units.upperBound
                        if k > 0 { #expect(item.page == slices[k - 1].page + 1) }
                    }
                    #expect(next == layout.unitCount, "\(name) block \(i): \(next) of \(layout.unitCount) units")
                    if slices.count == 1 { #expect(slices[0].slice.part == .whole) }
                }
            }
        }
    }

    @Test(arguments: [PaginationMode.splitLines, .wholeBlocks])
    func slicesStayInsideTheBody(mode: PaginationMode) {
        let result = TextPaginator.paginate(SampleDocs.sixtyPages(), setup: .a4, mode: mode, assets: SampleDocs.assets())
        let bodyH = PageSetup.a4.bodyRect.height
        for page in result.pages {
            #expect(!page.slices.isEmpty)
            for s in page.slices {
                #expect(s.y >= 0)
                #expect(s.y + s.height <= bodyH + 0.001, "page \(page.index) block \(s.blockIndex) ends at \(s.y + s.height)")
            }
            // Slices do not overlap.
            for (a, b) in zip(page.slices, page.slices.dropFirst()) { #expect(b.y >= a.y + a.height - 0.001) }
        }
    }

    @Test func splitParagraphsKeepOrphanAndWidowLines() {
        let result = TextPaginator.paginate(SampleDocs.sixtyPages(), setup: .a4, mode: .splitLines, assets: SampleDocs.assets())
        var splits = 0
        for (i, slices) in slicesByBlock(result.pages) where slices.count > 1 {
            let layout = result.layout.blocks[i]
            guard layout.kind == .text else { continue }
            splits += 1
            #expect(slices.first!.slice.units.count >= layout.minFirstUnits, "block \(i) leaves an orphan")
            #expect(slices.last!.slice.units.count >= layout.minLastUnits, "block \(i) leaves a widow")
            #expect(slices.allSatisfy { if case .lines = $0.slice.part { true } else { false } })
        }
        // The rule is exercised: the sample has many paragraphs crossing page edges.
        #expect(splits >= 10, "only \(splits) paragraphs split")
    }

    @Test func longTableSplitsByRows() {
        let result = TextPaginator.paginate(SampleDocs.sixtyPages(), setup: .a4, mode: .splitLines, assets: SampleDocs.assets())
        let tables = slicesByBlock(result.pages).filter { result.layout.blocks[$0.key].kind == .table }
        #expect(tables.count == 5)
        let split = tables.values.filter { $0.count > 1 }
        #expect(!split.isEmpty)
        for slices in split {
            #expect(slices.allSatisfy { if case .rows = $0.slice.part { true } else { false } })
        }
    }

    @Test(arguments: [PaginationMode.splitLines, .wholeBlocks])
    func headingsStayWithTheBlockAfterThem(mode: PaginationMode) {
        let doc = SampleDocs.sixtyPages()
        let result = TextPaginator.paginate(doc, setup: .a4, mode: mode, assets: SampleDocs.assets())
        for page in result.pages.dropLast() {
            let last = page.slices.last!
            #expect(doc.blocks[last.blockIndex].type.headingLevel == nil, "page \(page.index) ends with a heading")
        }
    }

    /// In the page view's mode a text block moves whole unless it is taller than a page; tables split between rows.
    @Test func wholeBlockModeSplitsOnlyTablesAndBlocksTallerThanAPage() {
        let result = TextPaginator.paginate(SampleDocs.sixtyPages(), setup: .a4, mode: .wholeBlocks, assets: SampleDocs.assets())
        let bodyH = PageSetup.a4.bodyRect.height
        for (i, slices) in slicesByBlock(result.pages) where slices.count > 1 {
            let b = result.layout.blocks[i]
            #expect(b.kind == .table || b.height > bodyH, "block \(i) split in wholeBlocks mode")
        }
        let split = TextPaginator.paginate(SampleDocs.sixtyPages(), setup: .a4, mode: .splitLines, assets: SampleDocs.assets())
        print("paginator: A4 wholeBlocks \(result.pages.count) pages, splitLines \(split.pages.count) pages")
        #expect(result.pages.count >= split.pages.count)
    }

    /// A table that does not fit the rest of a page starts there and goes on at the next page's top, split between
    /// rows, in both modes; no slice of it runs past a page's bottom and no row repeats.
    @Test(arguments: [PaginationMode.splitLines, .wholeBlocks])
    func tablesSplitBetweenRowsWhereThePageEnds(mode: PaginationMode) {
        let bodyH = PageSetup.a4.bodyRect.height
        for doc in [SampleDocs.sixtyPages(), SampleDocs.tables()] {
            let result = TextPaginator.paginate(doc, setup: .a4, mode: mode, style: .pageView, assets: SampleDocs.assets())
            var splitTables = 0
            for (i, slices) in slicesByBlock(result.pages) where result.layout.blocks[i].kind == .table {
                let b = result.layout.blocks[i]
                var next = 0
                for s in slices.map(\.slice) {
                    #expect(s.units.lowerBound == next, "rows of table \(i) skip or repeat")
                    next = s.units.upperBound
                    #expect(s.y + s.height <= bodyH + 1e-6, "table \(i) runs past a page's bottom")
                }
                #expect(next == b.unitCount)
                if slices.count > 1 {
                    splitTables += 1
                    #expect(slices.dropFirst().allSatisfy { $0.slice.y == 0 }, "a table's later pieces open their pages")
                }
            }
            #expect(splitTables >= 2, "\(mode): only \(splitTables) tables split")
        }
    }

    @Test func imageTallerThanAPageIsScaledToFit() {
        let result = TextPaginator.paginate(SampleDocs.sixtyPages(), setup: .a4, mode: .splitLines, assets: SampleDocs.assets())
        let images = result.layout.blocks.filter { $0.type == .image }
        #expect(images.count == 10)
        #expect(images.allSatisfy { $0.height <= PageSetup.a4.bodyRect.height })
        #expect(images.contains { $0.height == PageSetup.a4.bodyRect.height })
    }

    @Test func numberedListsCountLikeTheEditor() throws {
        // Two numbered items, two nested ones, then the outer list continues at 3.
        let result = TextPaginator.paginate(SampleDocs.mixed(), setup: .a4)
        let doc = SampleDocs.mixed()
        let third = try #require(doc.blocks.firstIndex { $0.text == "Third step" })
        let nested = try #require(doc.blocks.firstIndex { $0.text == "Nested step b" })
        #expect(result.layout.blocks[third].markerText == "3.")
        #expect(result.layout.blocks[nested].markerText == "2.")
    }

    @Test func paginatingSixtyPagesStaysUnderTheCPUBound() {
        let doc = SampleDocs.sixtyPages()
        let assets = SampleDocs.assets()
        _ = TextPaginator.paginate(doc, setup: .a4, assets: assets)   // warm the font caches of the process
        var best = Double.infinity
        var pages = 0
        for _ in 0..<3 {
            let start = threadCPUSeconds()
            pages = TextPaginator.paginate(doc, setup: .a4, assets: assets).pages.count
            best = min(best, threadCPUSeconds() - start)
        }
        print("paginator: measure and paginate \(pages) pages, best of 3: \(Int(best * 1000)) ms thread CPU")
        // Measured 41 to 59 ms on a Mac (Debug build); the bound leaves room for a loaded Mac and a parallel run.
        #expect(best < 1.0)
    }

    @Test func pdfHasOnePageForEveryPageWithTheRightText() throws {
        let doc = SampleDocs.mixed()
        for (_, setup) in Self.setups {
            let result = TextPaginator.paginate(doc, setup: setup, assets: SampleDocs.assets())
            let data = TextPageRenderer.pdf(result, assets: SampleDocs.assets(), title: "Mixed")
            let pdf = try #require(CGPDFDocument(CGDataProvider(data: data as CFData)!))
            #expect(pdf.numberOfPages == result.pages.count)
            #expect(result.pages.count >= 2)
            let box = try #require(pdf.page(at: 1)?.getBoxRect(.mediaBox))
            #expect(abs(box.width - setup.paper.w) < 0.01 && abs(box.height - setup.paper.h) < 0.01)
            #if canImport(PDFKit)
            let kit = try #require(PDFDocument(data: data))
            for page in result.pages {
                let text = kit.page(at: page.index)?.string ?? ""
                for s in page.slices where s.part == .whole {
                    let block = doc.blocks[s.blockIndex]
                    guard !block.type.isAtomic, let word = block.text.split(separator: " ").first else { continue }
                    #expect(text.contains(word), "page \(page.index) misses \"\(word)\"")
                }
            }
            let annotations = (0..<kit.pageCount).flatMap { kit.page(at: $0)?.annotations ?? [] }
            #expect(annotations.contains { $0.url?.absoluteString == "https://example.com/nib" })
            #endif
        }
    }

    @Test func renderedPagesHaveInkInsideTheBodyOnly() throws {
        let result = TextPaginator.paginate(SampleDocs.mixed(), setup: .a4, assets: SampleDocs.assets())
        let image = try #require(TextPageRenderer.image(0, of: result, scale: 1, assets: SampleDocs.assets()))
        let px = pixels(image)
        let body = PageSetup.a4.bodyRect
        var inBody = 0, inMargin = 0
        for y in 0..<image.height {
            for x in 0..<image.width {
                let i = (y * image.width + x) * 4
                guard px[i] < 200 || px[i + 1] < 200 || px[i + 2] < 200 else { continue }
                // Bitmap rows run top to bottom in memory.
                let p = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)
                if body.insetBy(dx: -30, dy: -6).contains(p) { inBody += 1 } else { inMargin += 1 }
            }
        }
        #expect(inBody > 5000)
        #expect(inMargin == 0)
    }

    /// Writes PNGs and PDFs for a look by eye when `NIB_PAGINATOR_OUT` names a folder. Writes nothing otherwise.
    @Test func writeSamplesForAReviewer() throws {
        guard let dir = ProcessInfo.processInfo.environment["NIB_PAGINATOR_OUT"] else { return }
        let out = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let assets = SampleDocs.assets()
        let sixty = TextPaginator.paginate(SampleDocs.sixtyPages(), setup: .a4, assets: assets)
        let mixed = TextPaginator.paginate(SampleDocs.mixed(), setup: .a4, assets: assets)
        let whole = TextPaginator.paginate(SampleDocs.mixed(), setup: .letter, mode: .wholeBlocks, assets: assets)
        // A few fixed pages, plus every page with a table split by rows or an image.
        var picks: Set<Int> = [0, 1, 2, 10, 20, 30]
        for page in sixty.pages {
            for s in page.slices {
                if case .rows = s.part { picks.insert(page.index) }
                if sixty.layout.blocks[s.blockIndex].type == .image, s.blockIndex % 3 == 0 { picks.insert(page.index) }
            }
        }
        print("paginator: sample pages \(picks.sorted().map { $0 + 1 })")
        for i in picks.sorted() where i < sixty.pages.count {
            try writePNG(TextPageRenderer.image(i, of: sixty, scale: 1.5, assets: assets), out.appending(path: "sixty-p\(i + 1).png"))
        }
        for i in mixed.pages.indices {
            try writePNG(TextPageRenderer.image(i, of: mixed, scale: 1.5, assets: assets), out.appending(path: "mixed-a4-split-p\(i + 1).png"))
        }
        for i in whole.pages.indices {
            try writePNG(TextPageRenderer.image(i, of: whole, scale: 1.5, assets: assets), out.appending(path: "mixed-letter-whole-p\(i + 1).png"))
        }
        try TextPageRenderer.pdf(sixty, assets: assets, title: "Sixty").write(to: out.appending(path: "sixty.pdf"))
        try TextPageRenderer.pdf(mixed, assets: assets, title: "Mixed").write(to: out.appending(path: "mixed.pdf"))
        let tables = TextPaginator.paginate(SampleDocs.tables(), setup: .a4, assets: assets)
        for i in tables.pages.indices.prefix(3) {
            try writePNG(TextPageRenderer.image(i, of: tables, scale: 1.5, assets: assets), out.appending(path: "tables-pdf-p\(i + 1).png"))
        }
        try TextPageRenderer.pdf(tables, assets: assets, title: "Tables").write(to: out.appending(path: "tables.pdf"))
    }
}

func pixels(_ image: CGImage) -> [UInt8] {
    var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    data.withUnsafeMutableBytes { buf in
        let ctx = CGContext(data: buf.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                            bytesPerRow: image.width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return data
}

func writePNG(_ image: CGImage?, _ url: URL) throws {
    let image = try #require(image)
    let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(dest, image, nil)
    #expect(CGImageDestinationFinalize(dest))
}
