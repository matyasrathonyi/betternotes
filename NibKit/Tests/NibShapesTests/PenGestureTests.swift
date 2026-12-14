import CoreGraphics
import Testing
@testable import NibShapes

@Suite struct PenGestureTests {
    /// A zigzag back and forth over a word, 6 swings.
    func zigzag(x: CGFloat = 100, width: CGFloat = 120, y: CGFloat = 200, height: CGFloat = 20, swings: Int = 6) -> [CGPoint] {
        var out: [CGPoint] = []
        for i in 0...swings {
            let target = i.isMultiple(of: 2) ? x : x + width
            let start = out.last ?? CGPoint(x: x, y: y)
            for k in 1...10 {
                let t = CGFloat(k) / 10
                out.append(CGPoint(x: start.x + (target - start.x) * t, y: y + height * CGFloat(i) / CGFloat(swings) + t))
            }
        }
        return out
    }

    func circle(center: CGPoint, r: CGFloat, turns: CGFloat = 1, n: Int = 60) -> [CGPoint] {
        (0...n).map { i in
            let a = CGFloat(i) / CGFloat(n) * 2 * .pi * turns
            return CGPoint(x: center.x + r * cos(a), y: center.y + r * sin(a))
        }
    }

    @Test func zigzagsAreScribbles() {
        #expect(PenGestures.isScribble(zigzag()))
    }

    @Test func linesCirclesAndShortZigzagsAreNot() {
        let line = (0..<30).map { CGPoint(x: CGFloat($0) * 5, y: 100) }
        #expect(!PenGestures.isScribble(line))
        #expect(!PenGestures.isScribble(circle(center: CGPoint(x: 100, y: 100), r: 40)))
        #expect(!PenGestures.isScribble(zigzag(swings: 2)))
    }

    @Test func coverageCountsStrokesUnderTheScribble() {
        let word = (0..<20).map { CGPoint(x: 110 + CGFloat($0) * 5, y: 210) }
        let elsewhere = (0..<20).map { CGPoint(x: 110 + CGFloat($0) * 5, y: 400) }
        #expect(PenGestures.coverage(of: word, by: zigzag(), reach: 4) > 0.9)
        #expect(PenGestures.coverage(of: elsewhere, by: zigzag(), reach: 4) == 0)
    }
}
