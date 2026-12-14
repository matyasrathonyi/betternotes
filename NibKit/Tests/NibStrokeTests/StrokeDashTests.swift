import XCTest
import CoreGraphics
@testable import NibStroke

/// Dashed and dotted pen ink. A dashed stroke draws only its pattern's on parts, cut along the
/// fitted centre line, the same whether cut whole (the finished stroke) or as it grows (the live stroke).
final class StrokeDashTests: XCTestCase {
    private func line(length: Double, r: Double = 1, step: Double = 2) -> [StrokePoint] {
        (0...Int(length / step)).map { i in StrokePoint(x: 20 + Double(i) * step, y: 50, t: Double(i) / 240, r: r) }
    }

    private func onLength(_ segs: [QuadSegment]) -> Double { segs.reduce(0) { $0 + QuadDash.length($1) } }

    /// The drawn runs: touching pieces merged (a dash or dot that crosses a piece joint is two pieces).
    private func runs(_ segs: [QuadSegment]) -> [(start: CGPoint, end: CGPoint)] {
        var out: [(start: CGPoint, end: CGPoint)] = []
        for s in segs {
            if let last = out.last, hypot(last.end.x - s.p0.x, last.end.y - s.p0.y) < 1e-6 {
                out[out.count - 1].end = s.p2
            } else {
                out.append((s.p0, s.p2))
            }
        }
        return out
    }

    func testPatternSizeRoundsToAStoredStep() {
        let p = StrokeDash.Pattern(.dashed, width: 1)
        XCTAssertEqual(p.step, 47)
        XCTAssertEqual(p.unit, 1, accuracy: 0.03)
        XCTAssertEqual(StrokeDash.Pattern(.dashed, step: p.step), p)
        // 5% steps: any width rounds to within 2.5%.
        for w in [0.3, 0.9, 2.1, 3.4, 7.7, 24.0] {
            XCTAssertEqual(StrokeDash.Pattern(.dotted, width: w).unit / w, 1, accuracy: 0.026, "\(w)")
        }
    }

    /// A dash shows 3.89 widths with its caps, the gap 2.92, period 6.81.
    func testDashedLineIsThePattern() {
        let stroke = EngineStroke(tool: .ballPen, color: .inkBlack, width: 2, points: line(length: 100),
                                  dash: StrokeDash.Pattern(.dashed, width: 2))
        let solid = EngineStroke(tool: .ballPen, color: .inkBlack, width: 2, points: line(length: 100))
        let total = onLength(solid.segments)
        XCTAssertEqual(total, 100, accuracy: 0.01)
        let unit = stroke.dash!.unit
        let (on, off) = (2.89 * unit, 3.92 * unit)
        // As seen: each dash is its centre line plus a round cap of half a width at each end.
        XCTAssertEqual((on + unit) / unit, 3.89, accuracy: 0.01)
        XCTAssertEqual((off - unit) / unit, 2.92, accuracy: 0.01)
        // The dashes, merged where pieces touch: starts every period, each `on` long (the last one cut short).
        var runs: [(start: Double, end: Double)] = []
        for s in stroke.segments {
            let a = Double(s.p0.x) - 20, b = Double(s.p2.x) - 20
            if let last = runs.last, abs(last.end - a) < 1e-6 { runs[runs.count - 1].end = b } else { runs.append((a, b)) }
        }
        XCTAssertEqual(runs.count, Int((100 / (on + off)).rounded(.up)))
        for (i, r) in runs.enumerated() {
            XCTAssertEqual(r.start, Double(i) * (on + off), accuracy: 0.05, "dash \(i)")
            XCTAssertEqual(r.end - r.start, min(on, 100 - r.start), accuracy: 0.05, "dash \(i)")
        }
        // The kept pieces keep the line's radius.
        XCTAssertTrue(stroke.segments.allSatisfy { abs($0.r0 - 1) < 1e-9 && abs($0.r2 - 1) < 1e-9 })
    }

    func testDottedLineIsDotsAWidthApart() {
        let stroke = EngineStroke(tool: .ballPen, color: .inkBlack, width: 2, points: line(length: 60),
                                  dash: StrokeDash.Pattern(.dotted, width: 2))
        let starts = runs(stroke.segments).map { Double($0.start.x) }
        let unit = stroke.dash!.unit
        // Round dots one width across, every 1.95 widths.
        XCTAssertEqual(starts.count, Int((60 / (1.95 * unit)).rounded(.up)))
        for (i, x) in starts.enumerated() { XCTAssertEqual(x - 20, Double(i) * 1.95 * unit, accuracy: 0.05) }
        XCTAssertTrue(runs(stroke.segments).allSatisfy { $0.end.x - $0.start.x < 0.02 * unit + 1e-6 })
    }

    /// Dash-dot: a dash 2.89 widths of centre line, 2.5 off, a dot, 2.5 off, from the first point.
    func testDashDotLineIsDashDotDashDot() {
        let stroke = EngineStroke(tool: .ballPen, color: .inkBlack, width: 2, points: line(length: 120),
                                  dash: StrokeDash.Pattern(.dashDotted, width: 2))
        let unit = stroke.dash!.unit
        XCTAssertEqual(stroke.dash!.lengths, [2.89 * unit, 2.5 * unit, 0.01 * unit, 2.5 * unit])
        let period = (2.89 + 2.5 + 0.01 + 2.5) * unit
        let rr = runs(stroke.segments).map { (Double($0.start.x) - 20, Double($0.end.x) - 20) }
        // Two runs a period, the last maybe cut short.
        let periods = Int((120 / period).rounded(.down))
        XCTAssertGreaterThanOrEqual(rr.count, 2 * periods)
        XCTAssertLessThanOrEqual(rr.count, 2 * periods + 2)
        for (i, r) in rr.enumerated() {
            let k = Double(i / 2)
            if i % 2 == 0 {
                XCTAssertEqual(r.0, k * period, accuracy: 0.05, "dash \(i / 2) start")
                XCTAssertEqual(r.1 - r.0, min(2.89 * unit, 120 - r.0), accuracy: 0.05, "dash \(i / 2) length")
            } else {
                XCTAssertEqual(r.0, k * period + (2.89 + 2.5) * unit, accuracy: 0.05, "dot \(i / 2) place")
                XCTAssertLessThan(r.1 - r.0, 0.02 * unit + 1e-6, "dot \(i / 2) is a dot")
            }
        }
        // The dashed and dotted lists are the two lengths they always were.
        XCTAssertEqual(StrokeDash.Pattern(.dashed, step: 47).lengths.count, 2)
        XCTAssertEqual(StrokeDash.Pattern(.dotted, step: 47).lengths.count, 2)
    }

    /// The live stroke cuts its pieces as they freeze, in chunks of any size, and the walker carries the phase
    /// across them: the same pieces as the whole stroke cut at once, for every kind, dash-dot included.
    func testDashDotPhaseCarriesAcrossChunks() {
        let pts = (0...200).map { i -> StrokePoint in
            let a = Double(i) / 200 * 4 * .pi
            return StrokePoint(x: 60 + 50 * cos(a) + Double(i) * 0.7, y: 100 + 30 * sin(a), t: Double(i) / 240, r: 1 + 0.5 * sin(a))
        }
        let whole = QuadFitter.segments(pts)
        for width in [0.5, 1.6, 4.2] {
            let pattern = StrokeDash.Pattern(.dashDotted, width: width)
            let once = QuadDash.cut(whole, pattern: pattern)
            for chunk in [1, 2, 5, 11] {
                var w = QuadDash.Walker(pattern)
                var grown: [QuadSegment] = []
                for c in stride(from: 0, to: whole.count, by: chunk) { w.cut(whole[c..<min(c + chunk, whole.count)], into: &grown) }
                XCTAssertEqual(grown, once, "width \(width) chunk \(chunk)")
            }
        }
    }

    func testCutAsItGrowsEqualsCutWhole() {
        // A curve, so pieces bend and dash ends fall inside pieces.
        let pts = (0...80).map { i -> StrokePoint in
            let a = Double(i) / 80 * 3 * .pi
            return StrokePoint(x: 100 + 60 * cos(a) + Double(i), y: 100 + 40 * sin(a), t: Double(i) / 240, r: 1.4)
        }
        let whole = QuadFitter.segments(pts)
        for kind in StrokeDash.allCases {
            let pattern = StrokeDash.Pattern(kind, width: 2.8)
            let once = QuadDash.cut(whole, pattern: pattern)
            var w = QuadDash.Walker(pattern)
            var grown: [QuadSegment] = []
            for chunk in stride(from: 0, to: whole.count, by: 3) { w.cut(whole[chunk..<min(chunk + 3, whole.count)], into: &grown) }
            XCTAssertEqual(grown, once, "\(kind)")
            XCTAssertGreaterThan(once.count, 3, "\(kind)")
        }
    }

    func testPieceOfAQuadIsTheSameCurve() {
        let s = QuadSegment(p0: CGPoint(x: 0, y: 0), p1: CGPoint(x: 10, y: 20), p2: CGPoint(x: 30, y: 0), r0: 1, r1: 2, r2: 3)
        let p = QuadDash.piece(s, from: 0.25, to: 0.75)
        for u in stride(from: 0.0, through: 1.0, by: 0.125) {
            let t = 0.25 + 0.5 * u
            XCTAssertEqual(p.point(at: u).x, s.point(at: t).x, accuracy: 1e-9)
            XCTAssertEqual(p.point(at: u).y, s.point(at: t).y, accuracy: 1e-9)
            XCTAssertEqual(p.radius(at: u), s.radius(at: t), accuracy: 1e-9)
        }
    }

    func testFlatNibAndScaleCarryOver() {
        var pts = line(length: 40)
        for i in pts.indices { pts[i].azimuth = 0.5 }
        var s = EngineStroke(tool: .fountainPen, color: .inkBlack, width: 2, points: pts,
                             nibRatio: 0.6, dash: StrokeDash.Pattern(.dashed, width: 2))
        XCTAssertTrue(s.segments.allSatisfy { $0.nibRatio == 0.6 })
        let before = runs(s.segments).count
        // A lasso resize to twice the size: the pattern doubles with the line, so the number of dashes stays.
        s.transform = CGAffineTransform(scaleX: 2, y: 2)
        XCTAssertEqual(runs(s.segments).count, before)
    }

    func testCentreLineBreaksAtGaps() {
        let stroke = EngineStroke(tool: .ballPen, color: .inkBlack, width: 2, points: line(length: 100),
                                  dash: StrokeDash.Pattern(.dashed, width: 2))
        var moves = 0
        QuadFitter.centreLine(stroke.segments).applyWithBlock { e in if e.pointee.type == .moveToPoint { moves += 1 } }
        var runs = 1
        for (a, b) in zip(stroke.segments, stroke.segments.dropFirst()) where a.p2 != b.p0 { runs += 1 }
        XCTAssertEqual(moves, runs)
        var solidMoves = 0
        let solid = EngineStroke(tool: .ballPen, color: .inkBlack, width: 2, points: line(length: 100))
        QuadFitter.centreLine(solid.segments).applyWithBlock { e in if e.pointee.type == .moveToPoint { solidMoves += 1 } }
        XCTAssertEqual(solidMoves, 1)
    }
}
