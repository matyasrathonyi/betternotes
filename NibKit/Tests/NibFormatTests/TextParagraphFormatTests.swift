import Foundation
import NibFormat
import Testing

/// Paragraph formatting in `text/document.json` (FORMAT.md section 11): optional fields, absent in older files.
@Suite struct TextParagraphFormatTests {
    private func decode(_ json: String) throws -> TextBlock {
        try JSONDecoder().decode(TextBlock.self, from: Data(json.utf8))
    }

    private func keys(_ block: TextBlock) throws -> Set<String> {
        let data = try JSONEncoder().encode(block)
        return Set((try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]).keys)
    }

    @Test func aBlockWithoutTheFieldsReadsWithDefaultsAndWritesNoNewKeys() throws {
        let block = try decode(#"{"id":"A","type":"paragraph","text":"Hello","runs":[{"start":0,"length":5,"bold":true}]}"#)
        #expect(block.paragraphFormat.isEmpty)
        #expect(try keys(block) == ["id", "type", "text", "runs"])
    }

    @Test func everyFieldRoundTrips() throws {
        var block = TextBlock(id: "B", type: .paragraph, text: "x")
        block.paragraphFormat = TextParagraphFormat(align: .justified, lineSpacing: 1.5, spaceBefore: 12, spaceAfter: 0,
                                                    firstLineIndent: 36, hangingIndent: 18)
        let data = try JSONEncoder().encode(block)
        let back = try JSONDecoder().decode(TextBlock.self, from: data)
        #expect(back == block)
        #expect(try keys(block).isSuperset(of: ["align", "lineSpacing", "spaceBefore", "spaceAfter", "firstLineIndent", "hangingIndent"]))
        #expect(back.extra.isEmpty)
    }

    @Test func runFontAndSizeRoundTrip() throws {
        let block = TextBlock(id: "C", type: .paragraph, text: "Georgia text",
                              runs: [TextRun(start: 0, length: 7, size: 24, font: "Georgia")])
        let back = try JSONDecoder().decode(TextBlock.self, from: JSONEncoder().encode(block))
        #expect(back.runs.first?.font == "Georgia")
        #expect(back.runs.first?.size == 24)
    }

    @Test func valuesOfTheWrongTypeOrOutOfRangeReadAsAbsent() throws {
        let block = try decode(#"""
        {"id":"D","type":"paragraph","text":"x","lineSpacing":"double","spaceBefore":-4,"spaceAfter":1e9,
         "firstLineIndent":12,"hangingIndent":"no","align":7}
        """#)
        #expect(block.paragraphFormat == TextParagraphFormat(firstLineIndent: 12))
    }

    @Test func anUnknownAlignmentIsKept() throws {
        let block = try decode(#"{"id":"E","type":"paragraph","text":"x","align":"distributed"}"#)
        #expect(block.paragraphFormat.align == .other("distributed"))
        let json = String(decoding: try JSONEncoder().encode(block), as: UTF8.self)
        #expect(json.contains(#""align":"distributed""#))
    }
}
