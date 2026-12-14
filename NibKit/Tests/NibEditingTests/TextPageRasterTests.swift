import CoreGraphics
import Testing
import NibEditing

@Suite struct TextPageRasterTests {
    private let paragraph = CGSize(width: 468, height: 120)

    @Test func onePixelPerScreenPixelAtEveryZoom() {
        for display in [1.0, 2.0, 3.0] as [CGFloat] {
            for page in [0.5, 0.8, 1, 1.25, 2, 3] as [CGFloat] {
                #expect(TextPageRaster.contentsScale(display: display, page: page, size: paragraph) == display * page)
            }
        }
    }

    @Test func aHugeLayerIsCapped() {
        // A paragraph two pages tall at the largest zoom on a 2x screen would be 2808 x 9504 px.
        let tall = CGSize(width: 468, height: 1584)
        let s = TextPageRaster.contentsScale(display: 2, page: 3, size: tall)
        #expect(s < 6)
        #expect(tall.width * tall.height * s * s <= TextPageRaster.maxPixels * 1.0001)
        // Never below the screen's own scale for a magnified page.
        #expect(s >= 2)
        // A layer longer than a texture side.
        let long = CGSize(width: 10, height: 8000)
        #expect(8000 * TextPageRaster.contentsScale(display: 2, page: 3, size: long) <= TextPageRaster.maxSide + 0.01)
    }

    @Test func badInputsFallBack() {
        #expect(TextPageRaster.contentsScale(display: 0, page: 1, size: paragraph) == 2)
        #expect(TextPageRaster.contentsScale(display: 2, page: .nan, size: paragraph) == 2)
        #expect(TextPageRaster.contentsScale(display: 2, page: 1.5, size: .zero) == 3)
        #expect(!TextPageRaster.differs(2, 2.0004))
        #expect(TextPageRaster.differs(2, 3))
    }
}
