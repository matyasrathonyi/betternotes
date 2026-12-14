import CoreGraphics
import Foundation
import Testing
@testable import NibShapes

/// The recogniser was tuned on `Synthetic` outlines (corners rounded by at most 3 pt, no hook, even speed).
/// Strokes drawn the way a hand draws them with a Pencil (`HandDrawn`: 240 Hz, slow round corners, wobble,
/// a gap or overdraw at the close, a hook and a drifting hold) were missed: the old recogniser
/// snapped 69% of these rectangles, 85% of the triangles, 95% of the ellipses and 97% of the circles.
@Suite struct HandDrawnShapeTests {
    static let count = 300

    /// Draw and Hold at the iPad's fit zoom: the hold radius is 8 screen points (7.4 page points at 1.08).
    static var options: ShapeOptions {
        var o = ShapeOptions()
        o.holdRadius = 7.4
        return o
    }

    static var kinds: [(String, ShapeKind, Double, (inout Rand, HandDrawn.Style) -> SyntheticStroke)] { [
        ("circle", .circle, 0.97, HandDrawn.circle),
        ("ellipse", .ellipse, 0.95, HandDrawn.ellipse),
        ("triangle", .triangle, 0.97, HandDrawn.triangle),
        ("rectangle", .rectangle, 0.95, HandDrawn.rectangle),
        ("line", .line, 0.97, HandDrawn.line),
    ] }

    @Test(arguments: [0, 1, 2, 3, 4])
    func heldHandDrawnShapesSnap(kind index: Int) {
        let (name, kind, minimum, make) = Self.kinds[index]
        var r = Rand(2026_11_12 &+ UInt64(index))
        var right = 0, held = 0
        var confusion: [ShapeKind: Int] = [:]
        var cornerMiss: [Double] = []
        for _ in 0..<Self.count {
            let s = make(&r, .random(&r))
            if HoldDetector.isHolding(s.samples, radius: Self.options.holdRadius) { held += 1 }
            let result = ShapeRecognizer.recognize(s.samples, options: Self.options)
            confusion[result.kind, default: 0] += 1
            guard result.kind == kind else { continue }
            right += 1
            if let shape = result.shape, let e = geometryError(shape, s.truth) { cornerMiss.append(e) }
        }
        let rate = Double(right) / Double(Self.count)
        let table = ShapeKind.allCases.compactMap { k in confusion[k].map { "\(k.rawValue) \($0)" } }.joined(separator: ", ")
        let median = cornerMiss.isEmpty ? 0 : cornerMiss.sorted()[cornerMiss.count / 2]
        print(String(format: "hand-drawn %@: %.1f%% (%@), geometry error median %.3f", name, rate * 100, table, median))
        #expect(held == Self.count, "\(name): the hold was not seen in every stroke")
        #expect(rate >= minimum, "\(name): \(table)")
        // The clean shape is where the hand drew it, not just the right kind.
        #expect(median < 0.12, "\(name) geometry")
    }

    @Test func heldHandDrawnArrowsSnap() {
        var r = Rand(2026_11_13)
        var arrows = 0
        var tipMiss: [Double] = []
        for _ in 0..<Self.count {
            let a = HandDrawn.arrow(&r, style: .random(&r))
            let result = ShapeRecognizer.recognize(a.samples, options: Self.options)
            guard result.shape == nil, let arrow = ArrowRecognizer.recognize(a.samples, options: Self.options) else { continue }
            arrows += 1
            let length = dist(a.truth.start, a.truth.tip)
            tipMiss.append(dist(arrow.tip, a.truth.tip) / length)
        }
        print("hand-drawn arrow: \(arrows)/\(Self.count), tip error median \(tipMiss.sorted()[tipMiss.count / 2])")
        #expect(Double(arrows) / Double(Self.count) >= 0.97)
        #expect(tipMiss.sorted()[tipMiss.count / 2] < 0.05)
    }

    /// A rounded triangle is a triangle, not the circle it is closest to in area.
    @Test func roundedTriangleIsATriangle() {
        var style = HandDrawn.Style(speed: 350, cornerSlow: 0.3, round: 0.25, wobble: 0.01, jitter: 0.3, closure: 0.05,
                                    hook: 2, drift: 1, hold: 0.7)
        var r = Rand(7)
        for _ in 0..<40 {
            style.round = r.uniform(0.15...0.28)
            let s = HandDrawn.triangle(&r, style: style)
            #expect(ShapeRecognizer.recognize(s.samples, options: Self.options).kind == .triangle)
        }
    }

    /// A hand circle a little oval (0.85) snaps to a circle.
    @Test func slightlyOvalCircleIsACircle() {
        let samples = (0...240).map { i -> ShapeSample in
            let a = Double(i) / 240 * 2 * .pi * 1.05
            return ShapeSample(x: 300 + 60 * cos(a), y: 300 + 51 * sin(a), t: Double(i) / 240)
        }
        let result = ShapeRecognizer.recognize(samples, options: Self.options)
        #expect(result.kind == .circle)
        if case let .circle(c, radius)? = result.shape {
            #expect(abs(c.x - 300) < 2 && abs(c.y - 300) < 2)
            #expect(abs(radius - 55.5) < 3)
        }
    }
}
