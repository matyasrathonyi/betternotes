import CoreGraphics

/// Zoom in a text document's page view. Page view draws the paper on a desk, scaled
/// down when the text area is narrower than the paper plus the desk (`base`: the default, unchanged). The
/// user's zoom multiplies that: 1 is the default, more zooms in. The text view never gets narrower than the paper
/// plus the desk (the paginator measured the column at that width), so a page zoomed wider than the text area
/// overflows sideways and a horizontal scroller shows the rest. The zoom lives with the window's editor, not in the
/// document.
public struct TextPageZoom: Sendable, Equatable {
    /// Scale limits (the paper on screen, 1 = 100 %).
    public static let minScale: CGFloat = 0.5
    public static let maxScale: CGFloat = 3

    /// The text area's size (points).
    public let host: CGSize
    /// The paper plus the desk on both sides (`TextPageView.fitWidth`).
    public let fitWidth: CGFloat
    /// The user's zoom, times the default (already clamped to the scale limits).
    public let zoom: CGFloat

    public init(host: CGSize, fitWidth: CGFloat, zoom: CGFloat) {
        self.host = host
        self.fitWidth = max(fitWidth, 1)
        let base = Self.base(hostWidth: host.width, fitWidth: self.fitWidth)
        self.zoom = min(max(zoom, Self.minScale / base), Self.maxScale / base)
    }

    /// The default scale: the paper and the desk fill the width when the area is narrower, else 100 %.
    public static func base(hostWidth: CGFloat, fitWidth: CGFloat) -> CGFloat {
        guard hostWidth > 0, fitWidth > 0 else { return 1 }
        return min(1, hostWidth / fitWidth)
    }

    public var base: CGFloat { Self.base(hostWidth: host.width, fitWidth: fitWidth) }
    /// The scale on screen.
    public var scale: CGFloat { base * zoom }
    /// The text view's own size (unscaled): at least the paper plus the desk wide, the area's height over the scale.
    public var textSize: CGSize {
        CGSize(width: max(host.width / scale, fitWidth), height: host.height / scale)
    }
    /// The horizontal scroller's content width: the scaled text view, or the area when that is narrower.
    public var contentWidth: CGFloat { max(host.width, textSize.width * scale) }
    /// Where the scaled text view starts in the scroller's content (centred when it is narrower than the area).
    public var textMinX: CGFloat { (contentWidth - textSize.width * scale) / 2 }
    /// The largest horizontal offset.
    public var maxOffsetX: CGFloat { max(0, contentWidth - host.width) }

    /// After a change from `old` to this zoom, the horizontal scroller's offset and the text view's vertical offset
    /// that keep the text under `pointer` (the area's points) where it is; `offsetX` and `textOffsetY` are the old
    /// offsets. The text view keeps the paper centred in its width, so a point is followed by its distance from the
    /// text view's centre. The vertical offset is not clamped (the text view's limits apply).
    public func offsets(keeping pointer: CGPoint, from old: TextPageZoom, offsetX: CGFloat, textOffsetY: CGFloat)
        -> (x: CGFloat, textY: CGFloat) {
        let oldText = old.textSize, newText = textSize
        let x0 = (pointer.x + offsetX - old.textMinX) / old.scale
        let fromCentre = x0 - oldText.width / 2
        let x1 = fromCentre + newText.width / 2
        let x = min(max(textMinX + x1 * scale - pointer.x, 0), maxOffsetX)
        let y0 = textOffsetY + pointer.y / old.scale
        return (x, y0 - pointer.y / scale)
    }

    /// Smart zoom (two-finger double tap) from this zoom: at the default, in to the paper filling the width (at
    /// least 1.5 times); anywhere else, back to the default.
    public func smartTarget(paperWidth: CGFloat) -> CGFloat {
        guard abs(zoom - 1) <= 0.02 else { return 1 }
        let fill = host.width / max(paperWidth + 32, 1) / base
        return max(fill, 1.5)
    }
}
