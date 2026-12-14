import Foundation

/// A table's grid for Live Preview: its rows and cells in the source, and the column alignments from the
/// delimiter row. The editor measures each cell as styled and pads it (`kerns`) so the pipes, drawn as the grid's
/// lines, stand in columns. The characters stay the file's; cells are edited in place (`MDTableEditing`), and the
/// caret on the delimiter row shows the source.
public struct MDTableGrid: Equatable, Sendable {
    public enum Align: Equatable, Sendable { case left, center, right }

    public struct Row: Equatable, Sendable {
        /// The row's line without its terminator, absolute.
        public var line: NSRange
        /// The pipes, absolute.
        public var pipes: [Int]
        /// What lies between the pipes, absolute: before the first pipe when the row does not start with one, after the
        /// last when it does not end with one.
        public var cells: [NSRange]
        /// Whether the first cell has a pipe before it.
        public var leadingPipe: Bool
    }

    /// The header first, then the body rows (the delimiter row is not one).
    public var rows: [Row]
    /// The delimiter row's line without its terminator, absolute.
    public var delimiter: NSRange
    /// One per column the delimiter row names.
    public var aligns: [Align]

    /// The grid of a `.table` block; nil for any other block.
    public init?(_ block: MDBlock, units u: [UInt16]) {
        guard block.kind == .table else { return nil }
        let b = block.range.location
        var pipesByLine: [Int: [Int]] = [:]
        var delimiter: NSRange?
        for t in block.tokens {
            switch t.kind {
            case .tableDelimiterRow: delimiter = t.range.shifted(b)
            case .tablePipe:
                let p = t.range.location + b
                pipesByLine[Self.lineStart(u, p, floor: b), default: []].append(p)
            default: break
            }
        }
        guard let delimiter else { return nil }
        self.delimiter = delimiter
        aligns = Self.aligns(u, delimiter)
        var rows: [Row] = []
        var k = b
        let end = block.range.location + block.range.length
        while k < end {
            var e = k
            while e < end, !C.isLineEnd(u[e]) { e += 1 }
            if k != delimiter.location {
                let pipes = (pipesByLine[k] ?? []).sorted()
                rows.append(Self.splitRow(u, NSRange(location: k, length: e - k), pipes))
            }
            if e < end, u[e] == C.cr { e += 1 }
            if e < end, u[e] == C.lf { e += 1 }
            if e == k { break }
            k = e
        }
        self.rows = rows
    }

    private static func lineStart(_ u: [UInt16], _ p: Int, floor: Int) -> Int {
        var s = p
        while s > floor, !C.isLineEnd(u[s - 1]) { s -= 1 }
        return s
    }

    static func splitRow(_ u: [UInt16], _ line: NSRange, _ pipes: [Int]) -> Row {
        var cells: [NSRange] = []
        let lead = pipes.first.map { p in (line.location..<p).allSatisfy { C.isSpace(u[$0]) } } ?? false
        var start = line.location
        for (i, p) in pipes.enumerated() {
            if i > 0 || !lead { cells.append(NSRange(location: start, length: p - start)) }
            start = p + 1
        }
        let rest = NSRange(location: start, length: line.location + line.length - start)
        let trailing = pipes.last.map { _ in (start..<rest.location + rest.length).allSatisfy { C.isSpace(u[$0]) } } ?? false
        if !trailing { cells.append(rest) }
        return Row(line: line, pipes: pipes, cells: cells, leadingPipe: lead)
    }

    private static func aligns(_ u: [UInt16], _ r: NSRange) -> [Align] {
        var out: [Align] = []
        var cell: [UInt16] = []
        func flush() {
            let t = cell.drop { C.isSpace($0) }.reversed().drop { C.isSpace($0) }.reversed()
            guard t.contains(C.minus) else { cell.removeAll(); return }
            let l = t.first == C.colon, rr = t.last == C.colon
            out.append(l && rr ? .center : rr ? .right : .left)
            cell.removeAll()
        }
        for k in r.location..<(r.location + r.length) {
            if u[k] == C.pipe { flush() } else { cell.append(u[k]) }
        }
        flush()
        return out
    }

    /// Where the editor adds space (`.kern`, after the range's last character) so every cell takes its column's width:
    /// `widths[row][cell]` is each cell's width as styled. Left-aligned cells are padded after their text, right-aligned
    /// ones before it (on the pipe in front), centred ones half each. A cell without a pipe in front is padded after.
    /// `gutter` is added on both sides of every cell, inside the lines, so a cell written without spaces still has room.
    public func kerns(widths: [[Double]], units u: [UInt16], gutter: Double = 0) -> [(range: NSRange, kern: Double)] {
        var column: [Double] = []
        for w in widths {
            for (i, x) in w.enumerated() {
                if i < column.count { column[i] = max(column[i], x) } else { column.append(x) }
            }
        }
        var add: [Int: Double] = [:]
        for (r, row) in rows.enumerated() where r < widths.count {
            for (i, cell) in row.cells.enumerated() where i < widths[r].count {
                let pad = column[i] - widths[r][i]
                let align = i < aligns.count ? aligns[i] : .left
                let pipeBefore: Int? = cell.location > row.line.location && u[cell.location - 1] == C.pipe ? cell.location - 1 : nil
                var before = (align == .right ? pad : align == .center ? pad / 2 : 0) + gutter
                var after = pad - before + 2 * gutter
                if pipeBefore == nil { after += before; before = 0 }
                guard before + after > 0.01 else { continue }
                if before > 0, let p = pipeBefore { add[p, default: 0] += before }
                if after > 0 {
                    // After the cell's last character that is not a space (TextKit leaves a space's kern out); a cell
                    // of spaces or nothing has its pad on the pipe in front, or nowhere.
                    var last = cell.location + cell.length - 1
                    while last >= cell.location, C.isSpace(u[last]) { last -= 1 }
                    if last >= cell.location { add[last, default: 0] += after }
                    else if let p = pipeBefore { add[p, default: 0] += after }
                }
            }
        }
        return add.keys.sorted().map { k in
            // A surrogate pair takes the kern on both halves.
            if k > 0, (0xDC00...0xDFFF).contains(u[k]), (0xD800...0xDBFF).contains(u[k - 1]) {
                return (NSRange(location: k - 1, length: 2), add[k]!)
            }
            return (NSRange(location: k, length: 1), add[k]!)
        }
    }
}
