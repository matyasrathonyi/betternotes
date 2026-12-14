import Foundation
import NibFormat
import Testing
@testable import NibStore

/// Notebooks written before the cover was a page open with the cover as page 1 and lose
/// nothing; the cover page is saved, numbered and kept in step with `manifest.cover`.
@Suite struct CoverPageStoreTests {
    static let navy = Cover.design("journey", variant: "navy", rgba: RGBA(hex: "#1F2A44FF")!)

    /// Writes a version 0 package as an older Nib left it: two inked pages, an objects file on page 2
    /// with a link to page 1, an outline, a bookmark and an audio recordings file whose marks name pages.
    @discardableResult
    func oldNotebook(_ lib: TempLibrary, cover: Cover?, pages: [Page]? = nil,
                     name: String = "Old") throws -> (url: URL, manifest: Manifest) {
        let url = lib.root.documents.appending(path: "\(name).nibnote", directoryHint: .isDirectory)
        let p1 = PageID("P1"), p2 = PageID("P2")
        var list = pages ?? [Page(id: p1, size: .a4, paper: .template(.grid), inked: true, inkContentVersion: 1),
                             Page(id: p2, size: .a4, paper: .blank, inked: true, inkContentVersion: 1,
                                  objects: Page.objectsPath(for: p2), bookmarked: true)]
        if pages == nil {
            try lib.foreignWrite(ink("one"), url, list[0].ink)
            try lib.foreignWrite(ink("two"), url, list[1].ink)
            let objects = #"{"format":"nib.page.objects","formatVersion":0,"minReaderFormatVersion":0,"pageId":"P2","layers":[],"link":{"kind":"page","pageId":"P1"}}"#
            try lib.foreignWrite(Data(objects.utf8), url, Page.objectsPath(for: p2))
            try lib.foreignWrite(Data(#"{"marks":[{"t":0,"pageId":"P1"},{"t":5,"pageId":"P2"}]}"#.utf8), url, "audio/recordings.json")
            list[0].inkSHA256 = nil
        }
        var m = Manifest(id: "NB-1", title: name, cover: cover, pages: list,
                         outline: pages == nil ? [OutlineEntry(id: "O1", title: "Intro", pageId: p1,
                                                               children: [OutlineEntry(id: "O2", title: "More", pageId: p2)])] : [])
        m.formatVersion = 0
        try lib.foreignWrite(NibJSON.encode(m), url, NibFormat.manifestFileName)
        return (url, m)
    }

    @Test func oldNotebookOpensWithTheCoverAsPageOneAndKeepsItsContent() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (url, old) = try oldNotebook(lib, cover: Self.navy)
        let oldManifestBytes = try lib.read(url, NibFormat.manifestFileName)
        let objectsBefore = try lib.read(url, Page.objectsPath(for: PageID("P2")))
        let audioBefore = try lib.read(url, "audio/recordings.json")

        let pkg = try await NotebookPackage.open(url, root: lib.root)
        let m = await pkg.manifest
        let coverID = Manifest.migratedCoverPageID(notebookID: "NB-1")
        #expect(m.pages.map(\.id) == [coverID, PageID("P1"), PageID("P2")])
        #expect(m.pages[0].paper == .cover(Self.navy))
        #expect(Array(m.pages.dropFirst()) == old.pages)
        #expect(m.outline == old.outline)
        #expect(m.cover == Self.navy)
        // The ink of the content pages reads back unchanged; the cover page is blank and writable.
        #expect(try await pkg.loadPage(PageID("P1")) == .ink(ink("one")))
        #expect(try await pkg.loadPage(PageID("P2")) == .ink(ink("two")))
        #expect(await pkg.pageState(coverID) == .blank)
        #expect(await pkg.hasUnsavedChanges, "the migration is saved")
        try await pkg.close()

        // On disk: the cover page saved in front, the old manifest kept as manifest.prev.json, no
        // content file touched, links and audio marks still name the same pages.
        let disk = try lib.manifestOnDisk(url)
        #expect(disk.pages.map(\.id) == [coverID, PageID("P1"), PageID("P2")])
        #expect(disk.formatVersion == NibFormat.currentVersion)
        #expect(disk.pages[1].bookmarked == false && disk.pages[2].bookmarked == true)
        #expect(disk.outline == old.outline)
        #expect(try lib.read(url, NibFormat.previousManifestFileName) == oldManifestBytes)
        #expect(try lib.read(url, "ink/P1.nibink") == ink("one"))
        #expect(try lib.read(url, "ink/P2.nibink") == ink("two"))
        #expect(try lib.read(url, Page.objectsPath(for: PageID("P2"))) == objectsBefore)
        #expect(try lib.read(url, "audio/recordings.json") == audioBefore)
        #expect(!lib.exists(url, Page.inkPath(for: coverID)))

        // Opened again: still one cover page.
        let again = try await NotebookPackage.open(url, root: lib.root)
        #expect(await again.manifest.pages.map(\.id) == [coverID, PageID("P1"), PageID("P2")])
        #expect(await again.hasUnsavedChanges == false)
        try await again.close()
    }

    @Test func inkOnTheCoverPageIsSavedAndNumberedOne() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (url, _) = try oldNotebook(lib, cover: Self.navy)
        let pkg = try await NotebookPackage.open(url, root: lib.root)
        let coverID = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(coverID)
        try await pkg.stage(page: coverID, data: ink("signature"), contentVersion: 1, editGeneration: 1)
        try await pkg.close()
        let disk = try lib.manifestOnDisk(url)
        #expect(disk.pages[0].id == coverID && disk.pages[0].inked)
        #expect(try lib.read(url, Page.inkPath(for: coverID)) == ink("signature"))
        // The library numbers it as the editor does: the bookmark on P2 is page 3.
        let summary = try #require(NotebookSummary.read(package: url))
        #expect(summary.firstPageID == coverID)
        #expect(summary.bookmarks.map(\.number) == [3])
        // The library tile shows this cover as the page, with its ink.
        #expect(summary.coverHasMarks == true)
    }

    /// A cover page without ink or objects keeps the plain design on the library tile.
    @Test func blankCoverPageHasNoMarksInTheSummary() throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (url, _) = try oldNotebook(lib, cover: Self.navy)
        let summary = try #require(NotebookSummary.read(package: url))
        #expect(summary.firstPaper.kind == .cover)
        #expect(summary.coverHasMarks == nil)
    }

    @Test func librarySummaryOfAnUnopenedOldNotebookCountsTheCover() throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (url, _) = try oldNotebook(lib, cover: Self.navy)
        let before = try lib.read(url, NibFormat.manifestFileName)
        let summary = try #require(NotebookSummary.read(package: url))
        #expect(summary.firstPageID == Manifest.migratedCoverPageID(notebookID: "NB-1"))
        #expect(summary.firstPaper.kind == .cover)
        #expect(summary.bookmarks.map(\.number) == [3])
        #expect(summary.cover == Self.navy)
        #expect(try lib.read(url, NibFormat.manifestFileName) == before, "reading a summary writes nothing")
    }

    @Test func notebookWithoutACoverOpensUnchanged() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (url, old) = try oldNotebook(lib, cover: nil)
        let before = try lib.read(url, NibFormat.manifestFileName)
        let pkg = try await NotebookPackage.open(url, root: lib.root)
        #expect(await pkg.manifest.pages == old.pages)
        #expect(await pkg.hasUnsavedChanges == false)
        try await pkg.close()
        #expect(try lib.read(url, NibFormat.manifestFileName) == before)
        #expect(NotebookSummary.read(package: url)?.bookmarks.map(\.number) == [2])
    }

    @Test func importedPDFNotebookKeepsNoCoverPage() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pages = (0..<3).map { Page(id: PageID("D\($0)"), size: .letter, paper: .pdf(asset: "assets/abc.pdf", pageIndex: $0)) }
        let (url, old) = try oldNotebook(lib, cover: nil, pages: pages)
        let pkg = try await NotebookPackage.open(url, root: lib.root)
        #expect(await pkg.manifest.pages == old.pages)
        #expect(await pkg.hasUnsavedChanges == false)
        try await pkg.close()
    }

    @Test func imageCoverNotebookGainsAnImageCoverPage() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (url, old) = try oldNotebook(lib, cover: .image(asset: "assets/feed.png"))
        let pkg = try await NotebookPackage.open(url, root: lib.root)
        let m = await pkg.manifest
        #expect(m.pages.count == 3)
        #expect(m.pages[0].paper.coverValue == .image(asset: "assets/feed.png"))
        #expect(Array(m.pages.dropFirst()) == old.pages)
        try await pkg.close()
    }

    @Test func newNotebookWithACoverStartsWithTheCoverPage() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "New", root: lib.root, cover: Self.navy)
        let m = await pkg.manifest
        #expect(m.pages.count == 2)
        #expect(m.pages[0].paper == .cover(Self.navy))
        #expect(m.pages[1].paper == m.defaults.paper)
        #expect(m.pages[0].size == m.defaults.pageSize)
        let url = await pkg.url
        try await pkg.close()
        #expect(try lib.manifestOnDisk(url).pages.count == 2)

        let plain = try await NotebookPackage.create(in: lib.root.documents, title: "Plain", root: lib.root)
        #expect(await plain.manifest.pages.count == 1)
        try await plain.close()
    }

    @Test func changingTheCoverUpdatesTheRealPage() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "C", root: lib.root, cover: Self.navy)
        let url = await pkg.url
        let coverID = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(coverID)
        try await pkg.stage(page: coverID, data: ink("name"), contentVersion: 1, editGeneration: 1)
        let pink = Cover.design("bright", variant: "pink", rgba: RGBA(hex: "#F2A7C3FF")!)
        try await pkg.setCover(pink)
        var m = await pkg.manifest
        #expect(m.pages.count == 2 && m.pages[0].id == coverID, "same page, new look")
        #expect(m.pages[0].paper == .cover(pink) && m.cover == pink)
        // No cover: the cover page goes (its ink to removed/), page 1 is the first content page.
        try await pkg.setCover(nil)
        m = await pkg.manifest
        #expect(m.pages.count == 1 && m.cover == nil)
        try await pkg.flush()
        #expect(lib.exists(url, "removed/\(coverID.rawValue).nibink"))
        // A cover again: a new cover page in front.
        try await pkg.setCover(Self.navy)
        m = await pkg.manifest
        #expect(m.pages.count == 2 && m.pages[0].paper == .cover(Self.navy) && m.pages[0].id != coverID)
        try await pkg.close()
        let disk = try lib.manifestOnDisk(url)
        #expect(disk.cover == Self.navy && disk.pages[0].paper.kind == .cover)
    }

    @Test func deletingOrMovingTheCoverPageClearsTheCoverForGood() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (url, _) = try oldNotebook(lib, cover: Self.navy)
        let pkg = try await NotebookPackage.open(url, root: lib.root)
        let coverID = await pkg.manifest.pages[0].id
        try await pkg.movePage(coverID, to: 2)
        #expect(await pkg.manifest.cover == nil)
        try await pkg.movePage(coverID, to: 0)
        #expect(await pkg.manifest.cover == Self.navy, "moved back to the front, it is the cover again")
        try await pkg.removePage(coverID)
        #expect(await pkg.manifest.cover == nil)
        try await pkg.close()
        let disk = try lib.manifestOnDisk(url)
        #expect(disk.cover == nil && disk.pages.map(\.id) == [PageID("P1"), PageID("P2")])
        let again = try await NotebookPackage.open(url, root: lib.root)
        #expect(await again.manifest.pages.map(\.id) == [PageID("P1"), PageID("P2")], "not added back")
        try await again.close()
    }

    @Test func anotherDevicesOldManifestMergesIntoOneCoverPage() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (url, old) = try oldNotebook(lib, cover: Self.navy)
        let pkg = try await NotebookPackage.open(url, root: lib.root, autosave: nil)
        // Before our migration is saved, an older build on another device adds a page and renames.
        var theirs = old
        theirs.title = "Renamed"
        theirs.pages.append(Page(id: PageID("P3"), size: .a4, paper: .blank))
        try lib.foreignWrite(NibJSON.encode(theirs), url, NibFormat.manifestFileName)
        try await pkg.close()
        let disk = try lib.manifestOnDisk(url)
        let coverID = Manifest.migratedCoverPageID(notebookID: "NB-1")
        #expect(disk.pages.map(\.id) == [coverID, PageID("P1"), PageID("P2"), PageID("P3")])
        #expect(disk.title == "Renamed" && disk.cover == Self.navy)
    }

    @Test func movingPagesToANewNotebookDropsItsBlankPageNotACover() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let transfer = PageTransfer(id: PageID("T1"), paper: .template(.grid), size: .a4, rotation: 0,
                                    ink: (ink("moved"), 1), objects: nil, assets: [], sourcePackage: lib.root.documents)
        let url = try await NotebookPackage.createNotebook(with: [transfer], title: "Moved", in: lib.root.documents,
                                                           root: lib.root, cover: Self.navy)
        let disk = try lib.manifestOnDisk(url)
        #expect(disk.pages.count == 2)
        #expect(disk.pages[0].paper.kind == .cover && disk.pages[1].id == PageID("T1"))
    }
}
