import AppKit
import Testing
@testable import NibMarkdown

/// Wide Live Preview tables wrap to fit the column (`MDTableWrap`): column widths, wrapped cells, and the mapping
/// between characters and points the editor's caret, selection and taps use.
@Suite struct MarkdownTableWrapTests {
    static var font: NSFont { NSFont.systemFont(ofSize: 16) }

    /// A table's rows split as `MDTableGrid` splits them, each cell styled with the body font.
    static func rows(_ lines: [String]) -> (rows: [[(text: NSAttributedString, range: NSRange)]], lengths: [Int]) {
        var rows: [[(text: NSAttributedString, range: NSRange)]] = []
        for line in lines {
            let s = line as NSString
            var pipes: [Int] = []
            for i in 0..<s.length where s.character(at: i) == 124 { pipes.append(i) }
            var cells: [(NSAttributedString, NSRange)] = []
            for (a, b) in zip(pipes, pipes.dropFirst()) {
                let r = NSRange(location: a + 1, length: b - a - 1)
                cells.append((NSAttributedString(string: s.substring(with: r), attributes: [.font: font]), r))
            }
            rows.append(cells)
        }
        return (rows, lines.map { ($0 as NSString).length })
    }

    static func wide(columns: Int = 12) -> [String] {
        func row(_ p: String) -> String { "| " + (1...columns).map { p + String(format: "%02d", $0) + " wide cell" }.joined(separator: " | ") + " |" }
        return [row("h"), row("a"), row("b") ]
    }

    @Test func columnsThatFitKeepTheirWidths() {
        #expect(MDTableWrap.columnWidths(natural: [50, 80], available: 200) == [50, 80])
    }

    @Test func columnsShrinkInProportionAndKeepAMinimum() {
        let w = MDTableWrap.columnWidths(natural: [100, 300, 600], available: 500, minimum: 56)
        #expect(abs(w.reduce(0, +) - 500) < 0.01)
        #expect(abs(w[1] / w[2] - 0.5) < 0.01, "\(w)")
        // A narrow column is not squeezed below its text or the minimum.
        let n = MDTableWrap.columnWidths(natural: [30, 2000, 2000], available: 400, minimum: 56)
        #expect(n[0] == 30 && abs(n.reduce(0, +) - 400) < 0.01, "\(n)")
        let m = MDTableWrap.columnWidths(natural: [100, 5000], available: 400, minimum: 56)
        #expect(m[0] >= 56, "\(m)")
        // More columns than the minimum allows: equal shares.
        let e = MDTableWrap.columnWidths(natural: Array(repeating: 200, count: 12), available: 300, minimum: 56)
        #expect(e.allSatisfy { abs($0 - 25) < 0.01 }, "\(e)")
    }

    @Test func columnsWhoseTextFitsKeepTheirWidth() {
        let (rows, lengths) = Self.rows(["| a | b |", "| c | d |"])
        let laid = MDTableWrap.layout(rows: rows, lengths: lengths, header: 0, aligns: [], available: 600, bodyLineHeight: 20)
        #expect(laid.allSatisfy { $0.cells.allSatisfy { $0.lines.count == 1 && $0.width < 40 } })
    }

    @Test func aWideTableFitsTheColumnAndItsCellsWrap() throws {
        let (rows, lengths) = Self.rows(Self.wide())
        let laid = MDTableWrap.layout(rows: rows, lengths: lengths, header: 0, aligns: [], available: 600, bodyLineHeight: 20)
        #expect(laid.count == 3)
        for row in laid {
            #expect(row.cells.count == 12)
            let right = row.cells.last.map { $0.x + $0.width } ?? 0
            #expect(abs(right - 600) < 0.5, "row is \(right) wide")
            for cell in row.cells {
                for line in cell.lines {
                    let w = CTLineGetTypographicBounds(line.line, nil, nil, nil)
                    let trailing = CTLineGetTrailingWhitespaceWidth(line.line)
                    #expect(w - trailing <= cell.width - 2 * MDTableWrap.gutter + 0.5, "a line overflows its cell")
                    #expect(line.origin.x >= cell.x && line.bottom <= row.height)
                }
            }
            // No line is only spaces: a cell's lines start with its text.
            #expect(row.cells.allSatisfy { $0.lines.first?.range.location == $0.content.location })
            // "h01 wide cell" does not fit 50 pt: it wraps, so the row is taller than one line.
            #expect(row.cells.contains { $0.lines.count > 1 })
            #expect(row.height > 40)
        }
        #expect(laid[0].header && !laid[1].header)
    }

    /// Every character of every cell: the caret drawn before it, tapped, gives it back.
    @Test func caretAndTapsRoundTrip() throws {
        let (rows, lengths) = Self.rows(Self.wide(columns: 6))
        let row = MDTableWrap.layout(rows: rows, lengths: lengths, header: 0, aligns: [], available: 320, bodyLineHeight: 20)[1]
        for cell in row.cells {
            // A caret in the spaces around a cell's text sits at the text's start or end.
            #expect(row.caret(at: cell.range.location) == row.caret(at: cell.content.location))
            // Past the end of a line that wraps: its last character, on that line.
            for line in cell.lines.dropLast() where line.wrapsAtSpace {
                let caret = try #require(row.caret(at: line.range.location))
                let i = row.index(at: CGPoint(x: cell.x + cell.width - 1, y: caret.midY))
                #expect(i == line.end - 1 && row.caret(at: i)?.midY == caret.midY)
            }
            for i in cell.content.location...(cell.content.location + cell.content.length) {
                // The last character of a wrapped line shares its caret with the next line's start: skip it.
                if cell.lines.dropLast().contains(where: { $0.end == i && $0.wrapsAtSpace }) { continue }
                let caret = try #require(row.caret(at: i))
                let back = row.index(at: CGPoint(x: caret.minX + 0.1, y: caret.midY))
                #expect(back == i, "caret at \(i) is at \(caret), a tap there gives \(back)")
            }
        }
        // A pipe's caret is its cell's end; the leading pipe's, the first cell's start.
        #expect(row.caret(at: 0) == row.caret(at: row.cells[0].range.location))
        // Selection across two cells: rects in both.
        let sel = NSRange(location: row.cells[0].range.location + 2, length: row.cells[1].end - row.cells[0].range.location - 4)
        let rects = row.selectionRects(sel)
        #expect(rects.contains { $0.minX < row.cells[0].x + row.cells[0].width } && rects.contains { $0.minX >= row.cells[1].x })
    }

    @Test func alignedCellsSitAtTheirEdge() throws {
        let (rows, lengths) = Self.rows(["| x | y | " + String(repeating: "long words here ", count: 20) + "|"])
        let row = MDTableWrap.layout(rows: rows, lengths: lengths, header: nil, aligns: [.right, .center, .left],
                                     available: 300, bodyLineHeight: 20)[0]
        let right = row.cells[0]
        let line = try #require(right.lines.first)
        let w = CGFloat(CTLineGetTypographicBounds(line.line, nil, nil, nil))
        #expect(abs(line.origin.x + w - (right.x + right.width - MDTableWrap.gutter)) < 1)
    }

    // MARK: Cards (the iPhone, `stack: true`)

    /// A table whose columns all fit at the readable minimum keeps wrapping to fit; one that does not becomes cards.
    @Test func cardsOnlyWhenColumnsCannotBeReadable() {
        let (four, l4) = Self.rows(Self.wide(columns: 4))
        let wrapped = MDTableWrap.layout(rows: four, lengths: l4, header: 0, aligns: [], available: 340, minimum: 70,
                                         bodyLineHeight: 20, stack: true)
        #expect(wrapped.allSatisfy { !$0.stacked })
        let (twelve, l12) = Self.rows(Self.wide())
        let cards = MDTableWrap.layout(rows: twelve, lengths: l12, header: 0, aligns: [], available: 340, minimum: 70,
                                       bodyLineHeight: 20, stack: true)
        #expect(cards.allSatisfy { $0.stacked })
        // Without `stack` (the iPad and the Mac) the same table wraps.
        let plain = MDTableWrap.layout(rows: twelve, lengths: l12, header: 0, aligns: [], available: 340, minimum: 70,
                                       bodyLineHeight: 20)
        #expect(plain.allSatisfy { !$0.stacked })
    }

    /// A card: one line per column, each value beside its header name, inside the card, nothing overlapping.
    @Test func aCardListsEachColumnUnderTheOther() throws {
        let (rows, lengths) = Self.rows(Self.wide())
        let laid = MDTableWrap.layout(rows: rows, lengths: lengths, header: 0, aligns: [], available: 340, minimum: 70,
                                      bodyLineHeight: 20, stack: true)
        let card = laid[1]
        #expect(card.cells.count == 12 && card.labels.count >= 12)
        #expect(card.cardHeight < card.height)
        var lastBottom: CGFloat = 0
        for cell in card.cells {
            let first = try #require(cell.lines.first)
            #expect(first.top >= lastBottom - 0.5, "cell \(cell.range) starts above the one before")
            for line in cell.lines {
                let w = CGFloat(CTLineGetTypographicBounds(line.line, nil, nil, nil)) - CTLineGetTrailingWhitespaceWidth(line.line)
                #expect(line.origin.x + w <= 340 - MDTableWrap.cardInset + 0.5, "a value overflows its card")
                #expect(line.bottom <= card.cardHeight)
            }
            lastBottom = cell.lines.last!.bottom
        }
        // A value reads "a01 wide cell" on one line: readable, not two letters a line.
        #expect(card.cells.allSatisfy { $0.lines.count == 1 })
        // The header row: the names in a flow, every name whole on a line, dots between.
        let header = laid[0]
        #expect(header.header && header.cells.allSatisfy { $0.lines.count == 1 })
        #expect(header.labels.count >= 6)
        for cell in header.cells {
            let w = CGFloat(CTLineGetTypographicBounds(cell.lines[0].line, nil, nil, nil))
            #expect(cell.lines[0].origin.x + w <= 340.5)
        }
    }

    /// In a card every character's caret, tapped, gives it back; a tap on a header name lands in its value.
    @Test func cardCaretAndTapsRoundTrip() throws {
        let (rows, lengths) = Self.rows(Self.wide())
        for row in MDTableWrap.layout(rows: rows, lengths: lengths, header: 0, aligns: [], available: 340, minimum: 70,
                                      bodyLineHeight: 20, stack: true) {
            for cell in row.cells {
                for i in cell.content.location...(cell.content.location + cell.content.length) {
                    if cell.lines.dropLast().contains(where: { $0.end == i && $0.wrapsAtSpace }) { continue }
                    let caret = try #require(row.caret(at: i))
                    let back = row.index(at: CGPoint(x: caret.minX + 0.1, y: caret.midY))
                    #expect(back == i, "caret at \(i) is at \(caret), a tap there gives \(back)")
                }
                if !row.header {
                    let line = cell.lines[0]
                    let onName = row.index(at: CGPoint(x: MDTableWrap.cardInset + 2, y: (line.top + line.bottom) / 2))
                    #expect(onName == cell.content.location, "a tap on the name gave \(onName)")
                }
            }
        }
    }
}
