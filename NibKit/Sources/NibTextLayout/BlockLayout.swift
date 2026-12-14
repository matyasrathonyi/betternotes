import CoreGraphics
import CoreText
import Foundation
import ImageIO
import NibFormat

/// Where image blocks get their size and pixels. Measuring asks only for sizes; drawing asks for images.
public struct TextAssets {
    public var size: (String) -> CGSize?
    public var image: (String) -> CGImage?

    public init(size: @escaping (String) -> CGSize?, image: @escaping (String) -> CGImage?) {
        self.size = size
        self.image = image
    }

    public static var none: TextAssets { TextAssets(size: { _ in nil }, image: { _ in nil }) }

    /// Images read with ImageIO from a package folder (`asset` is relative to it, as in `TextBlock.asset`).
    public static func folder(_ root: URL) -> TextAssets {
        func source(_ asset: String) -> CGImageSource? {
            CGImageSourceCreateWithURL(root.appending(path: asset) as CFURL, nil)
        }
        return TextAssets(size: { asset in
            guard let s = source(asset),
                  let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any],
                  let w = p[kCGImagePropertyPixelWidth] as? Double, let h = p[kCGImagePropertyPixelHeight] as? Double
            else { return nil }
            return CGSize(width: w, height: h)
        }, image: { asset in
            source(asset).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        })
    }
}

/// One typeset line, positioned inside its block: `x` from the block's left edge, `top` from the block's top.
struct LaidLine {
    let line: CTLine
    let x: Double
    let top: Double
    let height: Double
    /// Baseline, from the block's top.
    let baseline: Double
    let ascent: Double
    let descent: Double
}

/// One table row: its cells' lines, positioned from the row's top.
struct TableRow {
    let top: Double
    let height: Double
    let cells: [[LaidLine]]
}

enum Marker {
    case bullet, number(Int), check(Bool), toggle(collapsed: Bool)
}

enum Decoration { case none, quote, code }

/// A measured block: what to draw and the units a page break may fall between.
///
/// Units are lines for text blocks, rows for tables, and one unit for everything else. They are contiguous:
/// unit `i` covers `unitTops[i] ..< unitTops[i] + unitHeights[i]` from the block's top.
public final class TextBlockLayout: @unchecked Sendable {
    // Immutable after init; CTLine and CGImage values are immutable Core Foundation objects.
    public enum Kind: Sendable, Hashable { case text, table, atomic }

    public let blockIndex: Int
    public let blockID: String
    public let type: TextBlockType
    public let kind: Kind
    public let unitTops: [Double]
    public let unitHeights: [Double]
    public let spacingBefore: Double
    public let spacingAfter: Double
    public let keepsWithNext: Bool
    /// Lines (or rows) the block keeps together at the bottom and top of a page when split.
    public let minFirstUnits: Int
    public let minLastUnits: Int
    /// Tables: the height of the first row, which repeats at the top of each later page the table runs onto (0: none).
    public let repeatedHeader: Double

    let content: Content
    let width: Double

    enum Content {
        case text(lines: [LaidLine], marker: Marker?, decoration: Decoration, markerFont: CTFont)
        case table(rows: [TableRow], columnWidths: [Double])
        case image(asset: String?, size: CGSize, alt: String?)
        case divider
        case blank
        case columns([[(top: Double, layout: TextBlockLayout)]], columnWidth: Double, gap: Double)
    }

    public var height: Double { (unitTops.last ?? 0) + (unitHeights.last ?? 0) }
    public var unitCount: Int { unitHeights.count }

    init(blockIndex: Int, block: TextBlock, kind: Kind, units: [Double], spacing: (Double, Double), keepsWithNext: Bool,
         minFirst: Int, minLast: Int, content: Content, width: Double, repeatedHeader: Double = 0) {
        self.blockIndex = blockIndex
        self.blockID = block.id
        self.type = block.type
        self.kind = kind
        var tops: [Double] = []
        var y = 0.0
        for h in units { tops.append(y); y += h }
        self.unitTops = tops
        self.unitHeights = units
        self.spacingBefore = spacing.0
        self.spacingAfter = spacing.1
        self.keepsWithNext = keepsWithNext
        self.minFirstUnits = minFirst
        self.minLastUnits = minLast
        self.content = content
        self.width = width
        self.repeatedHeader = repeatedHeader
    }

    /// The list marker as text ("\u{2022}", "3.", "[x]", "[ ]", "\u{25B8}"), nil for blocks without one.
    public var markerText: String? {
        guard case .text(_, let marker?, _, _) = content else { return nil }
        return switch marker {
        case .bullet: "\u{2022}"
        case .number(let n): "\(n)."
        case .check(let done): done ? "[x]" : "[ ]"
        case .toggle: "\u{25B8}"
        }
    }

    /// The first line's baseline from the block's top, for text blocks. Nil for tables and atomic blocks, and for the
    /// table of contents, which the editor shows as one atomic view.
    public var firstBaseline: Double? {
        guard type != .toc, case .text(let lines, _, _, _) = content, let first = lines.first else { return nil }
        return first.baseline
    }

    /// The UTF-16 range of the block's text that each line holds (text blocks only, empty otherwise).
    public var lineRanges: [Range<Int>] {
        guard type != .toc, case .text(let lines, _, _, _) = content else { return [] }
        return lines.map {
            let r = CTLineGetStringRange($0.line)
            return r.location..<(r.location + r.length)
        }
    }

    /// Height of units `range`.
    public func height(of range: Range<Int>) -> Double {
        guard let first = range.first, let last = range.last else { return 0 }
        return unitTops[last] + unitHeights[last] - unitTops[first]
    }
}

/// Custom attributes Core Text carries through to its runs; the renderer draws them (Core Text does not draw
/// underline, strike or backgrounds).
extension NSAttributedString.Key {
    static let nibUnderline = NSAttributedString.Key("nib.layout.underline")
    static let nibStrike = NSAttributedString.Key("nib.layout.strike")
    static let nibBackground = NSAttributedString.Key("nib.layout.background")
    static let nibLink = NSAttributedString.Key("nib.layout.link")
    static let ctFont = NSAttributedString.Key(kCTFontAttributeName as String)
    static let ctColor = NSAttributedString.Key(kCTForegroundColorAttributeName as String)
}

/// Measures blocks with Core Text. One instance per layout pass (it caches fonts).
struct BlockMeasurer {
    let style: TextLayoutStyle
    let assets: TextAssets
    let maxBlockHeight: Double
    let fonts = FontCache()
    let headings: [(id: String, level: Int, text: String)]

    func measure(_ blocks: [TextBlock], width: Double) -> [TextBlockLayout] {
        var counters: [Int] = []
        var out: [TextBlockLayout] = []
        out.reserveCapacity(blocks.count)
        for (i, block) in blocks.enumerated() {
            // Numbering as the editor counts it (TextDocumentViewController.number(at:)): deeper blocks are skipped,
            // anything else at the same or a lower indent restarts the count.
            let level = block.indent
            if counters.count <= level { counters += Array(repeating: 0, count: level + 1 - counters.count) }
            for l in (level + 1)..<counters.count { counters[l] = 0 }
            counters[level] = block.type == .number ? counters[level] + 1 : 0
            out.append(measure(block, index: i, width: width, number: counters[level]))
        }
        return out
    }

    func measure(_ block: TextBlock, index: Int, width: Double, number: Int) -> TextBlockLayout {
        switch block.type {
        case .pageBreak:
            // Takes its line on the page it ends; nothing is drawn (no mark is printed).
            return TextBlockLayout(blockIndex: index, block: block, kind: .atomic, units: [EditorBlockHeights.pageBreakHeight],
                                   spacing: (0, 0), keepsWithNext: false, minFirst: 1, minLast: 1, content: .blank, width: width)
        case .divider:
            return TextBlockLayout(blockIndex: index, block: block, kind: .atomic, units: [EditorBlockHeights.dividerHeight],
                                   spacing: (0, 6), keepsWithNext: false, minFirst: 1, minLast: 1, content: .divider, width: width)
        case .image:
            let pixels = block.pixelSize.map { CGSize(width: $0.w, height: $0.h) } ?? block.asset.flatMap(assets.size)
            let size = EditorBlockHeights.imageSize(pixelSize: pixels, width: width, maxHeight: maxBlockHeight)
            return TextBlockLayout(blockIndex: index, block: block, kind: .atomic, units: [size.height],
                                   spacing: blockSpacing((4, 10), .image),
                                   keepsWithNext: false, minFirst: 1, minLast: 1,
                                   content: .image(asset: block.asset, size: size, alt: block.alt), width: width)
        case .table:
            return table(block, index: index, width: width)
        case .toc:
            return toc(block, index: index, width: width)
        case .columns:
            let cols = block.columns ?? []
            guard !cols.isEmpty else { break }
            let n = Double(cols.count)
            let colW = max(20, (width - style.columnGap * (n - 1)) / n)
            var placed: [[(top: Double, layout: TextBlockLayout)]] = []
            var tallest = 0.0
            for col in cols {
                var y = 0.0
                var stack: [(top: Double, layout: TextBlockLayout)] = []
                for (j, l) in measure(col, width: colW).enumerated() {
                    if j > 0 { y += l.spacingBefore }
                    stack.append((y, l))
                    y += l.height + l.spacingAfter
                }
                tallest = max(tallest, y)
                placed.append(stack)
            }
            let height = style.blockSizing == .editor ? EditorBlockHeights.columnsHeight(cols, width: width) : max(24, tallest)
            return TextBlockLayout(blockIndex: index, block: block, kind: .atomic, units: [height],
                                   spacing: blockSpacing((6, 6), .columns), keepsWithNext: false, minFirst: 1, minLast: 1,
                                   content: .columns(placed, columnWidth: colW, gap: style.columnGap), width: width)
        default: break
        }
        return text(block, index: index, width: width, number: number)
    }

    /// Space around a table, image or columns block: the print style's own, or in the page view the editor's
    /// paragraph spacing for the block (TextKit spaces an attachment's paragraph like any other).
    private func blockSpacing(_ printed: (Double, Double), _ type: TextBlockType) -> (Double, Double) {
        style.blockSizing == .editor ? style.spacing(for: type) : printed
    }

    // MARK: Text blocks

    private func text(_ block: TextBlock, index: Int, width: Double, number: Int) -> TextBlockLayout {
        let type = block.type
        let size = style.size(for: type)
        let bold = style.isBold(type), mono = style.isMono(type)
        let base = fonts.font(size: size, bold: bold, mono: mono, heading: bold)
        var color = style.isSecondary(type) ? TextLayoutStyle.secondary : (style.onDark ? TextLayoutStyle.inkOnDark : TextLayoutStyle.ink)
        let checkedDone = type == .check && block.checked == true
        if checkedDone { color = TextLayoutStyle.secondary }
        let s = NSMutableAttributedString(string: block.text, attributes: [.ctFont: base, .ctColor: color])
        if checkedDone, s.length > 0 { s.addAttribute(.nibStrike, value: true, range: NSRange(location: 0, length: s.length)) }
        applyRuns(block.runs, to: s, size: size, bold: bold, mono: mono)
        let p = style.paragraphMetrics(type: type, indent: block.indent, format: block.paragraphFormat)
        let lines = Self.typeset(s, width: width, first: p.firstLineHeadIndent, head: p.headIndent, tail: p.tailInset,
                            multiple: p.lineHeightMultiple, align: p.align, emptyFont: base)
        let marker: Marker? = switch type {
        case .bullet: .bullet
        case .number: .number(max(1, number))
        case .check: .check(block.checked == true)
        case .toggle: .toggle(collapsed: block.collapsed == true)
        default: nil
        }
        let decoration: Decoration = type == .quote ? .quote : (mono ? .code : .none)
        return TextBlockLayout(blockIndex: index, block: block, kind: .text, units: lines.map(\.height),
                               spacing: (p.spacingBefore, p.spacingAfter), keepsWithNext: style.keepsWithNext(type),
                               minFirst: style.orphanLines, minLast: style.widowLines,
                               content: .text(lines: lines, marker: marker, decoration: decoration,
                                              markerFont: fonts.font(size: style.bodySize)),
                               width: width)
    }

    private func applyRuns(_ runs: [TextRun], to s: NSMutableAttributedString, size: Double, bold: Bool, mono: Bool) {
        let len = s.length
        for run in runs {
            let start = max(0, min(run.start, len)), end = max(start, min(run.start + run.length, len))
            guard end > start else { continue }
            let r = NSRange(location: start, length: end - start)
            let code = run.extra["code"] == .bool(true)
            // As the editor shows them (App/TextDocument/TextBlocks.swift): only the offered families and sizes in range;
            // other stored values are kept in the file but drawn in the block's face.
            let family = run.font.flatMap { TextFonts.families.contains($0) ? $0 : nil }
            let ownSize = run.size.flatMap { TextFonts.sizeRange.contains($0) ? $0 : nil }
            let runSize = ownSize ?? size
            if run.bold == true || run.italic == true || ownSize != nil || family != nil || code {
                let f = fonts.font(size: code ? runSize - 1 : runSize, bold: bold || run.bold == true,
                                   italic: run.italic == true, mono: mono || code, name: code ? nil : family, heading: bold)
                s.addAttribute(.ctFont, value: f, range: r)
            }
            if run.underline == true { s.addAttribute(.nibUnderline, value: true, range: r) }
            if run.strike == true { s.addAttribute(.nibStrike, value: true, range: r) }
            if let c = run.rgba?.cgColor { s.addAttribute(.ctColor, value: c, range: r) }
            if let h = run.highlight?.cgColor { s.addAttribute(.nibBackground, value: h, range: r) }
            if code { s.addAttribute(.nibBackground, value: TextLayoutStyle.codeFill, range: r) }
            if let link = run.link, link.kind == .url, let u = link.url.flatMap(URL.init(string:)) {
                s.addAttribute(.nibLink, value: u, range: r)
                if run.rgba == nil { s.addAttribute(.ctColor, value: TextLayoutStyle.link, range: r) }
            }
        }
    }

    /// Breaks `s` into lines `width` wide (minus the indents) and stacks them from y 0.
    static func typeset(_ s: NSAttributedString, width: Double, first: Double, head: Double, tail: Double, multiple: Double,
                 align: TextAlign = .left, emptyFont: CTFont, startY: Double = 0) -> [LaidLine] {
        var lines: [LaidLine] = []
        var y = startY
        let length = s.length
        func add(_ line: CTLine, indent: Double, available: Double, isLast: Bool) {
            var line = line
            var a: CGFloat = 0, d: CGFloat = 0, l: CGFloat = 0
            let w = CTLineGetTypographicBounds(line, &a, &d, &l)
            if a + d <= 0 {
                a = CTFontGetAscent(emptyFont); d = CTFontGetDescent(emptyFont); l = CTFontGetLeading(emptyFont)
            }
            let natural = Double(a + d + l)
            // Not rounded: TextKit keeps fractional line heights, and the page view stacks the editor's lines on
            // this paginator's pages (rounding up drifted 0.67 pt a body line, about 18 pt by a page's bottom).
            let h = natural * multiple
            var x = indent
            // As TextKit aligns: the line without its trailing white space; justified stretches every line but the
            // paragraph's last (and lines ending in a line break).
            let used = w - CTLineGetTrailingWhitespaceWidth(line)
            switch align {
            case .center: x += max(0, (available - used) / 2)
            case .right: x += max(0, available - used)
            case .justified:
                let r = CTLineGetStringRange(line)
                let endsInBreak = r.length > 0 && [10, 13, 0x2028, 0x2029].contains((s.string as NSString).character(at: r.location + r.length - 1))
                if !isLast && !endsInBreak, let j = CTLineCreateJustifiedLine(line, 1, available) { line = j }
            default: break
            }
            lines.append(LaidLine(line: line, x: x, top: y, height: h, baseline: y + h - Double(d) - Double(l),
                                  ascent: Double(a), descent: Double(d)))
            y += h
        }
        guard length > 0 else {
            add(CTLineCreateWithAttributedString(s), indent: first, available: width - first - tail, isLast: true)
            return lines
        }
        let typesetter = CTTypesetterCreateWithAttributedString(s)
        var start = 0
        while start < length {
            let indent = start == 0 ? first : head
            let available = max(10, width - indent - tail)
            var count = CTTypesetterSuggestLineBreak(typesetter, start, available)
            if count <= 0 { count = 1 }
            add(CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count)), indent: indent, available: available,
                isLast: start + count >= length)
            start += count
        }
        return lines
    }

    // MARK: Tables

    /// The editor's table in every style (`EditorBlockHeights.tableRows`): cells wrap and each row is as tall as its
    /// tallest cell. Rows are the units a page break falls between.
    private func table(_ block: TextBlock, index: Int, width: Double) -> TextBlockLayout {
        let indent = style.listIndent * Double(block.indent)
        let tableWidth = max(40, width - indent)
        let (rows, widths) = EditorBlockHeights.tableRows(block.rows, formats: block.cellFormats, columnWeights: block.columnWidths,
                                                          width: tableWidth)
        return TextBlockLayout(blockIndex: index, block: block, kind: .table, units: rows.map(\.height),
                               spacing: blockSpacing((6, 10), .table),
                               keepsWithNext: false, minFirst: 1, minLast: 1,
                               content: .table(rows: rows, columnWidths: widths), width: width,
                               repeatedHeader: EditorBlockHeights.repeatsHeader(block) ? rows[0].height : 0)
    }

    /// `s` on one line, cut with an ellipsis where it passes `width`.
    private func oneLineCut(_ s: NSAttributedString, width: Double, font: CTFont) -> CTLine {
        let line = CTLineCreateWithAttributedString(s)
        guard CTLineGetTypographicBounds(line, nil, nil, nil) > width else { return line }
        let dots = CTLineCreateWithAttributedString(NSAttributedString(string: "\u{2026}", attributes: [.ctFont: font,
                                                                                                    .ctColor: TextLayoutStyle.ink]))
        return CTLineCreateTruncatedLine(line, max(1, width), .end, dots) ?? line
    }

    // MARK: Table of contents

    private func toc(_ block: TextBlock, index: Int, width: Double) -> TextBlockLayout {
        let font = fonts.font(size: style.bodySize - 1)
        if style.blockSizing == .editor { return editorToc(block, index: index, width: width, font: font) }
        var lines: [LaidLine] = []
        var y = 8.0
        let entries = headings.isEmpty ? [(id: "", level: 1, text: "Table of contents")] : headings
        for h in entries {
            let s = NSAttributedString(string: h.text, attributes: [.ctFont: font, .ctColor: TextLayoutStyle.secondary])
            let indent = Double(h.level - 1) * 20
            let more = Self.typeset(s, width: width, first: indent, head: indent, tail: 0, multiple: 1.4,
                               emptyFont: font, startY: y)
            lines += more
            y = (more.last.map { $0.top + $0.height } ?? y)
        }
        // The last unit carries the bottom padding so the block's height is the sum of its units.
        var heights = lines.map(\.height)
        heights[0] += 8
        heights[heights.count - 1] += 8
        let shifted = lines.enumerated().map { i, l in
            LaidLine(line: l.line, x: l.x, top: l.top, height: heights[i], baseline: l.baseline, ascent: l.ascent, descent: l.descent)
        }
        return TextBlockLayout(blockIndex: index, block: block, kind: .text, units: heights, spacing: (6, 10),
                               keepsWithNext: false, minFirst: 1, minLast: 1,
                               content: .text(lines: shifted, marker: nil, decoration: .none, markerFont: font), width: width)
    }

    /// The editor's table of contents: one row per heading, `EditorBlockHeights.tocEntryHeight` tall, each entry on
    /// one line; the padding rides on the first and last row so the block's height is the sum of its units.
    private func editorToc(_ block: TextBlock, index: Int, width: Double, font: CTFont) -> TextBlockLayout {
        let entries = headings.isEmpty ? [(id: "", level: 1, text: "Add headings to build a table of contents")] : headings
        let rowH = EditorBlockHeights.tocEntryHeight, pad = EditorBlockHeights.tocPadding
        let a = Double(CTFontGetAscent(font)), d = Double(CTFontGetDescent(font))
        var lines: [LaidLine] = []
        var heights: [Double] = []
        for (i, h) in entries.enumerated() {
            let indent = Double(h.level - 1) * 20
            let s = NSAttributedString(string: h.text, attributes: [.ctFont: font, .ctColor: TextLayoutStyle.secondary])
            let top = pad + Double(i) * rowH
            let baseline = top + (rowH - a - d) / 2 + a
            lines.append(LaidLine(line: oneLineCut(s, width: max(10, width - indent), font: font), x: indent, top: top,
                                  height: rowH, baseline: baseline, ascent: a, descent: d))
            heights.append(rowH)
        }
        heights[0] += pad
        heights[heights.count - 1] += pad
        return TextBlockLayout(blockIndex: index, block: block, kind: .text, units: heights, spacing: style.spacing(for: .toc),
                               keepsWithNext: false, minFirst: 1, minLast: 1,
                               content: .text(lines: lines, marker: nil, decoration: .none, markerFont: font), width: width)
    }
}
