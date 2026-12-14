import CoreGraphics
import NibFormat

/// Paper and margins for a paged text document, in PDF points (1/72 inch), y down from the page top.
///
/// Headers and footers come from `format` (`PageBands` draws them); `headerHeight` and `footerHeight` are how far a
/// band reaches past its margin, so the body shrinks only for a band taller than the margin leaves room for.
public struct PageSetup: Sendable, Hashable {
    public var paper: Size
    public var margins: Margins
    /// Height of the header band, taken from the top of the body (after the top margin). 0: no header.
    public var headerHeight: Double
    /// Height of the footer band, taken from the bottom of the body. 0: no footer.
    public var footerHeight: Double
    /// The stored page setup this came from: headers, footers and their first-page variants. Empty for the plain
    /// setups (`.a4`, `.letter`).
    public var format = TextPageFormat()

    public struct Margins: Sendable, Hashable {
        public var top, left, bottom, right: Double
        public init(top: Double, left: Double, bottom: Double, right: Double) {
            self.top = top; self.left = left; self.bottom = bottom; self.right = right
        }
        public init(all v: Double) { self.init(top: v, left: v, bottom: v, right: v) }
        /// One inch on every side (the default).
        public static let inch = Margins(all: 72)
    }

    public init(paper: Size, margins: Margins = .inch, headerHeight: Double = 0, footerHeight: Double = 0) {
        self.paper = paper
        self.margins = margins
        self.headerHeight = headerHeight
        self.footerHeight = footerHeight
    }

    public static let a4 = PageSetup(paper: .a4)
    public static let letter = PageSetup(paper: .letter)

    /// A document's stored page setup (`TextDocument.page`, FORMAT.md section 11). An empty one is `.a4`.
    public init(_ format: TextPageFormat) {
        let m = format.resolvedMargins
        self.init(paper: format.paperSize, margins: Margins(top: m.top, left: m.left, bottom: m.bottom, right: m.right))
        self.format = format
        // Every page's body has the same height (the paginator's rule), so the tallest header any page shows sets it.
        let width = max(1, paper.w - m.left - m.right)
        func reach(_ bands: [TextPageBand?], margin: Double) -> Double {
            let tallest = bands.compactMap { $0 }.filter { !$0.isBlank }
                .map { min(PageBands.height($0, width: width), paper.h * PageBands.maxShare) }.max()
            guard let tallest else { return 0 }
            return max(0, PageBands.edge + tallest + PageBands.gap - margin)
        }
        let first = format.differentFirstPage == true
        headerHeight = reach([format.header] + (first ? [format.firstHeader] : []), margin: m.top)
        footerHeight = reach([format.footer] + (first ? [format.firstFooter] : []), margin: m.bottom)
        // The body keeps at least the minimum the margins keep.
        let room = paper.h - m.top - m.bottom - TextPageFormat.minimumBody
        if headerHeight + footerHeight > room, headerHeight + footerHeight > 0 {
            let k = max(0, room) / (headerHeight + footerHeight)
            headerHeight *= k
            footerHeight *= k
        }
    }

    public var pageRect: CGRect { CGRect(x: 0, y: 0, width: paper.w, height: paper.h) }

    /// Where blocks go on every page, y down.
    public var bodyRect: CGRect {
        let top = margins.top + headerHeight
        let bottom = margins.bottom + footerHeight
        return CGRect(x: margins.left, y: top, width: max(1, paper.w - margins.left - margins.right),
                      height: max(1, paper.h - top - bottom))
    }
}
