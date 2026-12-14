import CoreGraphics
import Foundation
import Testing
import NibStroke

/// Eraser masks: the region maths the GPU and the CPU twins share.
@Suite struct InkMaskTests {
    /// A 200 x 100 rect at (0, 0) minus a circle of radius 25 at (100, 50): what one precision dab leaves.
    static func dabbed(centre: CGPoint = CGPoint(x: 100, y: 50), radius: CGFloat = 25) -> CGPath {
        let rect = CGPath(rect: CGRect(x: 0, y: 0, width: 200, height: 100), transform: nil)
        let hole = CGPath(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius, width: 2 * radius, height: 2 * radius),
                          transform: nil)
        return rect.subtracting(hole)
    }

    @Test func windingAndDistanceOfARectMinusACircle() {
        let m = InkMask(path: Self.dabbed())
        #expect(m.contains(CGPoint(x: 10, y: 10)))
        #expect(m.contains(CGPoint(x: 160, y: 50)))
        #expect(!m.contains(CGPoint(x: 100, y: 50)))      // the hole
        #expect(!m.contains(CGPoint(x: 110, y: 60)))
        #expect(!m.contains(CGPoint(x: 250, y: 50)))      // outside the rect
        // Distance to the hole's edge, within the flattening tolerance.
        #expect(abs(m.distance(to: CGPoint(x: 100, y: 50)) - 25) < 0.02)
        #expect(abs(m.signedDistance(to: CGPoint(x: 135, y: 50)) + 10) < 0.02)
        #expect(abs(m.signedDistance(to: CGPoint(x: 115, y: 50)) - 10) < 0.02)
    }

    @Test func coverageRampsAcrossTheEdgeLikeTheInkEdge() {
        let m = InkMask(path: Self.dabbed())
        let px = 0.25
        #expect(m.coverage(at: CGPoint(x: 140, y: 50), pixel: px) == 1)
        #expect(m.coverage(at: CGPoint(x: 110, y: 50), pixel: px) == 0)
        // On the edge: half, as the ink edge's ramp.
        #expect(abs(m.coverage(at: CGPoint(x: 125, y: 50), pixel: px) - 0.5) < 0.02)
    }

    @Test func visibleTestsTheInkCircle() {
        let m = InkMask(path: Self.dabbed())
        #expect(m.visible(CGPoint(x: 100, y: 50), radius: 26))   // reaches past the hole's edge
        #expect(!m.visible(CGPoint(x: 100, y: 50), radius: 24))
        #expect(m.visible(CGPoint(x: 10, y: 10), radius: 0.5))
    }

    /// The GPU's rule (reference winding plus crossings with the box's edges) equals the full winding everywhere in the
    /// box, also for boxes on the hole's edge, across it, and in corners.
    @Test func localWindingEqualsTheFullWinding() {
        let m = InkMask(path: Self.dabbed())
        var rng = Rng(5)
        let boxes = [CGRect(x: 70, y: 20, width: 12, height: 12), CGRect(x: 90, y: 22, width: 20, height: 6),
                     CGRect(x: -5, y: -5, width: 15, height: 15), CGRect(x: 60, y: 30, width: 80, height: 40),
                     CGRect(x: 120, y: 45, width: 9, height: 9), CGRect(x: 190, y: 40, width: 20, height: 20),
                     CGRect(x: 40, y: -6, width: 10, height: 12)]
        var checked = 0
        for box in boxes {
            let l = m.local(in: box)
            for _ in 0..<400 {
                let p = CGPoint(x: box.minX + rng.unit() * box.width, y: box.minY + rng.unit() * box.height)
                #expect(InkMask.winding(at: p, l) == m.winding(at: p), "box \(box) at \(p)")
                checked += 1
            }
        }
        #expect(checked == boxes.count * 400)
    }

    /// The grid's ring search and row lists give the same distance and winding as scanning every edge.
    @Test func gridSearchEqualsAFullScan() {
        let m = InkMask(path: Self.dabbed())
        var rng = Rng(9)
        func scan(_ p: CGPoint) -> Double {
            m.edges.map { e -> Double in
                let abx = Double(e.b.x - e.a.x), aby = Double(e.b.y - e.a.y), apx = Double(p.x - e.a.x), apy = Double(p.y - e.a.y)
                let l2 = abx * abx + aby * aby
                let t = l2 > 0 ? min(max((apx * abx + apy * aby) / l2, 0), 1) : 0
                return hypot(apx - t * abx, apy - t * aby)
            }.min()!
        }
        for _ in 0..<2000 {
            let p = CGPoint(x: -40 + rng.unit() * 280, y: -40 + rng.unit() * 180)
            #expect(abs(m.distance(to: p) - scan(p)) < 1e-9, "\(p)")
            let limited = m.distance(to: p, limit: 1.5)
            #expect(scan(p) < 1.5 ? abs(limited - scan(p)) < 1e-9 : limited >= 1.5 - 1e-9, "\(p)")
        }
        // Non-finite input is dropped, not trusted.
        let bad = InkMask(edges: [InkMask.Edge(a: CGPoint(x: 0, y: 0), b: CGPoint(x: CGFloat.nan, y: 1)),
                                  InkMask.Edge(a: CGPoint(x: 0, y: 0), b: CGPoint(x: 10, y: CGFloat.infinity))])
        #expect(bad.edges.isEmpty && !bad.contains(CGPoint(x: 1, y: 1)))
    }

    @Test func aTransformedMaskMovesWithTheStroke() {
        let t = CGAffineTransform(translationX: 40, y: -10).scaledBy(x: 2, y: 2)
        let m = InkMask(path: Self.dabbed()).transformed(t)
        #expect(!m.contains(CGPoint(x: 240, y: 90)))        // the hole's centre, moved and scaled
        #expect(m.contains(CGPoint(x: 240 + 60, y: 90)))
        #expect(abs(m.distance(to: CGPoint(x: 240, y: 90)) - 50) < 0.05)
    }

    @Test func strokesKeepTheirMaskThroughTransformsAndEraserCuts() throws {
        let pts = (0...200).map { i in StrokePoint(x: Double(i), y: 50, t: Double(i) / 240, r: 2) }
        var s = EngineStroke(tool: .ballPen, color: .inkBlack, width: 4, points: pts, mask: InkMaskPath(Self.dabbed()))
        #expect(s.pageMask != nil && !(s.pageMask!.contains(CGPoint(x: 100, y: 50))))
        s.transform = CGAffineTransform(translationX: 10, y: 0)
        #expect(!(s.pageMask!.contains(CGPoint(x: 110, y: 50))) && s.pageMask!.contains(CGPoint(x: 100 - 30, y: 50)))
        var other = s
        other.mask = nil
        #expect(other != s && other.pageMask == nil)
        // The standard and precision erasers cut pieces; each piece keeps the mask.
        let e = StrokeErasing.Eraser(points: [CGPoint(x: 40, y: 0), CGPoint(x: 40, y: 100)], radius: 5)
        let cut = try #require(StrokeErasing.cut(s, eraser: e))
        #expect(cut.count == 2 && cut.allSatisfy { $0.mask == s.mask && $0.pageMask == s.pageMask })
        let segs = try #require(StrokeErasing.removeSegments(s, eraser: e))
        #expect(!segs.isEmpty && segs.allSatisfy { $0.mask == s.mask })
    }

    /// The stroke eraser does not delete a masked stroke by touching only its hidden ink.
    @Test func strokeEraserIgnoresHiddenInk() {
        let pts = (0...200).map { i in StrokePoint(x: Double(i), y: 50, t: Double(i) / 240, r: 2) }
        let s = EngineStroke(tool: .ballPen, color: .inkBlack, width: 4, points: pts, mask: InkMaskPath(Self.dabbed()))
        let hidden = StrokeErasing.Eraser(points: [CGPoint(x: 100, y: 40), CGPoint(x: 100, y: 60)], radius: 3)
        let shown = StrokeErasing.Eraser(points: [CGPoint(x: 150, y: 40), CGPoint(x: 150, y: 60)], radius: 3)
        #expect(!StrokeErasing.touches(s, eraser: hidden))
        #expect(StrokeErasing.touches(s, eraser: shown))
        var plain = s
        plain.mask = nil
        #expect(StrokeErasing.touches(plain, eraser: hidden))
    }

    /// The CPU twins draw a masked stroke as its ink times the mask's coverage: paper in the hole, the unmasked
    /// stroke's pixels well inside the region.
    @Test func twinsDrawOnlyTheVisibleInk() {
        let pts = (0...200).map { i in StrokePoint(x: Double(i), y: 50, t: Double(i) / 240, r: 4) }
        let plain = EngineStroke(tool: .ballPen, color: .inkBlack, width: 8, points: pts)
        var masked = plain
        masked.mask = InkMaskPath(Self.dabbed())
        let scale = 2.0
        var a = InkBitmap(width: 440, height: 220), b = InkBitmap(width: 440, height: 220)
        SDFRasterizer.draw([plain], into: &a, origin: CGPoint(x: -10, y: -10), scale: scale)
        SDFRasterizer.draw([masked], into: &b, origin: CGPoint(x: -10, y: -10), scale: scale)
        func px(_ x: Double, _ y: Double) -> (Int, Int) { (Int((x + 10) * scale), Int((y + 10) * scale)) }
        // (ex, ey): the pixel whose centre is a quarter point outside the hole's edge (x 124.75).
        let (hx, hy) = px(100, 50), (vx, vy) = px(40, 50), (ex, ey) = px(124.7, 50)
        #expect(b.pixel(hx, hy) == (255, 255, 255))             // hidden: paper
        #expect(a.luminance(hx, hy) < 0.2)
        #expect(b.pixel(vx, vy) == a.pixel(vx, vy))             // well inside: the same pixel
        #expect(b.luminance(ex, ey) > a.luminance(ex, ey) + 0.2) // on the cut edge: part covered
        // The highlighter twin: no factor in the hole, the same factor well inside.
        let hlPlain = HighlightRasterizer.factorImage([plain], width: 440, height: 220, origin: CGPoint(x: -10, y: -10), scale: scale)
        let hlMasked = HighlightRasterizer.factorImage([masked], width: 440, height: 220, origin: CGPoint(x: -10, y: -10), scale: scale)
        #expect(hlMasked.pixel(hx, hy) == (255, 255, 255) && hlPlain.pixel(hx, hy) != (255, 255, 255))
        #expect(hlMasked.pixel(vx, vy) == hlPlain.pixel(vx, vy))
    }

    /// The graphite twin: a masked pencil stroke lays no graphite in the hole and the unmasked stroke's
    /// pixels well inside the region; the hole keeps no graphite share, so a later stroke across it draws there as on
    /// bare paper. The tiled export canvas draws the same pixels.
    @Test func graphiteTwinLaysNothingInTheHole() {
        func pencil(_ y: Double, slope: Double) -> EngineStroke {
            let pts = (0...150).map { i in
                StrokePoint(x: 20 + Double(i) * 1.1, y: y + slope * Double(i), t: Double(i) / 240, r: 2, force: 0.9, altitude: 1.0,
                            azimuth: 0.6)
            }
            return EngineStroke(tool: .pencil, color: .inkBlack, width: 4, points: pts)
        }
        let first = pencil(50, slope: 0), across = pencil(20, slope: 0.4)
        let mask = InkMask(path: Self.dabbed())
        let st = [GraphiteEntry(stroke: first).stamps, GraphiteEntry(stroke: across).stamps]
        let ink = InkColor.inkBlack
        let scale = 3.0, w = 600, h = 300, o = CGPoint.zero
        var model = GraphiteModel.standard
        model.minDepositPixelsPerPoint = 0
        let plain = GraphiteImage.rgba([(st[0], ink)], width: w, height: h, origin: o, scale: scale, model: model)
        let masked = GraphiteImage.rgba([(st[0], ink)], width: w, height: h, origin: o, scale: scale, model: model, masks: [mask])
        let both = GraphiteImage.rgba([(st[0], ink), (st[1], ink)], width: w, height: h, origin: o, scale: scale, model: model,
                                      masks: [mask, nil])
        let acrossAlone = GraphiteImage.rgba([(st[1], ink)], width: w, height: h, origin: o, scale: scale, model: model)
        var hidden = 0, inside = 0, insideDiff = 0, holeAcross = 0, holeAcrossDiff = 0
        for y in 0..<h {
            for x in 0..<w {
                let p = CGPoint(x: (Double(x) + 0.5) / scale, y: (Double(y) + 0.5) / scale), i = (y * w + x) * 4
                let d = mask.signedDistance(to: p)
                if d > 1, masked[i + 3] != 0 { hidden += 1 }
                if d < -1, plain[i + 3] != 0 {
                    inside += 1
                    if masked[i ..< i + 4] != plain[i ..< i + 4] { insideDiff += 1 }
                }
                if d > 1, acrossAlone[i + 3] != 0 {
                    holeAcross += 1
                    if both[i ..< i + 4] != acrossAlone[i ..< i + 4] { holeAcrossDiff += 1 }
                }
            }
        }
        #expect(inside > 1000 && holeAcross > 100, "inside \(inside), across the hole \(holeAcross)")
        #expect(hidden == 0, "\(hidden) graphite pixels in the hole")
        #expect(insideDiff == 0, "\(insideDiff) of \(inside) pixels inside differ from the unmasked stroke")
        #expect(holeAcrossDiff == 0, "\(holeAcrossDiff) of \(holeAcross) pixels of the later stroke in the hole differ")
        // The export canvas (tiles, the share kept per tile) draws the masked stroke's pixels too.
        let canvas = GraphiteCanvas(origin: o, scale: scale, model: model)
        if let r = canvas.draw([(st[0], ink)], masks: [mask]) {
            var differ = 0
            for y in 0..<r.height {
                for x in 0..<r.width {
                    let gx = r.x + x, gy = r.y + y
                    guard gx >= 0, gy >= 0, gx < w, gy < h else { continue }
                    let a = (y * r.width + x) * 4, b = (gy * w + gx) * 4
                    if r.rgba[a ..< a + 4] != masked[b ..< b + 4] { differ += 1 }
                }
            }
            #expect(differ == 0, "\(differ) canvas pixels differ from the layer's")
        } else {
            Issue.record("the canvas drew nothing")
        }
    }
}

private struct Rng {
    var s: UInt64
    init(_ seed: UInt64) { s = seed &* 0x9E37_79B9_7F4A_7C15 | 1 }
    mutating func unit() -> CGFloat {
        s ^= s << 13; s ^= s >> 7; s ^= s << 17
        return CGFloat(Double(s >> 11) / Double(1 << 53))
    }
}
