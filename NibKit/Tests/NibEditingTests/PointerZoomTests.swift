import CoreGraphics
import Testing
@testable import NibEditing

@Suite struct PointerZoomTests {
    @Test func factorDirectionAndSize() {
        #expect(PointerZoom.factor(deltaY: 0, precise: true) == 1)
        #expect(PointerZoom.factor(deltaY: 10, precise: true) > 1)
        #expect(PointerZoom.factor(deltaY: -10, precise: true) < 1)
        // Up and back down by the same travel returns to the same zoom.
        let there = PointerZoom.factor(deltaY: 37, precise: true) * PointerZoom.factor(deltaY: -37, precise: true)
        #expect(abs(there - 1) < 1e-9)
        #expect(abs(PointerZoom.factor(deltaY: 1, precise: false) - 1.1) < 1e-9)
        #expect(abs(PointerZoom.factor(deltaY: -2, precise: false) - 1 / 1.21) < 1e-9)
        #expect(PointerZoom.factor(deltaY: .nan, precise: true) == 1)
    }

    @Test func zoomKeepsThePointUnderThePointer() {
        let origin = CGPoint(x: 120, y: -40), pointer = CGPoint(x: 300, y: 210)
        for (a, b) in [(1.0, 2.0), (0.5, 0.25), (1.7, 1.0), (3, 6)] as [(CGFloat, CGFloat)] {
            let before = PointerZoom.contentPoint(under: pointer, origin: origin, zoom: a)
            let o = PointerZoom.origin(keeping: pointer, origin: origin, from: a, to: b)
            let after = PointerZoom.contentPoint(under: pointer, origin: o, zoom: b)
            #expect(abs(before.x - after.x) < 1e-9 && abs(before.y - after.y) < 1e-9)
        }
        // At the view's top-left corner the origin does not move.
        let o = PointerZoom.origin(keeping: .zero, origin: origin, from: 1, to: 3)
        #expect(o == origin)
    }

    @Test func boardSmartZoomAlwaysHasAWayBack() {
        // Zoomed out: in to 100 % at the pointer.
        #expect(PointerZoom.boardSmartZoom(zoom: 0.4, fitZoom: 0.3) == (1, true))
        // At 100 %: out to the content.
        #expect(PointerZoom.boardSmartZoom(zoom: 1, fitZoom: 0.3) == (0.3, false))
        #expect(PointerZoom.boardSmartZoom(zoom: 1.015, fitZoom: 0.5) == (0.5, false))
        // Content fits at 100 % (or an empty board): in to 200 %, and from there back to 100 %.
        #expect(PointerZoom.boardSmartZoom(zoom: 1, fitZoom: 1) == (2, true))
        #expect(PointerZoom.boardSmartZoom(zoom: 1, fitZoom: nil) == (2, true))
        #expect(PointerZoom.boardSmartZoom(zoom: 2, fitZoom: 1) == (1, true))
        #expect(PointerZoom.boardSmartZoom(zoom: 5.5, fitZoom: 0.2) == (1, true))
    }

    @Test func wheelPagerStepsOnePagePerNotchAndLimitsASpin() {
        var pager = WheelPager()
        #expect(pager.step(delta: -1, at: 10) == 1)
        // The same spin, 40 ms later: no second page.
        #expect(pager.step(delta: -1, at: 10.04) == 0)
        #expect(pager.step(delta: -1, at: 10.2) == 1)
        #expect(pager.step(delta: 1, at: 10.5) == -1)
        #expect(pager.step(delta: 0, at: 11) == 0)
        // A clock that went back (a new event source) does not lock the pager.
        #expect(pager.step(delta: -1, at: 3) == 1)
    }
}
