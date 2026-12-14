import CoreGraphics
import Foundation
import Testing
import NibStroke

/// The graphite pencil on synthetic strokes. Each test also failed on the earlier particle look until that look
/// was removed; the particles' numbers stay in the comments. Numbers in the prototype's column come from the
/// graphite prototype.
@Suite struct GraphiteModelTests {
    typealias S = GraphiteSynth
    typealias R = GraphiteLookRender

    // MARK: 1. One paper under every stroke

    func twoStrokeCorrelation(_ look: R.Look) -> Double {
        let a = R.render(S.shading(2, 2, 20, 20, passes: 1, force: 0.45), look, box: (6, 6, 12, 12), ppp: 8)
        let b = R.render(S.shading(22, 2, 20, 20, passes: 1, force: 0.45, angle: 90), look, box: (6, 6, 12, 12), ppp: 8)
        return R.correlation(a.a, b.a)
    }

    /// Two independent light strokes over one area share the paper's grain (prototype 0.988 vs -0.013).
    @Test func strokesShareThePaper() {
        let g = twoStrokeCorrelation(.graphite)
        print(String(format: "[graphite 1] two-stroke alpha correlation: graphite %.3f", g))
        #expect(g > 0.8)
    }

    // MARK: 2. Darkness ceiling

    func hardPasses(_ look: R.Look) -> GraphiteShot {
        R.render(S.shading(2, 2, 16, 16, passes: 8, alt: 61, az: 40, force: 3.5, pitch: 0.6), look, box: (6, 6, 8, 8), ppp: 4)
    }

    /// Eight hard passes in one place stay at or below 0.88 (prototype 0.880 vs 1.0).
    @Test func graphiteNeverGoesBlack() {
        let g = hardPasses(.graphite)
        print(String(format: "[graphite 2] 8 hard passes max / mean: graphite %.4f / %.3f", g.maxAlpha, g.mean))
        #expect(g.maxAlpha <= 0.885)
        #expect(g.maxAlpha <= GraphiteModel.standard.darkCap + 1e-9)
        // Crossing strokes too: the headroom rule holds across strokes.
        let cross = R.render([S.path(S.line((10, 10), (40, 40)), speed: 120, force: 3, alt: 61, az: 40),
                              S.path(S.line((10, 40), (40, 10)), speed: 120, force: 3, alt: 61, az: 40)],
                             .graphite, box: (20, 20, 10, 10), ppp: 8)
        #expect(cross.maxAlpha <= GraphiteModel.standard.darkCap + 1e-9)
    }

    // MARK: 3. Archard: ink per length follows force, not swept width

    func archard(_ look: R.Look) -> (across: Double, along: Double, wAcross: Double, wAlong: Double) {
        let c = R.render([S.path(S.line((5, 20), (85, 20)), speed: 120, force: 1, alt: 30, az: 90)], look, box: (20, 0, 50, 40), ppp: 4)
        let l = R.render([S.path(S.line((5, 20), (85, 20)), speed: 120, force: 1, alt: 30, az: 180)], look, box: (20, 0, 50, 40), ppp: 4)
        return (c.inkPerLength, l.inkPerLength, c.swath(0.1), l.swath(0.1))
    }

    /// At 30 deg, a pass across the azimuth and one along it lay about the same ink per length (within 25
    /// percent) although their widths differ 2x or more (prototype 2.11 vs 1.90, widths 5.0 vs 2.0 pt; particles
    /// 9.75 vs 3.07).
    @Test func inkPerLengthFollowsForceNotWidth() {
        let g = archard(.graphite)
        print(String(format: "[graphite 3] ink per length across / along (widths): graphite %.2f / %.2f (%.2f / %.2f pt)",
                     g.across, g.along, g.wAcross, g.wAlong))
        #expect(g.wAcross >= 2 * g.wAlong)
        #expect(abs(g.across / g.along - 1) <= 0.25)
    }

    // MARK: 4. Light force grainy, hard force solid

    func coreShare(_ look: R.Look, force: Double) -> Double {
        let s = R.render([S.path(S.line((4, 10), (40, 10)), speed: 120, force: force, alt: 61, az: 40)], look, box: (8, 9.7, 28, 0.6), ppp: 8)
        return Double(s.a.filter { $0 > 0.05 }.count) / Double(s.a.count)
    }

    /// The share of the line's core that holds graphite rises by at least 0.15 from force 0.25 to 3 (prototype
    /// 0.78 to 1.00; particles 0.92 to 0.95).
    @Test func lightForceIsGrainyHardForceSolid() {
        let g = (coreShare(.graphite, force: 0.25), coreShare(.graphite, force: 3))
        print(String(format: "[graphite 4] core inked share f 0.25 -> 3: graphite %.3f -> %.3f", g.0, g.1))
        #expect(g.1 - g.0 >= 0.15)
    }

    // MARK: 5. Continuous tilt (model level)

    /// Below 52 deg the long axis grows strictly as the Pencil tilts, and no footprint axis changes by more than
    /// 2 percent per 0.1 deg (step 1's binned tilt had plateaus and steps).
    @Test func tiltIsContinuous() {
        let m = GraphiteModel.standard, w = S.width
        var worst = 0.0, strict = true
        var prev = m.footprint(altitude: 52 * .pi / 180, width: w)
        for i in 1...399 {
            let alt = (52 - 0.1 * Double(i)) * .pi / 180
            let f = m.footprint(altitude: alt, width: w)
            if !(f.a > prev.a) { strict = false }
            if f.b < prev.b { strict = false }
            worst = max(worst, f.a / prev.a - 1, f.b / prev.b - 1)
            prev = f
        }
        print(String(format: "[graphite 5] 52 -> 12 deg: graphite strictly growing %@, worst step %.2f %% per 0.1 deg",
                     strict ? "yes" : "no", worst * 100))
        #expect(strict)
        #expect(worst <= 0.02)
    }

    // MARK: 6. Tone across zoom

    func zoomTones(_ look: R.Look) -> [Double] {
        let s = [S.path(S.line((2, 3), (30, 3)), speed: 120, force: 0.4, alt: 61, az: 40),
                 S.path(S.line((2, 7), (30, 7)), speed: 120, force: 1, alt: 61, az: 40),
                 S.path(S.line((2, 11), (30, 11)), speed: 120, force: 3, alt: 61, az: 40)]
            + S.shading(2, 14, 28, 16, passes: 1, force: 0.6) + S.shading(16, 32, 14, 14, passes: 3)
        return [0.5, 1, 2, 4, 8].map { z in
            let ppp = 2 * z
            let a = R.render(s, look, box: (0, 0, 32, 48), ppp: ppp)
            return a.crop(x0: Int(6 * ppp), y0: Int(16 * ppp), x1: Int(26 * ppp), y1: Int(28 * ppp)).mean
        }
    }

    /// The mean tone of a shaded patch stays within 1 darkness level from zoom 0.5 to 8 (prototype 0.25 vs 5.18).
    @Test func toneIsStableAcrossZoom() {
        let g = zoomTones(.graphite)
        let sg = ((g.max() ?? 0) - (g.min() ?? 0)) * R.levels
        print("[graphite 6] shaded tone at zoom 0.5 1 2 4 8: graphite " + g.map { String(format: "%.4f", $0) }.joined(separator: " ")
              + String(format: " (spread %.2f levels)", sg))
        #expect(sg <= 1)
    }

    // MARK: 7. Light speed response

    func inkAt(speed v: Double, _ look: R.Look) -> Double {
        let a = R.render([S.path(S.line((5, 15), (155, 15)), speed: v, force: 1, alt: 61, az: 40)], look, box: (0, 0, 160, 30), ppp: 2)
        return a.crop(x0: 80, y0: 0, x1: 240, y1: a.h).inkPerLength
    }

    /// Ink per length falls 5 to 12 percent from 100 to 1000 pt/s (prototype -8 percent; particles 0).
    @Test func fastStrokesAreSlightlyLighter() {
        let g = inkAt(speed: 1000, .graphite) / inkAt(speed: 100, .graphite) - 1
        print(String(format: "[graphite 7] ink per length 100 -> 1000 pt/s: graphite %+.1f %%", g * 100))
        #expect(g <= -0.05 && g >= -0.12)
    }

    // MARK: 8. Writing posture (guard; 52 to 90 deg must not widen)

    /// The footprint is bit-identical from 52 to 90 deg (stamps' axes equal), and the rendered line keeps its
    /// width at 16 px/pt (prototype: swath 0.875 pt, FWHM 0.75 pt at every altitude in that range).
    @Test func writingPostureDoesNotWiden() {
        let m = GraphiteModel.standard
        let up = m.footprint(altitude: .pi / 2, width: S.width)
        for d in stride(from: 52.0, through: 90.0, by: 0.5) {
            let f = m.footprint(altitude: d * .pi / 180, width: S.width)
            #expect(f.a == up.a && f.b == up.b && f.s == 0)
        }
        var rows: [String] = []
        var gw: [Double] = []
        for az in [40.0, 90.0, 180.0] {
            var gref: (Double, Double)?
            for alt in [90.0, 67, 61, 56, 52] {
                let line = [S.path(S.line((5, 15), (45, 15)), speed: 120, force: 1, alt: alt, az: az)]
                let st = GraphiteStamper.stamps(for: line[0], width: S.width)
                let mid = st.filter { $0.x > 15 && $0.x < 35 }
                #expect(Set(mid.map { $0.a }).count == 1 && Set(mid.map { $0.b }).count == 1)
                let g = R.render(line, .graphite, box: (20, 10, 10, 10), ppp: 16)
                gw.append(g.swath())
                if let r = gref { #expect(abs(g.swath() - r.0) <= 1.0 / 16 + 1e-9 && abs(g.fwhm - r.1) <= 1.0 / 16 + 1e-9) } else { gref = (g.swath(), g.fwhm) }
                rows.append(String(format: "az %.0f alt %.0f: graphite swath %.3f fwhm %.3f ink %.3f", az, alt, g.swath(), g.fwhm, g.inkPerLength))
            }
        }
        print("[graphite 8] " + rows.joined(separator: "\n[graphite 8] "))
        #expect(((gw.max() ?? 0) - (gw.min() ?? 0)) <= 1.0 / 16 + 1e-9)
    }

    // MARK: 9. Spacing does not change tone

    /// Ink per length moves under 1 percent across stamp spacing 0.05 to 0.2 (prototype -0.4 percent).
    @Test func spacingDoesNotChangeTone() {
        var ink: [Double] = []
        for sp in [0.05, 0.1, 0.15, 0.2] {
            var m = GraphiteModel.standard
            m.spacing = sp; m.spacingTilted = sp
            let a = R.render([S.path(S.line((5, 15), (95, 15)), speed: 120, force: 1, alt: 61, az: 40)], .graphite, box: (0, 0, 100, 30), ppp: 4, model: m)
            ink.append(a.crop(x0: 80, y0: 0, x1: 320, y1: a.h).inkPerLength)
        }
        print("[graphite 9] ink per length at spacing 0.05 0.1 0.15 0.2: " + ink.map { String(format: "%.4f", $0) }.joined(separator: " "))
        for v in ink { #expect(abs(v / ink[0] - 1) < 0.01) }
    }

    // MARK: 10. Prefix stability, lift, reload

    /// Live frames (settle window 6, two predicted points) are prefixes of the finished stamps; at the lift the
    /// last frame equals the finished entry.
    @Test func liveStampsArePrefixesAndTheLiftChangesNothing() {
        for pts in [S.writing(6, 14), S.shading(0, 0, 20, 12, passes: 2)[0], [S.writing(6, 14)[0]]] {
            let stroke = EngineStroke(tool: .pencil, color: .inkBlack, width: S.width, points: pts)
            let whole = GraphiteEntry(stroke: stroke).stamps
            var live = GraphiteLive(width: S.width)
            var prefixOK = true
            for n in stride(from: 1, through: pts.count, by: 3) {
                let body = Array(pts[0..<n])
                let predicted = n + 2 <= pts.count ? Array(pts[n..<(n + 2)]) : []
                let tail = Array(body.suffix(min(6, body.count))) + predicted
                live.update(body: body, settleCount: 6, tail: tail)
                if live.stamps != Array(whole.prefix(live.stamps.count)) { prefixOK = false }
            }
            live.update(body: pts, settleCount: 6, tail: Array(pts.suffix(min(6, pts.count))))
            live.setPreview(tail: Array(pts.suffix(min(6, pts.count))))
            let (entry, same) = live.finish(stroke)
            print("[graphite 10] \(pts.count) points: \(whole.count) stamps, live prefix \(prefixOK), lift equal \(same)")
            #expect(prefixOK)
            #expect(same)
            #expect(entry.stamps == whole)
        }
    }

    /// The stamps read every input as the container stores it: a stroke whose values went through those
    /// quantisers (positions and time Float32, force floored to thousandths, PencilKit's tilt grids) draws the
    /// same stamps. The real PencilKit round trip is GraphiteContainerTests (NibInkTests).
    @Test func storedInputsDrawTheSameStamps() {
        let g = PencilGrain.self
        for pts in [S.writing(6.123456789, 14.987654321), S.shading(0.3, 0.7, 20, 12, passes: 2, alt: 25, az: 133)[0]] {
            let stored = pts.map { p in
                StrokePoint(x: g.stored(p.x), y: g.stored(p.y), t: g.stored(p.t), r: g.stored(p.r), force: g.storedForce(p.force),
                            altitude: g.storedAltitude(p.altitude), azimuth: g.storedAzimuth(p.azimuth))
            }
            #expect(GraphiteStamper.stamps(for: pts, width: S.width) == GraphiteStamper.stamps(for: stored, width: S.width))
        }
    }

    /// A finger stroke draws upright at force 1 whatever its input says.
    @Test func fingerStrokesDrawUpright() {
        let pts = S.path(S.line((5, 5), (60, 5)), speed: 120, force: 0, alt: 90, az: 0)
        let st = GraphiteStamper.stamps(for: pts, width: S.width)
        let pen = GraphiteStamper.stamps(for: S.path(S.line((5, 5), (60, 5)), speed: 120, force: 1, alt: 90, az: 0), width: S.width)
        #expect(!st.isEmpty && st.count == pen.count)
        #expect(st.map(\.depth) == pen.map(\.depth))
    }

    /// Every stamp's values sit on the GPU format's grid (the twin draws what the GPU is given).
    @Test func stampsAreOnTheGPUGrid() {
        let st = GraphiteStamper.stamps(for: S.shading(0, 0, 20, 12, passes: 1, alt: 20, az: 200)[0], width: S.width)
        for s in st {
            #expect(Double(Float(s.x)) == s.x && Double(Float(s.y)) == s.y)
            func onGrid(_ v: Double, _ k: Double) -> Bool { abs((v * k).rounded() - v * k) < 1e-6 }
            #expect(onGrid(s.a, GraphiteStamp.axisQuantum) && onGrid(s.b, GraphiteStamp.axisQuantum))
            #expect(onGrid(s.depth, GraphiteStamp.depthQuantum) && onGrid(s.amount, GraphiteStamp.amountQuantum))
            #expect(s.depth <= 1 && s.amount < 4 && s.a < 64)
        }
    }
}
