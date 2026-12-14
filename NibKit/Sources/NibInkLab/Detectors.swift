import Foundation
import CoreGraphics
import NibStroke

/// One detector's verdict on one run.
public struct DetectorResult: Sendable, Codable {
    public enum Verdict: String, Sendable, Codable { case pass, fail, skip }
    public var id: String
    public var name: String
    public var verdict: Verdict
    /// What it judged by (ledger in commit order, presentedTime, ring frames, reference render).
    public var basis: String
    public var findings: [String]
    public var count: Int
    /// Evidence files written next to the report (relative names).
    public var evidence: [String] = []
    /// How much it judged of what was there to judge (units in `unit`): a detector that judged part of
    /// the run (frames the ring skipped, presents without a presented time) says so instead of passing
    /// silently. nil when it had nothing to count.
    public var judged: Int?
    public var total: Int?
    public var unit: String?

    /// `judged/total unit`, or an empty string.
    public var coverage: String {
        guard let judged, let total else { return "" }
        return "\(judged)/\(total)" + (unit.map { " " + $0 } ?? "")
    }
    /// Judged less than all of it.
    public var partial: Bool { (judged ?? 0) < (total ?? 0) }
}

/// The ink detectors. Each reads an `InkRun` (ledger plus frame dump) and
/// says pass, fail (with the worst findings) or skip (the evidence it needs is not in the run).
public struct Detectors {
    public var t: InkThresholds
    public var evidenceDirectory: URL?
    public init(thresholds: InkThresholds = .standard, evidenceDirectory: URL? = nil) {
        t = thresholds; self.evidenceDirectory = evidenceDirectory
    }

    public static let all: [(id: String, name: String)] = [
        ("D1", "gap: stroke missing for a frame"), ("D2", "double draw"), ("D3", "pop at lift"),
        ("D4", "shift at handoff"), ("D5", "flicker while writing"), ("D6", "stale wet content"),
        ("D7", "blur during zoom, pop at settle"), ("D8", "blank frame"), ("D9", "tile seams"),
        ("D10", "misregistration"), ("D11", "frame pacing"), ("D12", "latency"), ("D13", "idle presents"),
        ("D14", "never shown"), ("D15", "camera continuity"),
    ]

    public func run(_ r: InkRun) -> [DetectorResult] {
        let hand = d3d4(r)
        return [d1(r), d2(r), hand.0, hand.1, d5(r), d6(r), d7(r), d8(r), d9(r), d10(r), d11(r), d12(r), d13(r), d14(r), d15(r)]
    }

    private func result(_ id: String, _ verdict: DetectorResult.Verdict, _ basis: String, _ findings: [String], count: Int? = nil,
                        evidence: [String] = [], judged: Int? = nil, of total: Int? = nil, unit: String? = nil) -> DetectorResult {
        let name = Self.all.first { $0.id == id }?.name ?? id
        return DetectorResult(id: id, name: name, verdict: verdict, basis: basis, findings: Array(findings.prefix(12)),
                              count: count ?? findings.count, evidence: evidence, judged: judged, total: total, unit: unit)
    }

    /// Ink presents of the run that have no ring frame, when the ring dumped frames at all (the ring skips
    /// captures while its writer is busy, InkDrawableRing `skipped`; the ledger does not carry that count, so
    /// it shows here as presents without a frame).
    func presentsWithoutFrames(_ r: InkRun) -> (missing: Int, presents: Int) {
        guard let frames = r.frames, frames.count > 0 else { return (0, 0) }
        var n = 0, missing = 0
        for (key, p) in r.presents where r.isInk(key.layer) && !p.strokes.isEmpty {
            n += 1
            if frames.entries[key] == nil { missing += 1 }
        }
        return (missing, n)
    }

    private func fmt(_ v: Double) -> String { String(format: "%.3f", v) }

    // MARK: D1 gap and D2 double (ledger, commit order; presentedTime on the device)

    /// Visible strokes per commit: a stroke that some layer showed, then none (while a finished layer of
    /// its page is attached and the camera looks at it), then again, had a gap.
    public func d1(_ r: InkRun) -> DetectorResult {
        var findings: [String] = []
        var seen = Set<UInt64>()
        var missing: [UInt64: (since: Double, commits: Int)] = [:]
        var gaps = 0
        var worst = 0.0
        var commits = 0, judged = 0
        r.walk { c, state, cameras in
            var count: [UInt64: Int] = [:]
            var pages = Set<UInt64>()
            for (l, s) in state where s.attached && r.isInk(l) {
                for id in s.ids { count[id, default: 0] += 1 }
                if s.page != 0 { pages.insert(s.page) }
            }
            commits += 1
            if !count.isEmpty || !seen.isEmpty { judged += 1 }
            for id in count.keys { seen.insert(id) }
            for id in seen where count[id] == nil {
                guard missing[id] == nil else { missing[id]!.commits += 1; continue }
                let b = r.strokeBounds[id]
                // Only where the page is drawn and the camera looks at the stroke.
                if let b, b.page != 0, !pages.contains(b.page) { continue }
                if b == nil || b?.page == 0, pages.isEmpty { continue }
                if let b, let cam = cameras[b.page], !cam.visible.isNull, !cam.visible.intersects(b.bounds) { continue }
                missing[id] = (c.time, 1)
            }
            for (id, m) in missing where count[id] != nil {
                let d = c.time - m.since
                missing[id] = nil
                guard d > t.gapSeconds || m.commits >= 1 else { continue }
                gaps += 1
                worst = max(worst, d)
                if findings.count < 40 {
                    findings.append("stroke \(String(id, radix: 16).suffix(6)) missing \(fmt(d * 1000)) ms (\(m.commits) commits) from t=\(fmt(m.since))")
                }
            }
        }
        // Device: a frame that takes over strokes another layer dropped in the same commit (a handoff
        // between layers) must reach the screen with that commit: late or never (presentedTime 0) is a gap.
        var late = 0
        if !r.presentedTimes.isEmpty {
            let period = 1 / max(r.maxFPS, 1)
            var prevIDs: [UInt32: Set<UInt64>] = [:]
            r.walk { c, state, _ in
                defer { for (l, st) in state where r.isInk(l) { prevIDs[l] = st.attached ? Set(st.ids) : [] } }
                var dropped = Set<UInt64>()
                for (l, st) in state where r.isInk(l) {
                    dropped.formUnion((prevIDs[l] ?? []).subtracting(st.attached ? Set(st.ids) : []))
                }
                guard !dropped.isEmpty else { return }
                let clocks = c.presents.filter { r.kind($0.layer) == .clock }
                let tc = clocks.compactMap { r.presentedTimes[InkRun.Key(layer: $0.layer, value: $0.content)] }.filter { $0 > 0 }.min()
                for f in c.presents where r.isInk(f.layer) {
                    let took = Set(f.strokes.map(r.resolve)).subtracting(prevIDs[f.layer] ?? []).intersection(dropped)
                    guard !took.isEmpty, let tf = r.presentedTimes[InkRun.Key(layer: f.layer, value: f.content)] else { continue }
                    if tf == 0 {
                        late += 1
                        findings.append("frame \(f.layer)/\(f.content) (\(r.kind(f.layer))) never reached the screen; the \(took.count) strokes it took over left another layer at t=\(fmt(c.time))")
                    } else if let tc, tf - tc > t.lateFinishedFrames * period {
                        late += 1
                        findings.append("frame \(f.layer)/\(f.content) (\(r.kind(f.layer))) on screen \(fmt((tf - tc) * 1000)) ms after its transaction (the other copy already gone)")
                    }
                }
            }
        }
        let basis = r.presentedTimes.isEmpty ? "ledger, commit order" : "ledger, commit order and presentedTime"
        if gaps + late > 0 {
            findings.insert("\(gaps) gaps (worst \(fmt(worst * 1000)) ms), \(late) late or unshown handoff frames", at: 0)
        }
        return result("D1", gaps + late > 0 ? .fail : (seen.isEmpty ? .skip : .pass), basis, findings, count: gaps + late,
                      judged: judged, of: commits, unit: "commits")
    }

    public func d2(_ r: InkRun) -> DetectorResult {
        var findings: [String] = []
        var doubled = Set<UInt64>()
        var events = 0
        var seen = false
        var commits = 0, judged = 0
        r.walk { c, state, _ in
            commits += 1
            var count: [UInt64: Int] = [:]
            for (_, s) in state where s.attached && s.kind != .clock && s.kind != .pencilKit {
                // The core's one layer draws every stroke once, so a repeat in its list is a double draw;
                // other layers may list a stroke once per tile, so they count once.
                if s.kind == .surface {
                    for id in s.ids { count[id, default: 0] += 1 }
                } else {
                    for id in Set(s.ids) { count[id, default: 0] += 1 }
                }
            }
            if !count.isEmpty { seen = true; judged += 1 }
            let now = Set(count.filter { $0.value >= 2 }.keys)
            for id in now.subtracting(doubled) {
                events += 1
                if findings.count < 40 { findings.append("stroke \(String(id, radix: 16).suffix(6)) shown by \(count[id]!) layers at t=\(fmt(c.time))") }
            }
            doubled = now
        }
        // D2's self-test (`-inkInjectDefect double`) writes the stroke twice into the ledger's list; it proves
        // this rule, not that a real second draw reaches the ledger.
        return result("D2", events > 0 ? .fail : (seen ? .pass : .skip), "ledger, commit order", findings, count: events,
                      judged: judged, of: commits, unit: "commits")
    }

    /// At most `n` items, evenly spaced from first to last (all of them when there are no more than `n`).
    static func evenlySpaced<T>(_ items: [T], _ n: Int) -> [T] {
        guard items.count > n, n > 0 else { return items }
        if n == 1 { return [items[0]] }
        return (0..<n).map { items[Int((Double($0) * Double(items.count - 1) / Double(n - 1)).rounded())] }
    }

    // MARK: D3 pop and D4 shift at the handoff (frames)

    public func d3d4(_ r: InkRun) -> (DetectorResult, DetectorResult) {
        var pops: [String] = [], shifts: [String] = []
        var judged = 0, handoffs = 0
        var prev: [UInt32: InkRun.LayerState] = [:]
        r.walk { c, state, _ in
            defer { prev = state }
            // A handoff: a live serial that an attached layer showed before this commit and none shows
            // now, while some attached layer shows its finished id now (any layers, the same one too).
            var liveBefore = Set<UInt64>(), liveNow = Set<UInt64>()
            for (l, s) in prev where s.attached && r.isInk(l) { liveBefore.formUnion(s.rawIDs.filter(LedgerIDs.isLive)) }
            for (l, s) in state where s.attached && r.isInk(l) { liveNow.formUnion(s.rawIDs.filter(LedgerIDs.isLive)) }
            for live in liveBefore.subtracting(liveNow) {
                let id = r.resolve(live)
                guard id != live,
                      let owner = state.first(where: { $0.value.attached && r.isInk($0.key) && $0.value.rawIDs.contains(id) }) else { continue }
                handoffs += 1
                guard let b = r.strokeBounds[id]?.bounds, !b.isNull, b.width.isFinite, b.height.isFinite,
                      let g = r.geometry(owner.key, owner.value.content) else { continue }
                    let density = g.pixelsPerPoint
                    let box = b.insetBy(dx: -2 / density, dy: -2 / density)
                    // Every attached ink layer's frame before and after, over the stroke's box. The layers
                    // that held the stroke must have frames; others count when they have one.
                    func layers(_ st: [UInt32: InkRun.LayerState], must: Set<UInt64>) -> [(UInt32, UInt64)]? {
                        var out: [(UInt32, UInt64)] = []
                        for (l, s) in st where s.attached && r.isInk(l) && !s.ids.isEmpty {
                            let has = r.frames?.entries[InkRun.Key(layer: l, value: s.content)] != nil
                            if !s.rawIDs.filter({ must.contains($0) }).isEmpty, !has { return nil }
                            if has { out.append((l, s.content)) }
                        }
                        return out
                    }
                    // The lift's own samples often come with the lift: the live frame that draws them and the
                    // finished frame are presented in the same commit, so the last committed live frame lacks
                    // them and the stroke's growth would read as a pop (r3, simulator baseline: 0 of 0 pixels
                    // differ between those two frames). The live frame of this commit, when there is one, is
                    // the before frame: the same samples.
                    var before = prev
                    for p in c.presents where p.strokes.contains(live) {
                        guard var s = prev[p.layer] ?? state[p.layer] else { continue }
                        s.content = p.content
                        s.rawIDs = p.strokes
                        s.ids = p.strokes.map(r.resolve)
                        s.placement = p.placement
                        before[p.layer] = s
                    }
                    guard let beforeLayers = layers(before, must: [live, id]), let afterLayers = layers(state, must: [id]),
                          let a = r.composite(beforeLayers, box: box, density: density),
                          let z = r.composite(afterLayers, box: box, density: density) else { continue }
                    judged += 1
                    var maxD: Float = 0, sum: Float = 0, changed = 0
                    var ca = (x: 0.0, y: 0.0, w: 0.0), cz = (x: 0.0, y: 0.0, w: 0.0)
                    for y in 0..<a.height {
                        for x in 0..<a.width {
                            let i = y * a.width + x
                            let d = abs(a.alpha[i] - z.alpha[i])
                            maxD = max(maxD, d); sum += d
                            if d > 8 / 255 { changed += 1 }
                            ca.x += Double(x) * Double(a.alpha[i]); ca.y += Double(y) * Double(a.alpha[i]); ca.w += Double(a.alpha[i])
                            cz.x += Double(x) * Double(z.alpha[i]); cz.y += Double(y) * Double(z.alpha[i]); cz.w += Double(z.alpha[i])
                        }
                    }
                    let n = Float(a.width * a.height)
                    let mean = Double(sum / max(n, 1)), share = Double(changed) / Double(max(n, 1))
                    if Double(maxD) > t.popMaxDelta && (mean > t.popMeanDelta || share > t.popChangedShare) {
                        pops.append("stroke \(String(id, radix: 16).suffix(6)) at t=\(fmt(c.time)): max \(fmt(Double(maxD))) mean \(fmt(mean)) changed \(fmt(share * 100))%")
                        if pops.count <= 3, let dir = evidenceDirectory {
                            ReferenceRenderer.png(a, to: dir.appending(path: "D3-\(pops.count)-before.png"))
                            ReferenceRenderer.png(z, to: dir.appending(path: "D3-\(pops.count)-after.png"))
                        }
                    }
                    if ca.w > 1, cz.w > 1 {
                        let dx = cz.x / cz.w - ca.x / ca.w, dy = cz.y / cz.w - ca.y / ca.w
                        let d = hypot(dx, dy)
                        if d > t.shiftPixels {
                            shifts.append("stroke \(String(id, radix: 16).suffix(6)) at t=\(fmt(c.time)): centroid moved \(fmt(dx)), \(fmt(dy)) px")
                        }
                    }
            }
        }
        let basis = "ring frames of every ink layer composited before and after each live-to-finished handoff (CPU-rendered layers are an approximation)"
        if judged == 0 {
            let why = (r.frames?.count ?? 0) == 0 ? "needs ring frames (-inkRingDumpAll)" : basis + "; no handoff with frames"
            return (result("D3", .skip, why, [], judged: 0, of: handoffs, unit: "handoffs"),
                    result("D4", .skip, why, [], judged: 0, of: handoffs, unit: "handoffs"))
        }
        let ev = pops.isEmpty ? [] : (1...min(3, pops.count)).flatMap { ["D3-\($0)-before.png", "D3-\($0)-after.png"] }
        return (result("D3", pops.isEmpty ? .pass : .fail, basis, pops, evidence: ev, judged: judged, of: handoffs, unit: "handoffs"),
                result("D4", shifts.isEmpty ? .pass : .fail, basis, shifts, judged: judged, of: handoffs, unit: "handoffs"))
    }

    // MARK: D5 flicker while writing (frames)

    public func d5(_ r: InkRun) -> DetectorResult {
        // Live frames of the run (the total) and those with a ring frame (judged in triples).
        var liveFrames = 0
        for rec in r.records { if case .present(let p) = rec.record, r.isInk(p.layer), r.showsLive(p) { liveFrames += 1 } }
        guard let frames = r.frames, frames.count > 0 else { return result("D5", .skip, "needs ring frames", [], judged: 0, of: liveFrames, unit: "live frames") }
        var findings: [String] = []
        var judged = 0
        var judgedFrames = Set<InkRun.Key>()
        // Per layer: the frames that show a live stroke, in order, three at a time.
        var seqs: [UInt32: [(UInt64, Double)]] = [:]
        for rec in r.records {
            if case .present(let p) = rec.record, r.isInk(p.layer), r.showsLive(p),
               frames.entries[InkRun.Key(layer: p.layer, value: p.content)] != nil {
                seqs[p.layer, default: []].append((p.content, rec.time))
            }
        }
        for (l, s) in seqs where s.count >= 3 {
            for i in 1..<(s.count - 1) {
                // Only frames close in time (one stroke's frames, not frames across a pause).
                guard s[i + 1].1 - s[i - 1].1 < 0.2 else { continue }
                // The three frames in page space over the union of what they cover.
                let gs = [s[i - 1].0, s[i].0, s[i + 1].0].compactMap { c -> (CGRect, Double)? in
                    guard let e = frames.entries[InkRun.Key(layer: l, value: c)], let g = r.geometry(l, c) else { return nil }
                    return (CGRect(x: g.origin.x, y: g.origin.y, width: Double(e.width) / g.pixelsPerPoint,
                                   height: Double(e.height) / g.pixelsPerPoint), g.pixelsPerPoint)
                }
                guard gs.count == 3 else { continue }
                let box = gs.dropFirst().reduce(gs[0].0) { $0.union($1.0) }
                let density = gs[0].1
                guard let a = r.composite([(l, s[i - 1].0)], box: box, density: density),
                      let b = r.composite([(l, s[i].0)], box: box, density: density),
                      let c = r.composite([(l, s[i + 1].0)], box: box, density: density) else { continue }
                judged += 1
                for k in [s[i - 1].0, s[i].0, s[i + 1].0] { judgedFrames.insert(InkRun.Key(layer: l, value: k)) }
                var flash = 0
                for k in 0..<a.alpha.count where abs(b.alpha[k] - a.alpha[k]) > 0.3 && abs(c.alpha[k] - a.alpha[k]) < 0.1 { flash += 1 }
                if flash > t.flashPixels {
                    findings.append("live frame \(l)/\(s[i].0) at t=\(fmt(s[i].1)): \(flash) pixels flash for one frame")
                }
            }
        }
        if judged == 0 { return result("D5", .skip, "no three consecutive ring frames showing a live stroke", [], judged: 0, of: liveFrames, unit: "live frames") }
        return result("D5", findings.isEmpty ? .pass : .fail, "ring frames that show a live stroke, A-B-A over three frames (\(judged) triples)", findings,
                      judged: judgedFrames.count, of: liveFrames, unit: "live frames")
    }

    // MARK: D6 stale wet content (ledger)

    public func d6(_ r: InkRun) -> DetectorResult {
        var left: [UInt32: Set<UInt64>] = [:]
        var last: [UInt32: Set<UInt64>] = [:]
        var findings: [String] = []
        var seen = false
        var inkPresents = 0
        for rec in r.records {
            guard case .present(let p) = rec.record, r.isInk(p.layer) else { continue }
            inkPresents += 1
            let ids = Set(p.strokes.filter(LedgerIDs.isLive))
            if !ids.isEmpty { seen = true }
            let back = ids.intersection(left[p.layer] ?? [])
            for id in back { findings.append("live stroke \(String(id, radix: 16).suffix(6)) back in layer \(p.layer) at t=\(fmt(rec.time)) after it had left") }
            left[p.layer, default: []].subtract(back)
            left[p.layer, default: []].formUnion((last[p.layer] ?? []).subtracting(ids))
            last[p.layer] = ids
        }
        return result("D6", findings.isEmpty ? (seen ? .pass : .skip) : .fail,
                      seen ? "ledger: live serials per layer (one that left must not come back)" : "no present showed a live stroke", findings,
                      judged: inkPresents, of: inkPresents, unit: "ink presents")
    }

    // MARK: D7 blur and pop around zooms (ledger)

    /// Edge width of a finished frame = the ink edge's 10-90% ramp in device pixels times how much the
    /// frame is magnified (screen pixels per page point over the frame's pixels per page point).
    /// On the device the frame judged is the layer's last one that reached the screen (presentedTime > 0;
    /// a pinch whose frames never showed left the pre-pinch frame on screen, stretched,
    /// while every committed frame was sharp). A frame without a presented record counts as shown.
    public func d7(_ r: InkRun) -> DetectorResult {
        let base = edgeRamp()
        var findings: [String] = []
        var lastGesture = -100.0
        var prevEdge: [UInt64: Double] = [:]
        var during = 0.0, settled = 0.0, pop = 0.0
        var gi = 0
        // An instant zoom (keyboard, debug pinch) is ledgered as a jump; one that changes the page's scale is a zoom
        // step here (r4-r3-hl: the debug pinch's instant zoom and its snap's first frame share a transaction, the
        // record says jump, and that frame was judged as settled).
        var lastScale: [UInt64: Double] = [:]
        let camRecs = r.records.compactMap { x -> (Double, Camera, Gesture)? in
            guard case .camera(let c, var g) = x.record else { return nil }
            if g == .jump, let s = lastScale[c.page], s > 0, abs(c.scale / s - 1) > 0.005 { g = .zoomAnimation }
            lastScale[c.page] = c.scale
            return (x.time, c, g)
        }
        let zoomed = camRecs.contains { [.pinch, .zoomAnimation, .bake].contains($0.2) }
        var judged = 0, total = 0
        let glass = r.hasGlassTimes
        var shownDensity: [UInt32: Double] = [:]
        r.walk { c, state, cameras in
            while gi < camRecs.count, camRecs[gi].0 <= c.time {
                if [.pinch, .zoomAnimation, .bake].contains(camRecs[gi].2) { lastGesture = camRecs[gi].0 }
                gi += 1
            }
            if glass {
                for p in c.presents where r.isInk(p.layer) && p.placement.pixelsPerPoint > 0 {
                    if (r.presentedTimes[InkRun.Key(layer: p.layer, value: p.content)] ?? -1) != 0 {
                        shownDensity[p.layer] = p.placement.pixelsPerPoint
                    }
                }
            }
            for (l, s) in state where r.isInk(l) && s.attached && !s.ids.isEmpty {
                total += 1
                let density = glass ? (shownDensity[l] ?? s.placement.pixelsPerPoint) : s.placement.pixelsPerPoint
                guard density > 0, let cam = cameras[s.page], cam.scale > 0 else { continue }
                judged += 1
                let ratio = cam.scale * r.screenScale / density
                let edge = base * max(1, ratio)
                let blur = edge - base
                let inGesture = c.time - lastGesture < 0.05
                let isSettled = c.time - lastGesture > t.settleSeconds
                if inGesture, blur > t.zoomEdgeDuring {
                    during = max(during, edge)
                    if findings.count < 30 { findings.append("t=\(fmt(c.time)) zooming: edge \(fmt(edge)) px (frame magnified \(fmt(ratio))x)") }
                }
                if isSettled, blur > t.zoomEdgeSettled {
                    settled = max(settled, edge)
                    if findings.count < 30 { findings.append("t=\(fmt(c.time)) settled: edge \(fmt(edge)) px (frame magnified \(fmt(ratio))x)") }
                }
                if let p = prevEdge[s.page], p - edge > t.zoomPop {
                    pop = max(pop, p - edge)
                    if findings.count < 30 { findings.append("t=\(fmt(c.time)) pop: edge \(fmt(p)) to \(fmt(edge)) px in one frame") }
                }
                prevEdge[s.page] = edge
            }
        }
        if !zoomed { return result("D7", .skip, "no zoom in the run", [], judged: 0, of: total, unit: "layer commits") }
        let fail = during > 0 || settled > 0 || pop > 0
        let which = glass ? "the last frame that reached the screen (presentedTime)" : "each committed frame"
        return result("D7", fail ? .fail : .pass, "ledger: camera scale against the pixels per point of \(which); blur added to the ink edge ramp (\(fmt(base)) px at 1:1)", findings,
                      judged: judged, of: total, unit: "layer commits")
    }

    /// The 10-90% width of InkEdge's coverage ramp, in pixels.
    func edgeRamp() -> Double {
        var cov: [Double] = []
        var s = -3.0
        while s <= 3 { cov.append(InkEdge.coverage(pixelsOutside: s)); s += 0.01 }
        guard let lo = cov.firstIndex(where: { $0 <= 0.9 }), let hi = cov.firstIndex(where: { $0 <= 0.1 }) else { return 1 }
        return Double(hi - lo) * 0.01
    }

    // MARK: D8 blank frames (ledger, frames, reference)

    public func d8(_ r: InkRun) -> DetectorResult {
        var findings: [String] = []
        var basis = ["ledger"]
        // Ledger: a finished present of a page that shows no strokes after one that showed some, then
        // strokes again.
        // Per page and layer (a page's highlighter strokes have their own layer, which presents
        // in turn with the ink layer; each layer's own strokes must not go blank).
        var lastIDs: [PageLayer: Int] = [:]
        var pendingBlank: [PageLayer: Double] = [:]
        var seen = false
        for rec in r.records {
            guard case .present(let p) = rec.record, r.finishedContentLayers.contains(p.layer) else { continue }
            seen = true
            let page = p.camera.page
            let key = PageLayer(page: page, layer: p.layer)
            let n = p.strokes.count
            if n == 0, (lastIDs[key] ?? 0) > 0 { pendingBlank[key] = rec.time }
            if n > 0, let since = pendingBlank.removeValue(forKey: key) {
                findings.append("ink of page \(String(page, radix: 16).suffix(6)) blank from t=\(fmt(since)) for \(fmt((rec.time - since) * 1000)) ms")
            }
            lastIDs[key] = n
        }
        // Frames: a finished frame that loses most of its ink and gets it back.
        var judged = 0, total = 0
        var unit = "finished frames"
        if let frames = r.frames, frames.count > 0 {
            basis.append("ring frames")
            // Only frames that reached a commit: the last present of each layer in each commit (a zoom bake
            // renders an intermediate camera that the same transaction replaces; r3 simulator baseline).
            var seq: [PageLayer: [(UInt32, UInt64, Double)]] = [:]
            var committed = 0, withFrame = 0
            r.walk { c, _, _ in
                var last: [UInt32: FieldRecord.Present] = [:]
                for p in c.presents { last[p.layer] = p }
                for p in c.presents where last[p.layer]?.content == p.content && last[p.layer]?.sequence == p.sequence {
                    guard r.finishedContentLayers.contains(p.layer) else { continue }
                    committed += 1
                    guard frames.entries[InkRun.Key(layer: p.layer, value: p.content)] != nil else { continue }
                    withFrame += 1
                    seq[PageLayer(page: p.camera.page, layer: p.layer), default: []].append((p.layer, p.content, c.time))
                }
            }
            basis.append("drop check \(withFrame)/\(committed) committed frames")
            for (_, s) in seq where s.count >= 3 {
                let ink = s.map { frames.coverage($0.0, $0.1)?.inkPixels ?? 0 }
                for i in 1..<s.count where Double(ink[i]) < Double(ink[i - 1]) * (1 - t.blankDrop) {
                    let back = ((i + 1)..<min(s.count, i + 1 + t.blankWindow)).contains { Double(ink[$0]) >= Double(ink[i - 1]) * 0.9 }
                    if back { findings.append("frame \(s[i].0)/\(s[i].1) at t=\(fmt(s[i].2)): \(ink[i]) ink pixels after \(ink[i - 1]), then back") }
                }
            }
            judged = withFrame; total = committed
            // Reference: pixels the strokes a frame claims should cover but it leaves empty (missing ink), and
            // ink the frame has where no claimed stroke reaches within 1 px (extra or thicker ink).
            if !r.rebuiltByID.isEmpty {
                basis.append("reference render (missing and extra ink)")
                unit = "frames with rebuilt strokes"
                // Every GPU frame that lists a rebuilt finished stroke, sorted, at most `pixelSampleFrames`
                // evenly spaced: the same frames on every run of the checker.
                let candidates = frames.entries.filter { key, e in
                    guard r.isInk(key.layer), e.source == "drawable", let p = r.presents[key] else { return false }
                    return p.strokes.contains { !LedgerIDs.isLive($0) && r.rebuiltByID[$0] != nil }
                }.map(\.key).sorted { ($0.layer, $0.value) < ($1.layer, $1.value) }
                var checked = 0, extraChecked = 0
                for key in Self.evenlySpaced(candidates, t.pixelSampleFrames) {
                    guard let p = r.presents[key], let g = r.geometry(key.layer, key.value), let cov = frames.coverage(key.layer, key.value) else { continue }
                    // Finished strokes only (a live stroke is drawn in part; its rebuild is whole).
                    let strokes = p.strokes.filter { !LedgerIDs.isLive($0) }.compactMap { r.rebuiltByID[$0] }
                    guard !strokes.isEmpty else { continue }
                    checked += 1
                    let box = CGRect(x: g.origin.x, y: g.origin.y, width: Double(cov.width) / g.pixelsPerPoint, height: Double(cov.height) / g.pixelsPerPoint)
                    // The reference has the frame's own pixel size, so pixel i is the same page point in both.
                    let ref = ReferenceRenderer.coverage(strokes, box: box, density: g.pixelsPerPoint, size: (cov.width, cov.height))
                    var refInk = 0, missing = 0
                    for y in 0..<cov.height {
                        for x in 0..<cov.width where ref.at(x, y) > 0.5 {
                            refInk += 1
                            if cov.at(x, y) < 0.05 { missing += 1 }
                        }
                    }
                    if refInk > 0, Double(missing) / Double(refInk) > t.missingInkShare {
                        findings.append("frame \(key.layer)/\(key.value): \(missing) of \(refInk) reference ink pixels empty")
                    }
                    // Extra ink is judged only when the frame shows nothing the reference cannot draw: no live
                    // stroke and every listed stroke rebuilt.
                    guard strokes.count == p.strokes.count else { continue }
                    extraChecked += 1
                    var frameInk = 0, extra = 0
                    for y in 0..<cov.height {
                        for x in 0..<cov.width where cov.at(x, y) > 0.5 {
                            frameInk += 1
                            var near: Float = 0
                            for dy in -1...1 { for dx in -1...1 { near = max(near, ref.at(x + dx, y + dy)) } }
                            if near < 0.05 { extra += 1 }
                        }
                    }
                    if frameInk > 0, Double(extra) / Double(frameInk) > t.extraInkShare {
                        findings.append("frame \(key.layer)/\(key.value): \(extra) of \(frameInk) ink pixels where no stroke reaches within 1 px (extra or thicker ink)")
                    }
                }
                basis.append("reference \(checked)/\(candidates.count) frames (extra ink \(extraChecked))")
                judged = checked; total = candidates.count
            }
        }
        return result("D8", findings.isEmpty ? (seen ? .pass : .skip) : .fail,
                      seen ? basis.joined(separator: ", ") : "no layer showed finished strokes", findings,
                      judged: judged, of: total, unit: unit)
    }

    // MARK: D9 tile seams (frames)

    public func d9(_ r: InkRun) -> DetectorResult {
        let inkPresents = presentsWithoutFrames(r).presents
        guard let frames = r.frames, frames.count > 0 else { return result("D9", .skip, "needs ring frames", [], judged: 0, of: inkPresents, unit: "ink presents") }
        var findings: [String] = []
        var judged = 0
        // Every GPU frame, or at most `pixelSampleFrames` evenly spaced in (layer, content) order: the same
        // frames on every run of the checker.
        let all = frames.entries.filter { r.isInk($0.key.layer) && $0.value.source == "drawable" }
            .sorted { ($0.key.layer, $0.key.value) < ($1.key.layer, $1.key.value) }
        for (key, e) in Self.evenlySpaced(all, t.pixelSampleFrames) {
            guard let c = frames.coverage(key.layer, key.value) else { continue }
            judged += 1
            let step = max(1, t.tileSize / max(1, e.downsample))
            func dips(columns: Bool) -> [(Int, Double, Int)] {
                var out: [(Int, Double, Int)] = []
                let lines = columns ? c.width : c.height, along = columns ? c.height : c.width
                // The mean dip of line `k` under its two neighbours, over the rows where both neighbours have ink.
                func dip(_ k: Int) -> (Double, Int) {
                    var sum = 0.0, rows = 0
                    for a in 0..<along {
                        let v = columns ? c.at(k, a) : c.at(a, k)
                        let n1 = columns ? c.at(k - 1, a) : c.at(a, k - 1), n2 = columns ? c.at(k + 1, a) : c.at(a, k + 1)
                        if n1 > 0.3, n2 > 0.3 { sum += Double((n1 + n2) / 2 - v); rows += 1 }
                    }
                    return (rows > 0 ? sum / Double(rows) : 0, rows)
                }
                var k = step
                while k + 1 < lines {
                    let (d, rows) = dip(k)
                    if rows >= t.seamRows, d > t.seamDip {
                        // Textured ink (the pencil's grain) dips on any line. A seam is a tile line that
                        // dips more than the lines beside it (2 to 8 px away) by half the limit; on solid ink they
                        // do not dip at all. FACT (simulator pencil session, frame 1/198): column 256 dips 0.191,
                        // columns 250 and 254 dip 0.240 and 0.244.
                        var near = 0.0
                        for o in 2...8 {
                            for j in [k - o, k + o] where j > 0 && j + 1 < lines {
                                let (dj, rj) = dip(j)
                                if rj >= t.seamRows / 2 { near = max(near, dj) }
                            }
                        }
                        if d > near + t.seamDip / 2 { out.append((k, d, rows)) }
                    }
                    k += step
                }
                return out
            }
            for (k, d, n) in dips(columns: true) { findings.append("frame \(key.layer)/\(key.value): column \(k) dips \(fmt(d)) over \(n) rows") }
            for (k, d, n) in dips(columns: false) { findings.append("frame \(key.layer)/\(key.value): row \(k) dips \(fmt(d)) over \(n) columns") }
        }
        if judged == 0 { return result("D9", .skip, "no GPU drawable frames in the ring", [], judged: 0, of: inkPresents, unit: "ink presents") }
        let gpuPresents = r.presents.filter { r.isInk($0.key.layer) && !$0.value.strokes.isEmpty }.count
        return result("D9", findings.isEmpty ? .pass : .fail, "ring frames: coverage on every \(t.tileSize) px line against its neighbours (\(all.count) GPU frames in the ring, \(judged) judged)", findings,
                      judged: judged, of: max(gpuPresents, judged), unit: "ink presents")
    }

    // MARK: D10 misregistration (ledger)

    public func d10(_ r: InkRun) -> DetectorResult {
        var findings: [String] = []
        var seen = false
        var worst = 0.0
        var placed = 0
        for rec in r.records {
            var place: Placement?, layer: UInt32 = 0, scale = 0.0
            switch rec.record {
            case .present(let p): place = p.placement; layer = p.layer; scale = p.camera.scale
            case .layerChange(let l, .placed, let p, _): place = p; layer = l
            default: continue
            }
            guard let place, !place.pageRect.isNull, r.isInk(layer) else { continue }
            seen = true
            placed += 1
            // Device pixels per page point: the frame's own density (finished) or the camera's.
            let k = scale > 0 ? scale * r.screenScale : max(place.pixelsPerPoint, 1)
            let off = place.offset * k
            if off > t.misregistrationPixels {
                worst = max(worst, off)
                if findings.count < 30 {
                    let tr = place.transform.map { fmt($0) }.joined(separator: " ")
                    findings.append("\(r.kind(layer)) layer \(layer) at t=\(fmt(rec.time)): \(fmt(off)) px from its page place (transform \(tr))")
                }
            }
        }
        // A layer moved in a commit that has no frame of that layer and no placement of the picture it
        // keeps (a hold writes one; its offset is judged above): the old picture in the new place.
        var moved: [UInt32: Double] = [:], drew = Set<UInt32>(), stray = 0
        for rec in r.records {
            switch rec.record {
            case .present(let p) where r.isInk(p.layer): drew.insert(p.layer)
            case .layerChange(let l, .placed, let p, _) where r.isInk(l):
                if p.pageRect.isNull { moved[l] = rec.time } else { drew.insert(l) }
            case .commit:
                for (l, t0) in moved.sorted(by: { $0.key < $1.key }) where !drew.contains(l) {
                    stray += 1
                    if findings.count < 30 { findings.append("\(r.kind(l)) layer \(l) moved at t=\(fmt(t0)) with no new frame in its commit (old picture in the new place)") }
                }
                moved.removeAll(keepingCapacity: true); drew.removeAll(keepingCapacity: true)
            default: break
            }
        }
        // On the device: a frame that moved its layer (its camera differs from the last shown frame of
        // that layer) and never reached the screen. The layer's frame changed in that commit but the drawable
        // did not come: the old picture shows in the new place until the next shown frame.
        var supersededMoves = 0
        if r.hasGlassTimes {
            let sup = Supersession(r)
            var lastShown: [UInt32: FieldRecord.Present] = [:]
            var pending: [UInt32: (t: Double, p: FieldRecord.Present)] = [:]
            func settle(_ l: UInt32, at time: Double?) {
                guard let u = pending.removeValue(forKey: l) else { return }
                let gap = (time ?? .infinity) - u.t
                guard gap > t.unshownMoveSeconds else { return }
                stray += 1
                if findings.count < 30 {
                    let shownFor = time.map { "\(Int(($0 - u.t) * 1000)) ms" } ?? "the rest of the run"
                    findings.append("\(r.kind(l)) layer \(l) frame \(u.p.content) at t=\(fmt(u.t)) moved the layer and never reached the screen (old picture in the new place for \(shownFor))")
                }
            }
            for rec in r.records {
                guard case .present(let p) = rec.record, r.isInk(p.layer) else { continue }
                let at = r.presentedTimes[InkRun.Key(layer: p.layer, value: p.content)] ?? -1
                if at > 0 {
                    settle(p.layer, at: rec.time)
                    lastShown[p.layer] = p
                } else if at == 0, let s = lastShown[p.layer], pending[p.layer] == nil,
                          s.camera.page == p.camera.page, s.camera.visible != p.camera.visible || s.camera.scale != p.camera.scale {
                    if sup.superseded(layer: p.layer, at: rec.time) { supersededMoves += 1 } else { pending[p.layer] = (rec.time, p) }
                }
            }
            for l in pending.keys.sorted() { settle(l, at: nil) }
        }
        if stray > 0 { worst = max(worst, t.misregistrationPixels + 1) }
        let failed = !findings.isEmpty
        if failed { findings.insert("worst \(fmt(worst)) px" + (stray > 0 ? ", \(stray) moves without a frame" : ""), at: 0) }
        let count = max(0, findings.count - 1)
        if supersededMoves > 0 {
            findings.append("note: \(supersededMoves) frames that moved the layer never showed but were superseded before any refresh (not judged)")
        }
        return result("D10", failed ? .fail : (seen ? .pass : .skip), "ledger: layer placement against the page (logic only; lag behind fingers needs a camera); on the device a frame that moved its layer and never showed",
                      findings, count: count, judged: placed, of: placed, unit: "placed presents")
    }

    // MARK: D11 pacing and D12 latency (ledger; glass times on the device)

    /// An ink present in record order with the time it reached the screen: the drawable's presentedTime on
    /// the device (0: never shown; -1: no presented record), the commit time on the simulator.
    struct ShownPresent {
        var t: Double
        var layer: UInt32
        var ids: [UInt64]
        var live: Bool
        var shown: Double
    }

    func shownPresents(_ r: InkRun) -> [ShownPresent] {
        let glass = r.hasGlassTimes
        return r.records.compactMap { rec -> ShownPresent? in
            guard case .present(let p) = rec.record, r.isInk(p.layer) else { return nil }
            let g = glass ? (r.presentedTimes[InkRun.Key(layer: p.layer, value: p.content)] ?? -1) : rec.time
            return ShownPresent(t: rec.time, layer: p.layer, ids: p.strokes, live: r.showsLive(p), shown: g)
        }
    }

    /// Index of the first present at or after each index that reached the screen (nil: none did).
    func nextShown(_ ps: [ShownPresent]) -> [Int?] {
        var out = [Int?](repeating: nil, count: ps.count + 1)
        for i in stride(from: ps.count - 1, through: 0, by: -1) { out[i] = ps[i].shown > 0 ? i : out[i + 1] }
        return out
    }

    /// Frame pacing while a stroke is drawn. Frames are the live frames that reached the screen, at their
    /// glass time on the device (presentedTime; a frame that never showed is no frame) and at their commit
    /// on the simulator. Between two such frames, the oldest sample the earlier frame had not drawn (delivered
    /// after its render) is the one that waits; the interval is missed when it is longer than the limit and
    /// that sample had arrived by the time the next frame was due (the earlier frame's render plus one
    /// period). An interval whose samples all arrived later (a gap in the input itself) is not a miss.
    public func d11(_ r: InkRun) -> DetectorResult {
        let period = 1 / max(r.maxFPS, 1)
        let glass = r.hasGlassTimes
        let all = shownPresents(r).filter(\.live)
        let frames = all.filter { $0.shown > 0 }
        let neverShown = all.filter { $0.shown == 0 }.count
        let unknown = all.filter { $0.shown < 0 }.count
        // Delivery (record time) of the engine's samples, in order.
        let delivered = r.records.compactMap { rec -> Double? in
            if case .touch(let t) = rec.record, t.kind == 0, t.engine { return rec.time }
            return nil
        }.sorted()
        var intervals = 0, total = 0, missed = 0, longest = 0.0
        var findings: [String] = []
        let limit = t.missedPeriods * period
        /// Index of the first sample delivered after `t`.
        func firstAfter(_ t: Double) -> Int {
            var lo = 0, hi = delivered.count
            while lo < hi { let m = (lo + hi) / 2; if delivered[m] <= t { lo = m + 1 } else { hi = m } }
            return lo
        }
        var firstWaits = 0
        for d in r.downIntervals {
            let fs = frames.filter { d.contains($0.t) }
            guard !fs.isEmpty else { continue }
            // The wait before the stroke's first shown frame is an interval too. The first
            // sample's frame was due one period after it arrived; on glass that is plus the stroke's median
            // commit-to-glass time (so pipeline latency is not counted, only refreshes lost before first ink).
            let si0 = firstAfter(d.lowerBound - 1e-9)
            if si0 < delivered.count, delivered[si0] <= fs[0].t {
                total += 1
                intervals += 1
                let pipe = fs.map { $0.shown - $0.t }.sorted()[fs.count / 2]
                let due = delivered[si0] + period + pipe
                let gap = fs[0].shown - due + period
                if gap > limit {
                    missed += 1
                    firstWaits += 1
                    longest = max(longest, gap)
                    if findings.count < 20 {
                        findings.append("t=\(fmt(delivered[si0])): first shown frame \(fmt(gap * 1000)) ms after its due refresh window opened (\(fmt(gap / period)) periods; first ink)")
                    }
                }
            }
            guard fs.count >= 2 else { continue }
            for i in 1..<fs.count {
                total += 1
                let gap = fs[i].shown - fs[i - 1].shown
                // The oldest sample not drawn by the earlier frame, drawn by this one.
                let si = firstAfter(fs[i - 1].t)
                guard si < delivered.count, delivered[si] <= fs[i].t else { continue }
                intervals += 1
                let waiting = delivered[si] <= fs[i - 1].t + period
                if gap > limit, waiting {
                    missed += 1
                    longest = max(longest, gap)
                    if findings.count < 20 {
                        findings.append("t=\(fmt(fs[i - 1].t)): \(fmt(gap * 1000)) ms between live frames on \(glass ? "glass" : "commit") (\(fmt(gap / period)) periods), a sample waiting since t=\(fmt(delivered[si]))")
                    }
                }
            }
        }
        let basis = (glass ? "glass times (presentedTime) of the live frames that reached the screen" : "commit times of the live frames (simulator: no presentedTime)")
            + "; the oldest sample a frame had not drawn must not wait past the next due frame" + (glass ? "; \(neverShown) live frames never shown" + (unknown > 0 ? ", \(unknown) without a presented record" : "") : "")
        if intervals == 0 { return result("D11", .skip, "no live frames while drawing with samples waiting", [], judged: 0, of: total, unit: "intervals") }
        let share = Double(missed) / Double(intervals)
        let fail = share > t.missedShare || longest > t.longestGapPeriods * period
        findings.insert("\(missed) of \(intervals) intervals missed (\(fmt(share * 100))%; \(firstWaits) of them before a stroke's first shown frame), longest \(fmt(longest * 1000)) ms at \(Int(r.maxFPS)) Hz", at: 0)
        return result("D11", fail ? .fail : .pass, basis, findings, count: missed, judged: intervals, of: total, unit: "intervals")
    }

    /// Latency. Per live frame: the newest touch it drew (hardware timestamp) to the glass time of the first
    /// frame at or after it that reached the screen, so a frame that never showed counts at the next one that
    /// did (device); to its commit on the simulator. Per stroke: touch-down to the stroke's first ink on glass.
    public func d12(_ r: InkRun) -> DetectorResult {
        func pct(_ v: [Double], _ p: Double) -> Double { v.isEmpty ? 0 : v[min(v.count - 1, Int(Double(v.count) * p))] }
        let glass = r.hasGlassTimes
        let ps = shownPresents(r)
        let next = nextShown(ps)
        var lat: [Double] = []
        var frames = 0, carried = 0, unresolved = 0
        var newest = 0.0
        var pending = false
        var pi = 0
        var downs: [(time: Double, ts: Double)] = []
        for rec in r.records {
            switch rec.record {
            case .touch(let t) where t.kind == 0 && t.engine:
                newest = max(newest, t.t); pending = true
                if t.phase == 0, t.t > 0 { downs.append((rec.time, t.t)) }
            case .present(let p) where r.isInk(p.layer):
                defer { pi += 1 }
                guard ps[pi].live, pending, newest > 0 else { continue }
                pending = false
                frames += 1
                guard let j = next[pi] else { unresolved += 1; continue }
                if j != pi { carried += 1 }
                lat.append((ps[j].shown - newest) * 1000)
            default: break
            }
        }
        // First ink per stroke: the first live serial that appears after the touch-down and before the next one,
        // then the first frame that reached the screen showing it (or its finished id). A touch that draws no
        // ink (tape on Nib Ink: a transparent engine stroke) has none, so it never takes the next stroke's ink.
        var first: [Double] = []
        var seenSerials = Set<UInt64>()
        var k = 0
        for (di, d) in downs.enumerated() {
            while k < ps.count, ps[k].t < d.time { k += 1 }
            let until = di + 1 < downs.count ? downs[di + 1].time : .infinity
            var i = k, serial: UInt64?
            while i < ps.count, ps[i].t < until, serial == nil {
                serial = ps[i].ids.first { LedgerIDs.isLive($0) && !seenSerials.contains($0) }
                if serial == nil { i += 1 }
            }
            guard let serial, i < ps.count, ps[i].t < until else { continue }
            seenSerials.insert(serial)
            let fin = r.resolve(serial)
            var j = i
            while j < ps.count, !(ps[j].shown > 0 && (ps[j].ids.contains(serial) || ps[j].ids.contains(fin))) { j += 1 }
            if j < ps.count { first.append((ps[j].shown - d.ts) * 1000) }
        }
        lat.sort()
        let firstSorted = first.sorted()
        // Frame timings (`-NibInkTiming`) for comparison: they drop frames that never showed.
        let timings = r.records.compactMap { rec -> Double? in
            if case .frameTiming(let v, _) = rec.record, v.count > 5, v[5] > 0 { return v[5] }
            return nil
        }.sorted()
        guard lat.count >= 10 else {
            let live = ps.filter(\.live).count
            // A replay (InkReplayDriver) has no touch records, only the frame timings of the frames that
            // showed: judged on those, as a partial result (frames that never showed are not in them).
            if timings.count >= 10 {
                let p50 = pct(timings, 0.5), p95 = pct(timings, 0.95)
                let fail = p50 > t.latencyP50 || p95 > t.latencyP95
                return result("D12", fail ? .fail : .pass, "frame timings only (no touch records, e.g. a replay): shown frames, so frames that never reached the screen are not counted",
                              ["p50 \(fmt(p50)) ms, p95 \(fmt(p95)) ms over \(timings.count) frame timings of \(live) live frames"], count: fail ? 1 : 0,
                              judged: ps.filter { $0.live && $0.shown > 0 }.count, of: live, unit: "live frames")
            }
            return result("D12", .skip, glass ? "no live frames after touches" : "no wet frames after touches", [], judged: lat.count, of: frames, unit: "frames")
        }
        let p50 = pct(lat, 0.5), p95 = pct(lat, 0.95)
        let firstP50 = pct(firstSorted, 0.5)
        var fail = glass ? (p50 > t.latencyP50 || p95 > t.latencyP95) : p50 > t.commitLatencyP50
        if !firstSorted.isEmpty, firstP50 > t.firstInkP50 { fail = true }
        var findings = ["p50 \(fmt(p50)) ms, p95 \(fmt(p95)) ms over \(lat.count) frames (\(carried) never shown, counted at the next frame that was)"]
        if !first.isEmpty {
            findings.append("first ink on \(glass ? "glass" : "commit") per stroke: p50 \(fmt(firstP50)) ms, max \(fmt(firstSorted.last!)) ms over \(first.count) strokes: "
                            + first.map { String(format: "%.1f", $0) }.joined(separator: " "))
        }
        if timings.count >= 10 {
            findings.append("frame timings (shown frames only): p50 \(fmt(pct(timings, 0.5))) ms, p95 \(fmt(pct(timings, 0.95))) ms over \(timings.count)")
        }
        let basis = glass ? "ledger: newest touch timestamp to the glass time (presentedTime) of the first frame shown at or after it; touch-down to first ink on glass"
            : "ledger: newest touch timestamp to the wet present's commit (simulator, not photons); touch-down to first ink in a commit"
        return result("D12", fail ? .fail : .pass, basis, findings, count: fail ? 1 : 0, judged: lat.count, of: frames, unit: "frames")
    }

    // MARK: D13 idle presents (ledger)

    public func d13(_ r: InkRun) -> DetectorResult {
        let inputs = r.inputTimes
        let real = r.realInputTimes
        let down = r.downIntervals
        var di = 0, j = 0, ri = 0
        var idle = 0, total = 0
        var findings: [String] = []
        var last = -1e9
        var seen = false
        var burstStart: Double?
        var burstCount = 0
        var presented = Set<UInt32>()
        // Since the last real input: pages (with the layer kind) whose first present was excused, surfaces
        // destroyed or removed and created again, and the layout cameras per page.
        var excused = Set<String>()
        var gone = false
        var recreated = 0, recreations = 0
        var layoutCams: [UInt64: [Camera]] = [:]
        var cycleRun: [UInt64: Int] = [:]
        var loops = 0
        var loopPages = Set<UInt64>()
        for rec in r.records {
            while j < inputs.count, inputs[j] <= rec.time { last = inputs[j]; j += 1 }
            while ri < real.count, real[ri] <= rec.time {
                ri += 1
                excused.removeAll(); gone = false; recreated = 0; layoutCams.removeAll(); cycleRun.removeAll(); loopPages.removeAll()
            }
            switch rec.record {
            case .layerChange(let l, let c, _, _) where r.isInk(l):
                if c == .destroyed || c == .removed { gone = true }
                if c == .created, gone {
                    recreated += 1
                    if recreated == t.recreatedSurfaces + 1 {
                        recreations += 1
                        findings.append("ink surface recreated \(recreated) times in a row with no input, from t=\(fmt(rec.time))")
                    }
                }
                continue
            case .camera(let c, let g) where g == .layout || g == .none:
                var h = layoutCams[c.page, default: []]
                guard h.last != c else { continue }
                h.append(c)
                if h.count > 3 { h.removeFirst(h.count - 3) }
                layoutCams[c.page] = h
                if h.count == 3, h[0] == h[2] { cycleRun[c.page, default: 0] += 1 } else { cycleRun[c.page] = 0 }
                if cycleRun[c.page, default: 0] >= t.layoutCycleRepeats, loopPages.insert(c.page).inserted {
                    loops += 1
                    findings.append("layout loop: the camera of page \(String(c.page, radix: 16).suffix(6)) cycles between cameras with no input, from t=\(fmt(rec.time))")
                }
                continue
            case .present(let p) where r.isInk(p.layer):
                seen = true
                total += 1
                // A layer's first present is the page appearing (a notebook opened at launch shows its ink
                // after layout camera changes, which are not input): not idle. Once per surface and once per
                // page and layer kind until the next real input, so a surface recreated in a loop is not
                // excused again and again.
                let page = p.camera.page != 0 ? p.camera.page : (r.layers[p.layer]?.page ?? 0)
                var first = false
                if presented.insert(p.layer).inserted, excused.insert("\(page)-\(r.kind(p.layer))").inserted { first = true }
                // While a finger, the Pencil or a replayed stroke is down, presents are never idle.
                while di < down.count, down[di].upperBound < rec.time { di += 1 }
                let isDown = down[di...].prefix(4).contains { $0.contains(rec.time) }
                // A scroll or zoom step renders inside `setVisible`, before the slot writes that step's camera
                // record (about 30 us later): an input within 5 ms after the present caused it.
                let causedNext = j < inputs.count && inputs[j] - rec.time < 0.005
                if !isDown, !first, !causedNext, rec.time - last > t.idleAfterSeconds {
                    idle += 1
                    if burstStart == nil { burstStart = rec.time; burstCount = 0 }
                    burstCount += 1
                } else if let s = burstStart {
                    findings.append("\(burstCount) presents while idle from t=\(fmt(s))")
                    burstStart = nil
                }
            default: continue
            }
        }
        if let s = burstStart { findings.append("\(burstCount) presents while idle from t=\(fmt(s)) to the end") }
        let fail = idle > t.idlePresents || recreations > 0 || loops > 0
        if fail { findings.insert("\(idle) idle presents, \(recreations) surface recreation loops, \(loops) layout loops", at: 0) }
        return result("D13", fail ? .fail : (seen ? .pass : .skip),
                      "ledger: presents more than \(fmt(t.idleAfterSeconds)) s after the last touch, gesture camera change or layout move within \(fmt(InkRun.layoutFollowSeconds)) s of one; layout camera loops; surfaces recreated with no input",
                      findings, count: idle + recreations + loops, judged: total, of: total, unit: "ink presents")
    }

    // MARK: Superseded frames

    /// Frames that never reached the screen because a later frame of the same layer replaced them
    /// before the display showed any later transaction (no ink frame presented after it reached the screen
    /// before the layer's next shown frame). On
    /// the iPad these are the first 2 to 5 frames of a gesture or a stroke after an idle pause, while the
    /// display wakes from its idle refresh rate (in one iPad run 119 of 120 never-shown frames; the first frame on
    /// screen came 28 to 44 ms into the run, then one every 8.3 ms). Such a frame cannot show an old picture
    /// in a new place (Core Animation shows no frame in between); it is wasted work and latency (D12).
    struct Supersession {
        /// Shown ink frames of every layer in present order, and the earliest glass time from each on.
        private var times: [Double] = []
        private var suffixGlass: [Double] = []
        private var shownAt: [UInt32: [(t: Double, g: Double)]] = [:]
        /// Commit (index) of each ink present by its record time, and the commits that put a frame on screen.
        private var commitOf: [Double: Int] = [:]
        private var shownCommits = Set<Int>()
        init(_ r: InkRun) {
            var shown: [(t: Double, g: Double)] = []
            var commit = 0
            for rec in r.records {
                if case .commit = rec.record { commit += 1; continue }
                guard case .present(let p) = rec.record, r.isInk(p.layer) else { continue }
                commitOf[rec.time] = commit
                guard let g = r.presentedTimes[InkRun.Key(layer: p.layer, value: p.content)], g > 0 else { continue }
                shownCommits.insert(commit)
                shown.append((rec.time, g))
                shownAt[p.layer, default: []].append((rec.time, g))
            }
            times = shown.map(\.t)
            suffixGlass = Array(repeating: .infinity, count: shown.count + 1)
            for i in stride(from: shown.count - 1, through: 0, by: -1) { suffixGlass[i] = min(shown[i].g, suffixGlass[i + 1]) }
        }
        /// The never-shown frame of `layer` presented at `t` was replaced before any refresh showed a later
        /// transaction: of the frames presented after it (any layer, its own commit included), the first to
        /// reach the screen is the layer's next shown frame. Frames presented before it reach the screen after
        /// `t` as a matter of course (present to glass is about 16 ms) and do not count.
        /// Not when its own commit put a frame on screen: that transaction was shown without it (the field
        /// case of two presents in one transaction).
        func superseded(layer: UInt32, at t: Double) -> Bool {
            if let c = commitOf[t], shownCommits.contains(c) { return false }
            guard let next = shownAt[layer]?.first(where: { $0.t > t }) else { return false }
            var lo = 0, hi = times.count
            while lo < hi { let m = (lo + hi) / 2; if times[m] <= t { lo = m + 1 } else { hi = m } }
            return suffixGlass[lo] >= next.g
        }
    }

    // MARK: D14 never shown (ledger, presentedTime: device only)

    /// The last frame of each ink layer in a commit that carries ink (it shows strokes, or its stroke list
    /// changed) must reach the screen: presentedTime 0 means the drawable's presented handler reported that
    /// it never did. Counted by phase: pinch, scroll, pen down, pen up (a live stroke left the layer, or an
    /// alias in the commit), idle.
    public func d14(_ r: InkRun) -> DetectorResult {
        let phases = ["pinch", "scroll", "pen down", "pen up", "idle"]
        guard r.hasGlassTimes else {
            let why = r.isSimulator ? "simulator: no presentedTime, so it cannot judge (skipped is never green)"
                : "no presentedTime in the run (the device build reports it from the drawable's presented handler)"
            return result("D14", .skip, why, [])
        }
        let down = r.downIntervals
        var di = 0
        var turn: [FieldRecord.Present] = []
        var gestures = Set<Gesture>()
        var aliased = false
        var prevIDs: [UInt32: [UInt64]] = [:]
        var total: [String: Int] = [:], never: [String: Int] = [:]
        var unknown = 0
        var detail: [String] = []
        // Per layer, the last judged frame (time, shown) to find frames after which the screen stayed stale.
        var lastFrame: [UInt32: (t: Double, never: Bool, phase: String)] = [:]
        var stale: [String] = []
        // A never-shown frame whose layer committed again within one display period: two commits for one
        // refresh (the later one replaced it), as opposed to a refresh that showed nothing new.
        var replaced = 0, superseded = 0
        var presentTime: [UInt32: Double] = [:]
        let sup = Supersession(r)
        let period = 1 / max(r.maxFPS, 1)
        /// `nextShown`: the layer's next judged frame reached the screen (a replacement that
        /// itself never showed left the screen stale; it is not "wasted work" but a stale refresh).
        func closeStale(_ l: UInt32, before t: Double?, nextShown: Bool = false) {
            guard let f = lastFrame[l], f.never else { return }
            if let t, t - f.t <= period, nextShown { replaced += 1 }
            if let t, t - f.t < 0.1 { return }
            stale.append("t=\(fmt(f.t)) (\(f.phase))")
        }
        for rec in r.records {
            switch rec.record {
            case .present(let p) where r.isInk(p.layer): turn.append(p); presentTime[p.layer] = rec.time
            case .camera(_, let g): gestures.insert(g)
            case .alias: aliased = true
            case .commit:
                defer { turn.removeAll(keepingCapacity: true); gestures.removeAll(); aliased = false }
                guard !turn.isEmpty else { continue }
                var last: [UInt32: FieldRecord.Present] = [:]
                for p in turn { last[p.layer] = p }
                while di < down.count, down[di].upperBound < rec.time { di += 1 }
                let isDown = down[di...].prefix(4).contains { $0.contains(rec.time) }
                for (l, p) in last.sorted(by: { $0.key < $1.key }) {
                    let before = prevIDs[l] ?? []
                    prevIDs[l] = p.strokes
                    guard !p.strokes.isEmpty || !before.isEmpty else { continue }
                    let leftLive = before.contains { LedgerIDs.isLive($0) && !p.strokes.contains($0) }
                    let phase = !gestures.isDisjoint(with: [.pinch, .zoomAnimation, .bake]) ? "pinch"
                        : gestures.contains(.scroll) ? "scroll"
                        : (leftLive || aliased) ? "pen up"
                        : isDown ? "pen down" : "idle"
                    guard let g = r.presentedTimes[InkRun.Key(layer: l, value: p.content)] else { unknown += 1; continue }
                    closeStale(l, before: rec.time, nextShown: g > 0)
                    total[phase, default: 0] += 1
                    lastFrame[l] = (rec.time, g == 0, phase)
                    if g == 0 {
                        if sup.superseded(layer: l, at: presentTime[l] ?? rec.time) { superseded += 1 }
                        never[phase, default: 0] += 1
                        if detail.count < 8 { detail.append("frame \(l)/\(p.content) (\(phase)) at t=\(fmt(rec.time)) never shown") }
                    }
                }
            default: break
            }
        }
        for l in lastFrame.keys.sorted() { closeStale(l, before: nil) }
        let n = never.values.reduce(0, +), all = total.values.reduce(0, +)
        var findings = ["never shown by phase: " + phases.map { "\($0) \(never[$0] ?? 0) of \(total[$0] ?? 0)" }.joined(separator: ", ")]
        if n > 0 { findings.append("\(superseded) of \(n) never-shown frames were superseded before the display refreshed at all (no ink frame reached the screen until the layer's next shown frame: display wake or two commits for one refresh)") }
        if n > 0 { findings.append("\(replaced) of \(n) never-shown frames were replaced within one display period by a frame of the layer that reached the screen (two commits for one refresh: wasted work, not a stale screen)") }
        if !stale.isEmpty {
            findings.append("\(stale.count) times the last frame before a pause of 0.1 s or more never showed (the screen kept an older frame): " + stale.prefix(6).joined(separator: ", "))
        }
        findings += detail
        let basis = "ledger: the last ink frame of each layer per commit against its presentedTime (0: never on screen)" + (unknown > 0 ? "; \(unknown) frames without a presented record not judged" : "")
        if all == 0 { return result("D14", .skip, basis + "; no ink frame with a presented record", findings, judged: 0, of: unknown, unit: "frames") }
        return result("D14", n > t.neverShownFrames ? .fail : .pass, basis, findings, count: n, judged: all, of: all + unknown, unit: "frames")
    }
    // MARK: D15 camera continuity (ledger)

    /// Rule C, scroll coverage: a frame flagged `covers` drew its whole placement in place
    /// (identity transform); it shows a camera at the same scale whose visible part lies inside that placement (half a
    /// screen point of slack for the pixel snapping).
    static func coverageShows(_ p: FieldRecord.Present, _ c: Camera) -> Bool {
        guard p.flags.contains(.covers), p.placement.isIdentity, !p.placement.pageRect.isNull, c.scale > 0,
              abs(p.camera.scale - c.scale) <= c.scale * 1e-4 else { return false }
        let slack = 0.5 / c.scale
        return p.placement.pageRect.insetBy(dx: -slack, dy: -slack).contains(c.visible)
    }

    /// The view must not jump, and the ink on screen must follow it.
    /// Rule A: between two camera records of one page the visible centre moves at most `cameraJumpPoints` on
    /// screen (unless a scroll keeps its speed: within twice the previous step) and the scale changes at most
    /// `cameraScaleStep`. Every pair is judged, also layout pairs and pairs after a pause, except a `jump`
    /// (navigation, resize, opening); a record with no visible rect (the page left the screen) starts over.
    /// Rule B (logs with the pinch centre): during a pinch with the same touch count the page point under the
    /// centre stays within `pinchAnchorPoints`; when the touch count changes, the view moves at most
    /// `touchChangePoints`.
    /// Rule C: after every commit, the ink frame on screen for each page (glass time on the device; on the
    /// simulator the last frame of the layer up to the commit) was drawn for the page's camera within
    /// `shownCameraPoints`, or became stale less than `staleShownSeconds` ago.
    /// Rule D: at most `presentsPerCommit` transaction presents of one layer per commit (two in one
    /// transaction: the render server shows one, the other never).
    public func d15(_ r: InkRun) -> DetectorResult {
        var findings: [String] = []
        var steps = 0, jumps = 0, anchors = 0, pinchSteps = 0, touchSteps = 0
        struct Last { var t: Double; var c: Camera; var g: Gesture; var d: Double }
        var last: [UInt64: Last] = [:]
        func centre(_ v: CGRect) -> CGPoint { CGPoint(x: v.midX, y: v.midY) }
        func note(_ s: String) { if findings.count < 24 { findings.append(s) } }
        // Rule A and B.
        for rec in r.records {
            guard case .camera(let c, let g) = rec.record else { continue }
            guard c.scale > 0, !c.visible.isNull else { last[c.page] = nil; continue }
            guard let l = last[c.page], rec.time >= l.t, g != .jump, l.g != .jump else {
                last[c.page] = Last(t: rec.time, c: c, g: g, d: 0)
                continue
            }
            let a = centre(l.c.visible), b = centre(c.visible)
            let d = hypot(b.x - a.x, b.y - a.y) * c.scale
            let ratio = max(c.scale / l.c.scale, l.c.scale / c.scale)
            let ms = Int(((rec.time - l.t) * 1000).rounded())
            steps += 1
            let keepsSpeed = g == .scroll && l.g == .scroll && rec.time - l.t < t.cameraStepSeconds
                && l.d <= t.cameraJumpPoints && d <= 2 * l.d + 1
            if (d > t.cameraJumpPoints && !keepsSpeed) || ratio > t.cameraScaleStep {
                jumps += 1
                note("t=\(fmt(rec.time)) \(l.g) to \(g): centre moved \(Int(d.rounded())) pt, scale \(String(format: "%.2f", l.c.scale)) to \(String(format: "%.2f", c.scale)) in \(ms) ms")
            }
            if g == .pinch, l.g == .pinch, c.touches >= 1, l.c.touches >= 1 {
                if c.touches == l.c.touches, c.touches >= 2, let p = c.pinch, let q = l.c.pinch {
                    pinchSteps += 1
                    let m = hypot(p.x - q.x, p.y - q.y) * c.scale
                    if m > t.pinchAnchorPoints {
                        anchors += 1
                        note("t=\(fmt(rec.time)) pinch: the page point under the centre moved \(String(format: "%.1f", m)) pt")
                    }
                } else if c.touches != l.c.touches {
                    touchSteps += 1
                    if d > t.touchChangePoints {
                        anchors += 1
                        note("t=\(fmt(rec.time)) pinch \(l.c.touches) to \(c.touches) touches: the view moved \(Int(d.rounded())) pt")
                    }
                }
            }
            last[c.page] = Last(t: rec.time, c: c, g: g, d: d)
        }
        // Rule C and D.
        let glass = r.hasGlassTimes
        var cameras: [UInt64: Camera] = [:]
        var shown: [UInt64: FieldRecord.Present] = [:]
        var staleSince: [UInt64: Double] = [:]
        var turn: [FieldRecord.Present] = []
        var wrongShown = 0, judgedShown = 0, doubles = 0, commits = 0
        var worstStale = 0.0
        func off(_ v: CGRect, _ w: CGRect, _ k: Double) -> Double {
            max(hypot(v.minX - w.minX, v.minY - w.minY), hypot(v.maxX - w.maxX, v.maxY - w.maxY)) * k
        }
        func closeStale(_ page: UInt64, at time: Double) {
            guard let t0 = staleSince.removeValue(forKey: page) else { return }
            let held = time - t0
            if held > t.staleShownSeconds {
                wrongShown += 1
                worstStale = max(worstStale, held)
                note("t=\(fmt(t0)) page \(String(page, radix: 16)): the ink on screen was drawn for another camera for \(Int((held * 1000).rounded())) ms")
            }
        }
        for rec in r.records {
            switch rec.record {
            case .camera(let c, _):
                if c.scale > 0, !c.visible.isNull { cameras[c.page] = c } else {
                    closeStale(c.page, at: rec.time)
                    cameras[c.page] = nil
                    shown[c.page] = nil
                }
            case .present(let p) where r.isInk(p.layer) && p.camera.scale > 0 && !p.camera.visible.isNull: turn.append(p)
            case .commit:
                defer { turn.removeAll(keepingCapacity: true) }
                commits += 1
                var count: [UInt32: Int] = [:]
                for p in turn where p.flags.contains(.transaction) { count[p.layer, default: 0] += 1 }
                for (l, n) in count.sorted(by: { $0.key < $1.key }) where n > t.presentsPerCommit {
                    doubles += 1
                    note("t=\(fmt(rec.time)) layer \(l): \(n) presents in one commit")
                }
                for p in turn {
                    if glass {
                        guard (r.presentedTimes[InkRun.Key(layer: p.layer, value: p.content)] ?? 0) > 0 else { continue }
                    }
                    shown[p.camera.page] = p
                }
                for (page, c) in cameras {
                    guard let p = shown[page] else { continue }
                    judgedShown += 1
                    if off(p.camera.visible, c.visible, c.scale) > t.shownCameraPoints && !Self.coverageShows(p, c) {
                        if staleSince[page] == nil { staleSince[page] = rec.time }
                    } else {
                        closeStale(page, at: rec.time)
                    }
                }
            default: break
            }
        }
        let end = r.records.last?.time ?? 0
        for page in staleSince.keys.sorted() { closeStale(page, at: end) }
        let n = jumps + anchors + wrongShown + doubles
        findings.insert("rule A \(jumps) jumps in \(steps) steps; rule B \(anchors) of \(pinchSteps) pinch steps and \(touchSteps) touch changes"
                        + (pinchSteps == 0 ? " (no pinch centre in the log)" : "")
                        + "; rule C \(wrongShown) stale stretches over \(judgedShown) page checks" + (glass ? " (glass)" : " (last frames)")
                        + (worstStale > 0 ? ", worst \(Int((worstStale * 1000).rounded())) ms" : "")
                        + "; rule D \(doubles) commits with more than \(t.presentsPerCommit) present of a layer in \(commits) commits", at: 0)
        if steps == 0 && judgedShown == 0 && doubles == 0 { return result("D15", .skip, "no camera steps", findings, judged: 0, of: 0, unit: "steps") }
        return result("D15", n > 0 ? .fail : .pass, "ledger: camera records per page (rules A, B), the frame on screen against the camera after every commit (rule C), presents per layer per commit (rule D)",
                      findings, count: n, judged: steps + judgedShown, of: steps + judgedShown, unit: "steps and checks")
    }
}

/// A page's layer (D8 keys blank frames by both).
struct PageLayer: Hashable {
    let page: UInt64
    let layer: UInt32
}
