import Foundation

/// Editing a table cell by cell in Live Preview: Tab and Shift-Tab move between cells and add a row
/// after the last, Return adds a row below a body cell and goes down from the header, Shift-Return types `<br>`, a
/// typed `|` is stored as `\|`, Backspace at a cell's start does nothing, pasted lines become `<br>`, and the row and
/// column commands. The caret stays on a cell's text (`snap`).
///
/// An edit changes only the cell's text, plus what a new row or column needs; the rest of the table keeps its bytes.
public enum MDTableEditing {
    public enum Command: String, CaseIterable, Sendable {
        case rowBefore, rowAfter, rowUp, rowDown, rowCopy, rowDelete
        case colBefore, colAfter, colLeft, colRight, colCopy, colDelete
        case alignLeft, alignCenter, alignRight
    }

    /// The table under `location` and its grid, when it is drawn as a grid for `selection` (Live Preview, the caret
    /// not on its delimiter row).
    public static func table(_ doc: MarkdownDocument, at location: Int, selection: NSRange?) -> (block: MDBlock, grid: MDTableGrid)? {
        guard let i = doc.blockIndex(at: location) else { return nil }
        let block = doc.blocks[i]
        guard block.kind == .table, let grid = MDTableGrid(block, units: doc.units),
              let first = grid.rows.first, location >= first.line.location,
              location <= (grid.rows.last?.line.end ?? 0),
              !MarkdownStyler.tableShowsSource(block, selection: selection, mode: .livePreview) else { return nil }
        return (block, grid)
    }

    // MARK: Keys

    /// What `key` does in a cell of a grid table; nil when the selection is not in one, or the text view types it.
    public static func edit(_ key: MDKey, _ doc: MarkdownDocument, selection s: NSRange, lineEnding: String = "\n") -> MDEdit? {
        let u = doc.units
        let stay = MDEdit(changes: [], selection: s)
        // Line commands would break a grid table's rows: not where the selection touches one.
        var lineCommand = [MDKey.task, .deleteLine, .indentLines, .comment, .bulletList, .numberedList, .codeBlock,
                           .insertTable].contains(key)
        if case .heading = key { lineCommand = true }
        if lineCommand {
            return touchesGrid(doc, s) ? stay : nil
        }
        guard let (_, g) = table(doc, at: s.location, selection: s) else { return nil }
        // Before a table that starts the file, or after one that ends it: a typed character starts a line of its own.
        var edgeText: String?
        if case .typed(let t) = key { edgeText = t }
        if case .paste(let t) = key { edgeText = t }
        if s.length == 0, let raw = edgeText, !raw.isEmpty, !["\n", "\r", "\r\n"].contains(raw), g.inCell(s.location) == nil {
            let t = lineEndings(raw, lineEnding)
            let breaks: Set<Character> = ["\n", "\r", "\r\n"]
            if let first = g.rows.first, s.location == 0, first.line.location == 0 {
                let text = t.last.map(breaks.contains) == true ? t : t + lineEnding
                return MDEdit(changes: [.init(s, text)], selection: NSRange(location: t.utf16.count, length: 0))
            }
            if let last = g.rows.last, s.location == u.count, last.line.end == u.count {
                let text = t.first.map(breaks.contains) == true ? t : lineEnding + t
                return MDEdit(changes: [.init(s, text)], selection: NSRange(location: s.location + text.utf16.count, length: 0))
            }
        }
        // Anywhere between a cell's pipes; not before a row's leading pipe or after its trailing one.
        guard let here = g.inCell(s.location) else { return nil }
        // A selection across cells: the keys below act on one cell only.
        if s.length > 0, g.inCell(s.end).map({ $0 != here }) ?? true {
            // Keys that would replace the selection across cells (Shift-Return, a typed pipe, a paste) do nothing; the
            // others are judged with the rest of the note's rules (`keepsGrids`).
            switch key {
            case .shiftReturn, .paste: return stay
            case .typed(let t) where t == "|": return stay
            default: return nil
            }
        }
        let row = g.rows[here.row]
        switch key {
        case .tab:
            return move(g, u, from: here, forward: true, lineEnding: lineEnding)
        case .shiftTab:
            return move(g, u, from: here, forward: false, lineEnding: lineEnding) ?? stay
        case .returnKey:
            return returnKey(g, u, from: here, lineEnding: lineEnding)
        case .shiftReturn:
            switch cellReplacement(s, "<br>", doc, selection: s, lineEnding: lineEnding) {
            case .refuse: return stay
            case .replace(let cell): return insert(cell, s)
            case .allow: return insert("<br>", s)
            }
        case .backspace:
            guard s.length == 0 else { return nil }
            let p = s.location
            if p <= g.content(here, u).location { return stay }
            // An escaped pipe goes with its backslash, as the one character the cell shows.
            if u[p - 1] == C.pipe, backslashes(u, before: p - 1) % 2 == 1 {
                return MDEdit(changes: [.init(NSRange(location: p - 2, length: 2), "")], selection: NSRange(location: p - 2, length: 0))
            }
            if row.pipeCount(u, replacing: NSRange(location: p - 1, length: 1), with: []) == row.pipeCount(u) { return nil }
            // A backslash right before a pipe: an escaping one goes with the pipe; one of a doubled pair (the one
            // backslash the cell shows) goes with its partner, so the closing pipe stays a cell boundary.
            if u[p - 1] == C.backslash, p < u.count, u[p] == C.pipe {
                let r = backslashes(u, before: p) % 2 == 1 ? NSRange(location: p - 1, length: 2) : NSRange(location: p - 2, length: 2)
                return MDEdit(changes: [.init(r, "")], selection: NSRange(location: r.location, length: 0))
            }
            return stay
        case .typed(let t):
            switch t {
            case "\t": return move(g, u, from: here, forward: true, lineEnding: lineEnding)
            case "\n", "\r", "\r\n": return returnKey(g, u, from: here, lineEnding: lineEnding)
            case "|":
                // Escaped in a full row; a row still being typed takes it as a new cell; never one that would move
                // another pipe's meaning.
                switch cellReplacement(s, t, doc, selection: s) {
                case .refuse: return stay
                case .replace(let cell): return insert(cell, s)
                case .allow: return nil
                }
            default: return nil
            }
        case .paste(let text):
            switch cellReplacement(s, text, doc, selection: s) {
            case .refuse: return stay
            case .replace(let cell): return insert(cell, s)
            case .allow: return nil
            }
        default:
            return nil
        }
    }

    /// Whether an edit another rule makes (pairs, wraps, Shift-Return, Tab indenting lines) leaves every grid table's
    /// rows and cells as they were: each change stays between one cell's pipes and keeps every row's cell count, covers
    /// a whole table, or adds a line beside one. False: the key does nothing.
    public static func keepsGrids(_ e: MDEdit, _ doc: MarkdownDocument, selection: NSRange) -> Bool {
        guard doc.blocks.contains(where: { $0.kind == .table }) else { return true }
        var d = doc
        for c in e.changes {
            let u = d.units
            guard c.range.location >= 0, c.range.end <= u.count else { return false }
            let new = Array(c.text.utf16)
            // The text after the change, made once a grid table it meets is found.
            var after: MarkdownDocument?
            func next() -> MarkdownDocument {
                if let after { return after }
                var n = d
                n.replace(c.range, with: new)
                after = n
                return n
            }
            var i = d.blockIndex(at: max(0, c.range.location - 1)) ?? 0
            while i < d.blocks.count, d.blocks[i].range.location <= c.range.end {
                let block = d.blocks[i]
                i += 1
                guard block.kind == .table, !MarkdownStyler.tableShowsSource(block, selection: selection, mode: .livePreview),
                      let g = MDTableGrid(block, units: u), let first = g.rows.first, let last = g.rows.last else { continue }
                let span = g.span
                guard c.range.location <= span.end, c.range.end >= span.location else { continue }
                // The whole table replaced or removed.
                if c.range.location <= span.location, c.range.end >= span.end { continue }
                // At its edge (a line added before or after it, a blank line under it removed): its rows stay as they were.
                if c.range.end <= span.location || c.range.location >= span.end {
                    let start = span.location + (c.range.end <= span.location ? new.count - c.range.length : 0)
                    if sameRows(g, u, in: next(), at: start) { continue }
                }
                // Inside (an open first or last cell reaches the edge): between one cell's pipes, on one line, every row
                // keeping its cells.
                let lineBreak = { (x: UInt16) in x == C.lf || x == C.cr }
                let n = next()
                guard let a = g.inCell(c.range.location), let b = g.inCell(c.range.end), a == b,
                      !new.contains(where: lineBreak), let j = n.blockIndex(at: span.location),
                      let ng = MDTableGrid(n.blocks[j], units: n.units),
                      ng.rows.map(\.cells.count) == g.rows.map(\.cells.count) else { return false }
            }
            if let after { d = after } else { d.replace(c.range, with: new) }
        }
        return true
    }

    /// Where Option- or Cmd-Backspace from `end` back to `to` stops in a grid table's cell: at the cell's text start at
    /// the earliest (the cell's pipe stays). nil: `end` is not in a grid cell.
    public static func deletionStart(_ to: Int, end: Int, _ doc: MarkdownDocument, selection: NSRange) -> Int? {
        guard let (_, g) = table(doc, at: end, selection: selection), let h = g.inCell(end) else { return nil }
        return max(to, min(g.content(h, doc.units).location, end))
    }

    /// Whether `doc` holds, at `start`, a table whose rows are `g`'s, byte for byte.
    private static func sameRows(_ g: MDTableGrid, _ u: [UInt16], in doc: MarkdownDocument, at start: Int) -> Bool {
        guard let j = doc.blockIndex(at: start), let ng = MDTableGrid(doc.blocks[j], units: doc.units),
              ng.rows.count == g.rows.count, ng.rows.first?.line.location == start else { return false }
        return zip(g.rows, ng.rows).allSatisfy { o, n in
            u[o.line.location..<o.line.end].elementsEqual(doc.units[n.line.location..<n.line.end])
        } && u[g.delimiter.location..<g.delimiter.end].elementsEqual(doc.units[ng.delimiter.location..<ng.delimiter.end])
    }

    /// Whether the selection's lines meet a table drawn as a grid.
    static func touchesGrid(_ doc: MarkdownDocument, _ s: NSRange) -> Bool {
        guard let a = doc.blockIndex(at: s.location), let b = doc.blockIndex(at: s.end) else { return false }
        return (a...b).contains { i in
            let block = doc.blocks[i]
            return block.kind == .table && !MarkdownStyler.tableShowsSource(block, selection: s, mode: .livePreview)
        }
    }

    /// Pasted or typed text as one cell's: line breaks become `<br>`, a pipe is escaped (when `escapePipes`), and a
    /// backslash run that would escape the cell's closing pipe is doubled. `before`: the backslashes right before the
    /// insertion point.
    public static func cellText(_ text: String, before: Int = 0, nextIsPipe: Bool = false, escapePipes: Bool = true) -> String {
        var out = ""
        var run = before
        var skipLF = false
        for ch in text {
            if skipLF, ch == "\n" { skipLF = false; continue }
            skipLF = false
            switch ch {
            case "\r\n", "\n": out += "<br>"; run = 0
            case "\r": out += "<br>"; run = 0; skipLF = true
            case "|": out += escapePipes && run % 2 == 0 ? "\\|" : "|"; run = 0
            case "\\": out.append(ch); run += 1
            default: out.append(ch); run = 0
            }
        }
        if nextIsPipe, run % 2 == 1, !text.isEmpty { out += "\\" }
        return out
    }

    static func backslashes(_ u: [UInt16], before p: Int) -> Int {
        var k = p
        while k > 0, u[k - 1] == C.backslash { k -= 1 }
        return p - k
    }

    public enum CellChange: Equatable, Sendable {
        /// Not in a grid table's cell, or nothing to change: the text view makes it as is.
        case allow
        /// It would break the grid (a pipe, the delimiter row, a row's line break): not made.
        case refuse
        /// Made with this text instead (line breaks as `<br>`, pipes escaped).
        case replace(String)
    }

    /// What an edit the text view makes in a grid table (typed over a selection, dictated, replaced, dropped, cut)
    /// becomes: the rows keep their cells.
    public static func cellReplacement(_ range: NSRange, _ text: String, _ doc: MarkdownDocument, selection: NSRange,
                                       lineEnding: String = "\n") -> CellChange {
        let u = doc.units
        guard let (_, g) = table(doc, at: range.location, selection: selection), let first = g.rows.first,
              let last = g.rows.last, range.location >= g.span.location, range.end <= g.span.end else {
            // Reaching into a table from outside it: only what keeps its rows.
            return keepsGrids(MDEdit(changes: [.init(range, text)], selection: selection), doc, selection: selection) ? .allow : .refuse
        }
        // Before a table that starts the file, or after one that ends it: the text gets a line of its own.
        if range.length == 0, !text.isEmpty, g.inCell(range.location) == nil {
            let breaks: Set<Character> = ["\n", "\r", "\r\n"]
            let t = lineEndings(text, lineEnding)
            if range.location == 0, first.line.location == 0, let l = t.last, !breaks.contains(l) { return .replace(t + lineEnding) }
            if range.location == u.count, last.line.end == u.count, let f = t.first, !breaks.contains(f) { return .replace(lineEnding + t) }
        }
        if breaksGrid(range, doc, selection: selection) { return .refuse }
        guard let row = g.rows.first(where: { range.location >= $0.line.location && range.end <= $0.line.end }),
              g.inCell(range.location) != nil else {
            // Outside every cell (after a row's closing pipe, in a row's indent): text on the line goes in as typed (a row
            // typed by hand goes on there); line breaks only where the rows keep their cells.
            guard text.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "\r\n" }) else { return .allow }
            return keepsGrids(MDEdit(changes: [.init(range, text)], selection: selection), doc, selection: selection) ? .allow : .refuse
        }
        // A row with fewer cells than the delimiter row names is still being typed (counted at every unescaped pipe,
        // code spans included).
        let full = row.cellCount(u) >= g.aligns.count
        // The closing pipe of a row typed by hand (`| c | d`, nothing but spaces after the caret): it goes in as typed.
        if text == "|", range.length == 0, full, !row.endsWithPipe(u),
           u[range.end..<row.line.end].allSatisfy({ C.isSpace($0) }) { return .allow }
        let nextIsPipe = range.end < u.count && u[range.end] == C.pipe
        let cell = cellText(text, before: backslashes(u, before: range.location), nextIsPipe: nextIsPipe, escapePipes: full)
        let after = row.pipeCount(u, replacing: range, with: Array(cell.utf16))
        // A full row keeps its cells; a row being typed may only gain them.
        if full ? after != row.pipeCount(u) : after < row.pipeCount(u) { return .refuse }
        return cell == text ? .allow : .replace(cell)
    }

    /// `t` with every line break as the note's.
    static func lineEndings(_ t: String, _ lineEnding: String) -> String {
        var out = ""
        var cr = false
        for x in t.unicodeScalars {
            if x == "\r" { out += lineEnding; cr = true; continue }
            if x == "\n" { if !cr { out += lineEnding }; cr = false; continue }
            cr = false
            out.unicodeScalars.append(x)
        }
        return out
    }

    private static func insert(_ text: String, _ s: NSRange) -> MDEdit {
        MDEdit(changes: [.init(s, text)], selection: NSRange(location: s.location + text.utf16.count, length: 0))
    }

    /// Tab and Shift-Tab: the next or previous cell, its text selected; Tab in the last cell adds a row.
    private static func move(_ g: MDTableGrid, _ u: [UInt16], from h: (row: Int, col: Int), forward: Bool,
                             lineEnding: String) -> MDEdit? {
        let cols = g.columns
        if forward {
            if h.col + 1 < g.cellCount(h.row) { return select(g, u, (h.row, h.col + 1)) }
            if h.row + 1 < g.rows.count { return select(g, u, (h.row + 1, 0)) }
            return newRow(g, u, after: h.row, col: 0, cols: cols, lineEnding: lineEnding)
        }
        if h.col > 0 { return select(g, u, (h.row, min(h.col - 1, g.cellCount(h.row) - 1))) }
        if h.row > 0 { return select(g, u, (h.row - 1, g.cellCount(h.row - 1) - 1)) }
        return nil
    }

    private static func select(_ g: MDTableGrid, _ u: [UInt16], _ at: (Int, Int)) -> MDEdit {
        MDEdit(changes: [], selection: g.content(at, u))
    }

    /// Return: a body cell adds an empty row below and goes to the same column in it; the header goes down a row.
    private static func returnKey(_ g: MDTableGrid, _ u: [UInt16], from h: (row: Int, col: Int), lineEnding: String) -> MDEdit? {
        if h.row == 0, g.rows.count > 1 { return select(g, u, (1, min(h.col, g.cellCount(1) - 1))) }
        return newRow(g, u, after: h.row, col: h.col, cols: g.columns, lineEnding: lineEnding)
    }

    /// An empty row after `row` (after the delimiter row for the header), the caret in column `col` of it. It starts as
    /// far in as that row (a table nested in a list item stays in it).
    private static func newRow(_ g: MDTableGrid, _ u: [UInt16], after row: Int, col: Int, cols: Int, lineEnding: String) -> MDEdit {
        let at = row == 0 ? g.delimiter.end : g.rows[row].line.end
        let (text, starts) = g.emptyRow(cols, indent: g.indent(row, u))
        let rowStart = at + lineEnding.utf16.count
        let caret = rowStart + starts[min(col, starts.count - 1)]
        return MDEdit(changes: [.init(NSRange(location: at, length: 0), lineEnding + text)], selection: NSRange(location: caret, length: 0))
    }

    // MARK: Caret

    /// Where the caret goes when it lands at `p` in a grid table, coming from `old`: onto the cell's text (not its
    /// padding, a pipe or the hidden delimiter row). Left at a cell's start goes to the previous cell's end, Right at a
    /// cell's end to the next cell's start. Nil: it stays.
    /// `byKey`: the move was an arrow key (only then does Left or Right cross into the next cell); nil judges it by
    /// distance (one character).
    public static func snap(_ p: Int, from old: Int?, _ doc: MarkdownDocument, byKey: Bool? = nil) -> Int? {
        let u = doc.units
        guard let i = doc.blockIndex(at: p), doc.blocks[i].kind == .table,
              let g = MDTableGrid(doc.blocks[i], units: u), let first = g.rows.first, let last = g.rows.last,
              p >= first.line.location, p <= g.span.end else { return nil }
        let oldHere = old.flatMap { o in o >= first.line.location && o <= last.line.end ? g.locate(o) : nil }
        // The line after the table (over its line break), nil when the table ends the file.
        func below() -> Int? {
            var e = g.span.end
            if e < u.count, u[e] == C.cr { e += 1 }
            if e < u.count, u[e] == C.lf { e += 1 }
            return e > g.span.end ? e : nil
        }
        if p >= g.delimiter.location, p <= g.delimiter.end {
            // Only passing through it (Up or Down from a row); typing a table by hand stays on it.
            guard let o = old, !(o >= g.delimiter.location && o <= g.delimiter.end) else { return nil }
            // A table without body rows: from below, onto its header's end; down from the header, the line below it
            // (the header's cell when the table ends the file).
            if g.rows.count == 1, o > g.span.end { return g.content((0, max(0, g.cellCount(0) - 1)), u).end }
            guard let oh = oldHere else { return nil }
            if g.rows.count == 1, oh.row == 0, o < p { return below() ?? g.content((0, min(oh.col, g.cellCount(0) - 1)), u).end }
            let target = oh.row == 0 ? (g.rows.count > 1 ? 1 : 0) : 0
            return g.content((target, min(oh.col, g.cellCount(target) - 1)), u).location
        }
        // Before a table that starts the file and after one that ends it: places to type outside it.
        if p == 0 || p == u.count || old == p { return nil }
        guard let h = g.locate(p) else { return nil }
        let c = g.content(h, u)
        if p >= c.location, p <= c.end { return nil }
        // An arrow key moves one character (two for a surrogate pair); a tap or a drag lands anywhere.
        let step = byKey ?? (old.map { abs($0 - p) <= 2 } ?? false)
        if p > c.end {
            if step, let o = old, let oh = oldHere, oh == h, o < p, o >= c.end {
                // Right from a cell's text end (or from spaces typed after it): the next cell's start, or out of the
                // table below it.
                if let next = g.neighbour(oh, forward: true) { return g.content(next, u).location }
                return below() ?? (g.span.end == u.count && g.rows.count > 1 ? u.count : c.end)
            }
            return c.end
        }
        if step, let o = old, let oh = oldHere, oh == h, o > p, o <= c.location {
            // Left from a cell's start: the previous cell's end, or out of the table above it.
            if let prev = g.neighbour(oh, forward: false) { return g.content(prev, u).end }
            let a = first.line.location
            if a >= 2, u[a - 2] == C.cr, u[a - 1] == C.lf { return a - 2 }
            return a > 0 ? a - 1 : 0
        }
        return c.location
    }

    /// Whether an edit of `range` (typing over it, deleting it, pasting over it) would break the grid table it is in:
    /// it covers a pipe between cells, part of the delimiter row, or a row's line break. Edits that reach outside the
    /// table are not judged here.
    public static func breaksGrid(_ range: NSRange, _ doc: MarkdownDocument, selection: NSRange) -> Bool {
        guard range.length > 0, let (_, g) = table(doc, at: range.location, selection: selection),
              range.location >= g.span.location, range.end <= g.span.end else { return false }
        // Starting on the delimiter row or a line break: the grid's own structure.
        guard let row = g.rows.first(where: { range.location >= $0.line.location && range.location < $0.line.end })
        else { return true }
        if range.end > row.line.end { return true }
        return row.pipes.contains { $0 >= range.location && $0 < range.end }
            || row.pipeCount(doc.units, replacing: range, with: []) != row.pipeCount(doc.units)
    }

    // MARK: Commands

    /// A row or column command at the selection: one change over the table's lines in which only the moved, added or
    /// removed cells (and the delimiter row's cell for alignment) differ; the caret in the command's target cell.
    public static func command(_ command: Command, _ doc: MarkdownDocument, selection s: NSRange, lineEnding: String = "\n") -> MDEdit? {
        guard let (_, g) = table(doc, at: s.location, selection: s), let h = g.locate(s.location) else { return nil }
        let u = doc.units
        func text(_ r: NSRange) -> String { String(decoding: u[r.location..<r.end], as: UTF16.self) }
        // Lines in order: header, delimiter, body rows; the line breaks between them as written.
        let header = g.rows[0]
        let spans = [header.line, g.delimiter] + g.rows.dropFirst().map(\.line)
        var lines = spans.map(text)
        var breaks: [String] = []
        for k in 0..<(spans.count - 1) { breaks.append(text(NSRange(location: spans[k].end, length: spans[k + 1].location - spans[k].end))) }
        func lineIndex(_ row: Int) -> Int { row == 0 ? 0 : row + 1 }
        let emptyRow = g.emptyRow(g.columns, indent: g.indent(h.row, u)).text
        var target = h
        var keepOffset = false
        /// Column commands: each line's cell count as the command meant it, by line (header, delimiter, body rows).
        var expected: [Int: Int] = [:]

        func cells(_ k: Int) -> RowCells {
            let span = spans[k]
            if k == 1 { return RowCells(g.delimiterRow(u), in: span, u) }
            return RowCells(g.rows[k == 0 ? 0 : k - 1], in: span, u)
        }

        switch command {
        case .rowBefore:
            guard h.row > 0 else { return nil }
            lines.insert(emptyRow, at: lineIndex(h.row))
            breaks.insert(lineEnding, at: lineIndex(h.row) - 1)
        case .rowAfter:
            let k = lineIndex(h.row) + (h.row == 0 ? 1 : 0)
            lines.insert(emptyRow, at: k + 1)
            breaks.insert(lineEnding, at: k)
            target = (h.row + 1, h.col)
        case .rowUp:
            guard h.row > 0 else { return nil }
            lines.swapAt(lineIndex(h.row), lineIndex(h.row - 1))
            target = (h.row - 1, h.col)
        case .rowDown:
            guard h.row + 1 < g.rows.count else { return nil }
            lines.swapAt(lineIndex(h.row), lineIndex(h.row + 1))
            target = (h.row + 1, h.col)
        case .rowCopy:
            guard h.row > 0 else { return nil }
            lines.insert(lines[lineIndex(h.row)], at: lineIndex(h.row) + 1)
            breaks.insert(lineEnding, at: lineIndex(h.row))
            target = (h.row + 1, h.col)
        case .rowDelete:
            guard h.row > 0 else { return nil }
            let k = lineIndex(h.row)
            lines.remove(at: k)
            breaks.remove(at: k - 1)
            target = (min(h.row, g.rows.count - 2), h.col)
        case .colBefore, .colAfter, .colLeft, .colRight, .colCopy, .colDelete:
            let c = h.col
            if command == .colDelete, g.columns <= 1 { return nil }
            if command == .colLeft, c == 0 { return nil }
            if command == .colRight, c + 1 >= g.columns { return nil }
            for k in lines.indices {
                var row = cells(k)
                defer { expected[k] = row.cells.count }
                let blank = k == 1 ? " --- " : "  "
                switch command {
                case .colBefore: if c <= row.cells.count { row.cells.insert(blank, at: c) }
                case .colAfter: if c + 1 <= row.cells.count { row.cells.insert(blank, at: c + 1) }
                case .colLeft: if c < row.cells.count { row.cells.swapAt(c - 1, c) }
                case .colRight: if c + 1 < row.cells.count { row.cells.swapAt(c, c + 1) }
                case .colCopy: if c < row.cells.count { row.cells.insert(row.cells[c], at: c + 1) }
                default: if c < row.cells.count, row.cells.count > 1 { row.cells.remove(at: c) }
                }
                lines[k] = row.text
            }
            switch command {
            case .colAfter, .colRight, .colCopy: target = (h.row, c + 1)
            case .colLeft: target = (h.row, c - 1)
            case .colDelete: target = (h.row, min(c, g.columns - 2))
            default: target = (h.row, c)
            }
        case .alignLeft, .alignCenter, .alignRight:
            var row = cells(1)
            guard h.col < row.cells.count else { return nil }
            let raw = row.cells[h.col]
            let lead = String(raw.prefix { $0 == " " || $0 == "\t" })
            let trail = String(raw.reversed().prefix { $0 == " " || $0 == "\t" }.reversed())
            let dashes = String(repeating: "-", count: max(1, raw.filter { $0 == "-" }.count))
            let core = command == .alignLeft ? ":" + dashes : command == .alignRight ? dashes + ":" : ":" + dashes + ":"
            row.cells[h.col] = lead + core + trail
            lines[1] = row.text
            keepOffset = true
        }
        var newText = lines[0]
        for k in 1..<lines.count { newText += breaks[k - 1] + lines[k] }
        let start = header.line.location
        let span = g.span
        // The caret: the target cell of the new table, at its start (or where it was in it, for alignment). Read in the
        // edited note, not the table's text alone: an indented table is a table only under the line above it.
        var newDoc = doc
        newDoc.replace(span, with: Array(newText.utf16))
        guard let j = newDoc.blockIndex(at: start), newDoc.blocks[j].kind == .table,
              let ng = MDTableGrid(newDoc.blocks[j], units: newDoc.units), !ng.rows.isEmpty else { return nil }
        // A column command whose pipes came out escaped or inside a code span would change other cells: nothing.
        if !expected.isEmpty {
            // The delimiter row holds only pipes, dashes, colons and spaces: nothing in it can escape or swallow a pipe.
            guard ng.rows.count == g.rows.count else { return nil }
            for (r, nr) in ng.rows.enumerated() where nr.cells.count != expected[r == 0 ? 0 : r + 1] { return nil }
        }
        let row = min(target.row, ng.rows.count - 1)
        let cell = (row, max(0, min(target.col, ng.cellCount(row) - 1)))
        let content = ng.content(cell, newDoc.units)
        var caret = content.location
        if keepOffset { caret = min(content.end, caret + max(0, s.location - g.content(h, u).location)) }
        return MDEdit(changes: [.init(span, newText)], selection: NSRange(location: caret, length: 0))
    }
}

/// A row's text split at its pipes: what is before the first cell (the leading pipe), the cells as written, and what
/// is after the last (the trailing pipe). Joined back with `|`, it is the row as written.
struct RowCells {
    var prefix: String
    var cells: [String]
    var suffix: String
    /// Cells as written, before a command changed them.
    private var written = 0

    init(_ row: MDTableGrid.Row, in line: NSRange, _ u: [UInt16]) {
        func text(_ a: Int, _ b: Int) -> String { String(decoding: u[a..<b], as: UTF16.self) }
        guard let first = row.cells.first, let last = row.cells.last else {
            prefix = text(line.location, line.end)
            cells = []
            suffix = ""
            return
        }
        prefix = text(line.location, first.location)
        cells = row.cells.map { text($0.location, $0.end) }
        suffix = text(last.end, line.end)
        written = cells.count
        // Without a leading pipe the row's indent is in its first cell: it belongs before the row, so it stays at the
        // line's start when columns move and before a pipe a command adds.
        if !prefix.contains("|"), let f = cells.first {
            let lead = String(f.prefix { $0 == " " || $0 == "\t" })
            if !lead.isEmpty, lead.count < f.count || cells.count > 1 {
                prefix += lead
                cells[0] = String(f.dropFirst(lead.count))
            }
        }
    }

    /// Backticks not escaped by an odd run of backslashes before them.
    static func unescapedBackticks(_ s: String) -> Int {
        // By UTF-16 unit, as the parser counts: a backtick with a combining mark is still a backtick.
        var n = 0, slashes = 0
        for ch in s.utf16 {
            if ch == C.backslash { slashes += 1; continue }
            if ch == C.backtick, slashes % 2 == 0 { n += 1 }
            slashes = 0
        }
        return n
    }

    /// The row; an empty cell at an end without a pipe gets one, or it would not be a cell, and so does a row of one
    /// cell left by a command (without a pipe it is no table row).
    var text: String {
        let blank = { (s: String) in s.allSatisfy { $0 == " " || $0 == "\t" } }
        var pre = prefix, suf = suffix
        let one = cells.count == 1 && written > 1
        // A trailing pipe added after a backslash would be escaped, and one after an open code span taken into it.
        let closes = cells.last.map { c in
            c.utf16.reversed().prefix { $0 == C.backslash }.count % 2 == 0 && Self.unescapedBackticks(c) % 2 == 0
        } ?? true
        if let f = cells.first, blank(f) || one, !pre.contains("|") { pre += "|" }
        if let l = cells.last, blank(l) || one, closes, !suf.contains("|") { suf = "|" + suf }
        return pre + cells.joined(separator: "|") + suf
    }
}

extension MDTableGrid {
    /// The header's cell count.
    public var columns: Int { rows.first?.cells.count ?? 0 }

    func cellCount(_ row: Int) -> Int { max(1, rows[row].cells.count) }

    /// The row and column `p` is in. A position on a pipe belongs to the cell before it; before the first pipe, to the
    /// first cell; after the last, to the last.
    public func locate(_ p: Int) -> (row: Int, col: Int)? {
        for (r, row) in rows.enumerated() where p >= row.line.location && p <= row.line.end {
            if let c = row.cells.firstIndex(where: { p >= $0.location && p <= $0.end }) { return (r, c) }
            guard !row.cells.isEmpty else { return (r, 0) }
            return (r, p < row.cells[0].location ? 0 : row.cells.count - 1)
        }
        return nil
    }

    /// A cell's text without the spaces around it; an empty cell's is a place one space in.
    public func content(_ at: (row: Int, col: Int), _ u: [UInt16]) -> NSRange {
        let row = rows[at.row]
        guard at.col < row.cells.count else {
            return NSRange(location: row.line.end, length: 0)
        }
        let cell = row.cells[at.col]
        var a = cell.location, b = cell.end
        while a < b, C.isSpace(u[a]) { a += 1 }
        while b > a, C.isSpace(u[b - 1]) { b -= 1 }
        if a == b { return NSRange(location: min(cell.location + 1, cell.end), length: 0) }
        return NSRange(location: a, length: b - a)
    }

    /// The cell after or before, across rows; nil past the table's ends.
    func neighbour(_ h: (row: Int, col: Int), forward: Bool) -> (row: Int, col: Int)? {
        if forward {
            if h.col + 1 < cellCount(h.row) { return (h.row, h.col + 1) }
            return h.row + 1 < rows.count ? (h.row + 1, 0) : nil
        }
        if h.col > 0 { return (h.row, h.col - 1) }
        return h.row > 0 ? (h.row - 1, cellCount(h.row - 1) - 1) : nil
    }

    /// The spaces and tabs `row`'s line starts with.
    func indent(_ row: Int, _ u: [UInt16]) -> String {
        let line = rows[row].line
        var e = line.location
        while e < line.end, u[e] == C.space || u[e] == C.tab { e += 1 }
        return String(decoding: u[line.location..<e], as: UTF16.self)
    }

    /// An empty row of `cols` cells, with where each cell's caret goes in it. Pipes at both ends, whatever the header
    /// has: without them an empty cell at an end would not be a cell.
    func emptyRow(_ cols: Int, indent: String = "") -> (text: String, starts: [Int]) {
        var text = indent + "|"
        var starts: [Int] = []
        for _ in 0..<max(1, cols) {
            starts.append(text.utf16.count + 1)
            text += "  |"
        }
        return (text, starts)
    }

    /// The row and column when `p` is between a cell's pipes (its padding included); nil before a row's leading pipe,
    /// after its trailing one, or off the rows.
    public func inCell(_ p: Int) -> (row: Int, col: Int)? {
        guard let h = locate(p), h.col < rows[h.row].cells.count else { return nil }
        let cell = rows[h.row].cells[h.col]
        return p >= cell.location && p <= cell.end ? h : nil
    }

    /// The delimiter row split as a row.
    func delimiterRow(_ u: [UInt16]) -> Row {
        let pipes = (delimiter.location..<delimiter.end).filter { u[$0] == C.pipe }
        return Self.splitRow(u, delimiter, pipes)
    }
}

extension MDTableGrid {
    /// The table's lines, header to last row (the delimiter row for a table with no body rows).
    var span: NSRange {
        let start = rows.first?.line.location ?? delimiter.location
        return NSRange(location: start, length: max(rows.last?.line.end ?? 0, delimiter.end) - start)
    }
}

extension MDTableGrid.Row {
    /// Whether the row's last character other than a space is an unescaped pipe.
    func endsWithPipe(_ u: [UInt16]) -> Bool {
        var k = line.end - 1
        while k >= line.location, C.isSpace(u[k]) { k -= 1 }
        guard k >= line.location, u[k] == C.pipe else { return false }
        var run = 0
        var b = k - 1
        while b >= line.location, u[b] == C.backslash { run += 1; b -= 1 }
        return run % 2 == 0
    }

    /// The row's cells counted from its unescaped pipes (code spans included, as GitHub's tables count them), without
    /// the pipes at its ends.
    func cellCount(_ u: [UInt16]) -> Int {
        let t = Array(u[line.location..<line.end])
        var pipes: [Int] = []
        var run = 0
        for (k, c) in t.enumerated() {
            if c == C.backslash { run += 1; continue }
            if c == C.pipe, run % 2 == 0 { pipes.append(k) }
            run = 0
        }
        guard let f = pipes.first, let l = pipes.last else { return t.allSatisfy { C.isSpace($0) } ? 0 : 1 }
        let lead = t[..<f].allSatisfy { C.isSpace($0) }
        let trail = t[(l + 1)...].allSatisfy { C.isSpace($0) }
        return pipes.count + 1 - (lead ? 1 : 0) - (trail ? 1 : 0)
    }

    /// The row's cell boundaries: pipes not escaped by an odd run of backslashes, in its text or in its text with
    /// `range` (absolute, inside the row) replaced by `new`.
    func pipeCount(_ u: [UInt16], replacing range: NSRange? = nil, with new: [UInt16] = []) -> Int {
        var t = Array(u[line.location..<line.end])
        if let range, range.location >= line.location, range.end <= line.end {
            t.replaceSubrange((range.location - line.location)..<(range.end - line.location), with: new)
        }
        var n = 0, run = 0
        for c in t {
            if c == C.backslash { run += 1; continue }
            if c == C.pipe, run % 2 == 0 { n += 1 }
            run = 0
        }
        return n
    }
}
