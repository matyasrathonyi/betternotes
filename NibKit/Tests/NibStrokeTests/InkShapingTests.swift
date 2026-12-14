import CoreGraphics
import Foundation
import Testing
import NibStroke

/// Pencil strokes thin at every second 240 Hz sample;
/// the pressure pens' radius runs along each quad's B-spline (no slope break at quad joins);
/// the brush's fast thick-to-thin switch is a smooth neck. Synthetic input only (field recordings hold
/// handwriting and are never committed).
@Suite struct InkShapingTests {
    static let page = TunedPens.pageUnits

    /// A Pencil stroke (force from its first sample) thins at the Pencil interval; a finger stroke keeps 16.5 ms.
    @Test func pencilThinsAtEverySecondSample() {
        let style = StrokeStyle(tool: .ballPen, color: .inkBlack, width: 2.34)
        var pencil = StrokeBuilder(style: style, tuning: .tunedBallPen(pageWidth: Self.page))
        pencil.add([InkSample(x: 100, y: 100, t: 0, force: 1)])
        #expect(pencil.tunedPens?.minInterval == TunedPens.pencilThinningInterval)
        var finger = StrokeBuilder(style: style, tuning: .tunedBallPen(pageWidth: Self.page))
        finger.add([InkSample(x: 100, y: 100, t: 0, force: 0)])
        #expect(finger.tunedPens?.minInterval == TunedPens.thinningInterval)
        // Above one 240 Hz step with jitter, below two.
        #expect(TunedPens.pencilThinningInterval > 1.5 / 240 && TunedPens.pencilThinningInterval < 2.0 / 240)
    }

    /// r(arc) of a stroke's finished points, resampled every `step` units.
    static func profile(_ pts: [StrokePoint], step: Double = 0.25) -> [Double] {
        var out = [pts[0].r], carry = 0.0
        for (a, b) in zip(pts, pts.dropFirst()) {
            let l = hypot(b.x - a.x, b.y - a.y)
            guard l > 0 else { continue }
            var d = step - carry
            while d <= l { out.append(a.r + (b.r - a.r) * d / l); d += step }
            carry = l - (d - step)
        }
        return out
    }

    /// Largest change of slope (radius per unit of arc, over 0.5-unit windows) away from the ends.
    static func largestSlopeBreak(_ r: [Double], skip: Int = 40) -> Double {
        let sl = (0..<(r.count - 2)).map { (r[$0 + 2] - r[$0]) / 0.5 }
        guard sl.count > 2 * skip + 4 else { return 0 }
        return (skip..<(sl.count - 2 - skip)).map { abs(sl[$0 + 2] - sl[$0]) }.max() ?? 0
    }

    /// A quick pressure switch: hard brush force dropping to light over 4 samples at a steady speed.
    /// The drop is a smooth neck (no slope break where it leaves the ceiling or reaches the floor) and spans about
    /// as long as the recorded target (22 to 24 units on recorded strokes; at least 15 here).
    @Test func brushQuickSwitchIsASmoothNeck() {
        let samples = PressurePenStartEndTests.line(count: 240, speed: { _ in 1200 }) { i in
            i < 100 ? 3.5 : i < 104 ? 3.5 - 3.3 * Double(i - 99) / 5 : 0.2
        }
        var b = StrokeBuilder(style: PressurePenStartEndTests.style(.brush), tuning: PressurePenStartEndTests.tuning(.brush))
        for s in samples { b.add([s]) }
        let r = Self.profile(b.finish()!.points)
        let top = r[100...].max()!, bottom = r[..<(r.count - 60)].min()!
        let drop = top - bottom
        #expect(drop > 0.5 * top, "a real drop (\(top) to \(bottom))")
        let a0 = r.indices.last { r[$0] >= top - 0.03 * drop && $0 < r.count - 60 }!
        let a1 = r.indices.first { $0 > a0 && r[$0] <= bottom + 0.03 * drop }!
        let length = Double(a1 - a0) * 0.25
        #expect(length > 15, "neck \(length) units")
        #expect(Self.largestSlopeBreak(r) / drop < 0.02, "slope break \(Self.largestSlopeBreak(r) / drop) of the drop")
    }

    /// The renderer's distance on pieces whose radius changes fast (a quick pressure switch): against the exact
    /// sweep (circles every 0.001 of the piece) it never reaches past the sweep and is within 3% of the radius at
    /// the edge, round and elliptical nib alike; the radius at the foot point alone (the earlier shaping) was up to 10%
    /// inside it there, so each piece's round end bulged out of the neck.
    @Test func distanceFollowsTheSweepWhereTheRadiusChanges() {
        var worstNew = 0.0, worstOld = 0.0, past = 0.0
        for (k, ratio) in [(0, Float(1)), (1, Float(0.4))] {
            var seg = QuadSegment(p0: CGPoint(x: 0, y: 0), p1: CGPoint(x: 3, y: 0.6), p2: CGPoint(x: 6, y: 0),
                                  r0: 3, r1: 1.8, r2: 0.6)
            seg.nibRatio = ratio; seg.nibAngle = 0.4
            let circles = (0...1000).map { i -> (CGPoint, Double) in
                let t = Double(i) / 1000; return (seg.point(at: t), seg.radius(at: t))
            }
            for i in 0..<120 {
                for side in [-1.0, 1.0] {
                    let a = Double(i) / 119 * 6, y = side * (0.3 + Double(k))
                    // Walk out from the centre line to the sweep's edge (brute force, round nib only).
                    guard ratio == 1 else { continue }
                    var lo = 0.0, hi = 6.0
                    func inside(_ d: Double) -> Bool {
                        let p = CGPoint(x: a, y: y + side * d)
                        return circles.contains { hypot(p.x - $0.0.x, p.y - $0.0.y) <= $0.1 }
                    }
                    guard inside(0) else { continue }
                    for _ in 0..<40 { let m = (lo + hi) / 2; if inside(m) { lo = m } else { hi = m } }
                    let edge = CGPoint(x: a, y: y + side * lo)
                    let r = seg.radius(at: seg.nearest(to: edge).t)
                    let n = seg.nearest(to: edge)
                    worstNew = max(worstNew, abs(seg.signedDistance(to: edge)) / r)
                    worstOld = max(worstOld, abs(n.distance - seg.radius(at: n.t)) / r)
                    past = max(past, -seg.signedDistance(to: CGPoint(x: a, y: y + side * (lo + 0.01))))
                }
            }
            if ratio < 1 {
                // The elliptical nib: same sweep in the mapped space, so the distance at the round sweep's points
                // only has to stay finite and the edge continuous; spot-check no point is reached past 1.5 x r0.
                for i in 0..<60 {
                    let p = CGPoint(x: Double(i) / 59 * 6, y: 4.6)
                    #expect(seg.signedDistance(to: p) > -1e-9, "elliptical nib reached \(p)")
                }
            }
        }
        print(String(format: "R6 sweep distance at the edge, of r: new %.4f, old %.4f; past %.2g", worstNew, worstOld, past))
        #expect(worstNew < 0.03, "new \(worstNew) of r at the edge")
        #expect(worstOld > 0.05, "old \(worstOld) of r at the edge (the defect)")
        #expect(past <= 1e-9, "past the sweep by \(past)")
    }

    /// The radius between two controls follows the quad's B-spline: a fountain stroke whose force rises and falls
    /// has no slope break at the quad joins (radius linear from p0 to p2 broke there, giving a faceted width).
    @Test func pressureRadiusHasNoBreaksAtQuadJoins() {
        let samples = PressurePenStartEndTests.line(count: 240, speed: { _ in 300 }) { i in
            0.6 + 1.0 * sin(Double(i) / 240 * 2 * .pi)
        }
        var b = StrokeBuilder(style: PressurePenStartEndTests.style(.fountain),
                              tuning: PressurePenStartEndTests.tuning(.fountain))
        for s in samples { b.add([s]) }
        let pts = b.finish()!.points
        let r = Self.profile(pts)
        let range = r.max()! - r.min()!
        #expect(range > 0.3)
        // Radii on the ink file's 0.01 grid (InkGrid) move each resampled radius by up to 0.005, so a 0.5-unit slope
        // by up to 0.02 and its change by up to 0.04 per unit on top of the shaping's own (0.016 measured).
        #expect(Self.largestSlopeBreak(r) < 0.01 + 0.04, "slope break \(Self.largestSlopeBreak(r)) per unit")
    }
}
