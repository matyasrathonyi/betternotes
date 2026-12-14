import CoreGraphics
import Foundation
import Metal
import NibStroke

/// One graphite stamp for the GPU; layout must match `GraphiteStampGPU` in NibGraphite.metal (24 bytes). The
/// values are exact copies of `GraphiteStamp`'s (it is stored on this grid), so the CPU twin draws what the GPU
/// is given.
nonisolated struct InkGPUGraphiteStamp {
    var center: SIMD2<Float>
    var a: UInt16
    var b: UInt16
    var angle: UInt16
    var depth: UInt16
    var amount: UInt16
    var skew: UInt8
    var pad: UInt8 = 0
    var stroke: UInt32
}

/// Must match `GraphiteParams` in NibGraphite.metal.
nonisolated struct InkGPUGraphiteParams {
    var darkCap: Float
    var fill: Float
    var sheen: Float
    var pixelWiden: Float
    var lod: Float
    var texelsPerPoint: Float
    var knotStep: Float
    var paperRamp: Float
    var unused: Float
    var secondScale: Float
    var secondWeight: Float
    var pad: Float = 0
    var secondOffset: SIMD2<Float>
}

/// Nib Ink's graphite pencil pass (shader NibGraphite.metal; CPU twin GraphiteRasterizer).
///
/// A stroke draws in two steps: its stamps into a deposit (amount ADD, depth MAX), then resolve quads over its stamp
/// groups (`GraphiteResolve`) that turn the deposit into graphite against the paper and lay it source-over with the
/// graphite-share rule (graphite caps against earlier graphite only and greys pen ink; NibGraphite.metal), clearing
/// the deposit's stroke channels. The deposit is the ink pass's colour attachment 1 (`attachDeposit`), memoryless
/// where the GPU keeps it in tile memory and cleared to zero when the pass starts; stamps blend into it by fixed
/// function and the resolve reads it by framebuffer fetch, so stamps and resolves stay in primitive order without
/// raster order groups, between pen strokes in the ink pass's own encoder. Every pipeline drawn in such a pass has
/// the deposit's format at attachment 1 (`withDeposit`: InkRenderer's deposit variants). A GPU that cannot draw
/// graphite (`unsupported`) draws pencil strokes plain (`InkSurfaceGraphite.plain`).
///
/// Built off the main thread (`startLoading`, at launch): paper generation, texture upload and pipelines. Until
/// `ready` returns it, pencil strokes wait and draw when it is ready.
nonisolated final class InkGraphitePass: @unchecked Sendable {
    let device: MTLDevice
    let stamp: MTLRenderPipelineState
    let resolve: MTLRenderPipelineState
    let height: MTLTexture
    let knots: MTLTexture
    let widen: MTLBuffer
    /// Bound for the resolve's mask buffers when a draw has no masked quad (never read then).
    let noMasks: MTLBuffer
    let model: GraphiteModel
    /// Seconds the build took (paper excluded when it was already made).
    let buildSeconds: Double

    static let depositFormat = MTLPixelFormat.rgba16Float

    #if DEBUG
    /// Stamp ranges `encode` drew, and those that did not start at a stamp group of their stroke (self-test).
    nonisolated(unsafe) static var rangesDrawn = 0
    nonisolated(unsafe) static var rangesOffGroup = 0
    #endif

    /// `d` (a copy) with the deposit's format at colour attachment 1 and nothing written there: the pipelines of pen
    /// strokes, copies and clears in a pass that carries the deposit.
    static func withDeposit(_ d: MTLRenderPipelineDescriptor) -> MTLRenderPipelineDescriptor {
        let c = d.copy() as! MTLRenderPipelineDescriptor
        c.colorAttachments[1].pixelFormat = depositFormat
        c.colorAttachments[1].writeMask = []
        c.label = (d.label ?? "Nib ink") + " (graphite deposit)"
        return c
    }

    /// Why the device cannot draw the graphite look (nil: it can). Programmable blending (framebuffer fetch) and
    /// memoryless render targets, Apple2 (A8) and later in Apple's Metal feature set tables (raster order groups, which
    /// the earlier design needed, are Apple4 and later). The pipelines, the deposit variants included, are built in `init`, which fails
    /// where a GPU still cannot; a device without memoryless targets gets a private deposit (`deposit`).
    static func unsupported(_ device: MTLDevice) -> String? {
        if !device.supportsFamily(.apple2) { return "no programmable blending (GPU family below Apple2)" }
        // The iOS simulator's GPU reports Apple2 but rejects the resolve ("reading from a rendertarget is not supported").
        if isSimulator { return "the simulator's GPU cannot read a render target (no programmable blending)" }
        return nil
    }

    /// The pen, copy and clear pipelines for an ink pass that carries the deposit (colour attachment 1, nothing
    /// written there). Built with the pass; a pass exists only with all of them, so a frame that carries the deposit
    /// never draws with a pipeline that lacks it.
    struct DepositPipelines {
        let pen: MTLRenderPipelineState
        let copy: MTLRenderPipelineState
        let clear: MTLRenderPipelineState
    }
    let pipelines: DepositPipelines

    private static func depositPipelines(_ device: MTLDevice, _ library: MTLLibrary) -> DepositPipelines? {
        guard let r = InkRenderer.shared else { return nil }
        func make(_ d: MTLRenderPipelineDescriptor) -> MTLRenderPipelineState? {
            try? device.makeRenderPipelineState(descriptor: withDeposit(d))
        }
        // The pen as `InkRenderer.strokePipeline` (the tight quads when on, today's pipeline otherwise).
        let pen = InkRenderer.tightQuads ? (InkRenderer.tightPipeline(device, library, withDeposit(r.strokeDescriptor)) ?? make(r.strokeDescriptor))
            : make(r.strokeDescriptor)
        guard let pen, let copy = make(r.copyDescriptor), let clear = make(r.clearDescriptor) else { return nil }
        return DepositPipelines(pen: pen, copy: copy, clear: clear)
    }

    #if targetEnvironment(simulator)
    private static let isSimulator = true
    #else
    private static let isSimulator = false
    #endif

    /// `colorFormat`: the ink layer's pixel format. Nil when the device cannot (see `unsupported`) or a pipeline fails.
    init?(device: MTLDevice, library: MTLLibrary, colorFormat: MTLPixelFormat, model: GraphiteModel = .standard,
          paper: GraphitePaper = .shared) {
        let t0 = Date()
        self.device = device
        self.model = model
        guard Self.unsupported(device) == nil,
              let sv = library.makeFunction(name: "nibGraphiteStampVertex"),
              let so = library.makeFunction(name: "nibGraphiteStamp"),
              let rv = library.makeFunction(name: "nibGraphiteResolveVertex"),
              let ro = library.makeFunction(name: "nibGraphiteResolve") else { return nil }
        func pipeline(_ label: String, _ v: MTLFunction, _ f: MTLFunction, _ setup: (MTLRenderPipelineDescriptor) -> Void)
            -> MTLRenderPipelineState? {
            let d = MTLRenderPipelineDescriptor()
            d.label = label
            d.vertexFunction = v
            d.fragmentFunction = f
            d.colorAttachments[0].pixelFormat = colorFormat
            d.colorAttachments[1].pixelFormat = Self.depositFormat
            setup(d)
            return try? device.makeRenderPipelineState(descriptor: d)
        }
        guard let a = pipeline("Nib graphite stamps", sv, so, { d in
                  // No ink colour; the deposit: amount (.r) added, depth (.a) by max, the share (.g) kept.
                  d.colorAttachments[0].writeMask = []
                  let c = d.colorAttachments[1]!
                  c.isBlendingEnabled = true
                  c.rgbBlendOperation = .add
                  c.alphaBlendOperation = .max
                  c.sourceRGBBlendFactor = .one
                  c.destinationRGBBlendFactor = .one
                  c.sourceAlphaBlendFactor = .one
                  c.destinationAlphaBlendFactor = .one
                  c.writeMask = [.red, .alpha]
              }),
              let b = pipeline("Nib graphite resolve", rv, ro, { d in
                  let c = d.colorAttachments[0]!
                  c.isBlendingEnabled = true
                  c.rgbBlendOperation = .add
                  c.alphaBlendOperation = .add
                  c.sourceRGBBlendFactor = .one
                  c.sourceAlphaBlendFactor = .one
                  c.destinationRGBBlendFactor = .oneMinusSourceAlpha
                  c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
              }) else { return nil }
        guard let deposit = Self.depositPipelines(device, library) else { return nil }
        stamp = a
        resolve = b
        pipelines = deposit
        let probe = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.depositFormat, width: 16, height: 16, mipmapped: false)
        probe.usage = .renderTarget
        probe.storageMode = .memoryless
        depositStorage = device.makeTexture(descriptor: probe) != nil ? .memoryless : .private
        // Paper textures.
        let n = GraphitePaper.size
        let hd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: n, height: n, mipmapped: false)
        hd.usage = .shaderRead
        hd.storageMode = .shared
        guard let ht = device.makeTexture(descriptor: hd) else { return nil }
        paper.height.withUnsafeBytes { ht.replace(region: MTLRegionMake2D(0, 0, n, n), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: n) }
        ht.label = "Nib graphite paper height"
        height = ht
        let kd = MTLTextureDescriptor()
        kd.textureType = .type2DArray
        kd.pixelFormat = .r8Unorm
        kd.width = n / 2
        kd.height = n / 2
        kd.arrayLength = GraphitePaper.knotCount
        kd.mipmapLevelCount = GraphitePaper.levelCount
        kd.usage = .shaderRead
        kd.storageMode = .shared
        guard let kt = device.makeTexture(descriptor: kd) else { return nil }
        for l in 1...GraphitePaper.levelCount {
            let m = n >> l
            paper.knots[l - 1].withUnsafeBytes { raw in
                for s in 0..<GraphitePaper.knotCount {
                    kt.replace(region: MTLRegionMake2D(0, 0, m, m), mipmapLevel: l - 1, slice: s,
                               withBytes: raw.baseAddress! + s * m * m, bytesPerRow: m, bytesPerImage: m * m)
                }
            }
        }
        kt.label = "Nib graphite paper knots"
        knots = kt
        guard let wb = GraphiteRasterizer.widenTable.withUnsafeBytes({
            device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
        }) else { return nil }
        widen = wb
        guard let none = device.makeBuffer(length: 64, options: .storageModeShared) else { return nil }
        none.label = "Nib graphite no masks"
        noMasks = none
        buildSeconds = Date().timeIntervalSince(t0)
    }

    static func gpu(_ s: GraphiteStamp, stroke: UInt32) -> InkGPUGraphiteStamp {
        func u16(_ v: Double, _ k: Double) -> UInt16 { UInt16(min(max((v * k).rounded(), 0), 65535)) }
        let ang = (s.angle * GraphiteStamp.angleQuantum).rounded()
        return InkGPUGraphiteStamp(center: SIMD2(Float(s.x), Float(s.y)), a: u16(s.a, GraphiteStamp.axisQuantum),
                                   b: u16(s.b, GraphiteStamp.axisQuantum), angle: UInt16(Int(ang) & 0xFFFF),
                                   depth: u16(s.depth, GraphiteStamp.depthQuantum), amount: u16(s.amount, GraphiteStamp.amountQuantum),
                                   skew: UInt8(min(max((s.skew * GraphiteStamp.skewQuantum).rounded(), 0), 255)), stroke: stroke)
    }

    static func rect(_ r: CGRect) -> SIMD4<Float> { SIMD4(Float(r.minX), Float(r.minY), Float(r.width), Float(r.height)) }

    func makeBuffer(_ stamps: [GraphiteStamp], stroke: UInt32 = 0) -> MTLBuffer? {
        guard !stamps.isEmpty else { return nil }
        let g = stamps.map { Self.gpu($0, stroke: stroke) }
        return g.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
    }

    func makeRectBuffer(_ stamps: [GraphiteStamp]) -> MTLBuffer? {
        let r = GraphiteResolve.rects(stamps).map(Self.rect)
        guard !r.isEmpty else { return nil }
        return r.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
    }

    /// Parameters for a frame at `pixelsPerPoint`.
    func params(pixelsPerPoint: Double) -> InkGPUGraphiteParams {
        InkGPUGraphiteParams(darkCap: Float(model.darkCap), fill: Float(model.fill), sheen: Float(model.sheen),
                             pixelWiden: Float(model.pixelWiden),
                             lod: Float(log2(GraphitePaper.texelsPerPoint / pixelsPerPoint)),
                             texelsPerPoint: Float(GraphitePaper.texelsPerPoint), knotStep: Float(GraphitePaper.knotStep),
                             paperRamp: Float(GraphitePaper.ramp), unused: 0, secondScale: Float(GraphitePaper.secondScale),
                             secondWeight: Float(GraphitePaper.secondWeight),
                             secondOffset: SIMD2(Float(GraphitePaper.secondOffset.x), Float(GraphitePaper.secondOffset.y)))
    }

    // MARK: deposit (main thread)

    /// Memoryless where supported (no memory; Apple GPUs keep it in tile memory), else private (`init`).
    let depositStorage: MTLStorageMode
    /// Deposits by target size (two surfaces of different sizes draw in turn).
    private var deposits: [SIMD2<Int>: MTLTexture] = [:]
    private var holders = 0
    /// Deposits made (tests, run reports), and the bytes the kept ones hold (0 when memoryless).
    private(set) var depositBuilds = 0
    var depositBytes: Int { depositStorage == .memoryless ? 0 : deposits.values.reduce(0) { $0 + $1.width * $1.height * 8 } }

    /// The deposit for a pass whose attachment 0 is `width` x `height` pixels (attachments share one size).
    func deposit(width: Int, height: Int) -> MTLTexture? {
        let key = SIMD2(width, height)
        if let t = deposits[key] { return t }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.depositFormat, width: width, height: height, mipmapped: false)
        d.usage = .renderTarget
        d.storageMode = depositStorage
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        t.label = "Nib graphite deposit"
        if deposits.count >= 4 { deposits.removeAll() }
        deposits[key] = t
        depositBuilds += 1
        return t
    }

    /// `p` with the deposit at colour attachment 1, cleared to zero at the start and not stored.
    static func attachDeposit(_ deposit: MTLTexture, to p: MTLRenderPassDescriptor) {
        let c = p.colorAttachments[1]!
        c.texture = deposit
        c.loadAction = .clear
        c.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        c.storeAction = .dontCare
    }

    /// A surface lists graphite (or stopped): the deposits are dropped when none does, one main-queue turn later (a
    /// page reload or an erase empties a surface's list and fills it again at once).
    func hold(_ on: Bool) {
        holders = max(0, holders + (on ? 1 : -1))
        guard holders == 0 else { return }
        DispatchQueue.main.async { [self] in if holders == 0 { freeDeposit() } }
    }

    /// Drops the deposits (memory warning, no surface with graphite); the next frame that needs one makes it.
    func freeDeposit() {
        deposits.removeAll()
    }

    // MARK: encoding

    /// Draws one stroke into the ink pass's open encoder, whose pass carries the deposit (`attachDeposit`): its stamps
    /// (`stampRanges` of `stamps`), then its resolve quads (`rectRanges` of `rects`) with colour-table entry `stroke`.
    /// `colors` the stroke table. The caller binds the frame's InkGPUUniforms at index 1 and sets its own pipeline
    /// again afterwards. Stamps draw `GraphiteRasterizer.stampGroup` to a quad, counted from each range's
    /// start, so every range must start where a group of its stroke does (`strokeStart`: the stroke's first stamp in
    /// `stamps`; a range starts there or at a `GraphiteChunk`). DEBUG builds count the ranges and any that do not.
    /// `masks`: eraser masks, per quad of `rects` (from offset 0) its record or `InkMaskBuffers.none`; nil: none.
    func encode(_ enc: MTLRenderCommandEncoder, stamps: MTLBuffer, stampRanges: [Range<Int>], strokeStart: Int, rects: MTLBuffer,
                rectOffset: Int = 0, rectRanges: [Range<Int>], stroke: UInt32, colors: MTLBuffer, params: InkGPUGraphiteParams,
                masks: InkMaskBuffers? = nil) {
        #if DEBUG
        for r in stampRanges where !r.isEmpty {
            Self.rangesDrawn += 1
            if (r.lowerBound - strokeStart) % GraphiteRasterizer.stampGroup != 0 {
                Self.rangesOffGroup += 1
                assertionFailure("graphite stamps \(r) start inside a group of the stroke at \(strokeStart)")
            }
        }
        #endif
        var g = params
        if stampRanges.contains(where: { !$0.isEmpty }) {
            enc.setRenderPipelineState(stamp)
            enc.setVertexBuffer(stamps, offset: 0, index: 0)
            enc.setVertexBytes(&g, length: MemoryLayout<InkGPUGraphiteParams>.stride, index: 3)
            enc.setVertexBuffer(widen, offset: 0, index: 4)
            let n = GraphiteRasterizer.stampGroup
            for r in stampRanges where !r.isEmpty {
                var range = SIMD2<UInt32>(UInt32(r.lowerBound), UInt32(r.upperBound))
                enc.setVertexBytes(&range, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 5)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: (r.count + n - 1) / n)
            }
        }
        guard rectRanges.contains(where: { !$0.isEmpty }) else { return }
        // Mask indices count quads from the start of `rects`; an offset would shift the quads but not their records.
        assert(rectOffset == 0 || masks == nil, "graphite mask records with a quad buffer offset")
        var s = stroke
        enc.setRenderPipelineState(resolve)
        enc.setVertexBuffer(rects, offset: rectOffset, index: 0)
        enc.setVertexBytes(&s, length: MemoryLayout<UInt32>.stride, index: 2)
        enc.setFragmentBuffer(colors, offset: 0, index: 2)
        enc.setFragmentBytes(&g, length: MemoryLayout<InkGPUGraphiteParams>.stride, index: 3)
        enc.setFragmentTexture(height, index: 1)
        enc.setFragmentTexture(knots, index: 2)
        var masked: UInt32 = masks != nil ? 1 : 0
        enc.setVertexBuffer(masks?.index ?? noMasks, offset: 0, index: 6)
        enc.setVertexBytes(&masked, length: MemoryLayout<UInt32>.stride, index: 7)
        enc.setFragmentBuffer(masks?.pieces ?? noMasks, offset: 0, index: 4)
        enc.setFragmentBuffer(masks?.edges ?? noMasks, offset: 0, index: 5)
        for r in rectRanges where !r.isEmpty {
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: r.count, baseInstance: r.lowerBound)
        }
    }
}
