import CoreGraphics
import Foundation
import Testing
@testable import NibStroke

@Suite struct StrokeErasingTests {
    func line(from a: CGPoint, to b: CGPoint, step: Double, r: Double = 1, transform: CGAffineTransform = .identity) -> EngineStroke {
        let n = max(1, Int((hypot(b.x - a.x, b.y - a.y) / step).rounded()))
        let pts = (0...n).map { i -> StrokePoint in
            let f = Double(i) / Double(n)
            return StrokePoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f, t: f, r: r)
        }
        return EngineStroke(tool: .ballPen, color: .inkBlack, width: 2 * r, points: pts, transform: transform)
    }

    func wavy(_ rng: inout StrokeRandom, r: Double) -> EngineStroke {
        var x = 20.0, y = 100.0
        let pts = (0..<120).map { i -> StrokePoint in
            x += rng.d(0.3...4); y += 6 * sin(Double(i) / 6) + rng.d(-1...1)
            return StrokePoint(x: x, y: y, t: Double(i) / 240, r: r)
        }
        return EngineStroke(tool: .ballPen, color: .inkBlack, width: 2 * r, points: pts)
    }

    @Test func strokeEraserHitsTheInkEdgeNotOnlyTheCentreLine() {
        let s = line(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 100, y: 0), step: 20, r: 1.5)
        // Eraser segment crossing nowhere near a sample point, at distance r + R +- epsilon above the line.
        for (gap, hits) in [(-1e-6, true), (1e-6, false)] {
            let y = 1.5 + 2 + gap
            let e = StrokeErasing.Eraser(points: [CGPoint(x: 47, y: y), CGPoint(x: 53, y: y)], radius: 2)
            #expect(StrokeErasing.touches(s, eraser: e) == hits)
        }
        // A thin eraser swiping across between two samples of a sparse stroke.
        let cross = StrokeErasing.Eraser(points: [CGPoint(x: 30, y: -20), CGPoint(x: 31, y: 20)], radius: 0.1)
        #expect(StrokeErasing.touches(s, eraser: cross))
        // A single-point eraser is a circle; just past the round cap misses.
        #expect(StrokeErasing.touches(s, eraser: .init(points: [CGPoint(x: 103.4, y: 0)], radius: 2)))
        #expect(!StrokeErasing.touches(s, eraser: .init(points: [CGPoint(x: 103.6, y: 0)], radius: 2)))
        #expect(!StrokeErasing.touches(s, eraser: .init(points: [], radius: 2)))
    }

    @Test func strokeEraserMatchesDenseSampling() {
        // Against a brute-force reference: distance from many eraser points to the exact swept circles.
        var rng = StrokeRandom(9)
        var hits = 0
        for _ in 0..<300 {
            let s = wavy(&rng, r: rng.d(0.3...2))
            let a = CGPoint(x: rng.d(0...300), y: rng.d(60...140)), b = CGPoint(x: a.x + rng.d(-30...30), y: a.y + rng.d(-30...30))
            let e = StrokeErasing.Eraser(points: [a, b], radius: rng.d(0.5...4))
            let dense = (0...1000).map { i -> CGPoint in
                let f = Double(i) / 1000
                return CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)
            }
            let near = s.segments.filter { $0.bounds.insetBy(dx: -e.radius - 1, dy: -e.radius - 1).intersects(e.bounds) }
            let ref = (near.map { seg in dense.map { seg.signedDistance(to: $0) }.min()! }.min() ?? .infinity) - e.radius
            let got = StrokeErasing.touches(s, eraser: e)
            if got { hits += 1 }
            // Brute-force sampling can only over-estimate the distance, by at most the step.
            if ref <= 0 { #expect(got) }
            if ref > 0.05 { #expect(!got) }
        }
        #expect(hits > 20 && hits < 280)
    }

    /// No ink of the pieces lies inside the eraser area (no slivers), and all ink clearly outside the
    /// area is kept (no over-erasing beyond the cap of the cut).
    func checkCut(_ s: EngineStroke, _ e: StrokeErasing.Eraser, file: String = #fileID, line: Int = #line) -> [EngineStroke]? {
        let pieces = StrokeErasing.cut(s, eraser: e)
        let inner = StrokeErasing.Eraser(points: e.points, radius: e.radius - StrokeErasing.sliverTolerance)
        guard let pieces else {
            #expect(!StrokeErasing.touches(s, eraser: inner))
            return nil
        }
        for p in pieces {
            #expect(!StrokeErasing.touches(p, eraser: inner), "a piece's ink reaches into the eraser")
            #expect(p.points.count >= 2)
            #expect(p.transform == s.transform && p.color == s.color && p.width == s.width && p.tool == s.tool)
        }
        // Every original centre-line point whose ink circle is clear of the eraser by a margin lies on a piece.
        let k = s.transform.meanScale
        let polylines = pieces.map { $0.points.map { $0.point.applying(s.transform) } }
        var dense: [StrokePoint] = [s.points[0]]
        for i in 1..<s.points.count {
            let a = s.points[i - 1], b = s.points[i]
            let n = max(1, Int(hypot(b.x - a.x, b.y - a.y) / 0.25))
            for j in 1...n { dense.append(StrokeErasing.lerp(a, b, Double(j) / Double(n))) }
        }
        for q in dense {
            let c = q.point.applying(s.transform)
            guard e.distance(to: c) > e.radius + q.r * k + 0.05 else { continue }
            let onPiece = polylines.contains { line in
                (1..<line.count).contains { StrokeErasing.segmentDistance(c, line[$0 - 1], line[$0]) < 1e-6 }
            }
            // Ends shorter than the radius are dropped on purpose; they sit right at a cut.
            // A retry with a margin (sharp corners) erases up to the eraser radius plus ink width more.
            let nearCut = e.distance(to: c) < 2 * e.radius + q.r * k * 5 + 0.1
            #expect(onPiece || nearCut, "ink outside the eraser was removed at \(c)")
        }
        return pieces
    }

    @Test func cutThroughTheMiddleLeavesTwoPiecesEndingAtTheEraserEdge() throws {
        let s = line(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 100, y: 0), step: 7, r: 1)
        let e = StrokeErasing.Eraser(points: [CGPoint(x: 50, y: -30), CGPoint(x: 50, y: 30)], radius: 3)
        let pieces = try #require(checkCut(s, e))
        #expect(pieces.count == 2)
        // Each cut ends where the ink circle meets the eraser: |x - 50| = R + r, to bisection precision.
        #expect(abs(pieces[0].points.last!.x - 46) < 1e-6)
        #expect(abs(pieces[1].points.first!.x - 54) < 1e-6)
        #expect(pieces[0].points.first!.x == 0 && pieces[1].points.last!.x == 100)
        // Interpolated end time between its neighbours.
        #expect(pieces[0].points.last!.t > 0.4 && pieces[0].points.last!.t < 0.5)
    }

    @Test func thinEraserBetweenSparseSamplesStillCuts() throws {
        let s = line(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 100, y: 0), step: 25, r: 0.5)
        let e = StrokeErasing.Eraser(points: [CGPoint(x: 40, y: -5), CGPoint(x: 40, y: 5)], radius: 0.3)
        let pieces = try #require(checkCut(s, e))
        #expect(pieces.count == 2)
        // The eraser elsewhere and here at once (one point hit far away, one crossing between samples).
        let both = StrokeErasing.Eraser(points: [CGPoint(x: 100, y: 0), CGPoint(x: 70, y: 0), CGPoint(x: 40, y: 8),
                                                 CGPoint(x: 40, y: -8)], radius: 0.3)
        _ = try #require(checkCut(s, both))
    }

    @Test func missAndEraseAll() {
        let s = line(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 10, y: 0), step: 1, r: 1)
        #expect(StrokeErasing.cut(s, eraser: .init(points: [CGPoint(x: 5, y: 10)], radius: 2)) == nil)
        #expect(StrokeErasing.cut(s, eraser: .init(points: [CGPoint(x: -5, y: 0), CGPoint(x: 15, y: 0)], radius: 1)) == [])
        // Erasing all but a stub shorter than the radius drops the stub (no blob of caps left).
        let stub = StrokeErasing.cut(s, eraser: .init(points: [CGPoint(x: 0, y: -5), CGPoint(x: 0, y: 5)], radius: 9.5))
        #expect(stub == [])
        let dot = EngineStroke(tool: .ballPen, color: .inkBlack, width: 2, points: [StrokePoint(x: 5, y: 5, t: 0, r: 1)])
        #expect(StrokeErasing.cut(dot, eraser: .init(points: [CGPoint(x: 5, y: 7.5)], radius: 2)) == [])
        #expect(StrokeErasing.cut(dot, eraser: .init(points: [CGPoint(x: 5, y: 8.5)], radius: 2)) == nil)
    }

    @Test func transformsAreRespected() throws {
        // Stroke space line at y 0; the transform moves it to y 200 and scales it 2x.
        let t = CGAffineTransform(translationX: 0, y: 200).scaledBy(x: 2, y: 2)
        let s = line(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 50, y: 0), step: 2, r: 1, transform: t)
        // In page space the line runs x 0...100 at y 200 with radius 2.
        let atStrokeSpace = StrokeErasing.Eraser(points: [CGPoint(x: 25, y: -5), CGPoint(x: 25, y: 5)], radius: 1)
        #expect(StrokeErasing.cut(s, eraser: atStrokeSpace) == nil)
        #expect(!StrokeErasing.touches(s, eraser: atStrokeSpace))
        let e = StrokeErasing.Eraser(points: [CGPoint(x: 50, y: 190), CGPoint(x: 50, y: 210)], radius: 1)
        #expect(StrokeErasing.touches(s, eraser: e))
        let pieces = try #require(checkCut(s, e))
        #expect(pieces.count == 2)
        // Cut at page x 50 -+ (1 + 2), i.e. stroke x 23.5 and 26.5.
        #expect(abs(pieces[0].points.last!.x - 23.5) < 1e-6)
        #expect(abs(pieces[1].points.first!.x - 26.5) < 1e-6)
        // A rotated stroke.
        let rot = line(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 60, y: 0), step: 3, r: 1,
                       transform: CGAffineTransform(rotationAngle: .pi / 2))
        let er = StrokeErasing.Eraser(points: [CGPoint(x: -10, y: 30), CGPoint(x: 10, y: 30)], radius: 1)
        #expect(try #require(checkCut(rot, er)).count == 2)
    }

    @Test func randomCutsLeaveNoSlivers() {
        var rng = StrokeRandom(77)
        var cutCount = 0
        for _ in 0..<150 {
            let r = rng.d(0.3...2)
            let base = wavy(&rng, r: r)
            let s: EngineStroke
            if rng.d(0...1) < 0.3 {
                var m = base
                m.transform = CGAffineTransform(rotationAngle: rng.d(-1...1)).scaledBy(x: 1.5, y: 1.5)
                s = m
            } else {
                s = base
            }
            let bounds = s.bounds
            var pts: [CGPoint] = []
            var p = CGPoint(x: rng.d(bounds.minX...bounds.maxX), y: rng.d(bounds.minY...bounds.maxY))
            for _ in 0..<Int.random(in: 1...6, using: &rng) {
                pts.append(p)
                p = CGPoint(x: p.x + rng.d(-25...25), y: p.y + rng.d(-25...25))
            }
            if let pieces = checkCut(s, StrokeErasing.Eraser(points: pts, radius: rng.d(0.3...6))) {
                cutCount += 1
                _ = pieces
            }
        }
        #expect(cutCount > 30)
    }

    /// The cached bounds, page points and segments follow every change of points and transform, and
    /// copies keep their own.
    @Test func derivedDataFollowsChanges() {
        var s = line(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 10, y: 0), step: 1, r: 1)
        #expect(s.bounds == CGRect(x: -1, y: -1, width: 12, height: 2))
        let fitted = s.segments
        #expect(s.holdsSegments && s.pagePoints == s.points)
        let copy = s
        s.transform = CGAffineTransform(translationX: 5, y: 7).scaledBy(x: 2, y: 2)
        #expect(!s.holdsSegments && copy.holdsSegments && copy.segments == fitted)
        #expect(abs(s.bounds.minX - 3) < 1e-12 && abs(s.bounds.maxX - 27) < 1e-12 && abs(s.bounds.minY - 5) < 1e-12)
        #expect(s.pagePoints[3].x == 11 && s.pagePoints[3].r == 2)
        #expect(s.segments == QuadFitter.segments(s.pagePoints))
        s.points = Array(s.points.prefix(3))
        #expect(abs(s.bounds.maxX - 11) < 1e-12 && s.segments.count == QuadFitter.segments(s.pagePoints).count)
        #expect(s != copy && copy == copy)
        s.discardSegments()
        #expect(!s.holdsSegments)
        let empty = EngineStroke(tool: .ballPen, color: .inkBlack, width: 1, points: [])
        #expect(empty.bounds.isNull && empty.segments.isEmpty)
    }

    /// Every engine tool erases, and the filter leaves the tools it turns off alone, in both modes.
    @Test func sessionErasesEveryToolAndHonoursTheFilter() {
        func stroke(_ tool: EngineTool, y: Double, r: (Double) -> Double) -> EngineStroke {
            let pts = (0...50).map { i -> StrokePoint in
                let f = Double(i) / 50
                return StrokePoint(x: 10 + 180 * f, y: y, t: f, r: r(f))
            }
            return EngineStroke(tool: tool, color: .inkBlack, width: 2, points: pts)
        }
        let page = [stroke(.ballPen, y: 20, r: { _ in 1 }),
                    stroke(.fountainPen, y: 40, r: { 0.4 + 2.6 * $0 }),
                    stroke(.brushPen, y: 60, r: { 3 - 2.5 * $0 }),
                    stroke(.highlighter, y: 80, r: { _ in 12 }),
                    stroke(.pencil, y: 110, r: { _ in 2.2 })]
        let eraser = StrokeErasing.Eraser(points: [CGPoint(x: 100, y: 0), CGPoint(x: 101, y: 140)], radius: 5)
        for whole in [true, false] {
            var all = StrokeErasing.Session(page)
            let c = all.erase(eraser, wholeStrokes: whole)
            #expect(c?.splices.map(\.index) == [0, 1, 2, 3, 4])
            if !whole {
                // Precision masks each stroke (before masks, two pieces each): every stroke stays whole
                // with a mask, and none of the ink that shows is inside the eraser (variable radius included).
                #expect(all.strokes.count == 5 && all.strokes.allSatisfy { $0.mask != nil })
                let inner = StrokeErasing.Eraser(points: eraser.points, radius: eraser.radius - StrokeErasing.sliverTolerance)
                #expect(!all.strokes.contains { StrokeErasing.touches($0, eraser: inner) })
            } else {
                #expect(all.strokes.isEmpty)
            }
            var filtered = StrokeErasing.Session(page)
            let f = filtered.erase(eraser, wholeStrokes: whole, erases: { $0.tool != .highlighter && $0.tool != .pencil })
            #expect(f?.splices.map(\.index) == [0, 1, 2])
            #expect(filtered.strokes.filter { $0.tool == .highlighter } == [page[3]])
            #expect(filtered.strokes.filter { $0.tool == .pencil } == [page[4]])
            var none = StrokeErasing.Session(page)
            #expect(none.erase(eraser, wholeStrokes: whole, erases: { _ in false }) == nil)
        }
    }

    /// The Standard Eraser: touched node-to-node segments go whole,
    /// pieces end on nodes, a straight stroke goes whole.
    @Test func standardRemovesTouchedSegments() throws {
        // A straight line, dense samples: nodes every `maxNodeSpacing`, so a small
        // eraser in the middle takes one or two 30 pt runs, and at an end only the last run.
        let straight = line(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 500, y: 0), step: 2, r: 1.2)
        let mid = StrokeErasing.Eraser(points: [CGPoint(x: 100, y: -20), CGPoint(x: 100, y: 20)], radius: 3)
        let around = try #require(StrokeErasing.removeSegments(straight, eraser: mid))
        #expect(around.count == 2)
        let gap = around[1].points.first!.x - around[0].points.last!.x
        #expect(gap >= 6 && gap <= 2 * StrokeErasing.maxNodeSpacing + 2, "gap \(gap)")
        let end = StrokeErasing.Eraser(points: [CGPoint(x: 498, y: -20), CGPoint(x: 498, y: 20)], radius: 3)
        let shorter = try #require(StrokeErasing.removeSegments(straight, eraser: end))
        #expect(shorter.count == 1)
        #expect(500 - shorter[0].points.last!.x <= StrokeErasing.maxNodeSpacing + 2)
        #expect(StrokeErasing.removeSegments(straight, eraser: .init(points: [CGPoint(x: 100, y: 30)], radius: 3)) == nil)
        // A wave: the removed part is a run of whole segments around the eraser; both pieces end on points
        // of the original stroke (nodes), and the kept ink stays clear of the eraser.
        let pts = (0...250).map { i -> StrokePoint in
            let x = Double(i) * 2
            return StrokePoint(x: x, y: 25 * sin(x / 30), t: Double(i) / 120, r: 1.2)
        }
        let wave = EngineStroke(tool: .ballPen, color: .inkBlack, width: 2.4, points: pts)
        let e = StrokeErasing.Eraser(points: [CGPoint(x: 250, y: -40), CGPoint(x: 250, y: 40)], radius: 3)
        let pieces = try #require(StrokeErasing.removeSegments(wave, eraser: e))
        #expect(pieces.count == 2)
        let original = Set(pts.map { "\($0.x),\($0.y)" })
        for p in pieces {
            #expect(original.contains("\(p.points.first!.x),\(p.points.first!.y)"))
            #expect(original.contains("\(p.points.last!.x),\(p.points.last!.y)"))
            #expect(!StrokeErasing.touches(p, eraser: e))
        }
        // More than the exact cut goes, but not far: the gap is at most a few segments wide.
        let gapStart = pieces[0].points.last!.x, gapEnd = pieces[1].points.first!.x
        #expect(gapStart < 250 - 3 && gapEnd > 250 + 3 && gapEnd - gapStart < 80)
        let exact = try #require(StrokeErasing.cut(wave, eraser: e))
        #expect(exact[0].points.last!.x >= gapStart && exact[1].points.first!.x <= gapEnd)
        // The session's segments mode gives the same pieces.
        var session = StrokeErasing.Session([wave])
        #expect(session.erase(e, mode: .segments)?.splices.first?.pieces == pieces)
    }

    /// Standard used to hit-test the chords between points, so on a sparse curve an
    /// eraser grazing the ink where the curve bows away from its chord missed. Now it goes exactly when
    /// the ink is touched (`touches`, the fitted curves), over random sparse curves and erasers.
    @Test func standardHitsExactlyWhenTheInkIsTouched() {
        var rng = SplitMix(seed: 0x5EED)
        var touchedCases = 0
        for _ in 0..<1500 {
            // A sparse arc: 4 to 9 points 12 to 30 points apart.
            let n = 4 + Int(rng.next() % 6)
            let cx = 200.0, cy = 200.0, radius = 60 + Double(rng.next() % 80)
            let a0 = Double(rng.next() % 628) / 100, step = (0.2 + Double(rng.next() % 30) / 100)
            let pts = (0..<n).map { i -> StrokePoint in
                let a = a0 + Double(i) * step
                return StrokePoint(x: cx + radius * cos(a), y: cy + radius * sin(a), t: Double(i) / 60, r: 1.2)
            }
            let s = EngineStroke(tool: .ballPen, color: .inkBlack, width: 2.4, points: pts)
            // A short eraser line somewhere near the ink.
            let ex = cx + Double(Int(rng.next() % 400) - 200), ey = cy + Double(Int(rng.next() % 400) - 200)
            let e = StrokeErasing.Eraser(points: [CGPoint(x: ex, y: ey), CGPoint(x: ex + Double(Int(rng.next() % 20) - 10), y: ey + 6)],
                                         radius: 1 + Double(rng.next() % 40) / 10)
            let touched = StrokeErasing.touches(s, eraser: e)
            if touched { touchedCases += 1 }
            #expect((StrokeErasing.removeSegments(s, eraser: e) != nil) == touched, "\(pts) \(e.points) \(e.radius)")
        }
        #expect(touchedCases > 20)
    }

    /// A scaled stroke (pasted and resized): nodes are found in page space with the page tolerance, so a
    /// curve keeps its inner nodes and the eraser takes only part of it.
    @Test func standardOnAScaledStrokeKeepsPieces() throws {
        let pts = (0...120).map { i -> StrokePoint in
            let x = Double(i) * 0.5
            return StrokePoint(x: x, y: 6 * sin(x / 8), t: Double(i) / 120, r: 0.3)
        }
        let s = EngineStroke(tool: .ballPen, color: .inkBlack, width: 0.6, points: pts,
                             transform: CGAffineTransform(scaleX: 4, y: 4))
        let e = StrokeErasing.Eraser(points: [CGPoint(x: 120, y: -60), CGPoint(x: 120, y: 60)], radius: 3)
        let pieces = try #require(StrokeErasing.removeSegments(s, eraser: e))
        #expect(pieces.count == 2)
    }

    @Test func nodesKeepCornersAndDropCollinearPoints() {
        let p = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 2, y: 0), CGPoint(x: 3, y: 1), CGPoint(x: 4, y: 2)]
        #expect(StrokeErasing.nodes(p, tolerance: 0.05) == [0, 2, 4])
        // The spacing cap adds nodes on long straight runs.
        let long = (0...100).map { CGPoint(x: Double($0), y: 0) }
        #expect(StrokeErasing.nodes(long, tolerance: 0.05, maxSpacing: 30) == [0, 30, 60, 90, 100])
        #expect(StrokeErasing.nodes(Array(p.prefix(3)), tolerance: 0.05) == [0, 2])
        #expect(StrokeErasing.nodes([p[0]], tolerance: 0.05) == [0])
    }
}

/// A small seeded generator, so the random cases are the same on every run.
struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
