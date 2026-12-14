import Foundation
import Metal
import NibStroke

/// Launch check for the fountain pen's elliptical nib (`-NibInkNibTest <output dir>`, DEBUG and NIB_INK
/// field builds, simulator or iPad, never the Mac): the same finished strokes drawn by the GPU (`InkSurfaceInk`, as a surface draws
/// them) and by the CPU twin (`SDFRasterizer`), both over white, compared pixel by pixel. Cases: the ball pen
/// (round nib, the control: the GPU's float distance against the twin's double one), the fountain at Tip
/// Flatness 33%, 66% and 100% (elliptical nib). Each case passes when at most 0.5% of the ink's pixels differ by
/// more than 8 levels in any channel. Writes `nibtest.txt` (one line per case, then PASS or FAIL) and exits.
enum InkNibSelfTest {
    static func runIfRequested() {
        #if DEBUG || NIB_INK
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-NibInkNibTest") else { return }
        let arg = i + 1 < args.count ? args[i + 1] : "nib-ink-nib-test"
        let dir = arg.hasPrefix("/") ? URL(fileURLWithPath: arg)
            : URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(arg)
        Task { @MainActor in
            let lines = run()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? (lines.joined(separator: "\n") + "\n").write(to: dir.appendingPathComponent("nibtest.txt"),
                                                              atomically: true, encoding: .utf8)
            for l in lines { print("NibInkNibTest \(l)") }
            exit(lines.last?.hasPrefix("PASS") == true ? 0 : 1)
        }
        #endif
    }

    #if DEBUG || NIB_INK
    /// Strokes of one case: lines in 8 directions, a circle and a zigzag, shaped by the builder with the
    /// tool's profile (finger input: no force).
    private static func strokes(_ tool: EngineTool, flatness: Double) -> [EngineStroke] {
        let page = 612.0
        let width = tool == .ballPen ? SlotWidths.ballPenWidth(slotPoints: 2.7, pageWidth: page)
            : SlotWidths.pressurePenWidth(.fountain, slotPoints: 4.5, pageWidth: page)
        let style = StrokeStyle(tool: tool, color: .inkBlack, width: width,
                                feel: tool == .fountainPen ? InkFeel(tipFlatness: flatness) : nil)
        let tuning = tool == .ballPen ? StrokeBuilder.FilterTuning.tunedBallPen(pageWidth: page)
            : .tunedFountainPen(pageWidth: page)
        var paths: [(Double) -> (Double, Double)] = []
        for k in 0..<8 {
            let a = Double(k) * .pi / 8, cx = 90 + Double(k % 4) * 140, cy = 110 + Double(k / 4) * 150
            paths.append { u in (cx + 55 * (2 * u - 1) * cos(a), cy + 55 * (2 * u - 1) * sin(a)) }
        }
        paths.append { u in (160 + 70 * cos(2 * .pi * u), 470 + 70 * sin(2 * .pi * u)) }
        paths.append { u in (300 + 260 * u, 470 + 40 * (abs((u * 6).truncatingRemainder(dividingBy: 2) - 1) * 2 - 1)) }
        return paths.enumerated().compactMap { i, path in
            let s = SyntheticInk.stroke(name: "nib", duration: 0.6, jitter: 0, seed: UInt64(i + 1), path: path)
            var b = StrokeBuilder(style: style, tuning: tuning)
            for sample in s.samples { b.add([sample]) }
            return b.finish()
        }
    }

    @MainActor private static func run() -> [String] {
        guard let r = InkRenderer.shared else { return ["FAIL no Metal renderer"] }
        let w = 816, h = 744, density = 4.0 / 3.0
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: InkRenderer.colorFormat, width: w, height: h, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        guard let target = r.device.makeTexture(descriptor: d) else { return ["FAIL texture"] }
        let uniforms = InkGPUUniforms(origin: SIMD2(0, 0), pixelsPerPoint: SIMD2(Float(density), Float(density)),
                                      viewSize: SIMD2(Float(w), Float(h)), pixel: Float(1 / density))
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].texture = target
        var out: [String] = []
        var ok = true
        for (name, tool, flat) in [("ball", EngineTool.ballPen, 0.0), ("fountain-33", .fountainPen, 1.0 / 3), ("fountain-66", .fountainPen, 2.0 / 3), ("fountain-100", .fountainPen, 1.0)] {
            let page = strokes(tool, flatness: flat)
            let ink = InkSurfaceInk()
            ink.setFinished(page)
            guard let cb = r.queue.makeCommandBuffer() else { return ["FAIL command buffer"] }
            ink.encode(live: [], liveID: 0, uniforms: uniforms, pass: pass, renderer: r, in: cb)
            cb.commit()
            cb.waitUntilCompleted()
            let gpu = read(r, target, w, h)
            var cpu = InkBitmap(width: w, height: h, fill: (255, 255, 255))
            SDFRasterizer.draw(page, into: &cpu, origin: .zero, scale: density)
            // GPU: premultiplied BGRA over transparent; over white: c + (1 - a) * 255.
            var inkPixels = 0, over2 = 0, over8 = 0, worst = 0
            var samples: [String] = []
            var perStroke = [Int](repeating: 0, count: page.count)
            var darker = 0
            for p in 0..<(w * h) {
                let a = Int(gpu[p * 4 + 3])
                let g = [gpu[p * 4 + 2], gpu[p * 4 + 1], gpu[p * 4]].map { Int($0) + (255 - a) }
                let c = (0..<3).map { Int(cpu.rgba[p * 4 + $0]) }
                if a > 0 || c.contains(where: { $0 < 255 }) { inkPixels += 1 } else { continue }
                let diff = zip(g, c).map { abs($0 - $1) }.max()!
                worst = max(worst, diff)
                if diff > 2 { over2 += 1 }
                if diff > 8 {
                    over8 += 1
                    if g[0] < c[0] { darker += 1 }
                    let pt = CGPoint(x: (Double(p % w) + 0.5) / density, y: (Double(p / w) + 0.5) / density)
                    // The stroke and segment nearest to the pixel (CPU distance), for the report.
                    var best = (sd: Double.infinity, stroke: -1, seg: -1)
                    for (si, st) in page.enumerated() where st.bounds.insetBy(dx: -2, dy: -2).contains(pt) {
                        for (gi, sg) in st.segments.enumerated() {
                            let v = sg.signedDistance(to: pt)
                            if v < best.sd { best = (v, si, gi) }
                        }
                    }
                    if best.stroke >= 0 { perStroke[best.stroke] += 1 }
                    if samples.count < 6, best.stroke >= 0 {
                        let sg = page[best.stroke].segments[best.seg]
                        samples.append(String(format: "px(%d,%d) gpu %d cpu %d stroke %d seg %d/%d sd %.3f pt t r0 %.2f r2 %.2f len %.2f",
                                              p % w, p / w, g[0], c[0], best.stroke, best.seg, page[best.stroke].segments.count,
                                              best.sd, sg.r0, sg.r2, hypot(sg.p2.x - sg.p0.x, sg.p2.y - sg.p0.y)))
                    }
                }
            }
            let share = inkPixels > 0 ? Double(over8) / Double(inkPixels) : 1
            let pass = inkPixels > 0 && share <= 0.005
            ok = ok && pass
            out.append(String(format: "%@ %@: %d ink pixels, %d differ > 2 levels, %d > 8 (%.3f%%), worst %d", pass ? "ok" : "BAD",
                              name, inkPixels, over2, over8, 100 * share, worst))
            if over8 > 0 {
                out.append("  \(name) over-8 pixels per stroke \(perStroke), GPU darker in \(darker)")
                for l in samples { out.append("  " + l) }
            }
        }
        out.append(ok ? "PASS" : "FAIL")
        return out
    }

    private static func read(_ r: InkRenderer, _ t: MTLTexture, _ w: Int, _ h: Int) -> [UInt8] {
        let n = w * h * 4
        guard let buf = r.device.makeBuffer(length: n, options: .storageModeShared),
              let cb = r.queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() else { return [UInt8](repeating: 0, count: n) }
        blit.copy(from: t, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: w, height: h, depth: 1), to: buf,
                  destinationOffset: 0, destinationBytesPerRow: w * 4, destinationBytesPerImage: n)
        blit.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        return Array(UnsafeBufferPointer(start: buf.contents().bindMemory(to: UInt8.self, capacity: n), count: n))
    }
    #endif
}
