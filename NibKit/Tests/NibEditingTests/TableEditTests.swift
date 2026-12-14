import NibFormat
import Testing
@testable import NibEditing

/// Release QA C1: the table cell menu's edits ran in the app on the decoded rows as they were, and Add Row, Add
/// Column and Delete Column indexed `rows[0]` and every row at the tapped column: a table with a short row or with no
/// rows trapped. The edits now live here (`TableEdit`) and square the rows first.
@Suite struct TableEditTests {
    private let valid = [["Term", "Meaning"], ["a", "b"], ["c", "d"]]

    /// A valid table is edited exactly as the old menu edited it.
    @Test func aValidTableIsEditedAsBefore() {
        #expect(TableEdit.rectangular(valid) == valid)
        #expect(TableEdit.addRow(after: 0).apply(to: valid) == [["Term", "Meaning"], ["", ""], ["a", "b"], ["c", "d"]])
        #expect(TableEdit.addColumn(after: 0).apply(to: valid) == [["Term", "", "Meaning"], ["a", "", "b"], ["c", "", "d"]])
        #expect(TableEdit.deleteRow(1).apply(to: valid) == [["Term", "Meaning"], ["c", "d"]])
        #expect(TableEdit.deleteColumn(1).apply(to: valid) == [["Term"], ["a"], ["c"]])
        #expect(TableEdit.deleteRow(0).apply(to: [["x", "y"]]) == nil)
        #expect(TableEdit.deleteColumn(0).apply(to: [["x"], ["y"]]) == nil)
    }

    /// A short row: Add Column after the last cell of the long row inserted past the short row's end (trap).
    @Test func addColumnOnAShortRowSquaresTheTable() {
        let rows = [["a", "b", "c"], ["d"]]
        #expect(TableEdit.addColumn(after: 2).apply(to: rows) == [["a", "b", "c", ""], ["d", "", "", ""]])
        #expect(TableEdit.addColumn(after: 0).apply(to: [["a"], ["b", "c"]]) == [["a", "", ""], ["b", "", "c"]])
    }

    /// A short row: Delete Column at a cell the short row lacks removed past its end (trap).
    @Test func deleteColumnOnAShortRowSquaresTheTable() {
        #expect(TableEdit.deleteColumn(1).apply(to: [["a", "b"], ["c"]]) == [["a"], ["c"]])
    }

    /// Add Row under a short first row: the new row is as wide as the table.
    @Test func addRowTakesTheTablesWidth() {
        #expect(TableEdit.addRow(after: 1).apply(to: [["a"], ["b", "c"]]) == [["a", ""], ["b", "c"], ["", ""]])
    }

    /// `rows: []` and rows without cells: every edit changes nothing (it read `rows[0]` and trapped).
    @Test func aTableWithoutCellsIsLeftAlone() {
        for rows in [[], [[]], [[], []]] as [[[String]]] {
            for edit in [TableEdit.addRow(after: 0), .addColumn(after: 0), .deleteRow(0), .deleteColumn(0)] {
                #expect(edit.apply(to: rows) == nil, "\(edit) on \(rows)")
            }
        }
    }

    /// An index outside the table (a stale menu) changes nothing.
    @Test func anIndexOutsideTheTableIsIgnored() {
        #expect(TableEdit.addRow(after: 5).apply(to: valid) == nil)
        #expect(TableEdit.addColumn(after: 2).apply(to: valid) == nil)
        #expect(TableEdit.deleteRow(-1).apply(to: valid) == nil)
        #expect(TableEdit.deleteColumn(9).apply(to: valid) == nil)
    }
}

/// Cell formats (`TextBlock.cellFormats`) follow the cells through the menu's edits.
@Suite struct TableEditFormatTests {
    private let rows = [["a", "b"], ["c", "d"]]
    private let bold = TextCellFormat(runs: [TextRun(start: 0, length: 1, bold: true)])
    private var formats: [[TextCellFormat]] { [[TextCellFormat(), TextCellFormat()], [TextCellFormat(), bold]] }

    @Test func formatsMoveWithTheirCells() {
        #expect(TableEdit.addRow(after: 0).apply(toFormats: formats, rows: rows)?[2][1] == bold)
        #expect(TableEdit.addColumn(after: 0).apply(toFormats: formats, rows: rows)?[1][2] == bold)
        #expect(TableEdit.deleteRow(0).apply(toFormats: formats, rows: rows)?[0][1] == bold)
        #expect(TableEdit.deleteColumn(0).apply(toFormats: formats, rows: rows)?[1][0] == bold)
        // Deleting the only formatted cell leaves no formats.
        #expect(TableEdit.deleteRow(1).apply(toFormats: formats, rows: rows) == nil)
        #expect(TableEdit.addRow(after: 0).apply(toFormats: nil, rows: rows) == nil)
        // An edit that changes nothing keeps them.
        #expect(TableEdit.deleteRow(0).apply(toFormats: [[bold]], rows: [["x"]]) == [[bold]])
    }
}

/// Replace in a table cell moves the cell's runs with its text.
@Suite struct CellReplaceTests {
    @Test func replacingInACellKeepsItsRuns() {
        var table = TextBlock(id: "T", type: .table, rows: [["Head"], ["one two three"]])
        table.setCellFormat(TextCellFormat(runs: [TextRun(start: 8, length: 5, bold: true)], align: .center), row: 1, column: 0)
        let doc = TextDocument(blocks: [TextBlock(type: .title, text: "T"), table])
        let out = TextFind.replacingAll("one", with: "seventy", in: doc, options: TextFindOptions()).document
        let cell = out.blocks[1].cellFormat(row: 1, column: 0)
        #expect(out.blocks[1].rows?[1][0] == "seventy two three")
        #expect(cell.runs.first?.start == 12)
        #expect(cell.runs.first?.length == 5)
        #expect(cell.align == .center)
    }
}

/// Column widths (`TextBlock.columnWidths`) follow column edits.
@Suite struct TableEditWidthTests {
    @Test func columnEditsKeepTheWidths() {
        #expect(TableEdit.addColumn(after: 0).apply(toWidths: [0.2, 0.8], columns: 2) == [0.2, 0.2, 0.8])
        #expect(TableEdit.deleteColumn(1).apply(toWidths: [0.2, 0.8], columns: 2) == [0.2])
        #expect(TableEdit.addRow(after: 0).apply(toWidths: [0.2, 0.8], columns: 2) == [0.2, 0.8])
        #expect(TableEdit.addColumn(after: 0).apply(toWidths: nil, columns: 2) == nil)
        #expect(TableEdit.addColumn(after: 0).apply(toWidths: [1, 2, 3], columns: 2) == nil)
    }

}
