import Foundation
import Testing
@testable import NibStore

@Suite struct LibraryRecentsTests {
    typealias C = LibraryRecents.Candidate<String>
    let now = Date(timeIntervalSince1970: 100 * 86_400)

    private func day(_ d: Double) -> Date { now.addingTimeInterval(-d * 86_400) }

    private func opened(_ pairs: [(String, Double)]) -> RecentDocuments {
        var r = RecentDocuments()
        // `record` puts each first: record oldest first so the list ends newest first.
        for (id, d) in pairs.sorted(by: { $0.1 > $1.1 }) { r.record(id, at: day(d)) }
        return r
    }

    @Test func openedHereAloneIsNewestFirst() {
        let items = [C(id: "a", documentID: "A", modified: nil), C(id: "b", documentID: "B", modified: nil),
                     C(id: "c", documentID: "C", modified: nil)]
        #expect(LibraryRecents.order(items, opened: opened([("A", 3), ("B", 1)]), now: now) == ["b", "a"])
    }

    @Test func anEditOnAnotherDeviceMovesAnItemAboveOneOpenedHere() {
        // A was opened here 5 days ago and edited elsewhere 1 day ago; B was opened here 2 days ago.
        let items = [C(id: "a", documentID: "A", modified: day(1)), C(id: "b", documentID: "B", modified: day(10))]
        #expect(LibraryRecents.order(items, opened: opened([("A", 5), ("B", 2)]), now: now) == ["a", "b"])
    }

    @Test func editedOnlyItemsCountForTheWindow() {
        let items = [C(id: "fresh", documentID: "F", modified: day(29)), C(id: "old", documentID: "O", modified: day(31)),
                     C(id: "openedLongAgo", documentID: "L", modified: day(400))]
        let order = LibraryRecents.order(items, opened: opened([("L", 200)]), now: now)
        // Opened here stays whatever its age; edited only drops after 30 days.
        #expect(order == ["fresh", "openedLongAgo"])
    }

    @Test func foldersLockedAndUnreadStayOut() {
        let items = [C(id: "folder", documentID: "D", modified: day(1), isDocument: false),
                     C(id: "locked", documentID: "K", modified: day(1), isLocked: true),
                     C(id: "unread", documentID: nil, modified: day(1)),
                     C(id: "empty", documentID: "", modified: day(1)),
                     C(id: "doc", documentID: "X", modified: day(2))]
        #expect(LibraryRecents.order(items, opened: opened([("K", 0), ("D", 0)]), now: now) == ["doc"])
    }

    @Test func eachDocumentOnce() {
        // Two packages with one manifest id (a copy made outside the app): the newer shows, once.
        let items = [C(id: "copy1", documentID: "S", modified: day(4)), C(id: "copy2", documentID: "S", modified: day(2)),
                     C(id: "dup", documentID: "T", modified: day(3)), C(id: "dup", documentID: "U", modified: day(1))]
        #expect(LibraryRecents.order(items, opened: RecentDocuments(), now: now) == ["dup", "copy2"])
    }

    @Test func capAndLimit() {
        let items = (0..<50).map { C(id: "n\($0)", documentID: "N\($0)", modified: day(Double($0) / 10)) }
        let all = LibraryRecents.order(items, opened: RecentDocuments(), now: now)
        #expect(all.count == LibraryRecents.cap)
        #expect(all.first == "n0")
        #expect(LibraryRecents.order(items, opened: RecentDocuments(), now: now, limit: 3) == ["n0", "n1", "n2"])
        #expect(LibraryRecents.order(items, opened: RecentDocuments(), now: now, limit: 0).isEmpty)
    }

    @Test func tiesPreferOpenedHereThenLibraryOrder() {
        let items = [C(id: "edited", documentID: "E", modified: day(1)), C(id: "openedHere", documentID: "O", modified: nil),
                     C(id: "edited2", documentID: "E2", modified: day(1))]
        #expect(LibraryRecents.order(items, opened: opened([("O", 1)]), now: now) == ["openedHere", "edited", "edited2"])
    }

    @Test func aClockALittleAheadCountsAsNowFurtherIsIgnored() {
        let items = [C(id: "soon", documentID: "S", modified: now.addingTimeInterval(600)),
                     C(id: "farAhead", documentID: "F", modified: now.addingTimeInterval(86_400 * 365)),
                     C(id: "farAheadOpened", documentID: "G", modified: now.addingTimeInterval(86_400 * 365)),
                     C(id: "justOpened", documentID: "J", modified: nil)]
        // Ten minutes ahead is clamped to now and ties with an item opened now (opened here wins the tie); a year
        // ahead is not believed: edited only, it stays out; opened here, its opened date counts.
        #expect(LibraryRecents.order(items, opened: opened([("J", 0), ("G", 2)]), now: now)
                == ["justOpened", "soon", "farAheadOpened"])
    }
}
