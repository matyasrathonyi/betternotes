import CoreGraphics
import Foundation
import Testing
import NibStroke

/// A quick pressure switch (a kink and wobbles where a thick stroke drops to thin): the
/// Nib side of the width-slew measurement. Replays a field recording's fountain and brush Pencil
/// strokes as the app feeds them (`PenStartEndReplayTests.replay`, late updates included) and writes, per stroke, the
/// finished points (x, y, r), the accepted samples (x, y, r, force) and the raw samples (x, y, t, force) as JSON.
/// Runs only with NIB_FIELD_RECORDING and NIB_WIDTH_DUMP=<out.json>; the output is handwriting (research only).
@Suite struct PenWidthDumpTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NIB_FIELD_RECORDING"] != nil
                   && ProcessInfo.processInfo.environment["NIB_WIDTH_DUMP"] != nil))
    func dumpPressurePenStrokes() throws {
        let env = ProcessInfo.processInfo.environment
        let rec = try JSONDecoder().decode(InkRecording.self, from: Data(contentsOf: URL(fileURLWithPath: env["NIB_FIELD_RECORDING"]!)))
        var out: [[String: Any]] = []
        for (i, s) in rec.strokes.enumerated() where s.touchType == "pencil" {
            guard let (style, tuning) = PenStartEndReplayTests.setup(s) else { continue }
            let (pts, b, _) = PenStartEndReplayTests.replay(s, style: style, tuning: tuning)
            out.append(["index": i, "tool": s.tool, "width": s.width, "zoom": s.pageScale ?? 1,
                        "pageWidth": PenStartEndReplayTests.pageWidth(s),
                        "points": pts.map { [$0.x, $0.y, $0.r] },
                        "accepted": b.acceptedPoints.map { [$0.x, $0.y, $0.r, $0.force] },
                        "raw": s.events.filter { $0.kind == .sample }.map { [$0.x, $0.y, $0.t, $0.force ?? 0] }])
        }
        try JSONSerialization.data(withJSONObject: ["strokes": out]).write(to: URL(fileURLWithPath: env["NIB_WIDTH_DUMP"]!))
        print("WIDTH dumped \(out.count) strokes")
    }

    /// The finished stroke `index` as the screen draws it (`SDFRasterizer`, the Metal renderer's CPU twin), cropped
    /// to the points between arc `a0` and `a1` (page points), at `scale` pixels per page point, as a binary PGM.
    /// NIB_NECK_RENDER="index:a0:a1:scale:out.pgm" with NIB_FIELD_RECORDING.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NIB_FIELD_RECORDING"] != nil
                   && ProcessInfo.processInfo.environment["NIB_NECK_RENDER"] != nil))
    func renderNeck() throws {
        let env = ProcessInfo.processInfo.environment
        let f = env["NIB_NECK_RENDER"]!.split(separator: ":").map(String.init)
        let index = Int(f[0])!, a0 = Double(f[1])!, a1 = Double(f[2])!, scale = Double(f[3])!
        let rec = try JSONDecoder().decode(InkRecording.self, from: Data(contentsOf: URL(fileURLWithPath: env["NIB_FIELD_RECORDING"]!)))
        let s = rec.strokes[index]
        guard let (style, tuning) = PenStartEndReplayTests.setup(s) else { return }
        let (_, b, _) = PenStartEndReplayTests.replay(s, style: style, tuning: tuning)
        guard var stroke = b.finish() else { return }
        stroke.color = .inkBlack
        var arc = 0.0, minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
        for (k, p) in stroke.points.enumerated() {
            if k > 0 { arc += hypot(p.x - stroke.points[k - 1].x, p.y - stroke.points[k - 1].y) }
            guard arc >= a0, arc <= a1 else { continue }
            minX = min(minX, p.x - p.r); minY = min(minY, p.y - p.r); maxX = max(maxX, p.x + p.r); maxY = max(maxY, p.y + p.r)
        }
        let w = Int(((maxX - minX + 2) * scale).rounded(.up)), h = Int(((maxY - minY + 2) * scale).rounded(.up))
        var bm = InkBitmap(width: w, height: h)
        SDFRasterizer.draw([stroke], into: &bm, origin: CGPoint(x: minX - 1, y: minY - 1), scale: scale)
        var pgm = Data("P5 \(w) \(h) 255\n".utf8)
        pgm.append(contentsOf: (0..<(w * h)).map { bm.rgba[$0 * 4] })
        try pgm.write(to: URL(fileURLWithPath: f[4]))
        // The drawn edge against the exact sweep (circles every 0.002 of each piece): at points within 0.3 pt of
        // the sweep's edge, how far the union of the pieces' distances is from the sweep's, now and with the
        // radius at the foot point alone (the earlier shaping), as a share of the local radius.
        let segs = stroke.segments.filter { $0.bounds.intersects(CGRect(x: minX - 1, y: minY - 1, width: maxX - minX + 2, height: maxY - minY + 2)) }
        let circles = segs.flatMap { sg in (0...500).map { i -> (CGPoint, Double) in
            let t = Double(i) / 500; return (sg.point(at: t), sg.radius(at: t)) } }
        var worstNew = 0.0, worstOld = 0.0, n = 0
        let step = 0.1
        var y = minY
        while y <= maxY {
            var x = minX
            while x <= maxX {
                let p = CGPoint(x: x, y: y)
                var exact = Double.infinity, rr = 0.0
                for c in circles {
                    let d = hypot(p.x - c.0.x, p.y - c.0.y) - c.1
                    if d < exact { exact = d; rr = c.1 }
                }
                if abs(exact) < 0.3 {
                    var now = Double.infinity, old = Double.infinity
                    for sg in segs {
                        now = min(now, sg.signedDistance(to: p))
                        let q = sg.nearest(to: p); old = min(old, q.distance - sg.radius(at: q.t))
                    }
                    worstNew = max(worstNew, abs(now - exact) / rr); worstOld = max(worstOld, abs(old - exact) / rr); n += 1
                }
                x += step
            }
            y += step
        }
        print("NECK nib ratio \(stroke.nibRatio)")
        print(String(format: "NECK %dx%d; edge against the exact sweep at %d points: max %.3f of r now, %.3f with the foot radius", w, h, n, worstNew, worstOld))
    }
}
