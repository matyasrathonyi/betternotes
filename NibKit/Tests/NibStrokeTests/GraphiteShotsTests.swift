import CoreGraphics
import Foundation
import Testing
import NibStroke

/// Synthetic graphite sheets (CPU twin) for visual comparison; until the particle look was removed it sat above
/// each. Only runs with GRAPHITE_SHOTS=<dir>.
@Suite(.serialized) struct GraphiteShotsTests {
    typealias S = GraphiteSynth
    typealias R = GraphiteLookRender
    static let dir = ProcessInfo.processInfo.environment["GRAPHITE_SHOTS"]

    func pair(_ strokes: [[StrokePoint]], box: (Double, Double, Double, Double), ppp: Double) -> [[GraphiteShot]] {
        [[R.render(strokes, .graphite, box: box, ppp: ppp)]]
    }

    @Test(.enabled(if: dir != nil)) func sheets() throws {
        let d = Self.dir!
        try FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        // Writing at 61 +- 4 deg: zoom 1 and a zoom 4 crop.
        let wr = [S.writing(6, 14)]
        try R.writeSheet(pair(wr, box: (0, 0, 170, 28), ppp: 2) + pair(wr, box: (20, 4, 30, 20), ppp: 8), to: d + "/writing.png")
        // Altitude sweep 90 -> 15 deg, azimuth across and along.
        let across = [S.path(S.line((5, 20), (245, 20)), speed: { _ in 120 }, force: { _ in 1 }, alt: { 90 - 75 * $0 }, az: { _ in 90 })]
        let along = [S.path(S.line((5, 20), (245, 20)), speed: { _ in 120 }, force: { _ in 1 }, alt: { 90 - 75 * $0 }, az: { _ in 180 })]
        try R.writeSheet(pair(across, box: (0, 0, 250, 40), ppp: 2) + pair(along, box: (0, 0, 250, 40), ppp: 2), to: d + "/altitude-sweep.png")
        // Force ramp 0.05 -> 4, upright and 30 deg.
        let fu = [S.path(S.line((5, 20), (245, 20)), speed: { _ in 120 }, force: { 0.05 + 3.95 * $0 }, alt: { _ in 60 }, az: { _ in 40 })]
        let ft = [S.path(S.line((5, 20), (245, 20)), speed: { _ in 120 }, force: { 0.05 + 3.95 * $0 }, alt: { _ in 30 }, az: { _ in 90 })]
        try R.writeSheet(pair(fu, box: (0, 0, 250, 40), ppp: 2) + pair(ft, box: (0, 0, 250, 40), ppp: 2), to: d + "/force-ramp.png")
        // Shading 1, 2, 4 passes at 30 deg.
        var rows: [[GraphiteShot]] = [[]]
        for n in [1, 2, 4] {
            let s = S.shading(6, 6, 40, 26, passes: n)
            rows[0].append(R.render(s, .graphite, box: (0, 0, 52, 38), ppp: 4))
        }
        try R.writeSheet(rows, to: d + "/shading-30deg.png")
        // Crossing lines and cross-hatching.
        let cross = [S.path(S.line((10, 10), (70, 50)), speed: 120, force: 1, alt: 61, az: 40),
                     S.path(S.line((10, 50), (70, 10)), speed: 120, force: 1, alt: 61, az: 40),
                     S.shading(85, 8, 36, 36, passes: 1)[0], S.shading(85, 44, 36, 36, passes: 1, angle: -90)[0]]
        try R.writeSheet(pair(cross, box: (0, 0, 130, 54), ppp: 4), to: d + "/crossing.png")
        // Zoom set: the same 32 x 48 pt area at 0.5, 1, 2, 4, 8x, upscaled to one size.
        let zs = [S.path(S.line((2, 3), (30, 3)), speed: 120, force: 0.4, alt: 61, az: 40),
                  S.path(S.line((2, 7), (30, 7)), speed: 120, force: 1, alt: 61, az: 40),
                  S.path(S.line((2, 11), (30, 11)), speed: 120, force: 3, alt: 61, az: 40)]
            + S.shading(2, 14, 28, 16, passes: 1, force: 0.6) + S.shading(16, 32, 14, 14, passes: 3)
        var zrows: [[GraphiteShot]] = [[]]
        for z in [0.5, 1, 2, 4, 8] {
            let ppp = 2 * z, f = Int(16 / ppp)
            zrows[0].append(f > 1 ? R.up(R.render(zs, .graphite, box: (0, 0, 32, 48), ppp: ppp), f) : R.render(zs, .graphite, box: (0, 0, 32, 48), ppp: ppp))
        }
        try R.writeSheet(zrows, to: d + "/zoom-set.png")
        // The paper itself at 8x: a light 30 deg patch (grain) next to a hard one.
        try R.writeSheet([[R.render(S.shading(0, 0, 24, 14, passes: 1, force: 0.3), .graphite, box: (2, 2, 12, 10), ppp: 16),
                           R.render(S.shading(0, 0, 24, 14, passes: 1, force: 2.5), .graphite, box: (2, 2, 12, 10), ppp: 16)]],
                         to: d + "/grain-8x.png")
    }
}
