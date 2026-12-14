import CoreGraphics
import NibFormat
import NibTextLayout
import Testing

/// A model of the editor: blocks stacked one after another with the space after the previous block and the space
/// before this one (a push replaces it), the way TextKit stacks paragraphs. `scale` stretches every block's height,
/// as a TextKit line height that differs from Core Text's would. `gaps` is the room a split table opens between its rows
/// (`PageViewPushes.tableGaps`), by block index.
func stackLikeTheEditor(_ layout: TextDocumentLayout, spacing: [Int: Double], scale: Double = 1,
                        gaps: [Int: Double] = [:]) -> [PageViewCheck.EditorBlock] {
    var out: [PageViewCheck.EditorBlock] = []
    var y = 0.0
    for (i, b) in layout.blocks.enumerated() {
        if i > 0 { y += layout.blocks[i - 1].spacingAfter }
        y += spacing[i] ?? (i == 0 ? 0 : b.spacingBefore)
        let anchor = y + (b.firstBaseline ?? 0) * scale
        let starts = b.firstBaseline == nil ? nil : b.lineRanges.map(\.lowerBound)
        y += b.height * scale + (gaps[i] ?? 0)
        out.append(PageViewCheck.EditorBlock(blockIndex: i, anchorY: anchor, bottom: y, lineStarts: starts))
    }
    return out
}

/// Measures, solves and applies the pushes `passes` times, as the editor does after an edit.
func pushPasses(_ result: PaginatedText, view: PageViewLayout, scale: Double = 1, passes: Int) -> (spacing: [Int: Double], editor: [PageViewCheck.EditorBlock]) {
    let starts = PageViewPushes.starts(result, view: view)
    let targets = Dictionary(uniqueKeysWithValues: starts.map { ($0.blockIndex, $0.target) })
    let byID = PageViewPushes.tableGaps(result, view: view)
    var gaps: [Int: Double] = [:]
    for b in result.layout.blocks { if let g = byID[b.blockID] { gaps[b.blockIndex] = g.values.reduce(0, +) } }
    var spacing: [Int: Double] = [:]
    var editor = stackLikeTheEditor(result.layout, spacing: spacing, scale: scale, gaps: gaps)
    for _ in 0..<passes {
        let indices = Set(targets.keys).union(spacing.keys)
        let items = indices.map { i in
            PageViewPushes.Item(blockIndex: i, current: spacing[i] ?? result.layout.blocks[i].spacingBefore,
                                natural: result.layout.blocks[i].spacingBefore, measured: editor[i].anchorY, target: targets[i])
        }
        let solved = PageViewPushes.solve(items)
        for (i, s) in solved { spacing[i] = targets[i] == nil ? nil : s }
        editor = stackLikeTheEditor(result.layout, spacing: spacing, scale: scale, gaps: gaps)
    }
    return (spacing, editor)
}

@Suite struct PageViewTests {
    let view = PageViewLayout(setup: .a4, gap: 12)

    @Test func geometryPutsBodyTopsOnePitchApart() {
        // Letter has whole-point sizes (A4 is 595.28 by 841.89).
        let view = PageViewLayout(setup: .letter, gap: 12)
        #expect(view.pitch == 792 + 12)
        #expect(view.sheet(0) == CGRect(x: -72, y: -72, width: 612, height: 792))
        #expect(abs(view.sheet(2).minY - 1536) < 1e-9)
        #expect(view.page(at: -72) == 0)
        #expect(view.page(at: 0) == 0)
        // The gap under page 0 still belongs to page 0; page 1's paper starts one pitch below page 0's.
        #expect(view.page(at: 792 - 72 + 11) == 0)
        #expect(view.page(at: 804 - 72) == 1)
        #expect(view.pageCount(contentBottom: 10, minimum: 3) == 3)
        #expect(view.pageCount(contentBottom: 5 * 804, minimum: 1) == 6)
    }

    @Test func pageStartsAreTheFirstWholeBlockOfEachLaterPage() {
        let result = TextPaginator.paginate(SampleDocs.sixtyPages(), setup: .a4, mode: .wholeBlocks, assets: SampleDocs.assets())
        let starts = PageViewPushes.starts(result, view: view)
        var afterTallBlock = 0
        for s in starts {
            let slices = result.pages[s.page].slices
            if slices[0].blockIndex == s.blockIndex {
                #expect(s.target == view.bodyTop(s.page) + s.anchor)
            } else {
                // The block after the rest of a block taller than a page.
                #expect(slices[0].units.lowerBound > 0 && slices[1].blockIndex == s.blockIndex)
                #expect(s.target == view.bodyTop(s.page) + slices[1].y + s.anchor)
                afterTallBlock += 1
            }
        }
        let pagesThatOpenABlock = result.pages.dropFirst().filter { p in
            p.slices.firstIndex { $0.units.lowerBound == 0 }.map { $0 <= 1 } ?? false
        }.count
        #expect(starts.count == pagesThatOpenABlock)
        #expect(afterTallBlock > 0, "the sixty page sample has a table taller than a page")
    }

    @Test func withTheSameHeightsOnePassLandsEveryBlockWhereThePaginatorPutsIt() {
        for doc in [SampleDocs.sixtyPages(), SampleDocs.mixed(), SampleDocs.tables()] {
            let result = TextPaginator.paginate(doc, setup: .a4, mode: .wholeBlocks, style: .pageView, assets: SampleDocs.assets())
            let (spacing, editor) = pushPasses(result, view: view, passes: 1)
            #expect(spacing.values.allSatisfy { $0 >= 0 })
            let report = PageViewCheck.compare(result, view: view, editor: editor)
            print("page view model: \(report)")
            #expect(report.pageMismatches == 0)
            #expect(report.offsetMismatches == 0)
            #expect(report.maxOffset < 0.001)
            #expect(report.overflowPages == 0)
            #expect(report.lineBreakMismatches == 0)
            #expect(report.editorPages == result.pages.count)
        }
    }

    /// The room a split table opens between two rows puts the row after it at the next page's body top (under the
    /// repeated header row), and every row
    /// of the table on the page the paginator put it on.
    @Test func tableGapsPutEveryRowOnItsPage() throws {
        let doc = SampleDocs.sixtyPages()
        let result = TextPaginator.paginate(doc, setup: .a4, mode: .wholeBlocks, style: .pageView, assets: SampleDocs.assets())
        let gaps = PageViewPushes.tableGaps(result, view: view)
        let long = try #require(result.layout.blocks.first { $0.kind == .table && $0.unitCount == 45 })
        let mine = try #require(gaps[long.blockID])
        #expect(!mine.isEmpty, "the 45-row table splits")
        let spans = result.pages.filter { $0.slices.contains { $0.blockIndex == long.blockIndex } }.map { $0.index + 1 }
        let tables = TextPaginator.paginate(SampleDocs.tables(), setup: .a4, mode: .wholeBlocks, style: .pageView)
        print("PAGE-VIEW-TABLES 45-row table on pages \(spans), tables sample \(tables.pages.count) pages")
        let (_, editor) = pushPasses(result, view: view, passes: 1)
        let top = editor[long.blockIndex].anchorY
        var shift = 0.0
        for row in 0..<long.unitCount {
            shift += mine[row] ?? 0
            let rowTop = top + long.unitTops[row] + shift
            let page = result.pages.first { p in p.slices.contains { $0.blockIndex == long.blockIndex && $0.units.contains(row) } }!
            #expect(view.page(at: rowTop) == page.index, "row \(row)")
            // A row that opens a page sits under the repeated header row (`PageSlice.header`).
            let header = page.slices.first { $0.blockIndex == long.blockIndex }?.header ?? 0
            if mine[row] != nil {
                #expect(header == long.repeatedHeader)
                #expect(abs(rowTop - view.bodyTop(page.index) - header) < 1e-6, "row \(row) opens its page under the header")
            }
            #expect(rowTop + long.unitHeights[row] <= view.bodyTop(page.index) + view.setup.bodyRect.height + 1e-6)
        }
        // Gaps are the rest of a page, the gap between sheets and the next sheet's top margin: never negative.
        #expect(gaps.values.flatMap(\.values).allSatisfy { $0 >= view.gap })
    }

    @Test func tallerEditorLinesShowAsOffsetsAndOverflowNotAsHiddenErrors() {
        let result = TextPaginator.paginate(SampleDocs.sixtyPages(), setup: .a4, mode: .wholeBlocks, assets: SampleDocs.assets())
        let (spacing, editor) = pushPasses(result, view: view, scale: 1.04, passes: 1)
        #expect(spacing.values.allSatisfy { $0 >= 0 })
        let report = PageViewCheck.compare(result, view: view, editor: editor)
        print("page view model, editor 4 % taller: \(report)")
        #expect(report.offsetMismatches > 0)
        #expect(report.overflowPages > 0)
        // Every page still starts on its own sheet: the drift never carries over a page break.
        let starts = PageViewPushes.starts(result, view: view)
        for s in starts { #expect(view.page(at: editor[s.blockIndex].anchorY) == s.page) }
    }

    @Test func aSecondPassChangesNothing() {
        let result = TextPaginator.paginate(SampleDocs.sixtyPages(), setup: .a4, mode: .wholeBlocks, assets: SampleDocs.assets())
        for scale in [1.0, 0.97, 1.03] {
            let once = pushPasses(result, view: view, scale: scale, passes: 1)
            let twice = pushPasses(result, view: view, scale: scale, passes: 2)
            #expect(once.spacing.count == twice.spacing.count)
            for (i, s) in once.spacing { #expect(abs((twice.spacing[i] ?? -1) - s) < 0.001, "block \(i) at scale \(scale)") }
        }
    }

    @Test func aBlockThatNoLongerOpensAPageGetsItsOwnSpaceBack() {
        // Block 3 was pushed by 200 and opens no page now; block 7 opens one. Block 7's measured anchor includes
        // block 3's old push, which goes away.
        let items = [
            PageViewPushes.Item(blockIndex: 7, current: 4, natural: 4, measured: 1000, target: 854),
            PageViewPushes.Item(blockIndex: 3, current: 200, natural: 12, measured: 400, target: nil),
        ]
        let solved = PageViewPushes.solve(items)
        #expect(solved[3] == 12)
        // Without block 3's push, block 7 sits at 1000 - 188 = 812: 42 more puts it at 854.
        #expect(abs((solved[7] ?? 0) - 46) < 1e-9)
    }

    @Test func overflowGetsNoNegativeSpace() {
        let solved = PageViewPushes.solve([PageViewPushes.Item(blockIndex: 1, current: 18, natural: 18, measured: 900, target: 854)])
        #expect(solved[1] == 0)
    }

    @Test func lineRangesCoverTheTextInOrder() {
        let result = TextPaginator.paginate(SampleDocs.mixed(), setup: .a4, mode: .wholeBlocks)
        let doc = SampleDocs.mixed()
        for b in result.layout.blocks where b.firstBaseline != nil {
            let ranges = b.lineRanges
            #expect(ranges.first?.lowerBound == 0)
            for (a, c) in zip(ranges, ranges.dropFirst()) { #expect(a.upperBound == c.lowerBound) }
            #expect(ranges.last?.upperBound == doc.blocks[b.blockIndex].text.utf16.count)
        }
        #expect(result.layout.blocks.first { $0.type == .toc }?.firstBaseline == nil)
        #expect(result.layout.blocks.first { $0.type == .table }?.lineRanges.isEmpty == true)
    }
}
