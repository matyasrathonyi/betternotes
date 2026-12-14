import Foundation
import NibFormat
import Testing

/// Formatting inside table cells (`cellFormats`, FORMAT.md section 11): an optional field, absent in older files.
@Suite struct TextCellFormatTests {
    private func keys(_ block: TextBlock) throws -> Set<String> {
        let data = try JSONEncoder().encode(block)
        return Set((try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]).keys)
    }

    @Test func aTableWithoutCellFormatsReadsAndWritesAsBefore() throws {
        let json = #"{"id":"T","type":"table","rows":[["a","b"],["c","d"]]}"#
        let block = try JSONDecoder().decode(TextBlock.self, from: Data(json.utf8))
        #expect(block.cellFormats == nil)
        #expect(block.cellFormat(row: 1, column: 1).isEmpty)
        #expect(try keys(block) == ["id", "type", "rows"])
    }

    @Test func cellFormatsRoundTrip() throws {
        var block = TextBlock(id: "T", type: .table, rows: [["Head", "Other"], ["bold", "centre"]])
        block.setCellFormat(TextCellFormat(runs: [TextRun(start: 0, length: 4, bold: true, size: 20, font: "Georgia")]), row: 1, column: 0)
        block.setCellFormat(TextCellFormat(align: .center), row: 1, column: 1)
        let back = try JSONDecoder().decode(TextBlock.self, from: JSONEncoder().encode(block))
        #expect(back == block)
        #expect(back.cellFormat(row: 1, column: 0).runs.first?.bold == true)
        #expect(back.cellFormat(row: 1, column: 1).align == .center)
        #expect(back.cellFormat(row: 0, column: 0).isEmpty)
        #expect(try keys(block).contains("cellFormats"))
    }

    @Test func clearingTheLastFormatDropsTheField() throws {
        var block = TextBlock(id: "T", type: .table, rows: [["a"]])
        block.setCellFormat(TextCellFormat(align: .right), row: 0, column: 0)
        #expect(block.cellFormats != nil)
        block.setCellFormat(TextCellFormat(), row: 0, column: 0)
        #expect(block.cellFormats == nil)
        #expect(try keys(block) == ["id", "type", "rows"])
    }

    @Test func nullCellsAndUnknownFieldsAreKept() throws {
        let json = ##"{"id":"T","type":"table","rows":[["a","b"]],"cellFormats":[[null,{"align":"right","shade":"#eee"}]]}"##
        let block = try JSONDecoder().decode(TextBlock.self, from: Data(json.utf8))
        #expect(block.cellFormat(row: 0, column: 0).isEmpty)
        #expect(block.cellFormat(row: 0, column: 1).align == .right)
        #expect(block.cellFormat(row: 0, column: 1).extra["shade"] == .string("#eee"))
        let again = try JSONDecoder().decode(TextBlock.self, from: JSONEncoder().encode(block))
        #expect(again.cellFormat(row: 0, column: 1).extra["shade"] == .string("#eee"))
    }

    @Test func aMalformedCellOrRowKeepsTheOthers() throws {
        let json = #"{"id":"T","type":"table","rows":[["a","b"],["c","d"]],"cellFormats":[[7,{"align":"center"}],"row"]}"#
        let block = try JSONDecoder().decode(TextBlock.self, from: Data(json.utf8))
        #expect(block.cellFormat(row: 0, column: 0).isEmpty)
        #expect(block.cellFormat(row: 0, column: 1).align == .center)
        #expect(block.cellFormat(row: 1, column: 0).isEmpty)
    }

    @Test func aMalformedFieldReadsAsAbsent() throws {
        let json = #"{"id":"T","type":"table","rows":[["a"]],"cellFormats":"bold"}"#
        let block = try JSONDecoder().decode(TextBlock.self, from: Data(json.utf8))
        #expect(block.cellFormats == nil)
        #expect(block.rows == [["a"]])
    }
}
