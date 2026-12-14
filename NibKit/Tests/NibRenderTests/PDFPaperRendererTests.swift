import CoreGraphics
import Foundation
import PDFKit
import NibFormat
import NibRender
import Testing

/// Writes a PDF built in the test into a temp folder laid out like a package (`assets/test.pdf`).
struct PDFFixture {
    let root: URL
    let asset = "assets/test.pdf"

    /// Each page: media size, optional crop box, and a drawing in PDF space (y up).
    init(_ pages: [(size: CGSize, crop: CGRect?, draw: (CGContext) -> Void)], rotate: [Int: Int] = [:]) throws {
        root = FileManager.default.temporaryDirectory.appending(path: "nib-pdf-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root.appending(path: "assets"), withIntermediateDirectories: true)
        let data = NSMutableData()
        let consumer = try #require(CGDataConsumer(data: data as CFMutableData))
        let ctx = try #require(CGContext(consumer: consumer, mediaBox: nil, nil))
        func box(_ r: CGRect) -> CFData {
            var r = r
            return Data(bytes: &r, count: MemoryLayout<CGRect>.size) as CFData
        }
        for p in pages {
            var info: [CFString: Any] = [kCGPDFContextMediaBox: box(CGRect(origin: .zero, size: p.size))]
            if let crop = p.crop { info[kCGPDFContextCropBox] = box(crop) }
            ctx.beginPDFPage(info as CFDictionary)
            p.draw(ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        var out = data as Data
        if !rotate.isEmpty, let doc = PDFDocument(data: out) {
            for (i, degrees) in rotate { doc.page(at: i)?.rotation = degrees }
            out = try #require(doc.dataRepresentation())
        }
        try out.write(to: root.appending(path: asset))
    }

    func cleanup() { try? FileManager.default.removeItem(at: root) }

    func paper(_ index: Int = 0) -> Paper { .pdf(asset: asset, pageIndex: index) }
}

let red = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
let blue = CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
let green = CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)

/// Red page with a 20 pt blue square in its top-left corner (PDF space is y up).
func redWithBlueCorner(_ size: CGSize) -> (CGContext) -> Void {
    { ctx in
        ctx.setFillColor(red)
        ctx.fill(CGRect(origin: .zero, size: size))
        ctx.setFillColor(blue)
        ctx.fill(CGRect(x: 0, y: size.height - 20, width: 20, height: 20))
    }
}

/// RGBA bytes of one pixel, row 0 at the top.
func pixelAt(_ image: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    var bytes = [UInt8](repeating: 0, count: 4)
    bytes.withUnsafeMutableBytes { buf in
        let ctx = CGContext(data: buf.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
    }
    return bytes
}

func isRed(_ p: [UInt8]) -> Bool { p[0] > 200 && p[1] < 60 && p[2] < 60 }
func isBlue(_ p: [UInt8]) -> Bool { p[2] > 200 && p[0] < 60 && p[1] < 60 }
func isGreen(_ p: [UInt8]) -> Bool { p[1] > 200 && p[0] < 60 && p[2] < 60 }
func isWhite(_ p: [UInt8]) -> Bool { p == [255, 255, 255, 255] }

@Suite struct PDFPaperRendererTests {
    @Test func drawsThePageUprightInPageSpace() throws {
        let size = CGSize(width: 200, height: 100)
        let f = try PDFFixture([(size, nil, redWithBlueCorner(size))]); defer { f.cleanup() }
        let image = try #require(PaperRenderer.makeImage(f.paper(), pageSize: Size(w: 200, h: 100), pixelWidth: 200,
                                                         assetRoot: f.root))
        #expect(image.height == 100)
        #expect(isBlue(pixelAt(image, 5, 5)))
        #expect(isRed(pixelAt(image, 30, 5)))
        #expect(isRed(pixelAt(image, 5, 30)))
        #expect(isRed(pixelAt(image, 195, 95)))
    }

    @Test func sharpAtHigherScale() throws {
        // Twice the pixels: the 20 pt square is 40 px with a crisp edge (vector, not a scaled bitmap).
        let size = CGSize(width: 200, height: 100)
        let f = try PDFFixture([(size, nil, redWithBlueCorner(size))]); defer { f.cleanup() }
        let image = try #require(PaperRenderer.makeImage(f.paper(), pageSize: Size(w: 200, h: 100), pixelWidth: 400,
                                                         assetRoot: f.root))
        #expect(isBlue(pixelAt(image, 38, 38)))
        #expect(isRed(pixelAt(image, 41, 38)))
        #expect(isRed(pixelAt(image, 38, 41)))
    }

    @Test func respectsTheCropBox() throws {
        // Left half red, right half green; the crop box is the right half only.
        let size = CGSize(width: 200, height: 100)
        let f = try PDFFixture([(size, CGRect(x: 100, y: 0, width: 100, height: 100), { ctx in
            ctx.setFillColor(red)
            ctx.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
            ctx.setFillColor(green)
            ctx.fill(CGRect(x: 100, y: 0, width: 100, height: 100))
        })]); defer { f.cleanup() }
        let doc = try #require(PDFAssetCache.shared.document(at: f.root.appending(path: f.asset)))
        #expect(PDFPaperRenderer.displayedSize(of: try #require(doc.page(at: 1))) == CGSize(width: 100, height: 100))
        let image = try #require(PaperRenderer.makeImage(f.paper(), pageSize: Size(w: 100, h: 100), pixelWidth: 100,
                                                         assetRoot: f.root))
        for x in [2, 50, 97] { #expect(isGreen(pixelAt(image, x, 50))) }

        // `box: media` shows the whole page.
        var media = f.paper()
        media.box = "media"
        let full = try #require(PaperRenderer.makeImage(media, pageSize: Size(w: 200, h: 100), pixelWidth: 200,
                                                        assetRoot: f.root))
        #expect(isRed(pixelAt(full, 20, 50)))
        #expect(isGreen(pixelAt(full, 180, 50)))
    }

    @Test func respectsRotation() throws {
        // Rotated 90 degrees clockwise: shown 100 x 200, the blue corner moves to the top right.
        let size = CGSize(width: 200, height: 100)
        let f = try PDFFixture([(size, nil, redWithBlueCorner(size))], rotate: [0: 90]); defer { f.cleanup() }
        let doc = try #require(PDFAssetCache.shared.document(at: f.root.appending(path: f.asset)))
        #expect(PDFPaperRenderer.displayedSize(of: try #require(doc.page(at: 1))) == CGSize(width: 100, height: 200))
        let image = try #require(PaperRenderer.makeImage(f.paper(), pageSize: Size(w: 100, h: 200), pixelWidth: 100,
                                                         assetRoot: f.root))
        #expect(image.height == 200)
        #expect(isBlue(pixelAt(image, 95, 5)))
        #expect(isRed(pixelAt(image, 5, 5)))
        #expect(isRed(pixelAt(image, 50, 195)))
    }

    @Test func picksThePageIndex() throws {
        let size = CGSize(width: 100, height: 100)
        let f = try PDFFixture([
            (size, nil, { $0.setFillColor(red); $0.fill(CGRect(origin: .zero, size: size)) }),
            (size, nil, { $0.setFillColor(green); $0.fill(CGRect(origin: .zero, size: size)) }),
        ]); defer { f.cleanup() }
        let first = try #require(PaperRenderer.makeImage(f.paper(0), pageSize: Size(w: 100, h: 100), pixelWidth: 50,
                                                         assetRoot: f.root))
        let second = try #require(PaperRenderer.makeImage(f.paper(1), pageSize: Size(w: 100, h: 100), pixelWidth: 50,
                                                          assetRoot: f.root))
        #expect(isRed(pixelAt(first, 25, 25)))
        #expect(isGreen(pixelAt(second, 25, 25)))
    }

    @Test func transparentPDFAndMissingAssetsDrawWhite() throws {
        let size = CGSize(width: 100, height: 100)
        let f = try PDFFixture([(size, nil, { _ in })]); defer { f.cleanup() }
        let empty = try #require(PaperRenderer.makeImage(f.paper(), pageSize: Size(w: 100, h: 100), pixelWidth: 50,
                                                         assetRoot: f.root))
        #expect(isWhite(pixelAt(empty, 25, 25)))
        let missing = try #require(PaperRenderer.makeImage(.pdf(asset: "assets/none.pdf", pageIndex: 0),
                                                           pageSize: Size(w: 100, h: 100), pixelWidth: 50,
                                                           assetRoot: f.root))
        #expect(isWhite(pixelAt(missing, 25, 25)))
        let outOfRange = try #require(PaperRenderer.makeImage(f.paper(7), pageSize: Size(w: 100, h: 100),
                                                              pixelWidth: 50, assetRoot: f.root))
        #expect(isWhite(pixelAt(outOfRange, 25, 25)))
    }
}
