import Foundation

/// Format > Paragraph Style in a Markdown note: heading 1 to 6 or none, bullet list, numbered list and code block.
/// Only the line prefixes change; the lines' text stays.
extension MarkdownEditing {
    /// `#` to `######` and a space before the line's text (after its quote markers and indent), replacing a heading
    /// marker already there; level 0 removes it. A list marker stays after the heading's (`# - item`).
    /// Several lines: blank ones are left alone.
    public static func setHeading(_ level: Int, _ doc: MarkdownDocument, selection: NSRange) -> MDEdit? {
        let u = doc.units
        let ls = lines(u, selection)
        let several = ls.count > 1
        let marker = level > 0 ? String(repeating: "#", count: min(6, level)) + " " : ""
        var changes: [MDEdit.Change] = []
        for l in ls.reversed() {
            if several, isBlank(u, l) { continue }
            let at = firstNonSpace(u, prefix(u, l).quoteEnd, l.end)
            var end = at
            while end < l.end, u[end] == C.hash, end - at < 7 { end += 1 }
            let hashes = end - at
            if hashes >= 1, hashes <= 6, end == l.end || C.isSpace(u[end]) {
                if end < l.end { end += 1 }
            } else {
                end = at
            }
            if string(u, at, end) == marker { continue }
            changes.append(MDEdit.Change(NSRange(location: at, length: end - at), marker))
        }
        return finish(changes, selection)
    }

    /// Bullets on every line the selection covers, or off when each of them is a bullet already (a task item is not:
    /// it becomes a plain bullet). A numbered or task item's marker is replaced; other lines get `- ` before their
    /// text (after quote markers and indent). Several lines: blank ones are left alone.
    public static func toggleBulletList(_ doc: MarkdownDocument, selection: NSRange) -> MDEdit? {
        let u = doc.units
        let ls = lines(u, selection)
        let several = ls.count > 1
        let considered = ls.filter { !(several && isBlank(u, $0)) }
        let allBullets = !considered.isEmpty && considered.allSatisfy { l in
            guard let m = prefix(u, l).list else { return false }
            return m.number == nil && m.taskOpen == nil
        }
        var changes: [MDEdit.Change] = []
        for l in considered.reversed() {
            let p = prefix(u, l)
            if allBullets, let m = p.list {
                changes.append(MDEdit.Change(NSRange(location: m.markerStart, length: m.afterSpace - m.markerStart), ""))
            } else if let m = p.list {
                guard m.number != nil || m.taskOpen != nil else { continue }
                changes.append(MDEdit.Change(NSRange(location: m.markerStart, length: p.contentStart - m.markerStart), "- "))
            } else {
                let at = firstNonSpace(u, p.quoteEnd, l.end)
                changes.append(MDEdit.Change(NSRange(location: at, length: 0), "- "))
            }
        }
        return finish(changes, selection)
    }

    /// Numbers on every line the selection covers, 1, 2, 3 from the top (blank lines skipped, the count goes on), or
    /// off when each of them is numbered already. A bullet or task item's marker is replaced (`- [ ] a` becomes
    /// `1. a`); other lines get the number before their text.
    public static func toggleNumberedList(_ doc: MarkdownDocument, selection: NSRange) -> MDEdit? {
        let u = doc.units
        let ls = lines(u, selection)
        let several = ls.count > 1
        let considered = ls.filter { !(several && isBlank(u, $0)) }
        let allNumbered = !considered.isEmpty && considered.allSatisfy { prefix(u, $0).list?.number != nil }
        var changes: [MDEdit.Change] = []
        for (i, l) in considered.enumerated().reversed() {
            let p = prefix(u, l)
            if allNumbered, let m = p.list {
                changes.append(MDEdit.Change(NSRange(location: m.markerStart, length: m.afterSpace - m.markerStart), ""))
                continue
            }
            let marker = "\(i + 1). "
            if let m = p.list {
                let r = NSRange(location: m.markerStart, length: p.contentStart - m.markerStart)
                if string(u, r.location, r.end) != marker { changes.append(MDEdit.Change(r, marker)) }
            } else {
                changes.append(MDEdit.Change(NSRange(location: firstNonSpace(u, p.quoteEnd, l.end), length: 0), marker))
            }
        }
        return finish(changes, selection)
    }

    /// The lines the selection covers between a fence line above and below them (` ``` `), whole lines with their
    /// quote markers and indent.
    public static func insertCodeBlock(_ doc: MarkdownDocument, selection: NSRange, lineEnding: String) -> MDEdit {
        let u = doc.units
        let ls = lines(u, selection)
        let first = ls.first!, last = ls.last!
        let close = MDEdit.Change(NSRange(location: last.end, length: 0), lineEnding + "```")
        let open = MDEdit.Change(NSRange(location: first.start, length: 0), "```" + lineEnding)
        // The selection's end at the last line's end stays before the closing fence; its start at the first line's
        // start goes after the opening one.
        var a = selection.location, b = selection.end
        a = map(a, through: close, stickToStart: true)
        b = map(b, through: close, stickToStart: true)
        a = map(a, through: open)
        b = map(b, through: open)
        return MDEdit(changes: [close, open], selection: NSRange(location: a, length: b - a))
    }

    /// Insert Table: a two-column table, a header and one row of empty cells,
    /// after the line the selection starts on, a blank line before it (none when that line is empty) and a line break
    /// after it; the caret at the table's start. The selection's text stays.
    public static func insertTable(_ doc: MarkdownDocument, selection: NSRange, lineEnding: String) -> MDEdit {
        let u = doc.units
        let l = line(u, at: min(selection.location, u.count))
        let row = "|     |     |"
        let table = row + lineEnding + "| --- | --- |" + lineEnding + row + lineEnding
        let before = (l.end == l.start ? "" : lineEnding) + lineEnding
        return MDEdit(changes: [MDEdit.Change(NSRange(location: l.end, length: 0), before + table)],
                      // In the first header cell, just after its pipe.
                      selection: NSRange(location: l.end + before.utf16.count + 1, length: 0))
    }

    /// Changes listed bottom to top, and the selection carried through them; nil when there are none.
    private static func finish(_ changes: [MDEdit.Change], _ selection: NSRange) -> MDEdit? {
        guard !changes.isEmpty else { return nil }
        var sel = selection
        for c in changes {
            let a = map(sel.location, through: c), b = sel.length == 0 ? a : map(sel.end, through: c)
            sel = NSRange(location: a, length: b - a)
        }
        return MDEdit(changes: changes, selection: sel)
    }
}
