import CoreGraphics
import Foundation

/// Mac trackpad and mouse zoom: Command-scroll and Option-scroll zoom at the pointer, smart zoom (a
/// two-finger double tap) and the mouse wheel's page turns when pages lie side by side. The app's AppKit event hook
/// (`MacPointerEvents`) reads the events; these are the numbers.
public enum PointerZoom {
    /// Zoom per point of a trackpad's precise scroll: 100 points of finger travel zoom by e (about 2.7 times).
    public static let perPoint: CGFloat = 0.01
    /// Zoom per line of a mouse wheel: one notch zooms by 10 %.
    public static let perLine: CGFloat = 1.1

    /// The zoom factor for one scroll event's vertical delta (AppKit's `scrollingDeltaY`: positive when the wheel
    /// turns away from the user or the fingers move down with natural scrolling off, which zooms in, as Command-scroll
    /// does in Maps and drawing apps). `precise`: a trackpad or Magic Mouse (points), else wheel lines.
    public static func factor(deltaY: CGFloat, precise: Bool) -> CGFloat {
        guard deltaY.isFinite, deltaY != 0 else { return 1 }
        if precise { return exp(deltaY * perPoint) }
        return pow(perLine, deltaY)
    }

    /// The content point under `pointer` (view points) for a view whose top-left shows content point `origin` at
    /// `zoom` (view points per content point).
    public static func contentPoint(under pointer: CGPoint, origin: CGPoint, zoom: CGFloat) -> CGPoint {
        CGPoint(x: origin.x + pointer.x / zoom, y: origin.y + pointer.y / zoom)
    }

    /// The new top-left content origin after a zoom from `from` to `to` that keeps the content point under
    /// `pointer` where it is on screen.
    public static func origin(keeping pointer: CGPoint, origin: CGPoint, from: CGFloat, to: CGFloat) -> CGPoint {
        let c = contentPoint(under: pointer, origin: origin, zoom: from)
        return CGPoint(x: c.x - pointer.x / to, y: c.y - pointer.y / to)
    }

    /// Where a whiteboard's smart zoom goes. Below 100 %: in to 100 % at the pointer. At 100 % (2 % either way):
    /// out to the board's content (`fitZoom`, at most 100 %); where the content already fits at 100 %, in to 200 % at
    /// the pointer. Above: back to 100 % at the pointer. Every result can be undone by another smart zoom or Command-0.
    public static func boardSmartZoom(zoom: CGFloat, fitZoom: CGFloat?) -> (zoom: CGFloat, atPointer: Bool) {
        if abs(zoom - 1) <= 0.02 {
            if let fit = fitZoom, fit < 0.98 { return (fit, false) }
            return (2, true)
        }
        return (1, true)
    }
}

/// The mouse wheel turning pages that lie side by side (Settings > Scrolling Direction > Horizontal). A wheel has
/// no horizontal axis, so its vertical notches, and Shift-wheel's horizontal ones, step one page each; a quick spin
/// turns at most one page per `interval`, so a flick does not run through the notebook.
public struct WheelPager: Sendable, Equatable {
    public static let interval: TimeInterval = 0.12
    private var last: TimeInterval?

    public init() {}

    /// The page step for one wheel event: +1 next, -1 previous, 0 none. `delta`: AppKit's scrolling delta of the
    /// event's main axis (negative turns the wheel towards the user, the next page), `time` in seconds.
    public mutating func step(delta: CGFloat, at time: TimeInterval) -> Int {
        guard delta != 0, delta.isFinite else { return 0 }
        if let last, time - last < Self.interval, time >= last { return 0 }
        last = time
        return delta < 0 ? 1 : -1
    }
}
