import CoreGraphics
import CoreText
import Foundation
import NibFormat
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Heights of the blocks the text editor shows as one view (tables, images, dividers, the table of contents, columns): one rule
/// that the editor (App/TextDocument/TextBlocks.swift, `BlockAttachment.height`) and the paginator (`TextPaginator`, page
/// view and PDF) both use, so a page break falls in the same place on both.
///
/// The editor's table is a grid of equal columns whose cell text wraps: each row is as tall as its
/// tallest cell and at least 40 pt, inside a 1 pt border. Its table of contents is one 28 pt row per heading with 8 pt
/// above and below.
public enum EditorBlockHeights {
    /// A row's least height, what a row of one-line cells takes.
    public static let tableMinRowHeight = 40.0
    /// The grid's border, top and bottom together.
    public static let tableBorder = 2.0
    /// Space between a cell's edges and its text, left and right, and above and below.
    public static let tableCellPaddingX = 8.0
    public static let tableCellPaddingY = 10.0
    public static let tableCellFontSize = 16.0
    /// The narrowest a column can be dragged.
    public static let tableMinColumnWidth = 40.0
    public static let dividerHeight = 24.0
    /// A page break's line in the editor (pageless, and at the bottom of its page in the page view).
    public static let pageBreakHeight = 24.0
    public static let tocEntryHeight = 28.0
    public static let tocPadding = 8.0
    public static let minImageHeight = 40.0

    // MARK: Tables

    /// The cells the editor shows: a table without rows is the new 2 x 2 table, and every row is as long as the longest
    /// (empty cells added at the end), with at least one column.
    public static func tableGrid(_ rows: [[String]]?) -> [[String]] {
        guard let rows, !rows.isEmpty else { return [["", ""], ["", ""]] }
        let columns = max(1, rows.map(\.count).max() ?? 1)
        return rows.map { $0.count == columns ? $0 : $0 + Array(repeating: "", count: columns - $0.count) }
    }

    /// The cell face: the system font at 16 pt, semibold in the first (header) row. The platform's font class gives
    /// the same face the editor's cells use (`UIFont.systemFont(ofSize:weight:)`).
    public static func tableCellFont(header: Bool) -> CTFont { tableCellFont(header: header, bold: false, italic: false) }

    /// A cell run's face (`TextCellFormat.runs`): the cell face with bold (the system font at weight bold), italic, an
    /// offered family (`TextFonts.families`) and a size in `TextFonts.sizeRange`. The editor's cells show these same
    /// fonts, so a cell breaks its lines in the same places in the editor, the page view and the PDF.
    public static func tableCellFont(header: Bool, bold: Bool, italic: Bool, family: String? = nil, size: Double? = nil) -> CTFont {
        let family = family.flatMap { TextFonts.families.contains($0) ? $0 : nil }
        let size = size.flatMap { TextFonts.sizeRange.contains($0) ? $0 : nil } ?? tableCellFontSize
        let key = CellFontKey(header: header, bold: bold, italic: italic, family: family, size: size)
        cellFontLock.lock()
        defer { cellFontLock.unlock() }
        if let f = cellFontCache[key] { return f }
        var f: CTFont
        if let family {
            f = TextFonts.font(family: family, size: size, bold: bold || header, italic: italic)
        } else {
            f = systemFont(size: size, weight: bold ? 2 : (header ? 1 : 0))
            if italic { f = CTFontCreateCopyWithSymbolicTraits(f, 0, nil, .traitItalic, .traitItalic) ?? f }
        }
        cellFontCache[key] = f
        return f
    }

    /// The face of a run in a cell, nil values for a plain run.
    public static func tableCellFont(header: Bool, run: TextRun?) -> CTFont {
        tableCellFont(header: header, bold: run?.bold == true, italic: run?.italic == true, family: run?.font, size: run?.size)
    }

    private struct CellFontKey: Hashable { let header: Bool; let bold: Bool; let italic: Bool; let family: String?; let size: Double }
    nonisolated(unsafe) private static var cellFontCache: [CellFontKey: CTFont] = [:]
    private static let cellFontLock = NSLock()

    /// weight 0 regular, 1 semibold, 2 bold.
    private static func systemFont(size: Double, weight: Int) -> CTFont {
        #if canImport(UIKit)
        let w: UIFont.Weight = weight == 2 ? .bold : (weight == 1 ? .semibold : .regular)
        return UIFont.systemFont(ofSize: size, weight: w) as CTFont
        #elseif canImport(AppKit)
        let w: NSFont.Weight = weight == 2 ? .bold : (weight == 1 ? .semibold : .regular)
        return NSFont.systemFont(ofSize: size, weight: w) as CTFont
        #else
        return CTFontCreateUIFontForLanguage(weight > 0 ? .emphasizedSystem : .system, size, nil)!
        #endif
    }

    /// Width of each of `columns` equal columns in a table `width` wide; the cell's text is `2 * tableCellPaddingX`
    /// narrower.
    public static func tableColumnWidth(columns: Int, width: Double) -> Double { max(1, width) / Double(max(1, columns)) }

    /// The columns' widths in a table `width` wide: `weights` (`TextBlock.columnWidths`) in proportion, or equal
    /// columns when there are none or their count is not the table's.
    public static func tableColumnWidths(_ weights: [Double]?, columns: Int, width: Double) -> [Double] {
        let n = max(1, columns)
        guard let weights, weights.count == n, !weights.contains(where: { !$0.isFinite || $0 <= 0 }) else {
            return Array(repeating: tableColumnWidth(columns: n, width: width), count: n)
        }
        let total = weights.reduce(0, +)
        return weights.map { max(1, width) * $0 / total }
    }

    /// `formats` in the shape of `grid` (missing cells are plain).
    public static func tableFormats(_ formats: [[TextCellFormat]]?, grid: [[String]]) -> [[TextCellFormat]] {
        grid.indices.map { r in
            grid[r].indices.map { c in
                guard let formats, r < formats.count, c < formats[r].count else { return TextCellFormat() }
                return formats[r][c]
            }
        }
    }

    /// A table's rows measured at one width. `rowHeights` are what the editor and the paginator stack (the border sits
    /// on the first and last row, so they add up to the table's height); `contentHeights` leave the border out.
    public struct TableHeights: Sendable, Equatable {
        public let grid: [[String]]
        /// Each cell's formatting, in the shape of `grid`.
        public let formats: [[TextCellFormat]]
        public let width: Double
        /// Each column's width, adding up to `width`.
        public let columnWidths: [Double]
        public let contentHeights: [Double]
        public var rowHeights: [Double] {
            var h = contentHeights
            h[0] += tableBorder / 2
            h[h.count - 1] += tableBorder / 2
            return h
        }
        public var height: Double { contentHeights.reduce(0, +) + tableBorder }
        /// The first column's width (every column's in a table of equal columns).
        public var columnWidth: Double { columnWidths[0] }
    }

    /// Row heights of `rows` (as `tableGrid` shows them) with their cell `formats` in a table `width` wide. Rows that
    /// are the same as in `previous` at the same width and column count are not measured again, so typing in a cell of
    /// a long table measures one row.
    public static func tableHeights(_ rows: [[String]]?, formats: [[TextCellFormat]]? = nil, columnWeights: [Double]? = nil,
                                    width: Double, reusing previous: TableHeights? = nil) -> TableHeights {
        let grid = tableGrid(rows)
        let cellFormats = tableFormats(formats, grid: grid)
        let columns = grid[0].count
        let widths = tableColumnWidths(columnWeights, columns: columns, width: width)
        let reuse = previous.flatMap { $0.width == width && $0.columnWidths == widths ? $0 : nil }
        let heights = grid.enumerated().map { r, row -> Double in
            if let reuse, r < reuse.grid.count, reuse.grid[r] == row, reuse.formats[r] == cellFormats[r] {
                return reuse.contentHeights[r]
            }
            let tallest = row.indices.map { c in
                cellLines(row[c], format: cellFormats[r][c], header: r == 0, width: widths[c] - 2 * tableCellPaddingX)
                    .reduce(0) { $0 + $1.height }
            }.max() ?? 0
            return rowHeight(textHeight: tallest)
        }
        return TableHeights(grid: grid, formats: cellFormats, width: width, columnWidths: widths, contentHeights: heights)
    }

    /// A table block's rows at `width` (its rows, cell formats and column widths).
    public static func tableHeights(_ block: TextBlock, width: Double, reusing previous: TableHeights? = nil) -> TableHeights {
        tableHeights(block.rows, formats: block.cellFormats, columnWeights: block.columnWidths, width: width, reusing: previous)
    }

    /// Whether a table repeats its first row at the top of each later page it runs onto: on unless the table turned it
    /// off, for a table of more than one row.
    public static func repeatsHeader(_ block: TextBlock) -> Bool {
        block.repeatHeader != false && tableGrid(block.rows).count > 1
    }

    /// A row whose tallest cell's text is `textHeight`: the text plus its padding, rounded up to a whole point so the
    /// grid lines stay sharp, and at least `tableMinRowHeight`.
    public static func rowHeight(textHeight: Double) -> Double {
        max(tableMinRowHeight, (textHeight + 2 * tableCellPaddingY).rounded(.up))
    }

    /// A cell's text broken into lines `width` wide, stacked from y 0 (Core Text, as TextKit breaks the editor's cell).
    static func cellLines(_ text: String, font: CTFont, width: Double) -> [LaidLine] {
        cellLines(text, format: TextCellFormat(), header: font == tableCellFont(header: true), width: width)
    }

    /// A formatted cell's text broken into lines `width` wide, aligned as the cell is.
    static func cellLines(_ text: String, format: TextCellFormat, header: Bool, width: Double) -> [LaidLine] {
        let align = cellAlign(format.align)
        return BlockMeasurer.typeset(cellString(text, format: format, header: header), width: max(1, width), first: 0, head: 0,
                                     tail: 0, multiple: 1, align: align, emptyFont: tableCellFont(header: header))
    }

    /// How a cell's stored alignment is drawn: left, centre or right. Justified is kept in the file but drawn left:
    /// TextKit breaks a justified line in a narrow column where Core Text does not (`CellFormatTests`), and
    /// a row must hold its cell's text in the editor exactly as measured here.
    public static func cellAlign(_ stored: TextAlign?) -> TextAlign {
        switch stored {
        case .center?: .center
        case .right?: .right
        default: .left
        }
    }

    /// A cell's text with its runs as Core Text attributes (fonts and colours; underline, strike, highlight and links
    /// for the renderer to draw).
    static func cellString(_ text: String, format: TextCellFormat, header: Bool) -> NSAttributedString {
        let s = NSMutableAttributedString(string: text, attributes: [.ctFont: tableCellFont(header: header), .ctColor: TextLayoutStyle.ink])
        let len = s.length
        for run in format.runs {
            let start = max(0, min(run.start, len)), end = max(start, min(run.start + run.length, len))
            guard end > start else { continue }
            let r = NSRange(location: start, length: end - start)
            s.addAttribute(.ctFont, value: tableCellFont(header: header, run: run), range: r)
            if run.underline == true { s.addAttribute(.nibUnderline, value: true, range: r) }
            if run.strike == true { s.addAttribute(.nibStrike, value: true, range: r) }
            if let c = run.rgba?.cgColor { s.addAttribute(.ctColor, value: c, range: r) }
            if let h = run.highlight?.cgColor { s.addAttribute(.nibBackground, value: h, range: r) }
            if let link = run.link, link.kind == .url, let u = link.url.flatMap(URL.init(string:)) {
                s.addAttribute(.nibLink, value: u, range: r)
                if run.rgba == nil { s.addAttribute(.ctColor, value: TextLayoutStyle.link, range: r) }
            }
        }
        return s
    }

    /// The table as the paginator draws it: each row's cells as lines placed from the row's top and the cell's left
    /// edge (padding and the top border included).
    static func tableRows(_ rows: [[String]]?, formats: [[TextCellFormat]]? = nil, columnWeights: [Double]? = nil,
                          width: Double) -> (rows: [TableRow], columnWidths: [Double]) {
        let heights = tableHeights(rows, formats: formats, columnWeights: columnWeights, width: width)
        var out: [TableRow] = []
        var y = 0.0
        for (r, (row, h)) in zip(heights.grid, heights.rowHeights).enumerated() {
            let dy = tableCellPaddingY + (r == 0 ? tableBorder / 2 : 0)
            let cells = row.indices.map { c in
                cellLines(row[c], format: heights.formats[r][c], header: r == 0,
                          width: heights.columnWidths[c] - 2 * tableCellPaddingX).map {
                    LaidLine(line: $0.line, x: tableCellPaddingX + $0.x, top: $0.top + dy, height: $0.height,
                             baseline: $0.baseline + dy, ascent: $0.ascent, descent: $0.descent)
                }
            }
            out.append(TableRow(top: y, height: h, cells: cells))
            y += h
        }
        return (out, heights.columnWidths)
    }

    /// The table of contents with `entries` headings (an empty one shows a one-line hint).
    public static func tocHeight(entries: Int) -> Double { Double(max(1, entries)) * tocEntryHeight + 2 * tocPadding }

    /// The columns block: each column's text joined by newlines in the 17 pt system font, at the width each column's
    /// text view gets (12 pt between columns, 24 pt of padding in each), the tallest one plus 24 pt, at least 90 pt.
    public static func columnsHeight(_ columns: [[TextBlock]], width: Double) -> Double {
        let n = Double(max(1, columns.count))
        let textWidth = max(40, (width - 12 * (n - 1)) / n - 24)
        let font = CTFontCreateUIFontForLanguage(.system, 17, nil) ?? CTFontCreateWithName("Helvetica" as CFString, 17, nil)
        let tallest = columns.map { col -> Double in
            let text = NSAttributedString(string: col.map(\.text).joined(separator: "\n"),
                                          attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            let setter = CTFramesetterCreateWithAttributedString(text)
            let size = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(location: 0, length: 0), nil,
                                                                    CGSize(width: textWidth, height: .greatestFiniteMagnitude), nil)
            return Double(size.height).rounded(.up)
        }.max() ?? 0
        return max(90, tallest + 24)
    }

    /// An image `pixelSize` big in a column `width` wide: never wider than its pixels, at least 40 pt tall, and when
    /// `maxHeight` is set (a page's body) scaled down to fit it. A missing or empty size counts as 4 x 3.
    public static func imageSize(pixelSize: CGSize?, width: Double, maxHeight: Double?) -> CGSize {
        var s = pixelSize ?? CGSize(width: 4, height: 3)
        if s.width < 1 || s.height < 1 { s = CGSize(width: 4, height: 3) }
        var w = min(width, s.width)
        var h = max(minImageHeight, w * s.height / s.width)
        if let maxHeight, h > maxHeight {
            h = maxHeight
            w = min(width, h * s.width / s.height)
        }
        return CGSize(width: w, height: h)
    }
}
