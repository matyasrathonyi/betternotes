import CoreGraphics
import Testing
import NibEditing

/// Notebook pinches settle at the screen width.
@Suite struct ZoomSnapTests {
    let width: CGFloat = 2.06 // landscape 11 inch, Letter page

    @Test func slowPinchNearTheWidthSnaps() {
        #expect(ZoomSnap.target(factor: 1.95, start: 1, fitWidth: width, velocity: 0.5, previous: nil, maxFactor: 5) == width)
        #expect(ZoomSnap.target(factor: 2.2, start: 3, fitWidth: width, velocity: -0.5, previous: nil, maxFactor: 5) == width)
    }

    @Test func slowPinchFarFromTheWidthStays() {
        #expect(ZoomSnap.target(factor: 1.5, start: 1, fitWidth: width, velocity: 0.5, previous: nil, maxFactor: 5) == nil)
        #expect(ZoomSnap.target(factor: 3, start: 1, fitWidth: width, velocity: 0.5, previous: nil, maxFactor: 5) == nil)
    }

    @Test func alreadyAtTheWidthStays() {
        #expect(ZoomSnap.target(factor: width, start: 1, fitWidth: width, velocity: 0.1, previous: nil, maxFactor: 5) == nil)
    }

    /// Portrait: the fit zoom is 93.6% of the screen width (27 pt margins). Ending at fit must not
    /// jump to the width, or a pinch could never go back to the whole page.
    @Test func portraitFitIsNotPulledToTheWidth() {
        let portrait: CGFloat = 834.0 / 781.0
        #expect(ZoomSnap.target(factor: 1, start: 1.4, fitWidth: portrait, velocity: -0.5, previous: nil, maxFactor: 5) == nil)
        #expect(ZoomSnap.target(factor: 1.01, start: 1, fitWidth: portrait, velocity: 0.5, previous: nil, maxFactor: 5) == nil)
        #expect(ZoomSnap.target(factor: 1.05, start: 1, fitWidth: portrait, velocity: 0.5, previous: nil, maxFactor: 5) == portrait)
    }

    @Test func quickPinchOutGoesToTheWidth() {
        #expect(ZoomSnap.target(factor: 1.3, start: 1, fitWidth: width, velocity: 6, previous: nil, maxFactor: 5) == width)
        // Already wider: a quick pinch out zooms freely.
        #expect(ZoomSnap.target(factor: 3.5, start: 2.5, fitWidth: width, velocity: 6, previous: nil, maxFactor: 5) == nil)
    }

    @Test func quickPinchInGoesBack() {
        // From the width: back to the zoom before the snap, or the whole page.
        #expect(ZoomSnap.target(factor: 1.7, start: width, fitWidth: width, velocity: -6, previous: 1.2, maxFactor: 5) == 1.2)
        #expect(ZoomSnap.target(factor: 1.7, start: width, fitWidth: width, velocity: -6, previous: nil, maxFactor: 5) == 1)
        // From above the width: down to the width.
        #expect(ZoomSnap.target(factor: 2.6, start: 4, fitWidth: width, velocity: -6, previous: nil, maxFactor: 5) == width)
        // From below the width: the whole page.
        #expect(ZoomSnap.target(factor: 1.2, start: 1.6, fitWidth: width, velocity: -6, previous: nil, maxFactor: 5) == 1)
    }

    @Test func widthBeyondTheMaximumIsClamped() {
        #expect(ZoomSnap.target(factor: 1.2, start: 1, fitWidth: 7, velocity: 6, previous: nil, maxFactor: 5) == 5)
        #expect(ZoomSnap.target(factor: 1.2, start: 1, fitWidth: 1, velocity: 6, previous: nil, maxFactor: 5) == nil)
    }

    @Test func doubleTapGoesToTheWidthThenTheWholePage() {
        // From the whole page, from below or above the width: the width.
        #expect(ZoomSnap.doubleTapTarget(factor: 1, fitWidth: width, maxFactor: 5) == width)
        #expect(ZoomSnap.doubleTapTarget(factor: 1.2, fitWidth: width, maxFactor: 5) == width)
        #expect(ZoomSnap.doubleTapTarget(factor: 3, fitWidth: width, maxFactor: 5) == width)
        // At the width: the whole page.
        #expect(ZoomSnap.doubleTapTarget(factor: width, fitWidth: width, maxFactor: 5) == 1)
        #expect(ZoomSnap.doubleTapTarget(factor: width * 1.01, fitWidth: width, maxFactor: 5) == 1)
        // Width no wider than the whole page (portrait): the whole page. Width past the maximum: clamped.
        #expect(ZoomSnap.doubleTapTarget(factor: 1, fitWidth: 1, maxFactor: 5) == 1)
        #expect(ZoomSnap.doubleTapTarget(factor: 1, fitWidth: 7, maxFactor: 5) == 5)
    }
}
