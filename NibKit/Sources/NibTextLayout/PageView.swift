import CoreGraphics

/// Geometry of the text editor's page view: paper sheets behind a TextKit 2 editor whose page breaks come from
/// `TextPaginator` in `.wholeBlocks` mode.
///
/// Coordinates are the editor's text container: y 0 is the top of page 0's body and x 0 the body's left edge, in points.
/// One point on screen is one point on paper, so the editor's column is exactly the body width the paginator measured.
public struct PageViewLayout: Sendable, Hashable {
    public var setup: PageSetup
    /// Space between two sheets.
    public var gap: Double

    public init(setup: PageSetup = .a4, gap: Double = 12) {
        self.setup = setup
        self.gap = gap
    }

    /// From one page's top to the next page's top.
    public var pitch: Double { setup.paper.h + gap }

    /// Top of page `index`'s body.
    public func bodyTop(_ index: Int) -> Double { Double(index) * pitch }

    /// Page `index`'s paper.
    public func sheet(_ index: Int) -> CGRect {
        let body = setup.bodyRect
        return CGRect(x: -body.minX, y: bodyTop(index) - body.minY, width: setup.paper.w, height: setup.paper.h)
    }

    /// The page whose paper, or the gap after it, holds `y`.
    public func page(at y: Double) -> Int {
        max(0, Int(((y + setup.bodyRect.minY) / pitch).rounded(.down)))
    }

    /// Sheets needed so that content down to `bottom` sits on paper, and at least `minimum`.
    public func pageCount(contentBottom bottom: Double, minimum: Int) -> Int {
        max(minimum, page(at: bottom) + 1)
    }
}

/// A block that opens a page in the page view, and where its anchor goes.
public struct PageStart: Sendable, Hashable {
    public let blockIndex: Int
    public let blockID: String
    public let page: Int
    /// The anchor's distance from the block's top: the first baseline for text blocks, 0 for the others.
    public let anchor: Double
    /// Where the anchor goes, in container coordinates.
    public let target: Double
}

/// The paragraph push: the editor cannot split a page itself, so every block that opens a page gets as much space
/// before it as moves it to the top of that page's body. One pass turns measured positions into those spaces.
public enum PageViewPushes {
    /// Blocks that open pages 2 and later. A page that opens with the rest of a block taller than a page cannot be
    /// matched (the editor does not split a block, so that block runs on across the gap); there the block after it is
    /// pushed to where the paginator put it, so the drift stops at that page.
    public static func starts(_ result: PaginatedText, view: PageViewLayout) -> [PageStart] {
        var out: [PageStart] = []
        for page in result.pages where page.index > 0 {
            guard let i = page.slices.firstIndex(where: { $0.units.lowerBound == 0 }), i <= 1 else { continue }
            let first = page.slices[i]
            let block = result.layout.blocks[first.blockIndex]
            let anchor = block.firstBaseline ?? 0
            out.append(PageStart(blockIndex: first.blockIndex, blockID: first.blockID, page: page.index, anchor: anchor,
                                 target: view.bodyTop(page.index) + first.y + anchor))
        }
        return out
    }

    /// The space the page view opens inside each table the paginator split across pages, by block id: for each row
    /// that opens a later page, the room between the row above it and that page's body top (the rest of the sheet, the
    /// gap and the next sheet's top margin). The editor's table view leaves that room between the two rows, so the rows
    /// sit on the sheets the paginator put them on and the blocks after the table follow. A table that repeats its
    /// header row shows it in the last `PageSlice.header` points of the gap.
    public static func tableGaps(_ result: PaginatedText, view: PageViewLayout) -> [String: [Int: Double]] {
        var last: [Int: (page: Int, slice: PageSlice)] = [:]
        var out: [String: [Int: Double]] = [:]
        for page in result.pages {
            for s in page.slices where result.layout.blocks[s.blockIndex].kind == .table {
                if let (p, a) = last[s.blockIndex] {
                    // The repeated header row (`PageSlice.header`) sits in the gap, right above the row.
                    let gap = view.bodyTop(page.index) + s.y + s.header - (view.bodyTop(p) + a.y + a.height)
                    out[s.blockID, default: [:]][s.units.lowerBound] = gap
                }
                last[s.blockIndex] = (page.index, s)
            }
        }
        return out
    }

    /// One block whose space before may change.
    public struct Item: Sendable, Hashable {
        public var blockIndex: Int
        /// The space before it in the layout that was measured.
        public var current: Double
        /// Its own space before, for when it no longer opens a page.
        public var natural: Double
        /// Where its anchor is in the measured layout.
        public var measured: Double
        /// Where its anchor must go, or nil when it no longer opens a page.
        public var target: Double?

        public init(blockIndex: Int, current: Double, natural: Double, measured: Double, target: Double?) {
            self.blockIndex = blockIndex
            self.current = current
            self.natural = natural
            self.measured = measured
            self.target = target
        }
    }

    /// The new space before every item, by block index. Changing one block's space moves every block after it by the
    /// same amount, so the items are solved in document order with the shift so far. A block whose content already
    /// runs past its target (the editor's page above is fuller than the paginator's) gets no space: the page view
    /// shows that overflow rather than hiding it.
    public static func solve(_ items: [Item]) -> [Int: Double] {
        var out: [Int: Double] = [:]
        var shift = 0.0
        for item in items.sorted(by: { $0.blockIndex < $1.blockIndex }) {
            let next: Double
            if let target = item.target {
                next = max(0, item.current + target - (item.measured + shift))
            } else {
                next = item.natural
            }
            shift += next - item.current
            out[item.blockIndex] = next
        }
        return out
    }
}

/// How far the editor's page view is from the paginator's pages: the self-check for the page view.
public enum PageViewCheck {
    /// One block as the editor laid it out, in container coordinates.
    public struct EditorBlock: Sendable, Hashable {
        public var blockIndex: Int
        /// The first baseline for text blocks, the top for the others (as `PageStart.anchor`).
        public var anchorY: Double
        /// The bottom of its content, without the space after it.
        public var bottom: Double
        /// Where each line starts in the block's text (UTF-16), for text blocks; nil for the others.
        public var lineStarts: [Int]?

        public init(blockIndex: Int, anchorY: Double, bottom: Double, lineStarts: [Int]?) {
            self.blockIndex = blockIndex
            self.anchorY = anchorY
            self.bottom = bottom
            self.lineStarts = lineStarts
        }
    }

    public struct Report: Sendable, CustomStringConvertible {
        public var paginatorPages = 0
        public var editorPages = 0
        /// Blocks compared.
        public var blocks = 0
        /// Blocks the editor shows on another page than the paginator.
        public var pageMismatches = 0
        /// Blocks whose anchor is more than the tolerance from the paginator's, page mismatches included.
        public var offsetMismatches = 0
        /// The largest distance between an editor anchor and the paginator's, in points, and its block.
        public var maxOffset = 0.0
        public var maxOffsetBlock: Int?
        /// Pages where the editor's content runs past the bottom of the body, and by how much at most.
        public var overflowPages = 0
        public var maxOverflow = 0.0
        /// Text blocks and lines compared; blocks whose line count differs; blocks where any line starts elsewhere.
        public var textBlocks = 0
        public var lines = 0
        public var lineCountMismatches = 0
        public var lineBreakMismatches = 0
        /// Block indices of the first few line break mismatches, for a look by eye.
        public var lineBreakExamples: [Int] = []
        /// The first few blocks where the editor's signed offset from the paginator changes by more than the tolerance
        /// from the block before on the same page: where a drift starts, and by how much.
        public var offsetSteps: [(block: Int, step: Double)] = []

        public var description: String {
            "pages \(paginatorPages)/\(editorPages) blocks \(blocks) pageMismatch \(pageMismatches) offsetMismatch \(offsetMismatches) "
                + "maxOffset \(String(format: "%.1f", maxOffset)) at \(maxOffsetBlock.map(String.init) ?? "-") "
                + "overflowPages \(overflowPages) maxOverflow \(String(format: "%.1f", maxOverflow)) "
                + "textBlocks \(textBlocks) lines \(lines) lineCountMismatch \(lineCountMismatches) "
                + "lineBreakMismatch \(lineBreakMismatches) examples \(lineBreakExamples) "
                + "steps \(offsetSteps.map { "\($0.block):\(String(format: "%+.1f", $0.step))" })"
        }
    }

    public static func compare(_ result: PaginatedText, view: PageViewLayout, editor: [EditorBlock],
                               tolerance: Double = 1) -> Report {
        var first: [Int: (page: Int, slice: PageSlice)] = [:]
        for page in result.pages {
            for s in page.slices where first[s.blockIndex] == nil { first[s.blockIndex] = (page.index, s) }
        }
        let bodyH = view.setup.bodyRect.height
        var report = Report()
        report.paginatorPages = result.pages.count
        var overflow: [Int: Double] = [:]
        var sliceCount: [Int: Int] = [:]
        for page in result.pages { for s in page.slices { sliceCount[s.blockIndex, default: 0] += 1 } }
        var lastPage = 0
        var previous: (page: Int, offset: Double)?
        for e in editor {
            guard let (page, slice) = first[e.blockIndex], e.blockIndex < result.layout.blocks.count else { continue }
            let block = result.layout.blocks[e.blockIndex]
            report.blocks += 1
            let expected = view.bodyTop(page) + slice.y + (block.firstBaseline ?? 0)
            let editorPage = view.page(at: e.anchorY)
            lastPage = max(lastPage, view.page(at: e.bottom))
            if editorPage != page { report.pageMismatches += 1 }
            let signed = e.anchorY - expected
            if let p = previous, p.page == page, abs(signed - p.offset) > tolerance, report.offsetSteps.count < 12 {
                report.offsetSteps.append((e.blockIndex, signed - p.offset))
            }
            previous = (page, signed)
            let offset = abs(signed)
            if offset > tolerance { report.offsetMismatches += 1 }
            if offset > report.maxOffset {
                report.maxOffset = offset
                report.maxOffsetBlock = e.blockIndex
            }
            // Blocks taller than a page run on in the editor by design, and a split table goes on past its first page;
            // only the others can overflow.
            // A page break keeps its line on the page it ends, even past the body's bottom (it draws nothing).
            if block.height <= bodyH, sliceCount[e.blockIndex] == 1, block.type != .pageBreak {
                let over = e.bottom - (view.bodyTop(editorPage) + bodyH)
                if over > tolerance { overflow[editorPage] = max(overflow[editorPage] ?? 0, over) }
            }
            if let starts = e.lineStarts, block.firstBaseline != nil {
                let theirs = block.lineRanges.map(\.lowerBound)
                report.textBlocks += 1
                report.lines += theirs.count
                if starts.count != theirs.count { report.lineCountMismatches += 1 }
                if starts != theirs {
                    report.lineBreakMismatches += 1
                    if report.lineBreakExamples.count < 8 { report.lineBreakExamples.append(e.blockIndex) }
                }
            }
        }
        report.editorPages = lastPage + 1
        report.overflowPages = overflow.count
        report.maxOverflow = overflow.values.max() ?? 0
        return report
    }
}
