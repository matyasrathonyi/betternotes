import UIKit

/// A horizontal strip that scrolls (the tab row, a sub-bar too wide for a
/// narrow page area) fades out at each edge where more content continues, as Safari's tab row does,
/// so clipped tabs and slots read as "more this way" instead of as cut off. No fade when it all fits.
@MainActor
final class ScrollEdgeFade {
    let width: CGFloat
    private let mask = CAGradientLayer()

    init(width: CGFloat) {
        self.width = width
        mask.startPoint = CGPoint(x: 0, y: 0.5)
        mask.endPoint = CGPoint(x: 1, y: 0.5)
    }

    /// Call after the scroll view's layout and on every scroll.
    func update(_ scroll: UIScrollView) {
        let w = scroll.bounds.width
        guard w > 2 * width else { return }
        let left = scroll.contentOffset.x > 0.5
        let right = scroll.contentOffset.x < scroll.contentSize.width - w - 0.5
        guard left || right else {
            if scroll.layer.mask != nil { scroll.layer.mask = nil }
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let f = width / w
        let clear = UIColor.clear.cgColor, solid = UIColor.black.cgColor
        mask.colors = [left ? clear : solid, solid, solid, right ? clear : solid]
        mask.locations = [0, NSNumber(value: Double(f)), NSNumber(value: Double(1 - f)), 1]
        // The mask lives in the scroll view's layer, whose bounds move with the scroll.
        mask.frame = scroll.bounds
        if scroll.layer.mask !== mask { scroll.layer.mask = mask }
        CATransaction.commit()
    }
}
