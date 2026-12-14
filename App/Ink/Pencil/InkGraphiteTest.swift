import CoreGraphics
import Foundation
import Metal
import NibStroke

/// Graphite pencil checks, DEBUG only; `-NibHighlightTest pencil` runs them:
/// the GPU pass against the CPU twin (`GraphiteRasterizer`) on writing, force ramps, an altitude sweep, overlapping
/// shading and eight hard passes, and graphite over a band of opaque red pen ink, at 1x, 2x and 8x zoom; pass
/// at most 2 levels (of 255, every channel) on all but one pixel in a thousand, and graphite alone never above the
/// 0.88 ceiling. Devices that cannot build the pass (no framebuffer fetch) report the plain fallback and skip.
/// Scratch harness numbers on an M1 Mac.
enum InkGraphiteTest {
    #if DEBUG
    @MainActor static func selfTest() -> [String] {
        guard let r = InkRenderer.shared, let lib = r.device.makeDefaultLibrary() else { return ["FAIL no Metal"] }
        var out: [String] = []
        var ok = true
        out.append("graphite: device " + (InkGraphitePass.unsupported(r.device).map { "cannot draw graphite (\($0)): pencil strokes draw plain" } ?? "draws graphite"))
        let w = PencilGrain.lineWidth(slot: 2.4)
        func line(_ p0: CGPoint, _ p1: CGPoint, force: (Double) -> Double, alt: (Double) -> Double, az: Double) -> [StrokePoint] {
            let n = max(Int(hypot(p1.x - p0.x, p1.y - p0.y) / 0.5), 2)
            return (0...n).map { i in
                let u = Double(i) / Double(n)
                return StrokePoint(x: p0.x + (p1.x - p0.x) * u, y: p0.y + (p1.y - p0.y) * u, t: Double(i) / 240, r: w / 2,
                                   force: force(u), altitude: alt(u) * .pi / 180, azimuth: az * .pi / 180)
            }
        }
        func zigzag(_ x0: Double, _ y0: Double, _ ww: Double, _ hh: Double, pitch: Double, force: Double, alt: Double, az: Double) -> [StrokePoint] {
            var pts: [StrokePoint] = []
            var t = 0.0
            for leg in 0..<Int(ww / pitch) {
                for k in 0..<40 {
                    let u = Double(k) / 39
                    let y = leg % 2 == 0 ? hh * u : hh * (1 - u)
                    pts.append(StrokePoint(x: x0 + Double(leg) * pitch + pitch * 0.5 * pow(u, 6), y: y0 + y, t: t, r: w / 2,
                                           force: force, altitude: alt * .pi / 180, azimuth: az * .pi / 180))
                    t += 1.0 / 240
                }
            }
            return pts
        }
        let scenes: [[[StrokePoint]]] = [
            [line(CGPoint(x: 5, y: 10), CGPoint(x: 120, y: 30), force: { 0.6 + 0.6 * sin(9 * $0) }, alt: { 61 + 4 * sin(5 * $0) }, az: 40),
             line(CGPoint(x: 5, y: 20), CGPoint(x: 120, y: 20), force: { 0.05 + 3.95 * $0 }, alt: { _ in 60 }, az: 40),
             line(CGPoint(x: 5, y: 34), CGPoint(x: 120, y: 34), force: { _ in 1 }, alt: { 90 - 75 * $0 }, az: 90)],
            [zigzag(10, 50, 40, 26, pitch: 1.6, force: 0.9, alt: 30, az: 15), zigzag(12, 52, 40, 26, pitch: 1.6, force: 0.5, alt: 30, az: 100),
             zigzag(70, 50, 16, 16, pitch: 0.6, force: 3.5, alt: 61, az: 40), zigzag(70, 50, 16, 16, pitch: 0.6, force: 3.5, alt: 61, az: 40)],
        ]
        let colors = r.device.makeBuffer(length: 16 * 8, options: .storageModeShared)!
        let ink = InkColor.inkBlack
        for i in 0..<8 {
            var c = SIMD4<Float>(Float(ink.r), Float(ink.g), Float(ink.b), 1)
            (colors.contents() + i * 16).copyMemory(from: &c, byteCount: 16)
        }
        if InkGraphitePass.unsupported(r.device) == nil {
            if let pass = InkGraphitePass(device: r.device, library: lib, colorFormat: InkRenderer.colorFormat) {
                var offGrouped = 0, offPerStamp = 0
                for (si, strokes) in scenes.enumerated() {
                    for ppp in [2.0, 4, 16] {
                        for pen in [false, true] where !(pen && si == 1) {
                            let box = CGRect(x: 0, y: si == 0 ? 0 : 46, width: 130, height: si == 0 ? 44 : 36)
                            let res = compare(pass, strokes, box: box, ppp: ppp, colors: colors, renderer: r, penBand: pen)
                            let good = res.over2 * 1000 <= max(res.inked, 1) && res.maxAlpha <= 225
                            ok = ok && good
                            out.append(String(format: "%@ graphite scene %d%@ at %.0f px/pt: %d stamps, %d ink pixels, worst %d levels, %d over 2, max graphite alpha %d; differs from the grouped twin in %d px, the per-stamp twin in %d px",
                                              good ? "ok" : "BAD", si, pen ? " over red pen" : "", ppp, res.stamps, res.inked, res.worst, res.over2, res.maxAlpha,
                                              res.offGrouped, res.offPerStamp))
                            if si == 0 && ppp == 16 {
                                offGrouped += res.offGrouped
                                offPerStamp += res.offPerStamp
                            }
                        }
                    }
                }
                // The twin's per-stamp rounding is within the 2-level gate above too, so this ties the
                // GPU's grouping to the twin's: in scene 0 at 16 px/pt (many stamps over each pixel, little else
                // between GPU and twin) the GPU must match the grouped twin in clearly more pixels than the per-stamp
                // one (M1: 160 against 3,109 px differ). Scene 1 is not used: it reaches the darkness cap, where GPU
                // and twin differ by a level in a third of the pixels whichever way the amounts round.
                let grouped = offPerStamp > 0 && offGrouped * 4 <= offPerStamp
                ok = ok && grouped
                out.append("\(grouped ? "ok" : "BAD") graphite grouping: scene 0 at 16 px/pt, the GPU differs from the grouped twin (4 stamps a blend) in \(offGrouped) px and from the per-stamp twin in \(offPerStamp) px (gate: at most a quarter)")
                let perf = longLines(pass, colors: colors, renderer: r)
                ok = ok && perf.ok
                out.append(perf.line)
                let left = leftovers(pass, scenes[0], colors: colors, renderer: r)
                ok = ok && left.ok
                out.append(left.line)
            } else {
                ok = false
                out.append("BAD graphite: no pipelines")
            }
        }
        // Graphite in the app's real pass, the plain fallback where it cannot draw, and the frame hash (graphite's
        // pixels as before the old pencil look was removed).
        let surface = InkGraphiteSurfaceTest.run()
        out += surface.lines
        ok = ok && surface.ok
        if InkGraphitePass.unsupported(r.device) == nil {
            // Every stamp range drawn above (scenes, perf, and with the graphite look the surface's
            // finished strokes, region chunks and live strokes) started at a stamp group of its stroke.
            let aligned = InkGraphitePass.rangesOffGroup == 0 && InkGraphitePass.rangesDrawn > 0
            ok = ok && aligned
            out.append("\(aligned ? "ok" : "BAD") graphite ranges: \(InkGraphitePass.rangesDrawn) stamp ranges drawn, \(InkGraphitePass.rangesOffGroup) starting inside a stamp group of their stroke")
        }
        out.append(InkSurfaceFrameHash.run())
        out.append(ok ? "PASS graphite GPU equals the CPU twin and the surface checks pass" : "FAIL graphite checks (see BAD lines)")
        return out
    }

    /// GPU time of 60 long diagonals at 2 px/pt (1224 x 1584 pixels; earlier: 15.3 ms with the
    /// raster-ordered deposit), median of 9 frames after 2. Gate: graphite's own GPU time at most
    /// 8 ms (the raster-ordered pass took 16 to 18 ms on the M1; the tile pass 3.5 to 3.9 ms on the M1, 3.4 to 3.5 ms
    /// on the iPad Pro M4). Its ratio to the old pencil look's stamp quads (at most 3 x on the iPad) went with that look.
    @MainActor private static func longLines(_ pass: InkGraphitePass, colors: MTLBuffer, renderer r: InkRenderer) -> (ok: Bool, line: String) {
        let width = PencilGrain.lineWidth(slot: 2.4)
        let lines: [[StrokePoint]] = (0..<60).map { k in
            let x0 = 70 + Double(k) * 0.5, y0 = 20.0, x1 = 530 + Double(k) * 0.5, y1 = 760.0
            let len = hypot(x1 - x0, y1 - y0), step = 300.0 / 240
            var pts: [StrokePoint] = []
            var s = 0.0, i = 0
            while true {
                let u = s / len
                pts.append(StrokePoint(x: x0 + (x1 - x0) * u, y: y0 + (y1 - y0) * u, t: Double(i) / 240, r: width / 2, force: 1,
                                       altitude: 61 * .pi / 180, azimuth: 40 * .pi / 180))
                if s >= len { break }
                s = min(s + step, len)
                i += 1
            }
            return pts
        }
        let w = 1224, h = 1584
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: InkRenderer.colorFormat, width: w, height: h, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        let g = lines.map { GraphiteStamper.stamps(for: $0, width: width) }
        guard let target = r.device.makeTexture(descriptor: d), let deposit = pass.deposit(width: w, height: h) else {
            return (false, "BAD graphite perf: no resources")
        }
        let all = g.flatMap { $0.map { InkGraphitePass.gpu($0, stroke: 0) } }
        let per = g.map { GraphiteResolve.rects($0).map(InkGraphitePass.rect) }
        let rects = per.flatMap { $0 }
        guard let sb = all.withUnsafeBytes({ r.device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }),
              let rb = rects.withUnsafeBytes({ r.device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) })
        else { return (false, "BAD graphite perf: no buffers") }
        func time() -> Double {
            var t: [Double] = []
            for _ in 0..<11 {
                let cb = r.queue.makeCommandBuffer()!
                let pd = MTLRenderPassDescriptor()
                pd.colorAttachments[0].texture = target
                pd.colorAttachments[0].loadAction = .clear
                pd.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
                pd.colorAttachments[0].storeAction = .store
                InkGraphitePass.attachDeposit(deposit, to: pd)
                let enc = cb.makeRenderCommandEncoder(descriptor: pd)!
                var u = InkGPUUniforms(origin: .zero, pixelsPerPoint: SIMD2(2, 2), viewSize: SIMD2(Float(w), Float(h)), pixel: 0.5)
                enc.setVertexBytes(&u, length: MemoryLayout<InkGPUUniforms>.stride, index: 1)
                enc.setFragmentBytes(&u, length: MemoryLayout<InkGPUUniforms>.stride, index: 1)
                let params = pass.params(pixelsPerPoint: 2)
                var first = 0, rfirst = 0
                for (i, s) in g.enumerated() {
                    pass.encode(enc, stamps: sb, stampRanges: [first..<(first + s.count)], strokeStart: first, rects: rb,
                                rectRanges: [rfirst..<(rfirst + per[i].count)], stroke: 0, colors: colors, params: params)
                    first += s.count
                    rfirst += per[i].count
                }
                enc.endEncoding()
                cb.commit()
                cb.waitUntilCompleted()
                t.append((cb.gpuEndTime - cb.gpuStartTime) * 1000)
            }
            let m = Array(t.dropFirst(2)).sorted()
            return m[m.count / 2]
        }
        let gt = time()
        let good = gt <= 8
        return (good, String(format: "%@ graphite perf: 60 long lines at 2 px/pt, graphite %d stamps %.2f ms GPU (median of 9, gate 8 ms)",
                             good ? "ok" : "BAD", all.count, gt))
    }

    /// A frame whose stamps were laid but not resolved (the device's live leftovers: a live buffer rewritten
    /// while a frame in flight read it) must leave nothing behind. With the earlier deposit texture, amount and depth stayed
    /// in it across frames (only the share was tagged per frame) and darkened the next frames; the deposit now starts at
    /// zero with every pass. Draws `strokes` at 4 px/pt clean, then a frame of stamps only, then normally again.
    @MainActor private static func leftovers(_ pass: InkGraphitePass, _ strokes: [[StrokePoint]], colors: MTLBuffer,
                                             renderer r: InkRenderer) -> (ok: Bool, line: String) {
        let box = CGRect(x: 0, y: 0, width: 130, height: 44), ppp = 4.0
        let w = Int(box.width * ppp), h = Int(box.height * ppp)
        let st = strokes.map { GraphiteStamper.stamps(for: $0, width: PencilGrain.lineWidth(slot: 2.4)) }
        let all = st.enumerated().flatMap { (i, s) in s.map { InkGraphitePass.gpu($0, stroke: UInt32(i)) } }
        let per = st.map { GraphiteResolve.rects($0).map(InkGraphitePass.rect) }
        let rects = per.flatMap { $0 }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: InkRenderer.colorFormat, width: w, height: h, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .shared
        guard let tex = r.device.makeTexture(descriptor: d), let deposit = pass.deposit(width: w, height: h),
              let sb = all.withUnsafeBytes({ r.device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }),
              let rb = rects.withUnsafeBytes({ r.device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) })
        else { return (false, "BAD graphite leftovers: no resources") }
        func frame(resolve: Bool) -> [UInt8] {
            let cb = r.queue.makeCommandBuffer()!
            let p = MTLRenderPassDescriptor()
            p.colorAttachments[0].texture = tex
            p.colorAttachments[0].loadAction = .clear
            p.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            p.colorAttachments[0].storeAction = .store
            InkGraphitePass.attachDeposit(deposit, to: p)
            let enc = cb.makeRenderCommandEncoder(descriptor: p)!
            var u = InkGPUUniforms(origin: .zero, pixelsPerPoint: SIMD2(Float(ppp), Float(ppp)), viewSize: SIMD2(Float(w), Float(h)),
                                   pixel: Float(1 / ppp))
            enc.setVertexBytes(&u, length: MemoryLayout<InkGPUUniforms>.stride, index: 1)
            enc.setFragmentBytes(&u, length: MemoryLayout<InkGPUUniforms>.stride, index: 1)
            let params = pass.params(pixelsPerPoint: ppp)
            var first = 0, rfirst = 0
            for (i, s) in st.enumerated() {
                pass.encode(enc, stamps: sb, stampRanges: [first..<(first + s.count)], strokeStart: first, rects: rb,
                            rectRanges: resolve ? [rfirst..<(rfirst + per[i].count)] : [], stroke: UInt32(i), colors: colors, params: params)
                first += s.count
                rfirst += per[i].count
            }
            enc.endEncoding()
            cb.commit()
            cb.waitUntilCompleted()
            var px = [UInt8](repeating: 0, count: w * h * 4)
            tex.getBytes(&px, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
            return px
        }
        let clean = frame(resolve: true)
        _ = frame(resolve: false)
        let after = frame(resolve: true)
        var differ = 0, worst = 0
        for i in stride(from: 0, to: clean.count, by: 4) {
            let dmax = (0..<4).map { abs(Int(clean[i + $0]) - Int(after[i + $0])) }.max()!
            if dmax > 0 { differ += 1 }
            worst = max(worst, dmax)
        }
        let inkedPx = stride(from: 3, to: clean.count, by: 4).reduce(0) { $0 + (clean[$1] > 0 ? 1 : 0) }
        return (differ == 0 && inkedPx > 1000, "\(differ == 0 && inkedPx > 1000 ? "ok" : "BAD") graphite leftovers: after a frame of unresolved stamps the next frame differs from a clean one in \(differ) of \(inkedPx) ink pixels (worst \(worst) levels)")
    }

    /// GPU against twin over `box`; `penBand`: rows 40 to 60 percent of the box hold opaque red pen ink first (the
    /// twin's layer base), and `maxAlpha` counts graphite alone (outside the band).
    @MainActor private static func compare(_ pass: InkGraphitePass, _ strokes: [[StrokePoint]], box: CGRect, ppp: Double,
                                           colors: MTLBuffer, renderer r: InkRenderer, penBand: Bool = false)
    -> (stamps: Int, inked: Int, worst: Int, over2: Int, maxAlpha: Int, offGrouped: Int, offPerStamp: Int) {
        let w = Int((Double(box.width) * ppp).rounded()), h = Int((Double(box.height) * ppp).rounded())
        let st = strokes.map { GraphiteStamper.stamps(for: $0, width: PencilGrain.lineWidth(slot: 2.4)) }
        var model = pass.model
        model.minDepositPixelsPerPoint = 0   // the GPU draws at screen resolution
        let band = (h * 2 / 5)..<(h * 3 / 5)
        var base = [Double](repeating: 0, count: w * h), baseRGB = [Double](repeating: 0, count: w * h * 3)
        var seed = [UInt8](repeating: 0, count: w * h * 4)
        if penBand {
            for y in band { for x in 0..<w { base[y * w + x] = 1; baseRGB[(y * w + x) * 3] = 1; seed[(y * w + x) * 4 + 2] = 255; seed[(y * w + x) * 4 + 3] = 255 } }
        }
        var layer = GraphiteRasterizer.Layer(width: w, height: h, base: base, baseRGB: baseRGB)
        layer.draw(st.map { ($0, InkColor.inkBlack) }, origin: box.origin, scale: ppp, model: model)
        // The twin rounding after every stamp, to tell the GPU's grouping apart.
        var perStamp = GraphiteRasterizer.Layer(width: w, height: h, base: base, baseRGB: baseRGB)
        perStamp.draw(st.map { ($0, InkColor.inkBlack) }, origin: box.origin, scale: ppp, model: model, stampGroup: 1)
        let all = st.enumerated().flatMap { (i, s) in s.map { InkGraphitePass.gpu($0, stroke: UInt32(i)) } }
        let perStroke = st.map { GraphiteResolve.rects($0).map(InkGraphitePass.rect) }
        let rects = perStroke.flatMap { $0 }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: InkRenderer.colorFormat, width: w, height: h, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .shared
        guard let tex = r.device.makeTexture(descriptor: d),
              let buf = all.withUnsafeBytes({ r.device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }),
              let rbuf = rects.withUnsafeBytes({ r.device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }),
              let read = r.device.makeBuffer(length: w * h * 4, options: .storageModeShared),
              let cb = r.queue.makeCommandBuffer(), let deposit = pass.deposit(width: w, height: h) else { return (0, 0, 999, 999, 999, 0, 0) }
        // The ink target starts as the pen ink (BGRA: red is byte 2).
        tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: seed, bytesPerRow: w * 4)
        var u = InkGPUUniforms(origin: SIMD2(Float(box.minX), Float(box.minY)), pixelsPerPoint: SIMD2(Float(ppp), Float(ppp)),
                               viewSize: SIMD2(Float(w), Float(h)), pixel: Float(1 / ppp))
        let p = MTLRenderPassDescriptor()
        p.colorAttachments[0].texture = tex
        p.colorAttachments[0].loadAction = .load
        p.colorAttachments[0].storeAction = .store
        InkGraphitePass.attachDeposit(deposit, to: p)
        let enc = cb.makeRenderCommandEncoder(descriptor: p)!
        enc.setVertexBytes(&u, length: MemoryLayout<InkGPUUniforms>.stride, index: 1)
        enc.setFragmentBytes(&u, length: MemoryLayout<InkGPUUniforms>.stride, index: 1)
        let params = pass.params(pixelsPerPoint: ppp)
        var first = 0, rfirst = 0
        for (i, s) in st.enumerated() {
            let nr = perStroke[i].count
            pass.encode(enc, stamps: buf, stampRanges: [first..<(first + s.count)], strokeStart: first, rects: rbuf,
                        rectRanges: [rfirst..<(rfirst + nr)], stroke: UInt32(i), colors: colors, params: params)
            first += s.count
            rfirst += nr
        }
        enc.endEncoding()
        let b = cb.makeBlitCommandEncoder()!
        b.copy(from: tex, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0), sourceSize: MTLSize(width: w, height: h, depth: 1),
               to: read, destinationOffset: 0, destinationBytesPerRow: w * 4, destinationBytesPerImage: w * h * 4)
        b.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        let px = read.contents().bindMemory(to: UInt8.self, capacity: w * h * 4)
        var worst = 0, over2 = 0, inked = 0, maxA = 0, offGrouped = 0, offPerStamp = 0
        for i in 0..<(w * h) {
            // BGRA against the twin's premultiplied RGB and alpha.
            let gpu = [Int(px[i * 4 + 2]), Int(px[i * 4 + 1]), Int(px[i * 4]), Int(px[i * 4 + 3])]
            let twin = [layer.rgb[i * 3], layer.rgb[i * 3 + 1], layer.rgb[i * 3 + 2], layer.alpha[i]].map { Int(($0 * 255).rounded()) }
            let twin1 = [perStamp.rgb[i * 3], perStamp.rgb[i * 3 + 1], perStamp.rgb[i * 3 + 2], perStamp.alpha[i]].map { Int(($0 * 255).rounded()) }
            if gpu != twin { offGrouped += 1 }
            if gpu != twin1 { offPerStamp += 1 }
            if gpu != (penBand && band.contains(i / w) ? [255, 0, 0, 255] : [0, 0, 0, 0]) || twin[3] > 0 { inked += 1 }
            let dmax = zip(gpu, twin).map { abs($0 - $1) }.max() ?? 0
            worst = max(worst, dmax)
            if dmax > 2 { over2 += 1 }
            if !(penBand && band.contains(i / w)) { maxA = max(maxA, gpu[3]) }
        }
        return (all.count, inked, worst, over2, maxA, offGrouped, offPerStamp)
    }
    #endif
}
