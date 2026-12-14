import UIKit
import NibMarkdown

/// Live Preview grid tables wider than the column wrap to fit it (`MDTableWrap`, chosen over sideways
/// scrolling): the row's own characters stay in the text, hidden at a 0.01 pt font, each row one line as tall as its
/// tallest cell; `MarkdownLayoutFragment` draws the cells from the row's `MDTableWrap.Row` (carried on the row's
/// characters, `.mdTableWrap`), and `MarkdownTextView` places the caret, the selection and taps from it. The text
/// container stays simple, so typing in a long note stays fast.
extension NSAttributedString.Key {
    /// An `MDTableWrap.Row`: the row's cells as laid out to fit the column.
    nonisolated static let mdTableWrap = NSAttributedString.Key("nib.md.tableWrap")
}

/// Wide tables on the iPhone: wrapping to fit stops being readable below about six characters a column,
/// so on the phone a table keeps wrapping to fit only while every column can have that width; past it the table shows
/// as cards (`MDTableWrap.stacked`: each row a card of "header: value" lines, the header row the column names). The
/// iPad and the Mac keep plain wrap to fit. `-NibPhoneTableCards NO` brings plain
/// wrap to fit back on the phone.
enum PhoneTables {
    nonisolated static let cards: Bool = PhoneLayout.isPhoneAnywhere
        && (UserDefaults.standard.object(forKey: "NibPhoneTableCards") == nil || UserDefaults.standard.bool(forKey: "NibPhoneTableCards"))

    /// The narrowest readable column: six average characters of `font` and the cell's gutters.
    nonisolated static func readableColumn(_ font: UIFont) -> CGFloat {
        let six = ("abcdef" as NSString).size(withAttributes: [.font: font]).width
        return (six + 2 * MDTableWrap.gutter).rounded(.up)
    }
}

extension MarkdownTextView {
    /// The note's text view on TextKit 2. Its container is a plain one and stays simple: wide tables wrap.
    static func make() -> MarkdownTextView {
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        let layout = NSTextLayoutManager()
        layout.textContainer = container
        let content = NSTextContentStorage()
        content.addTextLayoutManager(layout)
        content.primaryTextLayoutManager = layout
        return MarkdownTextView(frame: .zero, textContainer: container)
    }
}

extension MarkdownNoteViewController {
    /// The column's left edge and width in the text view's coordinates.
    var tableColumn: (x: CGFloat, width: CGFloat) {
        let insets = textView.textContainerInset
        let padding = textView.textContainer.lineFragmentPadding
        return (insets.left + padding, max(0, textView.bounds.width - insets.left - insets.right - 2 * padding))
    }

    /// Lays grid `grid` out wrapped to the column and hides its rows' characters (attributes only). `s` holds the
    /// rows as styled, before any cell padding.
    func wrapTable(_ grid: MDTableGrid, in s: NSMutableAttributedString) {
        let rows: [[(text: NSAttributedString, range: NSRange)]] = grid.rows.map { row in
            row.cells.map { cell in
                (Self.coloursFromContext(s.attributedSubstring(from: cell)),
                 NSRange(location: cell.location - row.line.location, length: cell.length))
            }
        }
        let aligns: [MDTableWrap.Align] = grid.aligns.map { a in a == .right ? .right : a == .center ? .center : .left }
        let body = styles.bodyAttributes[.font] as? UIFont ?? .systemFont(ofSize: 17)
        let cards = PhoneTables.cards
        let laid = MDTableWrap.layout(rows: rows, lengths: grid.rows.map(\.line.length), header: 0, aligns: aligns,
                                      available: max(1, tableColumn.width - 1),
                                      minimum: cards ? PhoneTables.readableColumn(body) : MDTableWrap.minimumColumn,
                                      bodyLineHeight: body.lineHeight.rounded(.up), stack: cards)
        let hidden = UIFont.systemFont(ofSize: 0.01)
        for (row, layout) in zip(grid.rows, laid) where row.line.length > 0 && row.line.location + row.line.length <= s.length {
            let paragraph = NSMutableParagraphStyle()
            paragraph.minimumLineHeight = layout.height
            paragraph.maximumLineHeight = layout.height
            for key in [NSAttributedString.Key.kern, .backgroundColor, .underlineStyle, .strikethroughStyle, .baselineOffset, .mdDecoration] {
                s.removeAttribute(key, range: row.line)
            }
            s.addAttributes([.font: hidden, .foregroundColor: UIColor.clear, .mdTableWrap: layout], range: row.line)
            // The line break too: a paragraph has one style, and the storage gives the whole paragraph its first
            // character's at the next edit in it (the Mac's spelling checker marking a word), which counted as the user's
            // formatting (SpellMarkUndo: one Cmd-Z took back only the checker's step).
            s.addAttribute(.paragraphStyle, value: paragraph, range: (s.string as NSString).lineRange(for: row.line))
        }
    }

    /// `text` drawn in the colour the context is set to (`MarkdownLayoutFragment` sets each run's own colour, resolved
    /// for the appearance at the time it draws, so light and dark both read).
    static func coloursFromContext(_ text: NSAttributedString) -> NSAttributedString {
        let out = NSMutableAttributedString(attributedString: text)
        out.addAttribute(NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String), value: true,
                         range: NSRange(location: 0, length: out.length))
        return out
    }
}

/// Geometry of wrapped grid rows for the text view: where a row's cells are, from its characters.
extension MarkdownTextView {
    /// The wrapped row holding character `offset` (or ending at it) and the row's first character.
    func wrappedRow(at offset: Int) -> (row: MDTableWrap.Row, start: Int)? {
        let length = textStorage.length
        for at in [offset, offset - 1] where at >= 0 && at < length {
            // The row starts at its line's start (an attribute run can start inside it: a font fixed for an emoji).
            if let row = textStorage.attribute(.mdTableWrap, at: at, effectiveRange: nil) as? MDTableWrap.Row {
                let line = (textStorage.string as NSString).lineRange(for: NSRange(location: at, length: 0))
                if offset <= line.location + row.length { return (row, line.location) }
            }
        }
        return nil
    }

    /// The top left of row `start`'s column box in the text view's coordinates; nil while it is not laid out.
    func wrappedRowOrigin(_ start: Int) -> CGPoint? {
        guard let tlm = textLayoutManager, let loc = tlm.location(tlm.documentRange.location, offsetBy: start),
              let f = tlm.textLayoutFragment(for: loc) else { return nil }
        let top = f.textLineFragments.first?.typographicBounds.minY ?? 0
        return CGPoint(x: textContainerInset.left + textContainer.lineFragmentPadding,
                       y: textContainerInset.top + f.layoutFragmentFrame.minY + top)
    }

    /// The caret before character `offset` in a wrapped row, in the text view's coordinates.
    func wrappedCaretRect(_ offset: Int) -> CGRect? {
        guard let (row, start) = wrappedRow(at: offset), let origin = wrappedRowOrigin(start),
              let r = row.caret(at: offset - start) else { return nil }
        return CGRect(x: origin.x + r.minX - 1, y: origin.y + r.minY, width: 2, height: r.height)
    }

    /// The character nearest `point` when it lies on a wrapped row.
    func wrappedIndex(at point: CGPoint) -> Int? {
        guard let tlm = textLayoutManager else { return nil }
        let p = CGPoint(x: point.x - textContainerInset.left, y: point.y - textContainerInset.top)
        guard let f = tlm.textLayoutFragment(for: p), p.y >= f.layoutFragmentFrame.minY, p.y < f.layoutFragmentFrame.maxY
        else { return nil }
        let start = tlm.offset(from: tlm.documentRange.location, to: f.rangeInElement.location)
        guard start < textStorage.length, let (row, rowStart) = wrappedRow(at: start), rowStart == start,
              let origin = wrappedRowOrigin(start) else { return nil }
        return start + row.index(at: CGPoint(x: point.x - origin.x, y: point.y - origin.y))
    }

    /// Where Up or Down takes a caret that is in a wrapped row or would land in one: the line above or below in its
    /// cell, else past the row's edge at the caret's x (the next row's cell, or the text there). Nil for a selection or
    /// when no wrapped row is involved (UIKit moves the caret then).
    func wrappedVerticalMove(up: Bool) -> Int? {
        let at = selectedRange
        guard at.length == 0, let here = position(from: beginningOfDocument, offset: at.location) else { return nil }
        // Lay out the caret's paragraph and three on each side first: an edit in a wrapped row restyles its whole
        // table, and the frames read below must be the new ones.
        if let tlm = textLayoutManager {
            let ns = textStorage.string as NSString
            var lo = at.location, hi = at.location
            for _ in 0..<4 { lo = ns.lineRange(for: NSRange(location: max(0, lo - 1), length: 0)).location }
            for _ in 0..<4 where ns.length > 0 { hi = NSMaxRange(ns.lineRange(for: NSRange(location: min(hi, ns.length - 1), length: 0))) }
            if let a = tlm.location(tlm.documentRange.location, offsetBy: lo), let b = tlm.location(a, offsetBy: hi - lo),
               let r = NSTextRange(location: a, end: b) { tlm.ensureLayout(for: r) }
        }
        let caret = caretRect(for: here)
        let x = caret.midX
        if let (row, start) = wrappedRow(at: at.location), let origin = wrappedRowOrigin(start) {
            // Another line of the same cell, if there is one that way.
            let y = up ? caret.minY - 3 : caret.maxY + 3
            if let i = wrappedIndex(at: CGPoint(x: x, y: y)), i != at.location,
               let r = wrappedCaretRect(i), up ? r.maxY <= caret.minY + 0.5 : r.minY >= caret.maxY - 0.5 {
                return i
            }
            // Past the row's edge: the paragraph above or below (over a hidden delimiter row), at the caret's x: a
            // wrapped row's nearest line, or the ordinary line there.
            guard let next = paragraphFrame(besides: start, up: up) else { return nil }
            let edge = CGPoint(x: x, y: up ? next.maxY - 2 : next.minY + 2)
            if let i = wrappedIndex(at: edge) { return i }
            return super.closestPosition(to: edge).map { offset(from: beginningOfDocument, to: $0) }
        }
        // From the first or last line of ordinary text into a wrapped row above or below (over a delimiter row).
        let ns = textStorage.string as NSString
        let para = ns.lineRange(for: NSRange(location: min(at.location, max(0, ns.length - 1)), length: 0))
        guard let tlm = textLayoutManager, let loc = tlm.location(tlm.documentRange.location, offsetBy: para.location),
              let f = tlm.textLayoutFragment(for: loc) else { return nil }
        let frame = f.layoutFragmentFrame.offsetBy(dx: textContainerInset.left, dy: textContainerInset.top)
        guard up ? caret.minY - 3 < frame.minY : caret.maxY + 3 > frame.maxY else { return nil }
        guard let next = paragraphFrame(besides: para.location, up: up) else { return nil }
        return wrappedIndex(at: CGPoint(x: x, y: up ? next.maxY - 2 : next.minY + 2))
    }

    /// The text view frame of the paragraph above or below the one starting at `start`, skipping hidden ones (a
    /// table's delimiter row); nil at the text's start or end.
    func paragraphFrame(besides start: Int, up: Bool) -> CGRect? {
        guard let tlm = textLayoutManager else { return nil }
        let ns = textStorage.string as NSString
        var at = up ? start - 1 : NSMaxRange(ns.lineRange(for: NSRange(location: start, length: 0)))
        while at >= 0, at < ns.length {
            guard let loc = tlm.location(tlm.documentRange.location, offsetBy: at), let f = tlm.textLayoutFragment(for: loc)
            else { return nil }
            let frame = f.layoutFragmentFrame.offsetBy(dx: textContainerInset.left, dy: textContainerInset.top)
            if frame.height >= 1 { return frame }
            let r = ns.lineRange(for: NSRange(location: at, length: 0))
            at = up ? r.location - 1 : NSMaxRange(r)
        }
        return nil
    }

    /// Selection rects of `range` in the text view's coordinates: wrapped rows from their cells, the rest as UIKit
    /// lays it out. Nil when the range touches no wrapped row.
    func wrappedSelectionRects(_ range: NSRange) -> [UITextSelectionRect]? {
        guard range.length > 0 else { return nil }
        var parts: [(NSRange, MDTableWrap.Row?, Int)] = []
        var at = range.location
        let end = range.location + range.length
        var any = false
        while at < end {
            var r = NSRange()
            let row = at < textStorage.length ? textStorage.attribute(.mdTableWrap, at: at, longestEffectiveRange: &r,
                                                                       in: NSRange(location: at, length: end - at)) as? MDTableWrap.Row : nil
            if r.length == 0 { r = NSRange(location: at, length: end - at) }
            if row != nil { any = true }
            parts.append((r, row, row != nil ? (wrappedRow(at: at)?.start ?? at) : at))
            at = r.location + r.length
        }
        guard any else { return nil }
        let ns = textStorage.string as NSString
        var out: [WrapSelectionRect] = []
        for (r, row, start) in parts {
            // A row's line break: no rect (UIKit would put one at the hidden characters).
            if row == nil, (0..<r.length).allSatisfy({ [10, 13].contains(ns.character(at: r.location + $0)) }) { continue }
            if let row, let origin = wrappedRowOrigin(start) {
                let local = NSRange(location: r.location - start, length: r.length)
                out += row.selectionRects(local).map { WrapSelectionRect(rect: $0.offsetBy(dx: origin.x, dy: origin.y)) }
            } else if let a = position(from: beginningOfDocument, offset: r.location),
                      let b = position(from: beginningOfDocument, offset: r.location + r.length),
                      let tr = textRange(from: a, to: b) {
                out += super.selectionRects(for: tr).map { WrapSelectionRect(rect: $0.rect) }
            }
        }
        out.first?.isStart = true
        out.last?.isEnd = true
        return out
    }
}

/// A selection rect the text view hands UIKit for a wrapped row.
final class WrapSelectionRect: UITextSelectionRect {
    private let r: CGRect
    var isStart = false
    var isEnd = false
    init(rect: CGRect) { r = rect }
    override var rect: CGRect { r }
    override var writingDirection: NSWritingDirection { .natural }
    override var containsStart: Bool { isStart }
    override var containsEnd: Bool { isEnd }
    override var isVertical: Bool { false }
}
