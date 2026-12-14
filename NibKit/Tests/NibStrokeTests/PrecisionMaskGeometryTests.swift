import CoreGraphics
import Foundation
import Testing
@testable import NibStroke

/// The geometry under the Precision eraser's masks: the sweep is lines around the eraser's circles
/// within `sweepTolerance`, regions too small to keep count as erased, and the mask's cell index grows with its edges'
/// length (a rotated page-size mask used to index every cell of each edge's box).
@Suite struct PrecisionMaskGeometryTests {
    @Test func theSweepIsLinesOnTheCircles() {
        let e = StrokeErasing.Eraser(points: [CGPoint(x: 50, y: 50), CGPoint(x: 90, y: 70), CGPoint(x: 90, y: 70), CGPoint(x: 120, y: 40)],
                                     radius: 25)
        let path = StrokeErasing.sweep(e)
        var curves = 0
        path.applyWithBlock { el in
            if el.pointee.type == .addQuadCurveToPoint || el.pointee.type == .addCurveToPoint { curves += 1 }
        }
        #expect(curves == 0)
        // The union, as the non-zero fill: inside every circle and band, outside beyond them.
        let m = InkMask(path: path)
        for k in 0..<720 {
            let a = Double(k) * .pi / 360
            for c in e.points {
                let p = CGPoint(x: c.x + 25 * cos(a), y: c.y + 25 * sin(a))
                // The region holds every circle and reaches at most the tolerance past it.
                #expect(m.contains(p), "\(p)")
                let past = CGPoint(x: c.x + (25 + StrokeErasing.sweepTolerance + 1e-6) * cos(a),
                                   y: c.y + (25 + StrokeErasing.sweepTolerance + 1e-6) * sin(a))
                #expect(!m.contains(past) || e.distance(to: past) <= 25 + StrokeErasing.sweepTolerance, "\(past)")
            }
        }
        #expect(m.contains(CGPoint(x: 70, y: 60)) && !m.contains(CGPoint(x: 70, y: 100)) && !m.contains(CGPoint(x: 20, y: 20)))
        #expect(StrokeErasing.circleSides(25) >= 78 && StrokeErasing.circleSides(0.001) == 16)
    }

    /// A rect minus a hole, rotated by 0.5 rad (a lasso rotation): its index holds about one entry per cell an edge
    /// crosses, not its edges' boxes; distance and winding still match a full scan (InkMaskTests covers the rest).
    @Test func longDiagonalEdgesIndexOnlyTheCellsTheyCross() {
        let rect = CGPath(rect: CGRect(x: 0, y: 0, width: 560, height: 760), transform: nil)
        let hole = CGPath(ellipseIn: CGRect(x: 200, y: 300, width: 100, height: 100), transform: nil)
        var t = CGAffineTransform(rotationAngle: 0.5)
        let m = InkMask(path: rect.subtracting(hole).copy(using: &t)!)
        let length = m.edges.reduce(0.0) { $0 + hypot(Double($1.b.x - $1.a.x), Double($1.b.y - $1.a.y)) }
        // Each edge's cells: a band at most 2 cells wide along it (half-cell pieces' boxes), plus its ends' cells.
        let bound = Int(3 * length / Double(InkMask.cell)) + 4 * m.edges.count
        print("[mask index] \(m.edges.count) edges, \(Int(length)) pt long: \(m.cellEntries) cell entries (bound \(bound))")
        #expect(m.cellEntries <= bound)
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<500 {
            let p = CGPoint(x: Double.random(in: -450...560, using: &rng), y: Double.random(in: -50...950, using: &rng))
            let scan = m.edges.map { e -> Double in
                let abx = Double(e.b.x - e.a.x), aby = Double(e.b.y - e.a.y), apx = Double(p.x - e.a.x), apy = Double(p.y - e.a.y)
                let u = min(max((apx * abx + apy * aby) / max(abx * abx + aby * aby, 1e-300), 0), 1)
                return hypot(apx - u * abx, apy - u * aby)
            }.min()!
            #expect(abs(m.distance(to: p) - scan) < 1e-9, "\(p)")
            let l = m.local(in: CGRect(x: p.x - 10, y: p.y - 10, width: 20, height: 20))
            #expect(InkMask.winding(at: p, l) == m.winding(at: p), "\(p)")
        }
    }

    /// What is left of a stroke after the eraser has to be big enough for PencilKit to keep (else it reads back as no
    /// mask, the whole stroke shown again): a sliver counts as fully erased and the stroke is deleted.
    @Test func aSliverLeftCountsAsErased() throws {
        let pts = (0...200).map { StrokePoint(x: 50 + Double($0) * 0.5, y: 50, t: Double($0) / 240, r: 2) }
        let s = EngineStroke(tool: .ballPen, color: .inkBlack, width: 4, points: pts)
        // Two passes along the line leave only a 0.02 pt gap between them inside the stroke's region.
        let above = StrokeErasing.Eraser(points: [CGPoint(x: 0, y: 50 - 20.01), CGPoint(x: 200, y: 50 - 20.01)], radius: 20)
        let below = StrokeErasing.Eraser(points: [CGPoint(x: 0, y: 50 + 20.01), CGPoint(x: 200, y: 50 + 20.01)], radius: 20)
        let one = try #require(StrokeErasing.mask(s, eraser: above))
        #expect(one.count == 1)
        let two = try #require(StrokeErasing.mask(one[0], eraser: below))
        #expect(two.isEmpty, "a 0.02 pt sliver was kept as the stroke's mask")
        #expect(StrokeErasing.area(InkMask(path: CGPath(rect: CGRect(x: -3, y: -2, width: 6, height: 4), transform: nil))) == 24)
    }
}
