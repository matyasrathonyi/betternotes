import CoreGraphics
import Foundation
import NibFormat
import NibRender
import Testing

/// `PDFPaperRenderer.pageTransform` must put PDF user space exactly where `drawPage` draws it, so
/// search highlights over PDF text land on the text.
@Suite struct PDFPageTransformTests {
    /// Centre of the 20 pt blue square (PDF space, y up) drawn by `redWithBlueCorner`.
    func blueCentre(_ size: CGSize) -> CGPoint { CGPoint(x: 10, y: size.height - 10) }

    func check(size: CGSize, pageSize: Size, crop: CGRect? = nil, rotate: [Int: Int] = [:],
               expect: CGPoint, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let f = try PDFFixture([(size, crop, redWithBlueCorner(size))], rotate: rotate); defer { f.cleanup() }
        let doc = try #require(PDFAssetCache.shared.document(at: f.root.appending(path: f.asset)))
        let page = try #require(doc.page(at: 1))
        let t = try #require(PDFPaperRenderer.pageTransform(for: page, pageSize: pageSize))
        let p = blueCentre(size).applying(t)
        #expect(abs(p.x - expect.x) < 0.01 && abs(p.y - expect.y) < 0.01, "\(p)", sourceLocation: sourceLocation)
        // And the rendered page really is blue there.
        let image = try #require(PaperRenderer.makeImage(f.paper(), pageSize: pageSize, pixelWidth: Int(pageSize.w),
                                                         assetRoot: f.root))
        #expect(isBlue(pixelAt(image, Int(p.x), Int(p.y))), sourceLocation: sourceLocation)
    }

    @Test func uprightSameSize() throws {
        try check(size: CGSize(width: 200, height: 100), pageSize: Size(w: 200, h: 100), expect: CGPoint(x: 10, y: 10))
    }

    @Test func scaledAndCentered() throws {
        // A 200 x 100 PDF page on a 400 x 400 notebook page: scale 2, centred vertically (100 pt bands).
        try check(size: CGSize(width: 200, height: 100), pageSize: Size(w: 400, h: 400), expect: CGPoint(x: 20, y: 120))
    }

    @Test func rotated90() throws {
        // Rotated 90 degrees clockwise: the top-left corner moves to the top right.
        try check(size: CGSize(width: 200, height: 100), pageSize: Size(w: 100, h: 200), rotate: [0: 90],
                  expect: CGPoint(x: 90, y: 10))
    }

    @Test func cropBoxOrigin() throws {
        // Crop box is the left half; the corner square is still at the top left.
        try check(size: CGSize(width: 200, height: 100), pageSize: Size(w: 100, h: 100),
                  crop: CGRect(x: 0, y: 0, width: 100, height: 100), expect: CGPoint(x: 10, y: 10))
    }
}
