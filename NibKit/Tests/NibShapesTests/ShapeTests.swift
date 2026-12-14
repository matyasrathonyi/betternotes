import CoreGraphics
import Foundation
import Testing
@testable import NibShapes

func dist(_ a: CGPoint, _ b: CGPoint) -> Double { hypot(a.x - b.x, a.y - b.y) }

/// Largest distance from a fitted corner to the nearest true corner.
func cornerError(_ fit: [CGPoint], _ truth: [CGPoint]) -> Double {
    fit.map { f in truth.map { dist(f, $0) }.min()! }.max()!
}

/// How far the fitted geometry is from the truth, relative to the shape's size. nil when the kinds differ.
func geometryError(_ shape: FittedShape, _ truth: Truth) -> Double? {
    switch (shape, truth) {
    case let (.line(a, b), .line(ta, tb)):
        let len = dist(ta, tb)
        return max(min(dist(a, ta), dist(a, tb)), min(dist(b, ta), dist(b, tb))) / len
    case let (.circle(c, r), .circle(tc, tr)):
        return max(dist(c, tc), abs(r - tr)) / tr
    case let (.ellipse(c, a, b, _), .ellipse(tc, ta, tb, _)):
        return max(dist(c, tc), abs(a - ta), abs(b - tb)) / tb
    case let (.rectangle(f), .rectangle(t)), let (.triangle(f), .triangle(t)):
        let size = zip(t, t.dropFirst() + [t[0]]).map { dist($0, $1) }.min()!
        return cornerError(f, t) / size
    default:
        return nil
    }
}

@Suite struct ShapeRecognitionTests {
    /// Generated strokes per class.
    static let perClass = 120

    /// The first seed is the set the thresholds were tuned on; the second was only run after tuning.
    @Test(arguments: [("tuning", UInt64(2026_11_06)), ("held-out", UInt64(424_242))])
    func syntheticAccuracy(set: String, seed: UInt64) {
        var r = Rand(seed)
        let makers: [(String, (inout Rand) -> SyntheticStroke)] = [
            ("line", Synthetic.line),
            ("circle", { Synthetic.ellipseLike(&$0, circle: true) }),
            ("ellipse", { Synthetic.ellipseLike(&$0, circle: false) }),
            ("rectangle", Synthetic.rectangle),
            ("triangle", Synthetic.triangle),
            ("polyline", Synthetic.polyline),
            ("scribble", Synthetic.scribble),
        ]
        var totalRight = 0, total = 0
        var scribbleSnapped = 0
        for (name, make) in makers {
            var confusion: [ShapeKind: Int] = [:]
            var geo: [Double] = []
            var misses: [String] = []
            for _ in 0..<Self.perClass {
                let s = make(&r)
                let result = ShapeRecognizer.recognize(s.samples)
                confusion[result.kind, default: 0] += 1
                if result.kind == s.truth.kind, let shape = result.shape, let e = geometryError(shape, s.truth) {
                    geo.append(e)
                }
                if result.kind != s.truth.kind, misses.count < 3 {
                    if case let .scribble(style) = s.truth { misses.append("\(style)->\(result.kind)") }
                    else { misses.append("\(result.kind)") }
                }
                if case .scribble = s.truth, result.isSnappable { scribbleSnapped += 1 }
            }
            let expected = makers.first { $0.0 == name }.map { make in
                var probe = Rand(1)
                return make.1(&probe).truth.kind
            }!
            let right = confusion[expected, default: 0]
            totalRight += right
            total += Self.perClass
            let rate = Double(right) / Double(Self.perClass)
            let table = ShapeKind.allCases.compactMap { k in confusion[k].map { "\(k.rawValue) \($0)" } }.joined(separator: ", ")
            let geoText = geo.isEmpty ? "" : String(format: "; geometry error median %.3f, max %.3f",
                                                    geo.sorted()[geo.count / 2], geo.max()!)
            print(String(format: "shapes [%@] %@: %.1f%% (%@)%@%@", set, name, rate * 100, table, geoText,
                         misses.isEmpty ? "" : "; e.g. \(misses.joined(separator: ", "))"))
            #expect(rate >= 0.9, "\(name): \(table)")
            if !geo.isEmpty { #expect(geo.sorted()[geo.count / 2] < 0.08, "\(name) geometry") }
        }
        print(String(format: "shapes [%@] overall: %.1f%% of %d; scribbles snapped: %d", set, Double(totalRight) / Double(total) * 100, total, scribbleSnapped))
        #expect(scribbleSnapped == 0)
    }

    @Test func cleanShapesAreExact() throws {
        // A perfect circle drawn from samples recovers centre and radius.
        let circle = (0...120).map { i -> ShapeSample in
            let a = Double(i) / 120 * 2 * .pi
            return ShapeSample(x: 100 + 50 * cos(a), y: 200 + 50 * sin(a), t: Double(i) / 240)
        }
        let c = ShapeRecognizer.recognize(circle)
        #expect(c.kind == .circle)
        if case let .circle(center, radius) = c.shape {
            #expect(abs(center.x - 100) < 0.5 && abs(center.y - 200) < 0.5)
            #expect(abs(radius - 50) < 0.5)
        }
        #expect(c.confidence > 0.9)

        // An axis-aligned square comes back as the same square, starting at the first corner drawn.
        let square: [CGPoint] = [CGPoint(x: 10, y: 10), CGPoint(x: 110, y: 10), CGPoint(x: 110, y: 110), CGPoint(x: 10, y: 110), CGPoint(x: 10, y: 10)]
        var samples: [ShapeSample] = []
        for i in 0..<4 {
            for k in 0..<40 {
                let u = Double(k) / 40
                let p = CGPoint(x: square[i].x + (square[i + 1].x - square[i].x) * u, y: square[i].y + (square[i + 1].y - square[i].y) * u)
                samples.append(ShapeSample(p, t: Double(samples.count) / 240))
            }
        }
        samples.append(ShapeSample(square[4], t: Double(samples.count) / 240))
        let rect = ShapeRecognizer.recognize(samples)
        #expect(rect.kind == .rectangle)
        guard case let .rectangle(corners) = rect.shape else { Issue.record("no rectangle"); return }
        #expect(cornerError(corners, Array(square.prefix(4))) < 0.5)
        #expect(dist(corners[0], square[0]) < 0.5)
        #expect(dist(corners[1], square[1]) < 0.5, "drawing order kept")

        // A slightly tilted line snaps to horizontal.
        let line = (0...50).map { i in ShapeSample(x: 20 + Double(i) * 4, y: 50 + Double(i) * 0.08, t: Double(i) / 240) }
        let l = ShapeRecognizer.recognize(line)
        guard case let .line(a, b) = l.shape else { Issue.record("no line"); return }
        #expect(abs(a.y - b.y) < 1e-9)
        #expect(abs(dist(a, b) - 200) < 1)
    }

    @Test func degenerateInputIsNone() {
        #expect(ShapeRecognizer.recognize([]).kind == .none)
        #expect(ShapeRecognizer.recognize([ShapeSample(x: 1, y: 1, t: 0)]).kind == .none)
        let dot = (0..<30).map { ShapeSample(x: 5 + Double($0 % 3), y: 5, t: Double($0) / 240) }
        #expect(ShapeRecognizer.recognize(dot).kind == .none)
        // A line drawn back over itself is not a shape.
        let back = (0...40).map { i -> ShapeSample in
            let u = Double(i) / 20
            return ShapeSample(x: 10 + 100 * (u <= 1 ? u : 2 - u), y: 30, t: Double(i) / 240)
        }
        #expect(!ShapeRecognizer.recognize(back).isSnappable)
    }
}

@Suite struct HoldDetectorTests {
    func moving(_ n: Int) -> [ShapeSample] {
        (0..<n).map { ShapeSample(x: Double($0) * 3, y: 0, t: Double($0) / 120) }
    }

    @Test func detectsAHoldAtTheEnd() {
        var s = moving(40)
        let last = s.last!
        for k in 1...96 {
            s.append(ShapeSample(x: last.x + sin(Double(k)) * 1.5, y: cos(Double(k)) * 1.5, t: last.t + Double(k) / 120))
        }
        #expect(HoldDetector.isHolding(s))
        // Moving samples within 6 pt of the end count as part of the hold too.
        #expect(abs(HoldDetector.holdDuration(s) - 0.8) < 0.03)
        #expect((37...39).contains(HoldDetector.holdStart(s)))
    }

    @Test func movingPenIsNotHolding() {
        #expect(!HoldDetector.isHolding(moving(200)))
        #expect(HoldDetector.holdDuration(moving(200)) < 0.03)
    }

    @Test func shortPauseIsNotEnough() {
        var s = moving(40)
        let last = s.last!
        for k in 1...30 { s.append(ShapeSample(x: last.x, y: 0, t: last.t + Double(k) / 120)) }
        #expect(!HoldDetector.isHolding(s))
        #expect(HoldDetector.isHolding(s, duration: 0.2))
    }

    @Test func driftBeyondTheRadiusRestartsTheHold() {
        var s = moving(40)
        let last = s.last!
        // Slow drift of 12 pt over 0.5 s: only the last 6 pt count.
        for k in 1...60 { s.append(ShapeSample(x: last.x + Double(k) * 0.2, y: 0, t: last.t + Double(k) / 120)) }
        #expect(!HoldDetector.isHolding(s))
    }

    @Test func timerKeepsTheHoldGrowingWithoutSamples() {
        let s = moving(40)
        let last = s.last!.t
        #expect(!HoldDetector.isHolding(s, now: last + 0.2))
        #expect(HoldDetector.isHolding(s, now: last + 0.8))
    }

    /// fix/approved-small-choices: Draw and Hold waits 0.72 s; Nib snapped at 0.4 s before.
    /// A rest of 0.6 s is a pause, not a hold (it snapped before).
    @Test func holdIsTheStandardTime() {
        #expect(HoldDetector.defaultDuration == 0.72)
        let s = moving(40)
        let last = s.last!.t
        #expect(!HoldDetector.isHolding(s, now: last + 0.6))
        #expect(HoldDetector.isHolding(s, now: last + 0.75))
    }

    @Test func recogniserIgnoresTheHoldTail() {
        var s = (0...60).map { ShapeSample(x: 20 + Double($0) * 3, y: 40, t: Double($0) / 240) }
        let last = s.last!
        // A hook while holding would bend the line; it lies within the hold radius and is dropped.
        for k in 1...60 { s.append(ShapeSample(x: last.x - 4 + Double(k % 3), y: 40 + 4, t: last.t + Double(k) / 120)) }
        let r = ShapeRecognizer.recognize(s)
        #expect(r.kind == .line)
    }
}

@Suite struct ShapeOutlineTests {
    @Test func polygonOutlineRepeatsCornersAndCloses() {
        let tri = FittedShape.triangle(corners: [CGPoint(x: 0, y: 0), CGPoint(x: 30, y: 0), CGPoint(x: 0, y: 30)])
        let o = tri.outline(spacing: 3)
        #expect(o.closed)
        #expect(o.points.first == o.points.last)
        #expect(o.corners.count == 4)
        for c in o.corners { #expect(o.points[c] == o.points[c + 1] && o.points[c + 1] == o.points[c + 2]) }
        let gaps = zip(o.points, o.points.dropFirst()).map { dist($0, $1) }
        #expect(gaps.max()! <= 3.0 + 1e-9)
    }

    @Test func ellipseOutlineLiesOnTheEllipse() {
        let e = FittedShape.ellipse(center: CGPoint(x: 50, y: 60), radiusX: 40, radiusY: 20, rotation: 0.3)
        let o = e.outline(spacing: 2)
        #expect(o.closed && o.points.count > 24)
        for p in o.points {
            let q = CGPoint(x: p.x - 50, y: p.y - 60)
            let u = q.x * cos(-0.3) - q.y * sin(-0.3), v = q.x * sin(-0.3) + q.y * cos(-0.3)
            #expect(abs((u / 40) * (u / 40) + (v / 20) * (v / 20) - 1) < 1e-9)
        }
    }

    @Test func lineOutlineKeepsEndpoints() {
        let o = FittedShape.line(start: CGPoint(x: 0, y: 0), end: CGPoint(x: 10, y: 0)).outline(spacing: 3)
        #expect(!o.closed)
        #expect(o.points.first == CGPoint(x: 0, y: 0) && o.points.last == CGPoint(x: 10, y: 0))
    }
}
