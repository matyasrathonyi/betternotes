import CoreGraphics
import Foundation

/// The whiteboard's animated zoom (zoom steps, Actual Size, fit, go to an object), frame by frame: the zoom moves
/// on a geometric path (every frame changes it by the same ratio), the content point at the screen's centre on a
/// straight line, and every frame's offset stays inside that frame's scroll range. A zoom about the centre (the
/// zoom steps) keeps the centre exactly where it is. The last frame lands exactly on the target offset.
///
/// Content points at zoom 1: the board's square, `side` points wide (board point + extent).
public struct BoardZoomPath: Equatable, Sendable {
    public let fromZoom: CGFloat
    public let toZoom: CGFloat
    public let fromCentre: CGPoint
    public let toCentre: CGPoint
    public let toOffset: CGPoint
    public let side: CGFloat
    public let viewSize: CGSize

    /// `fromOffset`, `toOffset`: the scroll view's content offsets at `fromZoom` and `toZoom` (`toOffset` is
    /// clamped to the range at `toZoom`).
    public init(fromZoom: CGFloat, fromOffset: CGPoint, toZoom: CGFloat, toOffset: CGPoint, side: CGFloat,
                viewSize: CGSize) {
        self.fromZoom = fromZoom
        self.toZoom = toZoom
        self.side = side
        self.viewSize = viewSize
        let end = Self.clamp(toOffset, zoom: toZoom, side: side, viewSize: viewSize)
        self.toOffset = end
        fromCentre = Self.centre(of: fromOffset, zoom: fromZoom, viewSize: viewSize)
        toCentre = Self.centre(of: end, zoom: toZoom, viewSize: viewSize)
    }

    /// The zoom at progress `p` (0...1).
    public func zoom(at p: Double) -> CGFloat {
        if p >= 1 { return toZoom }
        guard fromZoom > 0, toZoom > 0 else { return toZoom }
        return fromZoom * pow(toZoom / fromZoom, CGFloat(max(0, p)))
    }

    /// The content offset at progress `p` (0...1), inside the scroll range of `zoom(at: p)`.
    public func offset(at p: Double) -> CGPoint {
        if p >= 1 { return toOffset }
        let q = CGFloat(max(0, p))
        let k = zoom(at: p)
        let c = CGPoint(x: fromCentre.x + (toCentre.x - fromCentre.x) * q, y: fromCentre.y + (toCentre.y - fromCentre.y) * q)
        return Self.clamp(CGPoint(x: c.x * k - viewSize.width / 2, y: c.y * k - viewSize.height / 2),
                          zoom: k, side: side, viewSize: viewSize)
    }

    /// The content point (at zoom 1) at the view's centre.
    public static func centre(of offset: CGPoint, zoom: CGFloat, viewSize: CGSize) -> CGPoint {
        guard zoom > 0 else { return .zero }
        return CGPoint(x: (offset.x + viewSize.width / 2) / zoom, y: (offset.y + viewSize.height / 2) / zoom)
    }

    /// The offset nearest to `o` inside the scroll range of the board at `zoom` (no insets).
    public static func clamp(_ o: CGPoint, zoom: CGFloat, side: CGFloat, viewSize: CGSize) -> CGPoint {
        let maxX = max(0, side * zoom - viewSize.width), maxY = max(0, side * zoom - viewSize.height)
        return CGPoint(x: min(max(0, o.x), maxX), y: min(max(0, o.y), maxY))
    }
}
