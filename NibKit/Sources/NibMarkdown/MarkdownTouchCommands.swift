import Foundation

/// The Markdown note's commands that only the touch row reaches (the iPhone and iPad row over the keyboard):
/// Toggle blockquote, Add internal link, Add internal embed and Add tag. Inline code is `toggle("`")`, the same
/// command as bold with a backtick.
extension MarkdownEditing {
    /// Toggle blockquote: when every line the selection covers is quoted (blank lines count), each loses its first
    /// quote marker (up to three spaces, `>` and one space after it); otherwise each line that is not quoted gets `> `
    /// at its very start (before any indent), blank lines too, and quoted lines stay. A caret moves with its line's
    /// text. Nil when nothing changes.
    public static func toggleQuote(_ doc: MarkdownDocument, selection: NSRange) -> MDEdit? {
        let u = doc.units
        let ls = lines(u, selection)
        let marks = ls.map { quoteMarker(u, $0) }
        let allQuoted = marks.allSatisfy { $0 > 0 }
        var changes: [MDEdit.Change] = []
        for (l, n) in zip(ls, marks).reversed() {
            if allQuoted {
                changes.append(MDEdit.Change(NSRange(location: l.start, length: n), ""))
            } else if n == 0 {
                changes.append(MDEdit.Change(NSRange(location: l.start, length: 0), "> "))
            }
        }
        guard !changes.isEmpty else { return nil }
        var sel = selection
        for c in changes {
            let a = map(sel.location, through: c), b = sel.length == 0 ? a : map(sel.end, through: c)
            sel = NSRange(location: a, length: b - a)
        }
        return MDEdit(changes: changes, selection: sel)
    }

    /// The quote marker on a line (`/^\s{0,3}>(\s*)/`): its length up to and with the `>`, plus one space when
    /// the white space after it, less whole four-space runs, starts with one. 0: the line is not quoted.
    static func quoteMarker(_ u: [UInt16], _ l: Line) -> Int {
        var j = l.start, spaces = 0
        while j < l.end, C.isSpace(u[j]), spaces < 3 { j += 1; spaces += 1 }
        guard j < l.end, u[j] == C.gt else { return 0 }
        j += 1
        let marker = j - l.start
        // The white space after `>`, less leading runs of four spaces; one more when what is left starts with a space.
        var k = j
        while k + 4 <= l.end, u[k] == C.space, u[k + 1] == C.space, u[k + 2] == C.space, u[k + 3] == C.space { k += 4 }
        return k < l.end && u[k] == C.space ? marker + 1 : marker
    }

    /// Add internal link (`[[` and `]]`) or Add internal embed (`![[` and `]]`) around the selection, the caret just
    /// before `]]`.
    public static func wikilink(_ doc: MarkdownDocument, selection: NSRange, embed: Bool = false) -> MDEdit {
        let open = embed ? "![[" : "[["
        let u = doc.units
        let inner = string(u, selection.location, selection.end)
        let caret = selection.location + open.utf16.count + selection.length
        return MDEdit(changes: [MDEdit.Change(selection, open + inner + "]]")], selection: NSRange(location: caret, length: 0))
    }

    /// Add tag: `#` at the selection's start (the selection stays as text), the caret after it.
    public static func insertTag(_ doc: MarkdownDocument, selection: NSRange) -> MDEdit {
        MDEdit(changes: [MDEdit.Change(NSRange(location: selection.location, length: 0), "#")],
               selection: NSRange(location: selection.location + 1, length: 0))
    }
}

/// Which of the touch row's formats hold at the selection, shown as selected buttons.
/// Inline: the caret, or both ends of the selection, inside one token of the kind. Lines: every line the
/// selection covers (blank ones left out over several lines, except for quotes).
public struct MDActiveFormats: Equatable, Sendable {
    public var bold = false, italic = false, strike = false, highlight = false, code = false
    public var quote = false, bulletList = false, numberedList = false, checkedTask = false
    /// The heading level every line has (0: none, or not the same on every line).
    public var heading = 0
    public init() {}
}

extension MarkdownEditing {
    public static func activeFormats(_ doc: MarkdownDocument, selection: NSRange) -> MDActiveFormats {
        let u = doc.units
        var out = MDActiveFormats()
        guard selection.location <= u.count, selection.end <= u.count else { return out }
        if let i = doc.blockIndex(at: selection.location),
           !isCodeBlock(doc, at: selection.location) {
            let b = doc.blocks[i]
            for t in b.tokens where t.syntax.count == 2 {
                let a = t.syntax[0].shifted(b.range.location), z = t.syntax[1].shifted(b.range.location)
                let inside = { (p: Int) in p >= a.end && p <= z.location }
                guard inside(selection.location), inside(selection.end) else { continue }
                switch t.kind {
                case .strong: out.bold = true
                case .emphasis: out.italic = true
                case .strike: out.strike = true
                case .highlight: out.highlight = true
                case .code: out.code = true
                default: break
                }
            }
        }
        let ls = lines(u, selection)
        out.quote = ls.allSatisfy { quoteMarker(u, $0) > 0 }
        let considered = ls.count > 1 ? ls.filter { !isBlank(u, $0) } : ls
        guard !considered.isEmpty else { return out }
        let marks = considered.map { prefix(u, $0).list }
        out.bulletList = marks.allSatisfy { $0 != nil && $0?.number == nil && $0?.taskOpen == nil }
        out.numberedList = marks.allSatisfy { $0?.number != nil }
        out.checkedTask = marks.allSatisfy { $0?.taskOpen != nil && $0?.checked == true }
        var level = -1
        for l in considered {
            // `^([>\s]*)(#{1,6} )?`: quote markers and white space, then the heading marker.
            var j = l.start
            while j < l.end, u[j] == C.gt || C.isSpace(u[j]) { j += 1 }
            var k = j
            while k < l.end, u[k] == C.hash, k - j < 7 { k += 1 }
            let n = k - j
            let here = n >= 1 && n <= 6 && k < l.end && u[k] == C.space ? n : 0
            if here == 0 || (level > 0 && here != level) { level = 0; break }
            level = here
        }
        out.heading = max(0, level)
        return out
    }
}
