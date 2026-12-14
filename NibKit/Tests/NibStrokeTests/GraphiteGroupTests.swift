import CoreGraphics
import Foundation
import Testing
@testable import NibStroke

/// Pencil graphite r3 (b): the GPU draws 4 consecutive stamps of a stroke per quad and blends their summed amount
/// once, so the twin (and the export, which draws through it) must round the amount once per group, not per stamp,
/// with the groups counted from the stroke's first stamp wherever only part of a stroke is drawn.
@Suite struct GraphiteGroupTests {
    typealias S = GraphiteSynth

    /// 8 stamps centred on one pixel, each adding 2 m there: the deposit is half(half(4 x 2m) + half(4 x 2m)), the GPU's
    /// two group blends. Before (b) the twin rounded after every stamp (8 blends), which differs for this m.
    @Test func amountRoundsOncePerStampGroup() {
        let m = 0.1
        let s = GraphiteStamp(x: 0.5, y: 0.5, a: 0.4, b: 0.4, angle: 0, depth: 0.5, amount: m, skew: 0)
        var dep = GraphiteRasterizer.Deposit(width: 1, height: 1)
        var info = GraphiteRasterizer.Info()
        _ = dep.splat(Array(repeating: s, count: 8), group: { $0 / GraphiteRasterizer.stampGroup }, origin: .zero, scale: 1,
                      model: .standard, info: &info)
        let h = GraphiteRasterizer.half
        let group = h(4 * 2 * m)
        let grouped = h(h(group) + group)
        var perStamp = 0.0
        for _ in 0..<8 { perStamp = h(perStamp + h(2 * m)) }
        print("[graphite b] 8 stamps of 2 x \(m) at one pixel: twin \(dep.amount[0]), grouped \(grouped), per stamp \(perStamp)")
        #expect(GraphiteRasterizer.stampGroup == 4)
        #expect(grouped != perStamp)
        #expect(dep.amount[0] == grouped)
    }

    /// The export's canvas draws each 256 px tile from the stamps that reach it, a subset
    /// of each stroke. It must group them as the whole stroke does, so it equals one layer over the page exactly
    /// (an earlier version grouped the subset by its own index: 48, 11 and 5,548 pixels differed here, worst 1 level).
    @Test func canvasEqualsOneLayer() {
        let w = S.width, scale = 2.0, W = 612.0, H = 792.0
        let line = GraphiteStamper.stamps(for: S.path(S.line((20, 20), (580, 760), n: 2000), speed: 300, force: 1, alt: 61, az: 40), width: w)
        let slow = GraphiteStamper.stamps(for: S.path(S.line((20, 400), (580, 420), n: 2000), speed: 40, force: 2, alt: 50, az: 10), width: w)
        let zz = GraphiteStamper.stamps(for: S.path(S.zigzag(100, 100, 300, 200, pitch: 2, angle: 20), speed: 400, force: 2.5, alt: 35, az: 30),
                                        width: w * 2)
        var rows: [String] = []
        for (name, strokes) in [("long line", [(line, InkColor.inkBlack)]), ("slow heavy", [(slow, .inkBlack)]),
                                ("zigzag shading", [(zz, .inkBlack)]),
                                ("all three in one run", [(line, .inkBlack), (slow, .inkBlack), (zz, .inkBlack)])] {
            let pw = Int(W * scale), ph = Int(H * scale)
            let one = GraphiteImage.rgba(strokes, width: pw, height: ph, origin: .zero, scale: scale)
            guard let r = GraphiteCanvas(origin: .zero, scale: scale).draw(strokes) else {
                Issue.record("\(name): the canvas drew nothing")
                continue
            }
            var differ = 0, worst = 0, ink = 0
            for y in 0..<ph {
                for x in 0..<pw {
                    let i = (y * pw + x) * 4
                    let cx = x - r.x, cy = y - r.y
                    let inside = cx >= 0 && cx < r.width && cy >= 0 && cy < r.height
                    let c = (cy * r.width + cx) * 4
                    if one[i + 3] > 0 { ink += 1 }
                    var d = 0
                    for k in 0..<4 { d = max(d, abs(Int(one[i + k]) - Int(inside ? r.rgba[c + k] : 0))) }
                    if d > 0 { differ += 1; worst = max(worst, d) }
                }
            }
            rows.append("\(name): \(ink) ink px, \(differ) differ (worst \(worst))")
            #expect(ink > 1000)
            #expect(differ == 0, "\(name)")
        }
        print("[graphite b] canvas vs one layer at 2 px/pt: " + rows.joined(separator: "; "))
    }

    /// Region frames draw whole chunks of a stroke (`GraphiteChunk`): every chunk, of a finished stroke and of a live
    /// stroke as it grows, starts at a stamp group of the stroke, so a region frame groups the stamps as a full render.
    @Test func chunksStartAtStampGroups() {
        let pts = S.path(S.line((20, 20), (580, 760), n: 2000), speed: 300, force: 1, alt: 61, az: 40)
        let stroke = EngineStroke(tool: .pencil, color: .inkBlack, width: S.width, points: pts)
        let entry = GraphiteEntry(stroke: stroke)
        var starts = entry.chunks.map(\.range.lowerBound)
        var live = GraphiteLive(width: S.width)
        var n = 0
        while n < pts.count {
            n = min(pts.count, n + 7)
            let body = Array(pts[0..<n])
            live.update(body: body, settleCount: 6, tail: Array(body.suffix(min(6, body.count))))
            starts += live.chunks.map(\.range.lowerBound)
        }
        let off = starts.filter { $0 % GraphiteRasterizer.stampGroup != 0 }
        print("[graphite b] \(entry.stamps.count) stamps, \(entry.chunks.count) chunks; \(starts.count) chunk starts checked (finished and live), \(off.count) inside a group")
        #expect(entry.chunks.count > 2)
        #expect(entry.stamps.count % GraphiteChunk.size != 0)
        #expect(off.isEmpty)
    }
}
