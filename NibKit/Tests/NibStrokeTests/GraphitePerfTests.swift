import CoreGraphics
import Foundation
import Testing
import NibStroke

/// Cost of the graphite pencil (the particle look it was compared with is gone): live
/// update time per frame, stamps per line and per shaded page, stamp memory, fragments at zoom 1. Prints a table; the expectations
/// are loose guards (run in release for timings: `swift test -c release -Xswiftc -enable-testing --filter GraphitePerf`).
@Suite(.serialized) struct GraphitePerfTests {
    typealias S = GraphiteSynth

    static var config: String {
        #if DEBUG
        "debug"
        #else
        "release"
        #endif
    }

    /// Frames of a live stroke: 240 Hz input, 120 Hz frames (2 new points a frame), settle window 6, 2 predicted.
    func liveTimes(_ pts: [StrokePoint], width: Double) -> (mean: Double, p95: Double, max: Double, stamps: Int) {
        var times: [Double] = []
        var gl = GraphiteLive(width: width)
        var n = 0
        while n < pts.count {
            n = min(pts.count, n + 2)
            let body = Array(pts[0..<n])
            let pred = n + 2 <= pts.count ? Array(pts[n..<(n + 2)]) : []
            let tail = Array(body.suffix(min(6, body.count))) + pred
            let t0 = DispatchTime.now().uptimeNanoseconds
            gl.update(body: body, settleCount: 6, tail: tail)
            times.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6)
        }
        let s = times.sorted()
        return (times.reduce(0, +) / Double(times.count), s[Int(Double(s.count - 1) * 0.95)], s.last ?? 0, gl.frameStamps.count)
    }

    @Test func liveUpdateCost() {
        // A 300 pt writing line (two squiggles) and a tilted shading stroke, at slots 2.4, 4 and 8.6.
        let writing = S.writing(6, 14) + S.writing(160, 14).map { var p = $0; p.t += 1.6; return p }
        let shade = S.shading(0, 0, 40, 26, passes: 2)[0]
        var rows: [String] = []
        for slot in [2.4, 4, 8.6] {
            let w = PencilGrain.lineWidth(slot: slot)
            for (name, pts) in [("writing 300 pt", writing), ("shading 30 deg", shade)] {
                _ = liveTimes(Array(pts.prefix(50)), width: w)   // warm up (paper not needed here)
                let g = liveTimes(pts, width: w)
                rows.append(String(format: "slot %.1f %@: graphite mean %.4f p95 %.4f max %.3f ms (%d stamps)",
                                   slot, name, g.mean, g.p95, g.max, g.stamps))
                #expect(g.p95 < 1.0)   // B3: 1 ms per live frame for the whole pencil pass
            }
        }
        print("[graphite perf \(Self.config)] live update per frame (120 Hz frames, 240 Hz input):\n  " + rows.joined(separator: "\n  "))
    }

    @Test func stampsAndMemory() {
        let w = S.width
        // 100 pt writing line, force 1, 61 deg.
        let line = S.path(S.line((5, 10), (105, 10)), speed: 120, force: 1, alt: 61, az: 40)
        let gLine = GraphiteStamper.stamps(for: line, width: w)
        // 60 x 60 pt patches extrapolated to a 612 x 792 pt page.
        let page = 612.0 * 792 / 3600
        let shaded = S.shading(0, 0, 60, 60, passes: 2)
        let hatch = S.shading(0, 0, 60, 60, passes: 1, alt: 61, az: 40, pitch: 0.8)
        func counts(_ s: [[StrokePoint]]) -> (g: Int, gFrag: Int, gRes: Int) {
            let g = s.map { GraphiteStamper.stamps(for: $0, width: w) }
            let (_, info) = GraphiteRasterizer.render(g, width: 140, height: 140, origin: CGPoint(x: -5, y: -5), scale: 2)
            return (g.reduce(0) { $0 + $1.count }, info.stampFragments, info.resolveFragments)
        }
        let sh = counts(shaded), ha = counts(hatch)
        let t0 = Date()
        let (_, lineInfo) = GraphiteRasterizer.render([gLine], width: 220, height: 40, origin: CGPoint(x: 0, y: 0), scale: 2)
        let twinMs = Date().timeIntervalSince(t0) * 1000
        func m(_ v: Double) -> String { String(format: "%.2f M", v / 1e6) }
        print("""
        [graphite perf \(Self.config)] stamps and memory (slot 2.4, zoom 1 = 2 px/pt):
          100 pt line: graphite \(gLine.count) stamps (\(lineInfo.stampFragments) + \(lineInfo.resolveFragments) fragments, twin \(String(format: "%.1f", twinMs)) ms)
          page shaded 30 deg, 2 passes: graphite \(m(Double(sh.g) * page)) stamps, \(m(Double(sh.g) * page * 24)) B
            fragments: graphite \(m(Double(sh.gFrag) * page)) stamp + \(m(Double(sh.gRes) * page)) resolve
          page hatched upright, legs 0.8 pt: graphite \(m(Double(ha.g) * page)) stamps
            fragments: graphite \(m(Double(ha.gFrag) * page)) stamp + \(m(Double(ha.gRes) * page)) resolve
          paper: \(String(format: "%.2f", Double(GraphitePaper.shared.memoryBytes) / 1_048_576)) MB, built in \(String(format: "%.2f", GraphitePaper.shared.buildSeconds)) s
        """)
        // Once a particle-look stamp was one particle and graphite stored fewer stamps (0.93 M against 24.0 M
        // a shaded page). A later version drew about 15 particles to a stamp quad (0.32 M), so the guard is graphite's
        // own count: the shaded page stays under 1.0 M stamps (0.93 M measured).
        #expect(Double(sh.g) * page < 1.0e6)
    }
}
