import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import NibEditing
@testable import NibFormat

/// Import phase 4b in the shared geometry: `path` shapes, exact dashes, shadows, curved connectors through
/// middle points, patterned tape.
struct ObjectsV3GeometryTests {
    func header(_ id: String, _ f: CGRect) -> ObjectHeader { ObjectHeader(id: id, z: "a1", frame: Rect(f)) }

    @Test func pathShapesDrawHitAndVersion() {
        let contour = ShapeContour(closed: true, segments: [[0, 0], [1, 0], [0.5, 0.5, 1, 1], [0.9, 1.2, 0.1, 1.2, 0, 1]])
        var s = ShapeObject(header: header("S", CGRect(x: 100, y: 100, width: 200, height: 100)), shape: .path,
                            stroke: ShapeStroke(rgba: RGBA(red: 0, green: 0, blue: 0), width: 2), fill: RGBA(red: 1, green: 0, blue: 0),
                            contours: [contour])
        let p = ShapeGeometry.path(s, in: CGRect(s.header.frame))
        #expect(!ShapeGeometry.isOpen(s))
        #expect(p.contains(CGPoint(x: 150, y: 150)))
        #expect(p.boundingBoxOfPath.maxY > 200) // the last cubic bulges below the frame
        #expect(ShapeGeometry.hit(s, at: CGPoint(x: 150, y: 150)) && !ShapeGeometry.hit(s, at: CGPoint(x: 600, y: 600)))
        #expect(PageObjectEditing.version(of: .shape(s)) == 3)
        s.contours = [ShapeContour(closed: false, segments: [[0, 0], [1, 1]])]
        #expect(ShapeGeometry.isOpen(s))
    }

    /// Exact dash lengths and the shadow draw: a dashed line has gaps where solid has ink; the shadow darkens
    /// pixels beside the shape.
    @Test func dashesAndShadowRender() {
        func render(_ s: ShapeObject) -> [UInt8] {
            let ctx = CGContext(data: nil, width: 100, height: 40, bitsPerComponent: 8, bytesPerRow: 400,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ShapeGeometry.draw(s, in: ctx, rect: CGRect(s.header.frame), scale: 1)
            return Array(UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: UInt8.self), count: 400 * 40))
        }
        func alpha(_ px: [UInt8], _ x: Int, _ y: Int) -> UInt8 { px[y * 400 + x * 4 + 3] }
        var line = ShapeObject(header: header("L", CGRect(x: 0, y: 20, width: 100, height: 1)), shape: .line,
                               points: [[0, 0], [1, 0]], stroke: ShapeStroke(rgba: RGBA(red: 0, green: 0, blue: 0), width: 4,
                                                                            rounded: false), fill: nil)
        let solid = render(line)
        line.stroke?.dash = .dashed
        line.stroke?.dashLengths = [10, 10]
        let dashed = render(line)
        #expect(alpha(solid, 15, 20) > 200 && alpha(dashed, 5, 20) > 200 && alpha(dashed, 15, 20) == 0)
        var box = ShapeObject(header: header("B", CGRect(x: 20, y: 5, width: 40, height: 20)), shape: .rectangle,
                              stroke: nil, fill: RGBA(red: 1, green: 0, blue: 0))
        #expect(alpha(render(box), 70, 32) == 0)
        box.shadow = ShapeShadow(rgba: RGBA(red: 0, green: 0, blue: 0, alpha: 1), blur: 0, offset: [10, 10])
        // CoreGraphics' shadow offset is y up in a bitmap context: the shadow sits 10 px right of the box.
        let shadowed = render(box)
        #expect((0..<40).contains { alpha(shadowed, 65, $0) > 200 })
    }

    @Test func curvedConnectorThroughMiddlePointsFollowsItsEnds() {
        var c = Connectors.shape(from: CGPoint(x: 0, y: 100), to: CGPoint(x: 200, y: 100), route: .curved, start: nil, end: nil,
                                 stroke: ShapeStroke(rgba: RGBA(red: 0, green: 0, blue: 0), width: 2))
        Connectors.setPoints(&c, [CGPoint(x: 0, y: 100), CGPoint(x: 100, y: 0), CGPoint(x: 200, y: 100)])
        #expect(c.header.frame == Rect(x: 0, y: 0, w: 200, h: 100) && PageObjectEditing.version(of: .shape(c)) == 3)
        let path = ShapeGeometry.path(c, in: CGRect(c.header.frame))
        // The curve runs through the middle point (it is Hobby's curve, a smooth arch).
        var touches = false
        path.applyWithBlock { e in
            if e.pointee.type == .addCurveToPoint, abs(e.pointee.points[2].x - 100) < 1e-6, abs(e.pointee.points[2].y) < 1e-6 { touches = true }
        }
        #expect(touches)
        // The arrow arrives along the curve, pointing down-right at the end.
        let arrival = Connectors.arrival(c, in: CGRect(c.header.frame), back: 12)
        #expect(arrival.map { $0.direction.dx > 0 && $0.direction.dy > 0 } == true)
        // Both ends moved by (50, 30): the middle point moves with them.
        Connectors.setEnds(&c, CGPoint(x: 50, y: 130), CGPoint(x: 250, y: 130))
        let mid = Connectors.point(c.points![1], frame: c.header.frame, rotation: 0)
        #expect(abs(mid.x - 150) < 1e-6 && abs(mid.y - 30) < 1e-6)
        // One end moved: the arch turns and stretches with the chord, keeping its shape.
        Connectors.setEnds(&c, CGPoint(x: 50, y: 130), CGPoint(x: 450, y: 130))
        let mid2 = Connectors.point(c.points![1], frame: c.header.frame, rotation: 0)
        #expect(abs(mid2.x - 250) < 1e-6 && abs(mid2.y - (-70)) < 1e-6)
    }

    @Test func tapePatternAssetsTravelAndSurviveRewrites() throws {
        var t = TapeObject(header: header("T", CGRect(x: 0, y: 0, width: 100, height: 20)), points: [[0, 0.5], [1, 0.5]],
                           width: 20, rgba: RGBA(red: 1, green: 1, blue: 1), pattern: TapePattern(asset: "assets/p.png", scale: 2))
        let items: [(item: PageItem, aboveInk: Bool)] = [(.tape(t), true)]
        #expect(PageObjectEditing.assets(of: items) == ["assets/p.png"])
        let moved = PageObjectEditing.rehomingAssets(items, ["assets/p.png": "assets/q.png"]).items
        guard case .tape(let m) = moved[0].item else { Issue.record("type"); return }
        #expect(m.pattern?.asset == "assets/q.png" && m.pattern?.scale == 2)
        let missing = PageObjectEditing.rehomingAssets(items, [:])
        guard case .tape(let n) = missing.items[0].item else { Issue.record("type"); return }
        #expect(n.pattern == nil && missing.dropped == 0) // the strip stays, in its colour
        // A strip read and written back (moves, recolours) keeps its pattern.
        let strip = try #require(TapeStrip(.tape(t)))
        guard case .tape(let back) = strip.item else { Issue.record("type"); return }
        #expect(back.pattern == t.pattern)
        t.pattern = nil
        #expect(PageObjectEditing.version(of: .tape(t)) == 2)
    }

    /// The pattern tiles along the strip over its colour: a two-colour tile shows both colours in the band and
    /// nothing outside it.
    @Test func tapePatternRenders() {
        let tile = CGContext(data: nil, width: 20, height: 10, bitsPerComponent: 8, bytesPerRow: 0,
                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        tile.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)); tile.fill(CGRect(x: 0, y: 0, width: 10, height: 10))
        tile.setFillColor(CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)); tile.fill(CGRect(x: 10, y: 0, width: 10, height: 10))
        let ctx = CGContext(data: nil, width: 100, height: 40, bitsPerComponent: 8, bytesPerRow: 400,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        TapePatternDrawing.draw(points: [CGPoint(x: 0, y: 20), CGPoint(x: 100, y: 20)], width: 20,
                                color: CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), pattern: tile.makeImage(),
                                tile: TapePattern(asset: "assets/x.png"), in: ctx)
        let px = Array(UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: UInt8.self), count: 400 * 40))
        func rgba(_ x: Int, _ y: Int) -> [UInt8] { Array(px[(y * 400 + x * 4)..<(y * 400 + x * 4 + 4)]) }
        // Tile 40 x 20 pt (height = strip width): blue for 20 pt, then green, repeating.
        #expect(rgba(10, 20)[2] > 200 && rgba(10, 20)[1] < 50)
        #expect(rgba(30, 20)[1] > 200 && rgba(30, 20)[2] < 50)
        #expect(rgba(50, 20)[2] > 200)
        #expect(rgba(50, 2)[3] == 0 && rgba(50, 38)[3] == 0)
    }

    // MARK: Bounds and fixes

    /// 1: a file's huge shadow draws within 50 pt, and a shape view's bitmap stays within 4,096 px a side and 16 MP
    /// whatever the zoom.
    @Test func shadowAndBitmapAreBounded() {
        var s = ShapeObject(header: header("S", CGRect(x: 0, y: 0, width: 200, height: 200)), shape: .ellipse,
                            stroke: ShapeStroke(rgba: RGBA(red: 0, green: 0, blue: 0), width: 2), fill: nil)
        s.shadow = ShapeShadow(rgba: RGBA(red: 0, green: 0, blue: 0), blur: 545, offset: [-9_000, 300])
        #expect(s.shadow?.drawnBlur == 50 && s.shadow?.dx == -50 && s.shadow?.dy == 50)
        let zoom: CGFloat = 8
        let pad = ShapeGeometry.drawingPad(s, size: CGSize(width: 200 * zoom, height: 200 * zoom), scale: zoom)
        #expect(pad <= (2 + 2 + 150) * zoom)
        let size = CGSize(width: 200 * zoom + 2 * pad, height: 200 * zoom + 2 * pad)
        let k = ShapeGeometry.bitmapScale(for: size, screen: 2)
        #expect(max(size.width, size.height) * k <= 4096.5 && size.width * size.height * k * k <= 16_000_001)
        #expect(ShapeGeometry.bitmapScale(for: CGSize(width: 100, height: 100), screen: 2) == 2)
    }

    /// 1: the shadow keeps its size in page points at any bitmap scale (CoreGraphics takes blur in device pixels).
    @Test func shadowFollowsTheBitmapScale() {
        var s = ShapeObject(header: header("S", CGRect(x: 80, y: 80, width: 40, height: 40)), shape: .rectangle,
                            stroke: nil, fill: RGBA(red: 1, green: 0, blue: 0))
        s.shadow = ShapeShadow(rgba: RGBA(red: 0, green: 0, blue: 0), blur: 20, offset: [0, 0])
        var reach: [CGFloat] = []
        for k in [1, 4] as [CGFloat] {
            let n = Int(200 * k)
            let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.scaleBy(x: k, y: k)
            ShapeGeometry.draw(s, in: ctx, rect: CGRect(x: 80, y: 80, width: 40, height: 40), scale: 1)
            let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
            let edge = Int(80 * k)
            let px = (0..<edge).last { p[(n / 2) * n * 4 + (edge - 1 - $0) * 4 + 3] > 2 }.map { $0 + 1 } ?? 0
            reach.append(CGFloat(px) / k)
        }
        #expect(reach[0] > 15 && abs(reach[0] - reach[1]) < 2) // was 19 pt at 1x and 4.75 pt at 4x
    }

    /// Re-check 1: a wide shadow is drawn in a bitmap of its own with at most 32 px of blur, so a 60 pt ellipse with
    /// a 50 pt shadow draws quickly at every zoom (was 2.7 s at zoom 4 and 4.9 s at zoom 8 on the simulator).
    @Test func wideShadowDrawsQuicklyAtEveryZoom() {
        var s = ShapeObject(header: header("E", CGRect(x: 0, y: 0, width: 60, height: 60)), shape: .ellipse,
                            stroke: ShapeStroke(rgba: RGBA(red: 0, green: 0, blue: 0), width: 2), fill: RGBA(red: 1, green: 0.8, blue: 0.3))
        s.shadow = ShapeShadow(rgba: RGBA(red: 0, green: 0, blue: 0, alpha: 0.5), blur: 50, offset: [50, 50])
        for zoom in [1, 2, 4, 8] as [CGFloat] {
            let b = CGSize(width: 60 * zoom, height: 60 * zoom)
            let pad = ShapeGeometry.drawingPad(s, size: b, scale: zoom)
            let size = CGSize(width: b.width + 2 * pad, height: b.height + 2 * pad)
            let k = ShapeGeometry.bitmapScale(for: size, screen: 2)
            let ctx = CGContext(data: nil, width: Int(size.width * k), height: Int(size.height * k), bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.scaleBy(x: k, y: k)
            let t0 = Date()
            ShapeGeometry.draw(s, in: ctx, rect: CGRect(x: pad, y: pad, width: b.width, height: b.height), scale: zoom)
            #expect(Date().timeIntervalSince(t0) < 0.5, "zoom \(zoom)")
        }
    }

    /// Re-check 1 and 4: the shadow lies on the offset's side, reaches about one blur width, and ends inside the
    /// drawing pad (no hard edge where the view's bitmap ends).
    @Test func shadowSitsOnItsOffsetAndInsideThePad() {
        var s = ShapeObject(header: header("S", CGRect(x: 0, y: 0, width: 40, height: 40)), shape: .rectangle,
                            stroke: nil, fill: RGBA(red: 1, green: 0, blue: 0))
        s.shadow = ShapeShadow(rgba: RGBA(red: 0, green: 0, blue: 0), blur: 20, offset: [15, 0])
        let pad = ShapeGeometry.drawingPad(s, size: CGSize(width: 40, height: 40), scale: 1)
        let n = Int(40 + 2 * pad) * 2
        let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.scaleBy(x: 2, y: 2)
        ShapeGeometry.draw(s, in: ctx, rect: CGRect(x: pad, y: pad, width: 40, height: 40), scale: 1)
        let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
        let row = n / 2
        func alpha(_ x: Int) -> UInt8 { p[row * n * 4 + x * 4 + 3] }
        let left = Int(pad * 2), right = Int((pad + 40) * 2)
        let reachLeft = (0..<left).last { alpha(left - 1 - $0) > 2 }.map { CGFloat($0 + 1) / 2 } ?? 0
        let reachRight = (0..<(n - right)).last { alpha(right + $0) > 2 }.map { CGFloat($0 + 1) / 2 } ?? 0
        #expect(reachRight > reachLeft + 20) // shifted 15 right
        #expect(abs(reachRight - 35) < 5)     // offset 15 + blur 20
        #expect(alpha(n - 1) == 0 && alpha(0) == 0) // fades out before the pad ends
    }

    /// Re-check 3: outlines with many pieces are stroked flattened (about 20 times faster), close to the curve.
    @Test func manyPieceOutlinesStrokeFlattened() {
        let pts = (0..<128).map { HobbyCurve.Point(Double($0) * 6, $0 % 2 == 0 ? 0 : 600) }
        let cubics = HobbyCurve.cubics(pts, closed: true)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: cubics[0].p0.x, y: cubics[0].p0.y))
        for c in cubics {
            path.addCurve(to: CGPoint(x: c.p1.x, y: c.p1.y), control1: CGPoint(x: c.c1.x, y: c.c1.y), control2: CGPoint(x: c.c2.x, y: c.c2.y))
        }
        path.closeSubpath()
        #expect(ShapeGeometry.curvePieces(path) == 128 && 128 > ShapeGeometry.flattenAbove)
        let flat = ShapeGeometry.flattened(path, pixelsPerUnit: 2)
        #expect(ShapeGeometry.curvePieces(flat) == 0)
        let a = path.boundingBoxOfPath, b = flat.boundingBoxOfPath
        #expect(abs(a.minX - b.minX) < 2 && abs(a.maxX - b.maxX) < 2 && abs(a.minY - b.minY) < 2 && abs(a.maxY - b.maxY) < 2)
    }

    /// 3: a curved connector's curve is solved once and reused; past the point cap it draws as the plain curve.
    @Test func connectorCurvesAreCachedAndCapped() {
        var c = Connectors.shape(from: CGPoint(x: 0, y: 100), to: CGPoint(x: 200, y: 100), route: .curved, start: nil, end: nil,
                                 stroke: ShapeStroke(rgba: RGBA(red: 0, green: 0, blue: 0), width: 2))
        Connectors.setPoints(&c, [CGPoint(x: 0, y: 100), CGPoint(x: 77, y: 3), CGPoint(x: 133, y: 61), CGPoint(x: 200, y: 100)])
        let f = CGRect(c.header.frame)
        let key = Connectors.CurveCache.Key(points: c.points!, aspect: (Double(f.width / f.height) * 1_000_000).rounded() / 1_000_000)
        let a = ShapeGeometry.path(c, in: f)
        // Solved once and kept (other tests share the cache, so this checks the entry rather than a count).
        let cached = Connectors.CurveCache.shared.get(key)
        #expect(cached != nil)
        let b = ShapeGeometry.path(c, in: f.offsetBy(dx: 40, dy: 0))
        #expect(Connectors.CurveCache.shared.get(key) == cached)
        #expect(abs(a.boundingBoxOfPath.minX + 40 - b.boundingBoxOfPath.minX) < 1e-6)
        let many = (0..<(Connectors.maxCurvePoints + 1)).map { CGPoint(x: CGFloat($0) * 3, y: $0 % 2 == 0 ? 0 : 50) }
        Connectors.setPoints(&c, many)
        #expect(Connectors.throughCurve(c, in: CGRect(c.header.frame)) == nil)
    }

    /// 6: imported (exact) dash lengths are drawn as they are on closed outlines; Nib's own patterns still fit.
    @Test func exactDashesAreNotStretched() {
        var s = ShapeObject(header: header("R", CGRect(x: 0, y: 0, width: 103, height: 47)), shape: .rectangle,
                            stroke: ShapeStroke(rgba: RGBA(red: 0, green: 0, blue: 0), width: 2, dash: .dashed, dashLengths: [7, 5]),
                            fill: nil)
        let path = ShapeGeometry.path(s, in: CGRect(s.header.frame))
        #expect(ShapeGeometry.dashLengths(s, path: path, scale: 2) == [14, 10])
        s.stroke?.dashLengths = nil
        let fitted = ShapeGeometry.dashLengths(s, path: path, scale: 1) ?? []
        #expect(fitted.count == 2 && fitted != [8, 6]) // Nib's 4:3 pattern, fitted to the outline
    }

    /// 6: a giant pattern decodes at most 1,024 px on its longer side.
    @Test func patternDecodeIsCapped() {
        let ctx = CGContext(data: nil, width: 3000, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 3000, height: 100))
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        CGImageDestinationFinalize(dest)
        let src = CGImageSourceCreateWithData(data, nil)!
        let image = TapePatternDrawing.decodePattern(src)
        #expect(image.map { max($0.width, $0.height) } == 1024)
    }

    /// 4 and 5: only alive, on-screen GIFs play, at most the cap (most recent first); gone views are forgotten.
    @Test func gifPlaybackPlan() {
        typealias C = GIFPlaybackPlan.Candidate<Int>
        let wanted = [C(id: 1, alive: true, visible: true), C(id: 2, alive: true, visible: false),
                      C(id: 3, alive: false, visible: false), C(id: 4, alive: true, visible: true),
                      C(id: 5, alive: true, visible: true)]
        let a = GIFPlaybackPlan.next(wanted: wanted, playing: [2, 3], cap: 2, reduceMotion: false)
        #expect(Set(a.start) == [4, 5] && Set(a.stop) == [2, 3] && a.forget == [3])
        let b = GIFPlaybackPlan.next(wanted: wanted, playing: [4, 5], cap: 6, reduceMotion: false)
        #expect(b.start == [1] && b.stop.isEmpty)
        let c = GIFPlaybackPlan.next(wanted: wanted, playing: [1, 4], cap: 6, reduceMotion: true)
        #expect(c.start.isEmpty && Set(c.stop) == [1, 4])
        // A view that went away while playing stops even if it is no longer wanted.
        let d = GIFPlaybackPlan.next(wanted: [C](), playing: [9], cap: 6, reduceMotion: false)
        #expect(d.stop == [9])
    }
}
