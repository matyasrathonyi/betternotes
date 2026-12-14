import Foundation
import NibFormat
import Testing
@testable import NibStore

/// Tags on packages ride in the synced favourites files (`FavoritesLog.tags`): per item key, per tag, the later mark
/// wins, untags kept as marks, keyed by manifest id so a tag follows renames and moves made anywhere.
@Suite struct SyncedTagsTests {
    final class Device {
        var book: FavoritesBook
        let folder: URL
        let io = PackageIO(label: "test.tags")

        init(_ id: String, folder: URL) {
            book = FavoritesBook(own: FavoritesLog(device: id))
            self.folder = folder
        }

        func upload() async throws { try await FavoritesFiles.write(book.own, folder: folder, io: io) }

        func download() async {
            let read = await FavoritesFiles.readAll(folder: folder, device: book.own.device, io: io)
            book.absorb(ownFromDisk: read.own, others: read.others)
        }

        func sync() async throws {
            try await upload()
            await download()
        }

        func tags(_ id: String) -> [String] { book.tags(.document(id)) }
    }

    private func t(_ s: Double) -> Date { Date(timeIntervalSince1970: 1_765_000_000 + s) }

    private func pair() throws -> (TempLibrary, Device, Device) {
        let lib = try TempLibrary()
        let folder = lib.root.favorites
        return (lib, Device("IPAD", folder: folder), Device("MAC", folder: folder))
    }

    @Test func aTagSetOnOneDeviceShowsOnTheOther() async throws {
        let (lib, ipad, mac) = try pair()
        defer { lib.cleanup() }
        ipad.book.setTag("school", on: true, for: .document("A"), now: t(1))
        ipad.book.setTag("project/alpha", on: true, for: .document("A"), now: t(1))
        ipad.book.setTag("school", on: true, for: .document("B"), now: t(1))
        try await ipad.sync()
        try await mac.sync()
        #expect(mac.tags("A") == ["project/alpha", "school"])
        #expect(mac.tags("B") == ["school"])
        #expect(mac.book.tagged.count == 2)
        // Stars are untouched by tags.
        #expect(mac.book.starred.isEmpty)
    }

    /// Both devices tag and untag offline, then sync in either order: per tag the later change wins and nothing is lost.
    @Test func twoDevicesEditingTagsOfflineMerge() async throws {
        let (lib, ipad, mac) = try pair()
        defer { lib.cleanup() }
        ipad.book.setTag("a", on: true, for: .document("P"), now: t(1))
        ipad.book.setTag("b", on: true, for: .document("P"), now: t(1))
        try await ipad.sync()
        try await mac.sync()
        // Offline: the iPad removes a and adds c; the Mac removes b and adds d; both touch e, the Mac later.
        ipad.book.setTag("a", on: false, for: .document("P"), now: t(10))
        ipad.book.setTag("c", on: true, for: .document("P"), now: t(11))
        ipad.book.setTag("e", on: true, for: .document("P"), now: t(12))
        mac.book.setTag("b", on: false, for: .document("P"), now: t(13))
        mac.book.setTag("d", on: true, for: .document("P"), now: t(14))
        mac.book.setTag("e", on: true, for: .document("P"), now: t(15))
        mac.book.setTag("e", on: false, for: .document("P"), now: t(16))
        try await mac.upload()
        try await ipad.upload()
        await mac.download()
        await ipad.download()
        #expect(ipad.tags("P") == ["c", "d"])
        #expect(mac.tags("P") == ipad.tags("P"))
        // A third device reading both files in another order gets the same.
        let third = Device("PHONE", folder: lib.root.favorites)
        await third.download()
        #expect(third.tags("P") == ["c", "d"])
    }

    @Test func aTagChangeWinsOverWhatTheDeviceSawEvenWithASlowClock() async throws {
        let (lib, ipad, mac) = try pair()
        defer { lib.cleanup() }
        ipad.book.setTag("x", on: true, for: .document("P"), now: t(100))
        try await ipad.sync()
        try await mac.sync()
        // The Mac's clock is 90 s behind: its untag still comes after the tag it saw.
        mac.book.setTag("x", on: false, for: .document("P"), now: t(10))
        try await mac.sync()
        await ipad.download()
        #expect(ipad.tags("P").isEmpty)
    }

    /// Tags fold case: `Work` and `work` are one tag. Untagging takes every spelling off; tagging again with
    /// another spelling while one is on changes nothing.
    @Test func spellingsThatFoldTogetherAreOneTag() {
        var book = FavoritesBook(own: FavoritesLog(device: "D"))
        let c1 = book.setTag("Work", on: true, for: .document("P"), now: t(1))
        #expect(c1)
        let c2 = book.setTag("work", on: true, for: .document("P"), now: t(2))
        #expect(!c2)
        #expect(book.tags(.document("P")) == ["Work"])
        // Another device's spelling joined in: still shown once.
        book.absorb(ownFromDisk: [], others: [FavoritesLog(device: "E", tags: ["id:P": ["WORK": FavoriteMark(on: true, at: 5)]])])
        #expect(book.tags(.document("P")).count == 1)
        let c3 = book.setTag("work", on: false, for: .document("P"), now: t(10))
        #expect(c3)
        #expect(book.tags(.document("P")).isEmpty)
    }

    /// Packages are keyed by manifest id: a rename or a move (by any app, on any device) changes no key, and `follow`
    /// for a folder move touches only path keys.
    @Test func renameAndMoveKeepTags() async throws {
        let (lib, ipad, mac) = try pair()
        defer { lib.cleanup() }
        ipad.book.setTag("trip", on: true, for: .document("PKG"), now: t(1))
        ipad.book.set(.folder("School"), on: true, now: t(1))
        try await ipad.sync()
        try await mac.sync()
        mac.book.follow(from: "School", to: "Archive/School", now: t(10))
        try await mac.sync()
        await ipad.download()
        #expect(ipad.tags("PKG") == ["trip"])
        #expect(mac.tags("PKG") == ["trip"])
    }

    @Test func aKindSwitchMovesTheTags() {
        var book = FavoritesBook(own: FavoritesLog(device: "D"))
        book.setTag("a", on: true, for: .document("OLD"), now: t(1))
        book.setTag("b", on: true, for: .document("OLD"), now: t(1))
        let c4 = book.replace(.document("OLD"), with: .document("NEW"), now: t(2))
        #expect(c4)
        #expect(book.tags(.document("OLD")).isEmpty)
        #expect(book.tags(.document("NEW")) == ["a", "b"])
        #expect(book.starred.isEmpty)
    }

    /// A write joins the tags the file already holds and those of its conflict versions, as it does stars.
    @Test func aWriteNeverDropsTagsTheFileHeld() async throws {
        let (lib, ipad, _) = try pair()
        defer { lib.cleanup() }
        ipad.book.setTag("a", on: true, for: .document("P"), now: t(1))
        ipad.book.setTag("b", on: true, for: .document("P"), now: t(1))
        ipad.book.setTag("b", on: false, for: .document("P"), now: t(2))
        try await ipad.upload()
        let again = Device("IPAD", folder: lib.root.favorites)
        again.book.setTag("c", on: true, for: .document("P"), now: t(3))
        let written = try await FavoritesFiles.write(again.book.own, folder: again.folder, io: again.io)
        #expect(Set(written.tags["id:P"]?.keys ?? [:].keys) == ["a", "b", "c"])
        await again.download()
        #expect(again.tags("P") == ["a", "c"])
    }

    @Test func aConflictVersionsTagsAreJoined() {
        let current = FavoritesLog(device: "D", tags: ["id:P": ["a": FavoriteMark(on: true, at: 10), "b": FavoriteMark(on: false, at: 30)]])
        let loser = FavoritesLog(device: "D", tags: ["id:P": ["b": FavoriteMark(on: true, at: 20), "c": FavoriteMark(on: true, at: 25)]])
        var own = FavoritesBook(own: FavoritesLog(device: "D"))
        own.absorb(ownFromDisk: [current, loser], others: [])
        #expect(own.tags(.document("P")) == ["a", "c"])
        var other = FavoritesBook(own: FavoritesLog(device: "E"))
        other.absorb(ownFromDisk: [], others: [loser, current])
        #expect(other.tags(.document("P")) == ["a", "c"])
    }

    /// A file written before tags existed reads with none, and a device that never tagged writes no `tags` key, so its
    /// file stays what it was.
    @Test func filesWithoutTagsReadAndWriteAsBefore() throws {
        let old = Data(#"{"format":"nib.favorites","version":1,"device":"D","marks":{"id:A":{"on":true,"at":5}}}"#.utf8)
        let log = try NibJSON.decode(FavoritesLog.self, from: old)
        #expect(log.tags.isEmpty)
        #expect(log.marks["id:A"] == FavoriteMark(on: true, at: 5))
        let written = String(decoding: try NibJSON.encode(log), as: UTF8.self)
        #expect(!written.contains("tags"))
        var tagged = log
        tagged.tags = ["id:A": ["x": FavoriteMark(on: true, at: 6)]]
        let back = try NibJSON.decode(FavoritesLog.self, from: NibJSON.encode(tagged))
        #expect(back == tagged)
    }

    @Test func sameMarksSeesTagChanges() {
        var a = FavoritesLog(device: "D")
        #expect(a.sameMarks(as: nil))
        a.tags = ["id:P": ["x": FavoriteMark(on: true, at: 1)]]
        #expect(!a.sameMarks(as: nil))
        #expect(!a.sameMarks(as: FavoritesLog(device: "D")))
        #expect(a.sameMarks(as: a))
    }

    /// A switch to or from a Markdown note moves no tag marks: the note keeps its tags itself (the app writes them in).
    @Test func aSwitchToANoteLeavesTheMarksForTheAppToMove() {
        var book = FavoritesBook(own: FavoritesLog(device: "D"))
        book.setTag("a", on: true, for: .document("OLD"), now: t(1))
        book.set(.document("OLD"), on: true, now: t(1))
        let changed = book.replace(.document("OLD"), with: .note("Plan.md"), now: t(2))
        #expect(changed)
        #expect(book.starred == [.note("Plan.md")])
        #expect(book.tags(.note("Plan.md")).isEmpty)
        #expect(book.tags(.document("OLD")) == ["a"])
    }
}
