import CoreGraphics
import Foundation

/// The page a horizontal swipe lands on, at the fit zoom (Scrolling Direction = Horizontal).
///
/// One swipe turns at most one page. The target is decided from where the drag
/// started, not from the page under the centre at release: a long fast swipe (about 480 pt in
/// landscape) carries the next page past the centre before the finger lifts, and adding the flick
/// to that page turned two.
public enum HorizontalPaging {
    /// A release faster than this (points per millisecond, UIScrollView's unit) is a flick.
    public static let flickVelocity: CGFloat = 0.2

    /// The page to land on.
    /// - Parameters:
    ///   - start: the page that was current when the drag began.
    ///   - position: the fractional page position at release (2.4 is 40% of the way from page 2 to 3).
    ///   - velocity: the release velocity along x (positive moves to later pages).
    ///   - count: the number of pages.
    public static func target(start: Int, position: CGFloat, velocity: CGFloat, count: Int) -> Int {
        guard count > 0 else { return 0 }
        let raw: CGFloat
        if velocity > flickVelocity {
            raw = position.rounded(.up)
        } else if velocity < -flickVelocity {
            raw = position.rounded(.down)
        } else {
            raw = position.rounded()
        }
        let lo = max(0, start - 1), hi = min(count - 1, start + 1)
        return min(max(Int(raw), lo), hi)
    }

    /// The fractional page position of `x`, given each page's resting offset (ascending).
    public static func position(of x: CGFloat, offsets: [CGFloat]) -> CGFloat {
        guard let first = offsets.first, let last = offsets.last else { return 0 }
        if x <= first { return 0 }
        if x >= last { return CGFloat(offsets.count - 1) }
        for i in 0..<(offsets.count - 1) where x < offsets[i + 1] {
            let span = offsets[i + 1] - offsets[i]
            return CGFloat(i) + (span > 0 ? (x - offsets[i]) / span : 0)
        }
        return CGFloat(offsets.count - 1)
    }
}
