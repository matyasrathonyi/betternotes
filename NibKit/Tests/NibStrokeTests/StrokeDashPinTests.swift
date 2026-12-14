import XCTest
import CoreGraphics
@testable import NibStroke

/// The pattern became a list of on and off lengths (for dash-dot). Dashed and dotted
/// ink, and what the erasers leave of it, must stay exactly what it was: these digests were taken from the
/// earlier two-length code (its `StrokeDash.swift`) over the same strokes, bit for bit.
final class StrokeDashPinTests: XCTestCase {
    /// FNV-1a over the bit patterns of every value.
    private struct Digest {
        var h: UInt64 = 0xcbf29ce484222325
        mutating func add(_ v: Double) {
            var x = v.bitPattern
            for _ in 0..<8 { h ^= x & 0xFF; h = h &* 0x100000001b3; x >>= 8 }
        }
        mutating func add(_ p: CGPoint) { add(Double(p.x)); add(Double(p.y)) }
        mutating func add(_ s: QuadSegment) {
            add(s.p0); add(s.p1); add(s.p2); add(s.r0); add(s.r1); add(s.r2)
            add(Double(s.nibAngle)); add(Double(s.nibRatio))
        }
        mutating func add(_ e: EngineStroke) {
            add(e.dash.map { Double($0.kind.rawValue) * 1000 + Double($0.step) } ?? -1)
            add(Double(e.points.count))
            for p in e.points { add(p.x); add(p.y); add(p.t); add(p.r); add(p.force); add(p.altitude); add(p.azimuth) }
            for s in e.segments { add(s) }
        }
    }

    private static func curve(_ n: Int, r: Double) -> [StrokePoint] {
        (0...n).map { i -> StrokePoint in
            let a = Double(i) / Double(n) * 2.5 * .pi
            return StrokePoint(x: 40 + Double(i) * 1.3, y: 120 + 35 * sin(a), t: Double(i) / 240,
                               r: r * (0.8 + 0.4 * abs(sin(3 * a))), azimuth: 0.4)
        }
    }

    /// The cut of whole strokes, and as a live stroke grows, for both kinds at several widths, plain and resized.
    private func cutDigest(_ kind: StrokeDash) -> UInt64 {
        var d = Digest()
        for width in [0.6, 1.8, 2.8, 7.5] {
            for (tool, ratio) in [(EngineTool.ballPen, 1.0), (.fountainPen, 0.6), (.brushPen, 1.0)] {
                var s = EngineStroke(tool: tool, color: .inkBlack, width: width, points: Self.curve(180, r: width / 2),
                                     nibRatio: ratio, dash: StrokeDash.Pattern(kind, width: width))
                for seg in s.segments { d.add(seg) }
                s.transform = CGAffineTransform(a: 1.5, b: 0, c: 0, d: 1.5, tx: -12, ty: 7)
                for seg in s.segments { d.add(seg) }
                let line = QuadFitter.segments(Self.curve(180, r: width / 2))
                var w = QuadDash.Walker(StrokeDash.Pattern(kind, width: width))
                var grown: [QuadSegment] = []
                for chunk in stride(from: 0, to: line.count, by: 3) { w.cut(line[chunk..<min(chunk + 3, line.count)], into: &grown) }
                for seg in grown { d.add(seg) }
            }
        }
        return d.h
    }

    /// The cut (`StrokeErasing.cut`) and Standard (`removeSegments`) across the stroke at many places (inside dashes,
    /// dots and gaps).
    private func eraseDigest(_ kind: StrokeDash) -> UInt64 {
        var d = Digest()
        var cuts = 0, removals = 0
        for width in [1.0, 2.0, 4.5] {
            let s = EngineStroke(tool: .ballPen, color: .inkBlack, width: width, points: Self.curve(240, r: width / 2),
                                 dash: StrokeDash.Pattern(kind, width: width))
            for x in stride(from: 60.0, through: 330, by: 4.3) {
                let eraser = StrokeErasing.Eraser(points: [CGPoint(x: x, y: 60), CGPoint(x: x + 1, y: 180)], radius: 1.5)
                if let pieces = StrokeErasing.cut(s, eraser: eraser) { cuts += 1; for p in pieces { d.add(p) } }
                d.add(-7)
                let dot = StrokeErasing.Eraser(points: [CGPoint(x: x, y: 120 + 35 * sin((x - 40) / 1.3 / 240 * 2.5 * .pi))],
                                               radius: 1)
                if let pieces = StrokeErasing.removeSegments(s, eraser: dot) { removals += 1; for p in pieces { d.add(p) } }
                d.add(-9)
            }
        }
        // Most places erase something (the rest fall in gaps), so the pieces' places are what is pinned.
        XCTAssertGreaterThan(cuts, 60, "\(kind)")
        XCTAssertGreaterThan(removals, 60, "\(kind)")
        return d.h
    }

    func testDashedAndDottedCutAsOnMain() {
        XCTAssertEqual(cutDigest(.dashed), Self.pinned["cut dashed"], "cut dashed \(cutDigest(.dashed))")
        XCTAssertEqual(cutDigest(.dotted), Self.pinned["cut dotted"], "cut dotted \(cutDigest(.dotted))")
    }

    func testDashedAndDottedErasePiecesAsOnMain() {
        XCTAssertEqual(eraseDigest(.dashed), Self.pinned["erase dashed"], "erase dashed \(eraseDigest(.dashed))")
        XCTAssertEqual(eraseDigest(.dotted), Self.pinned["erase dotted"], "erase dotted \(eraseDigest(.dotted))")
    }

    /// Taken by running this file against the reference `StrokeDash.swift`. To recapture after a deliberate change:
    /// put that file in place, run the package tests with `--filter StrokeDashPinTests`, copy the four numbers from
    /// the failure messages.
    static let pinned: [String: UInt64] = [
        "cut dashed": 4801313049071714378, "cut dotted": 17331685510131818808,
        "erase dashed": 3516936705646062303, "erase dotted": 1152504057664641473,
    ]
}
