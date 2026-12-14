import Foundation
import Testing
@testable import NibStore

@Suite struct RecentDocumentsTests {
    @Test func recordPutsNewestFirstWithoutDuplicates() {
        var r = RecentDocuments()
        r.record("a", at: Date(timeIntervalSince1970: 1))
        r.record("b", at: Date(timeIntervalSince1970: 2))
        r.record("a", at: Date(timeIntervalSince1970: 3))
        #expect(r.ids == ["a", "b"])
        #expect(r.entries[0].openedAt == Date(timeIntervalSince1970: 3))
    }

    @Test func recordIgnoresEmptyIDs() {
        var r = RecentDocuments()
        r.record("")
        #expect(r.ids.isEmpty)
    }

    @Test func keepsAtMostTheLimit() {
        var r = RecentDocuments()
        for i in 0..<(RecentDocuments.limit + 5) { r.record("n\(i)") }
        #expect(r.ids.count == RecentDocuments.limit)
        #expect(r.ids.first == "n\(RecentDocuments.limit + 4)")
        #expect(!r.ids.contains("n0"))
    }

    @Test func pruneAndVisible() {
        var r = RecentDocuments()
        ["a", "b", "c", "d"].forEach { r.record($0) }
        #expect(r.visible(in: ["a", "c", "d"], count: 2) == ["d", "c"])
        let first = r.prune(keeping: ["a", "b"])
        #expect(first)
        #expect(r.ids == ["b", "a"])
        let second = r.prune(keeping: ["a", "b"])
        #expect(!second)
        r.clear()
        #expect(r.ids.isEmpty)
    }

    @Test func roundTripsThroughAFile() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "recents-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "sub/recent-documents.json")
        #expect(RecentDocuments.load(from: url) == RecentDocuments())
        var r = RecentDocuments()
        r.record("x", at: Date(timeIntervalSince1970: 1_000_000))
        try r.save(to: url)
        #expect(RecentDocuments.load(from: url) == r)
        try Data("not json".utf8).write(to: url)
        #expect(RecentDocuments.load(from: url).ids.isEmpty)
    }
}

@Suite struct LibraryMoveRulesTests {
    @Test func notebooksMoveAnywhereButTheirOwnFolder() {
        #expect(LibraryMoveRules.canMove(itemPath: "A.nibnote", isFolder: false, into: "School"))
        #expect(!LibraryMoveRules.canMove(itemPath: "A.nibnote", isFolder: false, into: ""))
        #expect(LibraryMoveRules.canMove(itemPath: "School/A.nibnote", isFolder: false, into: ""))
        #expect(!LibraryMoveRules.canMove(itemPath: "School/A.nibnote", isFolder: false, into: "School"))
    }

    @Test func foldersNeverMoveIntoThemselvesOrBelow() {
        #expect(!LibraryMoveRules.canMove(itemPath: "School", isFolder: true, into: "School"))
        #expect(!LibraryMoveRules.canMove(itemPath: "School", isFolder: true, into: "School/Maths"))
        #expect(LibraryMoveRules.canMove(itemPath: "School", isFolder: true, into: "Schooling"))
        #expect(LibraryMoveRules.canMove(itemPath: "School/Maths", isFolder: true, into: ""))
        #expect(!LibraryMoveRules.canMove(itemPath: "", isFolder: true, into: "School"))
    }

    @Test func parentPaths() {
        #expect(LibraryMoveRules.parent(of: "A") == "")
        #expect(LibraryMoveRules.parent(of: "School/Maths/A.nibnote") == "School/Maths")
    }
}
