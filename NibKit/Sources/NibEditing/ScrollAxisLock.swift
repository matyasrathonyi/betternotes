import CoreGraphics
import Foundation

/// Which axes a notebook scroll may move, decided once when the drag starts.
///
/// With Scrolling Direction = Vertical, a drag that starts mostly up or down stays on the vertical
/// axis for the whole gesture and its deceleration, even when the page is zoomed wider than the
/// screen. A drag that starts sideways or diagonally pans freely in both axes and follows the
/// finger, like Preview on a PDF. UIScrollView's `isDirectionalLockEnabled` is not used: it locks
/// both ways (a sideways start would lose its vertical motion too) and lets a lock break mid-drag.
public enum ScrollAxisLock {
    /// A start direction within this angle of vertical locks the drag to the vertical axis
    /// (about 1.73 to 1, a little more generous than the 2 to 1 of Apple's directional lock, so a
    /// thumb's natural arc on a downward swipe still counts as vertical).
    public static let maxAngleFromVertical: CGFloat = 30
    /// Below this start movement (points) the direction comes from the velocity instead.
    public static let minTranslation: CGFloat = 2

    /// True when a drag that started with `translation` (and, if that is too short to tell,
    /// `velocity`) should stay on the vertical axis.
    public static func locksVertical(translation: CGPoint, velocity: CGPoint) -> Bool {
        let t = hypot(translation.x, translation.y) >= minTranslation ? translation : velocity
        guard t.x != 0 || t.y != 0 else { return false }
        let ratio = CGFloat(tan(Double(maxAngleFromVertical) * .pi / 180))
        return abs(t.x) <= abs(t.y) * ratio
    }
}
