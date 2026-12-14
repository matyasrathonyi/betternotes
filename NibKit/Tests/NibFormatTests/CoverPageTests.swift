import Foundation
@testable import NibFormat
import Testing

/// The cover is a real page 1 (CoverPage.swift, FORMAT.md section 3 "Cover page").
@Suite struct CoverPageFormatTests {
    /// A version 0 manifest as Nib wrote it before the cover was a page: a designed cover, two pages, the second
    /// bookmarked, an outline leading to both, and fields from a newer writer.
    static let v0 = """
    {
      "format": "nib.notebook", "formatVersion": 0, "minReaderFormatVersion": 0,
      "id": "6F1C2D9E-0000-4000-8000-000000000000", "title": "Biology",
      "createdAt": "2026-11-06T21:00:00Z", "modifiedAt": "2026-11-06T21:30:00Z",
      "cover": { "kind": "color", "rgba": "#1F2A44FF", "design": "journey", "variant": "navy" },
      "defaults": { "pageSize": { "w": 612, "h": 792 }, "paper": { "kind": "template", "template": "lined", "spacing": 24 } },
      "pages": [
        { "id": "P1", "size": { "w": 595.28, "h": 841.89 }, "paper": { "kind": "template", "template": "grid", "spacing": 20 },
          "ink": "ink/P1.pkdrawing", "inked": true, "inkContentVersion": 1, "objects": "objects/P1.json" },
        { "id": "P2", "size": { "w": 595.28, "h": 841.89 }, "paper": { "kind": "blank", "rgba": "#FFFFFFFF" },
          "ink": "ink/P2.pkdrawing", "inked": true, "bookmarked": true }
      ],
      "outline": [ { "id": "O1", "title": "Cells", "pageId": "P1",
                     "children": [ { "id": "O2", "title": "Membrane", "pageId": "P2" } ] } ],
      "future": { "kept": true }
    }
    """

    func decode(_ json: String) throws -> Manifest { try NibJSON.decode(Manifest.self, from: Data(json.utf8)) }

    @Test func oldNotebookGainsTheCoverAsPageOneAndKeepsEveryContentPage() throws {
        let old = try decode(Self.v0)
        var m = old
        let added = m.addCoverPageIfNeeded()
        let id = try #require(added)
        #expect(id == PageID("6F1C2D9E-0000-4000-8000-000000000000-cover"))
        #expect(m.pages.map(\.id) == [id, PageID("P1"), PageID("P2")])
        // Content pages are exactly as they were: ink, objects, bookmark, size, paper.
        #expect(Array(m.pages.dropFirst()) == old.pages)
        let cover = m.pages[0]
        #expect(cover.paper.kind == .cover)
        #expect(cover.paper.design == "journey" && cover.paper.variant == "navy")
        #expect(cover.paper.rgba == RGBA(hex: "#1F2A44FF"))
        #expect(cover.paper.coverValue == old.cover)
        #expect(cover.size == Size(w: 595.28, h: 841.89))
        #expect(!cover.inked && cover.objects == nil && !cover.bookmarked)
        // Outline, cover, unknown fields untouched; the outline still leads to the same pages.
        #expect(m.outline == old.outline)
        #expect(m.validOutline.flatMap { [$0.pageId] + $0.children.map(\.pageId) } == [PageID("P1"), PageID("P2")])
        #expect(m.cover == old.cover)
        #expect(m.extra == old.extra)
        #expect(m.formatVersion == NibFormat.currentVersion)
        // Page numbers: P1 was 1 and is 2 now; P2 was 2 and is 3.
        #expect(m.index(of: PageID("P1")) == 1 && m.index(of: PageID("P2")) == 2)
    }

    @Test func migrationIsIdempotentAndSurvivesAWriteAndRead() throws {
        var m = try decode(Self.v0)
        m.addCoverPageIfNeeded()
        let r1 = m.addCoverPageIfNeeded()
        #expect(r1 == nil)
        let again = try NibJSON.decode(Manifest.self, from: NibJSON.encode(m))
        #expect(again == m)
        #expect(again.needsCoverPage == false)
        #expect(again.withCoverPage == again)
    }

    @Test func twoDevicesMigratingTheSameFileMakeTheSamePage() throws {
        let a = try decode(Self.v0).withCoverPage
        let b = try decode(Self.v0).withCoverPage
        #expect(a.pages[0] == b.pages[0])
    }

    @Test func notebooksWithoutACoverKeepNoCoverPage() throws {
        var m = try decode(Self.v0)
        m.cover = nil
        let before = m
        let r2 = m.addCoverPageIfNeeded()
        #expect(r2 == nil)
        #expect(m == before)
        let r3 = m.syncCoverWithFirstPage()
        #expect(r3 == false)
    }

    @Test func importedPDFKeepsNoCoverPage() throws {
        var m = Manifest(title: "Paper", pages: (0..<3).map { Page(paper: .pdf(asset: "assets/abc.pdf", pageIndex: $0)) })
        let before = m
        let r4 = m.addCoverPageIfNeeded()
        #expect(r4 == nil)
        #expect(m == before)
    }

    @Test func imageCoverBecomesAnImageCoverPage() throws {
        var m = try decode(Self.v0)
        m.cover = .image(asset: "assets/feed.png")
        let added = m.addCoverPageIfNeeded()
        let id = try #require(added)
        #expect(m.pages[0].id == id)
        #expect(m.pages[0].paper.kind == .cover && m.pages[0].paper.asset == "assets/feed.png")
        #expect(m.pages[0].paper.coverValue == .image(asset: "assets/feed.png"))
        let r5 = m.syncCoverWithFirstPage()
        #expect(r5 == false)
    }

    @Test func imageCoverWithoutAssetAndUnknownCoverKindsAreKeptWithoutAPage() throws {
        for cover in [Cover(kind: .image), Cover(kind: .other("hologram"), rgba: .white)] {
            var m = try decode(Self.v0)
            m.cover = cover
            let r6 = m.addCoverPageIfNeeded()
            #expect(r6 == nil)
            let r7 = m.syncCoverWithFirstPage()
            #expect(r7 == false)
            #expect(m.cover == cover)
        }
    }

    @Test func otherDocumentKindsGetNoCoverPage() throws {
        for kind in [DocumentKind.whiteboard, .textDocument, .studySet] {
            var m = try decode(Self.v0)
            m.kind = kind
            let r8 = m.addCoverPageIfNeeded()
            #expect(r8 == nil)
        }
    }

    @Test func coverFollowsPageOne() throws {
        var m = try decode(Self.v0).withCoverPage
        let cover = m.cover
        // A new design on the cover page is the notebook's cover.
        let pink = Cover.design("bright", variant: "pink", rgba: RGBA(hex: "#F2A7C3FF")!)
        m.pages[0].paper = .cover(pink)
        let r9 = m.syncCoverWithFirstPage()
        #expect(r9)
        #expect(m.cover == pink)
        // Moved away from the front: no cover, and opening it again does not add a second cover page.
        var moved = m
        moved.pages.append(moved.pages.removeFirst())
        let r10 = moved.syncCoverWithFirstPage()
        #expect(r10)
        #expect(moved.cover == nil)
        moved.cover = cover
        let r11 = moved.addCoverPageIfNeeded()
        #expect(r11 == nil)
        // Deleted: no cover.
        var deleted = m
        deleted.pages.removeFirst()
        deleted.syncCoverWithFirstPage()
        #expect(deleted.cover == nil)
        #expect(deleted.withCoverPage == deleted)
        // A paper template on the cover page: it is a plain page 1 now.
        var plain = m
        plain.pages[0].paper = .template(.lined)
        plain.syncCoverWithFirstPage()
        #expect(plain.cover == nil)
    }

    @Test func coverPaperRoundTripsAndKeepsUnknownFields() throws {
        let json = ##"{"kind":"cover","rgba":"#1F2A44FF","design":"journey","variant":"navy","foil":"gold"}"##
        let paper = try NibJSON.decode(Paper.self, from: Data(json.utf8))
        #expect(paper.kind == .cover && paper.design == "journey" && paper.variant == "navy")
        #expect(paper.extra["foil"] == .string("gold"))
        let again = try NibJSON.decode(Paper.self, from: NibJSON.encode(paper))
        #expect(again == paper)
        #expect(paper.coverValue?.extra["foil"] == .string("gold"))
        #expect(Paper.cover(try #require(paper.coverValue)) == paper)
    }

    @Test func migratedIDIsAFileNameEvenForOddNotebookIDs() {
        #expect(Manifest.migratedCoverPageID(notebookID: "a/b:c").rawValue == "abc-cover")
        #expect(Manifest.migratedCoverPageID(notebookID: "///").rawValue == "cover")
    }

    @Test func coverPageTakesTheFirstPagesUnturnedSize() throws {
        var m = try decode(Self.v0)
        m.pages[0].size = Size(w: 841.89, h: 595.28)
        m.pages[0].rotation = 1
        m.addCoverPageIfNeeded()
        #expect(m.pages[0].size == Size(w: 595.28, h: 841.89))
        #expect(m.pages[0].rotation == 0)
    }
}
