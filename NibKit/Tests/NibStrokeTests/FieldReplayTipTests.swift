import Foundation
import Testing
import NibStroke

/// Replays a field recording's live strokes through the builder as InkInputRecognizer feeds it (one
/// event: its coalesced samples, then its predicted touches) and measures the drawn tip against the newest touch,
/// per pen, in screen points. Runs only with NIB_FIELD_RECORDING=<recording.nibinkrec.json>; prints counts and
/// percentiles, never strokes (recordings are private).
@Suite struct FieldReplayTipTests {
    struct Frame { var lead: Double; var behind: Double; var thinTail: Double; var thinTailMs: Double; var ghost: Double; var back: Double; var predicted: Bool; var prevPredicted: Bool }

    /// Lift pull-back of the last replayed stroke (screen points the finished stroke's end is behind the last live
    /// frame's tip, along the motion), set by `replay`.
    nonisolated(unsafe) static var lastPullBack = 0.0
    /// Largest line width change at the lift of the last replayed stroke (screen points: the finished stroke
    /// against the last pen-down frame, at the same places), set by `replay`.
    nonisolated(unsafe) static var lastLiftWidthChange = 0.0
    /// Where that change is: arc length from the finished stroke's end (screen points), and the line's width there.
    nonisolated(unsafe) static var lastLiftWidthChangeAt = 0.0
    nonisolated(unsafe) static var lastLiftWidthThere = 0.0
    /// The same width change between consecutive pen-down frames (drawn line only), per frame, set by `replay`.
    nonisolated(unsafe) static var frameWidthChanges: [Double] = []

    /// Largest width change (screen points) of `after` against `before` at the same places (within 0.5 page pt),
    /// with its arc length from `after`'s end and the width there.
    static func widthChange(_ before: [StrokePoint], _ after: [StrokePoint], z: Double, last: Int = 80)
        -> (change: Double, at: Double, width: Double) {
        var best = (change: 0.0, at: 0.0, width: 0.0)
        var arc = 0.0
        let tail = Array(after.suffix(last))
        for k in tail.indices.reversed() {
            if k < tail.count - 1 { arc += hypot(tail[k + 1].x - tail[k].x, tail[k + 1].y - tail[k].y) }
            let q = tail[k]
            // The same place: the nearest point within 10 ms along the stroke (handwriting crosses itself, so the
            // nearest point in space can be another part of the stroke).
            var d = Double.infinity, r = q.r
            for p in before.suffix(120) where abs(p.t - q.t) < 0.010 {
                let e = hypot(p.x - q.x, p.y - q.y); if e < d { d = e; r = p.r }
            }
            if d < 0.5, abs(r - q.r) * 2 * z > best.change { best = (abs(r - q.r) * 2 * z, arc * z, q.r * 2 * z) }
        }
        return best
    }

    static func style(_ s: InkRecording.Stroke) -> (StrokeStyle, StrokeBuilder.FilterTuning)? {
        let color = InkColor(r: 0, g: 0, b: 0)
        switch s.tool {
        case "ballPen":
            return (StrokeStyle(tool: .ballPen, color: color, width: s.width, stabilization: s.stabilization),
                    .tunedBallPen(pageWidth: 612))
        case "fountainPen":
            return (StrokeStyle(tool: .fountainPen, color: color, width: s.width, stabilization: s.stabilization,
                                feel: InkFeel(tipFlatness: 1.0 / 3)), .tunedFountainPen(pageWidth: 612))
        case "brushPen":
            var t = StrokeBuilder.FilterTuning.tunedBrushPen(pageWidth: 612)
            t.screenScale = s.pageScale
            return (StrokeStyle(tool: .brushPen, color: color, width: s.width, stabilization: s.stabilization), t)
        default: return nil
        }
    }

    static func distanceToPath(_ p: StrokePoint, _ pts: [StrokePoint]) -> Double {
        var best = Double.infinity
        for k in pts.indices.dropFirst() {
            let a = pts[k - 1], b = pts[k]
            let dx = b.x - a.x, dy = b.y - a.y, l2 = dx * dx + dy * dy
            let u = l2 > 0 ? min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / l2, 0), 1) : 0
            best = min(best, hypot(p.x - a.x - u * dx, p.y - a.y - u * dy))
        }
        return best
    }

    static func replay(_ s: InkRecording.Stroke, carryPrediction: Bool = false, predict: Bool = true, liftSamples: Bool = true, liftForceHeld: Bool = false, adjust: (inout StrokeStyle, inout StrokeBuilder.FilterTuning) -> Void = { _, _ in })
        -> [Frame] {
        guard var (style, tuning) = style(s) else { return [] }
        adjust(&style, &tuning)
        let z = s.pageScale ?? 1
        var groups: [[InkRecording.Event]] = []
        for e in s.events where e.kind != .update {
            if let g = groups.last?.first, g.handledAt == e.handledAt { groups[groups.count - 1].append(e) } else { groups.append([e]) }
        }
        // The finished stroke: what each place ends up as.
        var whole = StrokeBuilder(style: style, tuning: tuning)
        for g in groups { let x = g.filter { $0.kind == .sample }.map(\.sample); if !x.isEmpty { whole.add(x) } }
        let final = whole.finish()?.points ?? []
        func finalRadius(_ p: StrokePoint) -> Double {
            var best = Double.infinity, r = 0.0
            for q in final { let d = hypot(q.x - p.x, q.y - p.y); if d < best { best = d; r = q.r } }
            return r
        }
        var b = StrokeBuilder(style: style, tuning: tuning)
        var frames: [Frame] = []
        var prevTip: StrokePoint?
        var raws: [InkSample] = []
        var lastPreds: [InkSample] = []
        var prevBehind: Double?
        var prevHad = false
        var lastLive: StrokePoint?
        var lastLivePts: [StrokePoint] = []
        var prevDrawn: [StrokePoint] = []
        Self.frameWidthChanges = []
        var lastDir = (x: 0.0, y: 0.0)
        for g in groups {
            let samples0 = g.filter { $0.kind == .sample }.map(\.sample)
            let preds = g.filter { $0.kind == .predicted }.map(\.sample)
            let ended = g.contains { $0.phase == "ended" || $0.phase == "cancelled" }
            var samples = samples0
            if ended, liftForceHeld, let f = raws.last?.force { for k in samples.indices { samples[k].force = f } }
            if !samples.isEmpty, liftSamples || !ended { b.add(samples); raws += samples }
            if predict, !preds.isEmpty, !ended {
                b.setPredicted(preds); lastPreds = preds
            } else if carryPrediction, !ended, let newest = raws.last {
                // Keep the part of the last prediction that is still ahead of the newest sample.
                lastPreds = lastPreds.filter { $0.t > newest.t }
                if !lastPreds.isEmpty { b.setPredicted(lastPreds) }
            }
            let pts = b.livePoints(includePrediction: true)
            if !ended, let t = pts.last { lastLive = t; lastLivePts = pts }
            if !ended {
                let drawn = b.livePoints(includePrediction: false)
                if prevDrawn.count > 8 { Self.frameWidthChanges.append(Self.widthChange(prevDrawn, drawn, z: z).change) }
                prevDrawn = drawn
            }
            if raws.count >= 2 {
                let a = raws[max(0, raws.count - 4)], c = raws[raws.count - 1], d = hypot(c.x - a.x, c.y - a.y)
                if d > 0.3 { lastDir = ((c.x - a.x) / d, (c.y - a.y) / d) }
            }
            guard let tip = pts.last, raws.count >= 6, !ended else { prevTip = pts.last; prevBehind = nil; continue }
            let pen = raws[raws.count - 1], back3 = raws[raws.count - 4]
            let dx = pen.x - back3.x, dy = pen.y - back3.y, d = hypot(dx, dy)
            let dt = pen.t - back3.t
            guard d > 0.3, dt > 0 else { prevTip = tip; continue }
            let speed = d / dt * z   // screen pt/s
            let ux = dx / d, uy = dy / d
            let behind = -((tip.x - pen.x) * ux + (tip.y - pen.y) * uy) * z
            // Catching up: from the tip back along the live line to the first point at least 90% as wide as
            // that place is in the finished stroke; how far behind the pen that point is.
            var k = pts.count - 1
            while k > 0, pts[k].r < 0.9 * finalRadius(pts[k]) { k -= 1 }
            let thin = (-((pts[k].x - pen.x) * ux + (pts[k].y - pen.y) * uy)) * z
            var ghost = 0.0, backStep = 0.0
            if let p = prevTip {
                ghost = distanceToPath(p, pts) * z
                backStep = max(0, ((p.x - tip.x) * ux + (p.y - tip.y) * uy) * z)
            }
            let lead = prevBehind.map { abs(behind - $0) } ?? 0
            prevBehind = behind
            frames.append(Frame(lead: lead, behind: behind, thinTail: thin, thinTailMs: thin / speed * 1000, ghost: ghost, back: backStep,
                                predicted: !b.predicted.isEmpty, prevPredicted: prevHad))
            prevHad = !b.predicted.isEmpty
            prevTip = tip
        }
        b.dropPrediction()
        Self.lastLiftWidthChange = 0; Self.lastLiftWidthChangeAt = 0; Self.lastLiftWidthThere = 0
        if let done = b.finish()?.points, !lastLivePts.isEmpty {
            let w = Self.widthChange(lastLivePts, done, z: z)
            (Self.lastLiftWidthChange, Self.lastLiftWidthChangeAt, Self.lastLiftWidthThere) = (w.change, w.at, w.width)
        }
        if let l = lastLive, let end = b.finish()?.points.last {
            Self.lastPullBack = max(0, ((l.x - end.x) * lastDir.x + (l.y - end.y) * lastDir.y) * z)
        } else {
            Self.lastPullBack = 0
        }
        return frames
    }

    static func pct(_ v: [Double], _ q: Double) -> Double {
        let s = v.sorted()
        return s.isEmpty ? .nan : s[min(s.count - 1, Int(q * Double(s.count)))]
    }

    static func summary(_ f: [Frame]) -> String {
        String(format: "tip lead change frame to frame p50 %.2f p95 %.2f pt; ", pct(f.map(\.lead), 0.5), pct(f.map(\.lead), 0.95)) +
        String(format: "frames %d; tip behind the pen p50 %.2f p95 %.2f pt; line at 90%% of its final width from p50 %.2f p95 %.2f pt (p50 %.1f p95 %.1f ms); previous tip off the new line p50 %.2f p95 %.2f max %.2f pt; tip steps back p95 %.2f max %.2f pt; frames with prediction %.0f%%",
               f.count, pct(f.map(\.behind), 0.5), pct(f.map(\.behind), 0.95), pct(f.map(\.thinTail), 0.5), pct(f.map(\.thinTail), 0.95),
               pct(f.map(\.thinTailMs), 0.5), pct(f.map(\.thinTailMs), 0.95), pct(f.map(\.ghost), 0.5), pct(f.map(\.ghost), 0.95),
               f.map(\.ghost).max() ?? 0, pct(f.map(\.back), 0.95), f.map(\.back).max() ?? 0,
               100 * Double(f.filter(\.predicted).count) / Double(max(f.count, 1)))
    }

    static func ghosts(_ f: [Frame]) -> String {
        let a = f.filter(\.prevPredicted).map(\.ghost), b = f.filter { !$0.prevPredicted }.map(\.ghost)
        return String(format: "previous tip off the new line: after a predicted frame p50 %.2f p95 %.2f p99 %.2f max %.2f (%d); after an unpredicted frame p50 %.2f p95 %.2f p99 %.2f max %.2f (%d)",
                      pct(a, 0.5), pct(a, 0.95), pct(a, 0.99), a.max() ?? 0, a.count, pct(b, 0.5), pct(b, 0.95), pct(b, 0.99), b.max() ?? 0, b.count)
    }

    /// Where the width change at the lift comes from (pressure pens, default tuning).
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NIB_FIELD_RECORDING"] != nil))
    func liftWidthChange() throws {
        let url = URL(fileURLWithPath: ProcessInfo.processInfo.environment["NIB_FIELD_RECORDING"]!)
        let rec = try JSONDecoder().decode(InkRecording.self, from: Data(contentsOf: url))
        for tool in ["fountainPen", "brushPen"] {
            let strokes = rec.strokes.filter { $0.tool == tool && $0.touchType == "pencil" }
            for (name, lift, predict, held) in [("default", true, true, false), ("no lift samples", false, true, false),
                                                ("lift samples at the last pen-down force", true, true, true)] {
                var change: [Double] = [], at: [Double] = [], rel: [Double] = [], frame: [Double] = []
                for st in strokes {
                    _ = Self.replay(st, predict: predict, liftSamples: lift, liftForceHeld: held)
                    change.append(Self.lastLiftWidthChange); at.append(Self.lastLiftWidthChangeAt)
                    rel.append(Self.lastLiftWidthThere > 0 ? Self.lastLiftWidthChange / Self.lastLiftWidthThere : 0)
                    frame += Self.frameWidthChanges
                }
                let big = zip(change, at).filter { $0.0 > 2 }.map(\.1)
                print(String(format: "LIFT %@ %@: change p50 %.2f p95 %.2f max %.2f pt; as a share of the width there p50 %.2f p95 %.2f; at p50 %.1f p95 %.1f pt from the end (changes over 2 pt: %d, at p50 %.1f max %.1f); frame to frame p50 %.2f p95 %.2f p99 %.2f",
                             tool, name, Self.pct(change, 0.5), Self.pct(change, 0.95), change.max() ?? 0, Self.pct(rel, 0.5), Self.pct(rel, 0.95),
                             Self.pct(at, 0.5), Self.pct(at, 0.95), big.count, Self.pct(big, 0.5), big.max() ?? 0,
                             Self.pct(frame, 0.5), Self.pct(frame, 0.95), Self.pct(frame, 0.99)))
            }
        }
    }

    static func penWidth(_ tool: String) -> PressureWidthCurve? {
        tool == "fountainPen" ? PressurePen.fountain.width : tool == "brushPen" ? PressurePen.brush.width : nil
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NIB_FIELD_RECORDING"] != nil))
    func tipAgainstThePen() throws {
        let url = URL(fileURLWithPath: ProcessInfo.processInfo.environment["NIB_FIELD_RECORDING"]!)
        let rec = try JSONDecoder().decode(InkRecording.self, from: Data(contentsOf: url))
        for tool in ["ballPen", "fountainPen", "brushPen"] {
            let strokes = rec.strokes.filter { $0.tool == tool && $0.touchType == "pencil" }
            let variants: [(String, (inout StrokeStyle, inout StrokeBuilder.FilterTuning) -> Void)] = [
                ("ddf565b", { _, t in
                    t.predictionAnchor = .raw; t.fillsPrediction = false
                    t.slotPenWidth = tool == "brushPen" ? .brushPen : nil
                }),
                ("default (rawTip, filled prediction)", { _, _ in }),
                ("rawTip, UIKit prediction only", { _, t in t.fillsPrediction = false }),
                ("rawTip, no prediction", { s, _ in s.predictionHorizon = 0 }),
                ("filtered end, no prediction", { s, t in t.predictionAnchor = .raw; t.fillsPrediction = false; s.predictionHorizon = 0 }),
                ("filtered end, line-anchored filled prediction", { _, t in t.predictionAnchor = .line }),
                ("default, end taper at the lift only", { _, t in t.liveEndTaper = false }),
                ("default, end taper over 1.5 units", { _, t in
                    if var w = Self.penWidth(tool) { w.endLength = 1.5; t.slotPenWidth = w }
                }),
                ("default, no end taper", { _, t in
                    if var w = Self.penWidth(tool) { w.endWidth = 1; t.slotPenWidth = w }
                })]
            for (name, change) in variants {
                var frames: [Frame] = [], pull: [Double] = [], widthChange: [Double] = []
                for st in strokes {
                    frames += Self.replay(st, adjust: change)
                    pull.append(Self.lastPullBack)
                    widthChange.append(Self.lastLiftWidthChange)
                }
                print("TIP \(tool) \(name): " + Self.ghosts(frames) + "; " + Self.summary(frames)
                      + String(format: "; lift pull-back p50 %.2f p95 %.2f max %.2f pt", Self.pct(pull, 0.5), Self.pct(pull, 0.95), pull.max() ?? 0)
                      + String(format: "; lift width change p50 %.2f p95 %.2f max %.2f pt", Self.pct(widthChange, 0.5), Self.pct(widthChange, 0.95), widthChange.max() ?? 0))
            }
        }
    }
}
