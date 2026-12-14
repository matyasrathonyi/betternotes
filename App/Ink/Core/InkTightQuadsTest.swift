import Foundation
import Metal
import NibStroke

/// Tight quads check (`-NibInkTightQuadsTest <output dir>`, DEBUG and NIB_INK field builds, simulator or iPad, never the Mac): generated strokes
/// drawn with today's stroke pipeline and with the tight one (`-inkCoreTightQuads`), both read back and compared byte for
/// byte; any differing pixel fails. Fixtures: round pens with radii from 0.12 to 18 pt in opaque and translucent
/// colours (straight lines, long smooth curves, zigzags with sharp turns, self-crossing loops), a brush with fast
/// radius changes, dots, the fountain pen's flat nib (left on today's path) and the 1500-stroke gate page;
/// cameras from 1 to 5 times the fit, frames at the 0.75 density floor, a non-square scale, fractional origins.
/// Per frame it also runs the counting form of the tight fragment (additive into a float target): fragments run with
/// today's quads and with the tight ones, neighbour distances today's join test evaluates and how many the box test
/// decides, plus the quads' pixel area on the CPU as a check of the counts. Writes `tightquads.txt` (one line per fixture and camera, then PASS
/// or FAIL) and exits.
enum InkTightQuadsTest {
    static func runIfRequested() {
        #if DEBUG || NIB_INK
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-NibInkTightQuadsTest") else { return }
        let arg = i + 1 < args.count ? args[i + 1] : "nib-ink-tight-quads-test"
        let dir = arg.hasPrefix("/") ? URL(fileURLWithPath: arg)
            : URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(arg)
        Task { @MainActor in
            let lines = run()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? (lines.joined(separator: "\n") + "\n").write(to: dir.appendingPathComponent("tightquads.txt"),
                                                              atomically: true, encoding: .utf8)
            for l in lines { print("NibInkTightQuadsTest \(l)") }
            exit(lines.last?.hasPrefix("PASS") == true ? 0 : 1)
        }
        #endif
    }

    #if DEBUG || NIB_INK
    /// One render target: page point at its top-left, pixels per point, size in pixels.
    private struct Frame {
        var origin: CGPoint
        var ppx: Double
        var ppy: Double
        var width: Int
        var height: Int

        var uniforms: InkGPUUniforms {
            InkGPUUniforms(origin: SIMD2(Float(origin.x), Float(origin.y)), pixelsPerPoint: SIMD2(Float(ppx), Float(ppy)),
                           viewSize: SIMD2(Float(width), Float(height)), pixel: Float(1 / ppx))
        }
    }

    private struct Camera {
        var name: String
        var ppx: Double
        var ppy: Double
        /// Offset of the first tile from the content's top-left (page points), so pixel centres fall off the grid.
        var shift = CGPoint(x: -0.37, y: -0.61)
    }

    /// Totals over the frames of one fixture and camera.
    private struct Tally {
        var frames = 0, pixels = 0, differing = 0, worst = 0, failures = 0
        var fragmentsToday = 0, fragmentsTight = 0, coveredToday = 0, coveredTight = 0
        var neighbours = 0, decided = 0, neighboursToday = 0
        var areaToday = 0.0, areaTight = 0.0

        mutating func add(_ o: Tally) {
            frames += o.frames; pixels += o.pixels; differing += o.differing; worst = max(worst, o.worst); failures += o.failures
            fragmentsToday += o.fragmentsToday; fragmentsTight += o.fragmentsTight
            coveredToday += o.coveredToday; coveredTight += o.coveredTight
            neighbours += o.neighbours; decided += o.decided; neighboursToday += o.neighboursToday
            areaToday += o.areaToday; areaTight += o.areaTight
        }

        /// No differing pixel, every draw done, and the counters agree between today's and the tight quads (same
        /// covered fragments, same join tests).
        var passes: Bool { differing == 0 && failures == 0 && coveredToday == coveredTight && neighbours == neighboursToday }

        func line(_ name: String) -> String {
            func pct(_ new: Double, _ old: Double) -> String { old > 0 ? String(format: "%+.1f%%", 100 * (new - old) / old) : "n/a" }
            let solvesToday = Double(fragmentsToday + neighbours), solvesTight = Double(fragmentsTight + neighbours - decided)
            return String(format: "%@: frames %ld, pixels %ld, differing %ld (worst channel %ld), failed draws %ld; fragments today %ld "
                          + "tight %ld (%@), CPU quad area today %.0f tight %.0f (%@); covered %ld / %ld; neighbour distances %ld, "
                          + "box decided %ld (%.1f%%); distance solves today %.0f tight %.0f (%@)",
                          name, frames, pixels, differing, worst, failures, fragmentsToday, fragmentsTight,
                          pct(Double(fragmentsTight), Double(fragmentsToday)), areaToday, areaTight, pct(areaTight, areaToday),
                          coveredToday, coveredTight, neighbours, decided,
                          neighbours > 0 ? 100 * Double(decided) / Double(neighbours) : 0,
                          solvesToday, solvesTight, pct(solvesTight, solvesToday))
        }
    }

    /// The fit on an 11 inch iPad Pro in portrait: a 612 pt page across 834 pt at 2 pixels per point.
    private static let fit = 834.0 * 2 / 612
    /// The same in landscape (1210 pt across).
    private static let landscapeFit = 1210.0 * 2 / 612
    private static let tile = 2048

    private static var cameras: [Camera] {
        var c = [Camera(name: "1 px/pt", ppx: 1, ppy: 1), Camera(name: "4/3 px/pt", ppx: 4.0 / 3, ppy: 4.0 / 3)]
        for z in [1.0, 1.5, 2, 3, 4, 5] { c.append(Camera(name: "fit x\(z)", ppx: fit * z, ppy: fit * z)) }
        for z in [1.3, 2.5, 5.0] {
            c.append(Camera(name: "fit x\(z) at 0.75", ppx: 0.75 * fit * z, ppy: 0.75 * fit * z, shift: CGPoint(x: -0.13, y: -0.29)))
        }
        c.append(Camera(name: "fit x2 non-square", ppx: 2 * fit, ppy: 2 * fit * 1.0004, shift: CGPoint(x: -0.5, y: -0.5)))
        c.append(Camera(name: "landscape fit", ppx: landscapeFit, ppy: landscapeFit))
        return c
    }

    @MainActor private static func run() -> [String] {
        guard let r = InkRenderer.shared, let library = r.device.makeDefaultLibrary() else { return ["FAIL no Metal renderer"] }
        // Each side is the app's own pipeline object where the switch selects it.
        var today: MTLRenderPipelineState? = r.strokePipeline
        var tight: MTLRenderPipelineState? = r.strokePipeline
        if InkRenderer.tightQuads {
            today = try? r.device.makeRenderPipelineState(descriptor: r.strokeDescriptor)
        } else {
            tight = InkRenderer.tightPipeline(r.device, library, r.strokeDescriptor)
        }
        // Counting: the same blend (source one, add) into a half float target, destination one: per pixel sums.
        guard let countBase = r.strokeDescriptor.copy() as? MTLRenderPipelineDescriptor else { return ["FAIL descriptor"] }
        countBase.colorAttachments[0].pixelFormat = .rgba16Float
        countBase.colorAttachments[0].destinationRGBBlendFactor = .one
        countBase.colorAttachments[0].destinationAlphaBlendFactor = .one
        guard let today, let tight,
              let countToday = InkRenderer.tightPipeline(r.device, library, countBase, vertex: "inkStrokeVertex", counting: true),
              let countTight = InkRenderer.tightPipeline(r.device, library, countBase, counting: true)
        else { return ["FAIL pipelines"] }
        let rig = Rig(r, today: today, tight: tight, countToday: countToday, countTight: countTight)
        var out = ["switch -inkCoreTightQuads \(InkRenderer.tightQuads ? "YES" : "off"): the app's stroke pipeline is \""
                   + (r.strokePipeline.label ?? "?") + "\"; device \(r.device.name)"]
        var failed: [String] = []
        var all = Tally()
        for (name, strokes) in fixtures() {
            let batch = r.makeBatch(strokes)
            guard batch.segmentCount > 0 else { failed.append("\(name) empty"); continue }
            let bounds = strokes.reduce(CGRect.null) { $0.union($1.bounds) }
            var fixture = Tally()
            for cam in cameras {
                var t = Tally()
                for frame in tiles(bounds, cam) { t.add(rig.check(batch, frame)) }
                out.append(t.line("\(name) [\(batch.segmentCount) pieces] \(cam.name)"))
                if !t.passes { failed.append("\(name) \(cam.name)") }
                fixture.add(t)
            }
            out.append(fixture.line("\(name) all cameras"))
            all.add(fixture)
        }
        // The 1500-stroke gate page: identity over the whole page, then one frame of window size per camera (the
        // fragment and skip ratios per frame).
        let page = gatePage()
        let batch = r.makeBatch(page)
        let pageRect = CGRect(x: 0, y: 0, width: 612, height: 792)
        for cam in [Camera(name: "fit", ppx: fit, ppy: fit), Camera(name: "landscape fit", ppx: landscapeFit, ppy: landscapeFit),
                    Camera(name: "fit x2", ppx: 2 * fit, ppy: 2 * fit), Camera(name: "fit x2 at 0.75", ppx: 1.5 * fit, ppy: 1.5 * fit),
                    Camera(name: "fit x5", ppx: 5 * fit, ppy: 5 * fit)] {
            var t = Tally()
            for frame in tiles(pageRect, cam) { t.add(rig.check(batch, frame)) }
            out.append(t.line("gate page [\(batch.segmentCount) pieces] whole page \(cam.name)"))
            if !t.passes { failed.append("gate page \(cam.name)") }
            all.add(t)
        }
        // Window frames (portrait 1668 x 2420 px, landscape 2420 x 1668 px) as the surface draws them: the page centred.
        let windows: [(String, Double, Int, Int)] = [("fit", fit, 1668, 2420), ("landscape fit", landscapeFit, 2420, 1668),
                                                      ("fit x2", 2 * fit, 1668, 2420), ("fit x2 at 0.75", 1.5 * fit, 1251, 1815)]
        for (name, d, w, h) in windows {
            let o = CGPoint(x: 306 - Double(w) / d / 2, y: 396 - Double(h) / d / 2)
            let t = rig.check(batch, Frame(origin: o, ppx: d, ppy: d, width: w, height: h))
            out.append(t.line("gate page one frame \(name) \(w)x\(h) px at \(String(format: "%.3f", d)) px/pt"))
            if !t.passes { failed.append("gate page frame \(name)") }
        }
        out.append(all.line("all fixtures"))
        out.append(failed.isEmpty ? "PASS" : "FAIL " + failed.joined(separator: ", "))
        return out
    }

    /// Frames of at most `tile` pixels a side covering `rect` (page points) at the camera.
    private static func tiles(_ rect: CGRect, _ cam: Camera) -> [Frame] {
        let x0 = rect.minX + cam.shift.x, y0 = rect.minY + cam.shift.y
        let wpx = Int(ceil((rect.maxX - x0) * cam.ppx)) + 1, hpx = Int(ceil((rect.maxY - y0) * cam.ppy)) + 1
        var out: [Frame] = []
        var y = 0
        while y < hpx {
            var x = 0
            while x < wpx {
                out.append(Frame(origin: CGPoint(x: x0 + Double(x) / cam.ppx, y: y0 + Double(y) / cam.ppy), ppx: cam.ppx,
                                 ppy: cam.ppy, width: min(tile, wpx - x), height: min(tile, hpx - y)))
                x += tile
            }
            y += tile
        }
        return out
    }

    // MARK: Fixtures

    private static let colors: [InkColor] = [.inkBlack, InkColor(r: 0.85, g: 0.12, b: 0.1),
                                             InkColor(r: 0.1, g: 0.3, b: 0.9, a: 0.5), InkColor(r: 0.1, g: 0.6, b: 0.2, a: 0.2)]
    /// Half widths, page points: under one pixel at every camera up to the fit, to thick.
    private static let radii: [Double] = [0.12, 0.2, 0.35, 0.6, 1.0, 1.6, 2.6, 4.5, 9, 18]

    private static func fixtures() -> [(String, [EngineStroke])] {
        [("round pens", pens(.ballPen, varying: false)), ("brush", pens(.brushPen, varying: true)), ("dots", dots()),
         ("fountain (flat nib)", fountain())]
    }

    /// Points along `path` (u in 0...1), radius `radius(u)`, nib angle `angle` in the azimuth.
    private static func points(_ n: Int, angle: Double = 0, radius: (Double) -> Double,
                               _ path: (Double) -> (Double, Double)) -> [StrokePoint] {
        (0..<n).map { k in
            let u = n > 1 ? Double(k) / Double(n - 1) : 0
            let (x, y) = path(u)
            return StrokePoint(x: x, y: y, t: 0.5 * u, r: radius(u), azimuth: angle)
        }
    }

    /// Per radius (row) and colour (column): a line, a zigzag, a loop and a figure eight in the cell; per radius a long
    /// curve across all columns. `varying`: the radius swings fast between 15 and 100 percent (swept circles).
    private static func pens(_ tool: EngineTool, varying: Bool) -> [EngineStroke] {
        var out: [EngineStroke] = []
        for (ri, r) in radii.enumerated() {
            let rad: (Double) -> Double = varying ? { u in r * (0.15 + 0.85 * (0.5 + 0.5 * cos(5 * .pi * u))) } : { _ in r }
            let y0 = 10 + Double(ri) * 32
            for (ci, color) in colors.enumerated() {
                let x0 = 10 + Double(ci) * 80
                let a = Double(ci) * 0.7 + Double(ri) * 0.3
                var shapes: [[StrokePoint]] = []
                shapes.append(points(ci % 2 == 0 ? 60 : 20, radius: rad) { u in
                    (x0 + 40 + 36 * (2 * u - 1) * cos(a), y0 + 16 + 14 * (2 * u - 1) * sin(a)) })
                shapes.append(points(90, radius: rad) { u in
                    (x0 + 4 + 72 * u, y0 + 4 + 24 * abs((u * 6).truncatingRemainder(dividingBy: 2) - 1)) })
                shapes.append(points(120, radius: rad) { u in
                    (x0 + 10 + 60 * u + 8 * cos(6 * .pi * u), y0 + 16 + 10 * sin(6 * .pi * u)) })
                shapes.append(points(80, radius: rad) { u in
                    (x0 + 40 + 30 * sin(2 * .pi * u), y0 + 16 + 12 * sin(4 * .pi * u)) })
                for p in shapes { out.append(EngineStroke(tool: tool, color: color, width: 2 * r, points: p)) }
            }
            out.append(EngineStroke(tool: tool, color: colors[ri % colors.count], width: 2 * r, points: points(400, radius: rad) { u in
                (10 + 320 * u, y0 + 16 + 12 * sin(4 * .pi * u + Double(ri))) }))
        }
        return out
    }

    /// Dots (one point), two points on top of each other, and strokes shorter than their radius.
    private static func dots() -> [EngineStroke] {
        var out: [EngineStroke] = []
        for (ri, r) in radii.enumerated() {
            for (ci, color) in colors.enumerated() {
                let x = 20 + Double(ci) * 80, y = 20 + Double(ri) * 32
                out.append(EngineStroke(tool: .ballPen, color: color, width: 2 * r,
                                        points: [StrokePoint(x: x + 0.3 * Double(ri), y: y + 0.17, t: 0, r: r)]))
                out.append(EngineStroke(tool: .ballPen, color: color, width: 2 * r,
                                        points: [StrokePoint(x: x + 25, y: y, t: 0, r: r), StrokePoint(x: x + 25, y: y, t: 0.01, r: r)]))
                out.append(EngineStroke(tool: .ballPen, color: color, width: 2 * r, points: points(3, radius: { _ in r }) { u in
                    (x + 50 + 0.2 * u, y + 0.1 * u) }))
            }
        }
        return out
    }

    /// The fountain pen's flat nib at three tip flatnesses: the tight pipeline must leave it exactly as today.
    private static func fountain() -> [EngineStroke] {
        var out: [EngineStroke] = []
        for (k, ratio) in [0.34, 0.67, 0.01].enumerated() {
            for (ri, r) in radii.enumerated() where ri % 2 == 1 {
                let y0 = 10 + Double(k) * 110 + Double(ri / 2) * 20
                for (ci, color) in colors.enumerated() {
                    let x0 = 10 + Double(ci) * 80
                    let p = points(90, angle: .pi / 4, radius: { _ in r }) { u in
                        (x0 + 4 + 72 * u, y0 + 4 + 16 * abs((u * 4).truncatingRemainder(dividingBy: 2) - 1)) }
                    out.append(EngineStroke(tool: .fountainPen, color: color, width: 2 * r, points: p, nibRatio: ratio))
                }
            }
        }
        return out
    }

    /// The gate page of `-NibInjectEngine 1500` on a 612 x 792 pt page (EditorViewController.injectEngineStrokes).
    private static func gatePage() -> [EngineStroke] {
        let style = StrokeStyle(tool: .ballPen, color: .inkBlack, width: 1.8, stabilization: 0)
        let w = 612.0, h = 792.0, wordWidth = 30.0, rowHeight = 16.0, margin = 40.0
        let perRow = max(1, Int((w - 2 * margin) / (wordWidth + 8)))
        return (0..<1500).compactMap { k in
            let rows = max(1, Int((h - 2 * margin - 20) / rowHeight))
            let row = k / perRow, col = k % perRow
            let x0 = margin + Double(col) * (wordWidth + 8)
            let y0 = margin + 20 + Double(row % rows) * rowHeight + Double(row / rows) * 5
            let loops = 3.0 + Double(k % 3)
            let s = SyntheticInk.stroke(name: "word", duration: 0.5, seed: UInt64(k + 1)) { u in
                let a = 2 * Double.pi * loops * u
                return (x0 + wordWidth * u + 3 * sin(a), y0 - 2 * sin(.pi * u) - 3 * (1 - cos(a)))
            }
            var b = StrokeBuilder(style: style)
            b.add(s.samples)
            return b.finish()
        }
    }

    // MARK: GPU

    @MainActor private final class Rig {
        let r: InkRenderer
        let today: MTLRenderPipelineState, tight: MTLRenderPipelineState
        let countToday: MTLRenderPipelineState, countTight: MTLRenderPipelineState
        /// Largest frame (a portrait or landscape window); smaller frames draw into the top-left part, as surfaces do.
        static let side = 2420
        private let a: MTLTexture?, b: MTLTexture?, counts: MTLTexture?
        private let ra: MTLBuffer?, rb: MTLBuffer?, rc: MTLBuffer?

        init(_ r: InkRenderer, today: MTLRenderPipelineState, tight: MTLRenderPipelineState,
             countToday: MTLRenderPipelineState, countTight: MTLRenderPipelineState) {
            self.r = r; self.today = today; self.tight = tight
            self.countToday = countToday; self.countTight = countTight
            a = r.makeColorTexture(width: Self.side, height: Self.side)
            b = r.makeColorTexture(width: Self.side, height: Self.side)
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: Self.side, height: Self.side,
                                                             mipmapped: false)
            d.usage = [.renderTarget]
            d.storageMode = .private
            counts = r.device.makeTexture(descriptor: d)
            ra = r.device.makeBuffer(length: Self.side * Self.side * 4, options: .storageModeShared)
            rb = r.device.makeBuffer(length: Self.side * Self.side * 4, options: .storageModeShared)
            rc = r.device.makeBuffer(length: Self.side * Self.side * 8, options: .storageModeShared)
        }

        /// Draws `batch` into `target` (cleared to transparent, as a surface frame) with `pipeline` and reads the frame
        /// into `readback` (`bytes` per pixel). False when the draw failed.
        private func draw(_ batch: InkBatch, _ pipeline: MTLRenderPipelineState, _ frame: Frame, _ target: MTLTexture,
                          readback: MTLBuffer, bytes: Int) -> Bool {
            guard let segs = batch.segments, let strokes = batch.strokes, let cb = r.queue.makeCommandBuffer() else { return false }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            pass.colorAttachments[0].storeAction = .store
            guard let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return false }
            var u = frame.uniforms
            enc.setViewport(MTLViewport(originX: 0, originY: 0, width: Double(frame.width), height: Double(frame.height),
                                        znear: 0, zfar: 1))
            enc.setRenderPipelineState(pipeline)
            enc.setVertexBuffer(segs, offset: 0, index: 0)
            enc.setVertexBytes(&u, length: MemoryLayout<InkGPUUniforms>.stride, index: 1)
            enc.setFragmentBuffer(segs, offset: 0, index: 0)
            enc.setFragmentBytes(&u, length: MemoryLayout<InkGPUUniforms>.stride, index: 1)
            enc.setFragmentBuffer(strokes, offset: 0, index: 2)
            InkRenderer.shared?.bindMasks(batch.masks, enc)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: batch.segmentCount)
            enc.endEncoding()
            guard let blit = cb.makeBlitCommandEncoder() else { return false }
            blit.copy(from: target, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                      sourceSize: MTLSize(width: frame.width, height: frame.height, depth: 1), to: readback,
                      destinationOffset: 0, destinationBytesPerRow: frame.width * bytes,
                      destinationBytesPerImage: frame.width * frame.height * bytes)
            blit.endEncoding()
            cb.commit()
            cb.waitUntilCompleted()
            return cb.status == .completed
        }

        /// A half-float value from its bits. Float16 is unavailable on Intel Macs (the x86_64 half of a Catalyst
        /// build), so there the bits are decoded by hand.
        private static func half(_ bits: UInt16) -> Double {
            #if arch(arm64)
            return Double(Float16(bitPattern: bits))
            #else
            let sign: Double = bits & 0x8000 != 0 ? -1 : 1
            let exponent = Int(bits >> 10 & 0x1F), mantissa = Double(bits & 0x3FF)
            switch exponent {
            case 0: return sign * mantissa * 0x1p-24
            case 0x1F: return mantissa == 0 ? sign * .infinity : .nan
            default: return sign * (1 + mantissa / 1024) * Double(sign: .plus, exponent: exponent - 15, significand: 1)
            }
            #endif
        }

        /// The counting fragment's four sums over the frame (each pixel's values are small whole numbers, exact in half).
        private func count(_ batch: InkBatch, _ pipeline: MTLRenderPipelineState, _ frame: Frame) -> [Int]? {
            guard let counts, let rc, draw(batch, pipeline, frame, counts, readback: rc, bytes: 8) else { return nil }
            let n = frame.width * frame.height
            let raw = UnsafeRawPointer(rc.contents())
            var sum = [0.0, 0.0, 0.0, 0.0]
            for i in 0..<n where raw.load(fromByteOffset: i * 8, as: UInt64.self) != 0 {
                for c in 0..<4 { sum[c] += Self.half(raw.load(fromByteOffset: i * 8 + c * 2, as: UInt16.self)) }
            }
            return sum.map { Int($0.rounded()) }
        }

        func check(_ batch: InkBatch, _ frame: Frame) -> Tally {
            var t = Tally()
            t.frames = 1
            guard let a, let b, let ra, let rb, frame.width <= Self.side, frame.height <= Self.side,
                  draw(batch, today, frame, a, readback: ra, bytes: 4),
                  draw(batch, tight, frame, b, readback: rb, bytes: 4) else { t.failures = 1; return t }
            let n = frame.width * frame.height
            t.pixels = n
            if memcmp(ra.contents(), rb.contents(), n * 4) != 0 {
                let pa = ra.contents().bindMemory(to: UInt8.self, capacity: n * 4)
                let pb = rb.contents().bindMemory(to: UInt8.self, capacity: n * 4)
                for i in 0..<n {
                    var d = 0
                    for c in 0..<4 { d = max(d, abs(Int(pa[i * 4 + c]) - Int(pb[i * 4 + c]))) }
                    if d > 0 { t.differing += 1; t.worst = max(t.worst, d) }
                }
            }
            guard let ct = count(batch, countToday, frame), let cn = count(batch, countTight, frame) else { t.failures = 1; return t }
            t.fragmentsToday = ct[0]; t.coveredToday = ct[1]; t.neighboursToday = ct[2]
            t.fragmentsTight = cn[0]; t.coveredTight = cn[1]; t.neighbours = cn[2]; t.decided = cn[3]
            (t.areaToday, t.areaTight) = Self.quadArea(batch, frame)
            return t
        }

        /// The pieces' quads in pixels, clipped to the frame, summed: today's grow and the tight grow, computed as the
        /// vertex stages do (float, chord frame).
        static func quadArea(_ batch: InkBatch, _ frame: Frame) -> (Double, Double) {
            guard let buf = batch.segments else { return (0, 0) }
            let segs = buf.contents().bindMemory(to: InkGPUSegment.self, capacity: batch.segmentCount)
            let u = frame.uniforms
            var today = 0.0, tight = 0.0
            for i in 0..<batch.segmentCount {
                let s = segs[i]
                let q1 = s.a, q2 = 2 * s.a + s.b
                let cl = (q2 * q2).sum().squareRoot()
                let ax = cl > 1e-6 ? q2 / cl : SIMD2<Float>(1, 0)
                let ay = SIMD2<Float>(-ax.y, ax.x)
                let p1 = SIMD2((q1 * ax).sum(), (q1 * ay).sum())
                let p2 = SIMD2(cl > 1e-6 ? cl : (q2 * ax).sum(), (q2 * ay).sum())
                let lo = pointwiseMin(SIMD2<Float>(0, 0), pointwiseMin(p1, p2)), hi = pointwiseMax(SIMD2<Float>(0, 0), pointwiseMax(p1, p2))
                let rmax = max(s.r0, max(s.r1, s.r2))
                for (k, margin) in [Float(1), (s.flags >> 16) == 0 ? 0.05 : 1].enumerated() {
                    let grow = rmax + (0.5 * u.ramp + margin) * u.pixel
                    // Strip order 0, 1, 3, 2 is the quad's outline.
                    let poly: [SIMD2<Double>] = [0, 1, 3, 2].map { vid in
                        let c = SIMD2<Float>(vid & 1 == 0 ? lo.x - grow : hi.x + grow, vid >> 1 == 0 ? lo.y - grow : hi.y + grow)
                        let rel = c.x * ax + c.y * ay
                        let pix = ((s.p0 - u.origin) + rel) * u.pixelsPerPoint
                        return SIMD2(Double(pix.x), Double(pix.y))
                    }
                    let a = clippedArea(poly, Double(frame.width), Double(frame.height))
                    if k == 0 { today += a } else { tight += a }
                }
            }
            return (today, tight)
        }

        /// Area of a convex polygon clipped to [0, w] x [0, h] (Sutherland and Hodgman, then the shoelace formula).
        static func clippedArea(_ poly: [SIMD2<Double>], _ w: Double, _ h: Double) -> Double {
            var p = poly
            let edges: [(SIMD2<Double>) -> Double] = [{ $0.x }, { w - $0.x }, { $0.y }, { h - $0.y }]
            for inside in edges {
                guard !p.isEmpty else { return 0 }
                var q: [SIMD2<Double>] = []
                for i in p.indices {
                    let a = p[i], b = p[(i + 1) % p.count]
                    let da = inside(a), db = inside(b)
                    if da >= 0 { q.append(a) }
                    if (da >= 0) != (db >= 0) { q.append(a + (b - a) * (da / (da - db))) }
                }
                p = q
            }
            var s = 0.0
            for i in p.indices { let a = p[i], b = p[(i + 1) % p.count]; s += a.x * b.y - b.x * a.y }
            return abs(s) / 2
        }
    }
    #endif
}
