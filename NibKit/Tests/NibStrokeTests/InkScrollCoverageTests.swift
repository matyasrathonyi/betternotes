import CoreGraphics
import Testing
@testable import NibStroke

/// Scroll energy: what an ink surface draws beyond the visible part, and when the picture it drew still
/// shows the page 1:1 after a scroll.
@Suite struct InkScrollCoverageTests {
    // An 11 inch iPad in portrait at 2x: a page slot 1600 x 2070 px, a window 1668 x 2420 px.
    let page = CGRect(x: 34, y: 200, width: 1600, height: 2070)

    @Test func wholePageWhenTheDrawableHoldsIt() throws {
        let visible = CGRect(x: 34, y: 1400, width: 1600, height: 870)  // the page's bottom part
        let c = try #require(InkScrollCoverage.coverage(visible: visible, extent: page, drawable: CGSize(width: 1670, height: 2422)))
        #expect(c == page)
    }

    @Test func roomGoesAheadOfTheScroll() throws {
        let extent = CGRect(x: 0, y: -1000, width: 2390, height: 3100)  // landscape: the page is taller than the window
        let visible = CGRect(x: 0, y: 140, width: 2390, height: 1528)
        let drawable = CGSize(width: 2390, height: 1670)
        let down = try #require(InkScrollCoverage.coverage(visible: visible, extent: extent, drawable: drawable,
                                                           direction: CGVector(dx: 0, dy: 1)))
        #expect(down == CGRect(x: 0, y: 140, width: 2390, height: 1670))
        let up = try #require(InkScrollCoverage.coverage(visible: visible, extent: extent, drawable: drawable,
                                                         direction: CGVector(dx: 0, dy: -1)))
        #expect(up == CGRect(x: 0, y: -2, width: 2390, height: 1670))
        let still = try #require(InkScrollCoverage.coverage(visible: visible, extent: extent, drawable: drawable))
        #expect(still == CGRect(x: 0, y: 69, width: 2390, height: 1670))
    }

    @Test func clampedToThePage() throws {
        let visible = CGRect(x: 34, y: 200, width: 1600, height: 300)  // the page's top part, entering from below
        let c = try #require(InkScrollCoverage.coverage(visible: visible, extent: page, drawable: CGSize(width: 1670, height: 605),
                                                        direction: CGVector(dx: 0, dy: -1)))
        // Moving up would put the room above the page: it goes below instead, inside the page.
        #expect(c == CGRect(x: 34, y: 200, width: 1600, height: 605))
        #expect(c.contains(visible))
    }

    @Test func noCoverageWhenTheDrawableIsTooSmallOrOffGrid() {
        let visible = CGRect(x: 34, y: 200, width: 1600, height: 700)
        #expect(InkScrollCoverage.coverage(visible: visible, extent: page, drawable: CGSize(width: 1670, height: 600)) == nil)
        #expect(InkScrollCoverage.coverage(visible: visible.offsetBy(dx: 0, dy: 0.5), extent: page,
                                           drawable: CGSize(width: 1670, height: 2422)) == nil)
    }

    @Test func coversWhileThePageMovesByWholePixels() {
        let drawn = CGRect(x: 34, y: 200, width: 1600, height: 2070)
        // The page scrolled up by 37 px: the drawn rect moved with it, the visible part is still inside.
        let moved = drawn.offsetBy(dx: 0, dy: -37)
        let visible = CGRect(x: 34, y: 163, width: 1600, height: 1900)
        #expect(InkScrollCoverage.covers(drawn: moved, drawnPixels: drawn.size, visible: visible))
        // Half a pixel: the picture would be resampled, so it does not count.
        #expect(!InkScrollCoverage.covers(drawn: drawn.offsetBy(dx: 0, dy: -36.5), drawnPixels: drawn.size, visible: visible))
        // Scaled (a zoom): the drawn rect's size on screen is not its pixel size.
        #expect(!InkScrollCoverage.covers(drawn: CGRect(x: 34, y: 163, width: 1680, height: 2173), drawnPixels: drawn.size,
                                          visible: visible))
        // The visible part left what was drawn.
        #expect(!InkScrollCoverage.covers(drawn: moved, drawnPixels: drawn.size,
                                          visible: CGRect(x: 34, y: 1800, width: 1600, height: 500)))
        // Float noise from the coordinate conversion is fine.
        #expect(InkScrollCoverage.covers(drawn: moved.offsetBy(dx: 0.004, dy: -0.003), drawnPixels: drawn.size, visible: visible))
    }

    @Test func coverageAlwaysContainsTheVisiblePart() throws {
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<2000 {
            let ex = CGRect(x: CGFloat(Int.random(in: -500...500, using: &rng)), y: CGFloat(Int.random(in: -3000...500, using: &rng)),
                            width: CGFloat(Int.random(in: 200...2400, using: &rng)), height: CGFloat(Int.random(in: 200...4000, using: &rng)))
            let vw = CGFloat(Int.random(in: 1...Int(ex.width), using: &rng)), vh = CGFloat(Int.random(in: 1...Int(ex.height), using: &rng))
            let vx = ex.minX + CGFloat(Int.random(in: 0...Int(ex.width - vw), using: &rng))
            let vy = ex.minY + CGFloat(Int.random(in: 0...Int(ex.height - vh), using: &rng))
            let v = CGRect(x: vx, y: vy, width: vw, height: vh)
            let d = CGSize(width: vw + CGFloat(Int.random(in: 0...800, using: &rng)), height: vh + CGFloat(Int.random(in: 0...800, using: &rng)))
            let dir = CGVector(dx: CGFloat(Int.random(in: -1...1, using: &rng)), dy: CGFloat(Int.random(in: -1...1, using: &rng)))
            let c = try #require(InkScrollCoverage.coverage(visible: v, extent: ex, drawable: d, direction: dir))
            #expect(c.contains(v))
            #expect(ex.contains(c))
            #expect(c.width <= d.width && c.height <= d.height)
            #expect(InkScrollCoverage.covers(drawn: c, drawnPixels: c.size, visible: v))
        }
    }
}
