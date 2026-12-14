import CoreGraphics
import Foundation
import Testing
import NibStroke

/// The Nib side of a corner measurement for the ball pen. Replays a field
/// recording's ball Pencil strokes through the builder as the app feeds it and writes each finished stroke's
/// centre line, its raw samples and its zoom as JSON. Runs only with NIB_FIELD_RECORDING=<recording> and
/// NIB_CORNER_DUMP=<out.json>; the output holds handwriting, so it goes to a gitignored folder only.
@Suite struct BallCornerDumpTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NIB_FIELD_RECORDING"] != nil
                   && ProcessInfo.processInfo.environment["NIB_CORNER_DUMP"] != nil))
    func dumpBallStrokes() throws {
        let env = ProcessInfo.processInfo.environment
        let rec = try JSONDecoder().decode(InkRecording.self, from: Data(contentsOf: URL(fileURLWithPath: env["NIB_FIELD_RECORDING"]!)))
        var out: [[String: Any]] = []
        var finished: [EngineStroke] = []
        for s in rec.strokes where s.tool == "ballPen" && s.touchType == "pencil" {
            let page = PenStartEndReplayTests.pageWidth(s)
            let style = StrokeStyle(tool: .ballPen, color: InkColor(r: 0, g: 0, b: 0), width: s.width, stabilization: s.stabilization)
            var b = StrokeBuilder(style: style, tuning: .tunedBallPen(pageWidth: page))
            var raw: [[Double]] = []
            var groups: [[InkRecording.Event]] = []
            for e in s.events where e.kind != .hover {
                if let g = groups.last?.first, g.handledAt == e.handledAt { groups[groups.count - 1].append(e) } else { groups.append([e]) }
            }
            for g in groups {
                let samples = g.filter { $0.kind == .sample }
                if !samples.isEmpty { b.add(samples.map(\.sample)); raw += samples.map { [$0.x, $0.y, $0.t] } }
                let preds = g.filter { $0.kind == .predicted }.map(\.sample)
                if g.contains(where: { $0.phase == "ended" || $0.phase == "cancelled" }) { b.dropPrediction() }
                else if !preds.isEmpty { b.setPredicted(preds) }
            }
            guard let done = b.finish() else { continue }
            finished.append(done)
            // The centre line the renderer draws: the fitted quads, sampled every 0.05 page pt.
            var curve: [[Double]] = []
            for q in done.segments {
                let len = Double(hypot(q.p1.x - q.p0.x, q.p1.y - q.p0.y) + hypot(q.p2.x - q.p1.x, q.p2.y - q.p1.y))
                let n = max(1, Int((len / 0.05).rounded(.up)))
                for k in (curve.isEmpty ? 0 : 1)...n { let c = q.point(at: Double(k) / Double(n)); curve.append([Double(c.x), Double(c.y)]) }
            }
            var profile = TunedPens.ballPen(stabilization: s.stabilization, pageWidth: page)
            if s.touchType == "pencil" { profile.minInterval = TunedPens.pencilThinningInterval }
            let controls = profile.controls(raw.map { (t: $0[2], x: $0[0], y: $0[1]) })
            out.append(["zoom": s.pageScale ?? 1, "pageWidth": page, "width": s.width, "pieces": done.segments.count, "segs": done.segments.map { [Double($0.p0.x), Double($0.p0.y), Double($0.p1.x), Double($0.p1.y), Double($0.p2.x), Double($0.p2.y)] },
                        "controls": controls.map { [$0.x, $0.y] }, "curve": curve, "points": done.points.map { [$0.x, $0.y] }, "raw": raw])
        }
        let data = try JSONSerialization.data(withJSONObject: ["source": "nib", "strokes": out])
        try data.write(to: URL(fileURLWithPath: env["NIB_CORNER_DUMP"]!))
        print("CORNER dumped \(out.count) ball strokes")
        // NIB_BALL_RENDER="i,j,...:pixels per page pt:out.pgm": those finished strokes as the screen draws them
        // (`SDFRasterizer`), over their bounds, as a binary PGM.
        if let spec = env["NIB_BALL_RENDER"] {
            let f = spec.split(separator: ":").map(String.init)
            let pick = f[0].split(separator: ",").compactMap { Int($0) }.filter { $0 < finished.count }.map { finished[$0] }
            let scale = Double(f[1])!
            var box = CGRect.null
            for s in pick { for g in s.segments { box = box.union(g.bounds) } }
            box = box.insetBy(dx: -2, dy: -2)
            let w = Int((box.width * scale).rounded(.up)), h = Int((box.height * scale).rounded(.up))
            var bm = InkBitmap(width: w, height: h)
            SDFRasterizer.draw(pick.map { var s = $0; s.color = InkColor(r: 0, g: 0, b: 0); return s }, into: &bm,
                               origin: box.origin, scale: scale)
            var pgm = Data("P5 \(w) \(h) 255\n".utf8)
            pgm.append(contentsOf: (0..<(w * h)).map { bm.rgba[$0 * 4] })
            try pgm.write(to: URL(fileURLWithPath: f[2]))
            print("BALL render \(w)x\(h)")
        }
    }
}
