import CoreGraphics
import Foundation
import Testing
import NibEditing
import NibShapes

/// Samples along `points` at 120 Hz, then `hold` seconds resting at the last point with no new samples
/// (a mouse or a still Pencil). Returns the samples and the lift time.
private func stroke(_ points: [CGPoint], hold: Double) -> (samples: [ShapeSample], lift: Double) {
    var out: [ShapeSample] = []
    var t = 0.0
    for (i, p) in points.enumerated() {
        if i > 0 {
            let q = points[i - 1]
            let d = hypot(p.x - q.x, p.y - q.y)
            let n = max(1, Int(d / 4))
            for k in 1...n {
                t += 1.0 / 120
                let f = Double(k) / Double(n)
                out.append(ShapeSample(x: q.x + (p.x - q.x) * f, y: q.y + (p.y - q.y) * f, t: t))
            }
        } else {
            out.append(ShapeSample(p, t: t))
        }
    }
    return (out, t + hold)
}

private func circle(center: CGPoint, radius: Double, wobble: Double = 0) -> [CGPoint] {
    (0...72).map { i in
        let a = Double(i) / 72 * 2 * .pi
        let r = radius * (1 + wobble * sin(a * 5))
        return CGPoint(x: center.x + r * cos(a), y: center.y + r * sin(a))
    }
}

private func plan(_ tool: ToolState.Tool, _ s: (samples: [ShapeSample], lift: Double), hold: Bool = true,
                  straight: Bool = false) -> InkSnapping.Plan {
    InkSnapping.plan(tool: tool, samples: s.samples, liftTime: s.lift, strokeStart: s.samples.first?.point,
                     strokeEnd: s.samples.last?.point, drawAndHold: hold, highlighterStraightLine: straight)
}

private func kind(_ p: InkSnapping.Plan) -> ShapeKind? {
    if case let .replace(kind, _) = p { return kind }
    return nil
}

/// Holds rest 1 s: Draw and Hold waits `HoldDetector.defaultDuration` (0.72 s).
@Suite struct DrawAndHoldTests {
    let roughCircle = circle(center: CGPoint(x: 200, y: 200), radius: 60, wobble: 0.03)
    let rect = [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 102), CGPoint(x: 301, y: 220),
                CGPoint(x: 99, y: 219), CGPoint(x: 100, y: 101)]

    @Test func heldCircleSnaps() {
        let p = plan(.pen, stroke(roughCircle, hold: 1))
        #expect(kind(p) == .circle)
        if case let .replace(_, points) = p {
            // On the fitted circle, closed.
            for q in points { #expect(abs(hypot(q.x - 200, q.y - 200) - 60) < 3) }
            #expect(hypot(points.first!.x - points.last!.x, points.first!.y - points.last!.y) < 1e-6)
        }
    }

    @Test func noHoldNoSnap() {
        #expect(plan(.pen, stroke(roughCircle, hold: 0.1)) == .keep)
        #expect(plan(.pen, stroke(roughCircle, hold: 0)) == .keep)
    }

    @Test func settingOffNoSnap() {
        #expect(plan(.pen, stroke(roughCircle, hold: 1), hold: false) == .keep)
    }

    @Test func pencilAndHighlighterSnapToo() {
        #expect(kind(plan(.pencil, stroke(rect, hold: 1))) == .rectangle)
        #expect(kind(plan(.highlighter, stroke(rect, hold: 1), straight: false)) == .rectangle)
    }

    @Test func lassoAndEraserNeverSnap() {
        #expect(plan(.lasso, stroke(rect, hold: 1)) == .keep)
        #expect(plan(.eraser, stroke(rect, hold: 1)) == .keep)
    }

    @Test func heldLineSnapsStraight() {
        let p = plan(.pen, stroke([CGPoint(x: 50, y: 50), CGPoint(x: 150, y: 53), CGPoint(x: 250, y: 51)], hold: 1))
        #expect(kind(p) == .line)
        if case let .replace(_, points) = p {
            // Within 4 degrees of horizontal: straightened.
            #expect(Set(points.map { ($0.y * 1000).rounded() }).count == 1)
        }
    }

    @Test func scribbleDoesNotSnap() {
        var pts: [CGPoint] = []
        for i in 0..<40 {
            let x = 100 + Double(i) * 6
            pts.append(CGPoint(x: x, y: 200 + sin(Double(i) * 1.7) * 25 + cos(Double(i) * 0.9) * 12))
        }
        #expect(plan(.pen, stroke(pts, hold: 0.8)) == .keep)
    }

    @Test func strokePointsGiveTheShapeWhenTouchesMissTheStart() {
        // Seen on Mac Catalyst: the touch samples began a third of the way round; the stroke is whole.
        let full = stroke(roughCircle, hold: 1)
        let late = Array(full.samples.dropFirst(full.samples.count / 3))
        let touchesOnly = InkSnapping.plan(tool: .pen, samples: late, liftTime: full.lift, strokeStart: nil,
                                           strokeEnd: nil, drawAndHold: true, highlighterStraightLine: false)
        #expect(touchesOnly == .keep)
        let withPath = InkSnapping.plan(tool: .pen, samples: late, liftTime: full.lift, strokeStart: nil,
                                        strokeEnd: nil, strokePoints: full.samples, drawAndHold: true,
                                        highlighterStraightLine: false)
        #expect(kind(withPath) == .circle)
        // The hold still comes from the touches: no hold, no snap, whatever the path.
        let quick = InkSnapping.plan(tool: .pen, samples: late, liftTime: late.last!.t, strokeStart: nil,
                                     strokeEnd: nil, strokePoints: full.samples, drawAndHold: true,
                                     highlighterStraightLine: false)
        #expect(quick == .keep)
    }

    @Test func holdMustBeAtTheEnd() {
        // Rests 0.6 s half way, then moves on: not a hold at the end.
        var s = stroke(Array(roughCircle.prefix(36)), hold: 0)
        let pause = s.samples.last!.t + 0.6
        let rest = stroke(Array(roughCircle.suffix(37)), hold: 0).samples.map {
            ShapeSample(x: $0.x, y: $0.y, t: $0.t + pause)
        }
        s.samples += rest
        s.lift = s.samples.last!.t + 0.05
        #expect(plan(.pen, s) == .keep)
    }
}

@Suite struct HighlighterStraightLineTests {
    @Test func everyStrokeBecomesALineWithoutHold() {
        let wavy = (0...30).map { CGPoint(x: 40 + Double($0) * 8, y: 100 + sin(Double($0)) * 6 + Double($0) * 2) }
        let p = plan(.highlighter, stroke(wavy, hold: 0), straight: true)
        guard case let .replace(kind, points) = p else { Issue.record("no line"); return }
        #expect(kind == .line)
        #expect(points.first == CGPoint(x: 40, y: 100))
        let last = points.last!
        #expect(abs(last.x - 280) < 1e-9 && abs(last.y - (100 + sin(30.0) * 6 + 60)) < 1e-9)
    }

    @Test func nearHorizontalIsStraightened() {
        guard case let .replace(_, points) = InkSnapping.straightLine(from: CGPoint(x: 0, y: 0),
                                                                     to: CGPoint(x: 100, y: 3)) else {
            Issue.record("no line"); return
        }
        #expect(points.allSatisfy { abs($0.y - 1.5) < 1e-9 })
        #expect(abs(points.first!.x - (50 - hypot(100, 3) / 2)) < 1e-9)
    }

    @Test func steepLineKeepsItsAngle() {
        guard case let .replace(_, points) = InkSnapping.straightLine(from: .zero, to: CGPoint(x: 100, y: 30)) else {
            Issue.record("no line"); return
        }
        #expect(points.first == .zero && points.last == CGPoint(x: 100, y: 30))
    }

    @Test func dotStays() {
        #expect(InkSnapping.straightLine(from: .zero, to: CGPoint(x: 1, y: 1)) == .keep)
    }

    @Test func offMeansDrawAndHoldRules() {
        let wavy = (0...30).map { CGPoint(x: 40 + Double($0) * 8, y: 100 + sin(Double($0)) * 6) }
        #expect(plan(.highlighter, stroke(wavy, hold: 0), straight: false) == .keep)
    }

    @Test func storedSettingsDefaultOnAndOldStateGetsThem() throws {
        let s = ToolState()
        #expect(s.drawAndHold && s.highlighterStraightLine)
        let old = try JSONDecoder().decode(ToolState.self, from: Data(#"{"tool":"pen"}"#.utf8))
        #expect(old.drawAndHold)
        var off = ToolState()
        off.drawAndHold = false
        let back = try JSONDecoder().decode(ToolState.self, from: JSONEncoder().encode(off))
        #expect(!back.drawAndHold)
    }
}

@Suite struct StrokeTrackerTests {
    func s(_ x: Double, _ t: Double) -> ShapeSample { ShapeSample(x: x, y: 0, t: t) }

    @Test func endThenChangeHandsOverWithLiftTime() {
        var tr = StrokeTracker()
        tr.began(strokeCount: 4, at: s(0, 0))
        tr.moved(to: s(10, 0.1))
        tr.ended(at: s(10, 0.9))
        let f = tr.drawingChanged(strokeCount: 5, now: 1.2)
        #expect(f?.liftTime == 0.9)
        #expect(f?.samples.count == 3)
        #expect(!tr.isTracking)
    }

    @Test func changeBeforeEndUsesNow() {
        var tr = StrokeTracker()
        tr.began(strokeCount: 0, at: s(0, 0))
        tr.moved(to: s(10, 0.1))
        #expect(tr.drawingChanged(strokeCount: 1, now: 0.7)?.liftTime == 0.7)
        // The late end does not start anything.
        tr.ended(at: s(10, 0.75))
        #expect(tr.drawingChanged(strokeCount: 2, now: 0.8) == nil)
    }

    @Test func otherChangesAreNotStrokes() {
        var tr = StrokeTracker()
        tr.began(strokeCount: 3, at: s(0, 0))
        tr.ended(at: s(5, 0.2))
        // An erase split strokes, or nothing was added.
        #expect(tr.drawingChanged(strokeCount: 5, now: 0.3) == nil)
        tr.began(strokeCount: 3, at: s(0, 0))
        #expect(tr.drawingChanged(strokeCount: 3, now: 0.3) == nil)
        // Not tracking at all.
        #expect(tr.drawingChanged(strokeCount: 4, now: 0.3) == nil)
    }

    @Test func cancelDropsTheGesture() {
        var tr = StrokeTracker()
        tr.began(strokeCount: 0, at: s(0, 0))
        tr.cancel()
        #expect(tr.drawingChanged(strokeCount: 1, now: 1) == nil)
    }

    @Test func samplesOutOfOrderAreIgnored() {
        var tr = StrokeTracker()
        tr.began(strokeCount: 0, at: s(0, 1))
        tr.moved(to: s(1, 0.5))
        tr.moved(to: s(2, 1.1))
        #expect(tr.samples.map(\.x) == [0, 2])
    }
}
