import CoreGraphics
import Foundation
import NibFormat
import NibRender
import Testing

/// A `w` x `h` pixel image: opaque black in its top half, transparent below.
func topHalfBlack(_ w: Int, _ h: Int) throws -> CGImage {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
    // Bitmap contexts are y up: the top half is the upper y range.
    ctx.fill(CGRect(x: 0, y: h / 2, width: w, height: h - h / 2))
    return try #require(ctx.makeImage())
}

@Suite struct PDFExporterTests {
    @Test func writesOnePagePerNotebookPageWithItsSize() throws {
        let src = CGSize(width: 200, height: 100)
        let f = try PDFFixture([(src, nil, redWithBlueCorner(src))]); defer { f.cleanup() }
        let out = f.root.appending(path: "export.pdf")
        let pages = [
            PDFExporter.Page(size: .letter, paper: .template(.lined, spacing: 24)),
            PDFExporter.Page(size: Size(w: 200, h: 100), paper: f.paper()),
            PDFExporter.Page(size: .a4, paper: .blank),
        ]
        var asked: [Int] = []
        let ink = try topHalfBlack(400, 400)
        try PDFExporter.write(to: out, pages: pages, title: "Export test", assetRoot: f.root) { i in
            asked.append(i)
            return i == 2 ? PDFExporter.Ink(image: ink, rect: CGRect(x: 50, y: 50, width: 100, height: 100)) : nil
        }
        #expect(asked == [0, 1, 2])

        let doc = try #require(CGPDFDocument(out as CFURL))
        #expect(doc.numberOfPages == 3)
        let boxes = (1...3).compactMap { doc.page(at: $0)?.getBoxRect(.mediaBox).size }
        let want = [Size.letter, Size(w: 200, h: 100), Size.a4]
        #expect(boxes.count == 3)
        for (s, w) in zip(boxes, want) { #expect(abs(s.width - w.w) < 0.01 && abs(s.height - w.h) < 0.01) }

        // Read it back as paper: the imported page keeps its orientation, the ink sits where it was.
        let reread = f.root.appending(path: "assets/export.pdf")
        try FileManager.default.copyItem(at: out, to: reread)
        let page2 = try #require(PaperRenderer.makeImage(.pdf(asset: "assets/export.pdf", pageIndex: 1),
                                                         pageSize: Size(w: 200, h: 100), pixelWidth: 200,
                                                         assetRoot: f.root))
        #expect(isBlue(pixelAt(page2, 5, 5)))
        #expect(isRed(pixelAt(page2, 195, 95)))
        let page3 = try #require(PaperRenderer.makeImage(.pdf(asset: "assets/export.pdf", pageIndex: 2),
                                                         pageSize: .a4, pixelWidth: 595, assetRoot: f.root))
        let inkTop = pixelAt(page3, 100, 70)
        let inkBottom = pixelAt(page3, 100, 130)
        #expect(inkTop[0] < 30 && inkTop[1] < 30 && inkTop[2] < 30)
        #expect(isWhite(inkBottom))
        #expect(isWhite(pixelAt(page3, 20, 20)))
    }

    /// Objects are drawn as vector passes around the ink, in page points with y down: the
    /// one below the ink is covered by it, the one above covers the ink; a page with objects and no
    /// ink still gets them.
    @Test func vectorPassesDrawAroundTheInkInPageOrder() throws {
        let f = try PDFFixture([(CGSize(width: 10, height: 10), nil, { _ in })]); defer { f.cleanup() }
        let out = f.root.appending(path: "vector.pdf")
        let pages = [PDFExporter.Page(size: .a4, paper: .blank), PDFExporter.Page(size: .a4, paper: .blank)]
        let ink = try topHalfBlack(400, 400)
        var order: [String] = []
        try PDFExporter.write(to: out, pages: pages, assetRoot: f.root) { i in
            let red: (CGContext) -> Void = { ctx in
                order.append("below\(i)")
                ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
                ctx.fill(CGRect(x: 50, y: 50, width: 100, height: 100))
            }
            let blue: (CGContext) -> Void = { ctx in
                order.append("above\(i)")
                ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
                ctx.fill(CGRect(x: 120, y: 60, width: 20, height: 20))
            }
            return i == 0
                ? PDFExporter.Ink(image: ink, rect: CGRect(x: 50, y: 50, width: 100, height: 100), below: red, above: blue)
                : PDFExporter.Ink(image: nil, rect: .zero, below: red, above: nil)
        }
        #expect(order == ["below0", "above0", "below1"])
        let reread = f.root.appending(path: "assets/vector.pdf")
        try FileManager.default.copyItem(at: out, to: reread)
        let first = try #require(PaperRenderer.makeImage(.pdf(asset: "assets/vector.pdf", pageIndex: 0),
                                                         pageSize: .a4, pixelWidth: 595, assetRoot: f.root))
        let inkOverRed = pixelAt(first, 70, 70)
        #expect(inkOverRed[0] < 30 && inkOverRed[1] < 30 && inkOverRed[2] < 30)
        #expect(isRed(pixelAt(first, 70, 130)))
        #expect(isBlue(pixelAt(first, 130, 70)))
        let second = try #require(PaperRenderer.makeImage(.pdf(asset: "assets/vector.pdf", pageIndex: 1),
                                                          pageSize: .a4, pixelWidth: 595, assetRoot: f.root))
        #expect(isRed(pixelAt(second, 100, 100)))
    }

    @Test func importedPagesStayVector() throws {
        // The exported PDF draws the source page as PDF content, not as a bitmap: no image XObjects
        // appear on a page without ink.
        let src = CGSize(width: 200, height: 100)
        let f = try PDFFixture([(src, nil, redWithBlueCorner(src))]); defer { f.cleanup() }
        let out = f.root.appending(path: "vector.pdf")
        try PDFExporter.write(to: out, pages: [PDFExporter.Page(size: Size(w: 200, h: 100), paper: f.paper())],
                              assetRoot: f.root) { _ in nil }
        let doc = try #require(CGPDFDocument(out as CFURL))
        let page = try #require(doc.page(at: 1))
        let resources = try #require(page.dictionary.flatMap { d -> CGPDFDictionaryRef? in
            var r: CGPDFDictionaryRef?
            return CGPDFDictionaryGetDictionary(d, "Resources", &r) ? r : nil
        })
        var xobjects: CGPDFDictionaryRef?
        var imageCount = 0
        if CGPDFDictionaryGetDictionary(resources, "XObject", &xobjects), let xobjects {
            CGPDFDictionaryApplyBlock(xobjects, { _, object, _ in
                var stream: CGPDFStreamRef?
                if CGPDFObjectGetValue(object, .stream, &stream), let stream, let dict = CGPDFStreamGetDictionary(stream) {
                    var subtype: UnsafePointer<CChar>?
                    if CGPDFDictionaryGetName(dict, "Subtype", &subtype), let subtype, String(cString: subtype) == "Image" {
                        imageCount += 1
                    }
                }
                return true
            }, nil)
        }
        #expect(imageCount == 0)
    }

    @Test func inkScaleIsCappedForHugePages() {
        #expect(PDFExporter.inkScale(for: CGRect(x: 0, y: 0, width: 612, height: 792)) == 4)
        #expect(PDFExporter.inkScale(for: CGRect(x: 0, y: 0, width: 4096, height: 100)) == 2)
    }

    @Test func noPagesThrows() {
        let url = FileManager.default.temporaryDirectory.appending(path: "nib-empty-\(UUID().uuidString).pdf")
        #expect(throws: (any Error).self) { try PDFExporter.write(to: url, pages: [], assetRoot: nil) { _ in nil } }
    }
}
