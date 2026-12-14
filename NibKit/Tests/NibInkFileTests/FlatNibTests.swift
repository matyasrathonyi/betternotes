import CoreGraphics
import Foundation
import NibInkFile
import NibStroke
import Testing

/// A flat nib's angle lives in each point's azimuth (`QuadFitter` reads it as every piece's `nibAngle`), so the file
/// keeps the azimuth of any stroke with a nib ratio under 1: the fountain pen's, and a brush stroke's with Tip
/// Flatness or converted from PencilKit's elliptical brush ink (`InkGrid.pose(for:nibRatio:)`).
@Suite struct FlatNibTests {
    static func brush(nibRatio: Double) -> EngineStroke {
        let pts = (0..<60).map { i -> StrokePoint in
            let u = Double(i) / 59
            return StrokePoint(x: 40 + 200 * u, y: 120 + 15 * sin(6 * u), t: Double(i) / 240, r: 2 + u,
                               force: 1.2, altitude: 0.9, azimuth: -1.1 + 2.3 * u)
        }
        return InkGrid.snapped(EngineStroke(tool: .brushPen, color: .inkBlack, width: 4, points: pts,
                                            nibRatio: nibRatio))
    }

    static func roundTrip(_ e: EngineStroke) throws -> EngineStroke {
        let data = NibInkFile.encode([NibInkFile.Stroke(stroke: e, createdAt: Date(timeIntervalSinceReferenceDate: 8e8))])
        return try #require(try NibInkFile.decode(data).first).stroke
    }

    @Test func aFlatBrushKeepsItsNibAngle() throws {
        let e = Self.brush(nibRatio: 0.25)
        #expect(e.nibRatio < 1 && Set(e.points.map(\.azimuth)).count > 30)
        let back = try Self.roundTrip(e)
        #expect(back.nibRatio == e.nibRatio)
        #expect(back.points.map(\.azimuth) == e.points.map(\.azimuth))
        #expect(back.points == e.points)
        #expect(back.segments == e.segments)
        #expect(back.segments.allSatisfy { $0.nibRatio < 1 } && Set(back.segments.map(\.nibAngle)).count > 1)
    }

    @Test func aRoundBrushStoresNoPose() throws {
        let e = Self.brush(nibRatio: 1)
        #expect(e.points.allSatisfy { $0.azimuth == InkGrid.defaultAzimuth && $0.force == InkGrid.defaultForce })
        let back = try Self.roundTrip(e)
        #expect(back.points == e.points && back.segments == e.segments)
    }
}
