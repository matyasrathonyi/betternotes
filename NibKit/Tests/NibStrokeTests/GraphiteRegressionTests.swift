import CoreGraphics
import Foundation
import Testing
import NibStroke

/// Graphite fixes. Each test fails on the earlier graphite code; the number it measured there is in the comment
/// (measured on that code, or on the same code with the old
/// behaviour switched back on where a switch exists).
@Suite(.serialized) struct GraphiteRegressionTests {
    typealias S = GraphiteSynth
    typealias R = GraphiteLookRender

    static var gpuModel: GraphiteModel { var m = GraphiteModel.standard; m.minDepositPixelsPerPoint = 0; return m }

    // MARK: 1. composite: graphite caps only against graphite and greys pen ink

    /// Opaque red pen ink under 12 graphite strokes: the graphite greys it (earlier screen blend: unchanged, R 255),
    /// and graphite alone over white never passes the cap.
    @Test func graphiteGreysPenInkAndCapsAgainstGraphiteOnly() {
        let ppp = 4.0, W = 100 * 4, H = 40 * 4
        var base = [Double](repeating: 0, count: W * H), baseRGB = [Double](repeating: 0, count: W * H * 3)
        // Red band y 18...22 pt (opaque).
        for y in Int(18 * ppp)..<Int(22 * ppp) { for x in 0..<W { base[y * W + x] = 1; baseRGB[(y * W + x) * 3] = 1 } }
        var layer = GraphiteRasterizer.Layer(width: W, height: H, base: base, baseRGB: baseRGB)
        var shade: [([GraphiteStamp], InkColor)] = []
        for i in 0..<12 {
            let x = 30 + Double(i) * 0.6
            let pts = S.path(S.line((x, 5), (x, 35)), speed: 120, force: 3, alt: 63, az: 40)
            shade.append((GraphiteStamper.stamps(for: pts, width: PencilGrain.lineWidth(slot: 4)), .inkBlack))
        }
        layer.draw(shade, origin: .zero, scale: ppp)
        var minR = 1.0, maxOverWhite = 0.0, maxG = 0.0
        for y in 0..<H {
            for x in Int(30 * ppp)..<Int(38 * ppp) {
                let i = y * W + x
                if base[i] == 1 { minR = min(minR, layer.rgb[i * 3]) } else { maxOverWhite = max(maxOverWhite, layer.alpha[i]) }
                maxG = max(maxG, layer.graphite[i])
            }
        }
        print("[graphite G2] red pen under 12 strokes: R down to \(Int((minR * 255).rounded()))/255; over white max alpha \(String(format: "%.4f", maxOverWhite)), max G \(String(format: "%.4f", maxG))")
        #expect(minR < 0.5)
        #expect(maxOverWhite <= GraphiteModel.standard.darkCap + 1e-9)
        #expect(maxG <= GraphiteModel.standard.darkCap + 0.001)
    }

    // MARK: 7. late force

    /// A tilted stroke whose every sample gets its final force (x 1.35) 24 to 60 ms after it, as UIKit sends it.
    /// The stroke stored at lift has every update that arrived by then; the live stamps must equal its stamps.
    /// The earlier code (no hold-back: `holdBack: 0`) stamps points 25 ms old and misses most updates.
    @Test func lateForceHoldBackMakesLiftEqualReload() {
        let strokes: [(String, [StrokePoint])] = [
            ("tilted 22deg", S.path(S.zigzag(5, 5, 30, 20, pitch: 2.5), speed: { _ in 220 }, force: { 1.2 + 0.8 * sin(5 * $0) },
                                     alt: { 22 + 6 * sin(3 * $0) }, az: { 20 + 40 * $0 })),
            ("hard upright", S.path(S.squiggle(5, 20, length: 80), speed: { 90 + 60 * $0 }, force: { 3.5 + 0.5 * sin(9 * $0) },
                                     alt: { _ in 70 }, az: { _ in 40 })),
        ]
        for (name, pts) in strokes {
            func delay(_ i: Int) -> Double { 0.024 + 0.036 * (0.5 + 0.5 * sin(Double(i) * 12.9898)) }
            func run(holdBack: Double) -> (match: Bool, worst: Double) {
                var live = GraphiteLive(width: S.width, holdBack: holdBack)
                var body: [StrokePoint] = []
                var n = 0
                while n < pts.count {
                    n = min(pts.count, n + 2)
                    let now = pts[n - 1].t
                    body = (0..<n).map { i in
                        var p = pts[i]
                        if p.t + delay(i) <= now { p.force *= 1.35 }
                        return p
                    }
                    live.update(body: body, settleCount: 6, tail: Array(body.suffix(min(6, body.count))))
                }
                live.setPreview(tail: Array(body.suffix(min(6, body.count))))
                let stroke = EngineStroke(tool: .pencil, color: .inkBlack, width: S.width, points: body)
                let (entry, same) = live.finish(stroke)
                let drawn = live.frameStamps
                let b = GraphiteImage.bounds(drawn).union(GraphiteImage.bounds(entry.stamps)).insetBy(dx: -1, dy: -1)
                let ppp = 4.0, w = Int(b.width * ppp), h = Int(b.height * ppp)
                let A = GraphiteRasterizer.alpha([drawn], width: w, height: h, origin: b.origin, scale: ppp)
                let B = GraphiteRasterizer.alpha([entry.stamps], width: w, height: h, origin: b.origin, scale: ppp)
                var worst = 0.0
                for i in A.indices { worst = max(worst, abs(A[i] - B[i]) * 255) }
                return (same, worst)
            }
            let old = run(holdBack: 0), new = run(holdBack: GraphiteLive.lateForceWait)
            print("[graphite G2] late force \(name): settle window only (9fc9dc5) lift equal \(old.match), worst \(String(format: "%.1f", old.worst))/255; hold-back 65 ms lift equal \(new.match), worst \(String(format: "%.1f", new.worst))/255")
            #expect(!old.match)
            #expect(new.match)
            #expect(new.worst == 0)
        }
    }

    // MARK: 5. paper repeat and light marks

    /// A uniformly shaded field against itself moved by the tile (64 pt) and by the second read's period (88.45 pt):
    /// an earlier version gave 0.999 at 64 pt.
    @Test func paperHasNoExactRepeat() {
        let ppp = 2.0
        let sc = S.shading(0, 0, 200, 70, passes: 2, alt: 30, az: 15, force: 0.6, pitch: 1.2)
        let a = R.render(sc, .graphite, box: (4, 6, 190, 58), ppp: ppp)
        func corr(dx: Int) -> Double {
            var x: [Double] = [], y: [Double] = []
            for r in 0..<a.h { for c in 0..<(a.w - dx) { x.append(a[c, r]); y.append(a[c + dx, r]) } }
            return R.correlation(x, y)
        }
        let c64 = corr(dx: 128), cq = corr(dx: Int((64 / GraphitePaper.secondScale * ppp).rounded())), c8 = corr(dx: 8)
        print("[graphite G2] shaded field corr: 64 pt \(String(format: "%.3f", c64)), 88.45 pt \(String(format: "%.3f", cq)), 4 pt \(String(format: "%.3f", c8))")
        #expect(c64 < 0.6)
        #expect(cq < 0.6)
    }

    /// Light tilted shading at 16 px/pt: flat cut-out islands. `plateau`: share of inked pixels within 10 percent
    /// of the brightest (earlier 0.65: two thirds of the mark at one saturated value; particle look 0.02).
    /// `flat`: the largest share within +-5 percent of the mark's range around one value (earlier 0.65, particle
    /// look 0.20). An absolute measure (+-0.05 of one alpha) was 0.69 here on the earlier version (66 percent elsewhere).
    @Test func lightMarksAreGraded() {
        func measure(_ s: GraphiteShot) -> (plateau: Double, flat: Double, absolute: Double) {
            let inked = s.a.filter { $0 > 0.02 }
            guard let mx = inked.max(), mx > 0 else { return (0, 0, 0) }
            func window(_ k: Double) -> Double {
                var hist = [Int](repeating: 0, count: 101)
                for v in inked { hist[min(Int((v * k * 100).rounded()), 100)] += 1 }
                var best = 0
                for c in 0...100 { best = max(best, hist[max(c - 5, 0)...min(c + 5, 100)].reduce(0, +)) }
                return Double(best) / Double(inked.count)
            }
            return (Double(inked.filter { $0 >= 0.9 * mx }.count) / Double(inked.count), window(1 / mx), window(1))
        }
        let sc = S.shading(2, 2, 24, 24, passes: 1, alt: 30, az: 15, force: 0.3, pitch: 1.2)
        let g = measure(R.render(sc, .graphite, box: (8, 8, 12, 12), ppp: 16))
        print(String(format: "[graphite G2] light marks at 16 px/pt: plateau %.2f, flat %.2f, absolute %.2f",
                     g.plateau, g.flat, g.absolute))
        #expect(g.plateau < 0.15)
        #expect(g.flat < 0.4)
    }

    // MARK: 4. tone across zoom with pans

    /// The review's scene and crop, zooms 0.5x to 8x (2 px/pt = 1x) at 3 pans and 2 page places (one crossing the
    /// 64 pt tile edge), for the twin and for the GPU's sampling (no supersampling): spread under 2 darkness
    /// levels each. The earlier code: 1.68 (twin) and 2.35 (GPU) with 0.37x included; see the printed per-zoom values.
    @Test func toneAcrossZoomWithPans() {
        let zooms = [0.5, 0.61, 0.73, 1, 1.37, 2, 2.71, 4, 5.53, 8]
        let pans: [(Double, Double)] = [(0, 0), (0.37, 0.61), (0.731, 0.137)]
        func scene(_ dx: Double, _ dy: Double) -> [[StrokePoint]] {
            let s = [S.path(S.line((2, 3), (30, 3)), speed: 120, force: 0.4, alt: 61, az: 40),
                     S.path(S.line((2, 7), (30, 7)), speed: 120, force: 1, alt: 61, az: 40),
                     S.path(S.line((2, 11), (30, 11)), speed: 120, force: 3, alt: 61, az: 40)]
                + S.shading(2, 14, 28, 16, passes: 1, force: 0.6) + S.shading(16, 32, 14, 14, passes: 3)
            return s.map { $0.map { p in StrokePoint(x: p.x + dx, y: p.y + dy, t: p.t, r: p.r, force: p.force, altitude: p.altitude, azimuth: p.azimuth) } }
        }
        for (mName, m) in [("twin", GraphiteModel.standard), ("gpu", Self.gpuModel)] {
            for ts in [(0.0, 0.0), (50.0, 40.0)] {
                let sc = scene(ts.0, ts.1)
                var tones: [Double] = []
                for z in zooms {
                    for p in pans {
                        let ppp = 2 * z
                        let box = (ts.0 - p.0, ts.1 - p.1, 32.0, 48.0)
                        let a = R.render(sc, .graphite, box: box, ppp: ppp, model: m)
                        let x0 = Int(((ts.0 + 6) - box.0) * ppp), x1 = Int(((ts.0 + 26) - box.0) * ppp)
                        let y0 = Int(((ts.1 + 16) - box.1) * ppp), y1 = Int(((ts.1 + 28) - box.1) * ppp)
                        tones.append(a.crop(x0: x0, y0: y0, x1: x1, y1: y1).mean)
                    }
                }
                let spread = ((tones.max() ?? 0) - (tones.min() ?? 0)) * R.levels
                print("[graphite G2] zoom tone \(mName) at \(ts): spread \(String(format: "%.2f", spread)) levels; per zoom (pan 0) " +
                      stride(from: 0, to: tones.count, by: pans.count).map { String(format: "%.4f", tones[$0]) }.joined(separator: " "))
                #expect(spread < 2)
            }
        }
    }

    // MARK: 6. resolve quads

    /// A long diagonal stroke's resolve covers its stamps' neighbourhood, not its bounding box (earlier code: the box,
    /// 460 x 740 pt; 0.14 ms per stroke on the M1).
    @Test func resolveQuadsFollowTheStroke() {
        let pts = S.path(S.line((70, 20), (530, 760), n: 2000), speed: 300, force: 1, alt: 61, az: 40)
        let st = GraphiteStamper.stamps(for: pts, width: S.width)
        let ppp = 2.0
        let box = GraphiteImage.bounds(st)
        let boxFragments = Int((Double(box.width) * ppp + 4) * (Double(box.height) * ppp + 4))
        let quads = GraphiteResolve.fragments(GraphiteResolve.rects(st), scale: ppp)
        print("[graphite G2] diagonal \(st.count) stamps: resolve box \(boxFragments) px, quads \(quads) px (\(String(format: "%.1f", 100 * Double(quads) / Double(boxFragments))) percent)")
        #expect(quads * 20 < boxFragments)
        // Groups align with chunks (8 to one), so a region redraw can take the rects of the chunks it draws.
        #expect(GraphiteChunk.size % GraphiteResolve.group == 0)
        // Dense back-and-forth shading: the group quads would overlap many times, so one box quad.
        let zig = GraphiteStamper.stamps(for: S.shading(0, 0, 60, 60, passes: 2)[0], width: S.width)
        let zr = GraphiteResolve.rects(zig)
        let uncollapsed = GraphiteResolve.rects(zig, collapse: false)
        print("[graphite G2] shaded patch \(zig.count) stamps: \(zr.count) quad (group quads would cover \(String(format: "%.1f", GraphiteResolve.area(uncollapsed) / GraphiteResolve.area(zr)))x its box)")
        #expect(zr.count == 1)
    }

    // MARK: export canvas

    /// The tiled export canvas draws exactly what one layer draws (tiles are a memory bound, not a look), and G
    /// carries from run to run: B after A on the canvas equals A and B in one layer.
    @Test func canvasTilesEqualOneLayerAndCarryGraphite() {
        let w = PencilGrain.lineWidth(slot: 4)
        let A = GraphiteStamper.stamps(for: S.path(S.line((10, 10), (110, 90)), speed: 150, force: 3, alt: 63, az: 40), width: w)
        let B = GraphiteStamper.stamps(for: S.path(S.line((10, 90), (110, 10)), speed: 150, force: 3, alt: 63, az: 40), width: w)
        let k = 3.0
        let canvas = GraphiteCanvas(origin: .zero, scale: k)
        guard let a = canvas.draw([(A, .inkBlack)]), let b = canvas.draw([(B, .inkBlack)]) else {
            Issue.record("nothing drawn"); return
        }
        // Composite the two run images (source-over) on a 130 x 100 pt grid.
        let W = 130 * 3, H = 100 * 3
        var img = [Double](repeating: 0, count: W * H)
        for r in [a, b] {
            for y in 0..<r.height {
                for x in 0..<r.width {
                    let X = r.x + x, Y = r.y + y
                    guard X >= 0, X < W, Y >= 0, Y < H else { continue }
                    let s = Double(r.rgba[(y * r.width + x) * 4 + 3]) / 255
                    img[Y * W + X] = s + (1 - s) * img[Y * W + X]
                }
            }
        }
        var one = GraphiteRasterizer.Layer(width: W, height: H)
        one.draw([(A, InkColor.inkBlack), (B, .inkBlack)], origin: .zero, scale: k)
        var worst = 0.0, maxA = 0.0
        for i in img.indices { worst = max(worst, abs(img[i] - one.alpha[i]) * 255); maxA = max(maxA, img[i]) }
        print("[graphite G2] canvas (2 runs, \(canvas.graphiteBytes / 1024) KB of G) vs one layer: worst \(String(format: "%.2f", worst))/255, max alpha \(String(format: "%.3f", maxA))")
        #expect(worst <= 2)
        #expect(maxA <= GraphiteModel.standard.darkCap + 2.0 / 255)
    }
}
