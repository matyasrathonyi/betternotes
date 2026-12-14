import Foundation
import NibFormat
import Testing

/// Page setup in `text/document.json` (`page`, FORMAT.md section 11): optional, absent in older files.
@Suite struct TextPageFormatTests {
    private func decode(_ json: String) throws -> TextDocument {
        try JSONDecoder().decode(TextDocument.self, from: Data(json.utf8))
    }

    private func keys(_ doc: TextDocument) throws -> Set<String> {
        let data = try JSONEncoder().encode(doc)
        return Set((try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]).keys)
    }

    @Test func aDocumentWithoutPageReadsAsA4PortraitInchAndWritesNoPageKey() throws {
        let doc = try decode(#"{"format":"nib.text","formatVersion":0,"minReaderFormatVersion":0,"blocks":[]}"#)
        #expect(doc.page.isEmpty)
        #expect(doc.page.paperSize == .a4)
        #expect(doc.page.resolvedMargins == TextPageMargins(all: 72))
        #expect(try keys(doc) == ["format", "formatVersion", "minReaderFormatVersion", "blocks"])
    }

    @Test func everyFieldRoundTrips() throws {
        var doc = TextDocument(blocks: [TextBlock(type: .paragraph, text: "x")])
        doc.page = TextPageFormat(paper: .letter, orientation: .landscape, margins: TextPageMargins(top: 36, left: 54, bottom: 90, right: 18))
        let back = try JSONDecoder().decode(TextDocument.self, from: JSONEncoder().encode(doc))
        #expect(back == doc)
        #expect(back.page.paperSize == Size(w: 792, h: 612))
        #expect(try keys(doc).contains("page"))
    }

    @Test func unknownPaperAndFieldsAreKept() throws {
        let doc = try decode(#"{"format":"nib.text","blocks":[],"page":{"paper":"b5","later":{"x":1},"orientation":"portrait"}}"#)
        #expect(doc.page.paper == .other("b5"))
        #expect(doc.page.paperSize == .a4)
        let again = try JSONDecoder().decode(TextDocument.self, from: JSONEncoder().encode(doc))
        #expect(again.page.paper == .other("b5"))
        #expect(again.page.extra["later"] != nil)
        #expect(again.page.orientation == .portrait)
    }

    @Test func unknownMarginFieldsAreKept() throws {
        let doc = try decode(#"{"format":"nib.text","blocks":[],"page":{"margins":{"top":36,"gutter":18}}}"#)
        let again = try JSONDecoder().decode(TextDocument.self, from: JSONEncoder().encode(doc))
        #expect(again.page.margins?.top == 36 && again.page.margins?.left == 72)
        #expect(again.page.margins?.extra["gutter"] != nil)
    }

    @Test func wrongTypesAndOutOfRangeReadAsDefaults() throws {
        let doc = try decode(#"{"format":"nib.text","blocks":[],"page":{"paper":7,"orientation":true,"margins":{"top":-5,"left":"x","bottom":500,"right":36}}}"#)
        #expect(doc.page.paper == nil)
        #expect(doc.page.orientation == nil)
        #expect(doc.page.margins == TextPageMargins(top: 72, left: 72, bottom: 72, right: 36))
        let notAnObject = try decode(#"{"format":"nib.text","blocks":[],"page":"a4"}"#)
        #expect(notAnObject.page.isEmpty)
    }

    @Test func marginsShrinkToKeepABody() {
        let f = TextPageFormat(paper: .a5, orientation: .landscape, margins: TextPageMargins(all: 288))
        let m = f.resolvedMargins
        let size = f.paperSize
        #expect(abs(size.w - m.left - m.right - TextPageFormat.minimumBody) < 0.001)
        #expect(abs(size.h - m.top - m.bottom - TextPageFormat.minimumBody) < 0.001)
        #expect(abs(m.left - m.right) < 0.001)
    }

    @Test func paperSizes() {
        #expect(TextPaper.a5.size == Size(w: 419.53, h: 595.28))
        #expect(TextPaper.legal.size == Size(w: 612, h: 1008))
        #expect(TextPageFormat(paper: .a5, orientation: .landscape).paperSize == Size(w: 595.28, h: 419.53))
    }
}

/// Headers and footers (`page.header`, `footer`, `differentFirstPage`, `firstHeader`, `firstFooter`).
@Suite struct TextPageBandTests {
    @Test func fieldsFillAndRunsFollow() {
        // "Page {page} of {pages}" with "{page}" bold and "of" italic.
        let band = TextPageBand(text: "Page {page} of {pages}", runs: [TextRun(start: 5, length: 6, bold: true),
                                                                     TextRun(start: 12, length: 2, italic: true)])
        let f = band.filled(page: 12, pages: 340)
        #expect(f.text == "Page 12 of 340")
        #expect(f.runs.count == 2)
        #expect(f.runs[0].start == 5 && f.runs[0].length == 2 && f.runs[0].bold == true)
        #expect(f.runs[1].start == 8 && f.runs[1].length == 2 && f.runs[1].italic == true)
    }

    @Test func aRunOverPartOfAFieldCoversItsNumber() {
        let band = TextPageBand(text: "{page}x", runs: [TextRun(start: 2, length: 5, underline: true)])
        let f = band.filled(page: 7, pages: 9)
        #expect(f.text == "7x")
        #expect(f.runs.first.map { ($0.start, $0.length) } ?? (-1, -1) == (0, 2))
    }

    @Test func firstPageTakesItsOwnBandsOnlyWhenAsked() {
        var f = TextPageFormat(header: TextPageBand(text: "All"), footer: TextPageBand(text: "{page}"),
                               firstHeader: TextPageBand(text: "Cover"))
        #expect(f.band(.header, page: 0)?.text == "All")
        f.differentFirstPage = true
        #expect(f.band(.header, page: 0)?.text == "Cover")
        #expect(f.band(.footer, page: 0) == nil)
        #expect(f.band(.footer, page: 1)?.text == "{page}")
        f.setBand(.footer, page: 0, TextPageBand(text: "  "))
        #expect(f.firstFooter == nil)
        f.setBand(.header, page: 3, TextPageBand(text: "New"))
        #expect(f.header?.text == "New" && f.firstHeader?.text == "Cover")
    }

    @Test func bandsRoundTrip() throws {
        var doc = TextDocument(blocks: [])
        doc.page = TextPageFormat(header: TextPageBand(text: "H", runs: [TextRun(start: 0, length: 1, bold: true)], align: .center),
                                  footer: TextPageBand(text: "Page {page} of {pages}", align: .right), differentFirstPage: true,
                                  firstHeader: TextPageBand(text: "First"))
        let back = try JSONDecoder().decode(TextDocument.self, from: JSONEncoder().encode(doc))
        #expect(back == doc)
        let wrong = try JSONDecoder().decode(TextDocument.self, from: Data(#"{"format":"nib.text","blocks":[],"page":{"header":3,"footer":{"text":"x","align":5},"differentFirstPage":"yes"}}"#.utf8))
        #expect(wrong.page.header == nil)
        #expect(wrong.page.footer?.text == "x" && wrong.page.footer?.align == nil)
        #expect(wrong.page.differentFirstPage == nil)
    }

    // MARK: Pages or pageless (`page.pageless`)

    private func read(_ json: String) throws -> TextDocument {
        try JSONDecoder().decode(TextDocument.self, from: Data(json.utf8))
    }

    private func pageKeys(_ doc: TextDocument) throws -> Set<String> {
        let o = try JSONSerialization.jsonObject(with: JSONEncoder().encode(doc)) as? [String: Any]
        return Set((o?["page"] as? [String: Any])?.keys.map { $0 } ?? [])
    }

    @Test func aDocumentWithoutPagelessIsInPageView() throws {
        let doc = try read(#"{"format":"nib.text","blocks":[],"page":{"paper":"letter"}}"#)
        #expect(doc.page.pageless == nil)
    }

    @Test func pagelessRoundTripsAndIsTheOnlyPageKeyWhenAlone() throws {
        var doc = TextDocument(blocks: [TextBlock(type: .paragraph, text: "x")])
        doc.page.pageless = true
        #expect(!doc.page.isEmpty)
        let data = try JSONEncoder().encode(doc)
        #expect(try pageKeys(doc) == ["pageless"])
        #expect(String(decoding: data, as: UTF8.self).contains(#""pageless":true"#))
        let back = try JSONDecoder().decode(TextDocument.self, from: data)
        #expect(back == doc)
    }

    @Test func pagelessFalseOrOfTheWrongTypeReadsAsPageViewAndIsNotWritten() throws {
        for value in ["false", "\"yes\"", "1", "null", "{}"] {
            let doc = try read(#"{"format":"nib.text","blocks":[],"page":{"pageless":"# + value + #","paper":"a5"}}"#)
            #expect(doc.page.pageless == nil, "\(value)")
            #expect(doc.page.paper == TextPaper.a5)
            #expect(try pageKeys(doc) == ["paper"], "\(value)")
        }
    }

    @Test func pagelessKeepsTheRestOfThePageSetup() throws {
        var f = TextPageFormat(paper: .a5, orientation: .landscape, margins: TextPageMargins(all: 36),
                               footer: TextPageBand(text: TextPageBand.pageField, align: .center))
        let pages = f
        f.pageless = true
        // Pagination (PDF export) reads the paper, margins and bands, never `pageless`.
        #expect(f.paperSize == pages.paperSize)
        #expect(f.resolvedMargins == pages.resolvedMargins)
        #expect(f.bands == pages.bands)
    }
}
