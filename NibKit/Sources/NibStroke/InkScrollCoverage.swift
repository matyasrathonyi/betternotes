import CoreGraphics

/// Scroll energy: a page's ink surface draws more of the page than the visible part when
/// its drawable has room for it, so a scroll that only moves the page shows the picture already drawn instead of
/// drawing the same ink again for every frame.
///
/// Every rect here is in window pixels (whole numbers: the surface snaps its camera to the screen's pixel grid).
/// - `visible`: the visible part of the page, snapped outward to whole pixels (what the surface drew before).
/// - `extent`: the whole page slot, snapped outward the same way.
/// - `drawable`: the pixels the surface's drawable already holds.
///
/// The picture on screen stays exactly what a fresh frame would draw as long as the layer still sits on the pixel grid
/// it was drawn for (the page moved by whole pixels), at the same density (no zoom), and the visible part lies inside
/// what was drawn. `covers` checks that; `coverage` picks what a new frame draws.
public enum InkScrollCoverage {
    /// How far a value may be from a whole pixel and still count as on the grid.
    public static let gridTolerance: CGFloat = 0.01

    /// True when a picture drawn into `drawn` (where the drawn rect sits now, in window pixels, after any scroll) with
    /// `drawnPixels` pixels still shows the camera `visible` 1:1: the rect is on the pixel grid, its size is its pixel
    /// size (no scaling by Core Animation), and it contains `visible`.
    public static func covers(drawn: CGRect, drawnPixels: CGSize, visible: CGRect) -> Bool {
        guard !drawn.isNull, !visible.isNull, drawnPixels.width >= 1, drawnPixels.height >= 1,
              visible.width >= 1, visible.height >= 1 else { return false }
        func onGrid(_ v: CGFloat) -> Bool { abs(v - v.rounded()) <= gridTolerance }
        guard onGrid(drawn.minX), onGrid(drawn.minY),
              abs(drawn.width - drawnPixels.width) <= gridTolerance,
              abs(drawn.height - drawnPixels.height) <= gridTolerance else { return false }
        let d = CGRect(x: drawn.minX.rounded(), y: drawn.minY.rounded(), width: drawnPixels.width, height: drawnPixels.height)
        return d.minX <= visible.minX + gridTolerance && d.minY <= visible.minY + gridTolerance
            && d.maxX >= visible.maxX - gridTolerance && d.maxY >= visible.maxY - gridTolerance
    }

    /// The rect a new frame draws: as much of `extent` as `drawable` holds, containing `visible`. Along each axis the
    /// room goes ahead of the movement (`direction` > 0: towards larger values; < 0: smaller; 0: both sides equally),
    /// clamped to `extent`. Nil when `visible` does not fit the drawable (the caller grows the drawable first) or the
    /// input is not on whole pixels.
    public static func coverage(visible: CGRect, extent: CGRect, drawable: CGSize, direction: CGVector = .zero) -> CGRect? {
        guard !visible.isNull, !extent.isNull, visible.width >= 1, visible.height >= 1 else { return nil }
        guard drawable.width >= visible.width, drawable.height >= visible.height else { return nil }
        // Whole pixels only: anything else is not a camera this surface draws 1:1.
        for v in [visible.minX, visible.minY, visible.width, visible.height, extent.minX, extent.minY, extent.width,
                  extent.height, drawable.width, drawable.height] where abs(v - v.rounded()) > gridTolerance { return nil }
        let e = extent.union(visible)
        func axis(_ vMin: CGFloat, _ vLen: CGFloat, _ eMin: CGFloat, _ eLen: CGFloat, _ room: CGFloat, _ dir: CGFloat) -> (CGFloat, CGFloat) {
            let len = max(vLen, min(room, eLen))
            var start: CGFloat
            if dir > 0 {
                start = vMin
            } else if dir < 0 {
                start = vMin + vLen - len
            } else {
                start = vMin - ((len - vLen) / 2).rounded(.down)
            }
            start = min(max(start, eMin), eMin + eLen - len)
            // Clamping keeps the visible part inside (the extent contains it and len >= vLen); keep it explicit.
            start = min(start, vMin)
            start = max(start, vMin + vLen - len)
            return (start.rounded(), len.rounded())
        }
        let (x, w) = axis(visible.minX.rounded(), visible.width.rounded(), e.minX.rounded(), e.width.rounded(),
                          drawable.width.rounded(), direction.dx)
        let (y, h) = axis(visible.minY.rounded(), visible.height.rounded(), e.minY.rounded(), e.height.rounded(),
                          drawable.height.rounded(), direction.dy)
        return CGRect(x: x, y: y, width: w, height: h)
    }
}
