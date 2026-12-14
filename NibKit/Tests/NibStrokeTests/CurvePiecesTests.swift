import CoreGraphics
import Foundation
import Testing
import NibStroke

/// A smooth bend is drawn as pieces that follow it, not as long
/// parabolas meeting at kinks. Synthetic input: a smooth curve sampled every 0.75 page pt, as the fitted shaping
/// hands its B-spline to the fit.
@Suite struct CurvePiecesTests {
    static func turn(_ a: CGVector, _ b: CGVector) -> Double {
        abs(atan2(Double(a.dx * b.dy - a.dy * b.dx), Double(a.dx * b.dx + a.dy * b.dy))) * 180 / .pi
    }

    /// Circles of radius 2 to 8 page pt: every joint smooth (under 0.5 degree; the earlier fit: 5 to 14). A tight
    /// wave (4 pt amplitude, 19 pt wavelength): joints under 12 degrees (before: 24), the rest at its inflections,
    /// where one parabola cannot follow. No piece turns more than `QuadFitter.maxTurn` (before: 72 degrees).
    @Test func bendsArePiecesThatFollowThem() {
        var worstJoint = 0.0, worstTurn = 0.0, worstCircleJoint = 0.0
        var curves: [[StrokePoint]] = []
        for radius in [2.0, 3.0, 5.0, 8.0] {
            let n = Int(2 * .pi * radius / 0.75)
            curves.append((0...n).map { i in
                let a = Double(i) / Double(n) * 2 * .pi * 0.9
                return StrokePoint(x: 100 + radius * cos(a), y: 100 + radius * sin(a), t: Double(i) / 240, r: 0.96)
            })
        }
        curves.append((0...400).map { i in
            let x = Double(i) * 0.6
            return StrokePoint(x: 50 + x, y: 200 + 4 * sin(x / 3), t: Double(i) / 240, r: 0.96)
        })
        for pts in curves {
            let segs = QuadFitter.segments(pts)
            var js: [Double] = []
            for (a, b) in zip(segs, segs.dropFirst()) {
                js.append(Self.turn(CGVector(dx: a.p2.x - a.p1.x, dy: a.p2.y - a.p1.y), CGVector(dx: b.p1.x - b.p0.x, dy: b.p1.y - b.p0.y)))
            }
            js.sort()
            if pts.count < 100 { worstCircleJoint = max(worstCircleJoint, js.last ?? 0) }
            let tn = segs.map { Self.turn(CGVector(dx: $0.p1.x - $0.p0.x, dy: $0.p1.y - $0.p0.y), CGVector(dx: $0.p2.x - $0.p1.x, dy: $0.p2.y - $0.p1.y)) }
            print(String(format: "R7 curve %d points: %d pieces, joints p50 %.2f max %.2f deg, piece turn max %.1f deg", pts.count, segs.count, js.isEmpty ? 0 : js[js.count / 2], js.last ?? 0, tn.max() ?? 0))
            for s in segs {
                worstTurn = max(worstTurn, Self.turn(CGVector(dx: s.p1.x - s.p0.x, dy: s.p1.y - s.p0.y),
                                                     CGVector(dx: s.p2.x - s.p1.x, dy: s.p2.y - s.p1.y)))
            }
            for (_, (a, b)) in zip(segs, segs.dropFirst()).enumerated() {
                let j = Self.turn(CGVector(dx: a.p2.x - a.p1.x, dy: a.p2.y - a.p1.y), CGVector(dx: b.p1.x - b.p0.x, dy: b.p1.y - b.p0.y))
                worstJoint = max(worstJoint, Self.turn(CGVector(dx: a.p2.x - a.p1.x, dy: a.p2.y - a.p1.y),
                                                       CGVector(dx: b.p1.x - b.p0.x, dy: b.p1.y - b.p0.y)))
            }
        }
        print(String(format: "R7 curve pieces: worst joint %.2f deg, worst piece turn %.1f deg", worstJoint, worstTurn))
        #expect(worstCircleJoint < 0.5)
        #expect(worstJoint < 12)
        #expect(worstTurn <= QuadFitter.maxTurn * 180 / .pi + 1e-6)
    }
}
