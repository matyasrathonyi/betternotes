import Foundation
import Testing
@testable import NibFormat

/// The study set format (FORMAT.md section 13), the SM-2 scheduler, the session queue and the
/// three-way merge.
@Suite struct StudySetTests {
    static let t0 = Date(timeIntervalSince1970: 1_800_000_000) // 2027-01-15T08:00:00Z

    var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    func card(_ id: String, _ front: String, _ back: String = "") -> StudyCard {
        StudyCard(id: id, front: CardSide(text: front), back: CardSide(text: back.isEmpty ? nil : back), createdAt: Self.t0)
    }

    @Test func roundTripKeepsEverythingAndUnknownFields() throws {
        var set = StudySet(cards: [
            StudyCard(id: "A", front: CardSide(text: "Mitochondrion", ink: "cards/ink/ab.pkdrawing"),
                      back: CardSide(text: "Makes ATP", image: "assets/cd.png"),
                      source: CardSource(notebookID: "NB-1", pageID: PageID("P-1"), title: "Biology", pageNumber: 3,
                                         rect: Rect(x: 10, y: 20, w: 30, h: 40)),
                      review: CardReview(ease: 2.36, interval: 6, repetitions: 2, lapses: 1, due: Self.t0, lastReviewed: Self.t0),
                      createdAt: Self.t0),
        ], startWith: .back, shuffle: true)
        set.extra["future"] = .string("kept")
        set.cards[0].extra["tag"] = .string("cell")
        set.cards[0].front.extra["font"] = .string("serif")
        let data = try NibJSON.encode(set)
        let back = try NibJSON.decode(StudySet.self, from: data)
        #expect(back == set)
        #expect(back.access() == .readWrite)
        #expect(back.cards[0].files.sorted() == ["assets/cd.png", "cards/ink/ab.pkdrawing"])
        // Empty text and default options are left out of the file.
        let plain = String(decoding: try NibJSON.encode(StudySet(cards: [card("B", "")])), as: UTF8.self)
        #expect(!plain.contains("\"text\""))
        #expect(!plain.contains("startWith"))
        #expect(!plain.contains("shuffle"))
    }

    @Test func newerOrForeignFormatIsReadOnly() throws {
        var set = StudySet()
        set.minReaderFormatVersion = 1
        #expect(set.access().isReadOnly)
        set = StudySet()
        set.format = "nib.other"
        #expect(set.access() == .readOnly(.unknownFormat("nib.other")))
        // Unknown start side values survive.
        let json = #"{"format":"nib.studyset","formatVersion":3,"minReaderFormatVersion":0,"cards":[],"startWith":"mixed"}"#
        let decoded = try NibJSON.decode(StudySet.self, from: Data(json.utf8))
        #expect(decoded.startWith == .other("mixed"))
        #expect(try NibJSON.decode(StudySet.self, from: NibJSON.encode(decoded)).startWith.rawValue == "mixed")
    }

    @Test func kindAndPlainText() throws {
        var m = Manifest(title: "Spanish", pages: [])
        m.kind = .studySet
        let back = try NibJSON.decode(Manifest.self, from: NibJSON.encode(m))
        #expect(back.kind == .studySet)
        let set = StudySet(cards: [card("A", "hola", "hello"), card("B", ""), card("C", "adiós")])
        #expect(set.plainText == "hola\nhello\n\nadiós")
    }

    @Test func sm2IntervalsForKnewIt() {
        let s = StudyScheduler(calendar: utc)
        var r = s.review(nil, .knewIt, at: Self.t0)
        #expect(r.interval == 1 && r.repetitions == 1 && r.ease == 2.5)
        #expect(r.due == utc.date(byAdding: .day, value: 1, to: utc.startOfDay(for: Self.t0)))
        r = s.review(r, .knewIt, at: r.due)
        #expect(r.interval == 6 && r.repetitions == 2)
        r = s.review(r, .knewIt, at: r.due)
        #expect(r.interval == 15) // 6 * 2.5
        r = s.review(r, .knewIt, at: r.due)
        #expect(r.interval == 38) // 15 * 2.5 = 37.5, rounded
    }

    @Test func sm2StillLearningResetsAndLowersEase() {
        let s = StudyScheduler(calendar: utc)
        var r = s.review(nil, .knewIt, at: Self.t0)
        r = s.review(r, .knewIt, at: r.due)
        r = s.review(r, .stillLearning, at: r.due)
        #expect(r.repetitions == 0 && r.interval == 0 && r.lapses == 1)
        #expect(abs(r.ease - 2.18) < 0.0001) // 2.5 - 0.32
        #expect(r.due == utc.startOfDay(for: r.lastReviewed))
        // A second Still Learning in the same session does not lower it again.
        let again = s.review(r, .stillLearning, at: r.lastReviewed, lowersEase: false)
        #expect(again.ease == r.ease && again.lapses == 1)
        // Easiness never goes under 1.3.
        var low = r
        for _ in 0..<10 { low = s.review(low, .stillLearning, at: Self.t0) }
        #expect(low.ease == StudyScheduler.minEase)
        // After a lapse the card starts again at 1 day.
        #expect(s.review(r, .knewIt, at: Self.t0).interval == 1)
        // A first answer of Still Learning is not a lapse.
        #expect(s.review(nil, .stillLearning, at: Self.t0).lapses == 0)
    }

    @Test func sessionQueueDueAndNewCards() {
        let s = StudyScheduler(calendar: utc)
        var set = StudySet(cards: [card("new1", "a"), card("due", "b"), card("later", "c"), card("empty", "")])
        set.cards[1].review = s.review(nil, .knewIt, at: Self.t0.addingTimeInterval(-3 * 86400))
        set.cards[2].review = s.review(s.review(nil, .knewIt, at: Self.t0), .knewIt, at: Self.t0)
        let now = Self.t0
        var q = StudySessionQueue(set, mode: .due, now: now)
        #expect(q.queue == ["due", "new1"])
        let firstMiss = q.answer(.stillLearning)
        #expect(firstMiss) // first miss may lower ease
        #expect(q.queue == ["new1", "due"])
        q.answer(.knewIt)
        let secondMiss = q.answer(.stillLearning)
        #expect(!secondMiss) // second miss of "due": no
        q.answer(.knewIt)
        #expect(q.isFinished && q.knewIt == ["due", "new1"] && q.stillLearning == ["due"] && q.answered == 4)
        #expect(q.progress == 1)
        let all = StudySessionQueue(set, mode: .all, now: now)
        #expect(all.queue == ["new1", "due", "later"])
        #expect(set.nextDue(after: now) == set.cards[2].review?.due)
        // A seeded shuffle is repeatable and keeps every card.
        let a = StudySessionQueue(set, mode: .all, now: now, shuffle: true, seed: 7)
        let b = StudySessionQueue(set, mode: .all, now: now, shuffle: true, seed: 7)
        #expect(a.queue == b.queue && Set(a.queue) == Set(all.queue))
    }

    @Test func progressStates() {
        let s = StudyScheduler(calendar: utc)
        var c = card("A", "x")
        #expect(c.progress == .new)
        c.review = s.review(nil, .stillLearning, at: Self.t0)
        #expect(c.progress == .stillLearning)
        c.review = s.review(c.review, .knewIt, at: Self.t0)
        #expect(c.progress == .knewIt)
    }

    @Test func mergeKeepsBothSidesEdits() {
        let s = StudyScheduler(calendar: utc)
        let base = StudySet(cards: [card("A", "a"), card("B", "b"), card("C", "c"), card("D", "d")])
        var ours = base
        ours.cards[0].front.text = "a (ours)"                       // edit A
        ours.cards.removeAll { $0.id == "C" }                        // delete C
        ours.cards.append(card("O", "ours new"))                     // add O
        ours.cards[1].review = s.review(nil, .knewIt, at: Self.t0)   // study B
        var theirs = base
        theirs.cards[1].front.text = "b (theirs)"                    // edit B's text
        theirs.cards.removeAll { $0.id == "D" }                      // delete D
        theirs.cards.insert(card("T", "theirs new"), at: 1)          // add T after A
        theirs.startWith = .back
        let merged = StudySet.merge(base: base, ours: ours, theirs: theirs)
        #expect(merged.cards.map(\.id) == ["A", "T", "B", "O"])
        #expect(merged.card("A")?.front.text == "a (ours)")
        #expect(merged.card("B")?.front.text == "b (theirs)")       // we only studied B
        #expect(merged.card("B")?.review != nil)
        #expect(merged.startWith == .back)
    }

    @Test func mergeNewerReviewWinsAndDeletesOfChangedCardsAreUndone() {
        let s = StudyScheduler(calendar: utc)
        let base = StudySet(cards: [card("A", "a"), card("B", "b")])
        var ours = base
        ours.cards[0].review = s.review(nil, .knewIt, at: Self.t0)
        ours.cards[0].back.text = "ours back"
        ours.cards.removeAll { $0.id == "B" }
        var theirs = base
        theirs.cards[0].review = s.review(nil, .stillLearning, at: Self.t0.addingTimeInterval(60))
        theirs.cards[1].front.text = "b edited"
        let merged = StudySet.merge(base: base, ours: ours, theirs: theirs)
        #expect(merged.card("A")?.back.text == "ours back")
        #expect(merged.card("A")?.review?.repetitions == 0) // theirs is newer
        #expect(merged.card("B")?.front.text == "b edited") // they changed it: our delete is undone
        // A card they deleted that we changed comes back; one we did not change stays deleted.
        var ours2 = base
        ours2.cards[0].front.text = "changed"
        let theirs2 = StudySet(cards: [])
        #expect(StudySet.merge(base: base, ours: ours2, theirs: theirs2).cards.map(\.id) == ["A"])
    }
}
