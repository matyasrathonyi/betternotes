import Foundation
import Testing
import NibStroke

/// What the live line showed while drawing, against the finished stroke. Replays a field recording's ball Pencil strokes as the app feeds them (one input
/// group per frame, predictions, the lift) and measures, in screen points at the stroke's zoom:
/// - tail: the live line without prediction, distance of its points to the finished centre line;
/// - pred: the predicted points' distance to the finished line (where the pen really went);
/// - moved: how far ink already shown in the previous frame (no prediction) moved in this one;
/// - lift: how far the last live frame's line was from the finished one.
/// Runs only with NIB_FIELD_RECORDING and NIB_LIVE_TAIL=1; prints percentiles, never strokes.
@Suite struct LiveTailReplayTests {
    struct Pt { var x: Double; var y: Double; var arc: Double }

    static func line(_ pts: [StrokePoint], zoom: Double) -> [Pt] {
        var out: [Pt] = [], arc = 0.0
        for (k, p) in pts.enumerated() {
            if k > 0 { arc += hypot(p.x - pts[k - 1].x, p.y - pts[k - 1].y) * zoom }
            out.append(Pt(x: p.x * zoom, y: p.y * zoom, arc: arc))
        }
        return out
    }

    /// Distance from `p` to the polyline `l`, searching its segments whose arc is within `window` of `arc`.
    static func dist(_ p: Pt, to l: [Pt], near arc: Double, window: Double = 25) -> Double {
        guard l.count > 1 else { return l.first.map { hypot(p.x - $0.x, p.y - $0.y) } ?? .infinity }
        var best = Double.infinity
        var lo = 0, hi = l.count - 1
        while lo < hi { let m = (lo + hi) / 2; if l[m].arc < arc - window { lo = m + 1 } else { hi = m } }
        var i = max(lo - 1, 0)
        while i < l.count - 1, l[i].arc <= arc + window {
            let a = l[i], b = l[i + 1], dx = b.x - a.x, dy = b.y - a.y, l2 = dx * dx + dy * dy
            let t = l2 == 0 ? 0 : max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / l2))
            best = min(best, hypot(p.x - a.x - t * dx, p.y - a.y - t * dy))
            i += 1
        }
        return best
    }

    static func pct(_ v: [Double], _ q: Double) -> Double {
        let s = v.sorted(); return s.isEmpty ? .nan : s[min(s.count - 1, Int(q * Double(s.count)))]
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NIB_FIELD_RECORDING"] != nil
                   && ProcessInfo.processInfo.environment["NIB_LIVE_TAIL"] != nil))
    func liveAgainstFinished() throws {
        let env = ProcessInfo.processInfo.environment
        let rec = try JSONDecoder().decode(InkRecording.self, from: Data(contentsOf: URL(fileURLWithPath: env["NIB_FIELD_RECORDING"]!)))
        var tail: [Double] = [], pred: [Double] = [], moved: [Double] = [], lift: [Double] = [], frameMoved: [Double] = []
        var frames = 0
        var tipLag: [Double] = []
        var tipAlong: [Double] = [], straightOnBend = 0
        var stub: [Double] = [], stubAngle: [Double] = [], stubOnCurve: [Double] = [], stubOnCurveAngle: [Double] = []
        for (strokeIndex, s) in rec.strokes.enumerated() where s.tool == "ballPen" && s.touchType == "pencil" {
            let zoom = s.pageScale ?? 1
            let style = StrokeStyle(tool: .ballPen, color: InkColor(r: 0, g: 0, b: 0), width: s.width, stabilization: s.stabilization)
            let mode = env["NIB_PRED_MODE"] ?? "app"
            var tuning = StrokeBuilder.FilterTuning.tunedBallPen(pageWidth: PenStartEndReplayTests.pageWidth(s))
            if mode != "app" { tuning.fillsPrediction = false }
            if env["NIB_TIP_TAIL"] == "r7" { tuning.tipTail = .straight }
            var b = StrokeBuilder(style: style, tuning: tuning)
            let pen = s.events.filter { $0.kind == .sample }.map(\.sample).sorted { $0.t < $1.t }
            /// The pen where it really was at time t (raw samples, linear between them).
            func penAt(_ t: Double) -> (Double, Double)? {
                guard let j = pen.firstIndex(where: { $0.t >= t }) else { return nil }
                if j == 0 { return (pen[0].x, pen[0].y) }
                let a = pen[j - 1], c = pen[j], u = (t - a.t) / max(c.t - a.t, 1e-9)
                return (a.x + (c.x - a.x) * u, a.y + (c.y - a.y) * u)
            }
            var groups: [[InkRecording.Event]] = []
            for e in s.events where e.kind != .hover {
                if let g = groups.last?.first, g.handledAt == e.handledAt { groups[groups.count - 1].append(e) } else { groups.append([e]) }
            }
            var shown: [[StrokePoint]] = []     // per frame: (live without prediction, with prediction)
            var shownPred: [[StrokePoint]] = []
            for g in groups {
                let samples = g.filter { $0.kind == .sample }
                if !samples.isEmpty { b.add(samples.map(\.sample)) }
                let preds = g.filter { $0.kind == .predicted }.map(\.sample)
                if g.contains(where: { $0.phase == "ended" || $0.phase == "cancelled" }) { b.dropPrediction() }
                else if !preds.isEmpty, mode != "none" { b.setPredicted(preds) }
                if let last = samples.last, let real = penAt(last.t + StrokeStyle.defaultPredictionHorizon),
                   !g.contains(where: { $0.phase == "ended" || $0.phase == "cancelled" }) {
                    let tip = b.livePoints(includePrediction: true).last!
                    tipLag.append(hypot(tip.x - real.0, tip.y - real.1) * zoom)
                    // Past (+) or short (-) of the pen along its motion there (its last 4 ms).
                    if let before = penAt(last.t + StrokeStyle.defaultPredictionHorizon - 0.004) {
                        let mx = real.0 - before.0, my = real.1 - before.1, ml = hypot(mx, my)
                        if ml > 1e-6 { tipAlong.append(((tip.x - real.0) * mx + (tip.y - real.1) * my) / ml * zoom) }
                    }
                }
                let committed = b.committedPoints, live = b.livePoints(includePrediction: true)
                shown.append(committed); shownPred.append(Array(live.dropFirst(committed.count)))
            }
            guard let done = b.finish() else { continue }
            if let want = env["NIB_LIVE_FRAMES"], Int(want.split(separator: ":")[0]) == strokeIndex {
                let obj: [String: Any] = ["zoom": zoom, "width": s.width, "final": done.points.map { [$0.x, $0.y] },
                                          "frames": shown.indices.map { ["live": shown[$0].map { [$0.x, $0.y] }, "pred": shownPred[$0].map { [$0.x, $0.y] }] }]
                try JSONSerialization.data(withJSONObject: obj).write(to: URL(fileURLWithPath: String(want.split(separator: ":")[1])))
            }
            let fin = Self.line(done.points, zoom: zoom)
            var prev: [Pt] = []
            for (k, c) in shown.enumerated() where c.count > 1 {
                frames += 1
                let l = Self.line(c, zoom: zoom)
                // Only the part that can still change: the last 30 screen pt of the live line.
                let end = l.last!.arc
                for p in l where p.arc >= end - 30 { tail.append(Self.dist(p, to: fin, near: p.arc)) }
                if let last = c.last, let tipPred = shownPred[k].last {
                    // The stub: the straight piece from the live line's end to the last predicted point, and how far
                    // it points off the line the pen then drew (the finished line over the same length on from the
                    // finished point nearest the live end).
                    let len = hypot(tipPred.x - last.x, tipPred.y - last.y) * zoom
                    if len > 0.2 {
                        stub.append(len)
                        let tip = Pt(x: last.x * zoom, y: last.y * zoom, arc: end)
                        var j = 0, best = Double.infinity
                        for (i, q) in fin.enumerated() where abs(q.arc - end) < 25 {
                            let d = hypot(q.x - tip.x, q.y - tip.y); if d < best { best = d; j = i }
                        }
                        var m = j
                        while m < fin.count - 1, fin[m].arc - fin[j].arc < len { m += 1 }
                        let fx = fin[m].x - fin[j].x, fy = fin[m].y - fin[j].y
                        let sx = (tipPred.x - last.x) * zoom, sy = (tipPred.y - last.y) * zoom
                        if hypot(fx, fy) > 0.2 {
                            let a = abs(atan2(sx * fy - sy * fx, sx * fx + sy * fy)) * 180 / .pi
                            stubAngle.append(a)
                            // The line turned within the stub's length: the stub is a straight bit on a curve.
                            var turn = 0.0
                            if m - j >= 2 {
                                for i in (j + 1)..<m {
                                    let ax = fin[i].x - fin[i - 1].x, ay = fin[i].y - fin[i - 1].y
                                    let bx = fin[i + 1].x - fin[i].x, by = fin[i + 1].y - fin[i].y
                                    turn += abs(atan2(ax * by - ay * bx, ax * bx + ay * by))
                                }
                            }
                            if turn * 180 / .pi >= 15 {
                                stubOnCurve.append(len); stubOnCurveAngle.append(a)
                                // A straight bit: over 3 pt and turning under 5 degrees itself.
                                let tl = [last] + shownPred[k]
                                var own = 0.0
                                if tl.count >= 3 {
                                    for i in 1..<(tl.count - 1) {
                                        let ax = tl[i].x - tl[i - 1].x, ay = tl[i].y - tl[i - 1].y
                                        let bx = tl[i + 1].x - tl[i].x, by = tl[i + 1].y - tl[i].y
                                        own += abs(atan2(ax * by - ay * bx, ax * bx + ay * by))
                                    }
                                }
                                if len > 3, own * 180 / .pi < 5 { straightOnBend += 1 }
                            }
                        }
                    }
                }
                if let last = c.last, !shownPred[k].isEmpty {
                    var arc = end, q = last
                    for p in shownPred[k] {
                        arc += hypot(p.x - q.x, p.y - q.y) * zoom; q = p
                        pred.append(Self.dist(Pt(x: p.x * zoom, y: p.y * zoom, arc: arc), to: fin, near: arc))
                    }
                }
                var worst = 0.0
                for p in prev where p.arc >= (prev.last?.arc ?? 0) - 30 {
                    let d = Self.dist(p, to: l, near: p.arc); moved.append(d); worst = max(worst, d)
                }
                if !prev.isEmpty { frameMoved.append(worst) }
                prev = l
            }
            if let c = shown.last {
                let l = Self.line(c, zoom: zoom)
                lift.append(l.map { Self.dist($0, to: fin, near: $0.arc) }.max() ?? 0)
            }
        }
        func f(_ v: [Double]) -> String { String(format: "p50 %.2f p90 %.2f p99 %.2f max %.2f", Self.pct(v, 0.5), Self.pct(v, 0.9), Self.pct(v, 0.99), v.max() ?? .nan) }
        print("LIVE frames \(frames); tail to finished \(f(tail)); prediction to finished \(f(pred)); shown ink moved \(f(moved)); per frame worst move \(f(frameMoved)); frames moving 0.5 pt or more \(frameMoved.filter { $0 >= 0.5 }.count); at the lift \(f(lift)); shown tip to the pen 4.2 ms later \(f(tipLag)); predicted points off the line by 2 pt or more \(pred.filter { $0 >= 2 }.count); stub (frames with one, \(stub.count)) length \(f(stub)), off the line \(f(stubAngle)) deg; where the line turned 15 deg or more within it (\(stubOnCurve.count) frames) length \(f(stubOnCurve)), off \(f(stubOnCurveAngle)) deg; tip past (+) or short (-) of the pen \(f(tipAlong)) p10 \(String(format: "%.2f", Self.pct(tipAlong, 0.1))); straight bits over 3 pt on bends \(straightOnBend)")
    }
}
