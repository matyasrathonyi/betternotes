import CoreGraphics
import Foundation
import Testing
import NibStroke

// The fountain pen's elliptical nib in the CPU twin (QuadSegment.signedDistance), which the
// shader (NibInk.metal) mirrors in float.

@Suite struct EllipticalNibTests {
    private func dot(angle: Double, ratio: Double, r: Double = 4) -> QuadSegment {
        let c = CGPoint(x: 50, y: 70)
        var s = QuadSegment(p0: c, p1: c, p2: c, r0: r, r1: r, r2: r)
        s.nibAngle = Float(angle); s.nibRatio = Float(ratio)
        return s
    }

    /// A dot is the nib itself: semi-axis r along angle + pi/2, ratio x r along the angle.
    @Test func dotIsTheNibEllipse() {
        // The segment stores its nib in Float: build the expected ellipse from the stored values.
        for a in [0, Double.pi / 6, 1.1, -2.3] {
            for q in [0.1, 0.6, 0.9] {
                let angle = Double(Float(a)), ratio = Double(Float(q))
                let s = dot(angle: a, ratio: q)
                let r = 4.0
                for k in 0..<36 {
                    let phi = Double(k) / 36 * 2 * .pi
                    // A point on the ellipse.
                    let ma = (x: -sin(angle), y: cos(angle)), mi = (x: cos(angle), y: sin(angle))
                    let p = CGPoint(x: 50 + r * cos(phi) * ma.x + ratio * r * sin(phi) * mi.x,
                                    y: 70 + r * cos(phi) * ma.y + ratio * r * sin(phi) * mi.y)
                    #expect(abs(s.signedDistance(to: p)) < 1e-9, "\(s.signedDistance(to: p))")
                }
                // Along the axes, the distance is in page points (gradient-normalised): 1 pt outside.
                let ma = CGPoint(x: -sin(angle), y: cos(angle)), mi = CGPoint(x: cos(angle), y: sin(angle))
                #expect(abs(s.signedDistance(to: CGPoint(x: 50 + (r + 1) * ma.x, y: 70 + (r + 1) * ma.y)) - 1) < 1e-9)
                #expect(abs(s.signedDistance(to: CGPoint(x: 50 + (ratio * r + 1) * mi.x, y: 70 + (ratio * r + 1) * mi.y)) - 1) < 1e-9)
                // The centre is inside.
                #expect(s.signedDistance(to: CGPoint(x: 50, y: 70)) < 0)
                // Bounds hold the whole ellipse (major semi-axis).
                #expect(s.bounds.insetBy(dx: -1e-9, dy: -1e-9).contains(CGPoint(x: 50 + r * ma.x, y: 70 + r * ma.y)))
            }
        }
    }

    /// Ratio 1 is the round nib, whatever the angle.
    @Test func roundNibUnchanged() {
        var s = QuadSegment(p0: CGPoint(x: 0, y: 0), p1: CGPoint(x: 10, y: 5), p2: CGPoint(x: 20, y: 0), r0: 1, r1: 2, r2: 3)
        let p = CGPoint(x: 7, y: 9)
        let round = s.signedDistance(to: p)
        s.nibAngle = 1.2
        #expect(s.signedDistance(to: p) == round)
    }

    /// A lasso transform (rotation, uniform scale, mirror, move) carries the flat nib with the stroke: the
    /// transformed stroke's distance at a transformed point is the original's.
    @Test func transformTurnsTheNib() {
        let pts = (0...30).map { i -> StrokePoint in
            let u = Double(i) / 30
            return StrokePoint(x: 40 + 60 * u, y: 50 + 20 * sin(4 * u), t: u / 4, r: 3, azimuth: 0.4 + 1.5 * u)
        }
        let plain = EngineStroke(tool: .fountainPen, color: .inkBlack, width: 6, points: pts, nibRatio: 0.1)
        // Rotations and mirrors keep the fitter's pieces, so the distances must match; a scale changes how the
        // fitter splits the stroke (its tolerance is in page points), so there the turned angle is checked.
        let scaled = CGAffineTransform(scaleX: 1.5, y: 1.5).rotated(by: -2.2)
        var big = plain
        big.transform = scaled
        for (p, q) in zip(plain.points, big.pagePoints) {
            let want = atan2(Double(scaled.b) * cos(p.azimuth) + Double(scaled.d) * sin(p.azimuth),
                             Double(scaled.a) * cos(p.azimuth) + Double(scaled.c) * sin(p.azimuth))
            // A moved stroke's page points are on the ink file's grid (InkGrid): the turned angle within one azimuth step.
            #expect(abs(remainder(q.azimuth - want, 2 * .pi)) <= InkGrid.azimuthStep)
            #expect(abs(remainder(q.azimuth - (p.azimuth - 2.2), .pi)) <= InkGrid.azimuthStep)
        }
        let transforms = [CGAffineTransform(rotationAngle: 0.9).translatedBy(x: 30, y: -12),
                          CGAffineTransform(rotationAngle: -2.2),
                          CGAffineTransform(scaleX: -1, y: 1).translatedBy(x: -200, y: 0)]
        for t in transforms {
            var moved = plain
            moved.transform = t
            let scale = t.meanScale
            // A moved stroke's page points are on the ink file's grid (InkGrid), up to 0.0071 pt from the exact
            // transform, and the fitter may split nearly equal points differently: the
            // reference is the moved stroke's own page points taken back through the transform (nib angle included).
            let inv = t.inverted()
            let ref = EngineStroke(tool: plain.tool, color: plain.color, width: plain.width, points: moved.pagePoints.map { p in
                var q = p
                q.x = Double(inv.a) * p.x + Double(inv.c) * p.y + Double(inv.tx)
                q.y = Double(inv.b) * p.x + Double(inv.d) * p.y + Double(inv.ty)
                q.r = p.r / scale
                q.azimuth = atan2(Double(inv.b) * cos(p.azimuth) + Double(inv.d) * sin(p.azimuth),
                                  Double(inv.a) * cos(p.azimuth) + Double(inv.c) * sin(p.azimuth))
                return q
            }, nibRatio: plain.nibRatio)
            var checked = 0
            for k in 0..<4000 {
                let q = CGPoint(x: 30 + Double(k % 80) * 1.1, y: 30 + Double(k / 80) * 1.0)
                let d0 = ref.segments.map { $0.signedDistance(to: q) }.min()!
                let d1 = moved.segments.map { $0.signedDistance(to: q.applying(t)) }.min()!
                // The edge band, where the distance draws (antialiasing); farther out it is a first-order
                // estimate that depends on how the fitter splits the scaled stroke.
                guard abs(d0 * scale) < 1.5 else { continue }
                checked += 1
                #expect(abs(d1 - d0 * scale) < 0.05, "\(t) at \(q): \(d1) vs \(d0 * scale)")
            }
            #expect(checked > 10)
            // Without the turn the nib would stay in page orientation: the band would differ.
        }
    }

    /// The CPU raster of a straight horizontal fountain stroke has the width the nib model gives.
    @Test func rasterWidthFollowsTheNib() {
        let n = FlatNib(flatness: 1.0 / 3)
        let r = 3.0
        let pts = (0...40).map { i in
            StrokePoint(x: 10 + Double(i), y: 20, t: Double(i) / 240, r: r, azimuth: FlatNib.defaultAngle)
        }
        let stroke = EngineStroke(tool: .fountainPen, color: .inkBlack, width: 2 * r, points: pts, nibRatio: n.ratio)
        var bmp = InkBitmap(width: 60, height: 40, fill: (255, 255, 255))
        SDFRasterizer.draw([stroke], into: &bmp, origin: .zero, scale: 1)
        let ink = (0.2126 * 0x1E + 0.7152 * 0x1B + 0.0722 * 0x1B) / 255
        let width = InkMeasure.verticalSectionWidth(bmp, x: 30, rows: 0..<40, paper: 1, ink: ink)
        #expect(abs(width - 2 * r * n.widthFactor(direction: 0)) < 0.1, "\(width)")
        // Round nib: the full width.
        var round = stroke
        round.nibRatio = 1
        var bmp2 = InkBitmap(width: 60, height: 40, fill: (255, 255, 255))
        SDFRasterizer.draw([round], into: &bmp2, origin: .zero, scale: 1)
        #expect(abs(InkMeasure.verticalSectionWidth(bmp2, x: 30, rows: 0..<40, paper: 1, ink: ink) - 2 * r) < 0.1)
    }
}
