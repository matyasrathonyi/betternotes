import Foundation
import Testing
@testable import NibMarkdown

/// Tables in Live Preview are a grid while the caret is elsewhere and their source while it is in them.
@Suite struct MarkdownTableTests {
    private func table(_ s: String) -> (MarkdownDocument, MDBlock) {
        let d = MarkdownDocument(s)
        let blk = d.blocks.first { $0.kind == .table }!
        return (d, blk)
    }

    private func str(_ d: MarkdownDocument, _ r: NSRange) -> String {
        String(decoding: d.units[r.location..<r.end], as: UTF16.self)
    }

    private func styles(_ d: MarkdownDocument, caret: Int?, mode: MDMode = .livePreview) -> [MDStyle] {
        let runs = MarkdownStyler.runs(in: d, range: NSRange(location: 0, length: d.length),
                                       selection: caret.map { NSRange(location: $0, length: 0) }, mode: mode)
        var out = [MDStyle](repeating: MDStyle(), count: d.length)
        for r in runs { for k in r.range.location..<r.range.end { out[k] = r.style } }
        return out
    }

    @Test func gridRowsCellsAndAlignments() throws {
        let (d, blk) = table("| a | bb | c |\n|:--|--:|:-:|\n| ccc | d |\n")
        let g = try #require(MDTableGrid(blk, units: d.units))
        #expect(g.aligns == [.left, .right, .center])
        #expect(g.rows.count == 2)
        #expect(g.rows[0].cells.map { str(d, $0) } == [" a ", " bb ", " c "])
        #expect(g.rows[1].cells.map { str(d, $0) } == [" ccc ", " d "])
        #expect(g.rows.allSatisfy { $0.leadingPipe })
        #expect(str(d, g.delimiter) == "|:--|--:|:-:|")
    }

    @Test func gridWithoutEdgePipesAndCRLF() throws {
        let (d, blk) = table("a | b\r\n--|--\r\nc | dd\r\n\r\nafter")
        let g = try #require(MDTableGrid(blk, units: d.units))
        #expect(g.rows.map { $0.cells.map { str(d, $0) } } == [["a ", " b"], ["c ", " dd"]])
        #expect(!g.rows[0].leadingPipe)
        #expect(g.aligns == [.left, .left])
    }

    @Test func escapedPipeAndCodeStayInTheCell() throws {
        let (d, blk) = table("| a \\| b | `c|d` |\n|---|---|\n")
        let g = try #require(MDTableGrid(blk, units: d.units))
        #expect(g.rows[0].cells.map { str(d, $0) } == [" a \\| b ", " `c|d` "])
    }

    @Test func kernsPadEveryCellToItsColumn() throws {
        let s = "| a | b | c |\n|:--|--:|:-:|\n| xx | y | z |\n"
        let (d, blk) = table(s)
        let g = try #require(MDTableGrid(blk, units: d.units))
        // Header cells 10, 10, 10; body 30, 20, 14: columns 30, 20, 14.
        let k = g.kerns(widths: [[10, 10, 10], [30, 20, 14]], units: d.units)
        let byChar = Dictionary(uniqueKeysWithValues: k.map { (str(d, $0.range) + "@\($0.range.location)", $0.kern) })
        // Left: after the cell's last letter (a space's kern is not drawn). Right: on the pipe before it. Centre: 2
        // each side.
        #expect(byChar["a@2"] == 20)
        #expect(byChar["|@4"] == 10)
        #expect(byChar["|@8"] == 2)
        #expect(byChar["c@10"] == 2)
        #expect(k.count == 4)
    }

    @Test func gutterOnBothSidesOfEveryCell() throws {
        let s = "| a | b | c |\n|:--|--:|:-:|\n| xx | y | z |\n"
        let (d, blk) = table(s)
        let g = try #require(MDTableGrid(blk, units: d.units))
        let k = g.kerns(widths: [[10, 10, 10], [30, 20, 14]], units: d.units, gutter: 4)
        let byChar = Dictionary(uniqueKeysWithValues: k.map { (str(d, $0.range) + "@\($0.range.location)", $0.kern) })
        // Each cell: 4 on the pipe in front, its pad, 4 after its text.
        #expect(byChar["|@0"] == 4)
        #expect(byChar["a@2"] == 24)
        #expect(byChar["|@4"] == 14)
        #expect(byChar["b@6"] == 4)
        #expect(byChar["|@8"] == 6)
        #expect(byChar["c@10"] == 6)
        // The body row is the widest in every column: only the gutters.
        #expect(k.count == 12)
        #expect(k.filter { $0.range.location > 26 }.allSatisfy { $0.kern == 4 })
    }

    @Test func emptyCellAndCellWithoutPipeInFront() throws {
        let (d, blk) = table("a ||\n--:|--|\nbbb | c |\n")
        let g = try #require(MDTableGrid(blk, units: d.units))
        #expect(g.rows[0].cells.map { str(d, $0) } == ["a ", ""])
        let k = g.kerns(widths: [[5, 0], [20, 8]], units: d.units)
        // Right-aligned first cell has no pipe in front: padded after. The empty cell's pad goes on the pipe before it.
        #expect(k.map { $0.range.location } == [0, 2])
        #expect(k.map { $0.kern } == [15, 8])
    }

    @Test func surrogatePairTakesTheKernWhole() throws {
        let (d, blk) = table("|a😀|b|\n|-|-|\n|xyz|b|\n")
        let g = try #require(MDTableGrid(blk, units: d.units))
        let k = g.kerns(widths: [[10, 5], [20, 5]], units: d.units)
        #expect(k.map { $0.range } == [NSRange(location: 2, length: 2)])
    }

    @Test func gridWithTheCaretInACellAndSourceOnTheDelimiterRow() {
        let s = "intro\n| a | b |\n|---|---|\n| c | d |\nnext"
        let d = MarkdownDocument(s)
        // Away and with the caret in a cell (edited in place): pipes become the grid's lines, the delimiter row
        // collapses with its line break, the header is bold.
        for caret in [2, 6, 8, 28, 34, 35, 36] {
            let grid = styles(d, caret: caret)
            #expect(grid[6].syntax == .tableBar, "caret \(caret)")
            #expect(grid[8].tableRow == .header && grid[8].strong)
            #expect((16..<26).allSatisfy { grid[$0].syntax == .hiddenLine })
            #expect(grid[28].tableRow == .body && !grid[28].strong)
            #expect(grid[s.utf16.count - 1].tableRow == .none)
            // The last row, its line break included, and nothing else.
            #expect((26..<36).allSatisfy { grid[$0].tableLast }, "caret \(caret)")
            #expect(!grid[8].tableLast && !grid[36].tableLast)
        }
        // The caret on the delimiter row (typing a table by hand): the source.
        for caret in [16, 20, 25] {
            let source = styles(d, caret: caret)
            #expect(source[6].syntax == .shown && source[6].tableRow == .none, "caret \(caret)")
            #expect((16..<25).allSatisfy { source[$0].syntax == .none || source[$0].syntax == .shown })
            #expect(!source[8].strong)
            #expect(!source.contains { $0.tableLast })
        }
        // Source mode: always the source.
        #expect(styles(d, caret: nil, mode: .source)[6].syntax == .shown)
    }

    @Test func restyleOnEnteringAndLeavingTheDelimiterRow() {
        let d = MarkdownDocument("intro\n| a | b |\n|---|---|\n| c | d |\nnext")
        let i = d.blocks.firstIndex { $0.kind == .table }!
        #expect(MarkdownStyler.blocksToRestyle(d, from: NSRange(location: 30, length: 0), to: NSRange(location: 20, length: 0)).contains(i))
        #expect(MarkdownStyler.blocksToRestyle(d, from: NSRange(location: 20, length: 0), to: NSRange(location: 2, length: 0)).contains(i))
        #expect(MarkdownStyler.blocksToRestyle(d, from: NSRange(location: 30, length: 0), to: NSRange(location: 31, length: 0)).isEmpty)
    }
}
