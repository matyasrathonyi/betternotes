import CoreGraphics
import Foundation
import PDFKit
import Testing
import NibFormat
@testable import NibRender

/// Import phase 4a: a PDF cover draws its page; link items become PDF link annotations in an export.
@Suite struct PDFCoverAndLinkRenderTests {
    @Test func pdfCoverDrawsItsPage() throws {
        let red = { (ctx: CGContext) in
            ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 300))
        }
        let f = try PDFFixture([(CGSize(width: 200, height: 300), nil, red)]); defer { f.cleanup() }
        let paper = Paper.cover(.pdf(asset: f.asset))
        let image = try #require(PaperRenderer.makeImage(paper, pageSize: Size(w: 200, h: 300), pixelWidth: 40,
                                                         assetRoot: f.root))
        let pixel = try #require(Self.pixel(image, x: 20, y: 30))
        #expect(pixel.r > 200 && pixel.g < 60 && pixel.b < 60)
    }

    @Test func linksBecomeAnnotations() throws {
        let f = try PDFFixture([]); defer { f.cleanup() }
        let out = f.root.appending(path: "links.pdf")
        var objects = PageObjects.empty(pageId: PageID("P1"))
        objects.layers[0].items.append(.link(LinkObject(header: ObjectHeader(z: "a1", frame: Rect(x: 10, y: 20, w: 100, h: 30)),
                                                        target: TextLink(kind: .url, url: "https://example.com/x"))))
        objects.layers[0].items.append(.link(LinkObject(header: ObjectHeader(z: "a2", frame: Rect(x: 10, y: 100, w: 50, h: 50)),
                                                        target: TextLink(kind: .page, pageId: PageID("P2")))))
        objects.layers[0].items.append(.link(LinkObject(header: ObjectHeader(z: "a3", frame: Rect(x: 0, y: 0, w: 5, h: 5)),
                                                        target: TextLink(kind: .url, url: "javascript:x"))))
        let links = PDFExporter.links(objects) { $0 == PageID("P2") ? 1 : nil }
        #expect(links.count == 2)
        let pages = [PDFExporter.Page(size: Size(w: 200, h: 300), paper: .blank, links: links),
                     PDFExporter.Page(size: Size(w: 200, h: 300), paper: .blank)]
        try PDFExporter.write(to: out, pages: pages, assetRoot: nil) { _ in nil }

        let doc = try #require(PDFDocument(url: out))
        let annotations = try #require(doc.page(at: 0)).annotations
        #expect(annotations.count == 2)
        let web = try #require(annotations.first { $0.url != nil })
        #expect(web.url?.absoluteString == "https://example.com/x")
        // Page points (y down) to PDF space (y up): y 20, height 30 on a 300 pt page is 250 ... 280.
        #expect(abs(web.bounds.minY - 250) < 0.5 && abs(web.bounds.minX - 10) < 0.5 && abs(web.bounds.width - 100) < 0.5)
        let internalLink = try #require(annotations.first { $0.url == nil })
        let dest = try #require(internalLink.destination ?? (internalLink.action as? PDFActionGoTo)?.destination)
        #expect(dest.page.flatMap { doc.index(for: $0) } == 1)
    }

    static func pixel(_ image: CGImage, x: Int, y: Int) -> (r: Int, g: Int, b: Int)? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let data = ctx.data else { return nil }
        let p = data.assumingMemoryBound(to: UInt8.self)
        let row = image.height - 1 - y
        let i = row * ctx.bytesPerRow + x * 4
        return (Int(p[i]), Int(p[i + 1]), Int(p[i + 2]))
    }
}
