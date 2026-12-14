import Foundation
import NibFormat
import Testing

/// Suggested edits (FORMAT.md section 11, `suggestions`, run fields `suggestInsert` and `suggestDelete`).
@Suite struct TextSuggestionsTests {
    private func run(_ start: Int, _ length: Int, insert: String? = nil, delete: String? = nil, bold: Bool? = nil) -> TextRun {
        var r = TextRun(start: start, length: length, bold: bold)
        r.suggestInsert = insert
        r.suggestDelete = delete
        return r
    }

    /// "The red cat sat." with "red " suggested deleted (D) and "black " suggested inserted after it (I).
    private func sample() -> TextDocument {
        TextDocument(blocks: [TextBlock(id: "P", type: .paragraph, text: "The red black cat sat.",
                                        runs: [run(4, 4, delete: "D"), run(8, 6, insert: "I"), run(14, 3, bold: true)])],
                     suggestions: ["D": TextSuggestion(), "I": TextSuggestion()])
    }

    @Test func roundTripAndNoFieldWhenEmpty() throws {
        let doc = sample()
        #expect(try NibJSON.decode(TextDocument.self, from: NibJSON.encode(doc)) == doc)
        let plain = TextDocument(blocks: [TextBlock(type: .paragraph, text: "x")])
        let json = try JSONSerialization.jsonObject(with: NibJSON.encode(plain)) as? [String: Any] ?? [:]
        #expect(json["suggestions"] == nil)
    }

    @Test func spansInOrder() {
        let spans = sample().suggestionSpans
        #expect(spans.map(\.id) == ["D", "I"])
        #expect(spans.map(\.kind) == [.delete, .insert])
        #expect(spans.map(\.range) == [4 ..< 8, 8 ..< 14])
    }

    @Test func acceptAllAppliesBoth() {
        let doc = sample().resolvingSuggestions(accept: true)
        #expect(doc.blocks[0].text == "The black cat sat.")
        #expect(doc.blocks[0].runs == [TextRun(start: 10, length: 3, bold: true)])
        #expect(doc.suggestions.isEmpty)
        #expect(!doc.hasSuggestions)
    }

    @Test func rejectAllGivesTheOriginal() {
        let doc = sample().resolvingSuggestions(accept: false)
        #expect(doc.blocks[0].text == "The red cat sat.")
        #expect(doc.blocks[0].runs == [TextRun(start: 8, length: 3, bold: true)])
        #expect(doc.suggestions.isEmpty)
        #expect(sample().withoutSuggestions == doc)
    }

    @Test func resolvingOneLeavesTheOther() {
        let doc = sample().resolvingSuggestions(["I"], accept: true)
        #expect(doc.blocks[0].text == "The red black cat sat.")
        #expect(doc.suggestionSpans.map(\.id) == ["D"])
        #expect(doc.suggestions.keys.sorted() == ["D"])
        let rejected = sample().resolvingSuggestions(["D"], accept: false)
        #expect(rejected.blocks[0].text == "The red black cat sat.")
        #expect(rejected.suggestionSpans.map(\.id) == ["I"])
    }

    @Test func formattingOnSuggestedTextStaysAfterAccept() {
        var r = run(0, 3, insert: "I")
        r.italic = true
        let doc = TextDocument(blocks: [TextBlock(type: .paragraph, text: "newold", runs: [r])], suggestions: ["I": TextSuggestion()])
        #expect(doc.resolvingSuggestions(accept: true).blocks[0].runs == [TextRun(start: 0, length: 3, italic: true)])
        #expect(doc.resolvingSuggestions(accept: false).blocks[0].text == "old")
    }

    @Test func removingRangesMovesRuns() {
        let (text, runs) = TextRunEdit.removing([2 ..< 4, 0 ..< 1, 3 ..< 5], from: "abcdefg",
                                                runs: [TextRun(start: 1, length: 5, bold: true)])
        #expect(text == "bfg")
        #expect(runs == [TextRun(start: 0, length: 2, bold: true)])
    }

    @Test func markingSuggestionsDrawsThemAsFormatting() {
        let doc = TextDocument(blocks: [TextBlock(type: .paragraph, text: "new old", runs: [run(0, 3, insert: "a"), run(4, 3, delete: "b")])],
                               suggestions: ["a": TextSuggestion(), "b": TextSuggestion()])
        let marked = doc.markingSuggestions
        #expect(marked.blocks[0].text == "new old")
        #expect(marked.blocks[0].runs[0].underline == true && marked.blocks[0].runs[0].rgba?.hex == "#1E8E3EFF")
        #expect(marked.blocks[0].runs[1].strike == true && marked.blocks[0].runs[1].rgba?.hex == "#D93025FF")
    }
}
