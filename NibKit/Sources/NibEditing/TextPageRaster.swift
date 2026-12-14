import CoreGraphics

/// The pixels a text document's page view draws at, so the text stays sharp at any zoom. The text view keeps the paper's width in its own points (lines break where the paginator breaks them) and
/// a transform scales it to the page zoom (`TextPageZoom`). UIKit draws its layers at the screen's scale in the text
/// view's points, so a page zoomed in showed those pixels magnified (soft text) and a page shrunk to fit threw pixels
/// away. Each layer that draws is given the screen's scale times the page's instead, so one of its pixels is one
/// pixel on screen at every zoom; a very large layer is capped so its bitmap stays within `maxPixels`.
public enum TextPageRaster {
    /// The most pixels one layer's bitmap may hold (about 64 MB at 4 bytes a pixel).
    public static let maxPixels: CGFloat = 16_000_000
    /// The longest side of one bitmap (a GPU texture's limit).
    public static let maxSide: CGFloat = 16_384

    /// The scale a page view's layer draws at.
    /// - Parameters:
    ///   - display: the screen's scale (pixels per point of an unscaled view).
    ///   - page: the page view's scale on screen (1: the paper at 100 %).
    ///   - size: the layer's size in its own points.
    public static func contentsScale(display: CGFloat, page: CGFloat, size: CGSize) -> CGFloat {
        let display = display > 0 ? display : 2
        let wanted = display * (page > 0 && page.isFinite ? page : 1)
        let w = max(size.width, 1), h = max(size.height, 1)
        guard w.isFinite, h.isFinite else { return display }
        let byArea = (maxPixels / (w * h)).squareRoot()
        let bySide = maxSide / max(w, h)
        // Never below what UIKit would draw for a page shrunk to fit; a cap only limits magnification.
        let cap = max(min(byArea, bySide), min(display, wanted))
        return min(wanted, cap)
    }

    /// Whether a layer at `current` should be drawn again at `target` (tiny differences are left alone).
    public static func differs(_ current: CGFloat, _ target: CGFloat) -> Bool {
        abs(current - target) > 0.001
    }
}
