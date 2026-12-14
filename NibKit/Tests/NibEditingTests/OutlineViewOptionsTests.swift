import Foundation
import Testing
import NibFormat
@testable import NibEditing

/// Select Outlines > Delete, View Options and Sort by Page Number, PDF outlines.
@Suite struct OutlineViewOptionsTests {
    func e(_ id: String, _ page: String? = nil, _ children: [OutlineEntry] = []) -> OutlineEntry {
        OutlineEntry(id: id, title: id.uppercased(), pageId: PageID(page ?? "p-\(id)"), children: children)
    }

    @Test func deletingSeveralItemsKeepsChildrenOfKeptOnes() {
        let tree = [e("a", nil, [e("b"), e("c")]), e("d"), e("f")]
        let out = OutlineEditing.deleting(ids: ["a", "d"], in: tree)!
        #expect(OutlineEditing.rows(out).map(\.id) == ["b", "c", "f"])
        // A removed parent with a removed child: both go.
        let both = OutlineEditing.deleting(ids: ["a", "b"], in: tree)!
        #expect(OutlineEditing.rows(both).map(\.id) == ["c", "d", "f"])
        #expect(OutlineEditing.deleting(ids: ["zz"], in: tree) == nil)
        #expect(OutlineEditing.deleting(ids: ["a", "b", "c", "d", "f"], in: tree) == [])
    }

    @Test func viewOptionsFilterAndSortWithoutTouchingTheTree() {
        let p1 = PageID("p1"), p2 = PageID("p2"), p3 = PageID("p3")
        let pages: [(id: PageID, paper: Paper)] = [
            (p1, Paper.pdf(asset: "assets/x.pdf", pageIndex: 0)),
            (p2, Paper(kind: .blank)),
            (p3, Paper.pdf(asset: "assets/x.pdf", pageIndex: 2)),
        ]
        let custom = [e("late", "p3"), e("early", "p2")]
        let pdf = ["assets/x.pdf": [PDFOutlineItem(title: "Intro", level: 0, pdfPage: 0),
                                    PDFOutlineItem(title: "Gone", level: 1, pdfPage: 1),
                                    PDFOutlineItem(title: "End", level: 0, pdfPage: 2),
                                    PDFOutlineItem(title: "No dest", level: 0, pdfPage: nil)]]
        var options = OutlineViewOptions()
        var rows = OutlineList.rows(custom: custom, pdfOutlines: pdf, pages: pages, options: options)
        #expect(rows.map(\.title) == ["Intro", "End", "LATE", "EARLY"])
        #expect(rows.map(\.source) == [.pdf, .pdf, .custom, .custom])

        options.sortByPageNumber = true
        rows = OutlineList.rows(custom: custom, pdfOutlines: pdf, pages: pages, options: options)
        #expect(rows.map(\.title) == ["Intro", "EARLY", "End", "LATE"])

        options.showPDFOutline = false
        rows = OutlineList.rows(custom: custom, pdfOutlines: pdf, pages: pages, options: options)
        #expect(rows.map(\.title) == ["EARLY", "LATE"])

        options.showCustomOutlines = false
        #expect(OutlineList.rows(custom: custom, pdfOutlines: pdf, pages: pages, options: options).isEmpty)
    }

    @Test func viewOptionsRoundTripThroughDefaults() throws {
        let defaults = try #require(UserDefaults(suiteName: "OutlineViewOptionsTests"))
        defaults.removePersistentDomain(forName: "OutlineViewOptionsTests")
        #expect(OutlineViewOptions.load(defaults) == OutlineViewOptions())
        var o = OutlineViewOptions()
        o.showThumbnail = false
        o.sortByPageNumber = true
        o.save(defaults)
        #expect(OutlineViewOptions.load(defaults) == o)
    }
}

/// Settings > Scrolling Direction > Horizontal.
@Suite struct HorizontalPageLayoutTests {
    @Test func pagesSitSideBySideCentredOnOneRow() {
        let l = PageLayout(sizes: [CGSize(width: 612, height: 792), CGSize(width: 792, height: 612), CGSize(width: 612, height: 792)],
                           gap: 5, horizontal: true)
        #expect(l.rects[0] == CGRect(x: 0, y: 0, width: 612, height: 792))
        #expect(l.rects[1] == CGRect(x: 617, y: 90, width: 792, height: 612))
        #expect(l.rects[2].minX == CGFloat(1414))
        #expect(l.size == CGSize(width: 612 * 2 + 792 + 10, height: 792))
        // The band is along x now.
        #expect(l.pageIndex(atY: 10) == 0)
        #expect(l.pageIndex(atY: 700) == 1)
        #expect(l.pageIndex(atY: 99_999) == 2)
        #expect(l.visibleRange(top: 700, bottom: 800, extra: 0) == 1...1)
        #expect(l.visibleRange(top: 600, bottom: 1500, extra: 0) == 0...2)
        // Fit: one page fills the viewport's width or the row's height.
        #expect(l.fitScale(viewport: CGSize(width: 306, height: 2000)) == 0.5)
        #expect(l.fitScale(viewport: CGSize(width: 2000, height: 396)) == 0.5)
        // Vertical layouts are unchanged.
        let v = PageLayout(sizes: [CGSize(width: 612, height: 792)], gap: 5)
        #expect(!v.isHorizontal && v.rects[0] == CGRect(x: 0, y: 0, width: 612, height: 792))
    }
}
