import Foundation

/// Caret moves in a Markdown note. Pure functions of the text and the caret: the text view's key commands ask them
/// where the caret goes.
public enum MarkdownMotion {
    enum Category { case word, space, other }

    static func category(_ scalar: Unicode.Scalar) -> Category {
        if CharacterSet.whitespacesAndNewlines.contains(scalar) { return .space }
        if scalar == "_" || CharacterSet.alphanumerics.contains(scalar) { return .word }
        return .other
    }

    /// Option-Left and Option-Right: the first character is always crossed; after a space (or a line break) the run of
    /// spaces and then one group of the next kind (letters and digits, or punctuation); otherwise the rest of the first
    /// character's group. `hidden` (Live Preview: syntax not shown for the current selection) ends a move before it;
    /// a move that starts at hidden syntax crosses all of it.
    public static func group(_ doc: MarkdownDocument, from pos: Int, forward: Bool, hidden: [NSRange] = []) -> Int {
        let u = doc.units
        let n = u.count
        func isHidden(_ i: Int) -> Bool { hidden.contains { NSLocationInRange(i, $0) } }
        func pair(_ lead: UInt16, _ trail: UInt16) -> Unicode.Scalar {
            Unicode.Scalar(0x10000 + (UInt32(lead) - 0xD800) << 10 + (UInt32(trail) - 0xDC00)) ?? "?"
        }
        // The kind of character crossed by one step from `p`, and the position after the step (a CRLF and a
        // surrogate pair are one step each).
        func step(_ p: Int) -> (cat: Category, to: Int)? {
            if forward {
                guard p < n else { return nil }
                if u[p] == C.cr, p + 1 < n, u[p + 1] == C.lf { return (.space, p + 2) }
                if p + 1 < n, UTF16.isLeadSurrogate(u[p]), UTF16.isTrailSurrogate(u[p + 1]) {
                    return (category(pair(u[p], u[p + 1])), p + 2)
                }
                return (Unicode.Scalar(u[p]).map(category) ?? .other, p + 1)
            }
            guard p > 0 else { return nil }
            if u[p - 1] == C.lf, p >= 2, u[p - 2] == C.cr { return (.space, p - 2) }
            if p >= 2, UTF16.isTrailSurrogate(u[p - 1]), UTF16.isLeadSurrogate(u[p - 2]) {
                return (category(pair(u[p - 2], u[p - 1])), p - 2)
            }
            return (Unicode.Scalar(u[p - 1]).map(category) ?? .other, p - 1)
        }
        func index(_ p: Int) -> Int { forward ? p : p - 1 }

        guard let first = step(pos) else { return pos }
        if isHidden(index(pos)) {
            var p = pos
            while let s = step(p), isHidden(index(p)) { p = s.to }
            return p
        }
        var cat = first.cat
        var cur = first.to
        while let s = step(cur), !isHidden(index(cur)) {
            let next = s.cat
            if cat == .space { cat = next }
            guard cat == next else { break }
            cur = s.to
        }
        return cur
    }

    /// Where a line's text starts: after its quote markers, list marker and task box (not after a heading's `#`).
    /// The line start in code.
    public static func contentStart(_ doc: MarkdownDocument, line pos: Int) -> Int {
        let u = doc.units
        let l = MarkdownEditing.line(u, at: pos)
        if MarkdownEditing.isCodeBlock(doc, at: l.start) { return l.start }
        return min(MarkdownEditing.prefix(u, l).contentStart, l.end)
    }

    /// Home and Cmd-Left: to the start of the line's text when the caret is after it, otherwise to the line start, so a
    /// second press reaches the markers.
    public static func lineStart(_ doc: MarkdownDocument, from pos: Int) -> Int {
        let l = MarkdownEditing.line(doc.units, at: pos)
        let c = contentStart(doc, line: pos)
        return pos > c ? c : l.start
    }

    /// End and Cmd-Right: the line end.
    public static func lineEnd(_ doc: MarkdownDocument, from pos: Int) -> Int {
        MarkdownEditing.line(doc.units, at: pos).end
    }

    /// Cmd-Backspace: deletes back to the line start, markers included; at the line start, the
    /// line break before it.
    public static func lineStartForDelete(_ doc: MarkdownDocument, from pos: Int) -> Int {
        let u = doc.units
        let l = MarkdownEditing.line(u, at: pos)
        if pos > l.start { return l.start }
        guard l.start > 0 else { return 0 }
        return l.start >= 2 && u[l.start - 1] == C.lf && u[l.start - 2] == C.cr ? l.start - 2 : l.start - 1
    }

    /// Option-Up and Option-Down: to the start (end) of the line, or of the line before (after) when the caret is
    /// already there.
    public static func paragraph(_ doc: MarkdownDocument, from pos: Int, forward: Bool) -> Int {
        let u = doc.units
        let l = MarkdownEditing.line(u, at: pos)
        if forward {
            if pos < l.end { return l.end }
            guard l.next > l.end, l.next <= u.count else { return pos }
            return MarkdownEditing.line(u, at: l.next).end
        }
        if pos > l.start { return l.start }
        guard l.start > 0 else { return 0 }
        return MarkdownEditing.line(u, at: l.start - 1).start
    }

    /// Ranges of syntax Live Preview does not show as text for `selection`, on the lines from `range`.
    public static func hidden(_ doc: MarkdownDocument, in range: NSRange, selection: NSRange) -> [NSRange] {
        var out: [NSRange] = []
        for run in MarkdownStyler.runs(in: doc, range: range, selection: selection, mode: .livePreview) {
            switch run.style.syntax {
            case .hidden, .hiddenLine, .bullet, .task, .rule, .calloutIcon:
                if let last = out.last, last.location + last.length == run.range.location {
                    out[out.count - 1].length += run.range.length
                } else {
                    out.append(run.range)
                }
            // A table pipe is drawn (as a column line) and the source shows once the caret is in the table.
            case .none, .shown, .tableBar: break
            }
        }
        return out
    }
}
