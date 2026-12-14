import CoreGraphics
import Foundation
import Testing
@testable import NibTips

@Suite struct TipContentTests {
    @Test func everyTipHasWordsWithoutDashesOrEmoji() {
        for id in TipID.allCases {
            let c = id.content
            let words = (c.title ?? "") + " " + c.text
            #expect(!c.text.isEmpty, "\(id)")
            #expect(!words.contains("\u{2014}"), "\(id) has an em dash")
            #expect(!words.unicodeScalars.contains { $0.properties.isEmojiPresentation }, "\(id) has an emoji")
        }
    }

    /// The plan's table: tips 7, 10, 11 and 12 have no drawing; the eight tip drawings L5 made are used.
    @Test func drawingsFollowThePlan() {
        let none: Set<TipID> = [.pullToAdd, .tape, .convertText, .presentLaser]
        for id in none { #expect(id.content.drawing == nil, "\(id)") }
        let drawn = Set(TipID.allCases.compactMap { $0.planNumber == nil ? nil : $0.content.drawing })
        #expect(drawn == ["tip-squeeze", "tip-shape-hold", "tip-lasso-move", "tip-study-card", "tip-zoom-window",
                          "tip-tabs", "tip-search-ink", "tip-record-replay"])
    }

    @Test func pullToAddIsAOneLineHint() {
        #expect(TipID.pullToAdd.content.title == nil)
    }

    // MARK: Stroke facts

    @Test func strokeFactsBottomFractionAndLastPage() {
        let f = TipInk.strokeFacts(bounds: CGRect(x: 10, y: 900, width: 50, height: 50), pageHeight: 1000,
                                   pageIndex: 2, pageCount: 3, zoom: 1)
        #expect(f.isLastPage)
        #expect(abs(f.bottomFraction - 0.95) < 1e-9)
        let g = TipInk.strokeFacts(bounds: CGRect(x: 0, y: 0, width: 5, height: 5), pageHeight: 1000,
                                   pageIndex: 0, pageCount: 3, zoom: 2.5)
        #expect(!g.isLastPage)
        #expect(g.zoom == 2.5)
    }

    @Test func strokeFactsClampOddGeometry() {
        #expect(TipInk.strokeFacts(bounds: .null, pageHeight: 100, pageIndex: 0, pageCount: 1, zoom: 1).bottomFraction == 0)
        #expect(TipInk.strokeFacts(bounds: CGRect(x: 0, y: 0, width: 1, height: 500), pageHeight: 100,
                                   pageIndex: 0, pageCount: 1, zoom: 1).bottomFraction == 1)
        #expect(TipInk.strokeFacts(bounds: CGRect(x: 0, y: 0, width: 1, height: 5), pageHeight: 0,
                                   pageIndex: 0, pageCount: 1, zoom: 1).bottomFraction == 0)
    }

    /// A stroke at the page end of the last page triggers tip 7 through the real triggers.
    @Test func pageEndStrokeTriggersPullToAdd() {
        var t = TipTriggers()
        let f = TipInk.strokeFacts(bounds: CGRect(x: 0, y: 880, width: 10, height: 10), pageHeight: 1000,
                                   pageIndex: 0, pageCount: 1, zoom: 1)
        #expect(t.handle(.strokeEnded(f), at: Date(), isDone: { _ in false }).contains(.pullToAdd))
    }

    // MARK: Erase diff

    private func key(_ x: Double, _ points: Int = 10, masked: Bool = false) -> TipInk.StrokeKey {
        TipInk.StrokeKey(bounds: CGRect(x: x, y: 0, width: 10, height: 10), points: points, masked: masked)
    }

    @Test func eraseCountsRemovedStrokesAndTheirBounds() {
        let before = [key(0), key(20), key(40), key(60)]
        let after = [key(0), key(60)]
        let r = TipInk.erased(before: before, after: after)
        #expect(r?.count == 2)
        #expect(r?.bounds == CGRect(x: 20, y: 0, width: 30, height: 10))
    }

    @Test func eraseSeesDuplicatesAsAMultiset() {
        let r = TipInk.erased(before: [key(0), key(0)], after: [key(0)])
        #expect(r?.count == 1)
    }

    @Test func pixelEraseCutOrMaskCountsAsOne() {
        // Cut in two: the original goes, two pieces come.
        #expect(TipInk.erased(before: [key(0, 20)], after: [key(0, 8), key(5, 9)])?.count == 1)
        // Masked in place: same bounds and points, now masked.
        #expect(TipInk.erased(before: [key(0)], after: [key(0, masked: true)])?.count == 1)
    }

    @Test func nothingErasedIsNil() {
        #expect(TipInk.erased(before: [key(0)], after: [key(0)]) == nil)
        #expect(TipInk.erased(before: [], after: [key(0)]) == nil)
    }

    /// The editor's erase hook feeds tip 3: three strokes erased, then three rewritten close by.
    @Test func eraseThenRewriteTriggersLasso() {
        var t = TipTriggers()
        let now = Date()
        let r = TipInk.erased(before: [key(0), key(20), key(40)], after: [])!
        _ = t.handle(.strokesErased(count: r.count, bounds: r.bounds, pageIndex: 0), at: now, isDone: { _ in false })
        var fired: [TipID] = []
        for i in 0..<3 {
            let f = TipInk.strokeFacts(bounds: CGRect(x: 10 + Double(i) * 10, y: 2, width: 8, height: 8),
                                       pageHeight: 1000, pageIndex: 0, pageCount: 2, zoom: 1)
            fired += t.handle(.strokeEnded(f), at: now.addingTimeInterval(Double(i)), isDone: { _ in false })
        }
        #expect(fired == [.lasso])
    }

    /// The per-stroke work the editor does on a finished stroke stays small: facts from bounds and the counters.
    @Test func finishedStrokeWorkIsCheap() {
        var t = TipTriggers()
        let start = Date()
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            for i in 0..<10_000 {
                let f = TipInk.strokeFacts(bounds: CGRect(x: Double(i % 300), y: 100, width: 20, height: 10),
                                           pageHeight: 1000, pageIndex: i / 500, pageCount: 40, zoom: 1)
                _ = t.handle(.strokeEnded(f), at: start.addingTimeInterval(Double(i) * 0.3), isDone: { _ in false })
            }
        }
        // 10 000 strokes; well under 10 microseconds each even on a loaded machine.
        #expect(elapsed < .milliseconds(100), "\(elapsed)")
    }
}
