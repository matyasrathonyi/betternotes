#if NIB_INK
import UIKit
import Metal
import MetalPerformanceShaders
import ImageIO
import UniformTypeIdentifiers

/// The drawable ring: copies of the last frames each Nib Metal layer
/// presented, kept in GPU staging textures, written out as PNG on demand (`dump`, an anomaly), or every
/// frame (`-inkRingDumpAll`, the scripted runs).
///
/// - What it sees: exactly the pixels Nib handed to Core Animation for its own Metal layers (finished
///   ink areas; the wet surface's Metal backend), downsampled by `scale` (`-inkRingScale`, default 4 in
///   the field, 1 for scripted runs). Copied in the frame's own command buffer, so a copy is never of a
///   later frame.
/// - What it cannot see: what the compositor did with them (a drawable shown a frame late or never),
///   PencilKit's canvas, and Core Animation layer trees. For a view-backed surface
///   (`InkInstrumentedSurface`) it renders the layer tree on the CPU (`CALayer.render(in:)`,
///   `captureSurface`): the same paths, widths and transforms Core Animation holds, rasterised by Core
///   Graphics instead of the render server.
/// - Costs: one downsample pass per present of a finished area (rare: changes only) and the staging
///   textures (`slots` frames per layer kind). Nothing when nothing is presented.
///
/// Frames are named `<layer>-<content>.png` (ledger layer id and present content id) with an
/// `index.json` that lists layer, content, sequence, size, downsampling and capture time.
nonisolated final class InkDrawableRing: @unchecked Sendable {
    static let shared: InkDrawableRing? = {
        guard InkFrameLedger.isEnabled, let r = InkRenderer.shared else { return nil }
        let a = ProcessInfo.processInfo.arguments
        func value(_ k: String) -> Int? {
            guard let i = a.firstIndex(of: k), i + 1 < a.count else { return nil }
            return Int(a[i + 1])
        }
        if value("-inkRing") == 0 { return nil }
        let all = a.contains("-inkRingDumpAll")
        return InkDrawableRing(device: r.device, queue: r.queue, slots: value("-inkRing") ?? 8,
                               scale: max(1, value("-inkRingScale") ?? (all ? 1 : 4)), dumpAll: all)
    }()

    struct Frame: @unchecked Sendable {
        var layer: UInt32
        var content: UInt64
        var sequence: UInt64 = 0
        var captured: CFTimeInterval
        var width: Int
        var height: Int
        var texture: MTLTexture
        var done = false
    }

    let slots: Int
    let scale: Int
    let dumpAll: Bool
    let device: MTLDevice
    let queue: MTLCommandQueue
    private let lock = NSLock()
    private var frames: [Frame] = []
    private var spare: [MTLTexture] = []
    private let scaler: MPSImageBilinearScale
    private let writer = DispatchQueue(label: "com.matyasrathonyi.nib.ring.png", qos: .utility)
    private var writing = 0
    private(set) var written = 0
    private(set) var skipped = 0
    /// Frames written and skipped (writer busy or the dump-all cap) so far, for the field chunk's cost event.
    func counts() -> (written: Int, skipped: Int) {
        lock.lock(); defer { lock.unlock() }
        return (written, skipped)
    }
    /// GPU bytes the ring holds now (its frames and spare textures; for memory accounting).
    func bytes() -> Int {
        lock.lock(); defer { lock.unlock() }
        return frames.reduce(0) { $0 + $1.texture.allocatedSize } + spare.reduce(0) { $0 + $1.allocatedSize }
    }
    /// Most frames written per launch in dump-all mode.
    static let maxDumpAll = 4000
    private var runDirectory: URL?

    private init(device: MTLDevice, queue: MTLCommandQueue, slots: Int, scale: Int, dumpAll: Bool) {
        self.device = device; self.queue = queue; self.slots = slots; self.scale = scale; self.dumpAll = dumpAll
        scaler = MPSImageBilinearScale(device: device)
    }

    private var directory: URL? { InkFieldStream.shared?.framesDirectory }

    // MARK: Capture (render queue)

    /// `region`: the frame's pixel size when it uses only the top-left part of `texture` (a drawable that
    /// keeps its size while the camera changes during a zoom); nil for the whole texture.
    func capture(_ texture: MTLTexture, region: (width: Int, height: Int)? = nil, layer: InkFrameLedger.Layer, content: UInt64,
                 in cb: MTLCommandBuffer) {
        guard layer.id != 0 else { return }
        let sw = min(texture.width, max(1, region?.width ?? texture.width))
        let sh = min(texture.height, max(1, region?.height ?? texture.height))
        let partial = sw != texture.width || sh != texture.height
        let w = max(1, sw / scale), h = max(1, sh / scale)
        lock.lock()
        // Reuse the oldest frame's texture when it has the size; one ring for all layers, per layer kind
        // limited by `slots` frames of each layer id.
        var tex: MTLTexture?
        if let i = spare.firstIndex(where: { $0.width == w && $0.height == h }) { tex = spare.remove(at: i) }
        lock.unlock()
        if tex == nil {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: texture.pixelFormat, width: w, height: h, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = .private
            tex = device.makeTexture(descriptor: d)
        }
        guard let tex else { return }
        if scale == 1, let blit = cb.makeBlitCommandEncoder() {
            if partial {
                blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                          sourceSize: MTLSize(width: w, height: h, depth: 1), to: tex, destinationSlice: 0,
                          destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
            } else {
                blit.copy(from: texture, to: tex)
            }
            blit.endEncoding()
        } else if partial {
            // Only the frame's part, scaled to the destination (main thread: the scaler is not shared across threads).
            var t = MPSScaleTransform(scaleX: Double(w) / Double(sw), scaleY: Double(h) / Double(sh), translateX: 0, translateY: 0)
            withUnsafePointer(to: &t) { ptr in
                scaler.scaleTransform = ptr
                scaler.encode(commandBuffer: cb, sourceTexture: texture, destinationTexture: tex)
                scaler.scaleTransform = nil
            }
        } else {
            scaler.encode(commandBuffer: cb, sourceTexture: texture, destinationTexture: tex)
        }
        let frame = Frame(layer: layer.id, content: content, captured: CACurrentMediaTime(), width: w, height: h, texture: tex)
        var readback: MTLBuffer?
        if dumpAll {
            lock.lock()
            let busy = writing > 8 || written + writing >= Self.maxDumpAll
            if busy { skipped += 1 } else { writing += 1 }
            lock.unlock()
            if !busy, let buf = device.makeBuffer(length: w * h * 4, options: .storageModeShared), let blit = cb.makeBlitCommandEncoder() {
                blit.copy(from: tex, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                          sourceSize: MTLSize(width: w, height: h, depth: 1), to: buf, destinationOffset: 0,
                          destinationBytesPerRow: w * 4, destinationBytesPerImage: w * h * 4)
                blit.endEncoding()
                readback = buf
            } else if !busy {
                lock.lock(); writing -= 1; lock.unlock()
            }
        }
        lock.lock()
        frames.append(frame)
        // Keep `slots` frames per layer id.
        let mine = frames.indices.filter { frames[$0].layer == layer.id }
        if mine.count > slots, let oldest = mine.first {
            spare.append(frames[oldest].texture)
            frames.remove(at: oldest)
            if spare.count > 4 { spare.removeFirst() }
        }
        // Layers that stopped presenting long ago leave the ring after 64 frames of others.
        if frames.count > max(64, slots * 8) { frames.removeFirst(frames.count - max(64, slots * 8)) }
        lock.unlock()
        let layerID = layer.id
        nonisolated(unsafe) let pending = readback
        cb.addCompletedHandler { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            if let i = self.frames.lastIndex(where: { $0.layer == layerID && $0.content == content }) { self.frames[i].done = true }
            self.lock.unlock()
            if let pending { self.writeAll(pending, frame: frame) }
        }
    }

    func presented(layer: InkFrameLedger.Layer, content: UInt64, sequence: UInt64) {
        lock.lock()
        if let i = frames.lastIndex(where: { $0.layer == layer.id && $0.content == content }) { frames[i].sequence = sequence }
        lock.unlock()
    }

    // MARK: View-backed surfaces (main thread)

    /// Dump-all mode: a view-backed layer's tree rendered on the CPU at the ring's scale, around the
    /// strokes it holds (page points to pixels like the GPU frames).
    @MainActor func captureSurface(_ view: any InkInstrumentedSurface, content serial: UInt64) {
        guard dumpAll, let root = view.instrumentCaptureLayer else { return }
        lock.lock()
        let busy = writing > 8 || written + writing >= Self.maxDumpAll
        if busy { skipped += 1 } else { writing += 1 }
        lock.unlock()
        guard !busy else { return }
        let k = max(view.instrumentDisplayScale, 1) / CGFloat(scale)
        // Only the part around the strokes it holds (whole pixels), so a frame costs little.
        let ps = max(view.instrumentScale, 0.0001)
        var region = view.instrumentStrokeBounds
        if region.isNull { region = CGRect(x: 0, y: 0, width: 1, height: 1) }
        region = region.insetBy(dx: -24, dy: -24)
        region = CGRect(x: floor(region.minX * ps * k) / (ps * k), y: floor(region.minY * ps * k) / (ps * k),
                        width: ceil(region.width * ps * k) / (ps * k), height: ceil(region.height * ps * k) / (ps * k))
        let w = max(1, Int(ceil(region.width * ps * k))), h = max(1, Int(ceil(region.height * ps * k)))
        let start = CACurrentMediaTime()
        guard w * h <= 40_000_000,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            lock.lock(); writing -= 1; lock.unlock()
            return
        }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: k, y: -k)
        ctx.translateBy(x: -region.minX * ps, y: -region.minY * ps)
        // The view's layer: its sublayers' positions and transforms apply (the flicker defect moves the
        // root).
        root.render(in: ctx)
        let image = ctx.makeImage()
        let cost = CACurrentMediaTime() - start
        let layerID = view.instrumentLedgerLayerID
        let info: [String: Any] = ["layer": layerID, "content": serial, "width": w, "height": h,
                                   "downsample": scale, "captured": start, "cpuRenderMs": cost * 1000,
                                   "pageRect": [Double(region.minX), Double(region.minY), Double(region.width), Double(region.height)],
                                   "pixelsPerPoint": Double(k * ps), "source": "cpu-render"]
        writer.async { [weak self] in
            guard let self else { return }
            if let image { self.writePNG(image, name: "\(layerID)-\(serial).png", info: info) }
            self.lock.lock(); self.writing -= 1; self.written += 1; self.lock.unlock()
        }
    }

    // MARK: Output

    private func runDir() -> URL? {
        if let runDirectory { return runDirectory }
        guard let directory else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let d = directory.appending(path: "run-\(f.string(from: Date()))-\(InkFieldStream.launchID)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        runDirectory = d
        return d
    }

    private func writeAll(_ buf: MTLBuffer, frame: Frame) {
        writer.async { [weak self] in
            guard let self else { return }
            defer { self.lock.lock(); self.writing -= 1; self.written += 1; self.lock.unlock() }
            guard let image = Self.image(buf.contents(), width: frame.width, height: frame.height) else { return }
            self.lock.lock()
            let seq = self.frames.last(where: { $0.layer == frame.layer && $0.content == frame.content })?.sequence ?? 0
            self.lock.unlock()
            self.writePNG(image, name: "\(frame.layer)-\(frame.content).png",
                          info: ["layer": frame.layer, "content": frame.content, "sequence": seq, "width": frame.width,
                                 "height": frame.height, "downsample": self.scale, "captured": frame.captured, "source": "drawable"])
        }
    }

    private func writePNG(_ image: CGImage, name: String, info: [String: Any], into dir: URL? = nil) {
        guard let d = dir ?? runDir() else { return }
        let url = d.appending(path: name)
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return }
        var line = info
        line["file"] = name
        if let data = InkSafeJSON.data(line) {
            let index = d.appending(path: "index.jsonl")
            if let h = try? FileHandle(forWritingTo: index) {
                h.seekToEndOfFile(); h.write(data); h.write(Data("\n".utf8)); try? h.close()
            } else {
                try? (data + Data("\n".utf8)).write(to: index)
            }
        }
    }

    static func image(_ bytes: UnsafeRawPointer, width: Int, height: Int) -> CGImage? {
        let data = Data(bytes: bytes, count: width * height * 4) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        // bgra8Unorm, premultiplied alpha.
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// Writes every frame the ring holds now as PNG into `frames/<stamp>-<reason>/` and returns that
    /// folder's name (relative to the Field folder). Any thread; the GPU readback waits for itself.
    @discardableResult
    func dump(reason: String) -> String {
        lock.lock()
        let held = frames.filter(\.done)
        lock.unlock()
        guard let directory, !held.isEmpty, let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() else { return "" }
        var bufs: [(Frame, MTLBuffer)] = []
        for f in held {
            guard let b = device.makeBuffer(length: f.width * f.height * 4, options: .storageModeShared) else { continue }
            blit.copy(from: f.texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                      sourceSize: MTLSize(width: f.width, height: f.height, depth: 1), to: b, destinationOffset: 0,
                      destinationBytesPerRow: f.width * 4, destinationBytesPerImage: f.width * f.height * 4)
            bufs.append((f, b))
        }
        blit.endEncoding()
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let name = "\(f.string(from: Date()))-\(reason)"
        let d = directory.appending(path: name, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let scale = scale
        cb.addCompletedHandler { [weak self] _ in
            self?.writer.async {
                for (fr, b) in bufs {
                    guard let img = Self.image(b.contents(), width: fr.width, height: fr.height) else { continue }
                    self?.writePNG(img, name: "\(fr.layer)-\(fr.content).png",
                                   info: ["layer": fr.layer, "content": fr.content, "sequence": fr.sequence,
                                          "width": fr.width, "height": fr.height, "downsample": scale,
                                          "captured": fr.captured, "source": "drawable"], into: d)
                }
            }
        }
        cb.commit()
        return "frames/" + name
    }
}
#endif
