import CoreGraphics
import Testing
import NibEditing

/// A notebook drag that starts mostly vertical stays vertical; any other start pans freely.
@Suite struct ScrollAxisLockTests {
    @Test func straightAndNearVerticalStartsLock() {
        #expect(ScrollAxisLock.locksVertical(translation: CGPoint(x: 0, y: 12), velocity: .zero))
        #expect(ScrollAxisLock.locksVertical(translation: CGPoint(x: 0, y: -12), velocity: .zero))
        // 25 degrees off vertical, either side and either way.
        #expect(ScrollAxisLock.locksVertical(translation: CGPoint(x: 4.66, y: 10), velocity: .zero))
        #expect(ScrollAxisLock.locksVertical(translation: CGPoint(x: -4.66, y: -10), velocity: .zero))
    }

    @Test func diagonalAndHorizontalStartsAreFree() {
        // 35 degrees off vertical, 45 degrees, and sideways.
        #expect(!ScrollAxisLock.locksVertical(translation: CGPoint(x: 7, y: 10), velocity: .zero))
        #expect(!ScrollAxisLock.locksVertical(translation: CGPoint(x: -10, y: 10), velocity: .zero))
        #expect(!ScrollAxisLock.locksVertical(translation: CGPoint(x: 12, y: 1), velocity: .zero))
    }

    @Test func thresholdIsThirtyDegrees() {
        #expect(ScrollAxisLock.maxAngleFromVertical == 30)
        #expect(ScrollAxisLock.locksVertical(translation: CGPoint(x: 5.7, y: 10), velocity: .zero))
        #expect(!ScrollAxisLock.locksVertical(translation: CGPoint(x: 5.8, y: 10), velocity: .zero))
    }

    @Test func tinyMovementFallsBackToVelocity() {
        #expect(ScrollAxisLock.locksVertical(translation: CGPoint(x: 1, y: 0), velocity: CGPoint(x: 10, y: 400)))
        #expect(!ScrollAxisLock.locksVertical(translation: CGPoint(x: 0, y: 1), velocity: CGPoint(x: 400, y: 10)))
        #expect(!ScrollAxisLock.locksVertical(translation: .zero, velocity: .zero))
    }
}
