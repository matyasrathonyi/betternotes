import CoreGraphics
import Foundation
import Testing
@testable import NibTips

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }
/// `#expect` cannot hold a mutating call; the value is taken first.
private func check(_ value: Bool, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(value, sourceLocation: sourceLocation)
}

private let none: @Sendable (TipID) -> Bool = { _ in false }

private func stroke(_ rect: CGRect = CGRect(x: 100, y: 100, width: 40, height: 20), page: Int = 0,
                    last: Bool = false, bottom: Double = 0.5, zoom: Double = 1) -> TipEvent {
    .strokeEnded(StrokeFacts(bounds: rect, pageIndex: page, isLastPage: last, bottomFraction: bottom, zoom: zoom))
}

@Suite struct TipTriggersTests {
    @Test func windowCounterFiresOnTheCountWithinTheWindow() {
        var c = WindowCounter(count: 3, within: 120)
        check(!c.record(at: at(0)))
        check(!c.record(at: at(60)))
        check(c.record(at: at(120)))
        // Starts over after firing.
        check(!c.record(at: at(121)))
    }

    @Test func windowCounterDropsOldEvents() {
        var c = WindowCounter(count: 3, within: 120)
        _ = c.record(at: at(0))
        _ = c.record(at: at(60))
        check(!c.record(at: at(121)))
        check(c.record(at: at(130)))
    }

    @Test func tallyFiresOnceOnTheCount() {
        var c = TallyCounter(count: 2)
        check(!c.record())
        check(c.record())
        check(!c.record())
    }

    // Tip 1

    @Test func thirdToolTapWithinTwoMinutesPicksThePencilVariant() {
        for (pencil, tip) in [(PencilKind.squeeze, TipID.pencilSqueeze), (.doubleTap, .pencilDoubleTap)] {
            var t = TipTriggers()
            check(t.handle(.toolTapped(pencil: pencil), at: at(0), isDone: none).isEmpty)
            check(t.handle(.toolTapped(pencil: pencil), at: at(50), isDone: none).isEmpty)
            check(t.handle(.toolTapped(pencil: pencil), at: at(100), isDone: none) == [tip])
        }
    }

    @Test func toolTapsWithoutAPencilOrTooSlowTriggerNothing() {
        var t = TipTriggers()
        for i in 0..<6 { check(t.handle(.toolTapped(pencil: .none), at: at(Double(i)), isDone: none).isEmpty) }
        var slow = TipTriggers()
        for i in 0..<5 {
            check(slow.handle(.toolTapped(pencil: .squeeze), at: at(Double(i) * 70), isDone: none).isEmpty)
        }
    }

    // Tip 2

    @Test func secondEarlyLiftTriggersShapeHold() {
        var t = TipTriggers()
        check(t.handle(.shapeLiftedWithoutHold, at: at(0), isDone: none).isEmpty)
        check(t.handle(.shapeLiftedWithoutHold, at: at(600), isDone: none) == [.shapeHold])
    }

    // Tip 3

    @Test func threeStrokesErasedAndRewrittenCloseByTriggerLasso() {
        var t = TipTriggers()
        let area = CGRect(x: 100, y: 100, width: 120, height: 30)
        _ = t.handle(.strokesErased(count: 3, bounds: area, pageIndex: 0), at: at(0), isDone: none)
        let near = CGRect(x: 230, y: 110, width: 30, height: 20) // 10 pt right of the erased area
        check(t.handle(stroke(near), at: at(2), isDone: none).isEmpty)
        check(t.handle(stroke(near), at: at(3), isDone: none).isEmpty)
        check(t.handle(stroke(near), at: at(4), isDone: none) == [.lasso])
    }

    @Test func rewritingFarAwayOrOnAnotherPageOrLateOrAfterOneEraseDoesNotTrigger() {
        let area = CGRect(x: 100, y: 100, width: 120, height: 30)
        func run(erased: Int, rect: CGRect, page: Int, times: [TimeInterval]) -> [TipID] {
            var t = TipTriggers()
            _ = t.handle(.strokesErased(count: erased, bounds: area, pageIndex: 0), at: at(0), isDone: none)
            return times.flatMap { t.handle(stroke(rect, page: page), at: at($0), isDone: none) }
        }
        let near = CGRect(x: 230, y: 110, width: 30, height: 20)
        let far = CGRect(x: 600, y: 700, width: 30, height: 20)
        #expect(run(erased: 3, rect: far, page: 0, times: [1, 2, 3]).isEmpty)
        #expect(run(erased: 3, rect: near, page: 1, times: [1, 2, 3]).isEmpty)
        #expect(run(erased: 3, rect: near, page: 0, times: [21, 22, 23]).isEmpty)
        // Fixing one letter: one stroke erased.
        #expect(run(erased: 1, rect: near, page: 0, times: [1, 2, 3]).isEmpty)
    }

    // Tip 4

    @Test func secondHandwritingSelectionAfterTheLassoTipTriggersStudyCard() {
        var t = TipTriggers()
        check(t.handle(.lassoSelectedHandwriting, at: at(0), isDone: none).isEmpty)
        check(t.handle(.lassoSelectedHandwriting, at: at(1), isDone: none).isEmpty)
        let lassoSeen: (TipID) -> Bool = { $0 == .lasso }
        check(t.handle(.lassoSelectedHandwriting, at: at(2), isDone: lassoSeen).isEmpty)
        check(t.handle(.lassoSelectedHandwriting, at: at(3), isDone: lassoSeen) == [.studyCard])
    }

    // Tip 5

    @Test func fiveStrokesAtTwoHundredFiftyPercentTriggerZoomWindow() {
        var t = TipTriggers()
        for i in 0..<4 { check(t.handle(stroke(zoom: 2.5), at: at(Double(i)), isDone: none).isEmpty) }
        check(t.handle(stroke(zoom: 2.4), at: at(5), isDone: none).isEmpty)
        check(t.handle(stroke(zoom: 3), at: at(6), isDone: none) == [.zoomWindow])
    }

    // Tip 7

    @Test func aStrokeInTheLastFifteenPercentOfTheLastPageTriggersPullToAdd() {
        var t = TipTriggers()
        check(t.handle(stroke(last: true, bottom: 0.84), at: at(0), isDone: none).isEmpty)
        check(t.handle(stroke(last: false, bottom: 0.95), at: at(1), isDone: none).isEmpty)
        check(t.handle(stroke(last: true, bottom: 0.85), at: at(2), isDone: none) == [.pullToAdd])
    }

    // Tip 8

    @Test func pagingBackAndForthOverSixPagesTriggersSearch() {
        var t = TipTriggers()
        let pages = [3, 4, 5, 6, 2, 1]
        var out: [TipID] = []
        for (i, p) in pages.enumerated() {
            out += t.handle(.pageShown(index: p, handwritingRead: true), at: at(Double(i) * 3), isDone: none)
        }
        #expect(out == [.searchInk])
    }

    @Test func readingStraightThroughOrSlowlyOrUnreadDoesNotTriggerSearch() {
        func run(_ pages: [Int], step: TimeInterval, read: Bool = true) -> [TipID] {
            var t = TipTriggers()
            return pages.enumerated().flatMap {
                t.handle(.pageShown(index: $1, handwritingRead: read), at: at(Double($0) * step), isDone: none)
            }
        }
        #expect(run(Array(0..<12), step: 1).isEmpty) // straight through
        #expect(run([3, 4, 5, 6, 2, 1], step: 5).isEmpty) // 25 s
        #expect(run([3, 4, 5, 6, 2, 1], step: 1, read: false).isEmpty)
        #expect(run([3, 4, 3, 4, 3, 4, 3, 4], step: 1).isEmpty) // two pages only
    }

    // Tip 9

    @Test func fortyStrokesInFiveMinutesOnOnePageTriggerRecord() {
        var t = TipTriggers()
        var out: [TipID] = []
        for i in 0..<40 { out += t.handle(stroke(page: 2), at: at(Double(i) * 7), isDone: none) }
        #expect(out == [.record])
    }

    @Test func changingPageStartsTheLectureCountOver() {
        var t = TipTriggers()
        var out: [TipID] = []
        for i in 0..<39 { out += t.handle(stroke(page: 2), at: at(Double(i)), isDone: none) }
        out += t.handle(stroke(page: 3), at: at(40), isDone: none)
        out += t.handle(stroke(page: 2), at: at(41), isDone: none)
        #expect(out.isEmpty)
        // Slower than 40 in five minutes.
        var slow = TipTriggers()
        var slowOut: [TipID] = []
        for i in 0..<60 { slowOut += slow.handle(stroke(page: 0), at: at(Double(i) * 8), isDone: none) }
        #expect(slowOut.isEmpty)
    }

    @Test func resetForgetsEveryCount() {
        var t = TipTriggers()
        _ = t.handle(.shapeLiftedWithoutHold, at: at(0), isDone: none)
        t.reset()
        check(t.handle(.shapeLiftedWithoutHold, at: at(1), isDone: none).isEmpty)
    }
}

@Suite struct TipIDTests {
    @Test func importSetIsTheOwnersList() {
        let same = Set(TipID.allCases.filter(\.sameInImportSource))
        #expect(same == [.lasso, .shapeHold, .drawShape, .zoomWindow, .tabs, .pullToAdd, .tape])
    }

    @Test func everyPlanRowHasATip() {
        #expect(Set(TipID.allCases.compactMap(\.planNumber)) == Set(1...12))
        #expect(TipID.allCases.filter(\.showsWhilePresenting) == [.presentLaser])
    }

    @Test func storedNamesStayStable() {
        // The ledger, `-NibTip` and the field log use these names.
        #expect(TipID.allCases.map(\.rawValue) == [
            "pencilSqueeze", "pencilDoubleTap", "shapeHold", "lasso", "studyCard", "zoomWindow", "tabs", "pullToAdd",
            "searchInk", "record", "tape", "convertText", "presentLaser", "textTool", "drawShape", "pinCoach",
            "highlightCoach", "boardTemplates",
        ])
    }

    @Test func ledgerRoundTripsAndCountsByDay() {
        let defaults = UserDefaults(suiteName: "NibTipsTests-\(UUID().uuidString)")!
        var ledger = TipLedger()
        ledger[.tape] = .init(shownAt: at(0), dismissed: .gotIt, dismissedAt: at(3))
        ledger[.tabs] = .init(learnedAt: at(10))
        ledger[.lasso] = .init(shownAt: at(-86_400))
        ledger.sessionStart = at(0)
        ledger.save(to: defaults)
        let loaded = TipLedger.load(from: defaults)
        #expect(loaded == ledger)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        #expect(loaded.shownCount(onDayOf: at(60), calendar: utc) == 1)
        #expect(loaded.shownCount(since: at(-1)) == 1)
        TipLedger.reset(in: defaults)
        #expect(TipLedger.load(from: defaults) == TipLedger())
    }

    @Test func aDamagedLedgerReadsAsEmpty() {
        let defaults = UserDefaults(suiteName: "NibTipsTests-\(UUID().uuidString)")!
        defaults.set(Data("not json".utf8), forKey: TipLedger.key)
        #expect(TipLedger.load(from: defaults) == TipLedger())
    }
}
