import Testing
import Foundation
@testable import NibStroke

/// Performance budgets measurable on the host (budget B2):
/// the live path reuses its buffers frame after frame, its cost per sample does not grow with the
/// stroke, and the fit draws several samples per GPU piece.
@Suite struct LiveBudgetTests {
    /// A wobbly handwriting-like path (loops of a few points, 240 Hz at about 60 pt/s).
    static func handwriting(_ n: Int, t0: Double = 100) -> [InkSample] {
        (0..<n).map { i in
            let u = Double(i) / 240
            return InkSample(x: 50 + 25 * u + 3 * sin(u * 23), y: 100 + 4 * sin(u * 17) + 2 * cos(u * 41), t: t0 + u)
        }
    }

    /// One event as the live view handles it: add the sample, set a predicted tail, copy the tail's
    /// input and fit it (the frame's CPU work besides the GPU upload).
    static func event(_ b: inout StrokeBuilder, _ s: InkSample, _ tail: inout QuadFitter.Tail, _ pieces: inout [QuadSegment]) {
        b.add([s])
        b.setPredicted([InkSample(x: s.x + 0.5, y: s.y, t: s.t + 0.004)])
        b.liveTail(into: &tail)
        tail.fit(into: &pieces)
    }

    /// 600 frames of a 2.5 s stroke: the tail and piece buffers never move after the first frames.
    @Test func liveFramesReuseTheirBuffers() {
        var builder = StrokeBuilder(style: StrokeStyle(tool: .ballPen, color: .inkBlack, width: 0.9))
        var tail = QuadFitter.Tail(capacity: 128)
        var pieces: [QuadSegment] = []
        pieces.reserveCapacity(128)
        func base<T>(_ a: [T]) -> UnsafeRawPointer? { a.withUnsafeBufferPointer { UnsafeRawPointer($0.baseAddress) } }
        let t0 = base(tail.points), p0 = base(pieces)
        for (i, s) in Self.handwriting(600).enumerated() {
            Self.event(&builder, s, &tail, &pieces)
            #expect(base(tail.points) == t0 && base(pieces) == p0, "reallocated at frame \(i)")
            if base(tail.points) != t0 || base(pieces) != p0 { break }
        }
        #expect(builder.frozenSegments + pieces == QuadFitter.segments(builder.livePoints()))
    }

    /// CPU per sample is flat: late in a long stroke an event costs what it cost early in the same stroke, for
    /// every live branch the app ships (`StrokeGrowth.pens`): one 6,240-event stroke of a 480-event periodic
    /// input, median retired instructions per event of the second period (events 480 to 959) against the last
    /// period (same input shapes), late at most 1.05 x early.
    ///
    /// This used to compare the thread CPU time of 100 50-sample strokes and one 5,000-sample
    /// stroke (`.standard` tuning only, limit 1.2), which moved with core type, load and memory traffic and
    /// failed under machine load. Instruction counts of this thread do not; the limit is tighter. Pens whose
    /// cost still grows are known issues naming the change that fixes them: when the fix lands the known
    /// issue stops occurring, the test reports that, and the pen moves to the plain guard. Debug and release
    /// builds give different ratios (debug inflates the per-event base cost); both are checked against 1.05.
    @Test(.enabled(if: StrokeGrowth.countersAvailable,
                   "this thread's instruction counter (thread_selfcounts) cannot be read on this host: the growth guard does not run"),
          arguments: StrokeGrowth.pens)
    func cpuPerSampleIsFlatAsTheStrokeGrows(_ pen: StrokeGrowth.Pen) throws {
        let r = try #require(StrokeGrowth.measure(pen), "the instruction counter failed during the stroke")
        print(String(format: "[budget] live event instructions, %@: early (events %d to %d) %.0f, late (last %d of %d) %.0f, late/early %.3f (limit %.2f)%@",
                     pen.name, StrokeGrowth.early.lowerBound, StrokeGrowth.early.upperBound - 1, r.early,
                     StrokeGrowth.lateCount, StrokeGrowth.events, r.late, r.ratio, StrokeGrowth.limit,
                     pen.knownIssueApplies ? " [known issue]" : ""))
        let check = {
            #expect(r.ratio <= StrokeGrowth.limit,
                    "\(pen.name): per-event cost grows with the stroke: \(r.early) instructions early, \(r.late) late")
        }
        if pen.knownIssueApplies, let issue = pen.knownIssue {
            withKnownIssue(Comment(rawValue: issue), check)
        } else {
            check()
        }
    }

    /// The live frame's CPU work on a 2 s stroke stays far under a frame.
    @Test func liveFrameCost() {
        var builder = StrokeBuilder(style: StrokeStyle(tool: .ballPen, color: .inkBlack, width: 0.9))
        var tail = QuadFitter.Tail(capacity: 128), pieces: [QuadSegment] = []
        let input = Self.handwriting(960)
        for s in input.prefix(480) { Self.event(&builder, s, &tail, &pieces) }
        let clock = ContinuousClock()
        let d = clock.measure {
            for s in input.suffix(480) { Self.event(&builder, s, &tail, &pieces) }
        }
        let ms = (Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18) * 1000 / 480
        print(String(format: "[budget] live event CPU (stroke of 480 to 960 samples) %.4f ms", ms))
        #expect(ms < 1, "a live event took \(ms) ms")
    }

    /// Fewer, longer pieces (rule 12): the finished corpus strokes average at least 4 samples per piece.
    @Test func pointsPerPieceOnTheCorpus() {
        var points = 0, pieces = 0, v1 = 0
        var lines: [String] = []
        for item in SyntheticInk.corpus {
            var b = StrokeBuilder(style: StrokeStyle(tool: .ballPen, color: .inkBlack, width: 0.6))
            b.add(item.samples)
            let stroke = try! #require(b.finish())
            points += stroke.points.count
            pieces += stroke.segments.count
            v1 += stroke.points.count <= 2 ? 1 : stroke.points.count
            let lengths = stroke.segments.map { hypot($0.p2.x - $0.p0.x, $0.p2.y - $0.p0.y) }
            lines.append(String(format: "%@ %d points %d pieces (%.1f per piece, mean chord %.2f pt)", item.name,
                                stroke.points.count, stroke.segments.count,
                                Double(stroke.points.count) / Double(stroke.segments.count),
                                lengths.reduce(0, +) / Double(max(lengths.count, 1))))
        }
        print("[budget] corpus pieces: " + lines.joined(separator: "; "))
        let ratio = Double(points) / Double(pieces)
        print(String(format: "[budget] corpus %d points, %d pieces (version 1: %d): %.2f points per piece", points, pieces, v1, ratio))
        #expect(ratio >= 4, "only \(ratio) points per piece")
    }
}
