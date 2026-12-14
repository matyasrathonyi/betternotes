import Foundation
import NibPerf
import Testing

/// The field log's `perf` events (App/System/FieldPerf.swift): their shape, assembled from marks.
@Suite struct ActionTimelineTests {
    @Test func completeActionTotalsAtTheLastEndMark() throws {
        var t = ActionTimeline(action: "open", kind: "library", start: 10, ends: ["paper", "ink"])
        let first = t.mark("tap", at: 10)
        #expect(first)
        t.mark("session", at: 10.0204)
        t.mark("paper", at: 10.3)
        #expect(!t.isComplete)
        #expect(t.missing == ["ink"])
        t.mark("ink", at: 10.25)
        #expect(t.isComplete)
        let f = t.fields(endedAt: 12, end: .complete)
        #expect(f["action"] as? String == "open")
        #expect(f["kind"] as? String == "library")
        #expect(f["end"] as? String == "complete")
        #expect(f["total"] as? Decimal == 300)
        let ms = try #require(f["ms"] as? [String: Decimal])
        #expect(ms == ["tap": 0, "session": Decimal(string: "20.4")!, "paper": 300, "ink": 250])
        #expect(f["missing"] == nil)
        #expect(f["n"] == nil)
    }

    @Test func firstMarkWins() {
        var t = ActionTimeline(action: "tabSwitch", kind: "notebook", start: 0, ends: [])
        let once = t.mark("pages", ms: 120)
        let twice = t.mark("pages", ms: 400)
        #expect(once)
        #expect(!twice)
        #expect(t.ms("pages") == 120)
    }

    @Test func timeoutListsMissingMarksAndTotalsToTheEnd() {
        var t = ActionTimeline(action: "create", kind: "quickNote", start: 1, ends: ["paper", "ink", "drawable"])
        t.mark("package", at: 1.05)
        t.mark("paper", at: 1.2)
        t.add("pages", 3)
        t.add("pages")
        t.set("bytes", 1234.56)
        let f = t.fields(endedAt: 11, end: .timeout)
        #expect(f["end"] as? String == "timeout")
        #expect(f["total"] as? Decimal == 10000)
        #expect(f["missing"] as? [String] == ["ink", "drawable"])
        #expect(f["n"] as? [String: Decimal] == ["pages": 4, "bytes": Decimal(string: "1234.6")!])
    }

    @Test func eventFieldsAreValidJSON() throws {
        var t = ActionTimeline(action: "page", kind: "jump", start: 0, ends: ["paper"])
        t.mark("paper", ms: 16.66)
        let f = t.fields(endedAt: 1, end: .complete)
        #expect(JSONSerialization.isValidJSONObject(f))
        let data = try JSONSerialization.data(withJSONObject: f, options: [.sortedKeys])
        #expect(String(decoding: data, as: UTF8.self) == #"{"action":"page","end":"complete","kind":"jump","ms":{"paper":16.7},"total":16.7}"#)
    }

    @Test func medianOfOddEvenAndEmpty() {
        #expect(ActionTimeline.median([]) == 0)
        #expect(ActionTimeline.median([5, 1, 3]) == 3)
        #expect(ActionTimeline.median([4, 1, 3, 2]) == 2.5)
    }

    @Test func coverBatchCountsLoadsAndHits() throws {
        var b = CoverBatch()
        #expect(b.fields() == nil)
        b.requested(cachedHit: true, at: 2)
        b.requested(cachedHit: false, at: 2.01)
        b.requested(cachedHit: false, at: 2.02)
        #expect(!b.isIdle)
        b.loaded(after: 0.05, at: 2.06)
        b.loaded(after: 0.1, at: 2.12)
        #expect(b.isIdle)
        let f = try #require(b.fields())
        #expect(f["ms"] as? Decimal == 120)
        #expect(f["loaded"] as? Int == 2)
        #expect(f["cached"] as? Int == 1)
        #expect(f["slowestMs"] as? Decimal == 100)
    }

    @Test func coverBatchOfPlainCoversIsIdleAtOnce() throws {
        var b = CoverBatch()
        b.plain(at: 5)
        b.plain(at: 5.01)
        #expect(b.isIdle)
        let f = try #require(b.fields())
        #expect(f["plain"] as? Int == 2)
        #expect(f["loaded"] as? Int == 0)
        #expect(f["ms"] as? Decimal == 10)
    }

    @Test func hitchesAreFramesOverTwoRefreshes() {
        var h = HitchCounter()
        let i = 1.0 / 120
        var t = 0.0
        h.frame(at: t, interval: i)
        for dt in [i, i, 3 * i, i, 1.9 * i, 0.5] {
            t += dt
            h.frame(at: t, interval: i)
        }
        // 0.5 s is an idle gap, not a frame; under 2 refreshes is not a hitch, 3 is.
        #expect(h.frames == 5)
        #expect(h.hitches == 1)
        #expect(abs(h.longest - 3 * i) < 1e-9)
        #expect(h.fields()["hitches"] as? Int == 1)
    }

    @Test func jsonNumbersHaveOneDecimal() throws {
        #expect(ActionTimeline.json(16.66) == Decimal(string: "16.7")!)
        #expect(ActionTimeline.json(.nan) == -1)
        let data = try JSONSerialization.data(withJSONObject: ["v": ActionTimeline.json(0.1 + 0.2)])
        #expect(String(decoding: data, as: UTF8.self) == #"{"v":0.3}"#)
    }
}

extension ActionTimelineTests {
    @Test func expectAndDropChangeTheEndMarks() {
        var t = ActionTimeline(action: "create", kind: "notebook", start: 0, ends: ["listed"])
        t.mark("listed", ms: 80)
        #expect(t.isComplete)
        t.expect(["listed", "pages", "paper"])
        #expect(t.ends == ["listed", "pages", "paper"])
        #expect(t.missing == ["pages", "paper"])
        t.mark("pages", ms: 200)
        t.drop(["paper"])
        #expect(t.isComplete)
        #expect(t.fields(endedAt: 5, end: .complete)["total"] as? Decimal == 200)
    }
}
