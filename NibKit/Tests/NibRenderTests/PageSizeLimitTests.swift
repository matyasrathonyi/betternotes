import CoreGraphics
import Foundation
import NibFormat
@testable import NibRender
import Testing

/// A page size is read from `manifest.json` with no range check, so a damaged or hand-made notebook can carry
/// sizes such as 1e-300 by 1 or 1e300 by 1e300. Drawing its paper (the library cover, Quick Look, previews) must
/// return no picture instead of crashing or looping, and real sizes must draw exactly as before.
@Suite struct PageSizeLimitTests {
    /// A page as a hand-made manifest would carry it.
    static func page(w: String, h: String) throws -> Page {
        let json = #"{"id": "A", "size": {"w": \#(w), "h": \#(h)}, "paper": {"kind": "template", "template": "lined"}}"#
        return try JSONDecoder().decode(Page.self, from: Data(json.utf8))
    }

    @Test func aTinyWidthDrawsNoPaperInsteadOfCrashing() throws {
        let page = try Self.page(w: "1e-300", h: "1")
        #expect(PaperRenderer.makeImage(page.paper, pageSize: page.size, pixelWidth: 300) == nil)
    }

    @Test func aHugePageDrawsWithoutLinesInsteadOfLooping() throws {
        let page = try Self.page(w: "1e300", h: "1e300")
        #expect(PaperGeometry(paper: page.paper, pageSize: page.size).segments.isEmpty)
        #expect(PaperGeometry(paper: .template(.dotted, spacing: 4), pageSize: page.size).dots.isEmpty)
        let image = PaperRenderer.makeImage(page.paper, pageSize: page.size, pixelWidth: 64)
        #expect(image?.width == 64 && image?.height == 64)
    }

    @Test func aPageOneLineThinDrawsNoPaper() throws {
        // 1 by 10,000,000 points: 300 pixels wide would be 3 billion tall.
        #expect(PaperRenderer.makeImage(.blank, pageSize: Size(w: 1, h: 1e7), pixelWidth: 300) == nil)
        #expect(PaperGeometry(paper: .template(.lined, spacing: 4), pageSize: Size(w: 1, h: 1e7)).segments.isEmpty)
    }

    /// A picture whose area would pass `Size.maximumPixelArea` is not made (a 32,768 pt square at 2 pixels a point
    /// would be 17 GB).
    @Test func theAreaIsCapped() {
        #expect(Size(w: 32_768, h: 32_768).pixelHeight(forWidth: 65_536) == nil)
        #expect(Size(w: 8192, h: 8192).pixelHeight(forWidth: 16_384) == 16_384)
    }

    /// Lines closer than a pixel are not drawn: a small cover of a very large lined page is its paper colour, and
    /// drawing it stays quick.
    @Test func subPixelLinesAreNotDrawn() throws {
        // 5,000 pt at 4 pt spacing: 1.5 million dots exist (within the cap), each 0.24 pixels apart at 300 pixels wide.
        let paper = Paper.template(.dotted, spacing: 4), size = Size(w: 5000, h: 5000)
        #expect(PaperGeometry(paper: paper, pageSize: size).dots.count > 1_500_000)
        let clock = ContinuousClock()
        let took = clock.measure { _ = PaperRenderer.makeImage(paper, pageSize: size, pixelWidth: 300) }
        #expect(took < .seconds(2))
    }

    @Test func labelsOfDamagedSizes() {
        #expect(PaperCatalog.sizeLabel(Size(w: 1, h: 1e20)) == "Custom, 1 x 1000000000 pt")
        #expect(Size.wholePoints(.infinity) == 0)
    }

    @Test func pixelCounts() {
        #expect(Size.pixelCount(.infinity) == nil)
        #expect(Size.pixelCount(.nan) == nil)
        #expect(Size.pixelCount(1e300) == nil)
        #expect(Size.pixelCount(0.2) == 1)
        #expect(Size.pixelCount(-5) == nil)
        #expect(Size.pixelCount(Double(Size.maximumPixelSide)) == Size.maximumPixelSide)
        #expect(Size.letter.pixelHeight(forWidth: 612) == 792)
        #expect(Size(w: 0, h: 10).pixelHeight(forWidth: 10) == nil)
        #expect(Size(w: -1, h: 10).pixelHeight(forWidth: 10) == nil)
    }

    /// Real sizes: presets, the custom range's ends, a 14,400 pt PDF page and a very tall receipt-like page.
    @Test func realSizesDrawAsBefore() throws {
        let sizes = [Size.letter, .a4, Size(w: 200, h: 200), Size(w: 5000, h: 5000), Size(w: 14_400, h: 14_400),
                     Size(w: 226, h: 14_400), Size(w: 14_400, h: 1)]
        for size in sizes {
            let expected = max(1, Int((300 * size.h / size.w).rounded()))
            let image = PaperRenderer.makeImage(.blank, pageSize: size, pixelWidth: 300)
            #expect(image?.height == expected, "\(size)")
            let lined = PaperGeometry(paper: .template(.lined, spacing: 4), pageSize: size)
            #expect(lined.segments.count >= Int(size.h / 4) - 4, "\(size)")
        }
        // The densest real dotted pages still get their dots: 14,400 pt at the dotted papers' 20 pt, and the
        // largest custom size at the smallest spacing.
        let pdf = PaperGeometry(paper: .template(.dotted, spacing: 20), pageSize: Size(w: 14_400, h: 14_400))
        #expect(pdf.dots.count > 500_000)
        let custom = PaperGeometry(paper: .template(.dotted, spacing: 4), pageSize: Size(w: 5000, h: 5000))
        #expect(custom.dots.count > 1_500_000)
        // Lines are bounded by the lines, not by the cells: a 14,400 pt page ruled or squared at 4 pt keeps them.
        let grid = PaperGeometry(paper: .template(.grid, spacing: 4), pageSize: Size(w: 14_400, h: 14_400))
        #expect(grid.segments.count > 7_000)
    }
}
