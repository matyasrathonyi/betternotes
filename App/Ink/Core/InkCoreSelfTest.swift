import Foundation
import Metal
import NibStroke

/// Launch check for the ink display core (`-NibInkCoreTest <output dir>`, DEBUG, simulator or iPad,
/// never the Mac): a dense page (above the dense threshold) and a live stroke written over it frame by
/// frame. One `InkSurfaceInk` draws as the surface does (three drawables in turn, each frame from the
/// previous one or from the drawable's own last frame where it can, per `-inkCoreDense`); a second one draws every frame in full. Every frame must be the same
/// bytes, and so must the frame after the lift and the last input frame (a lift changes no pixel).
/// Writes `coretest.txt` (PASS or FAIL with counts) and exits.
enum InkCoreSelfTest {
    static func runIfRequested() {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-NibInkCoreTest") else { return }
        let arg = i + 1 < args.count ? args[i + 1] : "nib-ink-core-test"
        let dir = arg.hasPrefix("/") ? URL(fileURLWithPath: arg)
            : URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(arg)
        Task { @MainActor in
            let lines = run()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let text = lines.joined(separator: "\n") + "\n"
            try? text.write(to: dir.appendingPathComponent("coretest.txt"), atomically: true, encoding: .utf8)
            for l in lines { print("NibInkCoreTest \(l)") }
            exit(lines.last?.hasPrefix("PASS") == true ? 0 : 1)
        }
        #endif
    }

    #if DEBUG
    @MainActor private static func run() -> [String] {
        guard let r = InkRenderer.shared else { return ["FAIL no Metal renderer"] }
        var out: [String] = []
        let w = 816, h = 1056   // a 612 x 792 page at 4/3 pixels per point
        let density = 4.0 / 3.0
        func tex() -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: InkRenderer.colorFormat, width: w, height: h, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            return r.device.makeTexture(descriptor: d)
        }
        guard let a = tex(), let b = tex(), let c = tex(), let ref = tex() else { return ["FAIL textures"] }
        let page = denseStrokes()
        let surface = InkSurfaceInk(), full = InkSurfaceInk()
        surface.setFinished(page)
        full.setFinished(page)
        let uniforms = InkGPUUniforms(origin: SIMD2(0, 0), pixelsPerPoint: SIMD2(Float(density), Float(density)),
                                      viewSize: SIMD2(Float(w), Float(h)), pixel: Float(1 / density))
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        func frame(_ ink: InkSurfaceInk, _ live: [InkSurfaceInk.LiveStroke], _ t: MTLTexture, id: UInt64) {
            guard let cb = r.queue.makeCommandBuffer() else { return }
            pass.colorAttachments[0].texture = t
            ink.encode(live: live, liveID: id, uniforms: uniforms, pass: pass, renderer: r, in: cb)
            pass.colorAttachments[0].texture = nil
            cb.commit()
            cb.waitUntilCompleted()
        }
        let reuseBefore = InkSurfaceInk.reuseFrames + InkSurfaceInk.ageFrames
        let targets = [a, b, c]
        var frames = 0, bad = 0, worstPixels = 0
        var last: [UInt8] = []
        var turn = 0
        // Two strokes, so the second starts from frames the first left behind.
        for (n, seed) in [(0, UInt64(7)), (1, UInt64(11))] {
            let style = StrokeStyle(tool: .ballPen, color: .inkBlack, width: 1.8, stabilization: 0)
            let y0 = 200.0 + 260 * Double(n)
            let s = SyntheticInk.stroke(name: "core", duration: 1.2, seed: seed) { u in
                (60 + 480 * u, y0 + 60 * sin(6 * .pi * u))
            }
            var builder = StrokeBuilder(style: style)
            var live = InkSurfaceInk.LiveStroke(style: style)
            let liveID = UInt64(n + 1)
            var k = 0
            while k < s.samples.count {
                let j = min(s.samples.count, k + 3)
                builder.add(Array(s.samples[k..<j]))
                k = j
                live.update(from: builder)
                live.fitTail()
                turn += 1
                let target = targets[turn % 3]
                frame(surface, [live], target, id: liveID)
                frame(full, [live], ref, id: liveID)
                full.forgetLastFrame()
                frames += 1
                let x = read(r, target), y = read(r, ref)
                let d = differing(x, y)
                if d > 0 { bad += 1; worstPixels = max(worstPixels, d) }
                last = x
            }
            guard let stroke = builder.finish() else { return out + ["FAIL builder.finish"] }
            live.finishTail()
            surface.addEnded(live.pieces, stroke: stroke)
            full.addEnded(live.pieces, stroke: stroke)
            turn += 1
            let target = targets[turn % 3]
            frame(surface, [], target, id: 0)
            frame(full, [], ref, id: 0)
            full.forgetLastFrame()
            let x = read(r, target), y = read(r, ref)
            let lift = differing(x, last), d = differing(x, y)
            out.append("stroke \(n + 1): lift changed \(lift) pixels; frame after lift differs from full by \(d)")
            if d > 0 { bad += 1; worstPixels = max(worstPixels, d) }
            if lift > 0 { bad += 1 }
        }
        let ringBad = ringCheck(r.device)
        out.append("ring: slots holding another stroke's pieces \(ringBad)")
        if ringBad > 0 { bad += 1 }
        let reused = InkSurfaceInk.reuseFrames + InkSurfaceInk.ageFrames - reuseBefore
        out.insert("page \(page.count) strokes; dense mode \(InkSurfaceInk.denseMode.rawValue); input frames \(frames); frames from an earlier frame \(reused)", at: 0)
        out.append("frames differing from a full render: \(bad), worst \(worstPixels) pixels")
        out.append(bad == 0 && reused > frames / 2 ? "PASS" : "FAIL")
        return out
    }

    /// Regression check: a ring slot met by a new stroke that already had as many frozen pieces
    /// as the slot last held kept the old stroke's first pieces. A short stroke A fills all three slots;
    /// stroke B then has more frozen pieces than A at its first use of each slot. Each slot's buffer must
    /// match a fresh ring's. Returns the number of slots that differ (0 passes; the old code gave 3).
    @MainActor private static func ringCheck(_ device: MTLDevice) -> Int {
        let style = StrokeStyle(tool: .ballPen, color: .inkBlack, width: 1.8, stabilization: 0)
        func live(_ seed: UInt64, y: Double, minPieces: Int) -> InkSurfaceInk.LiveStroke? {
            let s = SyntheticInk.stroke(name: "ring", duration: 1.2, seed: seed) { u in (60 + 480 * u, y + 40 * sin(4 * .pi * u)) }
            var b = StrokeBuilder(style: style)
            var l = InkSurfaceInk.LiveStroke(style: style)
            var k = 0
            while k < s.samples.count {
                let j = min(s.samples.count, k + 3)
                b.add(Array(s.samples[k..<j]))
                k = j
                l.update(from: b)
                if l.pieces.count >= minPieces { return l }
            }
            return nil
        }
        guard let a = live(3, y: 100, minPieces: 2) else { return 99 }
        guard let bStroke = live(5, y: 400, minPieces: a.pieces.count + 2) else { return 98 }
        let ring = InkSurfaceInk.LiveRing()
        for _ in 0..<3 { _ = ring.write(a, device: device) }
        var bad = 0
        for _ in 0..<3 {
            guard let (got, _, n) = ring.write(bStroke, device: device),
                  let (want, _, m) = InkSurfaceInk.LiveRing().write(bStroke, device: device), n == m else { bad += 1; continue }
            let bytes = n * MemoryLayout<InkGPUSegment>.stride
            if memcmp(got.contents(), want.contents(), bytes) != 0 { bad += 1 }
        }
        return bad
    }

    private static func differing(_ x: [UInt8], _ y: [UInt8]) -> Int {
        guard x.count == y.count else { return max(x.count, y.count) / 4 }
        var n = 0
        var i = 0
        while i < x.count {
            if x[i] != y[i] || x[i + 1] != y[i + 1] || x[i + 2] != y[i + 2] || x[i + 3] != y[i + 3] { n += 1 }
            i += 4
        }
        return n
    }

    /// 1500 handwriting-like strokes (three passes of 25 rows of 20), well above the dense threshold.
    private static func denseStrokes() -> [EngineStroke] {
        var g = SyntheticInk.Generator(seed: 42)
        let r = BallPen.radius(width: 0.9)
        return (0..<1500).map { i in
            let pass = Double(i / 500), j = i % 500
            let ox = 16 + Double(j % 20) * 29.0, oy = 30 + Double(j / 20) * 30.0 + 5 * pass
            let phase = g.next() * 2 * .pi, amp = 4 + 4 * g.next(), loops = 2 + 2 * g.next()
            let pts = (0..<70).map { k -> StrokePoint in
                let u = Double(k) / 69
                let a = 2 * .pi * loops * u + phase
                return StrokePoint(x: ox + 26 * u + 3 * cos(a), y: oy + amp * sin(a), t: u * 0.5, r: r)
            }
            return EngineStroke(tool: .ballPen, color: .inkBlack, width: 0.9, points: pts)
        }
    }

    private static func read(_ r: InkRenderer, _ t: MTLTexture) -> [UInt8] {
        let n = t.width * t.height * 4
        guard let buf = r.device.makeBuffer(length: n, options: .storageModeShared),
              let cb = r.queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() else { return [] }
        blit.copy(from: t, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: t.width, height: t.height, depth: 1), to: buf,
                  destinationOffset: 0, destinationBytesPerRow: t.width * 4, destinationBytesPerImage: n)
        blit.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        return Array(UnsafeBufferPointer(start: buf.contents().bindMemory(to: UInt8.self, capacity: n), count: n))
    }
    #endif
}
