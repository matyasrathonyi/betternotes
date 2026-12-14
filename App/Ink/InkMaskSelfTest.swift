import CoreGraphics
import Foundation
import Metal
import NibStroke

/// Launch check for eraser masks (`-NibInkMaskTest <output dir>`, DEBUG and NIB_INK
/// field builds, simulator or iPad, never the Mac): masked strokes drawn by the GPU and by the CPU twins, over white,
/// compared pixel by pixel. The mask is the page minus a precision dab (a circle), a swept eraser pass across every
/// stroke, and a graze along one edge of the thick strokes. Cases: the ball pen through the surface (`InkSurfaceInk`,
/// as a page draws it) and through a batch (`InkRenderer.makeBatch`), translucent ink (the join test on cut edges),
/// the fountain pen's flat nib, the brush's changing radius, at two zooms; the highlighter pass (both modes the GPU
/// has) against `HighlightRasterizer`. A pen case passes when at most 0.5% of its ink pixels differ by more than 8
/// levels and no pixel well inside the erased area (2 pixels or more from the mask's edge) has ink; the highlighter
/// when at most 0.5% of its pixels differ by more than 2 levels and none has a factor in the erased area. Writes
/// `masktest.txt` (one line per case, then PASS or FAIL) and exits.
enum InkMaskSelfTest {
    static func runIfRequested() {
        #if DEBUG || NIB_INK
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-NibInkMaskTest") else { return }
        let arg = i + 1 < args.count ? args[i + 1] : "nib-ink-mask-test"
        let dir = arg.hasPrefix("/") ? URL(fileURLWithPath: arg)
            : URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(arg)
        Task { @MainActor in
            let lines = run()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? (lines.joined(separator: "\n") + "\n").write(to: dir.appendingPathComponent("masktest.txt"),
                                                              atomically: true, encoding: .utf8)
            for l in lines { print("NibInkMaskTest \(l)") }
            exit(lines.last?.hasPrefix("PASS") == true ? 0 : 1)
        }
        #endif
    }

    #if DEBUG || NIB_INK
    /// The page (0, 0, 600, 560) minus a dab of radius 40 at (180, 150), a pass of radius 22 from (380, 20) to
    /// (430, 540), and a graze of radius 30 from (60, 384) to (330, 388), whose edge cuts 6 to 10 pt into the top of
    /// the thick strokes at y 420 (24 pt wide). Each subtracted on its own (non-zero), as successive eraser passes.
    static func mask() -> CGPath {
        var region = CGPath(rect: CGRect(x: 0, y: 0, width: 600, height: 560), transform: nil)
        region = region.subtracting(CGPath(ellipseIn: CGRect(x: 140, y: 110, width: 80, height: 80), transform: nil))
        let pass = CGMutablePath()
        pass.move(to: CGPoint(x: 380, y: 20)); pass.addLine(to: CGPoint(x: 430, y: 540))
        region = region.subtracting(pass.copy(strokingWithWidth: 44, lineCap: .round, lineJoin: .round, miterLimit: 10))
        let graze = CGMutablePath()
        graze.move(to: CGPoint(x: 60, y: 384)); graze.addLine(to: CGPoint(x: 330, y: 388))
        return region.subtracting(graze.copy(strokingWithWidth: 60, lineCap: .round, lineJoin: .round, miterLimit: 10))
    }

    /// Lines in four directions, a zigzag that crosses the pass at shallow angles, and a thick line under the graze.
    static func strokes(_ tool: EngineTool, r: Double, color: InkColor, mask: InkMaskPath) -> [EngineStroke] {
        func stroke(_ n: Int, radius: (Double) -> Double, _ f: (Double) -> (Double, Double)) -> EngineStroke {
            let pts = (0...n).map { i -> StrokePoint in
                let u = Double(i) / Double(n), (x, y) = f(u)
                return StrokePoint(x: x, y: y, t: u, r: radius(u), force: 0.6, altitude: 1.1, azimuth: 0.7)
            }
            return EngineStroke(tool: tool, color: color, width: 2 * r, points: pts, nibRatio: tool == .fountainPen ? 0.35 : 1,
                                mask: mask)
        }
        let brush: (Double) -> Double = tool == .brushPen ? { u in r * (0.5 + 0.8 * abs(sin(u * 9))) } : { _ in r }
        var out: [EngineStroke] = []
        for k in 0..<4 {
            let a = Double(k) * .pi / 4, cx = 180.0, cy = 150.0
            out.append(stroke(200, radius: brush) { u in (cx + 110 * (2 * u - 1) * cos(a), cy + 110 * (2 * u - 1) * sin(a)) })
        }
        out.append(stroke(600, radius: brush) { u in
            (260 + 300 * u, 300 + 60 * (abs((u * 10).truncatingRemainder(dividingBy: 2) - 1) * 2 - 1))
        })
        out.append(stroke(300, radius: { _ in max(r, 12) }) { u in (40 + 320 * u, 420) })
        return out
    }

    @MainActor private static func run() -> [String] {
        guard let r = InkRenderer.shared else { return ["FAIL no Metal renderer"] }
        let m = InkMaskPath(mask())
        var out: [String] = []
        var ok = true
        let cases: [(String, EngineTool, Double, InkColor, Bool)] = [
            ("ball surface", .ballPen, 1.6, .inkBlack, true),
            ("ball batch", .ballPen, 1.6, .inkBlack, false),
            ("ball translucent", .ballPen, 2.4, InkColor(r: 0.1, g: 0.3, b: 0.8, a: 0.6), true),
            ("fountain", .fountainPen, 3, .inkBlack, true),
            ("brush", .brushPen, 3, InkColor(r: 0.7, g: 0.1, b: 0.1), true),
        ]
        for density in [4.0 / 3.0, 4.0] {
            let w = Int(600 * density), h = Int(560 * density)
            for (name, tool, radius, color, surface) in cases {
                let page = strokes(tool, r: radius, color: color, mask: m)
                guard let gpu = drawPen(r, page, w: w, h: h, density: density, surface: surface) else { return ["FAIL GPU \(name)"] }
                var cpu = InkBitmap(width: w, height: h, fill: (255, 255, 255))
                SDFRasterizer.draw(page, into: &cpu, origin: .zero, scale: density)
                let line = compare(name: "\(name) x\(String(format: "%.2f", density))", gpu: gpu, cpu: cpu, w: w, h: h, density: density,
                                   mask: m.region, threshold: 8, highlighter: false)
                ok = ok && line.hasPrefix("ok")
                out.append(line)
            }
        }
        // The highlighter pass.
        if let pass = InkHighlightPass.shared {
            let density = 2.0, w = 1200, h = 1120
            let page = strokes(.highlighter, r: 9, color: HighlighterInk.yellow, mask: m)
            let twin = HighlightRasterizer.factorImage(page, width: w, height: h, origin: .zero, scale: density)
            let u = InkGPUUniforms(origin: SIMD2(0, 0), pixelsPerPoint: SIMD2(Float(density), Float(density)),
                                   viewSize: SIMD2(Float(w), Float(h)), pixel: Float(1 / density))
            let modes: [InkHighlightPass.Mode] = pass.hasExact ? [.exact, .passes] : [.passes]
            for mode in modes {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: InkHighlightPass.colorFormat, width: w, height: h,
                                                                 mipmapped: false)
                d.usage = [.renderTarget, .shaderRead]
                d.storageMode = .private
                guard let tex = r.device.makeTexture(descriptor: d), let cb = r.queue.makeCommandBuffer() else { return ["FAIL textures"] }
                pass.encode(page.map { InkHighlightPass.Stroke($0, color: $0.color) }, mode: mode, uniforms: u, target: tex, in: cb)
                cb.commit()
                cb.waitUntilCompleted()
                let line = compare(name: "highlighter \(mode.rawValue)", gpu: read(r, tex, w, h), cpu: twin, w: w, h: h, density: density,
                                   mask: m.region, threshold: 2, highlighter: true)
                ok = ok && line.hasPrefix("ok")
                out.append(line)
            }
        } else {
            ok = false
            out.append("BAD highlighter: no pass")
        }
        out.append(ok ? "PASS" : "FAIL")
        return out
    }

    /// The pen strokes drawn over transparent: through a surface as a page draws them, or through one batch.
    @MainActor private static func drawPen(_ r: InkRenderer, _ page: [EngineStroke], w: Int, h: Int, density: Double,
                                           surface: Bool) -> [UInt8]? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: InkRenderer.colorFormat, width: w, height: h, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        guard let target = r.device.makeTexture(descriptor: d), let cb = r.queue.makeCommandBuffer() else { return nil }
        let uniforms = InkGPUUniforms(origin: SIMD2(0, 0), pixelsPerPoint: SIMD2(Float(density), Float(density)),
                                      viewSize: SIMD2(Float(w), Float(h)), pixel: Float(1 / density))
        if surface {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            pass.colorAttachments[0].storeAction = .store
            pass.colorAttachments[0].texture = target
            let ink = InkSurfaceInk()
            ink.setFinished(page)
            ink.encode(live: [], liveID: 0, uniforms: uniforms, pass: pass, renderer: r, in: cb)
        } else {
            let view = InkViewport(origin: .zero, pixelsPerPoint: CGSize(width: density, height: density), pixel: 1 / density,
                                   width: w, height: h)
            r.encode(r.makeBatch(page), viewport: view, target: target, background: nil, in: cb)
        }
        cb.commit()
        cb.waitUntilCompleted()
        return read(r, target, w, h)
    }

    /// GPU (BGRA; pens premultiplied over transparent, drawn over white here; the highlighter's factor image as is)
    /// against the twin (RGBA over white).
    private static func compare(name: String, gpu: [UInt8], cpu: InkBitmap, w: Int, h: Int, density: Double, mask: InkMask,
                                threshold: Int, highlighter: Bool) -> String {
        var inkPixels = 0, over = 0, worst = 0, hiddenInk = 0, checkedHidden = 0
        for p in 0..<(w * h) {
            let a = highlighter ? 255 : Int(gpu[p * 4 + 3])
            let g = [gpu[p * 4 + 2], gpu[p * 4 + 1], gpu[p * 4]].map { Int($0) + (255 - a) }
            let c = (0..<3).map { Int(cpu.rgba[p * 4 + $0]) }
            let inked = g.contains(where: { $0 < 255 }) || c.contains(where: { $0 < 255 })
            // Well inside the erased area: nothing may show.
            let x = p % w, y = p / w
            if x % 2 == 0, y % 2 == 0 {
                let pt = CGPoint(x: (Double(x) + 0.5) / density, y: (Double(y) + 0.5) / density)
                if !mask.contains(pt), mask.distance(to: pt, limit: 3 / density) * density >= 2 {
                    checkedHidden += 1
                    if g.contains(where: { $0 < 255 }) { hiddenInk += 1 }
                }
            }
            guard inked else { continue }
            inkPixels += 1
            let diff = zip(g, c).map { abs($0 - $1) }.max()!
            worst = max(worst, diff)
            if diff > threshold { over += 1 }
        }
        let share = inkPixels > 0 ? Double(over) / Double(inkPixels) : 1
        let pass = inkPixels > 1000 && share <= 0.005 && hiddenInk == 0 && checkedHidden > 1000
        return String(format: "%@ %@: %d ink pixels, %d differ > %d levels (%.3f%%), worst %d; erased area: %d of %d sampled pixels inked",
                      pass ? "ok" : "BAD", name, inkPixels, over, threshold, 100 * share, worst, hiddenInk, checkedHidden)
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
