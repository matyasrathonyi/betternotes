import Foundation

/// Which lines folding a line hides in Live Preview. Folding is the view's state: the file never changes.
///
/// - A heading hides every line after it up to the next heading of the same or a higher level, or the end, blank
///   lines included (a setext heading's fold starts after its underline).
/// - Any other line hides the lines right after it that are indented more (list children, continuation lines, an
///   indented line under a paragraph); blank lines between them go with them, blank lines after them do not.
/// - A line that would hide nothing is not foldable; nothing folds from inside code, math, comments or frontmatter.
public enum MarkdownFolding {
    public static func foldable(_ doc: MarkdownDocument, line start: Int) -> Bool {
        hiddenRange(doc, line: start) != nil
    }

    /// Whole lines, from the first hidden line's start to the end of the last one's terminator (or the note's end).
    public static func hiddenRange(_ doc: MarkdownDocument, line start: Int) -> NSRange? {
        let u = doc.units
        guard start >= 0, start < u.count else { return nil }
        let l = MarkdownEditing.line(u, at: start)
        guard !MarkdownEditing.isBlank(u, l), !MarkdownEditing.isCodeBlock(doc, at: l.start) else { return nil }
        if let bi = doc.blockIndex(at: l.start) {
            let b = doc.blocks[bi]
            switch b.kind {
            case .heading(let level), .setextHeading(let level):
                let from = b.range.end
                var to = u.count
                search: for next in doc.blocks[(bi + 1)...] {
                    switch next.kind {
                    case .heading(let n) where n <= level, .setextHeading(let n) where n <= level:
                        to = next.range.location
                        break search
                    default:
                        continue
                    }
                }
                return to > from ? NSRange(location: from, length: to - from) : nil
            default:
                break
            }
        }
        let base = indent(u, l)
        var q = l.next, end: Int?
        while q < u.count {
            let m = MarkdownEditing.line(u, at: q)
            if !MarkdownEditing.isBlank(u, m) {
                guard indent(u, m) > base else { break }
                end = m.next
            }
            if m.next == q { break }
            q = m.next
        }
        guard let end, end > l.next else { return nil }
        return NSRange(location: l.next, length: end - l.next)
    }

    /// The hidden ranges of all the folded lines, sorted and merged (a fold inside another one counts once).
    public static func hiddenRanges(_ doc: MarkdownDocument, folded starts: [Int]) -> [NSRange] {
        let ranges = starts.compactMap { hiddenRange(doc, line: $0) }.sorted { $0.location < $1.location }
        var out: [NSRange] = []
        for r in ranges {
            if let last = out.last, r.location <= last.end {
                out[out.count - 1] = NSRange(location: last.location, length: max(last.end, r.end) - last.location)
            } else {
                out.append(r)
            }
        }
        return out
    }

    /// The width of a line's indent after its quote markers, a tab as 4 columns.
    static func indent(_ u: [UInt16], _ l: MarkdownEditing.Line) -> Int {
        let from = MarkdownEditing.prefix(u, l).quoteEnd
        var i = from
        while i < l.end, C.isSpace(u[i]) { i += 1 }
        return MarkdownEditing.width(u, from, i)
    }
}
