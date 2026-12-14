import Foundation
import CoreGraphics
import CoreText

/// Live Preview grid tables wider than the column wrap to fit it, rather than scrolling
/// sideways: columns shrink (in proportion to what their text needs, never below a minimum) and cell text wraps, so
/// rows grow taller. The row's own characters stay in the text, hidden; a `Row` lays each cell's text out and maps
/// between characters and points, and the editor draws the cells and places the caret, the selection and taps from it.
/// The text container stays simple (typing stays fast in a long note).
///
/// Coordinates are the row's own: x from the column's left edge, y from the top of the row's line box.
public enum MDTableWrap {
    /// Space inside a cell on each side, on top of the source's own spaces (the grid's 4 pt).
    public static let gutter: CGFloat = 4
    /// Space above and below a row's text.
    public static let rowPadding: CGFloat = 4
    /// The narrowest a column gets while its text needs more (a column whose text is narrower keeps its width).
    public static let minimumColumn: CGFloat = 56

    /// Column widths that fill `available`: each column in proportion to `natural` (what its widest cell needs on one
    /// line), none below `min(natural, minimum)` while the columns together allow it. `natural` as is when it fits.
    public static func columnWidths(natural n: [CGFloat], available: CGFloat, minimum: CGFloat = minimumColumn) -> [CGFloat] {
        let total = n.reduce(0, +)
        guard !n.isEmpty, total > available, available > 0 else { return n }
        let floorWidth = min(minimum, available / CGFloat(n.count))
        func floor(_ i: Int) -> CGFloat { min(n[i], floorWidth) }
        var pinned = Set<Int>()
        while true {
            let free = n.indices.filter { !pinned.contains($0) }
            let rest = available - pinned.reduce(0) { $0 + floor($1) }
            let restNatural = free.reduce(0) { $0 + n[$1] }
            let short = free.filter { restNatural <= 0 || rest * n[$0] / restNatural < floor($0) }
            if short.isEmpty || free.count == short.count {
                return n.indices.map { i in
                    if pinned.contains(i) || restNatural <= 0 { return floor(i) }
                    if free.count == short.count { return floor(i) }
                    return rest * n[i] / restNatural
                }
            }
            pinned.formUnion(short)
        }
    }

    public enum Align: Sendable { case left, center, right }

    /// One laid-out line of a cell.
    public struct Line: @unchecked Sendable {
        public let line: CTLine
        /// Row-local character range of the line (the line's characters in the row's text).
        public let range: NSRange
        /// Where the line's pen starts, x from the column's left edge; its baseline y from the row's top.
        public let origin: CGPoint
        public let ascent: CGFloat
        public let descent: CGFloat
        /// The line ends in the space (or tab) it wrapped at: a tap past its end lands before that space, on this line.
        /// A line broken inside a word has no such character; a tap past its end lands at its end.
        public var wrapsAtSpace = false
        /// The line box: from `top` to `bottom`, row coordinates.
        public var top: CGFloat { origin.y - ascent }
        public var bottom: CGFloat { origin.y + descent }
        public var end: Int { range.location + range.length }
    }

    public struct Cell: @unchecked Sendable {
        /// Row-local character range (between the pipes).
        public let range: NSRange
        /// The cell's text without the spaces around it, row-local: what is laid out (a caret in those spaces sits at
        /// the text's start or end).
        public let content: NSRange
        /// The cell's box: from `x` (the line in front of it) for `width`.
        public let x: CGFloat
        public let width: CGFloat
        public let lines: [Line]
        public var end: Int { range.location + range.length }
    }

    /// A grid row laid out to fit the column. A class: it rides on the row's characters as an attribute value.
    public final class Row: @unchecked Sendable {
        public let cells: [Cell]
        /// The row's line box height.
        public let height: CGFloat
        /// Column boundaries, x from the column's left edge: the lines the grid draws (outer edges included).
        public let bars: [CGFloat]
        public let header: Bool
        /// Row-local length of the row's text (its line, without the line break).
        public let length: Int
        /// A row of a table shown as cards (`stacked`): a body row is a card of "header: value" lines, the header row
        /// the column names in a flow. `bars` holds the card's left and right edges then.
        public let stacked: Bool
        /// Text drawn but not part of the row's characters: a card's header names, the dots between the header row's
        /// names. Their ranges are empty.
        public let labels: [Line]
        /// A card's height without the gap below it (the whole row's height for the header row).
        public let cardHeight: CGFloat

        init(cells: [Cell], height: CGFloat, bars: [CGFloat], header: Bool, length: Int, stacked: Bool = false,
             labels: [Line] = [], cardHeight: CGFloat? = nil) {
            self.cells = cells
            self.height = height
            self.bars = bars
            self.header = header
            self.length = length
            self.stacked = stacked
            self.labels = labels
            self.cardHeight = cardHeight ?? height
        }

        /// The cell a caret at `index` belongs to: the one holding it, else the nearest (a pipe belongs to the cell
        /// before it, the row's leading pipe to the first cell).
        func cellIndex(for index: Int) -> Int? {
            guard !cells.isEmpty else { return nil }
            if let i = cells.firstIndex(where: { index >= $0.range.location && index <= $0.end }) { return i }
            if index < cells[0].range.location { return 0 }
            return cells.lastIndex { $0.end <= index } ?? cells.count - 1
        }

        /// The caret before row-local character `index`: x, and its line's top and bottom.
        public func caret(at index: Int) -> CGRect? {
            guard let ci = cellIndex(for: index) else { return nil }
            let cell = cells[ci]
            let i = min(max(index, cell.content.location), cell.content.location + cell.content.length)
            guard !cell.lines.isEmpty else { return nil }
            // At a wrap the caret goes to the start of the next line, except at the cell's end.
            let line = cell.lines.first { i >= $0.range.location && i < $0.end } ?? (i <= cell.lines[0].range.location ? cell.lines[0] : cell.lines[cell.lines.count - 1])
            let x = line.origin.x + CTLineGetOffsetForStringIndex(line.line, i - line.range.location + lineStringStart(line), nil)
            return CGRect(x: x, y: line.top, width: 0, height: line.bottom - line.top)
        }

        /// The row-local character nearest `point`.
        public func index(at point: CGPoint) -> Int {
            guard !cells.isEmpty else { return 0 }
            let cell: Cell, line: Line
            if stacked {
                // Cards: the line nearest in y (a tap on a header name lands in the value beside it), then in x.
                var best: (cell: Cell, line: Line, dy: CGFloat, dx: CGFloat)?
                for c in cells {
                    for l in c.lines {
                        let w = CGFloat(CTLineGetTypographicBounds(l.line, nil, nil, nil))
                        let dy = distance(point.y, l.top, l.bottom), dx = distance(point.x, l.origin.x, l.origin.x + w)
                        if best == nil || dy < best!.dy || (dy == best!.dy && dx < best!.dx) { best = (c, l, dy, dx) }
                    }
                }
                guard let best else { return cells[0].range.location }
                cell = best.cell
                line = best.line
            } else {
                cell = cells.min { a, b in
                    distance(point.x, a.x, a.x + a.width) < distance(point.x, b.x, b.x + b.width)
                }!
                guard !cell.lines.isEmpty else { return cell.range.location }
                line = cell.lines.min { a, b in distance(point.y, a.top, a.bottom) < distance(point.y, b.top, b.bottom) }!
            }
            let local = CTLineGetStringIndexForPosition(line.line, CGPoint(x: point.x - line.origin.x, y: 0))
            guard local != kCFNotFound else { return line.range.location }
            // A line that wraps at a space ends where the next begins: past its end is before that space, so the
            // caret stays on this line.
            let last = line.end == cell.lines.last?.end || !line.wrapsAtSpace ? line.end : max(line.range.location, line.end - 1)
            return min(max(line.range.location + local - lineStringStart(line), line.range.location), last)
        }

        /// Rects covering row-local characters `range`, one per cell line it touches.
        public func selectionRects(_ range: NSRange) -> [CGRect] {
            var out: [CGRect] = []
            let lo = range.location, hi = range.location + range.length
            for cell in cells {
                for line in cell.lines where line.range.location < hi && line.end > lo {
                    let a = max(lo, line.range.location), b = min(hi, line.end)
                    let x0 = line.origin.x + CTLineGetOffsetForStringIndex(line.line, a - line.range.location + lineStringStart(line), nil)
                    let x1 = line.origin.x + CTLineGetOffsetForStringIndex(line.line, b - line.range.location + lineStringStart(line), nil)
                    out.append(CGRect(x: min(x0, x1), y: line.top, width: max(1, abs(x1 - x0)), height: line.bottom - line.top))
                }
            }
            return out
        }

        /// The string index the CTLine's own range starts at (lines of one cell share the cell's string).
        private func lineStringStart(_ line: Line) -> Int { CTLineGetStringRange(line.line).location }

        private func distance(_ v: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat { v < lo ? lo - v : v > hi ? v - hi : 0 }
    }

    /// Lays a table's rows out in `available` points. `rows[r]` holds each cell's text as styled (fonts and colours
    /// Core Text understands) and its row-local range, `lengths[r]` the row's length. Columns whose text fits keep
    /// their width; the editor calls this only for a table too wide for the column as a grid of single lines.
    /// `stack` (the iPhone): a table whose columns do not all fit at `minimum` (a readable width) is laid out as
    /// cards instead (`stacked`), since wrapping narrower leaves a few letters per line.
    public static func layout(rows: [[(text: NSAttributedString, range: NSRange)]], lengths: [Int], header: Int?,
                              aligns: [Align], available: CGFloat, minimum: CGFloat = minimumColumn,
                              bodyLineHeight: CGFloat, stack: Bool = false) -> [Row] {
        let columns = rows.map(\.count).max() ?? 0
        // Each cell's text without the spaces around it (a space alone would take a wrapped line of its own).
        let trimmed: [[NSRange]] = rows.map { row in row.map { trim($0.text) } }
        var natural = [CGFloat](repeating: 2 * gutter, count: columns)
        for (r, row) in rows.enumerated() {
            for (i, cell) in row.enumerated() {
                let text = cell.text.attributedSubstring(from: trimmed[r][i])
                let w = CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(text), nil, nil, nil))
                natural[i] = max(natural[i], w.rounded(.up) + 2 * gutter)
            }
        }
        if stack, natural.reduce(0, { $0 + min($1, minimum) }) > available {
            return stacked(rows: rows, trimmed: trimmed, lengths: lengths, header: header, available: available,
                           bodyLineHeight: bodyLineHeight)
        }
        let widths = columnWidths(natural: natural, available: available, minimum: minimum)
        var xs: [CGFloat] = [0]
        for w in widths { xs.append(xs.last! + w) }
        return rows.enumerated().map { r, row in
            var cells: [Cell] = []
            var height = bodyLineHeight
            for (i, cell) in row.enumerated() {
                let inner = max(1, widths[i] - 2 * gutter)
                let content = trimmed[r][i]
                let lines = wrap(cell.text.attributedSubstring(from: content), width: inner)
                var y: CGFloat = rowPadding
                var laid: [Line] = []
                for l in lines {
                    var a: CGFloat = 0, d: CGFloat = 0, lead: CGFloat = 0
                    let w = CGFloat(CTLineGetTypographicBounds(l, &a, &d, &lead))
                    let align = i < aligns.count ? aligns[i] : .left
                    let slack = max(0, inner - w)
                    let dx = align == .right ? slack : align == .center ? slack / 2 : 0
                    let sr = CTLineGetStringRange(l)
                    let range = NSRange(location: cell.range.location + content.location + sr.location, length: sr.length)
                    var line = Line(line: l, range: range, origin: CGPoint(x: xs[i] + gutter + dx, y: (y + a).rounded()),
                                    ascent: a, descent: d)
                    let text = cell.text.string as NSString
                    let lastChar = content.location + sr.location + sr.length - 1
                    if sr.length > 0, lastChar < text.length, [32, 9].contains(text.character(at: lastChar)) { line.wrapsAtSpace = true }
                    laid.append(line)
                    y += (a + d + lead).rounded(.up)
                }
                if laid.isEmpty {
                    // An empty cell: its caret on one body line.
                    let empty = CTLineCreateWithAttributedString(NSAttributedString(string: ""))
                    laid.append(Line(line: empty, range: NSRange(location: cell.range.location + content.location, length: 0),
                                     origin: CGPoint(x: xs[i] + gutter, y: (rowPadding + bodyLineHeight * 0.8).rounded()),
                                     ascent: bodyLineHeight * 0.8, descent: bodyLineHeight * 0.2))
                    y += bodyLineHeight
                }
                height = max(height, y - rowPadding)
                cells.append(Cell(range: cell.range, content: NSRange(location: cell.range.location + content.location, length: content.length),
                                  x: xs[i], width: widths[i], lines: laid))
            }
            return Row(cells: cells, height: (height + 2 * rowPadding).rounded(.up), bars: Array(xs.prefix(row.count + 1)),
                       header: r == header, length: lengths[r])
        }
    }

    /// Space inside a card on the left and right, and above and below its lines.
    public static let cardInset: CGFloat = 10
    /// Space between a card's header names and its values.
    public static let fieldGap: CGFloat = 12
    /// Space between a card's lines (one per column).
    public static let fieldSpacing: CGFloat = 4
    /// Space below a card (between two cards).
    public static let cardGap: CGFloat = 8
    /// Space on each side of the dot between two names in the header row.
    public static let nameGap: CGFloat = 8

    /// A table as cards: each body row a card of "header: value" lines (the header names on the left, each value
    /// wrapped beside its name), the header row the column names in a flow with dots between them.
    static func stacked(rows: [[(text: NSAttributedString, range: NSRange)]], trimmed: [[NSRange]], lengths: [Int],
                        header: Int?, available: CGFloat, bodyLineHeight: CGFloat) -> [Row] {
        let names: [NSAttributedString] = header.flatMap { h in
            h < rows.count ? rows[h].enumerated().map { i, c in c.text.attributedSubstring(from: trimmed[h][i]) } : nil
        } ?? []
        let inner = max(1, available - 2 * cardInset)
        func width(_ t: NSAttributedString) -> CGFloat {
            CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(t), nil, nil, nil)).rounded(.up)
        }
        let nameWidth = min(names.map(width).max() ?? 0, (inner * 0.4).rounded())
        let valueX = cardInset + (nameWidth > 0 ? nameWidth + fieldGap : 0)
        let valueWidth = max(1, available - cardInset - valueX)
        func laid(_ lines: [CTLine], x: CGFloat, y: CGFloat, base: Int, text: NSString?, content: Int) -> ([Line], CGFloat) {
            var out: [Line] = []
            var y = y
            for l in lines {
                var a: CGFloat = 0, d: CGFloat = 0, lead: CGFloat = 0
                CTLineGetTypographicBounds(l, &a, &d, &lead)
                let sr = CTLineGetStringRange(l)
                var line = Line(line: l, range: NSRange(location: base + sr.location, length: text == nil ? 0 : sr.length),
                                origin: CGPoint(x: x, y: (y + a).rounded()), ascent: a, descent: d)
                if let text {
                    let last = content + sr.location + sr.length - 1
                    if sr.length > 0, last < text.length, [32, 9].contains(text.character(at: last)) { line.wrapsAtSpace = true }
                }
                out.append(line)
                y += (a + d + lead).rounded(.up)
            }
            return (out, y)
        }
        func emptyLine(_ location: Int, x: CGFloat, y: CGFloat) -> Line {
            Line(line: CTLineCreateWithAttributedString(NSAttributedString(string: "")), range: NSRange(location: location, length: 0),
                 origin: CGPoint(x: x, y: (y + bodyLineHeight * 0.8).rounded()), ascent: bodyLineHeight * 0.8,
                 descent: bodyLineHeight * 0.2)
        }
        return rows.enumerated().map { r, row in
            var cells: [Cell] = []
            var labels: [Line] = []
            if r == header {
                // The column names in a flow, a dot between two on a line; a name that does not fit the rest of the
                // line starts the next, and one wider than the column wraps there.
                var x: CGFloat = 0, y: CGFloat = rowPadding, bottom = y
                let style = names.first { $0.length > 0 }.map { $0.attributes(at: 0, effectiveRange: nil) } ?? [:]
                let dot = CTLineCreateWithAttributedString(NSAttributedString(string: "\u{00B7}", attributes: style))
                let dotWidth = CGFloat(CTLineGetTypographicBounds(dot, nil, nil, nil)).rounded(.up)
                for (i, cell) in row.enumerated() {
                    let content = trimmed[r][i]
                    let text = cell.text.attributedSubstring(from: content)
                    let w = text.length == 0 ? 0 : width(text)
                    if x > 0 {
                        if x + 2 * nameGap + dotWidth + w > available {
                            x = 0
                            y = bottom + fieldSpacing
                        } else {
                            labels += laid([dot], x: x + nameGap, y: y, base: 0, text: nil, content: 0).0
                            x += 2 * nameGap + dotWidth
                        }
                    }
                    let start = cell.range.location + content.location
                    var lines: [Line]
                    var end: CGFloat
                    if text.length == 0 {
                        lines = [emptyLine(start, x: x, y: y)]
                        end = y + bodyLineHeight
                    } else {
                        (lines, end) = laid(wrap(text, width: max(1, available - x)), x: x, y: y, base: start,
                                            text: cell.text.string as NSString, content: content.location)
                    }
                    bottom = max(bottom, end, y + bodyLineHeight)
                    if lines.count > 1 {
                        x = 0
                        y = bottom + fieldSpacing
                    } else {
                        x += max(w, 1)
                    }
                    cells.append(Cell(range: cell.range, content: NSRange(location: start, length: content.length),
                                      x: lines.first?.origin.x ?? x, width: w, lines: lines))
                }
                let height = (bottom + rowPadding + cardGap).rounded(.up)
                return Row(cells: cells, height: height, bars: [0, available], header: true, length: lengths[r], stacked: true,
                           labels: labels, cardHeight: height - cardGap)
            }
            var y = cardInset
            for (i, cell) in row.enumerated() {
                let content = trimmed[r][i]
                let start = cell.range.location + content.location
                var bottom = y + bodyLineHeight
                if i < names.count, names[i].length > 0 {
                    let (l, b) = laid(wrap(names[i], width: max(1, nameWidth)), x: cardInset, y: y, base: 0, text: nil, content: 0)
                    labels += l
                    bottom = max(bottom, b)
                }
                let text = cell.text.attributedSubstring(from: content)
                let lines: [Line]
                if text.length == 0 {
                    lines = [emptyLine(start, x: valueX, y: y)]
                } else {
                    let (l, b) = laid(wrap(text, width: valueWidth), x: valueX, y: y, base: start,
                                      text: cell.text.string as NSString, content: content.location)
                    lines = l
                    bottom = max(bottom, b)
                }
                cells.append(Cell(range: cell.range, content: NSRange(location: start, length: content.length),
                                  x: valueX, width: valueWidth, lines: lines))
                y = bottom + fieldSpacing
            }
            let card = (y - fieldSpacing + cardInset).rounded(.up)
            return Row(cells: cells, height: card + cardGap, bars: [0, available], header: false, length: lengths[r],
                       stacked: true, labels: labels, cardHeight: card)
        }
    }

    /// `text`'s range without the spaces and tabs at its ends (an empty range at the middle of a cell of spaces).
    static func trim(_ text: NSAttributedString) -> NSRange {
        let u = text.string as NSString
        var a = 0, b = u.length
        func space(_ c: unichar) -> Bool { c == 32 || c == 9 }
        while a < b, space(u.character(at: a)) { a += 1 }
        while b > a, space(u.character(at: b - 1)) { b -= 1 }
        if a == b { return NSRange(location: min(1, u.length), length: 0) }
        return NSRange(location: a, length: b - a)
    }

    /// `text` broken into lines `width` wide (Core Text's word wrap; a word longer than the width breaks inside).
    static func wrap(_ text: NSAttributedString, width: CGFloat) -> [CTLine] {
        guard text.length > 0 else { return [] }
        let typesetter = CTTypesetterCreateWithAttributedString(text)
        var lines: [CTLine] = []
        var start = 0
        while start < text.length {
            var count = CTTypesetterSuggestLineBreak(typesetter, start, Double(width))
            if count <= 0 { count = max(1, CTTypesetterSuggestClusterBreak(typesetter, start, Double(width))) }
            lines.append(CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count)))
            start += count
        }
        return lines
    }
}
