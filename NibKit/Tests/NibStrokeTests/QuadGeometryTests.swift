import CoreGraphics
import Foundation
import Testing
@testable import NibStroke

/// Deterministic random numbers (SplitMix64).
struct StrokeRandom: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func d(_ r: ClosedRange<Double>) -> Double { Double.random(in: r, using: &self) }
}

/// Brute force reference: the distance at 2001 evenly spaced t, then a golden-section search around
/// every local minimum of those samples (and the ends), so the minimum is found to rounding.
func bruteNearest(_ s: QuadSegment, _ p: CGPoint) -> Double {
    func d(_ t: Double) -> Double { let q = s.point(at: t); return hypot(q.x - p.x, q.y - p.y) }
    let n = 2000
    let v = (0...n).map { d(Double($0) / Double(n)) }
    var best = min(v[0], v[n])
    for i in 0...n {
        let l = i > 0 ? v[i - 1] : .infinity, r = i < n ? v[i + 1] : .infinity
        guard v[i] <= l, v[i] <= r else { continue }
        var lo = Double(max(i - 1, 0)) / Double(n), hi = Double(min(i + 1, n)) / Double(n)
        let g = (5.0.squareRoot() - 1) / 2
        var a = hi - g * (hi - lo), b = lo + g * (hi - lo)
        var fa = d(a), fb = d(b)
        for _ in 0..<120 {
            if fa < fb { hi = b; b = a; fb = fa; a = hi - g * (hi - lo); fa = d(a) }
            else { lo = a; a = b; fa = fb; b = lo + g * (hi - lo); fb = d(b) }
        }
        best = min(best, fa, fb, v[i])
    }
    return best
}

@Suite struct QuadDistanceTests {
    enum Kind: CaseIterable { case general, nearStraight, collinearCusp, dot, controlOnEnd, tiny, huge, farPoint }

    func segment(_ kind: Kind, _ rng: inout StrokeRandom) -> (QuadSegment, CGPoint) {
        func pt(_ s: Double, _ o: Double = 0) -> CGPoint { CGPoint(x: o + rng.d(-s...s), y: o + rng.d(-s...s)) }
        let r = rng.d(0.1...3)
        switch kind {
        case .general:
            let s = QuadSegment(p0: pt(50), p1: pt(50), p2: pt(50), r0: r, r1: r, r2: r)
            return (s, pt(70))
        case .nearStraight:
            let a = pt(200), b = pt(200)
            let m = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            let e = pow(10, rng.d(-9 ... -2))
            let c = CGPoint(x: m.x + rng.d(-1...1) * e, y: m.y + rng.d(-1...1) * e)
            return (QuadSegment(p0: a, p1: c, p2: b, r0: r, r1: r, r2: r), pt(220))
        case .collinearCusp:
            // Control point on the chord's line beyond an end: the curve doubles back on itself.
            let a = pt(40), b = pt(40)
            let f = rng.d(1.2...4) * (rng.d(0...1) < 0.5 ? -1 : 1)
            let c = CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)
            let along = rng.d(-2...3)
            let q = CGPoint(x: a.x + (b.x - a.x) * along + rng.d(-0.5...0.5), y: a.y + (b.y - a.y) * along + rng.d(-0.5...0.5))
            return (QuadSegment(p0: a, p1: c, p2: b, r0: r, r1: r, r2: r), q)
        case .dot:
            let a = pt(100)
            return (QuadSegment(p0: a, p1: a, p2: a, r0: r, r1: r, r2: r), pt(110))
        case .controlOnEnd:
            let a = pt(60), b = pt(60)
            return (QuadSegment(p0: a, p1: rng.d(0...1) < 0.5 ? a : b, p2: b, r0: r, r1: r, r2: r), pt(70))
        case .tiny:
            let o = rng.d(-500...500)
            return (QuadSegment(p0: pt(1e-3, o), p1: pt(1e-3, o), p2: pt(1e-3, o), r0: r, r1: r, r2: r), pt(2e-3, o))
        case .huge:
            let o = rng.d(-1e5...1e5)
            return (QuadSegment(p0: pt(2e4, o), p1: pt(2e4, o), p2: pt(2e4, o), r0: r, r1: r, r2: r), pt(3e4, o))
        case .farPoint:
            return (QuadSegment(p0: pt(10), p1: pt(10), p2: pt(10), r0: r, r1: r, r2: r), pt(5000))
        }
    }

    @Test(arguments: Kind.allCases) func matchesBruteForce(kind: Kind) {
        var rng = StrokeRandom(UInt64(Kind.allCases.firstIndex(of: kind)!) + 101)
        var worst = 0.0
        let count = 600
        for _ in 0..<count {
            let (s, p) = segment(kind, &rng)
            let n = s.nearest(to: p)
            let ref = bruteNearest(s, p)
            // The answer is a real point on the curve...
            let q = s.point(at: n.t)
            #expect(abs(hypot(q.x - p.x, q.y - p.y) - n.distance) <= 1e-9 * max(1, n.distance))
            #expect(n.t >= 0 && n.t <= 1)
            // ...and no point of the curve is nearer.
            let scaleTol = 1e-6 * max(1, ref / 1e4)
            let err = n.distance - ref
            worst = max(worst, abs(err))
            #expect(err <= scaleTol, "\(kind): \(n.distance) vs brute \(ref) for \(s) and \(p)")
            #expect(err >= -scaleTol, "\(kind): brute force missed a nearer point")
        }
        print(String(format: "QuadDistance %@: %d segments, worst |error| %.3g pt", "\(kind)", count, worst))
    }

    @Test func signedDistanceOfStraightLine() {
        let s = QuadSegment(p0: .zero, p1: CGPoint(x: 5, y: 0), p2: CGPoint(x: 10, y: 0), r0: 1, r1: 1, r2: 1)
        #expect(abs(s.signedDistance(to: CGPoint(x: 5, y: 3)) - 2) < 1e-12)
        #expect(abs(s.signedDistance(to: CGPoint(x: 5, y: 0.25)) + 0.75) < 1e-12)
        // Round cap: beyond the end the distance is to the end point.
        #expect(abs(s.signedDistance(to: CGPoint(x: 13, y: 4)) - 4) < 1e-12)
    }

    @Test func speed() {
        var rng = StrokeRandom(7)
        let segs = (0..<1000).map { _ in segment(.general, &rng) }
        let clock = ContinuousClock()
        var sink = 0.0
        let d = clock.measure {
            for _ in 0..<200 { for (s, p) in segs { sink += s.nearest(to: p).distance } }
        }
        let ns = Double(d.components.attoseconds) / 1e9 / 200_000 + Double(d.components.seconds) * 1e9 / 200_000
        print(String(format: "QuadDistance: %.0f ns per call (debug build), checksum %.3f", ns, sink))
        #expect(sink > 0)
    }
}

@Suite struct QuadFitterTests {
    func points(_ xy: [(Double, Double)], r: Double = 1) -> [StrokePoint] {
        xy.enumerated().map { i, p in StrokePoint(x: p.0, y: p.1, t: Double(i) / 240, r: r) }
    }

    func distance(_ p: CGPoint, to segs: [QuadSegment]) -> Double {
        segs.map { $0.nearest(to: p).distance }.min() ?? .infinity
    }

    /// A random wobbly stroke with sample spacing like 240 Hz handwriting (0.1 to 0.8 pt).
    func randomStroke(_ rng: inout StrokeRandom, count n: Int, radius: ClosedRange<Double> = 0.3...0.3) -> [StrokePoint] {
        var x = 100.0, y = 100.0, heading = rng.d(0...(2 * .pi)), turn = 0.0
        return (0..<n).map { i in
            turn = 0.9 * turn + rng.d(-0.08...0.08)
            heading += turn
            let step = rng.d(0.1...0.8)
            x += step * cos(heading); y += step * sin(heading)
            return StrokePoint(x: x, y: y, t: Double(i) / 240, r: rng.d(radius))
        }
    }

    @Test func onePointIsADot() {
        let segs = QuadFitter.segments(points([(3, 4)], r: 2))
        #expect(segs.count == 1)
        #expect(segs[0].isDot && segs[0].p0 == CGPoint(x: 3, y: 4) && segs[0].r1 == 2)
        // Repeats of one place are still a dot.
        #expect(QuadFitter.segments(points([(3, 4), (3, 4), (3, 4)])).count == 1)
        #expect(QuadFitter.segments([]).isEmpty)
    }

    @Test func twoPointsAreALine() {
        let segs = QuadFitter.segments(points([(0, 0), (10, 0)]))
        #expect(segs.count == 1)
        #expect(segs[0].p0 == .zero && segs[0].p2 == CGPoint(x: 10, y: 0) && segs[0].p1 == CGPoint(x: 5, y: 0))
    }

    /// A straight run of samples is one piece per `maxLength`, not one per sample.
    @Test func straightSamplesMergeIntoLongPieces() {
        let pts = points((0...100).map { (Double($0) * 0.25, 50) })
        let segs = QuadFitter.segments(pts)
        #expect(segs.count <= 5, "\(segs.count) pieces for a 25 pt straight line")
        #expect(segs.first!.p0 == pts.first!.point && segs.last!.p2 == pts.last!.point)
        for s in segs { #expect(hypot(s.p2.x - s.p0.x, s.p2.y - s.p0.y) <= QuadFitter.maxLength + 1e-9) }
    }

    /// Turn at a join between two pieces, degrees.
    func joinAngle(_ a: QuadSegment, _ b: QuadSegment) -> Double {
        let ta = a.derivative(at: 1), tb = b.derivative(at: 0)
        let la = hypot(ta.dx, ta.dy), lb = hypot(tb.dx, tb.dy)
        guard la > 0, lb > 0 else { return 0 }
        let dot = max(-1, min(1, (ta.dx * tb.dx + ta.dy * tb.dy) / (la * lb)))
        return acos(dot) * 180 / .pi
    }

    @Test func endsExactlyAtFirstAndLastPointJoinsAreContinuousAndPointsAreWithinTolerance() {
        var rng = StrokeRandom(3)
        let tol = QuadFitter.tolerance
        var pieces = 0, samples = 0
        var angles: [Double] = []
        for k in 0..<200 {
            let n = Int.random(in: 3...300, using: &rng)
            let pts = k % 2 == 0 ? randomStroke(&rng, count: n) : randomStroke(&rng, count: n, radius: 0.2...0.25)
            let segs = QuadFitter.segments(pts)
            pieces += segs.count; samples += n
            #expect(segs.count < n)
            #expect(segs.first!.p0 == pts.first!.point)
            #expect(segs.last!.p2 == pts.last!.point)
            #expect(segs.first!.r0 == pts.first!.r && segs.last!.r2 == pts.last!.r)
            for i in 1..<segs.count {
                let a = segs[i - 1], b = segs[i]
                // Continuous position and radius.
                #expect(a.p2 == b.p0)
                #expect(abs(a.r2 - b.r0) < 1e-12)
                angles.append(joinAngle(a, b))
            }
            // Every point within the largest deviation of the curve, root mean square within the
            // tolerance (exactly measured distances are at most the fit's own estimates).
            var sum2 = 0.0
            for p in pts {
                let d = distance(p.point, to: segs)
                #expect(d <= QuadFitter.maxDeviation + 1e-9)
                sum2 += d * d
            }
            #expect((sum2 / Double(n)).squareRoot() <= tol + 1e-9)
            for s in segs { #expect(hypot(s.p2.x - s.p0.x, s.p2.y - s.p0.y) <= QuadFitter.maxLength + 1e-9) }
        }
        angles.sort()
        let p50 = angles[angles.count / 2], p95 = angles[angles.count * 95 / 100]
        print(String(format: "QuadFitter: random strokes %.2f samples per piece; join turn p50 %.2f p95 %.2f max %.2f deg",
                     Double(samples) / Double(pieces), p50, p95, angles.last ?? 0))
    }

    /// Joins on the corpus (handwriting-like strokes through the builder) turn by only a few degrees.
    @Test func joinsOnTheCorpusAreNearlySmooth() {
        var angles: [Double] = []
        for item in SyntheticInk.corpus {
            var b = StrokeBuilder(style: StrokeStyle(tool: .ballPen, color: .inkBlack, width: 0.6))
            b.add(item.samples)
            let segs = b.finish()!.segments
            for i in segs.indices.dropFirst() { angles.append(joinAngle(segs[i - 1], segs[i])) }
        }
        angles.sort()
        let p50 = angles[angles.count / 2], p95 = angles[angles.count * 95 / 100]
        print(String(format: "QuadFitter: corpus join turn p50 %.2f p95 %.2f max %.2f deg (%d joins)", p50, p95, angles.last ?? 0, angles.count))
        #expect(p95 < 10)
    }

    /// The incremental fit freezes only pieces the from-scratch fit of the final points has too, and
    /// frozen plus the tail's fit is exactly the from-scratch fit at every step.
    @Test func incrementalEqualsFromScratch() {
        var rng = StrokeRandom(11)
        for k in 0..<120 {
            let n = Int.random(in: 1...600, using: &rng)
            var pts = randomStroke(&rng, count: n)
            // Repeats (same place, larger radius) now and then: merged the same way in both fits.
            if k % 5 == 0, n > 10 {
                for i in stride(from: 3, to: n - 1, by: 7) { pts[i] = pts[i - 1]; pts[i].r = 0.4 }
            }
            let open = [2, 6, 12, 48][k % 4]
            let final = QuadFitter.segments(pts)
            var inc = QuadFitter.Incremental()
            var tail = QuadFitter.Tail()
            var tailPieces: [QuadSegment] = []
            var lastFrozen = 0
            for m in 1...n {
                // `m` points so far; all but the newest `open` ones are settled.
                let settledCount = max(0, m - open)
                while lastFrozen < settledCount { inc.append(pts[lastFrozen]); lastFrozen += 1 }
                // Frozen pieces never change once frozen: they are the final fit's.
                #expect(Array(final.prefix(inc.frozen.count)) == inc.frozen, "stroke \(k) step \(m)")
                guard n <= 150 || m % 37 == 0 || m == n else { continue }
                inc.tail(pts[settledCount..<m], into: &tail)
                tail.fit(into: &tailPieces)
                let scratch = QuadFitter.segments(Array(pts[..<m]))
                #expect(inc.frozen + tailPieces == scratch, "stroke \(k) step \(m)")
                if inc.frozen + tailPieces != scratch { return }
            }
        }
    }

    @Test func centreLineHasOneElementPerSegment() {
        let segs = QuadFitter.segments(points([(0, 0), (5, 5), (10, 0), (15, 5)]))
        var quads = 0, moves = 0
        QuadFitter.centreLine(segs).applyWithBlock { el in
            switch el.pointee.type {
            case .moveToPoint: moves += 1
            case .addQuadCurveToPoint: quads += 1
            default: break
            }
        }
        #expect(moves == 1 && quads == segs.count)
        #expect(QuadFitter.centreLine(segs).currentPoint == CGPoint(x: 15, y: 5))
    }
}
