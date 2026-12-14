#if DEBUG
import CoreGraphics
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers
import NibInk
import NibInkFile
import NibStroke

/// Pencil graphite r3 (b) review: the current page's ink as the image export and thumbnails draw it (`drawVector` on
/// the bitmap's own grid, as `EngineInk.draw` does, into a y-down bitmap: graphite through `GraphiteCanvas`, the CPU twin) and as the screen draws it (`InkSurfaceInk`
/// on the GPU), both at `scale` pixels per page point over `rect`, compared pixel by pixel (premultiplied RGBA, ink
/// only, no paper). The debug command `exportcmp [scale]` runs it; the two images and their difference (x 64) are
/// saved side by side as `exportcmp.png` in the app's temporary folder.
@MainActor enum InkGraphiteExportCheck {
    static func run(_ d: NibDrawing, rect: CGRect, scale: Double) -> String {
        guard let r = InkRenderer.shared else { return "exportcmp: no renderer" }
        let w = Int((Double(rect.width) * scale).rounded()), h = Int((Double(rect.height) * scale).rounded())
        guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return "exportcmp: empty page" }
        let strokes = d.strokes
        let pencils = strokes.filter { $0.tool == .pencil }.count
        // Export: as the thumbnails and image export draw the ink (UIKit's y-down context, page points scaled).
        var ex = [UInt8](repeating: 0, count: w * h * 4)
        let drawn: Bool = ex.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: 1, y: -1)
            ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            ctx.translateBy(x: -rect.minX, y: -rect.minY)
            EngineInk.drawVector(strokes, in: ctx, graphiteGrid: GraphiteCanvas(origin: rect.origin, scale: scale))
            return true
        }
        guard drawn else { return "exportcmp: no context" }
        // Screen: the page's strokes through a fresh ink surface, as the display core draws them.
        let ink = InkSurfaceInk()
        ink.setFinished(strokes)
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: InkRenderer.colorFormat, width: w, height: h, mipmapped: false)
        td.usage = [.renderTarget, .shaderRead]
        td.storageMode = .private
        guard let tex = r.device.makeTexture(descriptor: td), let read = r.device.makeBuffer(length: w * h * 4, options: .storageModeShared),
              let cb = r.queue.makeCommandBuffer() else { return "exportcmp: no GPU resources" }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = tex
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        let u = InkGPUUniforms(origin: SIMD2(Float(rect.minX), Float(rect.minY)), pixelsPerPoint: SIMD2(Float(scale), Float(scale)),
                               viewSize: SIMD2(Float(w), Float(h)), pixel: Float(1 / scale))
        ink.encode(live: [], uniforms: u, pass: pass, renderer: r, in: cb)
        guard let b = cb.makeBlitCommandEncoder() else { return "exportcmp: no blit" }
        b.copy(from: tex, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0), sourceSize: MTLSize(width: w, height: h, depth: 1),
               to: read, destinationOffset: 0, destinationBytesPerRow: w * 4, destinationBytesPerImage: w * h * 4)
        b.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        let bgra = read.contents().bindMemory(to: UInt8.self, capacity: w * h * 4)
        var sc = [UInt8](repeating: 0, count: w * h * 4)
        for i in 0..<(w * h) {
            sc[i * 4] = bgra[i * 4 + 2]; sc[i * 4 + 1] = bgra[i * 4 + 1]; sc[i * 4 + 2] = bgra[i * 4]; sc[i * 4 + 3] = bgra[i * 4 + 3]
        }
        var inked = 0, differ = 0, over1 = 0, worst = 0
        var hist = [Int](repeating: 0, count: 5)
        for i in 0..<(w * h) {
            if ex[i * 4 + 3] > 0 || sc[i * 4 + 3] > 0 { inked += 1 }
            var dm = 0
            for c in 0..<4 { dm = max(dm, abs(Int(ex[i * 4 + c]) - Int(sc[i * 4 + c]))) }
            if dm > 0 { differ += 1; hist[min(dm, 4)] += 1 }
            if dm > 1 { over1 += 1 }
            worst = max(worst, dm)
        }
        let path = (NSTemporaryDirectory() as NSString).appendingPathComponent("exportcmp.png")
        let saved = save(ex, sc, w, h, path: path, space: space)
        let line = "exportcmp: \(strokes.count) engine strokes (\(pencils) pencil, \(InkSurfaceGraphite.lookReport), graphite ready \(InkGraphitePass.ready != nil)) at \(String(format: "%.2f", scale)) px/pt, \(w) x \(h) px: \(inked) ink px, \(differ) differ, \(over1) by more than 1 level, worst \(worst) (levels 1, 2, 3, 4+: \(hist[1]), \(hist[2]), \(hist[3]), \(hist[4])); \(saved ? "saved tmp/exportcmp.png (export | screen | difference x 64)" : "not saved")"
        print("[exportcmp] \(line)")
        return line
    }

    /// Export, screen and their difference (x 64) side by side over white.
    private static func save(_ ex: [UInt8], _ sc: [UInt8], _ w: Int, _ h: Int, path: String, space: CGColorSpace) -> Bool {
        var out = [UInt8](repeating: 255, count: 3 * w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                for (k, src) in [ex, sc].enumerated() {
                    let o = (y * 3 * w + k * w + x) * 4
                    let a = Int(src[i + 3])
                    for c in 0..<3 { out[o + c] = UInt8(min(255, Int(src[i + c]) + 255 - a)) }
                }
                let o = (y * 3 * w + 2 * w + x) * 4
                var dm = 0
                for c in 0..<4 { dm = max(dm, abs(Int(ex[i + c]) - Int(sc[i + c]))) }
                let v = UInt8(255 - min(255, dm * 64))
                out[o] = 255; out[o + 1] = v; out[o + 2] = v
            }
        }
        guard let provider = CGDataProvider(data: Data(out) as CFData),
              let img = CGImage(width: 3 * w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 3 * w * 4, space: space,
                                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
                                decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(dest, img, nil)
        return CGImageDestinationFinalize(dest)
    }
}
#endif
