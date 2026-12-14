import Foundation
import NibFormat
import Testing

/// A new Document's default font (`defaultFont` in `text/document.json`), set once from Settings when the document is
/// made. A document that exists never gets it: absent in every file written before the key existed, and stays absent.
@Suite struct TextDefaultFontTests {
    private let families = ["Georgia", "Menlo"]

    private func decode(_ json: String) throws -> TextDocument {
        try JSONDecoder().decode(TextDocument.self, from: Data(json.utf8))
    }

    @Test func aNewDocumentTakesTheChosenFont() throws {
        let doc = TextDocument.empty(defaultFont: "Georgia")
        #expect(doc.defaultFont == "Georgia")
        #expect(doc.defaultFamily(in: families) == "Georgia")
        let back = try decode(String(decoding: try NibJSON.encode(doc), as: UTF8.self))
        #expect(back == doc)
        #expect(back.defaultFamily(in: families) == "Georgia")
        // Still a new document: an empty title and one empty paragraph.
        #expect(back.blocks.map(\.type) == [.title, .paragraph])
    }

    @Test func theSystemFontWritesNoKey() throws {
        let doc = TextDocument.empty()
        #expect(doc.defaultFont == nil)
        #expect(String(decoding: try NibJSON.encode(doc), as: UTF8.self).contains("defaultFont") == false)
    }

    /// An existing document reads with no default font and writes back byte for byte: nothing it holds changes.
    @Test func anExistingDocumentIsUntouched() throws {
        let original = TextDocument(blocks: [TextBlock(type: .title, text: "T"),
                                             TextBlock(type: .paragraph, text: "body", runs: [TextRun(start: 0, length: 4, bold: true)])])
        let bytes = try NibJSON.encode(original)
        let read = try JSONDecoder().decode(TextDocument.self, from: bytes)
        #expect(read.defaultFont == nil)
        #expect(read.defaultFamily(in: families) == nil)
        #expect(read.extra.isEmpty)
        #expect(try NibJSON.encode(read) == bytes)
    }

    @Test func aFamilyThisBuildDoesNotOfferIsKeptButNotUsed() throws {
        let doc = try decode(#"{"format":"nib.text","blocks":[],"defaultFont":"Futura"}"#)
        #expect(doc.defaultFont == "Futura")
        #expect(doc.defaultFamily(in: families) == nil)
        let back = try JSONDecoder().decode(TextDocument.self, from: NibJSON.encode(doc))
        #expect(back.defaultFont == "Futura")
    }

    @Test func aValueThatIsNotAStringReadsAsAbsent() throws {
        let doc = try decode(#"{"format":"nib.text","blocks":[],"defaultFont":3}"#)
        #expect(doc.defaultFont == nil)
    }

    @Test func bothSidesChangingItDifferentlyKeepsOneAndSaysSo() {
        let base = TextDocument(blocks: [TextBlock(type: .paragraph, text: "a")])
        var ours = base
        ours.defaultFont = "Georgia"
        var theirs = base
        theirs.defaultFont = "Menlo"
        let r = TextMerge.merge(base: base, ours: ours, theirs: theirs)
        #expect(r.document.defaultFont != nil)
        #expect(r.fieldConflicts.contains("defaultFont"))
        #expect(TextMerge.fieldConflictNote(r.fieldConflicts) == "The default font differed between the devices; one version was kept.")
    }
}
