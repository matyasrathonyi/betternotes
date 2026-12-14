import Testing
@testable import NibPerf

@Suite struct ScrollBlankTests {
    @Test func countsVisibleBareTimePerPage() {
        var t = ScrollBlankTally()
        t.frame(at: 0, interval: 8.33, visible: [0, 1], bare: [])
        t.frame(at: 8.33, interval: 8.33, visible: [1, 2], bare: [2])
        t.frame(at: 16.66, interval: 8.33, visible: [1, 2], bare: [2])
        t.frame(at: 25, interval: 8.33, visible: [2, 3], bare: [])
        t.finish(at: 30)
        #expect(t.frames == 4)
        #expect(t.blankPages == [2])
        #expect(t.blankFrames == 2)
        #expect(abs(t.blankMs - 16.67) < 0.01)
        #expect(t.pagesSeen == [0, 1, 2, 3])
        #expect(t.hitches == 0)
    }

    @Test func aPageLeavingBareStopsCountingAndRestClosesTheRest() {
        var t = ScrollBlankTally()
        t.frame(at: 0, interval: 16.7, visible: [5], bare: [5])
        t.frame(at: 16.7, interval: 16.7, visible: [6], bare: [6])
        t.finish(at: 50)
        #expect(abs(t.blankMs - (16.7 + 33.3)) < 0.01)
        #expect(abs(t.longestBlankMs - 33.3) < 0.01)
        #expect(t.blankPages == [5, 6])
    }

    @Test func bareButNotVisibleDoesNotCount() {
        var t = ScrollBlankTally()
        t.frame(at: 0, interval: 8.33, visible: [1], bare: [4])
        t.finish(at: 8.33)
        #expect(t.blankMs == 0)
        #expect(t.blankPages.isEmpty)
    }

    @Test func hitchesAreGapsOverOneAndAHalfIntervals() {
        var t = ScrollBlankTally()
        for (i, time) in [0, 8.3, 16.7, 41.7, 50, 75].enumerated() {
            _ = i
            t.frame(at: time, interval: 8.33, visible: [0], bare: [])
        }
        #expect(t.hitches == 2)
        #expect(abs(t.durationMs - 75) < 0.01)
        #expect(abs(t.hitchesPerSecond - 2 / 0.075) < 0.01)
    }

    @Test func previewOrderGoesOutwardScrollSideFirst() {
        #expect(PreviewOrder.order(current: 3, count: 7) == [3, 4, 2, 5, 1, 6, 0])
        #expect(PreviewOrder.order(current: 3, count: 7, forward: false) == [3, 2, 4, 1, 5, 0, 6])
        #expect(PreviewOrder.order(current: 0, count: 3) == [0, 1, 2])
        #expect(PreviewOrder.order(current: 9, count: 3) == [2, 1, 0])
        #expect(PreviewOrder.order(current: 0, count: 0) == [])
    }

    @Test func previewOrderKeepsOnlyAFewBehindUpFront() {
        #expect(PreviewOrder.order(current: 4, count: 10, behind: 1) == [4, 5, 3, 6, 7, 8, 9, 2, 1, 0])
        #expect(PreviewOrder.order(current: 4, count: 10, forward: false, behind: 1) == [4, 3, 5, 2, 1, 0, 6, 7, 8, 9])
        #expect(Set(PreviewOrder.order(current: 50, count: 341, behind: 8)).count == 341)
    }
}
