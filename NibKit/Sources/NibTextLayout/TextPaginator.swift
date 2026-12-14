import CoreGraphics
import NibFormat

/// How page breaks may fall.
public enum PaginationMode: Sendable, Hashable {
    /// A text block that does not fit moves whole to the next page (what the on-screen page view can do on TextKit 2);
    /// only one taller than a whole page is split by lines. Tables split between rows, as the page view's table opens a
    /// gap between two rows (`PageViewPushes.tableGaps`).
    case wholeBlocks
    /// Paragraph lines and table rows split across pages, with orphan and widow control (PDF and print).
    case splitLines
}

/// The part of a block one page shows.
public enum SlicePart: Sendable, Hashable {
    case whole
    /// Lines `range` of a text block.
    case lines(Range<Int>)
    /// Rows `range` of a table.
    case rows(Range<Int>)
}

/// One block, or one run of its lines or rows, placed on a page.
public struct PageSlice: Sendable, Hashable {
    public let blockIndex: Int
    public let blockID: String
    public let part: SlicePart
    /// Top of the slice's content inside the page body, from the body's top, and its height.
    public let y: Double
    public let height: Double

    /// The unit range this slice covers (`0..<1` for a whole atomic block).
    public let units: Range<Int>
    /// A table slice on a later page: the height of the repeated first row at its top (inside `y` and `height`; the
    /// rows of `units` start below it). 0 otherwise.
    public var header: Double = 0
}

public struct TextPage: Sendable, Hashable {
    public let index: Int
    public var slices: [PageSlice]
}

/// Pages of a text document: the result PDF export, print and a page view share.
public struct PaginatedText: Sendable {
    public let setup: PageSetup
    public let mode: PaginationMode
    public let pages: [TextPage]
    public let layout: TextDocumentLayout
}

/// Measured blocks of one document at one page width. Pagination reads it; the renderer draws from it.
public struct TextDocumentLayout: Sendable {
    public let setup: PageSetup
    public let style: TextLayoutStyle
    public let blocks: [TextBlockLayout]
}

/// Decides page breaks for a `TextDocument` (docs/FORMAT.md section 11) with Core Text, off screen.
public enum TextPaginator {
    /// Measures every block at the body width of `setup`.
    public static func layout(_ doc: TextDocument, setup: PageSetup, style: TextLayoutStyle = .editor,
                              assets: TextAssets = .none) -> TextDocumentLayout {
        let measurer = BlockMeasurer(style: style, assets: assets, maxBlockHeight: setup.bodyRect.height,
                                     headings: doc.headings)
        return TextDocumentLayout(setup: setup, style: style, blocks: measurer.measure(doc.blocks, width: setup.bodyRect.width))
    }

    public static func paginate(_ doc: TextDocument, setup: PageSetup, mode: PaginationMode = .splitLines,
                                style: TextLayoutStyle = .editor, assets: TextAssets = .none) -> PaginatedText {
        let l = layout(doc, setup: setup, style: style, assets: assets)
        return PaginatedText(setup: setup, mode: mode, pages: paginate(l, mode: mode), layout: l)
    }

    /// Page breaks for measured blocks. Pure: the same layout always gives the same pages.
    public static func paginate(_ layout: TextDocumentLayout, mode: PaginationMode) -> [TextPage] {
        let bodyH = layout.setup.bodyRect.height
        let blocks = layout.blocks
        var pages: [TextPage] = []
        var slices: [PageSlice] = []
        var y = 0.0

        func newPage() {
            pages.append(TextPage(index: pages.count, slices: slices))
            slices = []
            y = 0
        }
        func place(_ b: TextBlockLayout, _ units: Range<Int>, before: Double, header: Double = 0) {
            let part: SlicePart = switch b.kind {
            case .atomic: .whole
            case _ where units == 0..<b.unitCount: .whole
            case .text: .lines(units)
            case .table: .rows(units)
            }
            let top = y + before
            let h = header + b.height(of: units)
            slices.append(PageSlice(blockIndex: b.blockIndex, blockID: b.blockID, part: part, y: top, height: h, units: units,
                                    header: header))
            y = top + h
        }
        /// Height of the first piece of `b` that may stand at a page bottom: its orphan lines, or all of it.
        /// A table that repeats its header never leaves the header row alone at a page bottom, so its first piece is
        /// at least two rows.
        func minimalLead(_ b: TextBlockLayout) -> Double {
            let first = b.repeatedHeader > 0 ? max(b.minFirstUnits, 2) : b.minFirstUnits
            guard canSplit(b, mode: mode, bodyH: bodyH), b.unitCount > first + b.minLastUnits - 1 else { return b.height }
            return b.height(of: 0..<first)
        }

        var i = 0
        while i < blocks.count {
            let b = blocks[i]
            var before = y == 0 ? 0 : b.spacingBefore

            // Keep with next: a heading (and the headings right after it) goes to the next page unless the first
            // piece of the block after them fits on this one too.
            if b.keepsWithNext, y > 0 {
                var need = before + b.height
                var j = i + 1
                while j < blocks.count, blocks[j].keepsWithNext {
                    need += blocks[j - 1].spacingAfter + blocks[j].spacingBefore + blocks[j].height
                    j += 1
                }
                // A page break after the heading ends the page anyway: nothing of it needs to fit.
                if j < blocks.count, blocks[j].type != .pageBreak {
                    need += blocks[j - 1].spacingAfter + blocks[j].spacingBefore + minimalLead(blocks[j])
                }
                if y + need > bodyH, need - before <= bodyH {
                    newPage()
                    before = 0
                }
            }

            if b.type == .pageBreak {
                // A page break stays on the page it ends, even past its bottom (it draws nothing), and the next block
                // opens the next page.
                place(b, 0..<b.unitCount, before: before)
                i += 1
                if i < blocks.count { newPage() }
                continue
            }
            if y + before + b.height <= bodyH {
                place(b, 0..<b.unitCount, before: before)
                y += b.spacingAfter
                i += 1
                continue
            }
            guard canSplit(b, mode: mode, bodyH: bodyH) else {
                if y > 0 { newPage() }
                place(b, 0..<b.unitCount, before: 0)
                y += b.spacingAfter
                i += 1
                continue
            }

            // Split by units across as many pages as it takes.
            var next = 0
            while next < b.unitCount {
                // A table's later pages open with its first row again.
                let header = next > 0 ? b.repeatedHeader : 0
                let room = bodyH - y - before - header
                var k = next
                while k < b.unitCount, b.height(of: next..<(k + 1)) <= room { k += 1 }
                let n = b.unitCount
                var take = k - next
                if k < n {
                    // Orphans: not fewer than minFirst units at the bottom (unless this is not the block's start).
                    if next == 0, take < b.minFirstUnits { take = 0 }
                    // Widows: leave at least minLast units for the next page.
                    if n - (next + take) < b.minLastUnits { take = max(0, n - b.minLastUnits - next) }
                    if next == 0, take < b.minFirstUnits { take = 0 }
                    // A repeating header row never stands alone at a page's bottom: it opens the next page with the rows.
                    if next == 0, take == 1, b.repeatedHeader > 0 { take = 0 }
                }
                if take == 0 {
                    if y == 0 {
                        // Not even the minimum fits an empty page (huge line): place one unit and move on.
                        take = 1
                    } else {
                        newPage()
                        before = 0
                        continue
                    }
                }
                place(b, next..<(next + take), before: before, header: header)
                next += take
                before = 0
                if next < n { newPage() }
            }
            y += b.spacingAfter
            i += 1
        }
        if !slices.isEmpty || pages.isEmpty { newPage() }
        return pages
    }

    static func canSplit(_ b: TextBlockLayout, mode: PaginationMode, bodyH: Double) -> Bool {
        guard b.kind != .atomic, b.unitCount > 1 else { return false }
        return mode == .splitLines || b.kind == .table || b.height > bodyH
    }
}
