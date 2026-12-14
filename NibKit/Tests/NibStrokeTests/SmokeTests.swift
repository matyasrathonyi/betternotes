import Testing
import CoreGraphics
@testable import NibStroke

@Test func straightLineDistance() {
    let s = QuadSegment(p0: .zero, p1: CGPoint(x: 5, y: 0), p2: CGPoint(x: 10, y: 0), r0: 1, r1: 1, r2: 1)
    #expect(abs(s.signedDistance(to: CGPoint(x: 5, y: 3)) - 2) < 1e-9)
}
