import Foundation
import NibFormat
import Testing
@testable import NibStore

/// Favourites follow the item to the user's other devices (`FavoritesBook`, `FavoritesFiles`): each device writes its
/// own file in one shared folder, reads every file and joins them, per key the later change winning.
@Suite struct SyncedFavoritesTests {
    /// One simulated device: its book and the shared folder (the iCloud container's `Favorites/`).
    final class Device {
        var book: FavoritesBook
        let folder: URL
        let io = PackageIO(label: "test.favorites")

        init(_ id: String, folder: URL) {
            book = FavoritesBook(own: FavoritesLog(device: id))
            self.folder = folder
        }

        /// Writes this device's file (it went online).
        func upload() async throws { try await FavoritesFiles.write(book.own, folder: folder, io: io) }

        /// Reads every file (iCloud brought the others').
        func download() async {
            let read = await FavoritesFiles.readAll(folder: folder, device: book.own.device, io: io)
            book.absorb(ownFromDisk: read.own, others: read.others)
        }

        func sync() async throws {
            try await upload()
            await download()
        }

        var starred: [String] { book.starred.map(\.raw).sorted() }
    }

    private func t(_ s: Double) -> Date { Date(timeIntervalSince1970: 1_765_000_000 + s) }

    private func pair() throws -> (TempLibrary, Device, Device) {
        let lib = try TempLibrary()
        let folder = lib.root.favorites
        return (lib, Device("IPAD", folder: folder), Device("MAC", folder: folder))
    }

    @Test func aStarSetOnOneDeviceShowsOnTheOther() async throws {
        let (lib, ipad, mac) = try pair()
        defer { lib.cleanup() }
        ipad.book.set(.document("A"), on: true, now: t(1))
        ipad.book.set(.note("Inbox/Idea.md"), on: true, now: t(1))
        ipad.book.set(.folder("School"), on: true, now: t(1))
        try await ipad.sync()
        try await mac.sync()
        #expect(mac.starred == ["folder:School", "id:A", "note:Inbox/Idea.md"])
        // The file lives beside Recently Deleted, never in Documents (the library, Files and Finder do not list it).
        #expect(FileManager.default.fileExists(atPath: FavoritesFiles.fileURL(folder: lib.root.favorites, device: "IPAD").path))
        #expect(!lib.root.favorites.path.hasPrefix(lib.root.documents.path))
    }

    @Test func twoDevicesOfflineMergeWithoutLosingAStar() async throws {
        let (lib, ipad, mac) = try pair()
        defer { lib.cleanup() }
        // Both start from a synced star on A and B.
        ipad.book.set(.document("A"), on: true, now: t(1))
        ipad.book.set(.document("B"), on: true, now: t(1))
        try await ipad.sync()
        try await mac.sync()
        // Offline: the iPad stars C and unstars A; the Mac stars D and unstars B.
        ipad.book.set(.document("C"), on: true, now: t(10))
        ipad.book.set(.document("A"), on: false, now: t(11))
        mac.book.set(.document("D"), on: true, now: t(12))
        mac.book.set(.document("B"), on: false, now: t(13))
        try await ipad.upload()
        try await mac.upload()
        await ipad.download()
        await mac.download()
        #expect(ipad.starred == ["id:C", "id:D"])
        #expect(mac.starred == ipad.starred)
    }

    @Test func theLaterChangeWinsWhenBothTouchOneItemOffline() async throws {
        let (lib, ipad, mac) = try pair()
        defer { lib.cleanup() }
        ipad.book.set(.document("A"), on: true, now: t(1))
        try await ipad.sync()
        try await mac.sync()
        // Offline: the Mac unstars A, then the iPad unstars and stars it again later.
        mac.book.set(.document("A"), on: false, now: t(20))
        ipad.book.set(.document("A"), on: false, now: t(10))
        ipad.book.set(.document("A"), on: true, now: t(30))
        try await mac.upload()
        try await ipad.upload()
        await mac.download()
        await ipad.download()
        #expect(mac.book.isOn(.document("A")))
        #expect(ipad.book.isOn(.document("A")))
    }

    @Test func aTieKeepsTheStar() {
        let star = FavoriteMark(on: true, at: 5), unstar = FavoriteMark(on: false, at: 5)
        #expect(FavoritesLog.join([["k": unstar], ["k": star]])["k"] == star)
        #expect(FavoritesLog.join([["k": star], ["k": unstar]])["k"] == star)
    }

    @Test func aChangeWinsOverWhatTheDeviceSawEvenWithASlowClock() async throws {
        let (lib, ipad, mac) = try pair()
        defer { lib.cleanup() }
        // The iPad's clock runs an hour ahead: its star is stamped in the Mac's future.
        ipad.book.set(.document("A"), on: true, now: t(3600))
        try await ipad.sync()
        try await mac.sync()
        // The Mac, seeing the star, unstars it at its own (earlier) time: the unstar still wins.
        mac.book.set(.document("A"), on: false, now: t(5))
        try await mac.sync()
        await ipad.download()
        #expect(!ipad.book.isOn(.document("A")))
        #expect(!mac.book.isOn(.document("A")))
    }

    @Test func aRenameAndAMoveOnTheOtherDeviceCarryTheStar() async throws {
        let (lib, ipad, mac) = try pair()
        defer { lib.cleanup() }
        ipad.book.set(.note("Inbox/Idea.md"), on: true, now: t(1))
        ipad.book.set(.folder("School"), on: true, now: t(1))
        ipad.book.set(.note("School/Math/Algebra.md"), on: true, now: t(1))
        ipad.book.set(.folder("School/Math"), on: true, now: t(1))
        ipad.book.set(.document("PKG"), on: true, now: t(1))
        try await ipad.sync()
        try await mac.sync()
        // The Mac renames the note, and moves the School folder into Archive (packages keep their id key).
        let changed1 = mac.book.follow(from: "Inbox/Idea.md", to: "Inbox/Better idea.md", now: t(10))
        #expect(changed1)
        let changed2 = mac.book.follow(from: "School", to: "Archive/School", now: t(11))
        #expect(changed2)
        try await mac.sync()
        await ipad.download()
        let want = ["folder:Archive/School", "folder:Archive/School/Math", "id:PKG", "note:Archive/School/Math/Algebra.md",
                    "note:Inbox/Better idea.md"]
        #expect(ipad.starred == want)
        #expect(mac.starred == want)
        // A path that only shares a prefix is not inside the folder.
        ipad.book.set(.folder("Schoolwork"), on: true, now: t(20))
        let changed3 = ipad.book.follow(from: "Archive/School/Ma", to: "X", now: t(21))
        #expect(!changed3)
        let changed4 = ipad.book.follow(from: "Archive/School", to: "Old", now: t(22))
        #expect(changed4)
        #expect(ipad.book.isOn(.folder("Schoolwork")))
        #expect(ipad.book.isOn(.folder("Old/Math")))
    }

    /// Trash keeps stars, as before: a package by id, a note or folder by path, so a restored item shows starred.
    @Test func anItemDeletedOnOneDeviceKeepsItsStarForARestore() async throws {
        let (lib, ipad, mac) = try pair()
        defer { lib.cleanup() }
        ipad.book.set(.folder("Trip"), on: true, now: t(1))
        ipad.book.set(.document("PKG"), on: true, now: t(1))
        try await ipad.sync()
        try await mac.sync()
        // The Mac trashes both (no favourites change); the iPad lists neither, the stars stay for a restore.
        try await mac.sync()
        await ipad.download()
        #expect(ipad.starred == ["folder:Trip", "id:PKG"])
    }

    @Test func aKindSwitchMovesTheStar() {
        var book = FavoritesBook(own: FavoritesLog(device: "D"))
        book.set(.document("PKG"), on: true, now: t(1))
        let changed5 = book.replace(.document("PKG"), with: .note("Plan.md"), now: t(2))
        #expect(changed5)
        #expect(book.starred == [.note("Plan.md")])
        let changed6 = book.replace(.document("Other"), with: .note("X.md"), now: t(3))
        #expect(!changed6)
    }

    /// iCloud kept a conflict version of a device's file (the same device id wrote from two places): both versions are
    /// read (`FavoritesFiles.readAll` passes the versions with the file) and joined; nothing either held is lost.
    @Test func aConflictVersionIsJoinedNotLost() {
        var current = FavoritesLog(device: "D")
        current.marks = [FavoriteKey.document("A").raw: FavoriteMark(on: true, at: 10),
                         FavoriteKey.document("B").raw: FavoriteMark(on: false, at: 30)]
        var loser = FavoritesLog(device: "D")
        loser.marks = [FavoriteKey.document("B").raw: FavoriteMark(on: true, at: 20),
                       FavoriteKey.document("C").raw: FavoriteMark(on: true, at: 25)]
        // Read by its own device: both join its own log, which the next write carries.
        var own = FavoritesBook(own: FavoritesLog(device: "D"))
        own.absorb(ownFromDisk: [current, loser], others: [])
        #expect(own.starred == [.document("A"), .document("C")])
        #expect(own.own.marks.count == 3)
        // Read by another device: the same result.
        var other = FavoritesBook(own: FavoritesLog(device: "E"))
        other.absorb(ownFromDisk: [], others: [loser, current])
        #expect(other.starred == own.starred)
    }

    @Test func aChangeMadeWhileAReadRunsIsKept() {
        var book = FavoritesBook(own: FavoritesLog(device: "D"))
        let stale = book.own
        book.set(.document("A"), on: true, now: t(5))
        // The read started before the star; its copy of this device's file lacks it.
        book.absorb(ownFromDisk: [stale], others: [])
        #expect(book.isOn(.document("A")))
        #expect(book.own.marks[FavoriteKey.document("A").raw] != nil)
    }

    /// A write joins what the file already holds: a device that could not read its own file yet (not downloaded, or
    /// another Mac with the same id wrote it) never drops a mark from it.
    @Test func aWriteNeverDropsWhatTheFileHeld() async throws {
        let (lib, ipad, _) = try pair()
        defer { lib.cleanup() }
        ipad.book.set(.document("A"), on: true, now: t(1))
        ipad.book.set(.document("B"), on: true, now: t(1))
        ipad.book.set(.document("B"), on: false, now: t(2))
        try await ipad.upload()
        // The same device id, started without reading its file, stars C.
        let again = Device("IPAD", folder: lib.root.favorites)
        again.book.set(.document("C"), on: true, now: t(3))
        let written = try await FavoritesFiles.write(again.book.own, folder: again.folder, io: again.io)
        #expect(Set(written.marks.keys) == ["id:A", "id:B", "id:C"])
        await again.download()
        #expect(again.starred == ["id:A", "id:C"])
    }

    /// A file of this device that does not decode is kept beside it under a name nothing reads, then written anew.
    @Test func anUnreadableOwnFileIsKeptAside() async throws {
        let (lib, ipad, _) = try pair()
        defer { lib.cleanup() }
        let folder = lib.root.favorites
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("garbage".utf8).write(to: FavoritesFiles.fileURL(folder: folder, device: "IPAD"))
        ipad.book.set(.document("A"), on: true, now: t(1))
        try await ipad.sync()
        #expect(ipad.starred == ["id:A"])
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        let aside = try #require(names.first { $0.hasPrefix("IPAD.nibfavorites.unreadable-") })
        #expect(try Data(contentsOf: folder.appending(path: aside)) == Data("garbage".utf8))
    }

    /// A file of this device that cannot be read (not its bytes: the read fails) is left as it is and nothing is
    /// written over it; the write throws and the store writes again later.
    @Test func anOwnFileThatFailsToReadIsNeverWrittenOver() async throws {
        let (lib, ipad, _) = try pair()
        defer { lib.cleanup() }
        ipad.book.set(.document("A"), on: true, now: t(1))
        try await ipad.upload()
        let file = FavoritesFiles.fileURL(folder: lib.root.favorites, device: "IPAD")
        let before = try Data(contentsOf: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path) }
        let again = Device("IPAD", folder: lib.root.favorites)
        again.book.set(.document("C"), on: true, now: t(3))
        await #expect(throws: (any Error).self) {
            try await FavoritesFiles.write(again.book.own, folder: again.folder, io: again.io)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        #expect(try Data(contentsOf: file) == before)
        let names = try FileManager.default.contentsOfDirectory(atPath: lib.root.favorites.path)
        #expect(!names.contains { $0.contains("unreadable") })
    }

    @Test func badFilesAndOtherNamesAreSkipped() async throws {
        let (lib, ipad, mac) = try pair()
        defer { lib.cleanup() }
        ipad.book.set(.document("A"), on: true, now: t(1))
        try await ipad.upload()
        let folder = lib.root.favorites
        try Data("not json".utf8).write(to: folder.appending(path: "BROKEN.nibfavorites"))
        try Data(#"{"format":"other","marks":{"id:Z":{"on":true,"at":9}}}"#.utf8).write(to: folder.appending(path: "X.nibfavorites"))
        try Data(#"{"format":"nib.favorites","marks":{"id:Y":{"on":true,"at":9}}}"#.utf8).write(to: folder.appending(path: "notes.json"))
        await mac.download()
        #expect(mac.starred == ["id:A"])
    }

    @Test func unknownKeyKindsSurvive() async throws {
        let (lib, ipad, mac) = try pair()
        defer { lib.cleanup() }
        let future = FavoriteKey(raw: "tag:red")
        ipad.book.set(future, on: true, now: t(1))
        try await ipad.sync()
        await mac.download()
        #expect(mac.book.isOn(future))
        #expect(future.path == nil)
        let changed7 = mac.book.follow(from: "tag", to: "x", now: t(2))
        #expect(!changed7)
    }

    @Test func theDeviceIDIsMadeOnceAndKept() throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let a = FavoritesFiles.deviceID(support: lib.root.support)
        let b = FavoritesFiles.deviceID(support: lib.root.support)
        #expect(a == b)
        #expect(FavoritesFiles.isValidDevice(a))
        #expect(!FavoritesFiles.isValidDevice("../x"))
    }

    @Test func theFolderSitsBesideRecentlyDeleted() {
        let container = URL(filePath: "/c/", directoryHint: .isDirectory)
        let support = URL(filePath: "/s/", directoryHint: .isDirectory)
        #expect(StorageRoot.iCloud(container: container, applicationSupport: support).favorites.path == "/c/Favorites")
        #expect(StorageRoot.iCloud(container: container, applicationSupport: support, testFolder: "T").favorites.path
            == "/c/T Favorites")
        #expect(StorageRoot.local(documents: URL(filePath: "/d/"), applicationSupport: support).favorites.path
            == "/s/Nib/Favorites")
    }

    @Test func theFileRoundTrips() throws {
        var log = FavoritesLog(device: "D")
        log.marks = ["id:A": FavoriteMark(on: true, at: 1_765_000_000_123), "note:a/b.md": FavoriteMark(on: false, at: 7)]
        let back = try NibJSON.decode(FavoritesLog.self, from: NibJSON.encode(log))
        #expect(back == log)
    }
}
