import Foundation
import NibFormat
import Testing
@testable import NibStore

/// Import phase 4a: page labels saved with the manifest and kept in a merge like bookmarks.
@Suite struct PageLabelStoreTests {
    @Test func labelSavesReopensAndClears() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        let p2 = try await pkg.addPage(after: p1)
        try await pkg.flush()

        try await pkg.setLabel("iv", for: p2)
        #expect(await pkg.hasUnsavedChanges)
        try await pkg.flush()
        let disk = try lib.manifestOnDisk(url)
        #expect(disk.pages.map(\.label) == [nil, "iv"] && disk.formatVersion >= 2)
        _ = try await pkg.close()

        let again = try await NotebookPackage.open(url, root: lib.root)
        #expect(await again.manifest.pages[1].label == "iv")
        try await again.setLabel("  ", for: p2)
        try await again.flush()
        #expect(try lib.manifestOnDisk(url).pages[1].label == nil)
        await #expect(throws: StoreError.pageNotFound(PageID("nope"))) {
            try await again.setLabel("x", for: PageID("nope"))
        }
        _ = try await again.close()
    }

    @Test func ourLabelWinsInAMergeAndTheirsStaysOtherwise() {
        let p1 = PageID("P1"), p2 = PageID("P2")
        let local = Manifest(title: "N", pages: [Page(id: p1, label: "mine"), Page(id: p2)])
        let remote = Manifest(title: "N", pages: [Page(id: p1, label: "theirs"), Page(id: p2, label: "kept")])
        let merged = ManifestMerge.merge(local: local, remote: remote, localAdded: [], localRemoved: [],
                                         localMetadataEdited: false, localLabels: [p1: "mine"])
        #expect(merged.pages.map(\.label) == ["mine", "kept"])
        let cleared = ManifestMerge.merge(local: local, remote: remote, localAdded: [], localRemoved: [],
                                          localMetadataEdited: false, localLabels: [p2: ""])
        #expect(cleared.pages.map(\.label) == ["theirs", nil])
    }

    @Test func pdfCoverMakesTheCoverPage() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        try await pkg.setCover(.pdf(asset: "assets/cover.pdf"))
        try await pkg.flush()
        let disk = try lib.manifestOnDisk(url)
        #expect(disk.cover == .pdf(asset: "assets/cover.pdf") && disk.coverPage?.paper.isPDFCover == true)
        #expect(disk.pages.count == 2 && disk.formatVersion >= 2)
        _ = try await pkg.close()
    }

    /// Undo of Delete Page brings the page back under its own id with its label, so
    /// links to it work after reopening. Before the removal is saved (cancelled, files in place) and after.
    @Test func restoredPageKeepsItsIdLabelAndObjects() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "R", root: lib.root)
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        let p2 = try await pkg.addPage(after: p1)
        var o = try await pkg.loadObjects(p2)
        let z = try o.layers[0].zForNewObject(.belowInk)
        o.layers[0].items.append(.text(TextObject(header: ObjectHeader(id: "T1", z: z, frame: Rect(x: 1, y: 1, w: 50, h: 20)),
                                                  text: "keep me")))
        try await pkg.stageObjects(page: p2, objects: o, editGeneration: 1)
        try await pkg.setLabel("A-1", for: p2)
        try await pkg.setBookmark(true, for: p2)
        try await pkg.flush()

        // Removed and restored before a save: nothing moves, the page is as it was.
        try await pkg.removePage(p2)
        let back = try await pkg.restorePage(p2, at: 1)
        #expect(back.id == p2 && back.label == "A-1" && back.bookmarked && back.objects != nil)
        try await pkg.flush()
        var disk = try lib.manifestOnDisk(url)
        #expect(disk.pages.map(\.id) == [p1, p2] && disk.pages[1].label == "A-1")
        #expect(lib.exists(url, "objects/\(p2).json"))

        // Removed, saved (files moved to removed/), then restored: same id and label, objects read back.
        try await pkg.removePage(p2)
        try await pkg.flush()
        #expect(!lib.exists(url, "objects/\(p2).json"))
        let again = try await pkg.restorePage(p2, at: 5)
        #expect(again.id == p2 && again.label == "A-1" && again.objects == nil && !again.inked)
        #expect(await pkg.removedObjects(of: p2) == o)
        try await pkg.stageObjects(page: p2, objects: o, editGeneration: 2)
        try await pkg.flush()
        disk = try lib.manifestOnDisk(url)
        #expect(disk.pages.map(\.id) == [p1, p2] && disk.pages[1].label == "A-1" && disk.pages[1].bookmarked)
        #expect(lib.exists(url, "objects/\(p2).json"))
        _ = try await pkg.close()

        // Reopened: the page is there under its id. A page never removed cannot be restored.
        let reopened = try await NotebookPackage.open(url, root: lib.root)
        #expect(await reopened.manifest.page(p2)?.label == "A-1")
        await #expect(throws: StoreError.pageExists(p2)) { try await reopened.restorePage(p2, at: 0) }
        await #expect(throws: StoreError.pageNotFound(PageID("nope"))) { try await reopened.restorePage(PageID("nope"), at: 0) }
        _ = try await reopened.close()
    }
}
