import Foundation

/// Format keys in a Markdown note: Cmd-B, Cmd-I, strikethrough and highlight (`toggle`), Cmd-/ (`toggleComment`),
/// Cmd-Shift-K (`deleteLine`).
extension MarkdownEditing {
    /// Letters and digits: what "the word under the caret" is made of.
    static func isWordUnit(_ c: UInt16) -> Bool {
        guard let s = UnicodeScalar(c) else { return false }
        return CharacterSet.alphanumerics.contains(s)
    }

    /// The word around `p` on its line, or nil when neither side of `p` is a word character.
    static func word(_ u: [UInt16], at p: Int, _ l: Line) -> NSRange? {
        var a = p, z = p
        while a > l.start, isWordUnit(u[a - 1]) { a -= 1 }
        while z < l.end, isWordUnit(u[z]) { z += 1 }
        return z > a ? NSRange(location: a, length: z - a) : nil
    }

    /// `r` without spaces at either end.
    static func trimmed(_ u: [UInt16], _ r: NSRange) -> NSRange {
        var a = r.location, z = r.end
        while a < z, C.isSpace(u[a]) { a += 1 }
        while z > a, C.isSpace(u[z - 1]) { z -= 1 }
        return NSRange(location: a, length: z - a)
    }

    /// Cmd-B (`**`), Cmd-I (`*`), strikethrough (`~~`), highlight (`==`).
    /// - Over a selection on one line (spaces at its ends left out): markers just outside it, or at its own ends, come
    ///   off; a selection inside a token of this kind takes the token's markers off; one that starts inside a token
    ///   and ends past it (or the reverse) extends the token; otherwise it is wrapped. Over several lines each line's
    ///   part is wrapped.
    /// - At a caret: inside a token of this kind its markers come off, but right before its closing markers the caret
    ///   steps out; in a word the word is wrapped; elsewhere the pair goes in with the caret between.
    /// `*` and `**` also take `_` and `__` off.
    public static func toggle(_ marker: String, _ doc: MarkdownDocument, selection: NSRange) -> MDEdit? {
        let m = Array(marker.utf16)
        guard let ch = m.first else { return nil }
        let n = m.count
        let u = doc.units
        let kind = tokenKind(marker)
        let chars: [UInt16] = ch == C.star ? [C.star, C.underscore] : [ch]
        func runBack(_ from: Int, _ c: UInt16) -> Int { var k = from; while k > 0, u[k - 1] == c { k -= 1 }; return from - k }
        func runFwd(_ from: Int, _ c: UInt16) -> Int { var k = from; while k < u.count, u[k] == c { k += 1 }; return k - from }
        /// Whether a run of `c` marker characters holds this marker: `*` (italic) is in runs of 1 and 3, `**` in 2 and 3.
        func holds(_ c: Int) -> Bool { n == 1 && (ch == C.star) ? (c == 1 || c >= 3) : c >= n }
        func tokens(at p: Int) -> (MDBlock, [MDToken])? {
            guard let kind, let i = doc.blockIndex(at: p) else { return nil }
            let b = doc.blocks[i]
            return (b, b.tokens.filter { $0.kind == kind && $0.syntax.count == 2 })
        }
        func wrap(_ r: NSRange) -> MDEdit {
            MDEdit(changes: [MDEdit.Change(NSRange(location: r.end, length: 0), marker),
                             MDEdit.Change(NSRange(location: r.location, length: 0), marker)],
                   selection: NSRange(location: r.location + n, length: r.length))
        }

        if selection.length > 0 {
            let ls = lines(u, selection)
            if ls.count > 1 {
                // Each line's part, wrapped on its own (bottom to top so offsets hold).
                var parts: [NSRange] = []
                for l in ls {
                    let a = max(l.start, selection.location), z = min(l.end, selection.end)
                    guard z > a else { continue }
                    let t = trimmed(u, NSRange(location: a, length: z - a))
                    if t.length > 0 { parts.append(t) }
                }
                guard let first = parts.first, let last = parts.last else { return nil }
                var changes: [MDEdit.Change] = []
                for r in parts.reversed() {
                    changes.append(MDEdit.Change(NSRange(location: r.end, length: 0), marker))
                    changes.append(MDEdit.Change(NSRange(location: r.location, length: 0), marker))
                }
                let start = first.location + n
                let end = last.end + n * (2 * parts.count - 1)
                return MDEdit(changes: changes, selection: NSRange(location: start, length: end - start))
            }
            let s = trimmed(u, selection)
            guard s.length > 0 else { return nil }
            // Markers just outside the selection.
            for c in chars {
                let before = runBack(s.location, c), after = runFwd(s.end, c)
                if before > 0, after > 0, holds(before), holds(after) {
                    let changes = [MDEdit.Change(NSRange(location: s.end, length: n), ""),
                                   MDEdit.Change(NSRange(location: s.location - n, length: n), "")]
                    return MDEdit(changes: changes, selection: NSRange(location: s.location - n, length: s.length))
                }
            }
            // The selection is one whole token of this kind (`**word**`): its own markers go.
            if let (b, ts) = tokens(at: s.location),
               let t = ts.first(where: { $0.range.shifted(b.range.location) == s }) {
                let a = t.syntax[0].shifted(b.range.location), z = t.syntax[1].shifted(b.range.location)
                return MDEdit(changes: [MDEdit.Change(z, ""), MDEdit.Change(a, "")],
                              selection: NSRange(location: s.location, length: s.length - a.length - z.length))
            }
            if let (b, ts) = tokens(at: s.location) {
                // Whole tokens inside the selection: their markers go and the selection is wrapped as one
                // (`**a** and **b**` gives `**a and b**`).
                let whole = ts.filter { t in
                    let a = t.syntax[0].shifted(b.range.location), z = t.syntax[1].shifted(b.range.location)
                    return a.location >= s.location && z.end <= s.end
                }
                if !whole.isEmpty {
                    var inner: [MDEdit.Change] = []
                    for t in whole {
                        inner.append(MDEdit.Change(t.syntax[1].shifted(b.range.location), ""))
                        inner.append(MDEdit.Change(t.syntax[0].shifted(b.range.location), ""))
                    }
                    inner.sort { $0.range.location > $1.range.location }
                    let removed = inner.reduce(0) { $0 + $1.range.length }
                    let changes = [MDEdit.Change(NSRange(location: s.end, length: 0), marker)] + inner
                        + [MDEdit.Change(NSRange(location: s.location, length: 0), marker)]
                    return MDEdit(changes: changes, selection: NSRange(location: s.location + n, length: s.length - removed))
                }
                for t in ts {
                    let a = t.syntax[0].shifted(b.range.location), z = t.syntax[1].shifted(b.range.location)
                    let inside = { (p: Int) in p >= a.end && p <= z.location }
                    if inside(s.location), inside(s.end) {
                        // Inside the token: the token's markers come off.
                        let changes = [MDEdit.Change(z, ""), MDEdit.Change(a, "")]
                        return MDEdit(changes: changes, selection: map(s, through: changes))
                    }
                    if inside(s.location), s.end > z.end {
                        // From inside past its end: the token now ends where the selection does.
                        let changes = [MDEdit.Change(NSRange(location: s.end, length: 0), string(u, z.location, z.end)),
                                       MDEdit.Change(z, "")]
                        return MDEdit(changes: changes, selection: NSRange(location: s.location, length: s.length - z.length))
                    }
                    if s.location < a.location, inside(s.end) {
                        // From before it into it: the token now starts where the selection does.
                        let changes = [MDEdit.Change(a, ""),
                                       MDEdit.Change(NSRange(location: s.location, length: 0), string(u, a.location, a.end))]
                        return MDEdit(changes: changes, selection: NSRange(location: s.location + a.length, length: s.length - a.length))
                    }
                }
            }
            return wrap(s)
        }

        let loc = selection.location
        let l = line(u, at: loc)
        // An empty pair: `**|**`.
        if loc >= n, loc + n <= u.count, Array(u[(loc - n)..<loc]) == m, Array(u[loc..<(loc + n)]) == m,
           runBack(loc, ch) == n, runFwd(loc, ch) == n {
            return MDEdit(changes: [MDEdit.Change(NSRange(location: loc - n, length: 2 * n), "")],
                          selection: NSRange(location: loc - n, length: 0))
        }
        if let (b, ts) = tokens(at: loc),
           let t = ts.last(where: { t in
               let a = t.syntax[0].shifted(b.range.location), z = t.syntax[1].shifted(b.range.location)
               return loc >= a.end && loc <= z.location
           }) {
            let a = t.syntax[0].shifted(b.range.location), z = t.syntax[1].shifted(b.range.location)
            // Right before the closing markers: step out. Right after the opening ones: nothing happens.
            if loc == z.location { return MDEdit(changes: [], selection: NSRange(location: z.end, length: 0)) }
            if loc == a.end { return MDEdit(changes: [], selection: selection) }
            let changes = [MDEdit.Change(z, ""), MDEdit.Change(a, "")]
            return MDEdit(changes: changes, selection: NSRange(location: loc - a.length, length: 0))
        }
        // Touching a token from outside (right after its closing markers, right before its opening ones): nothing.
        if let (b, ts) = tokens(at: max(l.start, loc - 1)), ts.contains(where: { $0.syntax[1].shifted(b.range.location).end == loc }) {
            return MDEdit(changes: [], selection: selection)
        }
        if let (b, ts) = tokens(at: loc), ts.contains(where: { $0.syntax[0].shifted(b.range.location).location == loc }) {
            return MDEdit(changes: [], selection: selection)
        }
        if let w = word(u, at: loc, l) {
            let e = wrap(w)
            return MDEdit(changes: e.changes, selection: NSRange(location: loc + n + (loc == w.end ? n : 0), length: 0))
        }
        return MDEdit(changes: [MDEdit.Change(NSRange(location: loc, length: 0), marker + marker)],
                      selection: NSRange(location: loc + n, length: 0))
    }

    /// Cmd-/: a `%%` comment. Over a selection: `%%` just outside it come off, else it is wrapped (still selected). At a
    /// caret: a word is wrapped and selected; elsewhere `%%|%%`.
    public static func toggleComment(_ doc: MarkdownDocument, selection: NSRange) -> MDEdit? {
        let u = doc.units
        let mk = "%%"
        func isMarks(_ a: Int) -> Bool { a >= 0 && a + 2 <= u.count && u[a] == C.percent && u[a + 1] == C.percent }
        var s = selection
        let caret = selection.length == 0 ? selection.location : nil
        if s.length == 0 {
            let l = line(u, at: s.location)
            guard let w = word(u, at: s.location, l) else {
                return MDEdit(changes: [MDEdit.Change(s, mk + mk)], selection: NSRange(location: s.location + 2, length: 0))
            }
            s = w
        }
        if isMarks(s.location - 2), isMarks(s.end) {
            let changes = [MDEdit.Change(NSRange(location: s.end, length: 2), ""), MDEdit.Change(NSRange(location: s.location - 2, length: 2), "")]
            if let caret { return MDEdit(changes: changes, selection: NSRange(location: caret - 2, length: 0)) }
            return MDEdit(changes: changes, selection: NSRange(location: s.location - 2, length: s.length))
        }
        return MDEdit(changes: [MDEdit.Change(NSRange(location: s.end, length: 0), mk),
                                MDEdit.Change(NSRange(location: s.location, length: 0), mk)],
                      selection: NSRange(location: s.location + 2, length: s.length))
    }

    /// Cmd-Shift-K: the lines the selection covers go, with their line break; the caret keeps its column on the line
    /// that takes their place.
    public static func deleteLine(_ doc: MarkdownDocument, selection: NSRange) -> MDEdit? {
        let u = doc.units
        let ls = lines(u, selection)
        guard let first = ls.first, let last = ls.last else { return nil }
        let column = selection.end - line(u, at: selection.end).start
        var from = first.start
        let to = last.next
        var lastLine = false
        if to == last.end, from > 0 {
            // The last line of the note: the break before it goes instead, and the caret ends that line.
            from = line(u, at: from - 1).end
            lastLine = true
        }
        guard to > from else { return nil }
        let change = MDEdit.Change(NSRange(location: from, length: to - from), "")
        let after = apply(doc, [change])
        let target = line(after.units, at: min(from, after.length))
        let caret = lastLine ? target.end : min(target.start + column, target.end)
        return MDEdit(changes: [change], selection: NSRange(location: caret, length: 0))
    }
}

extension MarkdownEditing {
    /// A URL with a scheme (`https:`, `mailto:`), nothing else: no spaces.
    static func isPastedURL(_ s: String) -> Bool {
        guard let colon = s.firstIndex(of: ":"), colon != s.startIndex, s.index(after: colon) != s.endIndex,
              !s.contains(where: { $0.isWhitespace }) else { return false }
        let scheme = s[s.startIndex..<colon]
        guard let first = scheme.first, first.isASCII, first.isLetter else { return false }
        return scheme.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "+.-".contains($0)) }
    }

    /// Paste: a URL pasted over a selection on one line becomes `[selection](url)`, all of it selected, in code and
    /// inline code too. Nil: paste as it is.
    public static func paste(_ text: String, _ doc: MarkdownDocument, selection: NSRange) -> MDEdit? {
        let u = doc.units
        guard selection.length > 0, isPastedURL(text),
              !(selection.location..<selection.end).contains(where: { C.isLineEnd(u[$0]) }) else { return nil }
        let link = "[" + string(u, selection.location, selection.end) + "](" + text + ")"
        return MDEdit(changes: [MDEdit.Change(selection, link)],
                      selection: NSRange(location: selection.location, length: link.utf16.count))
    }
}
