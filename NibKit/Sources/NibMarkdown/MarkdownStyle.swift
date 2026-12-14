import Foundation

/// How one stretch of source looks. The editor maps this to fonts and colours; nothing here is UIKit.
public struct MDStyle: Hashable, Sendable {
    public enum Block: Hashable, Sendable {
        case body, heading(Int), code, math, comment, frontmatter, quote, callout, table, footnote, listItem
    }

    /// What a piece of syntax does in this state.
    public enum Syntax: Hashable, Sendable {
        /// Not syntax.
        case none
        /// Syntax shown, dimmed.
        case shown
        /// Syntax collapsed to nothing (no width).
        case hidden
        /// A whole line collapsed, terminator included (code fence lines).
        case hiddenLine
        /// The bullet character, drawn as a dot (keeps its width).
        case bullet
        /// `- [ ]`: the marker collapsed and the box drawn as a checkbox.
        case task(checked: Bool)
        /// `---` drawn as a rule (keeps its line).
        case rule
        /// A table pipe drawn as a line of the grid (keeps its width).
        case tableBar
        /// A callout's `[!type]` drawn as its icon, and its default title when the header has none (`MDCalloutLine`);
        /// the app gives the run the width it draws in.
        case calloutIcon
    }

    /// A table row drawn as a row of the grid (Live Preview, caret elsewhere); `none` everywhere else.
    public enum TableRow: Hashable, Sendable { case none, header, body }

    public var block: Block = .body
    public var strong = false
    public var emphasis = false
    public var strike = false
    public var highlight = false
    public var code = false
    public var link = false
    public var tag = false
    public var muted = false
    public var math = false
    public var syntax: Syntax = .none
    public var tableRow: TableRow = .none
    /// The grid's last row, its line break included: where the Mac ends the table with padding below it.
    public var tableLast = false
    /// The first unit of an image drawn in place of its syntax (Live Preview, caret elsewhere): it carries the
    /// picture's width and the picture (`MDImageRef`).
    public var image = false
    /// A footnote reference raised and set smaller (Live Preview).
    public var superscript = false
    /// Inline HTML `<u>` and `<sub>`.
    public var underline = false
    public var subscripted = false
    /// A callout drawn as a box (Live Preview, caret elsewhere): its kind and which of its lines this is.
    public var callout: MDCalloutLine?
    /// The first and last unit of inline code: where the editor pads its background (0.3 em each side).
    public var codeStart = false
    public var codeEnd = false
    /// The last unit of an external link whose destination is hidden (Live Preview): the editor draws an external-link
    /// icon after the text there.
    public var linkIcon = false
    /// What Live Preview underlines in a link: a `[text](destination)` link's text
    /// while its syntax is hidden, its destination (drawn in the link colour) while shown; a bare URL's text.
    public var linkLine = false
    /// A shown `[text](destination)` link's destination: the link colour, not the markers' faint one.
    public var linkTarget = false

    public init() {}
}

public enum MDMode: Sendable { case livePreview, source }

public struct MDStyleRun: Equatable, Sendable {
    public var range: NSRange
    public var style: MDStyle
}

public enum MarkdownStyler {
    /// A `[text](destination)` link whose destination has a scheme (`https://`, `mailto:`): an external link.
    static func isExternalLink(_ t: MDToken, units: [UInt16], blockStart b: Int) -> Bool {
        guard t.kind == .link, t.syntax.count == 2 else { return false }
        let r = t.syntax[1]
        guard r.length > 3, b + r.location + 1 < units.count, units[b + r.location + 1] == C.lparen else { return false }
        var i = b + r.location + 2
        let end = min(b + r.end - 1, units.count)
        if i < end, units[i] == C.lt { i += 1 }
        var scheme = 0
        while i + scheme < end, scheme < 32 {
            let c = units[i + scheme]
            let letter = (c >= 65 && c <= 90) || (c >= 97 && c <= 122)
            let other = scheme > 0 && ((c >= 48 && c <= 57) || c == C.plus || c == C.minus || c == C.dot)
            guard letter || other else { break }
            scheme += 1
        }
        guard scheme > 0, i + scheme < end, units[i + scheme] == C.colon else { return false }
        let name = String(decoding: units[i..<i + scheme], as: UTF16.self).lowercased()
        let slashes = i + scheme + 2 < end && units[i + scheme + 1] == C.slash && units[i + scheme + 2] == C.slash
        return slashes || name == "mailto"
    }

    /// Whether a token's syntax shows for this selection (absolute range) in Live Preview.
    public static func isRevealed(_ t: MDToken, blockStart b: Int, selection sel: NSRange?) -> Bool {
        switch t.reveal {
        case .always:
            return true
        case .touch:
            guard let sel else { return false }
            let r = t.range.shifted(b)
            // A caret touching either end reveals; a selection must overlap.
            if sel.length > 0 { return sel.location < r.end && sel.end > r.location }
            return sel.location <= r.end && sel.end >= r.location
        case .lines(let l):
            guard let sel else { return false }
            let r = l.shifted(b)
            return sel.location <= r.end && sel.end >= r.location
        case .eitherLine(let a, let c):
            guard let sel else { return false }
            let r1 = a.shifted(b), r2 = c.shifted(b)
            return (sel.location <= r1.end && sel.end >= r1.location) || (sel.location <= r2.end && sel.end >= r2.location)
        case .marker(let m):
            guard let sel else { return false }
            let r = m.shifted(b)
            if sel.length == 0 { return sel.location >= r.location && sel.location < r.end }
            return sel.location < r.end && sel.end > r.location
        }
    }

    /// Style runs for `block`, absolute ranges, covering the block exactly.
    public static func runs(for block: MDBlock, units: [UInt16], selection: NSRange?, mode: MDMode) -> [MDStyleRun] {
        let n = block.range.length
        let b = block.range.location
        var base = MDStyle()
        switch block.kind {
        case .heading(let l), .setextHeading(let l): base.block = .heading(l)
        case .fence, .indentedCode: base.block = .code
        case .mathBlock: base.block = .math; base.math = true
        case .comment: base.block = .comment; base.muted = true
        case .frontmatter: base.block = .frontmatter; base.muted = true
        case .quote: base.block = .quote
        case .callout: base.block = .callout
        case .table: base.block = .table
        case .footnoteDefinition: base.block = .footnote
        case .listItem: base.block = .listItem
        case .blank, .paragraph, .thematicBreak: break
        }
        var s = [MDStyle](repeating: base, count: n)

        func apply(_ r: NSRange, _ f: (inout MDStyle) -> Void) {
            let lo = max(0, r.location), hi = min(n, r.end)
            guard lo < hi else { return }
            for k in lo..<hi { f(&s[k]) }
        }

        for t in block.tokens {
            let shown = mode == .source || isRevealed(t, blockStart: b, selection: selection)
            switch t.kind {
            case .strong: apply(t.range) { $0.strong = true }
            case .emphasis: apply(t.range) { $0.emphasis = true }
            case .strike: apply(t.range) { $0.strike = true }
            case .highlight: apply(t.range) { $0.highlight = true }
            case .code:
                apply(t.range) { $0.code = true }
                if t.range.length > 0 {
                    apply(NSRange(location: t.range.location, length: 1)) { $0.codeStart = true }
                    apply(NSRange(location: t.range.end - 1, length: 1)) { $0.codeEnd = true }
                }
            case .math: apply(t.range) { $0.math = true }
            case .html(let tag):
                // The element's look on the text between its tags.
                if t.syntax.count == 2 {
                    apply(NSRange(location: t.syntax[0].end, length: t.syntax[1].location - t.syntax[0].end)) {
                        switch tag {
                        case .strong: $0.strong = true
                        case .emphasis: $0.emphasis = true
                        case .underline: $0.underline = true
                        case .strike: $0.strike = true
                        case .highlight: $0.highlight = true
                        case .code: $0.code = true
                        case .superscript: $0.superscript = true
                        case .subscripted: $0.subscripted = true
                        }
                    }
                }
            case .footnoteRef:
                // A footnote reference: superscript in Live Preview, all of it shown.
                apply(t.range) { $0.muted = true; if mode == .livePreview { $0.superscript = true } }
            case .comment, .inlineFootnote, .blockID, .calloutHeader, .footnoteLabel, .tablePipe,
                 .tableDelimiterRow, .ordered:
                apply(t.range) { $0.muted = true }
            case .link, .wikilink, .url, .autolink, .embed, .image:
                apply(t.range) { $0.link = true }
                if mode == .livePreview, t.kind != .image, t.kind != .embed {
                    if t.kind == .link, shown, t.syntax.count == 2, t.syntax[1].length > 3 {
                        let r = t.syntax[1]
                        apply(NSRange(location: r.location + 2, length: r.length - 3)) { $0.linkLine = true; $0.linkTarget = true }
                    } else {
                        apply(t.range) { $0.linkLine = true }
                    }
                }
                // The external-link icon goes after the link, its destination hidden or shown.
                if t.kind == .link, mode == .livePreview, t.range.length > 0, isExternalLink(t, units: units, blockStart: b) {
                    apply(NSRange(location: t.range.end - 1, length: 1)) { $0.linkIcon = true }
                }
                if (t.kind == .image || t.kind == .embed), !t.syntax.isEmpty, !shown, t.range.length > 0 {
                    apply(NSRange(location: t.range.location, length: 1)) { $0.image = true }
                }
            case .tag: apply(t.range) { $0.tag = true }
            case .tableRow(let header):
                if !shown { apply(t.range) { $0.tableRow = header ? .header : .body; if header { $0.strong = true } } }
            default: break
            }
            for r in t.syntax {
                switch t.kind {
                case .bullet:
                    apply(r) { $0.syntax = shown ? .shown : .bullet }
                case .task(let checked):
                    // A done item's text is struck through and dimmed in Live Preview, to its line end.
                    if checked, mode == .livePreview {
                        var textStart = r.end
                        while textStart < n, units[b + textStart] == 32 || units[b + textStart] == 9 { textStart += 1 }
                        var lineEnd = textStart
                        while lineEnd < n, units[b + lineEnd] != C.lf, units[b + lineEnd] != C.cr { lineEnd += 1 }
                        if lineEnd > textStart {
                            apply(NSRange(location: textStart, length: lineEnd - textStart)) { $0.strike = true; $0.muted = true }
                        }
                    }
                    if shown {
                        apply(r) { $0.syntax = .shown }
                    } else {
                        // `- ` collapses; `[ ]` becomes the box. A numbered task keeps its number.
                        let boxStart = r.end - 3
                        let ordered = C.isDigit(units[b + r.location])
                        apply(NSRange(location: r.location, length: boxStart - r.location)) {
                            if ordered { $0.muted = true } else { $0.syntax = .hidden }
                        }
                        apply(NSRange(location: boxStart, length: 3)) { $0.syntax = .task(checked: checked) }
                    }
                case .thematicBreak:
                    apply(r) { $0.syntax = shown ? .shown : .rule }
                case .fenceLine, .tableDelimiterRow:
                    if shown {
                        apply(r) { $0.syntax = .shown }
                    } else {
                        // The terminator collapses too, so the line takes no height.
                        var lineEnd = r.end
                        if lineEnd < n, units[b + lineEnd] == C.cr {
                            lineEnd += 1
                            if lineEnd < n, units[b + lineEnd] == C.lf { lineEnd += 1 }
                        } else if lineEnd < n, units[b + lineEnd] == C.lf {
                            lineEnd += 1
                        }
                        apply(NSRange(location: r.location, length: lineEnd - r.location)) { $0.syntax = .hiddenLine }
                    }
                case .tablePipe:
                    apply(r) { $0.syntax = shown ? .shown : .tableBar }
                case .math:
                    // Typeset by the app in the first line's place: the source keeps its look while shown; away, the
                    // first line hides and a block's other lines collapse.
                    guard !shown else { break }
                    var firstEnd = r.location
                    while firstEnd < r.end, units[b + firstEnd] != C.lf, units[b + firstEnd] != C.cr { firstEnd += 1 }
                    if firstEnd < r.end, units[b + firstEnd] == C.cr { firstEnd += 1 }
                    if firstEnd < r.end, units[b + firstEnd] == C.lf { firstEnd += 1 }
                    let isBlock = block.kind == .mathBlock
                    apply(NSRange(location: r.location, length: (isBlock ? firstEnd : r.end) - r.location)) { $0.syntax = .hidden }
                    if isBlock, firstEnd < r.end {
                        apply(NSRange(location: firstEnd, length: r.end - firstEnd)) { $0.syntax = .hiddenLine }
                    }
                default:
                    apply(r) { $0.syntax = shown ? .shown : .hidden }
                }
            }
        }
        if block.kind == .table, let last = s.lastIndex(where: { $0.tableRow != .none }) {
            var lo = last, hi = last + 1
            while lo > 0, units[b + lo - 1] != C.lf, units[b + lo - 1] != C.cr { lo -= 1 }
            while hi < n, units[b + hi - 1] != C.lf { hi += 1 }
            for k in lo..<hi { s[k].tableLast = true }
        }
        // Frontmatter shown as the Properties block: every line collapses (the editor draws the block in their place),
        // unless the caret is inside it, which Live Preview allows only when the YAML is edited as source.
        if block.kind == .frontmatter, mode == .livePreview, !frontmatterRevealed(block, selection: selection),
           MDFrontmatter.parse(units, block: block.range).valid {
            for k in 0..<n { s[k].syntax = .hiddenLine }
        }
        if block.kind == .callout, !calloutShowsSource(block, selection: selection, mode: mode) {
            styleCalloutBox(block, units: units, into: &s)
        }
        var out: [MDStyleRun] = []
        var start = 0
        for k in 1...max(1, n) where k == n || s[k] != s[start] {
            if n == 0 { break }
            out.append(MDStyleRun(range: NSRange(location: b + start, length: k - start), style: s[start]))
            start = k
        }
        return out
    }

    /// Whether the selection is inside frontmatter (Live Preview then shows its YAML): the caret before its last
    /// position. The first place after it is the text's start, where Live Preview puts the caret.
    public static func frontmatterRevealed(_ block: MDBlock, selection sel: NSRange?) -> Bool {
        guard let sel, block.kind == .frontmatter else { return false }
        return sel.location < block.range.location + block.range.length
    }

    /// Whether a table shows its source (Source mode, or the caret in it) rather than the grid.
    public static func tableShowsSource(_ block: MDBlock, selection: NSRange?, mode: MDMode) -> Bool {
        guard mode == .livePreview else { return true }
        guard let t = block.tokens.first(where: { $0.kind == .tableDelimiterRow }) else { return true }
        return isRevealed(t, blockStart: block.range.location, selection: selection)
    }

    /// Runs for every block that intersects `range`.
    public static func runs(in doc: MarkdownDocument, range: NSRange, selection: NSRange?, mode: MDMode) -> [MDStyleRun] {
        guard let first = doc.blockIndex(at: range.location) else { return [] }
        var out: [MDStyleRun] = []
        var i = first
        while i < doc.blocks.count, doc.blocks[i].range.location < max(range.end, range.location + 1) {
            out += runs(for: doc.blocks[i], units: doc.units, selection: selection, mode: mode)
            i += 1
        }
        return out
    }

    /// Blocks whose look changes when the selection moves from `old` to `new`: the editor restyles only these.
    public static func blocksToRestyle(_ doc: MarkdownDocument, from old: NSRange?, to new: NSRange?) -> [Int] {
        var idx = Set<Int>()
        for sel in [old, new].compactMap({ $0 }) {
            guard let a = doc.blockIndex(at: sel.location), let z = doc.blockIndex(at: sel.end) else { continue }
            // A caret at a block's first position can touch a token that ends the block before.
            for i in max(0, a - 1)...z { idx.insert(i) }
        }
        return idx.sorted().filter { i in
            let blk = doc.blocks[i]
            if blk.kind == .frontmatter,
               frontmatterRevealed(blk, selection: old) != frontmatterRevealed(blk, selection: new) { return true }
            return blk.tokens.contains { t in
                t.reveal != .always
                    && isRevealed(t, blockStart: blk.range.location, selection: old)
                    != isRevealed(t, blockStart: blk.range.location, selection: new)
            }
        }
    }
}
