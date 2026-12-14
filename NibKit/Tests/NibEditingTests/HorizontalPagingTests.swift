import CoreGraphics
import Testing
import NibEditing

/// One horizontal swipe turns at most one page.
@Suite struct HorizontalPagingTests {
    @Test func longFastSwipeTurnsOnePage() {
        // Released 80% of the way to page 2 (page 2 already under the centre), still flicking on.
        #expect(HorizontalPaging.target(start: 1, position: 1.8, velocity: 3, count: 5) == 2)
        // Released past page 2's rest position: still only one page.
        #expect(HorizontalPaging.target(start: 1, position: 2.3, velocity: 3, count: 5) == 2)
        #expect(HorizontalPaging.target(start: 3, position: 1.7, velocity: -3, count: 5) == 2)
    }

    @Test func shortFlickTurnsOnePage() {
        #expect(HorizontalPaging.target(start: 2, position: 2.1, velocity: 0.8, count: 5) == 3)
        #expect(HorizontalPaging.target(start: 2, position: 1.9, velocity: -0.8, count: 5) == 1)
    }

    @Test func flickBackAfterDraggingForwardStays() {
        #expect(HorizontalPaging.target(start: 2, position: 2.6, velocity: -1, count: 5) == 2)
    }

    @Test func slowReleaseSnapsToNearest() {
        #expect(HorizontalPaging.target(start: 2, position: 2.4, velocity: 0, count: 5) == 2)
        #expect(HorizontalPaging.target(start: 2, position: 2.6, velocity: 0.1, count: 5) == 3)
        #expect(HorizontalPaging.target(start: 2, position: 3.9, velocity: 0, count: 5) == 3)
    }

    @Test func edgesClamp() {
        #expect(HorizontalPaging.target(start: 0, position: 0, velocity: -2, count: 3) == 0)
        #expect(HorizontalPaging.target(start: 2, position: 2, velocity: 2, count: 3) == 2)
        #expect(HorizontalPaging.target(start: 0, position: 0, velocity: 0, count: 0) == 0)
    }

    @Test func positionBetweenOffsets() {
        let offsets: [CGFloat] = [0, 600, 1300]
        #expect(HorizontalPaging.position(of: -20, offsets: offsets) == 0)
        #expect(HorizontalPaging.position(of: 300, offsets: offsets) == 0.5)
        #expect(HorizontalPaging.position(of: 950, offsets: offsets) == 1.5)
        #expect(HorizontalPaging.position(of: 1400, offsets: offsets) == 2)
        #expect(HorizontalPaging.position(of: 0, offsets: []) == 0)
    }
}
