import CoreGraphics
import CoreText
import Foundation
import NibFormat

/// Headers and footers (`TextPageFormat.header`, `footer`, FORMAT.md section 11): measured and drawn with the same
/// Core Text code as the body, so the page view, PDF export and print show the same thing.
///
/// A header's first line starts `edge` points below the paper's top and a footer's last line ends `edge` points above
/// its bottom, between the left and right margins (half an inch). When a band and the gap under it reach past
/// the margin, the body moves in by the difference (`PageSetup.headerHeight`, `footerHeight`).
public enum PageBands {
    /// Paper edge to the band, in points.
    public static let edge = 36.0
    /// Least room between a band and the body.
    public static let gap = 12.0
    /// A band never takes more than this share of the paper's height.
    static let maxShare = 0.25

    /// Bands are 11 pt text, single spaced, unless their runs say otherwise.
    static func style(onDark: Bool) -> TextLayoutStyle {
        var s = TextLayoutStyle()
        s.bodySize = 11
        s.bodyLineHeightMultiple = 1
        s.onDark = onDark
        return s
    }

    /// The band as one measured paragraph, its fields filled in.
    static func layout(_ band: TextPageBand, page: Int, pages: Int, width: Double, onDark: Bool = false) -> TextBlockLayout {
        let filled = band.filled(page: page, pages: pages)
        var block = TextBlock(id: "band", type: .paragraph, text: filled.text, runs: filled.runs)
        block.paragraphFormat.align = band.align
        block.paragraphFormat.spaceBefore = 0
        block.paragraphFormat.spaceAfter = 0
        let measurer = BlockMeasurer(style: style(onDark: onDark), assets: .none, maxBlockHeight: .greatestFiniteMagnitude, headings: [])
        return measurer.measure(block, index: 0, width: width, number: 0)
    }

    /// Height of `band` at `width`, measured with three-digit fields so a later page number does not make it taller.
    public static func height(_ band: TextPageBand, width: Double) -> Double {
        layout(band, page: 888, pages: 888, width: width).height
    }

    /// Where the header (or footer) of page `index` is drawn, in page points, y down; nil when that page has none.
    public static func rect(_ kind: TextPageFormat.BandKind, page index: Int, pages: Int, setup: PageSetup) -> CGRect? {
        guard let band = setup.format.band(kind, page: index) else { return nil }
        let x = setup.margins.left, w = max(1, setup.paper.w - setup.margins.left - setup.margins.right)
        let h = min(layout(band, page: index + 1, pages: pages, width: w).height, setup.paper.h * maxShare)
        let y = kind == .header ? edge : setup.paper.h - edge - h
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// Draws page `index`'s header and footer into a y-down context in page points (the PDF renderer's flipped context,
    /// or a UIKit view's). Text without its own colour is black, or light with `onDark`.
    public static func draw(page index: Int, pages: Int, setup: PageSetup, in ctx: CGContext, onDark: Bool = false,
                            kinds: [TextPageFormat.BandKind] = [.header, .footer]) {
        let x = setup.margins.left, w = max(1, setup.paper.w - setup.margins.left - setup.margins.right)
        for kind in kinds {
            guard let band = setup.format.band(kind, page: index) else { continue }
            let l = layout(band, page: index + 1, pages: pages, width: w, onDark: onDark)
            let h = min(l.height, setup.paper.h * maxShare)
            let y = kind == .header ? edge : setup.paper.h - edge - h
            ctx.saveGState()
            ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            ctx.clip(to: CGRect(x: x - 2, y: y - 2, width: w + 4, height: h + 4))
            var painter = Painter(ctx: ctx, style: style(onDark: onDark), assets: .none)
            painter.draw(l, units: 0..<l.unitCount, at: CGPoint(x: x, y: y))
            ctx.restoreGState()
        }
    }
}
