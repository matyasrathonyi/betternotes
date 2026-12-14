import Foundation
import Testing
@testable import NibMarkdown

/// Table cells edited in place in Live Preview (`MDTableEditing`), checked against the recorded cases
/// (`Fixtures/obsidian-table-lp.json`, 62 cases from a padded and an unpadded table). The recordings re-pad the whole
/// table on every edit; Betternotes keeps every byte it does not need to change (a declared difference), so the replay
/// compares the tables with padding ignored, plus the cell the caret is in (and its place in the cell's text, where
/// the recordings do not count a `<br>` or `\|` as shown). The exact bytes are checked separately.
/// Up, Down and Undo are the text view's own (the UI test).
@Suite struct MarkdownTableEditingTests {
    struct Case: Decodable {
        struct Cell: Decodable { var row: Int?; var col: Int?; var offset: Int?; var focusOffset: Int? }
        struct After: Decodable { var text: String; var cell: Cell? }
        struct Step: Decodable { var step: [String]; var after: After }
        var id: String
        var base: String
        var text: String
        var steps: [Step]
    }


    /// A table line with its padding gone: cells trimmed, a delimiter cell reduced to its colons around one dash.
    static func normalize(_ text: String) -> String {
        text.components(separatedBy: "\n").map { line -> String in
            guard line.contains("|") else { return line }
            var cells: [String] = []
            var cur = ""
            var prev: Character?
            for ch in line {
                if ch == "|", prev != "\\" { cells.append(cur); cur = "" } else { cur.append(ch) }
                prev = ch
            }
            cells.append(cur)
            return cells.map { c -> String in
                let t = c.trimmingCharacters(in: .whitespaces)
                guard !t.isEmpty, t.allSatisfy({ $0 == "-" || $0 == ":" }), t.contains("-") else { return t }
                return (t.hasPrefix(":") ? ":" : "") + "-" + (t.hasSuffix(":") && t.count > 1 ? ":" : "")
            }.joined(separator: "|")
        }.joined(separator: "\n")
    }

    struct State {
        var doc: MarkdownDocument
        var sel: NSRange
        mutating func apply(_ e: MDEdit) {
            var u = doc.units
            for c in e.changes { u.replaceSubrange(c.range.location..<c.range.end, with: Array(c.text.utf16)) }
            doc = MarkdownDocument(String(decoding: u, as: UTF16.self))
            sel = e.selection
        }
        mutating func insert(_ s: String) {
            apply(MDEdit(changes: [.init(sel, s)], selection: NSRange(location: sel.location + s.utf16.count, length: 0)))
        }
        var grid: MDTableGrid? { doc.blocks.lazy.compactMap { MDTableGrid($0, units: self.doc.units) }.first }
    }

    static let commands: [String: MDTableEditing.Command] = [
        "editor:table-row-before": .rowBefore, "editor:table-row-after": .rowAfter, "editor:table-row-up": .rowUp,
        "editor:table-row-down": .rowDown, "editor:table-row-copy": .rowCopy, "editor:table-row-delete": .rowDelete,
        "editor:table-col-before": .colBefore, "editor:table-col-after": .colAfter, "editor:table-col-left": .colLeft,
        "editor:table-col-right": .colRight, "editor:table-col-copy": .colCopy, "editor:table-col-delete": .colDelete,
        "editor:table-col-align-left": .alignLeft, "editor:table-col-align-center": .alignCenter,
        "editor:table-col-align-right": .alignRight,
    ]

    /// Runs one step; false when the step is the text view's own (not replayed here).
    static func run(_ step: [String], _ st: inout State) -> Bool {
        switch step[0] {
        case "click":
            guard let g = st.grid else { return false }
            for (r, row) in g.rows.enumerated() {
                for c in row.cells.indices {
                    let content = g.content((r, c), st.doc.units)
                    let t = String(decoding: st.doc.units[content.location..<content.end], as: UTF16.self)
                    if t == step[1] {
                        st.sel = NSRange(location: step.count > 2 && step[2] == "start" ? content.location : content.end, length: 0)
                        return true
                    }
                }
            }
            return false
        case "type":
            for ch in step[1] {
                if let e = MDTableEditing.edit(.typed(String(ch)), st.doc, selection: st.sel) { st.apply(e) } else { st.insert(String(ch)) }
            }
            return true
        case "paste":
            if let e = MDTableEditing.edit(.paste(step[1]), st.doc, selection: st.sel) { st.apply(e) } else { st.insert(step[1]) }
            return true
        case "cmd":
            guard let c = commands[step[1]], let e = MDTableEditing.command(c, st.doc, selection: st.sel) else { return false }
            st.apply(e)
            return true
        default:
            let key: MDKey
            switch step[1] {
            case "Tab": key = .tab
            case "Shift-Tab": key = .shiftTab
            case "Enter": key = .returnKey
            case "Shift-Enter": key = .shiftReturn
            case "Backspace": key = .backspace
            case "Left", "Right":
                let old = st.sel.location
                let p = step[1] == "Left" ? max(0, old - 1) : min(st.doc.length, old + 1)
                st.sel = NSRange(location: MDTableEditing.snap(p, from: old, st.doc) ?? p, length: 0)
                return true
            default: return false
            }
            if let e = MDTableEditing.edit(key, st.doc, selection: st.sel) {
                st.apply(e)
            } else if key == .backspace, st.sel.location > 0 {
                st.apply(MDEdit(changes: [.init(NSRange(location: st.sel.location - 1, length: 1), "")],
                                selection: NSRange(location: st.sel.location - 1, length: 0)))
            } else {
                return false
            }
            return true
        }
    }


    /// The bytes: an edit changes only its cell (no re-padding), or adds only what a row or column needs.
    @Test func editsKeepTheRestOfTheTable() throws {
        func run(_ text: String, _ steps: [[String]]) -> String {
            var st = State(doc: MarkdownDocument(text), sel: NSRange(location: 0, length: 0))
            for s in steps { #expect(Self.run(s, &st), "\(s.joined(separator: " "))") }
            return String(decoding: st.doc.units, as: UTF16.self)
        }
        let t = "|a|b|\n|-|-|\n|1|2|\n\nend"
        #expect(run(t, [["click", "1"], ["type", "xyz"]]) == "|a|b|\n|-|-|\n|1xyz|2|\n\nend")
        #expect(run(t, [["click", "2"], ["key", "Tab"]]) == "|a|b|\n|-|-|\n|1|2|\n|  |  |\n\nend")
        #expect(run(t, [["click", "1"], ["key", "Enter"]]) == "|a|b|\n|-|-|\n|1|2|\n|  |  |\n\nend")
        #expect(run(t, [["click", "1"], ["type", "|"]]) == "|a|b|\n|-|-|\n|1\\||2|\n\nend")
        #expect(run(t, [["click", "1"], ["key", "Shift-Enter"]]) == "|a|b|\n|-|-|\n|1<br>|2|\n\nend")
        #expect(run(t, [["click", "1"], ["paste", "p\nq"]]) == "|a|b|\n|-|-|\n|1p<br>q|2|\n\nend")
        #expect(run(t, [["click", "1"], ["cmd", "editor:table-col-after"]]) == "|a|  |b|\n|-| --- |-|\n|1|  |2|\n\nend")
        #expect(run(t, [["click", "1"], ["cmd", "editor:table-col-align-right"]]) == "|a|b|\n|-:|-|\n|1|2|\n\nend")
        #expect(run(t, [["click", "1"], ["cmd", "editor:table-row-up"]]) == "|1|2|\n|-|-|\n|a|b|\n\nend")
        #expect(run(t, [["click", "1"], ["cmd", "editor:table-row-delete"]]) == "|a|b|\n|-|-|\n\nend")
        #expect(run(t, [["click", "2"], ["cmd", "editor:table-col-left"]]) == "|b|a|\n|-|-|\n|2|1|\n\nend")
        // A CRLF table keeps CRLF in the rows it adds.
        var st = State(doc: MarkdownDocument("|a|\r\n|-|\r\n|1|\r\n"), sel: NSRange(location: 0, length: 0))
        #expect(Self.run(["click", "1"], &st))
        if let e = MDTableEditing.edit(.returnKey, st.doc, selection: st.sel, lineEnding: "\r\n") { st.apply(e) }
        #expect(String(decoding: st.doc.units, as: UTF16.self) == "|a|\r\n|-|\r\n|1|\r\n|  |\r\n")
    }

    @Test func gridEditsThatWouldBreakItAreRefused() {
        let d = MarkdownDocument("| a | b |\n| - | - |\n| 1 | 2 |\n\nend")
        let caret = NSRange(location: 22, length: 0)  // in "1"
        // A pipe, the delimiter row, a row's line break: refused. A cell's own text: fine.
        #expect(MDTableEditing.breaksGrid(NSRange(location: 23, length: 2), d, selection: caret))
        #expect(MDTableEditing.breaksGrid(NSRange(location: 10, length: 3), d, selection: caret))
        #expect(MDTableEditing.breaksGrid(NSRange(location: 9, length: 1), d, selection: caret))
        #expect(!MDTableEditing.breaksGrid(NSRange(location: 22, length: 1), d, selection: caret))
        // Reaching outside the table: not judged.
        #expect(!MDTableEditing.breaksGrid(NSRange(location: 0, length: d.length), d, selection: caret))
        // Backspace at a cell's start does nothing; in its text it deletes.
        #expect(MDTableEditing.edit(.backspace, d, selection: NSRange(location: 22, length: 0)) == MDEdit(changes: [], selection: NSRange(location: 22, length: 0)))
        #expect(MDTableEditing.edit(.backspace, d, selection: NSRange(location: 23, length: 0)) == nil)
    }

    @Test func caretOnTheDelimiterRowShowsTheSource() {
        let d = MarkdownDocument("| a | b |\n| - | - |\n| 1 | 2 |\n\nend")
        // In a cell: grid; on the delimiter row: source; typing there is not taken over.
        #expect(MDTableEditing.table(d, at: 22, selection: NSRange(location: 22, length: 0)) != nil)
        #expect(MDTableEditing.table(d, at: 12, selection: NSRange(location: 12, length: 0)) == nil)
        #expect(MDTableEditing.edit(.typed("|"), d, selection: NSRange(location: 12, length: 0)) == nil)
        // Passing through it from the header goes to the row below; staying on it (typing it) stays.
        #expect(MDTableEditing.snap(12, from: 2, d) == 22)
        #expect(MDTableEditing.snap(12, from: 11, d) == nil)
    }

    // MARK: Edge cases

    @Test func rightCrossesFromTextOrTypedSpacesAndTapsLandOnText() {
        // H1 and F2: `| a  | b |`. The editor does not snap after typing (a space after `a` keeps the caret there);
        // Right from the text's end or from those spaces goes to `b`; a tap on padding or a pipe lands on the text.
        let d = MarkdownDocument("| a  | b |\n|---|---|\n| 1 | 2 |\n")
        #expect(MDTableEditing.snap(4, from: 3, d) == 7)
        #expect(MDTableEditing.snap(5, from: 4, d) == 7)
        #expect(MDTableEditing.snap(5, from: 25, d) == 3)
        #expect(MDTableEditing.snap(4, from: 25, d) == 3)
        // Left from the spaces back onto the text stays in the cell.
        #expect(MDTableEditing.snap(3, from: 4, d) == nil)
    }

    @Test func keysActAnywhereBetweenACellsPipes() {
        // F1: `|a |b|` with the caret after the typed space, right before the pipe: Return, `|` and paste stay cell rules.
        let d = MarkdownDocument("|a |b|\n|-|-|\n|1|2|\n")
        let s = NSRange(location: 3, length: 0)
        #expect(MDTableEditing.edit(.returnKey, d, selection: s) == MDEdit(changes: [], selection: NSRange(location: 14, length: 1)))
        #expect(MDTableEditing.edit(.typed("|"), d, selection: s)?.changes.first?.text == "\\|")
        #expect(MDTableEditing.edit(.paste("x\ny"), d, selection: s)?.changes.first?.text == "x<br>y")
        #expect(MDTableEditing.cellReplacement(NSRange(location: 1, length: 0), "x|y", d, selection: s) == .replace("x\\|y"))
    }

    @Test func backspaceOverWhatWasTypedNextToAPipe() {
        // F3: `|a\||b|` (a typed `|` stored as `\|`), Backspace after it takes both.
        let d = MarkdownDocument("|a\\||b|\n|-|-|\n|1|2|\n")
        #expect(MDTableEditing.edit(.backspace, d, selection: NSRange(location: 4, length: 0))
                == MDEdit(changes: [.init(NSRange(location: 2, length: 2), "")], selection: NSRange(location: 2, length: 0)))
        // `|abc\\\\|def|` (a cell ending in one shown backslash, doubled): Backspace takes the pair, not the pipe.
        let e = MarkdownDocument("|abc\\\\|def|\n|-|-|\n|1|2|\n")
        #expect(MDTableEditing.edit(.backspace, e, selection: NSRange(location: 6, length: 0))
                == MDEdit(changes: [.init(NSRange(location: 4, length: 2), "")], selection: NSRange(location: 4, length: 0)))
    }

    @Test func aPipeTypedAfterABackslashKeepsTheCells() {
        // F4: `| a\| |` with the caret between `\` and `|`: a typed `|` would make the old pipe a boundary; nothing.
        let d = MarkdownDocument("| a\\| | b |\n|---|---|\n| 1 | 2 |\n")
        let s = NSRange(location: 4, length: 0)
        #expect(MDTableEditing.edit(.typed("|"), d, selection: s) == MDEdit(changes: [], selection: s))
    }

    @Test func lineCommandsAcrossRowsDoNothing() {
        // F7: a selection from one row into the next, or from before the table into it.
        let d = MarkdownDocument("intro\n| a | b |\n|---|---|\n| c | d |\n| e | f |\n")
        for s in [NSRange(location: 30, length: 12), NSRange(location: 2, length: 10)] {
            #expect(MDTableEditing.edit(.task, d, selection: s) == MDEdit(changes: [], selection: s))
        }
        #expect(MDTableEditing.edit(.task, d, selection: NSRange(location: 2, length: 0)) == nil)
    }

    @Test func newRowsAndColumnsInTablesWithoutOuterPipes() throws {
        // M1: Tab in the last cell adds a row of two cells.
        var st = State(doc: MarkdownDocument("a | b\n--|--\nc | d\n"), sel: NSRange(location: 0, length: 0))
        #expect(Self.run(["click", "d"], &st))
        #expect(Self.run(["key", "Tab"], &st))
        #expect(String(decoding: st.doc.units, as: UTF16.self) == "a | b\n--|--\nc | d\n|  |  |\n")
        #expect(st.grid?.rows.last?.cells.count == 2)
        // M2: a column before the first keeps every row at three cells.
        var c = State(doc: MarkdownDocument("a | b\n--|--\nc | d\n"), sel: NSRange(location: 0, length: 0))
        #expect(Self.run(["click", "a"], &c))
        #expect(Self.run(["cmd", "editor:table-col-before"], &c))
        let g = try #require(c.grid)
        #expect(g.rows.map(\.cells.count) == [3, 3])
        #expect(g.aligns.count == 3)
    }

    @Test func leavingATableKeepsCRLFWhole() {
        // M3: Left from the first cell goes before the CRLF, not between its CR and LF.
        let d = MarkdownDocument("intro\r\n| a |\r\n|---|\r\n| b |\r\n")
        #expect(MDTableEditing.snap(8, from: 9, d) == 5)
    }

    @Test func aTableAtTheFilesEdgesLeavesRoomToTypeOutside() {
        // M4: before a table that starts the file and after one that ends it, the caret stays and keys type there.
        let d = MarkdownDocument("| a |\n|---|\n| b |")
        #expect(MDTableEditing.snap(0, from: 2, d) == nil)
        #expect(MDTableEditing.edit(.returnKey, d, selection: NSRange(location: 0, length: 0)) == nil)
        #expect(MDTableEditing.snap(d.length, from: d.length - 2, d) == nil)
        #expect(MDTableEditing.edit(.returnKey, d, selection: NSRange(location: d.length, length: 0)) == nil)
        // F6: a character typed there starts its own line, so the table stays one.
        #expect(MDTableEditing.edit(.typed("x"), d, selection: NSRange(location: 0, length: 0))
                == MDEdit(changes: [.init(NSRange(location: 0, length: 0), "x\n")], selection: NSRange(location: 1, length: 0)))
        #expect(MDTableEditing.edit(.typed("x"), d, selection: NSRange(location: d.length, length: 0))
                == MDEdit(changes: [.init(NSRange(location: d.length, length: 0), "\nx")], selection: NSRange(location: d.length + 2, length: 0)))
    }

    @Test func aRowBeingTypedTakesPipesAsCells() {
        // M5: under a finished header and delimiter, `| c` has fewer cells than the header: `|` is a new cell.
        let d = MarkdownDocument("| a | b |\n|---|---|\n| c \n")
        #expect(MDTableEditing.edit(.typed("|"), d, selection: NSRange(location: 25, length: 0)) == nil)
        // A full row escapes it.
        let full = MarkdownDocument("| a | b |\n|---|---|\n| c | d |\n")
        #expect(MDTableEditing.edit(.typed("|"), full, selection: NSRange(location: 23, length: 0))?.changes.first?.text == "\\|")
    }

    @Test func dictatedReplacedOrDroppedTextKeepsTheRow() {
        // M6: a line break or a pipe the keyboard rules did not see becomes the cell's.
        let d = MarkdownDocument("| a | b |\n|---|---|\n| c | d |\n")
        let caret = NSRange(location: 23, length: 0)
        #expect(MDTableEditing.cellReplacement(caret, "x\ny", d, selection: caret) == .replace("x<br>y"))
        #expect(MDTableEditing.cellReplacement(caret, "x|y", d, selection: caret) == .replace("x\\|y"))
        #expect(MDTableEditing.cellReplacement(caret, "xy", d, selection: caret) == .allow)
        // Across a pipe: refused.
        #expect(MDTableEditing.cellReplacement(NSRange(location: 23, length: 3), "z", d, selection: caret) == .refuse)
    }

    @Test func backslashesNextToAPipeKeepTheCells() {
        // M7: `|a|b|`, a backslash typed after `a` would escape the closing pipe: it is doubled.
        let d = MarkdownDocument("|a|b|\n|-|-|\n|1|2|\n")
        let afterA = NSRange(location: 2, length: 0)
        #expect(MDTableEditing.cellReplacement(afterA, "\\", d, selection: afterA) == .replace("\\\\"))
        // Backspace over an escaped pipe takes its backslash too; deleting that backslash alone is refused.
        let e = MarkdownDocument("|a\\|x|b|\n|-|-|\n|1|2|\n")
        #expect(MDTableEditing.edit(.backspace, e, selection: NSRange(location: 4, length: 0))
                == MDEdit(changes: [.init(NSRange(location: 2, length: 2), "")], selection: NSRange(location: 2, length: 0)))
        #expect(MDTableEditing.breaksGrid(NSRange(location: 2, length: 1), e, selection: NSRange(location: 5, length: 0)))
    }

    @Test func lineCommandsDoNothingInACell() {
        // L1: Cmd-L (task), Delete Line, Increase Indent and Comment would break the row.
        let d = MarkdownDocument("| a | b |\n|---|---|\n| c | d |\n")
        let caret = NSRange(location: 23, length: 0)
        for k in [MDKey.task, .deleteLine, .indentLines, .comment] {
            #expect(MDTableEditing.edit(k, d, selection: caret) == MDEdit(changes: [], selection: caret))
        }
    }

    // MARK: More edge cases

    static func cellCounts(_ doc: MarkdownDocument) -> [Int] {
        doc.blocks.lazy.compactMap { MDTableGrid($0, units: doc.units) }.first?.rows.map(\.cells.count) ?? []
    }

    @Test func otherRulesOverSeveralRowsKeepTheGrid() {
        // H-A and M-3: a pair, a wrap, Tab or Shift-Tab over a selection across rows or cells (a selection over the
        // delimiter row shows the source, where the note's rules are the user's). Whatever the note's rules make of
        // it, an edit `keepsGrids` lets through leaves every row and cell; Tab indenting the rows is refused.
        let text = "| a | b |\n|---|---|\n| c | d |\n| e | f |\n"
        let d = MarkdownDocument(text)
        let before = Self.cellCounts(d)
        let keys: [MDKey] = ["(", "[", "*", "_", "\"", "`", "=", "~", "x"].map { .typed($0) } + [.tab, .shiftTab, .shiftReturn]
        for sel in [NSRange(location: 22, length: 11), NSRange(location: 2, length: 4), NSRange(location: 22, length: 1),
                    NSRange(location: 26, length: 3), NSRange(location: 0, length: d.length)] {
            for k in keys {
                guard let e = MarkdownKeys.edit(k, d, selection: sel, rules: .note), MDTableEditing.keepsGrids(e, d, selection: sel)
                else { continue }
                var st = State(doc: d, sel: sel)
                st.apply(e)
                let whole = sel.length == d.length
                #expect(whole || Self.cellCounts(st.doc) == before, "\(k) over \(sel)")
            }
        }
        let rows = NSRange(location: 22, length: 11)
        if let tab = MarkdownKeys.edit(.tab, d, selection: rows, rules: .note), !tab.changes.isEmpty {
            #expect(!MDTableEditing.keepsGrids(tab, d, selection: rows))
        }
        // In one cell the pair is kept.
        let caret = NSRange(location: 23, length: 0)
        if let pair = MarkdownKeys.edit(.typed("("), d, selection: caret, rules: .note) {
            #expect(MDTableEditing.keepsGrids(pair, d, selection: caret))
        }
        // A table drawn as source (the caret on its delimiter row) is the note's rules' own.
        let onDelimiter = NSRange(location: 12, length: 0)
        let lines = MDEdit(changes: [.init(NSRange(location: 20, length: 0), "  ")], selection: onDelimiter)
        #expect(MDTableEditing.keepsGrids(lines, d, selection: onDelimiter))
        #expect(!MDTableEditing.keepsGrids(lines, d, selection: caret))
    }

    @Test func shiftReturnOverSeveralCellsDoesNothing() {
        // H-B: Shift-Return over `c | d`, or over `d |` up to the row's end, would replace a pipe with `<br>`.
        let d = MarkdownDocument("| a | b |\n|---|---|\n| c | d |\n")
        for s in [NSRange(location: 22, length: 5), NSRange(location: 26, length: 3)] {
            #expect(MDTableEditing.edit(.shiftReturn, d, selection: s) == MDEdit(changes: [], selection: s))
            #expect(MDTableEditing.edit(.paste("x"), d, selection: s) == MDEdit(changes: [], selection: s))
            #expect(MDTableEditing.edit(.typed("|"), d, selection: s) == MDEdit(changes: [], selection: s))
        }
        // In one cell it is the cell's `<br>`.
        #expect(MDTableEditing.edit(.shiftReturn, d, selection: NSRange(location: 22, length: 1))?.changes
                == [.init(NSRange(location: 22, length: 1), "<br>")])
    }

    @Test func aRowIsFullByItsCellsNotItsPipes() {
        // M-1: a body row without a trailing pipe under a header with one has all its cells: `|` is escaped.
        let d = MarkdownDocument("| a | b |\n|---|---|\n| c | d\n")
        #expect(MDTableEditing.edit(.typed("|"), d, selection: NSRange(location: 23, length: 0))?.changes.first?.text == "\\|")
        let g = try! #require(d.blocks.lazy.compactMap { MDTableGrid($0, units: d.units) }.first)
        #expect(g.rows.map { $0.cellCount(d.units) } == [2, 2])
        let e = MarkdownDocument("|a\\|x|b\n|-|-|\n")
        let h = try! #require(e.blocks.lazy.compactMap { MDTableGrid($0, units: e.units) }.first)
        #expect(h.rows[0].cellCount(e.units) == 2)
    }

    @Test func pastedOrDictatedTextAtTheFilesEdgesGetsItsOwnLine() {
        // M-2: before a table that starts the file and after one that ends it.
        let d = MarkdownDocument("| a |\n|---|\n| b |")
        let start = NSRange(location: 0, length: 0), end = NSRange(location: d.length, length: 0)
        #expect(MDTableEditing.edit(.paste("x"), d, selection: start)?.changes == [.init(start, "x\n")])
        #expect(MDTableEditing.edit(.paste("x"), d, selection: end)?.changes == [.init(end, "\nx")])
        #expect(MDTableEditing.cellReplacement(start, "x", d, selection: start) == .replace("x\n"))
        #expect(MDTableEditing.cellReplacement(end, "x", d, selection: end) == .replace("\nx"))
        #expect(MDTableEditing.cellReplacement(start, "x", d, selection: start, lineEnding: "\r\n") == .replace("x\r\n"))
    }

    @Test func onlyArrowKeysCrossCellsAndAStillCaretStays() {
        // L-1 and L-2: `| a  | b |`, a tap on the space after `a` lands on `a`; Right there goes to `b`.
        let d = MarkdownDocument("| a  | b |\n|---|---|\n| 1 | 2 |\n")
        #expect(MDTableEditing.snap(4, from: 3, d, byKey: false) == 3)
        #expect(MDTableEditing.snap(4, from: 3, d, byKey: true) == 7)
        #expect(MDTableEditing.snap(5, from: 5, d) == nil)
    }

    // MARK: Re-check of the third round

    @Test func theClosingPipeOfARowTypedByHandGoesInAsTyped() {
        // `| c | d` under a two-column header: `|` at its end closes the row; mid-row it is the cell's text.
        let d = MarkdownDocument("| a | b |\n|---|---|\n| c | d\n")
        let end = NSRange(location: 27, length: 0)
        #expect(MDTableEditing.edit(.typed("|"), d, selection: end) == nil)
        #expect(MDTableEditing.cellReplacement(end, "|", d, selection: end) == .allow)
        let spaced = MarkdownDocument("| a | b |\n|---|---|\n| c | d  \n")
        #expect(MDTableEditing.edit(.typed("|"), spaced, selection: end) == nil)
        // A row that already ends with a pipe escapes it.
        let closed = MarkdownDocument("| a | b |\n|---|---|\n| c | d |\n")
        #expect(MDTableEditing.edit(.typed("|"), closed, selection: end)?.changes.first?.text == "\\|")
    }

    @Test func aPasteAtTheFilesEdgesTakesTheNotesLineEndings() {
        let d = MarkdownDocument("| a |\r\n|---|\r\n| b |")
        let start = NSRange(location: 0, length: 0), end = NSRange(location: d.length, length: 0)
        #expect(MDTableEditing.edit(.paste("x\ny"), d, selection: start, lineEnding: "\r\n")?.changes
                == [.init(start, "x\r\ny\r\n")])
        // Text that already ends (or, at the end, starts) with a line break gets no second one.
        #expect(MDTableEditing.edit(.paste("x\n"), d, selection: start, lineEnding: "\r\n")?.changes == [.init(start, "x\r\n")])
        #expect(MDTableEditing.edit(.paste("\nx"), d, selection: end, lineEnding: "\r\n")?.changes == [.init(end, "\r\nx")])
        #expect(MDTableEditing.lineEndings("a\r\nb\rc\nd", "\n") == "a\nb\nc\nd")
    }

    @Test func editsFromOutsideATableKeepItsRows() {
        let text = "Above\n\n| a | b |\n|---|---|\n| c | d |\n\nBelow\n"
        let d = MarkdownDocument(text)
        let caret = NSRange(location: 0, length: 0)
        // Typing over a selection from a cell to the text below: refused; removing the blank line above or below: kept.
        #expect(MDTableEditing.cellReplacement(NSRange(location: 29, length: 10), "x", d, selection: NSRange(location: 29, length: 10))
                == .refuse)
        #expect(MDTableEditing.cellReplacement(NSRange(location: 6, length: 1), "", d, selection: caret) == .allow)
        #expect(MDTableEditing.cellReplacement(NSRange(location: 36, length: 1), "", d, selection: caret) == .allow)
        // Joining the line below onto the last row: refused.
        let tight = MarkdownDocument("| a | b |\n|---|---|\n| c | d |\nBelow\n")
        #expect(MDTableEditing.cellReplacement(NSRange(location: 29, length: 1), "", tight, selection: caret) == .refuse)
        // Text typed elsewhere: untouched.
        #expect(MDTableEditing.cellReplacement(NSRange(location: 3, length: 0), "x", d, selection: caret) == .allow)
    }

    @Test func pairsAndWrapsAtAnOpenEdgeOfATable() {
        // A last row without a trailing pipe, a header without a leading one: their open cells reach the table's edge.
        let d = MarkdownDocument("a | b\n--|--\nc | d")
        let end = NSRange(location: d.length, length: 0)
        let pair = MDEdit(changes: [.init(end, "()")], selection: NSRange(location: d.length + 1, length: 0))
        #expect(MDTableEditing.keepsGrids(pair, d, selection: end))
        let start = NSRange(location: 0, length: 0)
        let open = MDEdit(changes: [.init(start, "()")], selection: NSRange(location: 1, length: 0))
        #expect(MDTableEditing.keepsGrids(open, d, selection: start))
        // A wrap of `d`: its closer at the edge first, then its opener.
        let dSel = NSRange(location: d.length - 1, length: 1)
        let wrap = MDEdit(changes: [.init(end, "*"), .init(NSRange(location: d.length - 1, length: 0), "*")], selection: dSel)
        #expect(MDTableEditing.keepsGrids(wrap, d, selection: dSel))
    }

    @Test func aHeaderOnlyTableKeepsItsDelimiterRow() {
        let d = MarkdownDocument("| a | b |\n|---|---|\npara\n")
        let caret = NSRange(location: 22, length: 0)
        // Backspace at the start of `para` would join it onto the delimiter row.
        #expect(MDTableEditing.cellReplacement(NSRange(location: 19, length: 1), "", d, selection: caret) == .refuse)
        // Replacing inside the delimiter row while the grid is drawn.
        #expect(MDTableEditing.cellReplacement(NSRange(location: 12, length: 1), "x", d, selection: caret) == .refuse)
        #expect(MDTableEditing.cellReplacement(NSRange(location: 23, length: 0), "x", d, selection: caret) == .allow)
    }

    @Test func dictatedTextAtTheFilesStartTakesTheNotesLineEndings() {
        let d = MarkdownDocument("| a |\r\n|---|\r\n| b |")
        let start = NSRange(location: 0, length: 0)
        #expect(MDTableEditing.cellReplacement(start, "x\ny", d, selection: start, lineEnding: "\r\n") == .replace("x\r\ny\r\n"))
    }

    @Test func wordAndLineDeletesStopAtTheCellsTextStart() {
        // Option- and Cmd-Backspace (`markdownDelete`) in `| c | dd |`: back to `dd`'s start at most.
        let d = MarkdownDocument("| a | b |\n|---|---|\n| c | dd |\n")
        let caret = NSRange(location: 28, length: 0)
        #expect(MDTableEditing.deletionStart(20, end: 28, d, selection: caret) == 26)
        #expect(MDTableEditing.deletionStart(27, end: 28, d, selection: caret) == 27)
        // At the text's start: nothing to delete.
        #expect(MDTableEditing.deletionStart(20, end: 26, d, selection: NSRange(location: 26, length: 0)) == 26)
        #expect(MDTableEditing.deletionStart(0, end: 3, MarkdownDocument("text\n"), selection: NSRange(location: 3, length: 0)) == nil)
    }

    @Test func aHeaderOnlyTableTakesCommandsAndLetsTheCaretOut() {
        let text = "| a | b |\n|---|---|\npara\n"
        let d = MarkdownDocument(text)
        let caret = NSRange(location: 2, length: 0)
        func run(_ c: MDTableEditing.Command) -> String? {
            guard let e = MDTableEditing.command(c, d, selection: caret) else { return nil }
            var st = State(doc: d, sel: caret)
            st.apply(e)
            return String(decoding: st.doc.units, as: UTF16.self)
        }
        #expect(run(.rowAfter) == "| a | b |\n|---|---|\n|  |  |\npara\n")
        #expect(run(.alignLeft) == "| a | b |\n|:---|---|\npara\n")
        #expect(run(.colAfter) == "| a |  | b |\n|---| --- |---|\npara\n")
        // Down from the header onto the hidden delimiter row: the line below; Right from its last cell: the same.
        #expect(MDTableEditing.snap(12, from: 2, d) == 20)
        #expect(MDTableEditing.snap(8, from: 7, d, byKey: true) == 20)
        // From the line below, onto the header's end; at the end of the file, Down and Right stay in the header.
        #expect(MDTableEditing.snap(12, from: 21, d) == 7)
        let end = MarkdownDocument("| a | b |\n|---|---|")
        #expect(MDTableEditing.snap(12, from: 2, end) == 3)
        #expect(MDTableEditing.snap(8, from: 7, end, byKey: true) == 7)
    }

    @Test func commandsAndNewRowsInATableNestedInAListItem() {
        // Post-merge M1: a table indented by a tab under a list item is one only under the item; commands read the caret
        // in the edited note. L1: new rows keep the table's indent.
        let text = "- item\n\t| a | b |\n\t|---|---|\n\t| 1 | 2 |\n"
        let d = MarkdownDocument(text)
        let caret = NSRange(location: (text as NSString).range(of: "1").location, length: 0)
        func run(_ c: MDTableEditing.Command) -> (String, Int)? {
            guard let e = MDTableEditing.command(c, d, selection: caret) else { return nil }
            var st = State(doc: d, sel: caret)
            st.apply(e)
            return (String(decoding: st.doc.units, as: UTF16.self), st.sel.location)
        }
        let after = run(.rowAfter)
        #expect(after?.0 == "- item\n\t| a | b |\n\t|---|---|\n\t| 1 | 2 |\n\t|  |  |\n")
        #expect(after?.1 == 43)
        #expect(run(.rowBefore)?.0 == "- item\n\t| a | b |\n\t|---|---|\n\t|  |  |\n\t| 1 | 2 |\n")
        #expect(run(.colDelete)?.0 == "- item\n\t| b |\n\t|---|\n\t| 2 |\n")
        #expect(run(.rowDown) == nil)
        // Tab in the last cell: the new row is indented too.
        let last = NSRange(location: (text as NSString).range(of: "2").location, length: 0)
        let tab = MDTableEditing.edit(.tab, d, selection: last)
        #expect(tab?.changes.first?.text == "\n\t|  |  |")
    }

    @Test func deletingAColumnOfTwoWithoutOuterPipesKeepsATable() {
        // Post-merge L3: the one cell left gets pipes at both ends, or the lines would be a heading.
        let text = "a | b\n--- | ---\n1 | 2\n"
        let d = MarkdownDocument(text)
        let caret = NSRange(location: 4, length: 0)
        let e = MDTableEditing.command(.colDelete, d, selection: caret)
        var st = State(doc: d, sel: caret)
        if let e { st.apply(e) }
        #expect(String(decoding: st.doc.units, as: UTF16.self) == "|a |\n|--- |\n|1 |\n")
        #expect(st.grid?.rows.map(\.cells.count) == [1, 1])
    }

    @Test func lineBreaksDroppedAfterARowsClosingPipeKeepTheRows() {
        // Post-merge L4: outside every cell, a line break that would split the table is refused; plain text goes in.
        let text = "| a | b |\n|---|---|\n| 1 | 2 |\n| 3 | 4 |\n"
        let d = MarkdownDocument(text)
        let afterPipe = NSRange(location: 29, length: 0)
        #expect(MDTableEditing.cellReplacement(afterPipe, "x\ny", d, selection: afterPipe) == .refuse)
        #expect(MDTableEditing.cellReplacement(afterPipe, "x", d, selection: afterPipe) == .allow)
    }

    @Test func columnCommandsKeepTheIndentOfATableWithoutOuterPipes() {
        // The tab before a nested row without a leading pipe stays at the line's start.
        let text = "- item\n\ta | b\n\t--- | ---\n\t1 | 2\n"
        let d = MarkdownDocument(text)
        let caret = NSRange(location: (text as NSString).range(of: "a |").location, length: 0)
        func run(_ c: MDTableEditing.Command) -> String? {
            guard let e = MDTableEditing.command(c, d, selection: caret) else { return nil }
            var st = State(doc: d, sel: caret)
            st.apply(e)
            return String(decoding: st.doc.units, as: UTF16.self)
        }
        #expect(run(.colDelete) == "- item\n\t| b|\n\t| ---|\n\t| 2|\n")
        #expect(run(.colRight) == "- item\n\t b|a \n\t ---|--- \n\t 2|1 \n")
        #expect(run(.colBefore)?.hasPrefix("- item\n\t|  |a | b\n") == true)
    }

    @Test func pipesAddedByCommandsAreNeverSwallowed() {
        // A body row left with one cell ending in an open code span keeps its leading pipe, so it stays
        // a row; no trailing pipe goes into the code span.
        let d = MarkdownDocument("a | b\n--- | ---\n1 | `x\n")
        var st = State(doc: d, sel: NSRange(location: 0, length: 0))
        if let e = MDTableEditing.command(.colDelete, d, selection: st.sel) { st.apply(e) }
        #expect(String(decoding: st.doc.units, as: UTF16.self) == "| b|\n| ---|\n| `x\n")
        #expect(st.grid?.rows.count == 2)
        // A former last cell ending in a backslash moved to the middle would escape the pipe after it: nothing.
        let bs = MarkdownDocument("a | b\\\n--- | ---\n")
        #expect(MDTableEditing.command(.colAfter, bs, selection: NSRange(location: 4, length: 0)) == nil)
        // A multi-line paste after a row typed by hand stays refused (known limit; bytes kept).
        let t = MarkdownDocument("| a | b |\n|---|---|\n| 1 | 2 |\n| 3 | 4 |\n\nMore")
        let end = NSRange(location: 39, length: 0)
        #expect(MDTableEditing.cellReplacement(end, "| 7 | 8 |\n| 9 | 10 |", t, selection: end) == .refuse)
        #expect(RowCells.unescapedBackticks("a \\`b") == 0)
        #expect(RowCells.unescapedBackticks("`\u{301}x") == 1)
        // Second re-check: a delimiter row with a cell without a dash still takes column commands.
        let loose = MarkdownDocument("| a | b |\n| --- |  |\n| 1 | 2 |\n")
        #expect(MDTableEditing.command(.colAfter, loose, selection: NSRange(location: 2, length: 0)) != nil)
        let colB = NSRange(location: 6, length: 0)
        #expect(MDTableEditing.command(.colDelete, loose, selection: colB) != nil)
        #expect(MDTableEditing.command(.colCopy, loose, selection: colB) != nil)
    }
}
