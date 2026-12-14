import Foundation
import NibFormat
import Testing
@testable import NibStore

@Suite struct OutlineStoreTests {
    func entry(_ title: String, _ page: PageID, _ children: [OutlineEntry] = []) -> OutlineEntry {
        OutlineEntry(id: "id-\(title)", title: title, pageId: page, children: children)
    }

    @Test func outlineAndBookmarksSaveAndReopen() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        let p2 = try await pkg.addPage(after: p1)
        let p3 = try await pkg.addPage(after: p2)
        try await pkg.flush()

        let modifiedBefore = try lib.manifestOnDisk(url).modifiedAt
        try await pkg.setOutline([entry("One", p1, [entry("Two", p2, [entry("Three", p3)])]), entry("Again", p1)])
        try await pkg.setBookmark(true, for: p2)
        try await pkg.setBookmark(true, for: p3)
        try await pkg.setBookmark(false, for: p3)
        #expect(await pkg.hasUnsavedChanges)
        let report = try await pkg.flush()
        #expect(report.manifestWritten)

        let disk = try lib.manifestOnDisk(url)
        #expect(disk.outline.map(\.title) == ["One", "Again"])
        #expect(disk.outline[0].children[0].children[0].pageId == p3)
        #expect(disk.pages.map(\.bookmarked) == [false, true, false])
        #expect(disk.modifiedAt >= modifiedBefore)
        // The previous manifest is kept, as for every manifest write.
        #expect(lib.exists(url, "manifest.prev.json"))
        _ = try await pkg.close()

        let again = try await NotebookPackage.open(url, root: lib.root)
        #expect(await again.manifest.outline == disk.outline)
        #expect(await again.manifest.bookmarkedPages.map(\.id) == [p2])
        _ = try await again.close()
    }

    @Test func unchangedValuesDoNotDirtyTheManifest() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let p1 = await pkg.manifest.pages[0].id
        try await pkg.setOutline([])
        try await pkg.setBookmark(false, for: p1)
        #expect(await pkg.hasUnsavedChanges == false)
        await #expect(throws: StoreError.pageNotFound(PageID("nope"))) {
            try await pkg.setBookmark(true, for: PageID("nope"))
        }
    }

    @Test func outlineItemsOfMissingOrDeletedPagesAreDropped() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        let p2 = try await pkg.addPage(after: p1)
        let p3 = try await pkg.addPage(after: p2)

        // An item for a page the notebook does not have is never stored.
        try await pkg.setOutline([entry("Ghost", PageID("ghost")), entry("A", p1, [entry("B", p2, [entry("C", p3)])])])
        #expect(await pkg.manifest.outline.map(\.title) == ["A"])

        // Deleting p2 drops "B" and lifts "C" into its place under "A".
        try await pkg.setBookmark(true, for: p2)
        try await pkg.removePage(p2)
        let outline = await pkg.manifest.outline
        #expect(outline.count == 1)
        #expect(outline[0].children.map(\.title) == ["C"])
        try await pkg.flush()
        let disk = try lib.manifestOnDisk(url)
        #expect(disk.outline == outline)
        #expect(disk.pages.map(\.id) == [p1, p3])
    }

    @Test func danglingItemsWrittenByOthersAreDroppedOnOpen() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        _ = try await pkg.close()

        // An older reader deleted a page and kept the outline item that led to it.
        var m = try lib.manifestOnDisk(url)
        m.outline = [entry("Gone", PageID("deleted"), [entry("Kept", p1)])]
        try lib.foreignWrite(NibJSON.encode(m), url, "manifest.json")

        let again = try await NotebookPackage.open(url, root: lib.root)
        #expect(await again.manifest.outline.map(\.title) == ["Kept"])
        // Pruning alone writes nothing; the file is fixed by the next manifest write.
        #expect(await again.hasUnsavedChanges == false)
        try await again.setBookmark(true, for: p1)
        try await again.flush()
        #expect(try lib.manifestOnDisk(url).outline.map(\.title) == ["Kept"])
        _ = try await again.close()
    }

    @Test func concurrentManifestChangeKeepsOurOutlineAndBookmarksAndTheirs() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        let p2 = try await pkg.addPage(after: p1)
        try await pkg.setOutline([entry("Old", p1)])
        try await pkg.flush()

        // Another device adds a page, bookmarks p2, renames and writes its own outline.
        var theirs = try lib.manifestOnDisk(url)
        let remotePage = theirs.makePage()
        theirs.pages.append(remotePage)
        theirs.pages[1].bookmarked = true
        theirs.title = "Theirs"
        theirs.outline = [entry("Their item", remotePage.id)]
        try lib.foreignWrite(NibJSON.encode(theirs), url, "manifest.json")

        // Meanwhile we bookmark p1 and edit the outline.
        try await pkg.setBookmark(true, for: p1)
        try await pkg.setOutline([entry("Mine", p1, [entry("Sub", p2)])])
        let report = try await pkg.flush()
        #expect(report.mergedRemoteManifest)

        let disk = try lib.manifestOnDisk(url)
        #expect(disk.pages.map(\.id) == [p1, p2, remotePage.id])
        #expect(disk.pages.map(\.bookmarked) == [true, true, false]) // ours on p1, theirs on p2
        #expect(disk.outline.map(\.title) == ["Mine"]) // we edited it: ours wins as a whole
        #expect(disk.title == "Theirs")
        #expect(await pkg.manifest == disk)
        #expect(await pkg.hasUnsavedChanges == false)
    }

    @Test func concurrentChangeKeepsTheirOutlineWhenWeOnlyBookmarked() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        let p2 = try await pkg.addPage(after: p1)
        try await pkg.setBookmark(true, for: p2)
        try await pkg.setOutline([entry("Ours", p2)])
        try await pkg.flush()

        // Another device deletes p2 (with our outline item and bookmark) and outlines p1.
        var theirs = try lib.manifestOnDisk(url)
        theirs.pages.removeAll { $0.id == p2 }
        theirs.outline = [entry("Ours", p2), entry("Theirs", p1)] // an older reader keeps ours dangling
        try lib.foreignWrite(NibJSON.encode(theirs), url, "manifest.json")

        try await pkg.setBookmark(true, for: p1)
        try await pkg.flush()
        let disk = try lib.manifestOnDisk(url)
        #expect(disk.pages.map(\.id) == [p1])
        #expect(disk.pages[0].bookmarked)
        #expect(disk.outline.map(\.title) == ["Theirs"])
    }

    @Test func editsDuringAFlushAreKept() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        let p2 = try await pkg.addPage(after: p1)
        try await pkg.setBookmark(true, for: p1)
        try await pkg.setOutline([entry("First", p1)])
        async let first = pkg.flush()
        try await pkg.setBookmark(false, for: p1)
        try await pkg.setBookmark(true, for: p2)
        try await pkg.setOutline([entry("Second", p2)])
        _ = try await first
        // Whatever the interleaving, after one more flush the newest values are on disk.
        try await pkg.flush()
        let disk = try lib.manifestOnDisk(url)
        #expect(disk.pages.map(\.bookmarked) == [false, true])
        #expect(disk.outline.map(\.title) == ["Second"])
        #expect(await pkg.hasUnsavedChanges == false)
    }

    @Test func readOnlyNotebookRefusesOutlineAndBookmarkEdits() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        _ = try await pkg.close()
        var m = try lib.manifestOnDisk(url)
        m.minReaderFormatVersion = NibFormat.currentVersion + 1
        try lib.foreignWrite(NibJSON.encode(m), url, "manifest.json")

        let again = try await NotebookPackage.open(url, root: lib.root)
        #expect(await again.isReadOnly)
        await #expect(throws: StoreError.self) { try await again.setBookmark(true, for: p1) }
        await #expect(throws: StoreError.self) { try await again.setOutline([entry("X", p1)]) }
    }
}

@Suite struct OutlineMergePolicyTests {
    func manifest(_ ids: [String]) -> Manifest {
        var m = Manifest(id: "n", title: "T", createdAt: Date(timeIntervalSince1970: 0))
        m.pages = ids.map { m.makePage(id: PageID($0)) }
        return m
    }

    @Test func untouchedBookmarksComeFromRemote() {
        var local = manifest(["a", "b"])
        local.pages[0].bookmarked = true // stale: remote cleared it, we never touched it
        var remote = manifest(["a", "b"])
        remote.pages[1].bookmarked = true
        let merged = ManifestMerge.merge(local: local, remote: remote, localAdded: [], localRemoved: [],
                                         localMetadataEdited: false)
        #expect(merged.pages.map(\.bookmarked) == [false, true])
        let ours = ManifestMerge.merge(local: local, remote: remote, localAdded: [], localRemoved: [],
                                       localMetadataEdited: false, localBookmarks: [PageID("a"): true, PageID("b"): false])
        #expect(ours.pages.map(\.bookmarked) == [true, false])
    }

    @Test func mergedOutlineIsPrunedAgainstMergedPages() {
        var local = manifest(["a", "b"])
        local.outline = [OutlineEntry(id: "1", title: "B", pageId: PageID("b"),
                                      children: [OutlineEntry(id: "2", title: "A", pageId: PageID("a"))])]
        let remote = manifest(["a"])
        let merged = ManifestMerge.merge(local: local, remote: remote, localAdded: [], localRemoved: [],
                                         localMetadataEdited: false, localOutlineEdited: true)
        #expect(merged.outline.map(\.id) == ["2"])
    }
}
