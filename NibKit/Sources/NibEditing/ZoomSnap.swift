import CoreGraphics

/// Where a notebook pinch settles. Zoom factors are multiples of the fit zoom (1 = the whole
/// first page on screen). `fitWidth` is the factor at which the page is exactly as wide as the screen.
///
/// A pinch that ends with the page about as wide as the screen snaps to the screen width;
/// a quick pinch out snaps to the screen width, a quick pinch in goes back to the zoom before that.
public enum ZoomSnap {
    /// A pinch ending within 8% of the screen width snaps to it.
    public static let widthTolerance: CGFloat = 0.08
    /// Scale per second (UIPinchGestureRecognizer.velocity) above which a pinch counts as quick.
    /// Slow, deliberate pinches stay near 1 per second; a flick runs 4 to 10.
    public static let quickVelocity: CGFloat = 3.0

    /// A double tap goes to the screen width; at the width it goes back to the
    /// whole page (1). Where the width is no wider than the whole page, it goes to the whole page.
    public static func doubleTapTarget(factor: CGFloat, fitWidth: CGFloat, maxFactor: CGFloat) -> CGFloat {
        let width = min(fitWidth, maxFactor)
        guard width > 1.01 else { return 1 }
        return abs(factor / width - 1) <= 0.02 ? 1 : width
    }

    public static func isNear(_ factor: CGFloat, fitWidth: CGFloat) -> Bool {
        fitWidth > 0 && abs(factor / fitWidth - 1) <= widthTolerance
    }

    /// The factor to settle at, or nil to stay where the pinch left the page.
    /// - Parameters:
    ///   - factor: the zoom when the pinch ended (after UIKit's bounce to the limits).
    ///   - start: the zoom when the pinch began.
    ///   - velocity: the pinch's last scale velocity (positive zooms in).
    ///   - previous: the zoom the page was at before its last snap to the screen width.
    public static func target(factor: CGFloat, start: CGFloat, fitWidth: CGFloat, velocity: CGFloat,
                              previous: CGFloat?, minFactor: CGFloat = 1, maxFactor: CGFloat) -> CGFloat? {
        guard fitWidth > minFactor, factor > 0 else { return nil }
        let width = min(fitWidth, maxFactor)
        var target: CGFloat?
        if velocity >= quickVelocity {
            // Quick pinch out: up to the screen width, unless the page was already that wide or wider.
            if start < width * 0.99 { target = width }
        } else if velocity <= -quickVelocity {
            if start > width * 1.01 {
                // From above the screen width: back down to it.
                target = width
            } else if isNear(start, fitWidth: width) {
                // From the screen width: back to the zoom before the snap (or the whole page).
                target = previous.map { min(max($0, minFactor), width) } ?? minFactor
            } else {
                target = minFactor
            }
        } else if isNear(factor, fitWidth: width), abs(factor - width) < abs(factor - minFactor) {
            // A slow pinch that ended close to the screen width, nearer to it than to the whole page.
            target = width
        }
        guard let t = target.map({ min(max($0, minFactor), maxFactor) }), abs(t - factor) > factor * 0.002 else {
            return nil
        }
        return t
    }
}
