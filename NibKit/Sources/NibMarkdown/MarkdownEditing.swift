import Foundation

/// What a typing rule does to a Markdown note's source: text changes and where the selection goes. The editor applies
/// `changes` in order, each in the coordinates of the text the ones before it left, as one undo step, then selects
/// `selection` (in the final text). Nothing else changes: every byte outside `changes` stays as it was.
public struct MDEdit: Equatable, Sendable {
    public struct Change: Equatable, Sendable {
        public var range: NSRange
        public var text: String
        public init(_ range: NSRange, _ text: String) {
            self.range = range
            self.text = text
        }
    }

    public var changes: [Change]
    public var selection: NSRange
    /// Offsets of closing characters a rule inserted for an opening one (`]` for `[`), in the final text: typing that
    /// character there steps over it (`MarkdownEditing.typed`).
    public var addedClosers: [Int] = []
    /// Live Preview opens a new property's key in the Properties block after this edit (`MarkdownProperties.opening`).
    public var opensProperties = false

    public init(changes: [Change], selection: NSRange, addedClosers: [Int] = []) {
        self.changes = changes
        self.selection = selection
        self.addedClosers = addedClosers
    }

    /// The text after the changes (tests and checks).
    public func applied(to units: [UInt16]) -> [UInt16] {
        var u = units
        for c in changes { u.replaceSubrange(c.range.location..<c.range.end, with: Array(c.text.utf16)) }
        return u
    }

    public func applied(to text: String) -> String { String(decoding: applied(to: Array(text.utf16)), as: UTF16.self) }
}

/// Typing behaviour for a Markdown note, on the source text: Return continues lists, tasks and quotes and ends them
/// on an empty item; numbered lists renumber; Tab and Shift-Tab indent; brackets, quotes and backticks pair; a marker
/// typed over a selection wraps it; Cmd-B, Cmd-I, Cmd-K and Cmd-L. Each rule is a pure function of the document and
/// the selection; nil means the key does what it does in any text view. Code blocks, math blocks, `%%` comments and
/// frontmatter get none of the Markdown rules (their text is not Markdown), and inline code gets no pairing.
public enum MarkdownEditing {
    // MARK: Lines and prefixes

    struct Line {
        var start: Int
        var end: Int
        var next: Int
    }

    static func line(_ u: [UInt16], at p: Int) -> Line {
        var s = min(p, u.count)
        while s > 0, !C.isLineEnd(u[s - 1]) { s -= 1 }
        // A caret between `\r` and `\n` belongs to the line the `\r` ends.
        if s > 0, s < u.count, u[s] == C.lf, u[s - 1] == C.cr, s == p { return line(u, at: s - 1) }
        var e = s
        while e < u.count, !C.isLineEnd(u[e]) { e += 1 }
        var n = e
        if n < u.count { n += (u[n] == C.cr && n + 1 < u.count && u[n + 1] == C.lf) ? 2 : 1 }
        return Line(start: s, end: e, next: n)
    }

    /// A list marker on a line: the list's own indent, the bullet or number, the space after it, the task box.
    struct ListMark: Equatable {
        /// Start of the list's own indent (after any quote markers).
        var indentStart: Int
        var markerStart: Int
        /// After the bullet or the number's `.` / `)`.
        var delimiterEnd: Int
        /// After the one space or tab that follows the marker.
        var afterSpace: Int
        /// The number, for an ordered item.
        var number: Int?
        /// `-`, `*`, `+`, or `.` / `)` for an ordered item.
        var symbol: UInt16
        /// Where `[` of a task box is, and whether it is checked.
        var taskOpen: Int?
        var checked = false
    }

    struct Prefix {
        var line: Line
        /// After the quote markers (`> `, `> > `); `line.start` when there are none.
        var quoteEnd: Int
        var quoteLevels: Int
        var list: ListMark?
        /// Where the item's or the quote's text starts.
        var contentStart: Int
    }

    static func prefix(_ u: [UInt16], _ l: Line) -> Prefix {
        var i = l.start
        var quoteEnd = l.start, levels = 0
        while true {
            var j = i, spaces = 0
            while j < l.end, u[j] == C.space, spaces < 3 { j += 1; spaces += 1 }
            guard j < l.end, u[j] == C.gt else { break }
            j += 1
            if j < l.end, C.isSpace(u[j]) { j += 1 }
            levels += 1
            quoteEnd = j
            i = j
        }
        var p = Prefix(line: l, quoteEnd: quoteEnd, quoteLevels: levels, list: nil, contentStart: quoteEnd)
        var j = quoteEnd
        while j < l.end, C.isSpace(u[j]) { j += 1 }
        let markerStart = j
        guard j < l.end else { return p }
        var number: Int?
        let symbol: UInt16
        if u[j] == C.minus || u[j] == C.star || u[j] == C.plus {
            symbol = u[j]
            j += 1
        } else if C.isDigit(u[j]) {
            var n = 0
            while j < l.end, C.isDigit(u[j]), j - markerStart < 9 { n = n * 10 + Int(u[j] - C.zero); j += 1 }
            guard j < l.end, u[j] == C.dot || u[j] == C.rparen else { return p }
            number = n
            symbol = u[j]
            j += 1
        } else {
            return p
        }
        // A marker counts only with a space after it: `-` alone or `1.` alone is text being typed.
        guard j < l.end, C.isSpace(u[j]) else { return p }
        let delimiterEnd = j
        j += 1
        var mark = ListMark(indentStart: quoteEnd, markerStart: markerStart, delimiterEnd: delimiterEnd, afterSpace: j,
                            number: number, symbol: symbol)
        var content = j
        if j + 2 < l.end, u[j] == C.lbracket, u[j + 2] == C.rbracket, !C.isLineEnd(u[j + 1]),
           j + 3 == l.end || C.isSpace(u[j + 3]) {
            mark.taskOpen = j
            mark.checked = u[j + 1] != C.space
            content = j + 3
            if content < l.end { content += 1 }
        }
        p.list = mark
        p.contentStart = content
        return p
    }

    /// Width of the whitespace in `r`, tab = 4 columns.
    static func width(_ u: [UInt16], _ from: Int, _ to: Int) -> Int {
        var w = 0
        for k in from..<max(from, to) { w += u[k] == C.tab ? 4 - (w % 4) : 1 }
        return w
    }

    static func string(_ u: [UInt16], _ from: Int, _ to: Int) -> String {
        String(decoding: u[from..<max(from, to)], as: UTF16.self)
    }

    static func blockKind(_ doc: MarkdownDocument, at p: Int) -> MDBlockKind? {
        guard let i = doc.blockIndex(at: p) else { return nil }
        return doc.blocks[i].kind
    }

    /// Text that is not Markdown: code, math, comment and frontmatter blocks.
    static func isCodeBlock(_ doc: MarkdownDocument, at p: Int) -> Bool {
        guard let i = doc.blockIndex(at: p) else { return false }
        let b = doc.blocks[i]
        switch b.kind {
        case .fence, .indentedCode, .mathBlock, .comment, .frontmatter:
            // The block's end is the start of the next line: a caret there belongs to the next block. At the end of
            // the note it is still inside when the block's last line has no terminator, or the block never closed.
            if p < b.range.end { return true }
            guard p == doc.length, p == b.range.end else { return false }
            if b.range.length == 0 || !C.isLineEnd(doc.units[p - 1]) { return true }
            return !isClosed(b, doc.units)
        default:
            return false
        }
    }

    /// Whether a code, math or comment block has its closing line (frontmatter always has).
    static func isClosed(_ b: MDBlock, _ u: [UInt16]) -> Bool {
        switch b.kind {
        case .fence:
            return b.tokens.contains { $0.kind == .fenceLine && $0.reveal != .always }
        case .mathBlock, .comment:
            guard b.lineCount > 1 else { return true }
            let ch: UInt16 = b.kind == .mathBlock ? C.dollar : C.percent
            var e = b.range.end
            while e > b.range.location, C.isLineEnd(u[e - 1]) { e -= 1 }
            let last = line(u, at: e)
            return (last.start..<max(last.start, last.end - 1)).contains { u[$0] == ch && u[$0 + 1] == ch }
        default:
            return true
        }
    }

    /// A line holding nothing but spaces and tabs.
    static func isBlank(_ u: [UInt16], _ l: Line) -> Bool { firstNonSpace(u, l.start, l.end) == l.end }

    /// The largest list number a marker holds (nine digits).
    static let maxNumber = 999_999_999

    /// Inside an inline code span (between its backticks).
    static func isInlineCode(_ doc: MarkdownDocument, at p: Int) -> Bool {
        guard let i = doc.blockIndex(at: p) else { return false }
        let b = doc.blocks[i]
        return b.tokens.contains { t in
            t.kind == .code && p > t.range.location + b.range.location && p < t.range.end + b.range.location
        }
    }

    /// A line whose list and quote rules apply: a list item or a quote line outside code.
    static func isListOrQuote(_ doc: MarkdownDocument, at p: Int) -> Bool {
        switch blockKind(doc, at: line(doc.units, at: p).start) {
        case .listItem?, .quote?, .callout?: return true
        default: return false
        }
    }

    static func map(_ loc: Int, through c: MDEdit.Change, stickToStart: Bool = false) -> Int {
        let n = c.text.utf16.count
        if loc > c.range.end || (loc == c.range.end && !(stickToStart && c.range.length == 0)) {
            return loc + n - c.range.length
        }
        if loc <= c.range.location { return loc }
        return c.range.location + n
    }

    static func map(_ r: NSRange, through changes: [MDEdit.Change]) -> NSRange {
        var a = r.location, b = r.end
        for c in changes {
            let collapsed = a == b
            a = map(a, through: c)
            b = collapsed ? a : map(b, through: c)
        }
        return NSRange(location: a, length: b - a)
    }

    /// Changes that do not overlap, all in the coordinates of `u` and listed bottom to top, as one change over their
    /// span: the same bytes come out, in one edit (a Tab over thousands of lines is one storage edit, not thousands).
    static func merged(_ u: [UInt16], _ changes: [MDEdit.Change]) -> [MDEdit.Change] {
        guard changes.count > 1 else { return changes }
        let ordered = changes.reversed()
        let start = ordered.first!.range.location, end = ordered.last!.range.end
        var out: [UInt16] = []
        var at = start
        for c in ordered {
            out += u[at..<c.range.location]
            out += c.text.utf16
            at = c.range.end
        }
        out += u[at..<end]
        return [MDEdit.Change(NSRange(location: start, length: end - start), String(decoding: out, as: UTF16.self))]
    }

    static func apply(_ doc: MarkdownDocument, _ changes: [MDEdit.Change]) -> MarkdownDocument {
        var d = doc
        for c in changes { d.replace(c.range, with: c.text) }
        return d
    }

    // MARK: Return

    /// Live Preview: a delete or replacement over `range` that would reach a closed code block's hidden fence lines from
    /// outside (Backspace or Option-Backspace from the line below, forward Delete from the line above): where the caret
    /// goes instead, which shows the fences: the closing fence's end from below, the opening line's start from above.
    /// Only the hidden lines and the line break before the opening one count; the code between is visible text. nil:
    /// the edit may go ahead.
    public static func hiddenFenceStop(_ doc: MarkdownDocument, _ range: NSRange, selection: NSRange) -> Int? {
        guard range.length > 0 else { return nil }
        let u = doc.units
        var i = doc.blockIndex(at: max(0, range.location - 2)) ?? 0
        while i < doc.blocks.count, doc.blocks[i].range.location <= range.end + 2 {
            let b = doc.blocks[i]
            i += 1
            guard b.kind == .fence, let t = b.tokens.first(where: { $0.kind == .fenceLine }), t.syntax.count == 2,
                  !MarkdownStyler.isRevealed(t, blockStart: b.range.location, selection: selection) else { continue }
            let openStart = b.range.location
            var openNext = openStart + t.syntax[0].end
            if openNext < u.count, u[openNext] == C.cr { openNext += 1 }
            if openNext < u.count, u[openNext] == C.lf { openNext += 1 }
            let closeStart = openStart + t.syntax[1].location
            let closeEnd = openStart + t.syntax[1].end
            var before = openStart
            if before > 0, u[before - 1] == C.lf { before -= 1 }
            if before > 0, u[before - 1] == C.cr { before -= 1 }
            let touchesOpen = range.location < openNext && range.end > before
            let touchesClose = range.location < b.range.end && range.end > closeStart
            guard touchesOpen || touchesClose else { continue }
            // A selection over the whole block (it shows the block, so this needs one that is not drawn) goes as a whole.
            if selection.length > 0, range.location <= before, range.end >= b.range.end { continue }
            return touchesClose && range.end > closeStart && selection.location >= closeStart ? closeEnd : openStart
        }
        return nil
    }

    /// Return. In a list item:
    /// a new item with the same marker (the next number, an unchecked box); on an empty item, a nested or indented one
    /// moves out a level and a top-level one ends the list. In a quote or callout: the next line is quoted; an empty
    /// quote line ends the quote with a blank line. A continuation line under an item starts the next item. Elsewhere
    /// the new line keeps the line's indent (in code too). A selection is replaced by a plain line break (nil).
    /// `lineEnding` is the note's own (`\n` or `\r\n`).
    public static func returnKey(_ doc: MarkdownDocument, selection: NSRange, lineEnding: String = "\n") -> MDEdit? {
        guard selection.length == 0 else { return nil }
        let u = doc.units
        let caret = selection.location
        let l = line(u, at: caret)
        if isCodeBlock(doc, at: caret) { return codeReturn(doc, caret: caret, l, lineEnding) }
        guard isListOrQuote(doc, at: caret) else {
            return continuationReturn(doc, caret: caret, l, lineEnding) ?? plainReturn(u, caret: caret, l, lineEnding)
        }
        let p = prefix(u, l)
        if p.list == nil, p.quoteLevels == 0 {
            return continuationReturn(doc, caret: caret, l, lineEnding) ?? plainReturn(u, caret: caret, l, lineEnding)
        }
        guard caret >= p.contentStart else {
            // Inside the marker: a plain break, and the spaces after the caret go (`-|  one` gives `-` and `one`).
            guard p.list != nil else { return nil }
            var to = caret
            while to < l.end, C.isSpace(u[to]) { to += 1 }
            guard to > caret else { return nil }
            let c = MDEdit.Change(NSRange(location: caret, length: to - caret), lineEnding)
            return MDEdit(changes: [c], selection: NSRange(location: caret + lineEnding.utf16.count, length: 0))
        }
        let empty = (p.contentStart..<l.end).allSatisfy { C.isSpace(u[$0]) }

        if let m = p.list {
            if empty {
                if width(u, m.indentStart, m.markerStart) > 0 { return outdentEmptyItem(doc, p, m) }
                // The item ends the list: its marker goes, the line stays (quote markers before it stay). An ordered
                // list below it numbers on from the item above.
                let c = MDEdit.Change(NSRange(location: m.indentStart, length: l.end - m.indentStart), "")
                var changes = [c]
                if m.number != nil, p.quoteLevels == 0 {
                    let after = apply(doc, changes)
                    let at = m.indentStart
                    if let below = nextItem(after, after: at, width: 0), let n = itemInfo(after, line(after.units, at: below))?.mark.number {
                        let above = previousItem(after, before: at, width: 0).flatMap { itemInfo(after, line(after.units, at: $0))?.mark.number }
                        let start = above.map { $0 + 1 } ?? m.number!
                        if start != n {
                            changes += renumberRuns(after, items: [below], forcedStarts: [line(after.units, at: below).start: start])
                        }
                    }
                }
                return MDEdit(changes: changes, selection: NSRange(location: m.indentStart, length: 0))
            }
            return newItem(doc, caret: caret, l, m, lineEnding)
        }

        // A quote line.
        if empty {
            if p.quoteLevels > 1 {
                // The innermost `>` goes, and the line continues one level out (`> > ` gives `> ` and `> `).
                let inner = lastQuoteMarker(u, p)
                let outer = string(u, l.start, inner)
                let c = MDEdit.Change(NSRange(location: inner, length: l.end - inner), lineEnding + outer)
                return MDEdit(changes: [c], selection: NSRange(location: inner + c.text.utf16.count, length: 0))
            }
            // The empty `> ` turns into a blank line and the caret goes below it.
            let c = MDEdit.Change(NSRange(location: l.start, length: l.end - l.start), lineEnding)
            return MDEdit(changes: [c], selection: NSRange(location: l.start + lineEnding.utf16.count, length: 0))
        }
        let marker = string(u, l.start, p.quoteEnd)
        let c = MDEdit.Change(NSRange(location: caret, length: 0), lineEnding + marker)
        return MDEdit(changes: [c], selection: NSRange(location: caret + c.text.utf16.count, length: 0))
    }

    /// A new item after the one with marker `m` on line `l`, split at `caret`; numbers below follow.
    static func newItem(_ doc: MarkdownDocument, caret: Int, _ l: Line, _ m: ListMark, _ lineEnding: String) -> MDEdit? {
        let u = doc.units
        if let n = m.number, n >= maxNumber { return nil }
        var marker = string(u, l.start, m.indentStart) + string(u, m.indentStart, m.markerStart)
        if let n = m.number { marker += String(n + 1) + String(decoding: [m.symbol], as: UTF16.self) } else {
            marker += String(decoding: [m.symbol], as: UTF16.self)
        }
        marker += string(u, m.delimiterEnd, m.afterSpace)
        if m.taskOpen != nil { marker += "[ ] " }
        let insert = MDEdit.Change(NSRange(location: caret, length: 0), lineEnding + marker)
        let newCaret = caret + insert.text.utf16.count
        var changes = [insert]
        if m.number != nil {
            let after = apply(doc, changes)
            changes += renumberRuns(after, items: [newCaret], forcedStarts: [:], inserted: [line(after.units, at: newCaret).start])
        }
        return MDEdit(changes: changes, selection: map(NSRange(location: newCaret, length: 0), through: Array(changes.dropFirst())))
    }

    /// Return on an indented line under a list item that is not an item itself: the next item of the item it belongs to.
    static func continuationReturn(_ doc: MarkdownDocument, caret: Int, _ l: Line, _ lineEnding: String) -> MDEdit? {
        let u = doc.units
        guard !isBlank(u, l), caret >= firstNonSpace(u, l.start, l.end) else { return nil }
        let own = indentWidth(u, l)
        guard own > 0 else { return nil }
        var q = l.start
        while q > 0 {
            let pl = line(u, at: q - 1)
            q = pl.start
            if isBlank(u, pl) { return nil }
            if let info = itemInfo(doc, pl), info.width < own {
                // The new item goes after this line, with the owner's marker and indent.
                var m = info.mark
                let shift = l.start - pl.start
                m.indentStart += shift; m.markerStart += shift; m.delimiterEnd += shift; m.afterSpace += shift
                m.taskOpen = info.mark.taskOpen.map { $0 + shift }
                let marker = string(u, pl.start, info.mark.markerStart)
                var text = lineEnding + marker
                if let n = info.mark.number { text += String(n + 1) + String(decoding: [info.mark.symbol], as: UTF16.self) } else {
                    text += String(decoding: [info.mark.symbol], as: UTF16.self)
                }
                text += string(u, info.mark.delimiterEnd, info.mark.afterSpace)
                if info.mark.taskOpen != nil { text += "[ ] " }
                let insert = MDEdit.Change(NSRange(location: caret, length: 0), text)
                let newCaret = caret + text.utf16.count
                var changes = [insert]
                if info.mark.number != nil {
                    let after = apply(doc, changes)
                    changes += renumberRuns(after, items: [newCaret], forcedStarts: [:], inserted: [line(after.units, at: newCaret).start])
                }
                return MDEdit(changes: changes, selection: map(NSRange(location: newCaret, length: 0), through: Array(changes.dropFirst())))
            }
            // A paragraph line at the left edge: not inside an item.
            if itemInfo(doc, pl) == nil, indentWidth(u, pl) == 0 { return nil }
        }
        return nil
    }

    /// Return on a plain line: the new line keeps the line's indent. Nil when there is none (a plain break).
    static func plainReturn(_ u: [UInt16], caret: Int, _ l: Line, _ lineEnding: String) -> MDEdit? {
        let ws = firstNonSpace(u, l.start, l.end)
        guard ws > l.start, caret > l.start else { return nil }
        let indent = string(u, l.start, min(ws, caret))
        let c = MDEdit.Change(NSRange(location: caret, length: 0), lineEnding + indent)
        return MDEdit(changes: [c], selection: NSRange(location: caret + c.text.utf16.count, length: 0))
    }

    /// Return in code, math, comments and frontmatter: the line's indent carries on; a line that starts like a list
    /// item lines up under its text (code), or continues as an item (frontmatter, YAML lists).
    static func codeReturn(_ doc: MarkdownDocument, caret: Int, _ l: Line, _ lineEnding: String) -> MDEdit? {
        let u = doc.units
        let ws = firstNonSpace(u, l.start, l.end)
        var indent = string(u, l.start, min(ws, caret))
        if caret > ws, ws < l.end, u[ws] == C.minus || u[ws] == C.star || u[ws] == C.plus, ws + 1 < l.end, u[ws + 1] == C.space {
            if blockKind(doc, at: caret) == .frontmatter {
                indent += string(u, ws, ws + 2)
            } else {
                indent += "  "
            }
        }
        guard !indent.isEmpty else { return nil }
        let c = MDEdit.Change(NSRange(location: caret, length: 0), lineEnding + indent)
        return MDEdit(changes: [c], selection: NSRange(location: caret + c.text.utf16.count, length: 0))
    }

    /// Start of the last `>` of a quote prefix.
    static func lastQuoteMarker(_ u: [UInt16], _ p: Prefix) -> Int {
        var k = p.quoteEnd
        while k > p.line.start, u[k - 1] != C.gt { k -= 1 }
        return max(p.line.start, k - 1)
    }

    /// Return on an empty nested item: it moves out to its parent's level, keeping its own kind of marker (an ordered
    /// one numbers on from an ordered parent, else starts at 1). With no item above at a smaller indent it loses one
    /// indent level.
    static func outdentEmptyItem(_ doc: MarkdownDocument, _ p: Prefix, _ m: ListMark) -> MDEdit? {
        let u = doc.units
        let l = p.line
        let ownWidth = width(u, m.indentStart, m.markerStart)
        var parent: (Prefix, ListMark)?
        var q = l.start
        while q > 0 {
            let pl = line(u, at: q - 1)
            q = pl.start
            let pp = prefix(u, pl)
            if isBlank(u, pl) || (pp.list == nil && width(u, pp.quoteEnd, firstNonSpace(u, pp.quoteEnd, pl.end)) == 0) { break }
            if let pm = pp.list, pp.quoteLevels == p.quoteLevels, width(u, pm.indentStart, pm.markerStart) < ownWidth {
                parent = (pp, pm)
                break
            }
        }
        guard let (_, pm) = parent else {
            let indent = string(u, m.indentStart, m.markerStart)
            let kept = outdented(indent)
            let c = MDEdit.Change(NSRange(location: m.indentStart, length: m.markerStart - m.indentStart), kept)
            return MDEdit(changes: [c], selection: NSRange(location: p.contentStart - (indent.utf16.count - kept.utf16.count), length: 0))
        }
        var marker = string(u, pm.indentStart, pm.markerStart)
        if let own = m.number {
            if let pn = pm.number, pm.symbol == m.symbol {
                guard pn < maxNumber else { return nil }
                marker += String(pn + 1)
            } else {
                _ = own
                marker += "1"
            }
            marker += String(decoding: [m.symbol], as: UTF16.self)
        } else {
            marker += String(decoding: [m.symbol], as: UTF16.self)
        }
        marker += " "
        if m.taskOpen != nil { marker += "[ ] " }
        let replaced = NSRange(location: m.indentStart, length: l.end - m.indentStart)
        let c = MDEdit.Change(replaced, marker)
        let caret = m.indentStart + marker.utf16.count
        var changes = [c]
        let after = apply(doc, changes)
        // The moved item joins its parent's numbering; items below that were its siblings start again at 1.
        var forced: [Int: Int] = [:]
        let joins = m.number != nil && pm.number != nil && pm.symbol == m.symbol
        var items = joins ? [caret] : []
        if let below = nextItem(after, after: caret, width: ownWidth) {
            items.append(below)
            forced[line(after.units, at: below).start] = 1
        }
        // Not joining the parent's numbering: an ordered list below it at its new level starts again at 1.
        let parentWidth = width(u, pm.indentStart, pm.markerStart)
        if !joins, let next = nextItem(after, after: caret, width: parentWidth),
           itemInfo(after, line(after.units, at: next))?.mark.number != nil {
            items.append(next)
            forced[line(after.units, at: next).start] = 1
        }
        if !items.isEmpty {
            changes += renumberRuns(after, items: items, forcedStarts: forced, inserted: [line(after.units, at: caret).start])
        }
        return MDEdit(changes: changes, selection: map(NSRange(location: caret, length: 0), through: Array(changes.dropFirst())))
    }

    static func firstNonSpace(_ u: [UInt16], _ from: Int, _ to: Int) -> Int {
        var k = from
        while k < to, C.isSpace(u[k]) { k += 1 }
        return k
    }

    /// One indent level less: a leading tab, else up to four spaces.
    static func outdented(_ indent: String) -> String {
        if indent.hasPrefix("\t") { return String(indent.dropFirst()) }
        var s = Substring(indent)
        var n = 0
        while n < 4, s.first == " " { s = s.dropFirst(); n += 1 }
        return String(s)
    }

    /// The first list item below `p` at indent `width`, before the list ends or rises above that level.
    static func nextItem(_ doc: MarkdownDocument, after p: Int, width w: Int) -> Int? {
        let u = doc.units
        var q = line(u, at: p).next
        while q < u.count {
            let l = line(u, at: q)
            guard let info = itemInfo(doc, l) else {
                if isBlank(u, l) || indentWidth(u, l) <= w { return nil }
                q = l.next
                continue
            }
            if info.width < w { return nil }
            if info.width == w { return l.start }
            q = l.next
        }
        return nil
    }

    // MARK: Renumbering

    struct ItemInfo {
        var width: Int
        var mark: ListMark
    }

    /// A list item line that is its own block (not inside code), with its indent width.
    static func itemInfo(_ doc: MarkdownDocument, _ l: Line) -> ItemInfo? {
        guard blockKind(doc, at: l.start) == .listItem else { return nil }
        let p = prefix(doc.units, l)
        guard p.quoteLevels == 0, let m = p.list else { return nil }
        return ItemInfo(width: width(doc.units, m.indentStart, m.markerStart), mark: m)
    }

    static func indentWidth(_ u: [UInt16], _ l: Line) -> Int { width(u, l.start, firstNonSpace(u, l.start, l.end)) }

    /// The ordered items of one list level around the item on the line at `p`: same indent, same delimiter, no blank
    /// line between, deeper lines skipped. Line starts, top to bottom.
    static func run(_ doc: MarkdownDocument, at p: Int) -> [Int] {
        let u = doc.units
        let l0 = line(u, at: p)
        guard let me = itemInfo(doc, l0), me.mark.number != nil else { return [] }
        func sibling(_ l: Line) -> Bool? {
            // true: a sibling; false: skip (deeper); nil: the run ends.
            if isBlank(u, l) { return nil }
            guard let info = itemInfo(doc, l) else { return indentWidth(u, l) > me.width ? false : nil }
            if info.width > me.width { return false }
            if info.width < me.width { return nil }
            return info.mark.number != nil && info.mark.symbol == me.mark.symbol ? true : nil
        }
        var out = [l0.start]
        var q = l0.start
        while q > 0 {
            let l = line(u, at: q - 1)
            guard let s = sibling(l) else { break }
            if s { out.insert(l.start, at: 0) }
            q = l.start
        }
        q = l0.next
        while q < u.count, q > l0.start {
            let l = line(u, at: q)
            guard let s = sibling(l) else { break }
            if s { out.append(l.start) }
            if l.next == q { break }
            q = l.next
        }
        return out
    }

    /// Changes that number each run holding one of `items` consecutively from its first item (its own number, or the
    /// start in `forcedStarts` by its line start), every item of the run whatever its old number
    /// (`1. 1.` becomes `1. 2. 3.` on Return). Only numbers that differ change; bottom to top, so every change
    /// is in the coordinates of `doc`. `inserted` and `virtualPrev` are kept for the callers and no longer change the
    /// result.
    static func renumberRuns(_ doc: MarkdownDocument, items: [Int], forcedStarts: [Int: Int], inserted: Set<Int> = [],
                             virtualPrev: [Int: Int] = [:]) -> [MDEdit.Change] {
        let u = doc.units
        var numbers: [Int: Int] = [:]
        var covered = Set<Int>()
        for p in items {
            guard !covered.contains(line(u, at: p).start) else { continue }
            let r = run(doc, at: p)
            covered.formUnion(r)
            guard let first = r.first, let n0 = itemInfo(doc, line(u, at: first))?.mark.number else { continue }
            var assigned = forcedStarts[first] ?? n0
            numbers[first] = assigned
            for s in r.dropFirst() {
                guard itemInfo(doc, line(u, at: s))?.mark.number != nil, assigned < maxNumber else { break }
                assigned += 1
                numbers[s] = assigned
            }
        }
        var changes: [MDEdit.Change] = []
        for s in numbers.keys.sorted(by: >) {
            guard let info = itemInfo(doc, line(u, at: s)), let n = info.mark.number, n != numbers[s]! else { continue }
            let digits = NSRange(location: info.mark.markerStart, length: info.mark.delimiterEnd - 1 - info.mark.markerStart)
            changes.append(MDEdit.Change(digits, String(numbers[s]!)))
        }
        return changes
    }

    // MARK: Shift-Return

    /// Shift-Return in a list item: a new line inside the item, lined up under its text (after a task's box), no
    /// marker. In a quote: the quote goes on. Elsewhere nil.
    public static func shiftReturn(_ doc: MarkdownDocument, selection: NSRange, lineEnding: String = "\n") -> MDEdit? {
        let u = doc.units
        guard !isCodeBlock(doc, at: selection.location), isListOrQuote(doc, at: selection.location) else { return nil }
        let l = line(u, at: selection.location)
        let p = prefix(u, l)
        guard selection.location >= p.contentStart, selection.end <= l.end else { return nil }
        let pad: String
        if let m = p.list {
            pad = string(u, l.start, m.markerStart) + String(repeating: " ", count: p.contentStart - m.markerStart)
        } else if p.quoteLevels > 0 {
            pad = string(u, l.start, p.quoteEnd)
        } else {
            return nil
        }
        let c = MDEdit.Change(selection, lineEnding + pad)
        return MDEdit(changes: [c], selection: NSRange(location: selection.location + c.text.utf16.count, length: 0))
    }

    // MARK: Tab and Shift-Tab

    /// The lines a selection covers (a selection ending at a line's start leaves that line out). Line starts.
    static func lines(_ u: [UInt16], _ sel: NSRange) -> [Line] {
        var out: [Line] = []
        var l = line(u, at: sel.location)
        while true {
            out.append(l)
            if l.next >= u.count || l.next == l.start || l.next >= sel.end || (sel.length > 0 && l.next == sel.end) { break }
            l = line(u, at: l.next)
        }
        return out
    }

    /// Where a line's indent goes: after its quote markers, or the line start in code, math, comments and
    /// frontmatter (their text is not Markdown).
    static func indentPoint(_ doc: MarkdownDocument, _ l: Line) -> Int {
        isCodeBlock(doc, at: l.start) ? l.start : prefix(doc.units, l).quoteEnd
    }

    /// Tab: every line the selection covers indents by a tab (after its quote markers), a list item with its marker and
    /// its children; in code and tables too. `menu` (Format > Increase Indent) is the same.
    public static func tab(_ doc: MarkdownDocument, selection: NSRange, menu: Bool = false) -> MDEdit {
        let u = doc.units
        var ls = lines(u, selection)
        // A list item goes at most one level below the item above it: the first item of a list, or one already a
        // level deeper, stays where it is.
        // Any selected item that cannot go deeper keeps the whole selection where it is.
        for l in ls where !isBlank(u, l) {
            if let info = itemInfo(doc, l), previousItem(doc, before: l.start, width: info.width) == nil {
                return MDEdit(changes: [], selection: selection)
            }
        }
        // The last item's children move with it.
        var children = Set<Int>()
        if let last = ls.last, let info = itemInfo(doc, last) {
            var q = last.next
            while q < u.count, q > last.start {
                let l2 = line(u, at: q)
                if isBlank(u, l2) || indentWidth(u, l2) <= info.width { break }
                ls.append(l2)
                children.insert(l2.start)
                if l2.next == q { break }
                q = l2.next
            }
        }
        var changes: [MDEdit.Change] = []
        // Top to bottom: each line's start in the text after the tabs (one per indented line above it).
        var moved: [(start: Int, oldWidth: Int, number: Int)] = []
        var added = 0
        for l in ls {
            // Blank lines in a multi-line selection stay as they are.
            if ls.count > 1, isBlank(u, l) { continue }
            let at = indentPoint(doc, l)
            if !children.contains(l.start), let info = itemInfo(doc, l), let n = info.mark.number {
                moved.append((l.start + added, info.width, n))
            }
            changes.insert(MDEdit.Change(NSRange(location: at, length: 0), "\t"), at: 0)
            added += 1
        }
        let selectionAfter = map(selection, through: changes)
        changes = merged(u, changes)
        let after = apply(doc, changes)
        var items: [Int] = []
        var forced: [Int: Int] = [:]
        var inserted = Set<Int>()
        var virtualPrev: [Int: Int] = [:]
        for (k, m) in moved.enumerated() {
            guard let info = itemInfo(after, line(after.units, at: m.start)) else { continue }
            items.append(m.start)
            // The item that moved in starts a new level at 1 when nothing at that level comes before it.
            if previousItem(after, before: m.start, width: info.width) == nil { forced[m.start] = 1 } else { inserted.insert(m.start) }
            // Its old level closes the gap: the next item there follows the one above, or takes the moved one's number.
            // Once, from the last item that moved (a long selection would otherwise scan its whole length per item).
            guard k == moved.count - 1 else { continue }
            if let below = nextItem(after, after: m.start, width: m.oldWidth) {
                if let above = previousItem(after, before: m.start, width: m.oldWidth) {
                    items.append(above)
                    virtualPrev[below] = m.number
                } else {
                    items.append(below)
                    forced[below] = m.number
                }
            }
        }
        let renumber = items.isEmpty ? [] : renumberRuns(after, items: items, forcedStarts: forced, inserted: inserted,
                                                         virtualPrev: virtualPrev)
        return MDEdit(changes: changes + merged(after.units, renumber), selection: map(selectionAfter, through: renumber))
    }

    static func previousItem(_ doc: MarkdownDocument, before p: Int, width w: Int) -> Int? {
        let u = doc.units
        var q = line(u, at: p).start
        while q > 0 {
            let l = line(u, at: q - 1)
            q = l.start
            guard let info = itemInfo(doc, l) else {
                if isBlank(u, l) || indentWidth(u, l) <= w { return nil }
                continue
            }
            if info.width < w { return nil }
            if info.width == w { return l.start }
        }
        return nil
    }

    /// Shift-Tab: every line the selection covers loses one indent (a tab, or up to four spaces) after its quote
    /// markers (at the line start in code). Lines with no indent stay.
    public static func shiftTab(_ doc: MarkdownDocument, selection: NSRange) -> MDEdit {
        let u = doc.units
        let ls = lines(u, selection)
        var changes: [MDEdit.Change] = []
        var moved: [(start: Int, oldWidth: Int)] = []
        var removed = 0
        for l in ls {
            let from = indentPoint(doc, l)
            var k = from
            if k < l.end, u[k] == C.tab {
                k += 1
            } else {
                while k < l.end, k - from < 4, u[k] == C.space { k += 1 }
            }
            guard k > from else { continue }
            if let info = itemInfo(doc, l), info.mark.number != nil { moved.append((l.start - removed, info.width)) }
            changes.insert(MDEdit.Change(NSRange(location: from, length: k - from), ""), at: 0)
            removed += k - from
        }
        guard !changes.isEmpty else { return MDEdit(changes: [], selection: selection) }
        let selectionAfter = map(selection, through: changes)
        changes = merged(u, changes)
        let after = apply(doc, changes)
        var items: [Int] = []
        var forced: [Int: Int] = [:]
        var inserted = Set<Int>()
        for m in moved {
            guard itemInfo(after, line(after.units, at: m.start)) != nil else { continue }
            items.append(m.start)
            // It joins the numbering of the level it moved to (a first item there keeps its own number).
            inserted.insert(m.start)
            // Its old siblings below are now its children: they start again at 1.
            if let below = nextItem(after, after: m.start, width: m.oldWidth),
               previousItem(after, before: below, width: m.oldWidth) == nil {
                items.append(below)
                forced[below] = 1
            }
        }
        let renumber = items.isEmpty ? [] : renumberRuns(after, items: items, forcedStarts: forced, inserted: inserted)
        return MDEdit(changes: changes + merged(after.units, renumber), selection: map(selectionAfter, through: renumber))
    }

    // MARK: Pairs and wrapping

    /// What a typed character does to the characters around it: the shared pair rule of Markdown typing
    /// (`MarkdownTyping.pairAction` in NibEditing, the rich-text editor's, so notes and documents pair alike). This
    /// module only says where it may act (not in code) and turns its answer into source edits.
    public enum PairAction: Equatable, Sendable {
        case pair(open: String, close: String)
        case typeThrough
        case wrap(open: String, close: String)
    }

    /// `typed`, the characters before and after the caret on its line (nil at the line's edges), whether text is
    /// selected, and whether the character after the caret is a closer a rule put there.
    public typealias PairRule = @Sendable (_ typed: String, _ before: Character?, _ after: Character?, _ selection: Bool,
                                           _ autoCloserAfter: Bool) -> PairAction?
    /// The characters before and after the caret: true when Backspace removes both (an empty pair).
    public typealias PairDeleteRule = @Sendable (_ before: Character?, _ after: Character?) -> Bool

    /// The whole character that ends at `p` (a surrogate pair is one), on the line from `start`.
    static func character(_ u: [UInt16], endingAt p: Int, lineStart: Int) -> Character? {
        guard p > lineStart else { return nil }
        let a = p >= lineStart + 2 && UTF16.isTrailSurrogate(u[p - 1]) && UTF16.isLeadSurrogate(u[p - 2]) ? p - 2 : p - 1
        return String(decoding: u[a..<p], as: UTF16.self).first
    }

    /// The whole character that starts at `p`, before the line end `end`.
    static func character(_ u: [UInt16], startingAt p: Int, lineEnd end: Int) -> Character? {
        guard p < end else { return nil }
        let z = p + 1 < end && UTF16.isLeadSurrogate(u[p]) && UTF16.isTrailSurrogate(u[p + 1]) ? p + 2 : p + 1
        return String(decoding: u[p..<z], as: UTF16.self).first
    }

    /// A character typed with `selection`, decided by `pairs`: over a selection it may wrap it (the selection stays on
    /// the text, so a second `*` makes it bold); at a caret it may get its closer, or step over a closer a rule put
    /// there (`closers`). The third backtick at the start of a line adds the closing fence below. Nothing in code,
    /// math, comments or frontmatter, and no pair inside inline code. Nil: type the character as it is.
    public static func typed(_ typed: String, _ doc: MarkdownDocument, selection: NSRange, closers: [Int] = [],
                             pairs: PairRule) -> MDEdit? {
        let t = Array(typed.utf16)
        // Pairs and wraps apply in code, math and frontmatter too.
        guard t.count == 1 else { return nil }
        let u = doc.units
        let loc = selection.location
        if selection.length > 0 {
            // Over several lines only some markers wrap; the others replace the selection like any
            // character, then pair at the caret.
            if (selection.location..<selection.end).contains(where: { C.isLineEnd(u[$0]) }),
               !noteMultiLineWrapping.contains(typed) {
                let delete = MDEdit.Change(selection, "")
                let mid = apply(doc, [delete])
                let caret = NSRange(location: loc, length: 0)
                guard let rest = Self.typed(typed, mid, selection: caret, pairs: pairs) else { return nil }
                return MDEdit(changes: [delete] + rest.changes, selection: rest.selection, addedClosers: rest.addedClosers)
            }
            guard case .wrap(let open, let close)? = pairs(typed, nil, nil, true, false) else { return nil }
            // The closing character first, so the opening one's offset holds.
            let changes = [MDEdit.Change(NSRange(location: selection.end, length: 0), close),
                           MDEdit.Change(NSRange(location: loc, length: 0), open)]
            return MDEdit(changes: changes, selection: NSRange(location: loc + open.utf16.count, length: selection.length))
        }
        let l = line(u, at: loc)
        let before = character(u, endingAt: loc, lineStart: l.start)
        let after = character(u, startingAt: loc, lineEnd: l.end)
        if closers.contains(loc), case .typeThrough? = pairs(typed, before, after, false, true) {
            return MDEdit(changes: [], selection: NSRange(location: loc + (after.map { String($0).utf16.count } ?? 1), length: 0))
        }
        // A space right after an auto-paired `*` or `_` (`*|*`) drops the closer: `* ` starts a bullet, not a stray
        // `*` at the line end.
        if t[0] == C.space, closers.contains(loc), let b = before, let a = after, b == a, b == "*" || b == "_" {
            return MDEdit(changes: [MDEdit.Change(NSRange(location: loc, length: 1), " ")],
                          selection: NSRange(location: loc + 1, length: 0))
        }
        if t[0] == C.backtick, !isCodeBlock(doc, at: loc), let fence = fence(doc, caret: loc) { return fence }
        guard case .pair(let open, let close)? = pairs(typed, before, after, false, false) else { return nil }
        return MDEdit(changes: [MDEdit.Change(NSRange(location: loc, length: 0), open + close)],
                      selection: NSRange(location: loc + open.utf16.count, length: 0),
                      addedClosers: [loc + open.utf16.count])
    }

    /// The third backtick of a fence typed at the start of a line, outside code: the closing fence goes on the line
    /// below, the caret stays after the opening one (for the language). `caret` is where the line's backticks end
    /// before the backtick being typed at `caret`.
    static func fence(_ doc: MarkdownDocument, caret: Int) -> MDEdit? {
        let u = doc.units
        let l = line(u, at: caret)
        let indentEnd = firstNonSpace(u, l.start, l.end)
        guard !isCodeBlock(doc, at: l.start), width(u, l.start, indentEnd) <= 3 else { return nil }
        guard caret - indentEnd == 2, (indentEnd..<caret).allSatisfy({ u[$0] == C.backtick }) else { return nil }
        // Only the backticks may be on the line.
        guard caret == l.end else { return nil }
        // Never inside a list item or quote: only a line of its own.
        guard blockKind(doc, at: l.start) != .listItem else { return nil }
        let ending: String = {
            if l.next > l.end { return string(u, l.end, l.next) }
            return MarkdownFileText.string(for: MarkdownFileText.dominantLineEnding(u))
        }()
        let indent = string(u, l.start, indentEnd)
        let replaced = NSRange(location: indentEnd, length: l.end - indentEnd)
        let text = "```" + ending + indent + "```"
        return MDEdit(changes: [MDEdit.Change(replaced, text)], selection: NSRange(location: indentEnd + 3, length: 0))
    }

    /// Backspace with the caret between an empty pair (`deletes`, the note's rule): both go. Right after an ordered
    /// item's marker: the space goes, the line is no longer an item, and the items below number on from the one above.
    public static func backspace(_ doc: MarkdownDocument, selection: NSRange, deletes: PairDeleteRule) -> MDEdit? {
        let u = doc.units
        let loc = selection.location
        guard selection.length == 0, loc > 0, !C.isLineEnd(u[loc - 1]), !UTF16.isSurrogate(u[loc - 1]) else { return nil }
        if loc < u.count, !C.isLineEnd(u[loc]), !UTF16.isSurrogate(u[loc]),
           deletes(Character(UnicodeScalar(u[loc - 1])!), Character(UnicodeScalar(u[loc])!)),
           // Not a code span's own backticks (`` ` `` inside `` `a`` `b` ``): only an empty pair on its own.
           !(u[loc] == C.backtick && ((loc >= 2 && u[loc - 2] == C.backtick) || (loc + 1 < u.count && u[loc + 1] == C.backtick))) {
            return MDEdit(changes: [MDEdit.Change(NSRange(location: loc - 1, length: 2), "")],
                          selection: NSRange(location: loc - 1, length: 0))
        }
        let l = line(u, at: loc)
        guard !isCodeBlock(doc, at: loc), let info = itemInfo(doc, l), let n = info.mark.number,
              info.mark.taskOpen == nil, loc == info.mark.afterSpace else { return nil }
        let del = MDEdit.Change(NSRange(location: loc - 1, length: 1), "")
        var changes = [del]
        let after = apply(doc, changes)
        if let below = nextItem(after, after: l.start, width: info.width),
           let bn = itemInfo(after, line(after.units, at: below))?.mark.number {
            let above = previousItem(after, before: l.start, width: info.width)
                .flatMap { itemInfo(after, line(after.units, at: $0))?.mark.number }
            let start = above.map { $0 + 1 } ?? n
            if start != bn {
                changes += renumberRuns(after, items: [below], forcedStarts: [line(after.units, at: below).start: start])
            }
        }
        guard changes.count > 1 else { return nil }
        return MDEdit(changes: changes, selection: NSRange(location: loc - 1, length: 0))
    }

    /// Moves `closers` through an edit of `range` (old text) into `length` units, dropping those it replaced.
    public static func mapClosers(_ closers: [Int], through range: NSRange, newLength: Int) -> [Int] {
        closers.compactMap { p in
            if p < range.location { return p }
            if p >= range.end { return p + newLength - range.length }
            return nil
        }
    }

    /// The same for a text storage edit, whose edited range can be wider than the characters that changed (UIKit
    /// includes the character after a typed one when it fixes that one's attributes): only the units that differ
    /// between `old` (the text in `range` before) and `new` count, the common end trimmed first, so a character typed
    /// right before a closer leaves the closer standing.
    public static func mapClosers(_ closers: [Int], through range: NSRange, old: some Collection<UInt16>,
                                  new: some Collection<UInt16>) -> [Int] {
        let c = changed(range, old: old, new: new)
        return mapClosers(closers, through: c.range, newLength: c.newLength)
    }

    /// The units that really changed in a text storage edit reported over `range` (old text `old`, new `new`): the
    /// common end trimmed first, then the common start.
    public static func changed(_ range: NSRange, old: some Collection<UInt16>, new: some Collection<UInt16>)
        -> (range: NSRange, newLength: Int) {
        let a = Array(old), b = Array(new)
        var suffix = 0
        while suffix < a.count, suffix < b.count, a[a.count - 1 - suffix] == b[b.count - 1 - suffix] { suffix += 1 }
        var prefix = 0
        while prefix < a.count - suffix, prefix < b.count - suffix, a[prefix] == b[prefix] { prefix += 1 }
        return (NSRange(location: range.location + prefix, length: a.count - suffix - prefix), b.count - suffix - prefix)
    }

    /// Closers that still count for `selection`: those on the line the selection is on, wherever the caret is on it,
    /// so a closer typed after moving away and back still steps over. A selection over several
    /// lines keeps none.
    public static func liveClosers(_ closers: [Int], units: [UInt16], selection: NSRange) -> [Int] {
        let l = line(units, at: selection.location)
        guard selection.location + selection.length <= l.end else { return [] }
        return closers.filter { $0 >= l.start && $0 < l.end }
    }

    // MARK: Format keys

    static func tokenKind(_ marker: String) -> MDTokenKind? {
        switch marker {
        case "**", "__": .strong
        case "*", "_": .emphasis
        case "~~": .strike
        case "==": .highlight
        case "`": .code
        default: nil
        }
    }

    /// Cmd-K: `[selection]()` with the caret between the parentheses, or `[]()` with the caret between the brackets.
    public static func link(_ doc: MarkdownDocument, selection: NSRange) -> MDEdit? {
        guard !isCodeBlock(doc, at: selection.location) else { return nil }
        if selection.length == 0 {
            return MDEdit(changes: [MDEdit.Change(selection, "[]()")], selection: NSRange(location: selection.location + 1, length: 0))
        }
        let changes = [MDEdit.Change(NSRange(location: selection.end, length: 0), "]()"),
                       MDEdit.Change(NSRange(location: selection.location, length: 0), "[")]
        return MDEdit(changes: changes, selection: NSRange(location: selection.end + 3, length: 0))
    }

    /// Cmd-L on each line the selection covers: on one line, a line becomes a task
    /// (`- [ ] `, also in code, tables and headings), a list item gets a box, and a task's box toggles between open
    /// and done. Over several lines, tasks lose their box and the other lines get one. Rules and footnote definitions
    /// stay. Nil when no line changes.
    public static func toggleTask(_ doc: MarkdownDocument, selection: NSRange) -> MDEdit? {
        let u = doc.units
        var changes: [MDEdit.Change] = []
        let ls = lines(u, selection)
        let several = ls.count > 1
        for l in ls.reversed() {
            if several, isBlank(u, l) { continue }
            let code = isCodeBlock(doc, at: l.start)
            if !code {
                switch blockKind(doc, at: l.start) {
                case .thematicBreak?, .footnoteDefinition?: continue
                default: break
                }
            }
            let p = prefix(u, l)
            if !code, let m = p.list {
                if let open = m.taskOpen {
                    if several {
                        // `- [x] a` becomes `- a`.
                        let end = min(l.end, open + 3 + ((open + 3 < l.end && C.isSpace(u[open + 3])) ? 1 : 0))
                        changes.append(MDEdit.Change(NSRange(location: open, length: end - open), ""))
                    } else {
                        changes.append(MDEdit.Change(NSRange(location: open + 1, length: 1), m.checked ? " " : "x"))
                    }
                } else {
                    changes.append(MDEdit.Change(NSRange(location: m.afterSpace, length: 0), "[ ] "))
                }
            } else {
                let at = firstNonSpace(u, code ? l.start : p.quoteEnd, l.end)
                changes.append(MDEdit.Change(NSRange(location: at, length: 0), "- [ ] "))
            }
        }
        guard !changes.isEmpty else { return nil }
        var sel = selection
        for c in changes {
            // Text inserted at the caret goes before it.
            let a = map(sel.location, through: c), b = sel.length == 0 ? a : map(sel.end, through: c)
            sel = NSRange(location: a, length: b - a)
        }
        return MDEdit(changes: changes, selection: sel)
    }
}
