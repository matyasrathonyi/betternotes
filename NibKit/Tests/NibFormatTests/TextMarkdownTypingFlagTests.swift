import Foundation
import NibFormat
import Testing

/// The per-document Markdown typing mode (`markdownTyping` in `text/document.json`): Hybrid when true, Document when
/// false, the Settings switch when absent. Absent in every file written before the key existed, and stays absent.
@Suite struct TextMarkdownTypingFlagTests {
    private func decode(_ json: String) throws -> TextDocument {
        try JSONDecoder().decode(TextDocument.self, from: Data(json.utf8))
    }

    private func object(_ doc: TextDocument) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(doc)) as? [String: Any] ?? [:]
    }

    @Test func anOlderFileReadsAsAbsentAndWritesNoKey() throws {
        let doc = try decode(#"{"format":"nib.text","formatVersion":0,"minReaderFormatVersion":0,"blocks":[]}"#)
        #expect(doc.markdownTyping == nil)
        #expect(try object(doc)["markdownTyping"] == nil)
        #expect(doc.extra.isEmpty)
    }

    @Test func bothValuesRoundTrip() throws {
        for value in [true, false] {
            var doc = TextDocument(blocks: [TextBlock(type: .paragraph, text: "x")])
            doc.markdownTyping = value
            let back = try JSONDecoder().decode(TextDocument.self, from: JSONEncoder().encode(doc))
            #expect(back == doc)
            #expect(back.markdownTyping == value)
            #expect(try object(doc)["markdownTyping"] as? Bool == value)
        }
    }

    @Test func aValueThatIsNotABooleanReadsAsAbsent() throws {
        let doc = try decode(#"{"format":"nib.text","blocks":[],"markdownTyping":"yes"}"#)
        #expect(doc.markdownTyping == nil)
    }

    /// The canonical encoding (what the store writes and hashes) of a document without the key is unchanged.
    @Test func aDocumentWithoutTheKeyEncodesAsBefore() throws {
        let json = #"{"blocks":[],"format":"nib.text","formatVersion":0,"minReaderFormatVersion":0}"#
        let doc = try decode(json)
        #expect(String(decoding: try NibJSON.encode(doc), as: UTF8.self).contains("markdownTyping") == false)
    }

    @Test func oneSideSwitchingMergesIn() {
        let base = TextDocument(blocks: [TextBlock(type: .paragraph, text: "a")])
        var ours = base
        ours.blocks[0].text = "ab"
        var theirs = base
        theirs.markdownTyping = false
        let r = TextMerge.merge(base: base, ours: ours, theirs: theirs)
        #expect(r.document.markdownTyping == false)
        #expect(r.document.blocks.first?.text == "ab")
        #expect(r.fieldConflicts.isEmpty)
    }

    @Test func bothSidesSwitchingDifferentlyKeepsOneAndSaysSo() {
        let base = TextDocument(blocks: [TextBlock(type: .paragraph, text: "a")])
        var ours = base
        ours.markdownTyping = true
        var theirs = base
        theirs.markdownTyping = false
        let r = TextMerge.merge(base: base, ours: ours, theirs: theirs)
        #expect(r.document.markdownTyping != nil)
        #expect(r.fieldConflicts.contains("markdownTyping"))
        #expect(TextMerge.fieldConflictNote(r.fieldConflicts) == "The Markdown typing mode differed between the devices; one version was kept.")
    }
}
