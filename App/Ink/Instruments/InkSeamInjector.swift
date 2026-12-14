#if NIB_INK
import Metal

/// Injected D9 (`-inkInjectDefect seam`): clears a one-pixel column and row every 256 pixels of a
/// finished-ink frame, the picture of tiles whose edges lost their anti-aliasing.
nonisolated enum InkSeamInjector {
    static let period = 256
    /// Zero bytes copied into the frame (a buffer: the simulator has no shared-storage textures).
    nonisolated(unsafe) private static var zeros: MTLBuffer?
    static let side = 16384

    static func cut(_ target: MTLTexture, in cb: MTLCommandBuffer) {
        let w = min(target.width, side), h = min(target.height, side)
        let bpp = 4  // the finished ink's bgra8 / rgba8 drawables
        if zeros == nil { zeros = target.device.makeBuffer(length: side * bpp, options: .storageModeShared) }
        guard let zeros, let blit = cb.makeBlitCommandEncoder() else { return }
        var x = period
        while x < w {
            blit.copy(from: zeros, sourceOffset: 0, sourceBytesPerRow: bpp, sourceBytesPerImage: bpp * h,
                      sourceSize: MTLSize(width: 1, height: h, depth: 1), to: target, destinationSlice: 0,
                      destinationLevel: 0, destinationOrigin: MTLOrigin(x: x, y: 0, z: 0))
            x += period
        }
        var y = period
        while y < h {
            blit.copy(from: zeros, sourceOffset: 0, sourceBytesPerRow: bpp * w, sourceBytesPerImage: bpp * w,
                      sourceSize: MTLSize(width: w, height: 1, depth: 1), to: target, destinationSlice: 0,
                      destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: y, z: 0))
            y += period
        }
        blit.endEncoding()
    }
}
#endif
