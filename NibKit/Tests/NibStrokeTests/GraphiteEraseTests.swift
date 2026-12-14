import CoreGraphics
import Foundation
import Testing
@testable import NibStroke

/// The Standard eraser on a graphite stroke leaves the part it keeps with its stamps where they were, so the
/// pencil's texture does not move (`GraphiteStamper.keepPlaces`). Synthetic strokes only
/// (`GraphiteSynth`), never anyone's handwriting: fast zigzags like real handwriting, with tilt and force changing along the stroke,
/// cut by the Standard eraser (`StrokeErasing.removeSegments`).
@Suite struct GraphiteEraseTests {
    typealias S = GraphiteSynth

    /// A zigzag (legs 30 pt, 8 pt apart, `speed` pt/s), force 0.4 to 0.8 and altitude `alt` to `alt` - 20 degrees
    /// along it.
    static func zigzag(slot: Double, alt: Double, speed: Double = 400) -> EngineStroke {
        let pts = S.path(S.zigzag(20, 20, 64, 30, pitch: 8, perLeg: 40), speed: { _ in speed }, force: { 0.4 + 0.4 * $0 },
                         alt: { alt - 20 * $0 }, az: { _ in 50 })
        // On the ink file's grid, as every stroke the app holds is (InkGrid).
        return InkGrid.snapped(EngineStroke(tool: .pencil, color: .inkBlack, width: PencilGrain.lineWidth(slot: slot), points: pts))
    }

    /// The eraser at the stroke's point `f` of the way along its points.
    static func eraser(_ s: EngineStroke, at f: Double, radius: Double) -> StrokeErasing.Eraser {
        let m = s.points[Int(Double(s.points.count - 1) * f)]
        return StrokeErasing.Eraser(points: [CGPoint(x: m.x, y: m.y)], radius: radius)
    }

    /// A piece's stamps (all but its last two, which the walk lays to reach the piece's end) that are not stamps of
    /// `original`: no original stamp within 0.01 pt (plus the 0.0071 pt the piece's first point may move onto the ink
    /// file's grid, InkGrid) with axes within 0.01 pt and the same angle (depth, which the speed term changes, is not
    /// compared).
    static func moved(_ piece: EngineStroke, of original: [GraphiteStamp]) -> (moved: Int, count: Int, worst: Double) {
        let own = GraphiteStamper.stamps(for: piece.points, width: piece.width)
        var moved = 0, worst = 0.0
        for s in own.dropLast(2) {
            var best = (d: Double.infinity, o: original[0])
            for o in original {
                let d = hypot(o.x - s.x, o.y - s.y)
                if d < best.d { best = (d, o) }
            }
            worst = max(worst, best.d)
            let angle = abs(remainder(best.o.angle - s.angle, 2 * .pi))
            if best.d > 0.01 + 0.005 * 2.squareRoot() || abs(best.o.a - s.a) > 0.01 || abs(best.o.b - s.b) > 0.01 || angle > 1e-3 { moved += 1 }
        }
        return (moved, max(own.count - 2, 0), worst)
    }

    /// Fast strokes like real handwriting, and a slow one on the widest pencil laid flat, whose steps reach 4.6 pt
    /// over points 0.17 pt apart.
    static let cases: [(slot: Double, alt: Double, radius: Double, speed: Double)] =
        [(4, 60, 5, 400), (4, 60, 12, 400), (7, 40, 5, 400), (7, 40, 12, 400), (8.6, 30, 12, 40)]

    /// Each piece the cut starts lays the original's stamps (previously every stamp of such a piece was
    /// up to one step off: 0.08 to 1.7 pt in the fast cases; a step reaches 4.6 pt on the widest pencil laid flat).
    @Test(arguments: 0..<5) func standardEraseLeavesTheStampsWhereTheyWere(_ i: Int) throws {
        let c = Self.cases[i]
        let o = Self.zigzag(slot: c.slot, alt: c.alt, speed: c.speed)
        let stamps = GraphiteStamper.stamps(for: o.points, width: o.width)
        let pieces = try #require(StrokeErasing.removeSegments(o, eraser: Self.eraser(o, at: 0.5, radius: c.radius)))
        let cut = pieces.filter { $0.points[0] != o.points[0] }
        var checked = 0
        for p in cut {
            let m = Self.moved(p, of: stamps)
            checked += m.count
            #expect(m.moved == 0,
                    "slot \(c.slot), eraser \(c.radius) pt: a piece of \(p.points.count) points lays \(m.moved) of \(m.count) stamps off the original's (worst \(m.worst) pt)")
        }
        #expect(!cut.isEmpty && checked > 20, "\(cut.count) pieces start at a cut, \(checked) stamps checked")
    }

    /// A gesture cuts a stroke again and again (`StrokeErasing.Session` takes each move's eraser to the pieces the
    /// last move left): a piece cut a second time still lays the original's stamps.
    @Test func aPieceCutAgainKeepsThem() throws {
        let o = Self.zigzag(slot: 4, alt: 60)
        let stamps = GraphiteStamper.stamps(for: o.points, width: o.width)
        let first = try #require(StrokeErasing.removeSegments(o, eraser: Self.eraser(o, at: 0.3, radius: 5)))
        let second = Self.eraser(o, at: 0.7, radius: 5)
        var pieces: [EngineStroke] = []
        var cutTwice = 0
        for p in first {
            if let again = StrokeErasing.removeSegments(p, eraser: second) {
                cutTwice += 1
                pieces += again
            } else {
                pieces.append(p)
            }
        }
        #expect(cutTwice == 1 && pieces.count >= 3)
        var checked = 0
        for p in pieces where p.points[0] != o.points[0] {
            let m = Self.moved(p, of: stamps)
            checked += m.count
            #expect(m.moved == 0, "a piece of \(p.points.count) points lays \(m.moved) of \(m.count) stamps off the original's (worst \(m.worst) pt)")
        }
        #expect(checked > 20, "\(checked) stamps checked")
    }

    /// Each anchored piece against main's piece for the same cut (the same stroke cut as a ball pen: `removeSegments`
    /// is tool-blind apart from the anchoring): the same last point; its points after the first are the end of main's
    /// piece; its first point lies on main's piece, at most one step (4.7 pt) along it, and between its neighbours in
    /// time (so on the same pass of a stroke that retraces itself); no ink of its centre line reaches into the eraser
    /// (`touchesInk`, what `removeSegments` cuts by; `touches` also counts a pencil's graphite, which now
    /// reaches the eraser from kept pieces beside it, and the Standard eraser does not cut by graphite).
    static func checkAgainstMain(_ o: EngineStroke, _ e: StrokeErasing.Eraser, _ label: String) throws {
        let pieces = try #require(StrokeErasing.removeSegments(o, eraser: e))
        var pen = o
        pen.tool = .ballPen
        let main = try #require(StrokeErasing.removeSegments(pen, eraser: e))
        #expect(pieces.count == main.count, "\(label): \(pieces.count) pieces, main \(main.count)")
        for (p, q) in zip(pieces, main) {
            #expect(!StrokeErasing.touchesInk(p, eraser: e), "\(label): a piece's ink touches the eraser")
            #expect(p.points.last == q.points.last)
            guard p.points[0] != q.points[0] else {
                #expect(p.points == q.points)
                continue
            }
            let rest = Array(p.points.dropFirst())
            #expect(!rest.isEmpty && rest.count < q.points.count && Array(q.points.suffix(rest.count)) == rest,
                    "\(label): the piece is not a run of main's piece")
            let k = q.points.count - rest.count
            let h = p.points[0], hp = CGPoint(x: h.x, y: h.y)
            var along = 0.0, best = (d: Double.infinity, at: 0.0)
            for j in 0..<k {
                let a = CGPoint(x: q.points[j].x, y: q.points[j].y), b = CGPoint(x: q.points[j + 1].x, y: q.points[j + 1].y)
                let d = StrokeErasing.segmentDistance(hp, a, b)
                if d < best.d { best = (d, along + hypot(hp.x - a.x, hp.y - a.y)) }
                along += hypot(b.x - a.x, b.y - a.y)
            }
            // Its first point is on the ink file's grid (InkGrid): within 0.0071 pt of main's piece.
            #expect(best.d < 1e-3 + 0.005 * 2.squareRoot() && best.at <= 4.7, "\(label): the first point is \(best.d) pt off main's piece, \(best.at) pt along it")
            #expect(h.t >= q.points[0].t - 1e-6 && h.t <= rest[0].t + 1e-6,
                    "\(label): the first point's time \(h.t) is outside \(q.points[0].t)...\(rest[0].t)")
        }
    }

    @Test(arguments: 0..<5) func anchoredPiecesOnlyShortenMainsPieces(_ i: Int) throws {
        let c = Self.cases[i]
        let o = Self.zigzag(slot: c.slot, alt: c.alt, speed: c.speed)
        try Self.checkAgainstMain(o, Self.eraser(o, at: 0.5, radius: c.radius), "slot \(c.slot), \(c.speed) pt/s")
    }

    /// One stroke over the same line three times (back-and-forth shading), tilt changing along it, cut at one end:
    /// the piece that starts on the second pass starts on that pass (found by distance, it took the first pass's
    /// place, time and tilt), and lays the original's stamps.
    @Test func aStrokeRetracingItselfKeepsEachPieceOnItsPass() throws {
        var xy: [S.XY] = []
        for pass in 0..<3 {
            for k in 0...120 {
                let u = Double(k) / 120
                xy.append((20 + 60 * (pass % 2 == 0 ? u : 1 - u), 20))
            }
        }
        let pts = S.path(xy, speed: { _ in 200 }, force: { 0.4 + 0.4 * $0 }, alt: { 50 - 20 * $0 }, az: { _ in 50 })
        let o = InkGrid.snapped(EngineStroke(tool: .pencil, color: .inkBlack, width: PencilGrain.lineWidth(slot: 4), points: pts))
        let e = StrokeErasing.Eraser(points: [CGPoint(x: 78, y: 20)], radius: 2)
        try Self.checkAgainstMain(o, e, "retraced")
        let pieces = try #require(StrokeErasing.removeSegments(o, eraser: e))
        #expect(pieces.count >= 2 && pieces.contains { $0.points[0] != o.points[0] })
        let stamps = GraphiteStamper.stamps(for: o.points, width: o.width)
        for p in pieces where p.points[0] != o.points[0] {
            let m = Self.moved(p, of: stamps)
            #expect(m.moved == 0, "a piece of \(p.points.count) points lays \(m.moved) of \(m.count) stamps off the original's")
        }
    }

    /// A pen stroke's Standard pieces are as before: runs of its own points from node to node.
    @Test func penPiecesAreUnchanged() throws {
        var o = Self.zigzag(slot: 4, alt: 60)
        o.tool = .ballPen
        let pieces = try #require(StrokeErasing.removeSegments(o, eraser: Self.eraser(o, at: 0.5, radius: 5)))
        for p in pieces {
            let start = try #require(o.points.firstIndex(of: p.points[0]))
            #expect(Array(o.points[start..<(start + p.points.count)]) == p.points)
        }
    }
}
