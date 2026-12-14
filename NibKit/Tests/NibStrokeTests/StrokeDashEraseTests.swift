import XCTest
import CoreGraphics
@testable import NibStroke

/// Erasing a dashed stroke acts only on its drawn ink, and the pieces it
/// leaves keep their dashes where they were.
final class StrokeDashEraseTests: XCTestCase {
    private func line(from x0: Double = 20, length: Double = 200, r: Double = 1) -> [StrokePoint] {
        (0...Int(length)).map { i in StrokePoint(x: x0 + Double(i), y: 50, t: Double(i) / 240, r: r) }
    }

    private func curve() -> [StrokePoint] {
        (0...240).map { i -> StrokePoint in
            let a = Double(i) / 240 * 2.5 * .pi
            return StrokePoint(x: 40 + Double(i), y: 120 + 35 * sin(a), t: Double(i) / 240, r: 1)
        }
    }

    private func dashed(_ pts: [StrokePoint], _ kind: StrokeDash = .dashed,
                        transform: CGAffineTransform = .identity) -> EngineStroke {
        EngineStroke(tool: .ballPen, color: .inkBlack, width: 2, points: pts, transform: transform,
                     dash: StrokeDash.Pattern(kind, width: 2))
    }

    /// The drawn runs (dashes or dots): touching pieces merged.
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

    private func d(_ a: CGPoint, _ b: CGPoint) -> Double { hypot(a.x - b.x, a.y - b.y) }

    /// F2: an eraser in a gap touches no ink, so neither partial eraser changes the stroke.
    func testEraserInAGapDoesNothing() {
        for kind in StrokeDash.allCases {
            let s = dashed(line(), kind)
            let l = s.dash!.lengths
            let period = l.reduce(0, +)
            // The middle of each gap of the 8th period, an eraser that fits inside the gap's ink-free part.
            for gap in stride(from: 1, to: l.count, by: 2) {
                let x = 20 + 7 * period + l[..<gap].reduce(0, +) + l[gap] / 2
                let free = l[gap] - 2 * 1   // the gap less the round caps
                let eraser = StrokeErasing.Eraser(points: [CGPoint(x: x, y: 50)], radius: max(0.2, free / 2 - 0.3))
                XCTAssertFalse(StrokeErasing.touches(s, eraser: eraser), "\(kind) gap \(gap)")
                XCTAssertNil(StrokeErasing.cut(s, eraser: eraser), "\(kind): the cut split a stroke it did not touch")
                XCTAssertNil(StrokeErasing.removeSegments(s, eraser: eraser), "\(kind): Standard removed ink it did not touch")
            }
        }
    }

    /// F1: every dash (or dot) of the stroke well clear of the eraser is still drawn where it was, by every
    /// piece the eraser leaves, and no piece draws ink the stroke did not.
    /// `reach`: how far from the eraser ink may go (Standard takes whole node segments, up to 30 pt).
    private func assertKeepsPlaces(_ s: EngineStroke, _ pieces: [EngineStroke]?, eraser: StrokeErasing.Eraser,
                                   reach: Double = 4, _ label: String,
                                   file: StaticString = #filePath, line: UInt = #line) {
        guard let pieces else { return XCTFail("\(label): nothing erased", file: file, line: line) }
        XCTAssertFalse(pieces.isEmpty, label, file: file, line: line)
        let before = runs(s.segments)
        let after = pieces.flatMap { runs($0.segments) }
        let clear = eraser.radius + 1 + reach
        var kept = 0
        for r in before where eraser.distance(to: r.start) > clear && eraser.distance(to: r.end) > clear {
            kept += 1
            XCTAssertTrue(after.contains { d($0.start, r.start) < 0.05 && d($0.end, r.end) < 0.05 },
                          "\(label): the run at \(r.start) moved or went", file: file, line: line)
        }
        XCTAssertGreaterThan(kept, 4, label, file: file, line: line)
        // Each drawn run of a piece lies on a run of the stroke (a partial one only next to the eraser).
        for a in after {
            let host = before.contains { b in
                let len = d(b.start, b.end)
                return d(b.start, a.start) <= len + 0.1 && d(b.start, a.end) <= len + 0.1
                    && d(b.end, a.start) <= len + 0.1 && d(b.end, a.end) <= len + 0.1
            }
            XCTAssertTrue(host, "\(label): a piece draws a run at \(a.start) where the stroke had a gap",
                          file: file, line: line)
        }
        // Past its first run (which may be a dash the eraser cut short at its start), every run of a piece starts
        // where one of the stroke's does, and ends where it does too, but for the last (cut short at the piece's end).
        for p in pieces {
            let rr = runs(p.segments)
            for (i, a) in rr.enumerated() where i > 0 {
                let last = i == rr.count - 1
                XCTAssertTrue(before.contains { d($0.start, a.start) < 0.05 && (last || d($0.end, a.end) < 0.05) },
                              "\(label): a piece's run at \(a.start) is not one of the stroke's", file: file, line: line)
            }
        }
    }

    /// `StrokeErasing.cut`, which splits the centre line into pieces (kept for callers and tests; the app's
    /// Precision eraser cuts the stroke's mask instead, `StrokeErasing.mask`, and keeps the stroke whole).
    func testCutPiecesKeepTheirDashes() {
        let moves: [(String, CGAffineTransform)] = [("identity", .identity),
                                                    ("resized", CGAffineTransform(a: 1.5, b: 0, c: 0, d: 1.5, tx: -12, ty: 7))]
        for kind in StrokeDash.allCases {
            for (name, tr) in moves {
                for (shape, pts) in [("line", line()), ("curve", curve())] {
                    let s = dashed(pts, kind, transform: tr)
                    // An eraser crossing the line in the middle of a dash (its 8th run).
                    let r = runs(s.segments)[7]
                    let mid = CGPoint(x: (r.start.x + r.end.x) / 2, y: (r.start.y + r.end.y) / 2)
                    let eraser = StrokeErasing.Eraser(points: [CGPoint(x: mid.x - 1, y: mid.y - 6),
                                                               CGPoint(x: mid.x + 1, y: mid.y + 6)], radius: 1.5)
                    let label = "Cut \(kind) \(shape) \(name)"
                    assertKeepsPlaces(s, StrokeErasing.cut(s, eraser: eraser), eraser: eraser, label)
                }
            }
        }
    }

    func testStandardPiecesKeepTheirDashes() {
        for kind in StrokeDash.allCases {
            for (shape, pts) in [("line", line()), ("curve", curve())] {
                let s = dashed(pts, kind)
                let r = runs(s.segments)[9]
                let eraser = StrokeErasing.Eraser(points: [r.start], radius: 1)
                assertKeepsPlaces(s, StrokeErasing.removeSegments(s, eraser: eraser), eraser: eraser,
                                  reach: 2 * StrokeErasing.maxNodeSpacing + 2, "Standard \(kind) \(shape)")
            }
        }
    }

    /// Dash-dot: an eraser inside a dash, on a dot, and in the gap after a dash or a dot. Every
    /// dash and dot clear of it stays where it was; a piece that starts between periods hands the rest of its dash
    /// and the dot after it to solid strokes and starts on the next dash.
    func testDashDotErasesInsideADashOnADotAndInGaps() {
        for (shape, pts) in [("line", line()), ("curve", curve())] {
            let s = dashed(pts, .dashDotted)
            let r = runs(s.segments)
            let dashStarts = stride(from: 0, to: r.count, by: 2).map { r[$0].start }
            func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
            let places: [(String, CGPoint)] = [("inside a dash", mid(r[6].start, r[6].end)), ("on a dot", r[7].start),
                                               ("gap after a dash", mid(r[6].end, r[7].start)),
                                               ("gap after a dot", mid(r[7].end, r[8].start))]
            for (name, at) in places {
                // The cut (`StrokeErasing.cut`): a short eraser across the line.
                let across = StrokeErasing.Eraser(points: [CGPoint(x: at.x - 1, y: at.y - 6), CGPoint(x: at.x + 1, y: at.y + 6)],
                                                  radius: 1.5)
                let label = "dash-dot \(shape) \(name)"
                if name.hasPrefix("gap") {
                    // A gap 2.5 widths long: 1 pt of eraser in its middle touches no ink.
                    let small = StrokeErasing.Eraser(points: [at], radius: 0.5)
                    XCTAssertNil(StrokeErasing.cut(s, eraser: small), "\(label): the cut split a stroke it did not touch")
                    XCTAssertNil(StrokeErasing.removeSegments(s, eraser: small), "\(label): Standard removed untouched ink")
                    continue
                }
                let pieces = StrokeErasing.cut(s, eraser: across)
                assertKeepsPlaces(s, pieces, eraser: across, "Cut \(label)")
                for p in pieces ?? [] {
                    if p.dash == nil {
                        XCTAssertLessThanOrEqual(p.segments.reduce(0) { $0 + QuadDash.length($1) }, s.dash!.lengths[0] + 0.05,
                                                 "\(label): a solid piece longer than a dash")
                    } else {
                        let first = p.pagePoints[0].point
                        XCTAssertTrue(dashStarts.contains { d($0, first) < 0.05 }, "\(label): a dash-dot piece starts off a dash")
                    }
                }
                // Standard.
                let point = StrokeErasing.Eraser(points: [at], radius: 1)
                assertKeepsPlaces(s, StrokeErasing.removeSegments(s, eraser: point), eraser: point,
                                  reach: 2 * StrokeErasing.maxNodeSpacing + 2, "Standard \(label)")
            }
        }
    }

    /// Erasing a piece again keeps the places too (the phase carries over from the piece, not the first stroke).
    func testSecondEraseKeepsPlaces() {
        let s = dashed(line())
        let first = StrokeErasing.Eraser(points: [CGPoint(x: 60, y: 44), CGPoint(x: 60, y: 56)], radius: 1.5)
        let pieces = StrokeErasing.cut(s, eraser: first) ?? []
        // Before the eraser, after it; and the rest of a dash it cut into, when it cut into one (solid).
        XCTAssertEqual(pieces.filter { $0.dash != nil }.count, 2)
        guard let second = pieces.last(where: { $0.dash != nil }) else { return }
        let rr = runs(second.segments)
        XCTAssertGreaterThan(rr.count, 8)
        let mid = CGPoint(x: (rr[5].start.x + rr[5].end.x) / 2, y: 50)
        let eraser = StrokeErasing.Eraser(points: [CGPoint(x: mid.x, y: 44), CGPoint(x: mid.x, y: 56)], radius: 1.5)
        assertKeepsPlaces(second, StrokeErasing.cut(second, eraser: eraser), eraser: eraser, "second erase")
        // And against the original stroke's dashes.
        let left = (StrokeErasing.cut(second, eraser: eraser) ?? []).flatMap { runs($0.segments) }
        let original = runs(s.segments)
        for a in left where a.start.x > mid.x + 6 {
            XCTAssertTrue(original.contains { d($0.start, a.start) < 0.05 }, "dash at \(a.start.x) moved")
        }
    }

    /// Every dashed piece starts on one of the stroke's dashes (its pattern starts at its first point, as every
    /// dashed stroke's does); the rest of a dash the eraser cut into is a solid stroke; solid strokes' pieces are
    /// left as they were.
    func testPiecesStartOnADashOrAreSolid() {
        let s = dashed(line())
        let starts = runs(s.segments).map(\.start)
        for x in stride(from: 60.0, through: 160, by: 3.7) {
            let eraser = StrokeErasing.Eraser(points: [CGPoint(x: x, y: 44), CGPoint(x: x, y: 56)], radius: 1.5)
            guard let pieces = StrokeErasing.cut(s, eraser: eraser) else { continue }
            for p in pieces {
                if p.dash == nil {
                    XCTAssertLessThanOrEqual(QuadDash.length(p.segments.first!) + p.segments.dropFirst().reduce(0) { $0 + QuadDash.length($1) },
                                             s.dash!.lengths[0] + 0.05, "a solid piece longer than a dash at \(x)")
                } else {
                    let first = p.pagePoints[0].point
                    XCTAssertTrue(starts.contains { d($0, first) < 0.05 }, "a dashed piece starts off a dash at \(x)")
                }
            }
        }
        let eraser = StrokeErasing.Eraser(points: [CGPoint(x: 80, y: 44), CGPoint(x: 80, y: 56)], radius: 1.5)
        let solid = EngineStroke(tool: .ballPen, color: .inkBlack, width: 2, points: line())
        let pieces = StrokeErasing.cut(solid, eraser: eraser) ?? []
        XCTAssertEqual(pieces.count, 2)
        XCTAssertEqual(QuadDash.keepPlaces(of: solid, pieces), pieces)
    }
}
