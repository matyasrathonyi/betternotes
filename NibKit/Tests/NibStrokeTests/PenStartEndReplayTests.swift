import Foundation
import Testing
import NibStroke

/// Pen starts and ends: replays a field recording's fountain and
/// brush Pencil strokes through the builder as the app feeds it (each event's coalesced samples, its predicted
/// touches, and UIKit's late updates when they were handled) and measures the starts and ends. Runs only with
/// NIB_FIELD_RECORDING=<recording.nibinkrec.json>; prints counts and percentiles, never strokes.
///
/// Per stroke (screen points are page points times the stroke's zoom):
/// - start: the finished stroke's first radius, and its radius 2 and 6 screen pt in, over the body (the median
///   radius between 25% and 75% of the length);
/// - end shift: how far the finished end is from where the same stroke ends with the prediction anchored on the
///   line (the filtered point); end to pen: from the finished end to the last real sample;
/// - lift knob: the lift sample's own radius over the sample before it (before the end taper), and the finished
///   tip's radius over the finished point before it;
/// - notches: neighbouring accepted samples whose radii differ 1.3 times or more while their forces differ under
///   10% (the lift sample left out).
@Suite struct PenStartEndReplayTests {
    struct Metrics {
        var pen: String
        var start = 0.0, at2 = 0.0, at6 = 0.0
        var endShift = 0.0, endToPen = 0.0
        var liftKnob = 0.0, tipOverPrev = 0.0
        var notches = 0
    }

    /// The page the stroke was on, from its zoom (the recorded session: a 595.2 pt PDF at zoom 2.03, a 455 pt
    /// notebook page at 2.66 and 5.39). The width model's lengths scale with the page width, as the app passes it.
    static func pageWidth(_ s: InkRecording.Stroke) -> Double { (s.pageScale ?? 1) < 2.3 ? 595.2 : 455 }

    static func setup(_ s: InkRecording.Stroke) -> (StrokeStyle, StrokeBuilder.FilterTuning)? {
        let color = InkColor(r: 0, g: 0, b: 0)
        let w = pageWidth(s)
        switch s.tool {
        case "fountainPen":
            return (StrokeStyle(tool: .fountainPen, color: color, width: s.width, stabilization: s.stabilization,
                                feel: InkFeel(tipFlatness: 1.0 / 3)), .tunedFountainPen(pageWidth: w))
        case "brushPen":
            return (StrokeStyle(tool: .brushPen, color: color, width: s.width, stabilization: s.stabilization),
                    .tunedBrushPen(pageWidth: w, screenScale: s.pageScale))
        default: return nil
        }
    }

    /// The app's feed: events grouped by when they were handled; samples, then predicted touches, updates as they
    /// came. Returns the finished stroke and the builder at the lift.
    static func replay(_ s: InkRecording.Stroke, style: StrokeStyle, tuning: StrokeBuilder.FilterTuning, updates: Bool = true)
        -> (points: [StrokePoint], builder: StrokeBuilder, lastRaw: InkSample?) {
        var b = StrokeBuilder(style: style, tuning: tuning)
        var groups: [[InkRecording.Event]] = []
        for e in s.events where e.kind != .hover {
            if let g = groups.last?.first, g.handledAt == e.handledAt { groups[groups.count - 1].append(e) } else { groups.append([e]) }
        }
        var lastRaw: InkSample?
        for g in groups {
            for e in g where updates && e.kind == .update {
                if let i = e.estimationIndex { b.update(estimationIndex: i, force: e.force, altitude: e.altitude, azimuth: e.azimuth) }
            }
            let samples = g.filter { $0.kind == .sample }
            if !samples.isEmpty {
                b.add(samples.map(\.sample), estimationIndex: samples.map(\.estimationIndex))
                lastRaw = samples.last!.sample
            }
            let ended = g.contains { $0.phase == "ended" || $0.phase == "cancelled" }
            let preds = g.filter { $0.kind == .predicted }.map(\.sample)
            if ended { b.dropPrediction() } else if !preds.isEmpty { b.setPredicted(preds) }
        }
        return (b.finish()?.points ?? [], b, lastRaw)
    }

    static func metrics(_ s: InkRecording.Stroke) -> Metrics? {
        guard s.touchType == "pencil", let (style, tuning) = setup(s) else { return nil }
        let z = s.pageScale ?? 1
        let (pts, b, lastRaw) = replay(s, style: style, tuning: tuning)
        guard pts.count > 4, let lastRaw else { return nil }
        var arc = [0.0]
        for k in pts.indices.dropFirst() { arc.append(arc[k - 1] + hypot(pts[k].x - pts[k - 1].x, pts[k].y - pts[k - 1].y)) }
        let length = arc.last!
        guard length * z > 20 else { return nil }
        let mid = pts.indices.filter { arc[$0] >= 0.25 * length && arc[$0] <= 0.75 * length }.map { pts[$0].r }.sorted()
        guard !mid.isEmpty else { return nil }
        let body = mid[mid.count / 2]
        func r(at screen: Double) -> Double {
            let k = arc.firstIndex { $0 * z >= screen } ?? pts.count - 1
            return pts[k].r / body
        }
        var m = Metrics(pen: s.tool)
        m.start = pts[0].r / body; m.at2 = r(at: 2); m.at6 = r(at: 6)
        var lineTuning = tuning
        lineTuning.predictionAnchor = .line
        let line = replay(s, style: style, tuning: lineTuning).points
        if let a = pts.last, let e = line.last { m.endShift = hypot(a.x - e.x, a.y - e.y) * z }
        m.endToPen = hypot(pts.last!.x - lastRaw.x, pts.last!.y - lastRaw.y) * z
        m.tipOverPrev = pts[pts.count - 1].r / max(pts[pts.count - 2].r, 1e-9)
        let acc = b.acceptedPoints
        if acc.count >= 2 { m.liftKnob = acc[acc.count - 1].r / max(acc[acc.count - 2].r, 1e-9) }
        for k in acc.indices.dropFirst() where k < acc.count - 1 {
            let a = acc[k - 1], c = acc[k]
            let ratio = max(a.r, c.r) / max(min(a.r, c.r), 1e-9)
            let df = abs(a.force - c.force) / max(max(a.force, c.force), 1e-9)
            if ratio >= 1.3, df < 0.1 { m.notches += 1 }
        }
        return m
    }

    static func q(_ v: [Double], _ p: Double) -> Double {
        let s = v.sorted(); return s.isEmpty ? .nan : s[min(Int(Double(s.count - 1) * p + 0.5), s.count - 1)]
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NIB_FIELD_RECORDING"] != nil))
    func startsAndEnds() throws {
        let url = URL(fileURLWithPath: ProcessInfo.processInfo.environment["NIB_FIELD_RECORDING"]!)
        let rec = try JSONDecoder().decode(InkRecording.self, from: Data(contentsOf: url))
        for pen in ["fountainPen", "brushPen"] {
            for (name, page) in [("PDF", true), ("plain", false)] {
                let strokes = rec.strokes.filter { $0.touchType == "pencil" && $0.tool == pen && ((($0.pageScale ?? 1) < 2.3) == page) }
                let m = strokes.compactMap(Self.metrics)
                guard !m.isEmpty else { continue }
                func f(_ v: [Double]) -> String { String(format: "%.2f / %.2f / %.2f", Self.q(v, 0.1), Self.q(v, 0.5), Self.q(v, 1)) }
                print("PENS \(pen) \(name) \(m.count) strokes (p10 / p50 / max):"
                      + " start \(f(m.map(\.start))); at 2 pt \(f(m.map(\.at2))); at 6 pt \(f(m.map(\.at6)));"
                      + " end shift \(f(m.map(\.endShift))) pt; end to pen \(f(m.map(\.endToPen))) pt;"
                      + " lift knob \(f(m.map(\.liftKnob))); tip over prev \(f(m.map(\.tipOverPrev)));"
                      + " notches \(m.map(\.notches).reduce(0, +)) in \(m.filter { $0.notches > 0 }.count) strokes")
            }
        }
    }

    /// The fountain's speed lag in time (seconds): notches and how much
    /// the body width still varies (max over min radius between 10% and 90% of the length, p50).
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NIB_FIELD_RECORDING"] != nil
                   && ProcessInfo.processInfo.environment["NIB_SPEED_LAG_SWEEP"] != nil))
    func fountainSpeedLagSweep() throws {
        let url = URL(fileURLWithPath: ProcessInfo.processInfo.environment["NIB_FIELD_RECORDING"]!)
        let rec = try JSONDecoder().decode(InkRecording.self, from: Data(contentsOf: url))
        let strokes = rec.strokes.filter { $0.touchType == "pencil" && $0.tool == "fountainPen" }
        for lag in [0.0, 0.005, 0.010, 0.015, 0.020, 0.030] {
            var notches = 0, with = 0
            var spread: [Double] = []
            for s in strokes {
                guard var (style, tuning) = Self.setup(s) else { continue }
                var w = PressurePen.fountain.width
                w.speedLagTime = lag
                tuning.slotPenWidth = w
                style.feel = InkFeel(tipFlatness: 1.0 / 3)
                let (pts, b, _) = Self.replay(s, style: style, tuning: tuning)
                let acc = b.acceptedPoints
                var n = 0
                for k in acc.indices.dropFirst() where k < acc.count - 1 {
                    let a = acc[k - 1], c = acc[k]
                    let ratio = max(a.r, c.r) / max(min(a.r, c.r), 1e-9)
                    if ratio >= 1.3, abs(a.force - c.force) / max(max(a.force, c.force), 1e-9) < 0.1 {
                        n += 1
                    }
                }
                notches += n; if n > 0 { with += 1 }
                let lo = pts.count / 10, hi = pts.count * 9 / 10
                if hi > lo + 2 {
                    let rs = pts[lo..<hi].map(\.r)
                    spread.append(rs.max()! / max(rs.min()!, 1e-9))
                }
            }
            print(String(format: "LAG %.3f s: notches %d in %d strokes, body max/min p50 %.2f p90 %.2f", lag, notches, with,
                         Self.q(spread, 0.5), Self.q(spread, 0.9)))
        }
    }

    /// Each item of the change switched off alone (NIB_ABLATION=1): the late force (updates not fed), the steady
    /// start (off: 0.65 over 5 units from 0.9 of the first force), and the speed lag (each step's own speed).
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NIB_FIELD_RECORDING"] != nil
                   && ProcessInfo.processInfo.environment["NIB_ABLATION"] != nil))
    func ablation() throws {
        let url = URL(fileURLWithPath: ProcessInfo.processInfo.environment["NIB_FIELD_RECORDING"]!)
        let rec = try JSONDecoder().decode(InkRecording.self, from: Data(contentsOf: url))
        for pen in ["fountainPen", "brushPen"] {
            let strokes = rec.strokes.filter { $0.touchType == "pencil" && $0.tool == pen }
            for variant in ["all", "no late force", "web start", "no speed lag"] {
                var starts: [Double] = [], at6: [Double] = [], notches = 0
                for s in strokes {
                    guard var (style, tuning) = Self.setup(s) else { continue }
                    var w = (pen == "fountainPen" ? PressurePen.fountain : PressurePen.brush).width
                    if variant == "web start", pen == "fountainPen" { w.startWidth = 0.65; w.startPressure = 0.9 }
                    if variant == "no speed lag" { w.speedLagTime = 0 }
                    tuning.slotPenWidth = w
                    if pen == "fountainPen" { style.feel = InkFeel(tipFlatness: 1.0 / 3) }
                    let (pts, b, _) = Self.replay(s, style: style, tuning: tuning, updates: variant != "no late force")
                    guard pts.count > 4 else { continue }
                    var arc = [0.0]
                    for k in pts.indices.dropFirst() { arc.append(arc[k - 1] + hypot(pts[k].x - pts[k - 1].x, pts[k].y - pts[k - 1].y)) }
                    let z = s.pageScale ?? 1, length = arc.last!
                    guard length * z > 20 else { continue }
                    let mid = pts.indices.filter { arc[$0] >= 0.25 * length && arc[$0] <= 0.75 * length }.map { pts[$0].r }.sorted()
                    guard !mid.isEmpty else { continue }
                    let body = mid[mid.count / 2]
                    starts.append(pts[0].r / body)
                    at6.append(pts[arc.firstIndex { $0 * z >= 6 } ?? pts.count - 1].r / body)
                    let acc = b.acceptedPoints
                    for k in acc.indices.dropFirst() where k < acc.count - 1 {
                        let a = acc[k - 1], c = acc[k]
                        if max(a.r, c.r) / max(min(a.r, c.r), 1e-9) >= 1.3,
                           abs(a.force - c.force) / max(max(a.force, c.force), 1e-9) < 0.1 { notches += 1 }
                    }
                }
                print(String(format: "ABL %@ %@: %d strokes, start p10 %.2f p50 %.2f, at 6 pt p50 %.2f, notches %d", pen, variant,
                             starts.count, Self.q(starts, 0.1), Self.q(starts, 0.5), Self.q(at6, 0.5), notches))
            }
        }
    }
}
