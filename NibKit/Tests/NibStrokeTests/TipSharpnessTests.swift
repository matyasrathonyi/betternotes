import Foundation
import Testing
import NibStroke

// On Pencil handwriting, Tip Sharpness visibly shapes both ends of the fountain's and the brush's strokes at low,
// middle and high, monotonically, and 50% draws exactly the fitted ink. The 0 and 100 ends are modelled, not
// measured (`PressureWidthCurve.adjusted`).

private let page = TunedPens.pageUnits

/// Pencil-like handwriting: a letter stroke `len` points long at `speed` points per second, 240 Hz, the force
/// rising over the first 25 ms and falling over the last 35 ms (a real Pencil touch), about 1.2 in between.
private func pencilStroke(len: Double, speed: Double) -> [InkSample] {
    let dur = len / speed, n = max(8, Int(dur * 240))
    return (0...n).map { i in
        let t = Double(i) / 240, u = Double(i) / Double(n)
        let ramp = min(1, t / 0.025) * min(1, (dur - t) / 0.035)
        return InkSample(x: 200 + len * 0.7 * u + 6 * sin(u * 2 * .pi), y: 300 + 10 * sin(u * 3 * .pi), t: t,
                         force: max(0.02, 1.2 * max(0, ramp)))
    }
}

/// The #40 review harness's handwriting (`hand`): a letter with a turning azimuth, optionally a zigzag.
private func reviewHand(len: Double, speed: Double, zig: Bool = false) -> [InkSample] {
    let dur = len / speed, n = max(8, Int(dur * 240))
    return (0...n).map { i in
        let t = Double(i) / 240, u = Double(i) / Double(n)
        let ramp = min(1, t / 0.025) * min(1, (dur - t) / 0.035)
        let y = zig ? 300 + 12 * sin(u * 9 * .pi) : 300 + 10 * sin(u * 3 * .pi)
        return InkSample(x: 200 + len * 0.7 * u + 6 * sin(u * 2 * .pi), y: y, t: t, force: max(0.02, 1.2 * max(0, ramp)),
                         altitude: 1.0, azimuth: 0.4 + u, roll: nil)
    }
}

private func fingerStroke(len: Double, speed: Double) -> [InkSample] {
    pencilStroke(len: len, speed: speed).map { var s = $0; s.force = 0; return s }
}

private func builder(_ pen: PressurePen, sharpness: Double, pageWidth: Double = page) -> StrokeBuilder {
    let flat = pen == .fountain ? 1.0 / 3 : 0
    let style = StrokeStyle(tool: pen == .fountain ? .fountainPen : .brushPen, color: .inkBlack, width: 4.68,
                            feel: InkFeel(tipSharpness: sharpness, tipFlatness: flat))
    return StrokeBuilder(style: style, tuning: pen == .fountain ? .tunedFountainPen(pageWidth: pageWidth)
                                                                : .tunedBrushPen(pageWidth: pageWidth))
}

private func points(_ pen: PressurePen, sharpness: Double, _ samples: [InkSample], pageWidth: Double = page) -> [StrokePoint] {
    var b = builder(pen, sharpness: sharpness, pageWidth: pageWidth)
    for s in samples { b.add([s]) }
    return b.finish()?.points ?? []
}

/// As the live input runs it (#40 review harness): each sample first with 0.74 of its force, its real force 8
/// samples later (UIKit's late estimated properties), the rest at the lift; then the lift. Returns the last frame
/// before the lift (no prediction) and the finished stroke.
private func live(_ pen: PressurePen, sharpness: Double, _ input: [InkSample], pageWidth: Double = 612)
    -> (beforeLift: [StrokePoint], finished: [StrokePoint]) {
    var b = builder(pen, sharpness: sharpness, pageWidth: pageWidth)
    for (i, s) in input.enumerated() {
        var first = s
        if s.force > 0 { first.force = s.force * 0.74 }
        b.add([first], estimationIndex: [i])
        if i >= 8, input[i - 8].force > 0 { b.update(estimationIndex: i - 8, force: input[i - 8].force, altitude: nil, azimuth: nil) }
    }
    let before = b.livePoints(includePrediction: false)
    for i in max(0, input.count - 8)..<input.count where input[i].force > 0 {
        b.update(estimationIndex: i, force: input[i].force, altitude: nil, azimuth: nil)
    }
    b.dropPrediction()
    #expect(b.livePoints(includePrediction: false) == (b.finish()?.points ?? []), "the lift frame is not the finished stroke")
    return (before, b.finish()?.points ?? [])
}

private func dot(_ kind: String) -> [InkSample] {
    switch kind {
    case "dot1": return [InkSample(x: 100, y: 100, t: 0, force: 0.8)]
    case "dot3": return (0..<3).map { InkSample(x: 100 + 0.1 * Double($0), y: 100, t: Double($0) / 240, force: 0.6 + 0.2 * Double($0)) }
    case "dot12": return (0..<12).map { InkSample(x: 100 + 0.08 * Double($0), y: 100 + 0.05 * Double($0), t: Double($0) / 240,
                                                   force: Double($0) < 6 ? 0.2 + 0.15 * Double($0) : 1.0) }
    default: return (0..<10).map { InkSample(x: 100 + 0.3 * Double($0), y: 100 + 0.3 * Double($0), t: Double($0) / 240, force: 1.0) }
    }
}

private func arcs(_ p: [StrokePoint]) -> [Double] {
    var a = [0.0]
    for i in p.indices.dropFirst() { a.append(a[i - 1] + hypot(p[i].x - p[i - 1].x, p[i].y - p[i - 1].y)) }
    return a
}

/// Mean radius over the first and the last `d` points of arc.
private func ends(_ p: [StrokePoint], within d: Double = 2) -> (start: Double, end: Double) {
    let a = arcs(p), L = a.last ?? 0
    let s = p.indices.filter { a[$0] <= d }.map { p[$0].r }, e = p.indices.filter { a[$0] >= L - d }.map { p[$0].r }
    return (s.reduce(0, +) / Double(max(s.count, 1)), e.reduce(0, +) / Double(max(e.count, 1)))
}

/// Ink area: twice the radius along the arc.
private func area(_ p: [StrokePoint]) -> Double {
    zip(p, p.dropFirst()).reduce(0) { $0 + ($1.0.r + $1.1.r) * hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
}

@Suite struct TipSharpnessTests {
    static let strokes: [(len: Double, speed: Double)] = [(25, 120), (40, 150), (60, 200)]

    /// Low, middle and high draw visibly different ends: Blunt starts at least 1.5 times as wide as the default,
    /// Sharp at most 0.5 times; the end follows the same order; the whole stroke's ink differs by at least 7%
    /// between 0 and 100 (8% with the second version's 11.7 point entry), and every step of 25 changes it the same
    /// way (monotonic).
    @Test(arguments: [PressurePen.fountain, .brush])
    func visibleOnPencilHandwriting(_ pen: PressurePen) {
        for (len, speed) in Self.strokes {
            let s = pencilStroke(len: len, speed: speed)
            let levels = [0.0, 0.25, 0.5, 0.75, 1.0]
            let p = levels.map { points(pen, sharpness: $0, s) }
            let e = p.map { ends($0) }, a = p.map(area)
            print("TIPSHARP \(pen) len \(Int(len)) start", e.map { String(format: "%.2f", $0.start) },
                  "end", e.map { String(format: "%.2f", $0.end) }, "area", a.map { String(format: "%.0f", $0) })
            #expect(e[0].start >= 1.5 * e[2].start, "\(pen) \(len): Blunt's start is not visibly wider")
            #expect(e[4].start <= 0.5 * e[2].start, "\(pen) \(len): Sharp's start is not visibly thinner")
            #expect(e[0].end > e[2].end && e[2].end > e[4].end, "\(pen) \(len): the end does not follow")
            #expect(a[0] >= 1.07 * a[4], "\(pen) \(len): 0 and 100 differ by under 7% of ink")
            for i in 1..<levels.count {
                #expect(a[i] < a[i - 1] && e[i].start <= e[i - 1].start && e[i].end <= e[i - 1].end,
                        "\(pen) \(len): not monotonic at \(levels[i])")
            }
        }
    }

    /// No step in the width: the first version's Sharp end taper stopped short of its length where the final points
    /// begin, and the frozen width jumped 6 to 7 points before the end (fountain 2.66 to 1.96, brush 4.18 to 3.13
    /// between neighbours). Outside the last 2 points (the taper's own slope over the sparse tip points, as steep
    /// at 50% on the brush) no level steps more than 0.5 points or the 50% stroke does (Sharp's exit is steepest at
    /// its tip: 0.48 between neighbours 2 points before the end of a fast brush stroke).
    @Test(arguments: [PressurePen.fountain, .brush])
    func noStepInTheWidth(_ pen: PressurePen) {
        func largestStep(_ t: Double, _ s: [InkSample]) -> Double {
            let p = points(pen, sharpness: t, s), a = arcs(p), L = a.last ?? 0
            return p.indices.dropLast().filter { a[$0 + 1] <= L - 2 }.map { abs(p[$0].r - p[$0 + 1].r) }.max() ?? 0
        }
        for (len, speed) in Self.strokes {
            let s = pencilStroke(len: len, speed: speed)
            let allowed = max(0.5, largestStep(0.5, s))
            for t in [0.0, 0.25, 0.75, 1.0] {
                let step = largestStep(t, s)
                #expect(step <= allowed, "\(pen) \(len) at \(t): the radius steps \(step) points (allowed \(allowed))")
            }
        }
    }

    /// A finger stroke (the WDA proofs on the iPad) shows the same start: Sharp thinner, Blunt no thinner.
    @Test(arguments: [PressurePen.fountain, .brush])
    func fingerStartFollows(_ pen: PressurePen) {
        let s = fingerStroke(len: 60, speed: 300)
        let e = [0.0, 0.5, 1.0].map { ends(points(pen, sharpness: $0, s)) }
        print("TIPSHARP finger \(pen) start", e.map { String(format: "%.2f", $0.start) }, "end", e.map { String(format: "%.2f", $0.end) })
        #expect(e[2].start <= 0.5 * e[1].start && e[0].start >= e[1].start, "\(pen): finger start \(e)")
        #expect(e[2].end < e[1].end && e[1].end < e[0].end, "\(pen): finger end \(e)")
    }

    /// 50% is the fitted model, field for field.
    @Test func defaultIsTheFittedModel() {
        for pen in [PressurePen.fountain, .brush] {
            #expect(pen.width.adjusted(tipSharpness: 0.5, pressureSensitivity: 0.5) == pen.width)
        }
    }

    /// At Sharp a dot, an i's dot and a 3 point tick keep at least 90% of their 50% radius (the first
    /// version: a Pencil dot 2.34 to 0.23 points on the fountain, a tick 2.50 to 0.39).
    @Test(arguments: [PressurePen.fountain, .brush])
    func dotsAndTicksStayAtSharp(_ pen: PressurePen) {
        for kind in ["dot1", "dot3", "dot12", "tick3pt"] {
            for finger in [false, true] {
                let input = finger ? dot(kind).map { var s = $0; s.force = 0; return s } : dot(kind)
                let r = [0.5, 0.75, 1.0].map { t in live(pen, sharpness: t, input).finished.map(\.r).max() ?? 0 }
                print("TIPSHARP dot \(pen) \(kind) finger \(finger) max r", r.map { String(format: "%.2f", $0) })
                #expect(r[2] >= 0.9 * r[0] && r[1] >= 0.9 * r[0], "\(pen) \(kind) finger \(finger): \(r)")
            }
        }
        // A long stroke still starts thin at Sharp (the rule is for strokes under two widths).
        let long = live(pen, sharpness: 1, pencilStroke(len: 40, speed: 150)).finished
        #expect(ends(long).start <= 0.6 * ends(live(pen, sharpness: 0.5, pencilStroke(len: 40, speed: 150)).finished).start)
    }

    /// Sharp's entry is 10 page units on any page: on a 612 point page it reaches the 50% width by
    /// 10 x 612 / 834.24 = 7.3 points (the first version: at 16 points; the second, 16 units: 11.7 points).
    @Test(arguments: [PressurePen.fountain, .brush])
    func sharpLengthsFollowThePage(_ pen: PressurePen) {
        let s = (0...240).map { i in InkSample(x: 100 + Double(i) * 0.3, y: 200, t: Double(i) / 240, force: 1.2) }
        let half = points(pen, sharpness: 0.5, s, pageWidth: 612), sharp = points(pen, sharpness: 1, s, pageWidth: 612)
        func r(_ p: [StrokePoint], _ at: Double) -> Double { let a = arcs(p); return p[a.firstIndex { $0 >= at } ?? 0].r }
        print("TIPSHARP page612 \(pen) r at 4/6/8:", [4.0, 6, 8].map { String(format: "%.2f/%.2f", r(sharp, $0), r(half, $0)) })
        #expect(r(sharp, 8) >= 0.99 * r(half, 8), "\(pen): Sharp's entry still thinning 8 points in on a 612 page")
        #expect(r(sharp, 4) < 0.95 * r(half, 4), "\(pen): no entry 4 points in")
    }

    /// Sharp's exit appears at
    /// the lift (`liveEndTaper` off for these pens, as the fitted end at 50%) and now over its whole length on a
    /// slow stroke too, so the lift may thin the last `tipEndLength` (7.3 points on a 612 page). Before that the lift
    /// changes the line by no more than it does at 50% (compared by arc length).
    @Test(arguments: [PressurePen.fountain, .brush])
    func liftChangesOnlyTheExit(_ pen: PressurePen) {
        func rAt(_ p: [StrokePoint], _ a: [Double], _ s: Double) -> Double {
            guard let i = a.firstIndex(where: { $0 >= s }) else { return p.last!.r }
            if i == 0 { return p[0].r }
            let u = (s - a[i - 1]) / max(a[i] - a[i - 1], 1e-12)
            return p[i - 1].r + u * (p[i].r - p[i - 1].r)
        }
        let exit = 10 * TunedPens.scale(pageWidth: 612)  // Sharp's exit, 10 page units
        for (len, speed) in [(60.0, 200.0), (40.0, 15.0)] {
            var thin50 = 0.0
            for t in [0.5, 0.75, 1.0] {
                let r = live(pen, sharpness: t, reviewHand(len: len, speed: speed))
                let a0 = arcs(r.beforeLift), a1 = arcs(r.finished), L = a0.last ?? 0
                var thin = 0.0, s = 0.0
                while s < L - exit - 0.25 { thin = max(thin, rAt(r.beforeLift, a0, s) - rAt(r.finished, a1, s)); s += 0.25 }
                if t == 0.5 { thin50 = thin }
                print(String(format: "TIPSHARP lift %@ len %.0f speed %.0f t %.2f thins %.3f before the exit (50%%: %.3f)", "\(pen)", len, speed, t, thin, thin50))
                #expect(thin <= thin50 + 0.01, "\(pen) \(len)/\(speed) at \(t): the lift thins \(thin) points before the exit")
            }
        }
    }

    /// With UIKit's late force, ink and both ends only thin as the value rises, also just above 50.
    @Test(arguments: [PressurePen.fountain, .brush])
    func monotonicWithLateForce(_ pen: PressurePen) {
        for (len, speed, zig) in [(60.0, 200.0, false), (80.0, 300.0, true), (40.0, 15.0, false), (25.0, 120.0, false)] {
            let s = reviewHand(len: len, speed: speed, zig: zig)
            let levels = [0.0, 0.25, 0.5, 0.55, 0.75, 1.0]
            let p = levels.map { live(pen, sharpness: $0, s).finished }
            let e = p.map { ends($0) }, a = p.map(area)
            print("TIPSHARP late \(pen) \(len)", levels.indices.map { String(format: "%.2f:%.0f/%.2f/%.2f", levels[$0], a[$0], e[$0].start, e[$0].end) })
            for i in 1..<levels.count {
                #expect(a[i] <= a[i - 1] + 1e-9 && e[i].start <= e[i - 1].start + 1e-9 && e[i].end <= e[i - 1].end + 1e-9,
                        "\(pen) \(len)/\(speed): not monotonic at \(levels[i]): area \(a[i - 1]) > \(a[i]), ends \(e[i - 1]) > \(e[i])")
            }
        }
    }

    /// The dot rule redraws pieces the renderer already drew: a short Sharp stroke with final quads before the lift
    /// has none after it (the live stroke drops its frozen pieces and draws the stroke whole from the lift frame),
    /// that frame is the finished stroke, and it is the 50% stroke.
    @Test(arguments: [PressurePen.fountain, .brush])
    func dotRuleRedrawsFrozenPieces(_ pen: PressurePen) {
        // A 4 point tick, slowly (0.4 s): quads become final while the pen is down.
        let input = (0..<96).map { InkSample(x: 100 + Double($0) * 4.0 / 95, y: 100, t: Double($0) / 240, force: 1.0) }
        var half = builder(pen, sharpness: 0.5, pageWidth: 612), sharp = builder(pen, sharpness: 1, pageWidth: 612)
        for s in input { half.add([s]); sharp.add([s]) }
        let frozenBefore = sharp.frozenSegments.count
        sharp.dropPrediction(); half.dropPrediction()
        print("TIPSHARP redraw \(pen) frozen before lift \(frozenBefore), after \(sharp.frozenSegments.count)")
        #expect(frozenBefore > 0, "\(pen): the tick had no final quads before the lift (the test needs some)")
        #expect(sharp.frozenSegments.isEmpty)
        let fin = sharp.finish()?.points ?? []
        #expect(sharp.livePoints(includePrediction: false) == fin)
        // The live stroke's pieces keep the fountain's flat nib (the restarted fit lost it at first: its dots drew round).
        #expect(sharp.fit.nibRatio == half.fit.nibRatio)
        var tail = QuadFitter.Tail(capacity: 128), tail50 = QuadFitter.Tail(capacity: 128)
        sharp.liveTail(into: &tail, includePrediction: false); half.liveTail(into: &tail50, includePrediction: false)
        var pieces: [QuadSegment] = [], pieces50: [QuadSegment] = []
        tail.fit(into: &pieces); tail50.fit(into: &pieces50)
        #expect(Set(pieces.map(\.nibRatio)) == Set(pieces50.map(\.nibRatio) + half.frozenSegments.map(\.nibRatio)),
                "\(pen): the lift frame's pieces lost the nib")
        let r50 = half.finish()?.points ?? []
        print("TIPSHARP redraw \(pen) max r \(fin.map(\.r).max() ?? 0) vs \(r50.map(\.r).max() ?? 0), area \(area(fin)) vs \(area(r50))")
        #expect(fin.count == r50.count && zip(fin, r50).allSatisfy { abs($0.r - $1.r) < 1e-9 && $0.x == $1.x && $0.y == $1.y },
                "\(pen): the tick is not drawn as at 50%")
    }

    // MARK: Tip Sharpness in the preview stroke and Sharp's tip (these failed on an earlier build)

    /// A slow stroke's Sharp exit reaches its whole length: the exit could only thin the open points, a fraction of
    /// a point on a slow stroke, so Sharp ended as blunt as 50% (or stepped where the final points began).
    @Test(arguments: [PressurePen.fountain, .brush])
    func sharpExitOnSlowStrokes(_ pen: PressurePen) {
        for speed in [15.0, 30.0, 60.0] {
            let s = (0...Int(40 / speed * 240)).map { i in InkSample(x: 100 + Double(i) * speed / 240, y: 200, t: Double(i) / 240, force: 1.0) }
            let half = live(pen, sharpness: 0.5, s, pageWidth: 612).finished, sharp = live(pen, sharpness: 1, s, pageWidth: 612).finished
            func back(_ p: [StrokePoint], _ d: Double) -> Double { let a = arcs(p), L = a.last ?? 0; return p[a.lastIndex { $0 <= L - d } ?? 0].r }
            print("TIPSHARP slow exit \(pen) \(speed) r at 1/3.5/5 from the end:", [1.0, 3.5, 5].map { String(format: "%.2f/%.2f", back(sharp, $0), back(half, $0)) })
            #expect(back(sharp, 1) <= 0.5 * back(half, 1), "\(pen) \(speed) pt/s: Sharp's exit is not thin at its end")
            #expect(back(sharp, 3.5) <= 0.85 * back(half, 3.5), "\(pen) \(speed) pt/s: Sharp's exit stops short")
            #expect(back(sharp, 9) >= 0.99 * back(half, 9), "\(pen) \(speed) pt/s: Sharp's exit is longer than 7.3 points")
        }
    }

    /// Sharp's entry and exit meet the body level, with no corner (a corner in the radius drew a notch with the flat
    /// nib, the second version's straight ramps), and they only widen from each tip toward the body: Sharp's radius
    /// over the 50% radius at the same arc length, every 0.5 points.
    @Test(arguments: [PressurePen.fountain, .brush])
    func sharpTipsMeetTheBodySmoothly(_ pen: PressurePen) {
        func grid(_ p: [StrokePoint], _ L: Double) -> [Double] {
            let a = arcs(p)
            return stride(from: 0.0, through: L, by: 0.5).map { d -> Double in
                guard let i = a.firstIndex(where: { $0 >= d }), i > 0 else { return d <= 0 ? p[0].r : p.last!.r }
                let u = (d - a[i - 1]) / max(a[i] - a[i - 1], 1e-12)
                return p[i - 1].r + u * (p[i].r - p[i - 1].r)
            }
        }
        for (len, speed) in [(40.0, 15.0), (40.0, 120.0), (25.0, 200.0)] {
            let s = (0...Int(len / speed * 240)).map { i in InkSample(x: 100 + Double(i) * speed / 240, y: 200, t: Double(i) / 240, force: 1.0) }
            let sharp = live(pen, sharpness: 1, s, pageWidth: 612).finished, half = live(pen, sharpness: 0.5, s, pageWidth: 612).finished
            let L = min(arcs(sharp).last ?? 0, arcs(half).last ?? 0)
            let ratio = zip(grid(sharp, L), grid(half, L)).map { $0 / $1 }
            let slopes = zip(ratio, ratio.dropFirst()).map { ($1 - $0) / 0.5 }
            // Leave out the first point and the last two (where the 50% stroke has its own fitted end).
            let corner = zip(slopes, slopes.dropFirst()).dropFirst(2).dropLast(4).map { abs($1 - $0) }.max() ?? 0
            print("TIPSHARP corners \(pen) \(speed): largest change of slope \(corner) per point;",
                  ratio.map { String(format: "%.2f", $0) }.joined(separator: " "))
            #expect(corner <= 0.06, "\(pen) \(speed): a corner in the radius (\(corner))")
            let half1 = ratio.count / 2
            #expect(zip(ratio.prefix(half1), ratio.prefix(half1).dropFirst()).allSatisfy { $1 >= $0 - 1e-6 }, "\(pen) \(speed): the entry narrows again")
            #expect(zip(ratio.suffix(half1), ratio.suffix(half1).dropFirst()).allSatisfy { $1 <= $0 + 1e-6 }, "\(pen) \(speed): the exit widens again")
        }
    }

    /// Sharp's entry is a sharp nib's, not a hairline: it starts at 0.2 of the width (the second version: 0.1, a pen's
    /// landing hook drew as a thin flag) and is the body's width within 7.3 points on a 612 page (it was 11.7, longer
    /// than an "i" stem).
    @Test(arguments: [PressurePen.fountain, .brush])
    func sharpEntryIsNotAHairline(_ pen: PressurePen) {
        let s = (0...200).map { i in InkSample(x: 100 + Double(i) * 0.2, y: 200, t: Double(i) / 240, force: 1.0) }
        let half = points(pen, sharpness: 0.5, s, pageWidth: 612), sharp = points(pen, sharpness: 1, s, pageWidth: 612)
        func r(_ p: [StrokePoint], _ at: Double) -> Double { let a = arcs(p); return p[a.firstIndex { $0 >= at } ?? 0].r }
        print("TIPSHARP entry \(pen) r at 0/1/7.5:", [0.0, 1, 7.5].map { String(format: "%.2f/%.2f", r(sharp, $0), r(half, $0)) })
        #expect(sharp[0].r >= 0.18 * half[0].r, "\(pen): Sharp starts as a hairline")
        #expect(r(sharp, 7.5) >= 0.99 * r(half, 7.5), "\(pen): Sharp's entry is longer than 7.3 points")
        #expect(r(sharp, 1) <= 0.6 * r(half, 1), "\(pen): Sharp's entry is not thin")
    }

    /// The pen options sample (`PenOptionsSample`, what the popover draws): at 100 both of its ends are visibly
    /// sharper than at 50 (an earlier fix changed its start only, and little), and every step of 25 thins them further.
    @Test(arguments: [PressurePen.fountain, .brush])
    func penOptionsSampleShowsSharpness(_ pen: PressurePen) {
        let flat = pen == .fountain ? 1.0 / 3 : 0
        let levels = [0.5, 0.75, 1.0]
        let e = levels.map { t -> (start: Double, end: Double) in
            let style = StrokeStyle(tool: pen == .fountain ? .fountainPen : .brushPen, color: .inkBlack,
                                    width: SlotWidths.pressurePenWidth(pen, slotPoints: 2.7, pageWidth: 612),
                                    feel: InkFeel(tipSharpness: t, tipFlatness: flat))
            let tuning: StrokeBuilder.FilterTuning = pen == .fountain ? .tunedFountainPen(pageWidth: 612) : .tunedBrushPen(pageWidth: 612)
            return ends(PenOptionsSample.stroke(style, tuning: tuning)?.points ?? [], within: 3)
        }
        print("TIPSHARP sample \(pen) start", e.map { String(format: "%.2f", $0.start) }, "end", e.map { String(format: "%.2f", $0.end) })
        #expect(e[2].start <= 0.6 * e[0].start, "\(pen): the sample's start barely changes at 100")
        #expect(e[2].end <= 0.6 * e[0].end, "\(pen): the sample's end barely changes at 100")
        #expect(e[1].start < e[0].start && e[2].start < e[1].start && e[1].end < e[0].end && e[2].end < e[1].end, "\(pen): not progressive")
    }

    /// The lift opens the last final quads again so Sharp's exit reaches its length: the renderer had drawn them, so
    /// fewer pieces stay frozen (it drops and redraws them), the kept pieces are the finished stroke's first pieces
    /// (nothing it keeps moves), the lift frame is the finished stroke, and the line runs where it ran at 50%.
    @Test(arguments: [PressurePen.fountain, .brush])
    func liftReopensTheExit(_ pen: PressurePen) {
        let input = (0..<480).map { InkSample(x: 100 + Double($0) * 30.0 / 240, y: 200 + 3 * sin(Double($0) / 40), t: Double($0) / 240, force: 1.0) }
        var half = builder(pen, sharpness: 0.5, pageWidth: 612), sharp = builder(pen, sharpness: 1, pageWidth: 612)
        for s in input { half.add([s]); sharp.add([s]) }
        let before = sharp.frozenSegments.count, before50 = half.frozenSegments.count
        sharp.dropPrediction(); half.dropPrediction()
        let after = sharp.frozenSegments.count
        print("TIPSHARP reopen \(pen): frozen pieces \(before) before the lift, \(after) after (50%: \(half.frozenSegments.count))")
        #expect(after < before && after > 0, "\(pen): the lift did not open the exit (\(before) -> \(after))")
        #expect(half.frozenSegments.count == before50, "\(pen): 50% changed its frozen pieces at the lift")
        guard let fin = sharp.finish(), let fin50 = half.finish() else { Issue.record("no stroke"); return }
        #expect(sharp.livePoints(includePrediction: false) == fin.points)
        #expect(Array(QuadFitter.segments(fin.points, nibRatio: fin.nibRatio).prefix(after)) == sharp.frozenSegments,
                "\(pen): the kept pieces are not the finished stroke's")
        #expect(fin.points.count == fin50.points.count && zip(fin.points, fin50.points).allSatisfy { $0.x == $1.x && $0.y == $1.y },
                "\(pen): the line moved")
    }
}
