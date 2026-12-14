import Foundation
@testable import NibFormat
import Testing

/// Import phase 4a: page labels, PDF covers and link items (FORMAT.md sections 2, 3 and 4).
@Suite struct LabelsCoversAndLinksFormatTests {
    func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T { try NibJSON.decode(type, from: Data(json.utf8)) }
    func roundTrip<T: Codable>(_ value: T) throws -> T { try NibJSON.decode(T.self, from: NibJSON.encode(value)) }
    func json(_ value: some Encodable) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: NibJSON.encode(value)) as! [String: Any]
    }

    // MARK: Page labels

    @Test func labelRoundTripsAndIsOmittedWhenEmpty() throws {
        let page = Page(id: PageID("P1"), label: "  iv \n")
        #expect(page.label == "iv")
        #expect(try roundTrip(page).label == "iv")
        #expect(try json(page)["label"] as? String == "iv")
        #expect(try json(Page(id: PageID("P2"), label: "   "))["label"] == nil)
        #expect(Page.normalizedLabel(String(repeating: "x", count: 500))?.count == Page.maxLabelLength)
    }

    @Test func olderFilesReadWithoutLabelAndUnknownFieldsSurvive() throws {
        let page = try decode(Page.self, #"{"id":"P1","label":"A-3","future":1}"#)
        #expect(page.label == "A-3" && page.extra["future"] == .number(1))
        let plain = try decode(Page.self, #"{"id":"P1"}"#)
        #expect(plain.label == nil)
        // A label of the wrong type is ignored, not fatal.
        #expect(try decode(Page.self, #"{"id":"P1","label":7}"#).label == nil)
    }

    // MARK: PDF covers

    @Test func pdfCoverMirrorsBetweenPaperAndManifest() throws {
        let cover = Cover.pdf(asset: "assets/abc.pdf", pageIndex: 2)
        let paper = Paper.cover(cover)
        #expect(paper.kind == .cover && paper.asset == "assets/abc.pdf" && paper.pageIndex == 2 && paper.isPDFCover)
        #expect(paper.coverValue == cover)
        #expect(cover.makesCoverPage)
        let coverBack = try roundTrip(cover), paperBack = try roundTrip(paper)
        #expect(coverBack == cover && paperBack == paper)
        // An image cover stays an image cover.
        #expect(Paper.cover(.image(asset: "assets/x.png")).coverValue?.kind == .image)
        // A cover paper with a .pdf asset and no pageIndex (another writer) is read as page 0 of the PDF.
        let other = try decode(Paper.self, #"{"kind":"cover","asset":"assets/y.pdf"}"#)
        #expect(other.coverValue == Cover(kind: .pdf, asset: "assets/y.pdf", pageIndex: 0))
    }

    @Test func notebookWithPdfCoverSyncsAndWritesVersionTwo() throws {
        var m = Manifest(title: "N", pages: [Page(id: PageID("P1"))])
        m.formatVersion = 1
        let cover = Cover.pdf(asset: "assets/abc.pdf")
        m.pages.insert(Page(id: PageID("C"), paper: .cover(cover)), at: 0)
        let changed = m.syncCoverWithFirstPage()
        #expect(changed)
        #expect(m.cover == cover && m.formatVersion == 2 && m.minReaderFormatVersion == NibFormat.minReaderVersion)
        let back = try roundTrip(m)
        #expect(back.cover == cover && back.coverPage?.paper.isPDFCover == true)
    }

    @Test func olderReaderKeepsAnUnknownCoverKindWithoutAPage() throws {
        // How a version 1 reader sees a PDF cover: an unknown cover kind that makes no page, so it neither adds
        // a cover page nor rewrites the cover.
        let unknown = try decode(Cover.self, #"{"kind":"vector","asset":"assets/a.pdf","pageIndex":0}"#)
        #expect(!unknown.makesCoverPage)
        #expect(try json(unknown)["pageIndex"] as? Int == 0)
    }

    // MARK: Link items

    static let linkJSON = """
    { "format": "nib.page.objects", "formatVersion": 3, "minReaderFormatVersion": 0, "pageId": "P1",
      "layers": [ { "id": "default", "visible": true, "locked": false, "opacity": 1, "items": [
        { "id": "ink-default", "type": "ink", "z": "a0", "src": "ink/P1.pkdrawing", "role": "main" },
        { "id": "L1", "type": "link", "z": "a1", "frame": { "x": 72, "y": 120, "w": 180, "h": 40 },
          "rotation": 0, "opacity": 1, "locked": false,
          "createdAt": "2026-11-13T10:00:00Z", "modifiedAt": "2026-11-13T10:00:00Z",
          "target": { "kind": "page", "pageId": "P2" }, "future": true },
        { "id": "L2", "type": "link", "z": "a2", "frame": { "x": 0, "y": 0, "w": 10, "h": 10 } }
      ] } ] }
    """

    @Test func linkItemsDecodeKeepUnknownsAndBadOnesStayUnknown() throws {
        let o = try decode(PageObjects.self, Self.linkJSON)
        let items = o.layers[0].items
        guard case .link(let l) = items[1] else { Issue.record("not a link"); return }
        #expect(l.target == TextLink(kind: .page, pageId: PageID("P2")))
        #expect(l.header.frame == Rect(x: 72, y: 120, w: 180, h: 40) && l.extra["future"] == .bool(true))
        // No target: kept as written, not dropped.
        guard case .unknown(let u) = items[2] else { Issue.record("bad link not kept"); return }
        #expect(u.type == "link")
        let back = try roundTrip(o)
        #expect(back == o)
    }

    @Test func webURLOnlyForWebSchemes() {
        #expect(TextLink(kind: .url, url: "https://example.com/a").webURL != nil)
        #expect(TextLink(kind: .url, url: "mailto:a@example.com").webURL != nil)
        #expect(TextLink(kind: .url, url: "javascript:alert(1)").webURL == nil)
        #expect(TextLink(kind: .url, url: "file:///etc/passwd").webURL == nil)
        #expect(TextLink(kind: .page, pageId: PageID("P")).webURL == nil)
    }
}
