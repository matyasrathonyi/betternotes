import Foundation
import Metal
import NibStroke

/// DEBUG only: a hash of every frame a fixed set of pen and pencil scenes draws through the ink
/// surface (finished strokes, a live pencil stroke frame by frame with its lift and commit, a dense pencil page
/// drawn from each drawable's last frame). Graphite only: a device that draws graphite must print the
/// graphite hash it printed before the old pencil look was removed (`-inkPencilLook graphite` then), so removing it
/// left graphite's pixels unchanged; the simulator draws pencil plain (`InkSurfaceGraphite.plain`).
@MainActor enum InkSurfaceFrameHash {
    #if DEBUG
    static let w = 640, h = 480
    static let scale = 2.0

    static func run() -> String {
        guard let r = InkRenderer.shared else { return "FAIL frame hash: no Metal" }
        var hash: UInt64 = 0xCBF29CE484222325
        var frames = 0
        func eat(_ a: [UInt8]) { for b in a { hash = (hash ^ UInt64(b)) &* 0x100000001B3 }; frames += 1 }
        let slot = PencilGrain.lineWidth(slot: 4)
        let red = InkColor(r: 1, g: 0, b: 0), dark = InkColor.inkBlack
        func line(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, force: Double, alt: Double, az: Double, r: Double) -> [StrokePoint] {
            (0...200).map { i in
                let u = Double(i) / 200
                return StrokePoint(x: x0 + (x1 - x0) * u, y: y0 + (y1 - y0) * u, t: u, r: r, force: force, altitude: alt, azimuth: az)
            }
        }
        let pen = EngineStroke(tool: .ballPen, color: red, width: 6, points: line(40, 60, 280, 60, force: 0, alt: .pi / 2, az: 0, r: 3))
        let upright = EngineStroke(tool: .pencil, color: dark, width: slot, points: line(60, 30, 260, 200, force: 1.2, alt: 1.1, az: 0.7, r: slot / 2))
        let tilted = EngineStroke(tool: .pencil, color: dark, width: slot, points: line(60, 200, 260, 30, force: 0.8, alt: 0.45, az: 1.9, r: slot / 2))
        let targets = (0..<3).map { _ in texture(r.device)! }
        var frame = 0
        func draw(_ ink: InkSurfaceInk, _ live: [InkSurfaceInk.LiveStroke]) -> [UInt8] {
            let t = targets[frame % 3]
            frame += 1
            return encode(r, ink, live, t)
        }
        // Finished strokes, both orders.
        for list in [[pen, upright, tilted], [upright, tilted, pen]] {
            let ink = InkSurfaceInk()
            ink.setFinished(list)
            eat(draw(ink, []))
        }
        // A live pencil stroke over the page, lift, commit.
        let ink = InkSurfaceInk()
        ink.setFinished([pen, upright])
        var builder = StrokeBuilder(style: StrokeStyle(tool: .pencil, color: dark, width: slot))
        var live = InkSurfaceInk.LiveStroke(style: builder.style)
        let samples = (0..<240).map { i -> InkSample in
            let u = Double(i) / 239
            return InkSample(x: 70 + 220 * u, y: 120 + 50 * sin(6 * u), t: Double(i) / 240, force: 0.4 + 2 * u,
                             altitude: 1.2 - 0.8 * u, azimuth: 0.5 + u)
        }
        var i = 0
        while i < samples.count {
            let j = min(samples.count, i + 4)
            builder.add(Array(samples[i..<j]))
            builder.setPredicted(j < samples.count ? Array(samples[j..<min(samples.count, j + 2)]) : [])
            live.update(from: builder)
            eat(draw(ink, [live]))
            i = j
        }
        builder.setPredicted([])
        live.update(from: builder)
        live.finishTail()
        eat(draw(ink, [live]))
        let stroke = builder.finish()!
        ink.addEnded(live: live, stroke: stroke)
        eat(draw(ink, []))
        _ = ink.adopt(stroke)
        eat(draw(ink, []))
        // Dense page (pencil shading) with a live stroke: frames from the drawables' last frames.
        var shading: [EngineStroke] = []
        for k in 0..<3 {
            let pts = (0...1500).map { n -> StrokePoint in
                let u = Double(n) / 1500
                return StrokePoint(x: 40 + 260 * (0.5 - 0.5 * cos(2 * .pi * 12 * u)), y: 30 + Double(k) * 60 + 50 * u, t: u,
                                   r: slot / 2, force: 2, altitude: 0.6, azimuth: 0.3)
            }
            shading.append(EngineStroke(tool: .pencil, color: dark, width: slot, points: pts))
        }
        let dense = InkSurfaceInk()
        dense.setFinished(shading + [pen])
        builder = StrokeBuilder(style: StrokeStyle(tool: .pencil, color: red, width: slot))
        live = InkSurfaceInk.LiveStroke(style: builder.style)
        i = 0
        while i < samples.count {
            let j = min(samples.count, i + 6)
            builder.add(Array(samples[i..<j]))
            live.update(from: builder)
            eat(draw(dense, [live]))
            i = j
        }
        live.finishTail()
        eat(draw(dense, [live]))
        dense.addEnded(live: live, stroke: builder.finish()!)
        for _ in 0..<3 { eat(draw(dense, [])) }
        return String(format: "frame hash (%@): %d frames, 0x%016llX", InkSurfaceGraphite.lookReport, frames, hash)
    }

    private static func texture(_ device: MTLDevice) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: InkRenderer.colorFormat, width: w, height: h, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        return device.makeTexture(descriptor: d)
    }

    private static func encode(_ r: InkRenderer, _ ink: InkSurfaceInk, _ live: [InkSurfaceInk.LiveStroke], _ t: MTLTexture) -> [UInt8] {
        let cb = r.queue.makeCommandBuffer()!
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = t
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        let u = InkGPUUniforms(origin: SIMD2(0, 0), pixelsPerPoint: SIMD2(Float(scale), Float(scale)),
                               viewSize: SIMD2(Float(w), Float(h)), pixel: Float(1 / scale))
        ink.encode(live: live, liveID: live.first?.serial ?? 0, uniforms: u, pass: pass, renderer: r, in: cb)
        let buf = r.device.makeBuffer(length: w * h * 4, options: .storageModeShared)!
        let b = cb.makeBlitCommandEncoder()!
        b.copy(from: t, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
               sourceSize: MTLSize(width: w, height: h, depth: 1), to: buf, destinationOffset: 0,
               destinationBytesPerRow: w * 4, destinationBytesPerImage: w * h * 4)
        b.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        return Array(UnsafeBufferPointer(start: buf.contents().bindMemory(to: UInt8.self, capacity: w * h * 4), count: w * h * 4))
    }
    #endif
}
