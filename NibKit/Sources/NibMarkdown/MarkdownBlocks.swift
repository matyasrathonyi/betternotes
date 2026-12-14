import Foundation

/// Splits source into blocks. Every block starts at a line start with no open construct, and how far it reaches
/// depends only on the text from its start onwards. That makes reparsing after an edit local: parse from the
/// block before the edit until a new block starts where an old one did (`MarkdownDocument.replace`).
struct MDBlockParser {
    let u: [UInt16]

    struct Line {
        var start: Int
        /// Content end, before the terminator.
        var end: Int
        /// Start of the next line (after `\n`, `\r\n` or `\r`).
        var next: Int
    }

    @inline(__always) func line(at p: Int) -> Line {
        var i = p
        let n = u.count
        while i < n, !C.isLineEnd(u[i]) { i += 1 }
        var next = i
        if next < n {
            if u[next] == C.cr, next + 1 < n, u[next + 1] == C.lf { next += 2 } else { next += 1 }
        }
        return Line(start: p, end: i, next: next)
    }

    /// Leading spaces and tabs: the index of the first other unit and the width (tab = 4 columns).
    @inline(__always) func indent(_ l: Line) -> (at: Int, width: Int) {
        var i = l.start, w = 0
        while i < l.end, C.isSpace(u[i]) { w += u[i] == C.tab ? 4 - (w % 4) : 1; i += 1 }
        return (i, w)
    }

    @inline(__always) func isBlank(_ l: Line) -> Bool { indent(l).at == l.end }

    /// The line before the one starting at `p`; nil at the start.
    func previousLine(_ p: Int) -> Line? {
        guard p > 0 else { return nil }
        var e = p
        if e > 0, u[e - 1] == C.lf { e -= 1 }
        if e > 0, u[e - 1] == C.cr { e -= 1 }
        var s = e
        while s > 0, !C.isLineEnd(u[s - 1]) { s -= 1 }
        return line(at: s)
    }

    /// Whether the last line with text before `p` is a list item or indented: an indented block at `p` belongs to
    /// that list (a nested item or a continuation), not to indented code, and an underline at a smaller indent is
    /// outside it.
    func continuesList(before p: Int) -> Bool {
        var q = p
        while let l = previousLine(q) {
            if isBlank(l) { q = l.start; continue }
            return listMarker(l) != nil || indent(l).1 >= 2
        }
        return false
    }

    /// Whether the block at `p` is read from the lines before it (an indented line, or a blank one before such a line):
    /// an edit above it may change its kind, so a reparse does not stop there.
    public func dependsOnLinesAbove(_ p: Int) -> Bool {
        guard p < u.count else { return false }
        let l = line(at: p)
        return isBlank(l) || indent(l).1 >= 2
    }

    // MARK: Line tests

    /// `#`..`######` then a space, a tab or the line end. Returns the level and the end of the marker
    /// (including following spaces).
    func atxHeading(_ l: Line) -> (level: Int, markerEnd: Int)? {
        let (i, w) = indent(l)
        guard w <= 3 else { return nil }
        var j = i
        while j < l.end, u[j] == C.hash { j += 1 }
        let level = j - i
        guard level >= 1, level <= 6, j == l.end || C.isSpace(u[j]) else { return nil }
        while j < l.end, C.isSpace(u[j]) { j += 1 }
        return (level, j)
    }

    /// Three or more of one of `*`, `-`, `_`, with spaces between and nothing else.
    func thematicBreak(_ l: Line) -> Bool {
        let (i, w) = indent(l)
        guard w <= 3, i < l.end else { return false }
        let ch = u[i]
        guard ch == C.star || ch == C.minus || ch == C.underscore else { return false }
        var count = 0
        for k in i..<l.end {
            if u[k] == ch { count += 1 } else if !C.isSpace(u[k]) { return false }
        }
        return count >= 3
    }

    /// `=` or `--` and longer runs (setext underline), only spaces around. One `-` is not one: alone it is
    /// the paragraph's text, with a space after it a list item.
    func setextUnderline(_ l: Line) -> Int? {
        let (i, w) = indent(l)
        guard w <= 3, i < l.end else { return nil }
        let ch = u[i]
        guard ch == C.equals || ch == C.minus else { return nil }
        var j = i
        while j < l.end, u[j] == ch { j += 1 }
        if ch == C.minus, j - i < 2 { return nil }
        while j < l.end, C.isSpace(u[j]) { j += 1 }
        guard j == l.end else { return nil }
        return ch == C.equals ? 1 : 2
    }

    struct Fence { var ch: UInt16; var count: Int }

    func fenceOpen(_ l: Line) -> Fence? {
        let (i, _) = indent(l)
        guard i < l.end else { return nil }
        let ch = u[i]
        guard ch == C.backtick || ch == C.tilde else { return nil }
        var j = i
        while j < l.end, u[j] == ch { j += 1 }
        let count = j - i
        guard count >= 3 else { return nil }
        if ch == C.backtick { for k in j..<l.end where u[k] == C.backtick { return nil } }
        return Fence(ch: ch, count: count)
    }

    func fenceCloses(_ l: Line, _ f: Fence) -> Bool {
        let (i, _) = indent(l)
        var j = i
        while j < l.end, u[j] == f.ch { j += 1 }
        guard j - i >= f.count else { return false }
        while j < l.end, C.isSpace(u[j]) { j += 1 }
        return j == l.end
    }

    @inline(__always) func startsWith(_ l: Line, at i: Int, _ a: UInt16, _ b: UInt16) -> Bool {
        i + 1 < l.end && u[i] == a && u[i + 1] == b
    }

    /// Whether `%%` or `$$` appears in `l` from `from` on.
    func contains2(_ l: Line, from: Int, _ ch: UInt16) -> Int? {
        var k = from
        while k + 1 < l.end {
            if u[k] == ch, u[k + 1] == ch { return k }
            k += 1
        }
        return nil
    }

    struct ListMarker {
        var markerStart: Int
        var markerEnd: Int      // after the bullet or number and its delimiter
        var contentStart: Int   // after the following space(s) and the task box
        var ordered: Bool
        var task: (open: Int, checked: Bool)?
    }

    func listMarker(_ l: Line) -> ListMarker? {
        let (i, _) = indent(l)
        guard i < l.end else { return nil }
        var j = i
        let ordered: Bool
        if u[i] == C.minus || u[i] == C.star || u[i] == C.plus {
            j = i + 1
            ordered = false
        } else if C.isDigit(u[i]) {
            while j < l.end, C.isDigit(u[j]), j - i < 9 { j += 1 }
            guard j < l.end, u[j] == C.dot || u[j] == C.rparen else { return nil }
            j += 1
            ordered = true
        } else {
            return nil
        }
        // A marker needs a space after it: `-` or `1.` alone is text, shown as typed.
        guard j < l.end, C.isSpace(u[j]) else { return nil }
        let markerEnd = j
        var c = j
        if c < l.end { c += 1 } // one space belongs to the marker
        var task: (Int, Bool)?
        // A task box needs a space after it: `- [ ]` alone shows its brackets.
        if c + 3 < l.end, u[c] == C.lbracket, u[c + 2] == C.rbracket, C.isSpace(u[c + 3]),
           !C.isLineEnd(u[c + 1]) {
            task = (c, u[c + 1] != C.space)
            c += 3
            if c < l.end { c += 1 }
        }
        return ListMarker(markerStart: i, markerEnd: markerEnd, contentStart: c, ordered: ordered,
                          task: task.map { (open: $0.0, checked: $0.1) })
    }

    func quoteMarker(_ l: Line) -> (start: Int, end: Int)? {
        let (i, w) = indent(l)
        guard w <= 3, i < l.end, u[i] == C.gt else { return nil }
        var j = i + 1
        if j < l.end, C.isSpace(u[j]) { j += 1 }
        return (i, j)
    }

    /// `[^id]:` at the line start; returns the end of the label including the colon and one space.
    func footnoteDefinition(_ l: Line) -> Int? {
        let (i, w) = indent(l)
        guard w <= 3, i + 3 < l.end, u[i] == C.lbracket, u[i + 1] == C.caret else { return nil }
        var j = i + 2
        while j < l.end, u[j] != C.rbracket, !C.isSpace(u[j]) { j += 1 }
        guard j > i + 2, j + 1 < l.end, u[j] == C.rbracket, u[j + 1] == C.colon else { return nil }
        var e = j + 2
        if e < l.end, C.isSpace(u[e]) { e += 1 }
        return e
    }

    /// Unescaped pipes outside code spans, as positions.
    func pipes(_ l: Line) -> [Int] {
        var out: [Int] = []
        var k = l.start
        var inCode = false
        while k < l.end {
            let c = u[k]
            if c == C.backslash { k += 2; continue }
            if c == C.backtick { inCode.toggle() }
            if c == C.pipe, !inCode { out.append(k) }
            k += 1
        }
        return out
    }

    /// `| :--- | ---: |` style delimiter row.
    func isDelimiterRow(_ l: Line) -> Bool {
        var k = l.start
        var dashes = 0, cells = 0, sawPipe = false, cellHasDash = false
        while k < l.end {
            let c = u[k]
            if c == C.pipe {
                sawPipe = true
                if cellHasDash { cells += 1 }
                cellHasDash = false
            } else if c == C.minus {
                dashes += 1; cellHasDash = true
            } else if c == C.colon || C.isSpace(c) {
            } else {
                return false
            }
            k += 1
        }
        if cellHasDash { cells += 1 }
        return dashes > 0 && cells >= 1 && (sawPipe || cells > 1)
    }

    func startsTable(_ l: Line) -> Bool {
        guard l.next > l.end, l.next < u.count, !pipes(l).isEmpty else { return false }
        let d = line(at: l.next)
        return d.end > d.start && isDelimiterRow(d) && containsPipe(d)
    }

    private func containsPipe(_ l: Line) -> Bool { (l.start..<l.end).contains { u[$0] == C.pipe } }

    /// Whether `l` starts a block that ends a paragraph above it.
    func interruptsParagraph(_ l: Line) -> Bool {
        if isBlank(l) { return true }
        if atxHeading(l) != nil || thematicBreak(l) || fenceOpen(l) != nil || quoteMarker(l) != nil { return true }
        if listMarker(l) != nil { return true }
        if footnoteDefinition(l) != nil { return true }
        let (i, _) = indent(l)
        if startsWith(l, at: i, C.dollar, C.dollar) || startsWith(l, at: i, C.percent, C.percent) { return true }
        if startsTable(l) { return true }
        return false
    }

    // MARK: Blocks

    /// Parses the block that starts at line start `p` (which must have no open construct).
    func block(at p: Int) -> MDBlock {
        let l = line(at: p)
        if isBlank(l) {
            return MDBlock(kind: .blank, range: NSRange(location: p, length: l.next - p), lineCount: 1)
        }
        let (ind, width) = indent(l)

        // Indented code: four columns or a tab, after a blank line or at the start, not in a list. Blank lines inside
        // belong to it; trailing ones do not.
        if width >= 4, previousLine(p).map(isBlank) ?? true, !continuesList(before: p) {
            var q = l.next, lines = 1, end = l.next, kept = 1
            while q < u.count, q > l.start {
                let m = line(at: q)
                if isBlank(m) {
                    lines += 1
                } else if indent(m).1 >= 4 {
                    lines += 1
                    end = m.next
                    kept = lines
                } else {
                    break
                }
                if m.next == q { break }
                q = m.next
            }
            return MDBlock(kind: .indentedCode, range: NSRange(location: p, length: end - p), lineCount: kept)
        }

        // Frontmatter: `---` as the very first line, closed by `---` or `...`.
        if p == 0, l.end - l.start >= 3, u[0] == C.minus, u[1] == C.minus, u[2] == C.minus,
           (3..<l.end).allSatisfy({ C.isSpace(u[$0]) }) {
            var q = l.next, lines = 1
            while q < u.count {
                let m = line(at: q)
                lines += 1
                let t = (m.start..<m.end).filter { !C.isSpace(u[$0]) }
                if t.count == 3, (u[t[0]] == C.minus && u[t[1]] == C.minus && u[t[2]] == C.minus)
                    || (u[t[0]] == C.dot && u[t[1]] == C.dot && u[t[2]] == C.dot), t.first == m.start {
                    let b = MDBlock(kind: .frontmatter, range: NSRange(location: p, length: m.next - p), lineCount: lines)
                    return b
                }
                if m.next == q { break }
                q = m.next
            }
        }

        if let f = fenceOpen(l) {
            var q = l.next, lines = 1, closeLine: Line?
            while q < u.count {
                let m = line(at: q)
                lines += 1
                if fenceCloses(m, f) { closeLine = m; q = m.next; break }
                if m.next == q { break }
                q = m.next
            }
            let range = NSRange(location: p, length: q - p)
            let open = NSRange(location: 0, length: l.end - p)
            var tokens: [MDToken] = []
            if let c = closeLine {
                let close = NSRange(location: c.start - p, length: c.end - c.start)
                // Both fence lines show while the caret is anywhere in the block, and stay hidden with it on the line
                // below. A delete that would reach a hidden fence line from outside moves the caret
                // onto it instead (`MarkdownEditing.hiddenFenceStop`), so no line break nobody sees is deleted.
                let whole = NSRange(location: 0, length: c.end - p)
                tokens.append(MDToken(kind: .fenceLine, range: NSRange(location: 0, length: c.end - p),
                                      syntax: [open, close], reveal: .lines(whole)))
            } else {
                tokens.append(MDToken(kind: .fenceLine, range: open, syntax: [open], reveal: .always))
            }
            return MDBlock(kind: .fence, range: range, lineCount: lines, tokens: tokens)
        }

        // `$$` and `%%` blocks: open on a line that does not close itself.
        for (ch, kind) in [(C.dollar, MDBlockKind.mathBlock), (C.percent, MDBlockKind.comment)]
        where startsWith(l, at: ind, ch, ch) {
            if contains2(l, from: ind + 2, ch) != nil {
                if kind == .mathBlock {
                    let line = NSRange(location: 0, length: l.end - p)
                    return MDBlock(kind: .mathBlock, range: NSRange(location: p, length: l.next - p), lineCount: 1,
                                   tokens: [MDToken(kind: .math, range: line, syntax: [line], reveal: .lines(line))])
                }
                break // a one-line `%% ... %%` is an inline comment in a paragraph
            }
            var q = l.next, lines = 1
            var closedAt: Int?
            while q < u.count {
                let m = line(at: q)
                lines += 1
                q = m.next
                if contains2(m, from: m.start, ch) != nil { closedAt = m.end; break }
                if m.next == m.start { break }
            }
            let whole = NSRange(location: 0, length: q - p), range = NSRange(location: p, length: q - p)
            // A closed `$$` block is typeset away from the caret (the app draws it); its source while the caret is on
            // one of its lines. An open one stays source.
            if kind == .mathBlock, let end = closedAt {
                let content = NSRange(location: 0, length: end - p)
                return MDBlock(kind: kind, range: range, lineCount: lines,
                               tokens: [MDToken(kind: .math, range: whole, syntax: [whole], reveal: .lines(content))])
            }
            let tk: MDTokenKind = kind == .mathBlock ? .math : .comment
            return MDBlock(kind: kind, range: range, lineCount: lines,
                           tokens: [MDToken(kind: tk, range: whole, syntax: [], reveal: .always)])
        }

        if let h = atxHeading(l) {
            var tokens: [MDToken] = []
            let lineR = NSRange(location: 0, length: l.end - p)
            // A heading with no text keeps its `#` shown.
            let emptyHeading = (h.markerEnd..<l.end).allSatisfy { C.isSpace(u[$0]) }
            tokens.append(MDToken(kind: .headingMarker(h.level), range: NSRange(location: ind - p, length: h.markerEnd - ind),
                                  syntax: [NSRange(location: ind - p, length: h.markerEnd - ind)],
                                  reveal: emptyHeading ? .always : .lines(lineR)))
            // Optional closing sequence: spaces then #s at the end.
            var e = l.end
            while e > h.markerEnd, C.isSpace(u[e - 1]) { e -= 1 }
            var s = e
            while s > h.markerEnd, u[s - 1] == C.hash { s -= 1 }
            var contentEnd = l.end
            if s < e, s > h.markerEnd, C.isSpace(u[s - 1]) {
                var cs = s
                while cs > h.markerEnd, C.isSpace(u[cs - 1]) { cs -= 1 }
                tokens.append(MDToken(kind: .headingMarker(h.level), range: NSRange(location: cs - p, length: l.end - cs),
                                      syntax: [NSRange(location: cs - p, length: l.end - cs)], reveal: .lines(lineR)))
                contentEnd = cs
            }
            MDInlineParser(u: u, base: p).parse(h.markerEnd..<contentEnd, into: &tokens)
            return finish(.heading(h.level), p, l.next, 1, tokens)
        }

        if thematicBreak(l) {
            let lineR = NSRange(location: 0, length: l.end - p)
            return MDBlock(kind: .thematicBreak, range: NSRange(location: p, length: l.next - p), lineCount: 1,
                           tokens: [MDToken(kind: .thematicBreak, range: lineR, syntax: [lineR], reveal: .lines(lineR))])
        }

        if quoteMarker(l) != nil {
            var q = p, lines = 0
            var tokens: [MDToken] = []
            var callout = false
            while q < u.count {
                let m = line(at: q)
                guard let qm = quoteMarker(m) else { break }
                lines += 1
                let lineR = NSRange(location: m.start - p, length: m.end - m.start)
                tokens.append(MDToken(kind: .quoteMarker, range: NSRange(location: qm.start - p, length: qm.end - qm.start),
                                      syntax: [NSRange(location: qm.start - p, length: qm.end - qm.start)],
                                      reveal: .lines(lineR)))
                var contentStart = qm.end
                // Nested levels (`> > `): each `>` hides like the first.
                while contentStart < m.end, u[contentStart] == C.gt {
                    var e = contentStart + 1
                    if e < m.end, C.isSpace(u[e]) { e += 1 }
                    tokens.append(MDToken(kind: .quoteMarker, range: NSRange(location: contentStart - p, length: e - contentStart),
                                          syntax: [NSRange(location: contentStart - p, length: e - contentStart)],
                                          reveal: .lines(lineR)))
                    contentStart = e
                }
                if lines == 1, let ce = calloutHeader(m, from: qm.end) {
                    callout = true
                    tokens.append(MDToken(kind: .calloutHeader, range: NSRange(location: qm.end - p, length: ce - qm.end),
                                          syntax: [], reveal: .always))
                    contentStart = ce
                }
                MDInlineParser(u: u, base: p).parse(contentStart..<m.end, into: &tokens)
                if m.next == q { break }
                q = m.next
            }
            return finish(callout ? .callout : .quote, p, q, lines, tokens)
        }

        if let fe = footnoteDefinition(l) {
            // `[^` and `]:` hide unless the caret touches the label; the id stays.
            var close = ind + 2
            while close < fe, u[close] != C.rbracket { close += 1 }
            let label = NSRange(location: ind - p, length: fe - ind)
            var tokens = [MDToken(kind: .footnoteLabel, range: label,
                                  syntax: [NSRange(location: ind - p, length: 2), NSRange(location: close - p, length: min(2, fe - close))],
                                  reveal: .touch)]
            MDInlineParser(u: u, base: p).parse(fe..<l.end, into: &tokens)
            return finish(.footnoteDefinition, p, l.next, 1, tokens)
        }

        if let lm = listMarker(l) {
            var tokens: [MDToken] = []
            let marker = NSRange(location: lm.markerStart - p, length: lm.contentStart - lm.markerStart)
            if let t = lm.task {
                let boxEnd = min(t.open + 3, l.end)
                tokens.append(MDToken(kind: .task(checked: t.checked), range: marker,
                                      syntax: [NSRange(location: lm.markerStart - p, length: boxEnd - lm.markerStart)],
                                      reveal: .marker(marker)))
            } else if lm.ordered {
                tokens.append(MDToken(kind: .ordered, range: marker, syntax: [], reveal: .always))
            } else {
                tokens.append(MDToken(kind: .bullet, range: marker,
                                      syntax: [NSRange(location: lm.markerStart - p, length: lm.markerEnd - lm.markerStart)],
                                      reveal: .marker(marker)))
            }
            MDInlineParser(u: u, base: p).parse(lm.contentStart..<l.end, into: &tokens)
            return finish(.listItem, p, l.next, 1, tokens)
        }

        if startsTable(l) {
            var q = p, lines = 0, rowsEnd = p
            var tokens: [MDToken] = []
            while q < u.count {
                let m = line(at: q)
                if lines >= 2, isBlank(m) || pipes(m).isEmpty || interruptsTableRow(m) { break }
                lines += 1
                rowsEnd = m.end
                let r = NSRange(location: m.start - p, length: m.end - m.start)
                if lines == 2 {
                    tokens.append(MDToken(kind: .tableDelimiterRow, range: r, syntax: [r], reveal: .always))
                } else {
                    tokens.append(MDToken(kind: .tableRow(header: lines == 1), range: r, syntax: [], reveal: .always))
                    var cellStart = m.start
                    for pp in pipes(m) {
                        let pr = NSRange(location: pp - p, length: 1)
                        tokens.append(MDToken(kind: .tablePipe, range: pr, syntax: [pr], reveal: .always))
                        MDInlineParser(u: u, base: p).parse(cellStart..<pp, into: &tokens)
                        cellStart = pp + 1
                    }
                    MDInlineParser(u: u, base: p).parse(cellStart..<m.end, into: &tokens)
                }
                if m.next == q { break }
                q = m.next
            }
            // Live Preview draws the grid and its cells are edited in place (`MDTableEditing`); the caret on the
            // delimiter row (typing a table by hand) shows the source.
            let delimiterLine = tokens.first { $0.kind == .tableDelimiterRow }?.range ?? NSRange(location: 0, length: rowsEnd - p)
            let span = MDReveal.lines(delimiterLine)
            for k in tokens.indices {
                switch tokens[k].kind {
                case .tablePipe, .tableDelimiterRow, .tableRow: tokens[k].reveal = span
                default: break
                }
            }
            return finish(.table, p, q, lines, tokens)
        }

        // Paragraph, possibly a setext heading.
        var q = l.next, lines = 1, last = l
        while q < u.count {
            let m = line(at: q)
            // Under a list's indented continuation, a less indented `-` line starts an item (CommonMark).
            if let level = setextUnderline(m), !(indent(l).1 >= 2 && indent(l).1 > indent(m).1 && continuesList(before: p)) {
                var tokens: [MDToken] = []
                let ur = NSRange(location: m.start - p, length: m.end - m.start)
                // The underline stays shown.
                tokens.append(MDToken(kind: .setextUnderline(level), range: ur, syntax: [ur], reveal: .always))
                MDInlineParser(u: u, base: p).parse(p..<last.end, into: &tokens)
                return finish(.setextHeading(level), p, m.next, lines + 1, tokens)
            }
            if interruptsParagraph(m) { break }
            lines += 1
            last = m
            if m.next == q { break }
            q = m.next
        }
        var tokens: [MDToken] = []
        MDInlineParser(u: u, base: p).parse(p..<last.end, into: &tokens)
        return finish(.paragraph, p, q, lines, tokens)
    }

    private func interruptsTableRow(_ l: Line) -> Bool {
        atxHeading(l) != nil || fenceOpen(l) != nil || quoteMarker(l) != nil || thematicBreak(l)
    }

    /// `[!type]` with an optional `+` or `-` after `>`; returns the end of the header marker.
    func calloutHeader(_ l: Line, from i: Int) -> Int? {
        guard i + 1 < l.end, u[i] == C.lbracket, u[i + 1] == C.bang else { return nil }
        var j = i + 2
        while j < l.end, u[j] != C.rbracket, !C.isSpace(u[j]) { j += 1 }
        guard j < l.end, u[j] == C.rbracket, j > i + 2 else { return nil }
        j += 1
        if j < l.end, u[j] == C.plus || u[j] == C.minus { j += 1 }
        return j
    }

    private func finish(_ kind: MDBlockKind, _ p: Int, _ end: Int, _ lines: Int, _ tokens: [MDToken]) -> MDBlock {
        MDBlock(kind: kind, range: NSRange(location: p, length: end - p), lineCount: lines,
                tokens: tokens.sorted { $0.range.location < $1.range.location })
    }
}
