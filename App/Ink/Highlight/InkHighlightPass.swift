import Metal
import CoreGraphics
import NibStroke

/// Nib Ink's highlighter pass (shaders in NibHighlight.metal).
///
/// It renders a factor image: opaque, white where nothing is highlighted, and per pixel the product over
/// highlighter strokes of `1 - opacity x coverage x (1 - colour)`, each stroke counted once with its largest
/// coverage. The layer that shows it has `compositingFilter = "multiplyBlendMode"`, so the render server
/// multiplies the paper, the PDF and anything else under the layer by it, which plain alpha cannot
/// reproduce. `HighlightRasterizer` in NibKit is the CPU twin.
///
/// Modes, same pixels: `exact` is one pass with programmable blending (Apple GPUs: the iPad, Apple silicon
/// Macs); `passes` is two passes per stroke through a coverage texture (the simulator, which cannot read
/// render targets). `alpha` is the rejected plain alpha route, kept only for the decision page.
nonisolated final class InkHighlightPass: @unchecked Sendable {
    static let shared: InkHighlightPass? = InkHighlightPass()

    /// `overlay` (defaults v5): largest coverage per stroke, source over at the highlighter's opacity on a
    /// transparent layer, no multiply; saved strokes draw this way while the highlighter is not a Nib Ink tool.
    enum Mode: String { case exact, passes, alpha, overlay }

    struct Stroke {
        var segments: [QuadSegment]
        /// Straight colour; alpha is the highlighter's opacity.
        var color: InkColor
        /// A masked stroke's records (eraser masks, InkMask.h), one per piece; nil unmasked.
        var mask: InkMaskRecords? = nil

        init(segments: [QuadSegment], color: InkColor, mask: InkMaskRecords? = nil) {
            self.segments = segments; self.color = color; self.mask = mask
        }

        /// A finished stroke, with its mask's records built once here.
        init(_ s: EngineStroke, color: InkColor) {
            let segs = s.segments
            self.init(segments: segs, color: color, mask: s.pageMask.map { InkMaskRecords(segs, mask: $0) })
        }
    }

    let device: MTLDevice
    private let exact: MTLRenderPipelineState?
    private let coverage: MTLRenderPipelineState
    private let resolve: MTLRenderPipelineState
    private let alpha: MTLRenderPipelineState
    private let overlay: MTLRenderPipelineState
    /// Why the one-pass pipeline is missing (nil when it exists).
    let exactError: String?
    static let colorFormat = MTLPixelFormat.bgra8Unorm
    static let baseFormat = MTLPixelFormat.rgba8Unorm
    static let tagFormat = MTLPixelFormat.r16Uint
    static let coverageFormat = MTLPixelFormat.r16Float

    var hasExact: Bool { exact != nil }
    /// The mode the app draws with.
    var defaultMode: Mode { exact != nil ? .exact : .passes }

    private init?() {
        guard let r = InkRenderer.shared, let library = r.device.makeDefaultLibrary(),
              let vertex = library.makeFunction(name: "nibHighlightVertex"),
              let exactFragment = library.makeFunction(name: "nibHighlightFragment"),
              let coverageFragment = library.makeFunction(name: "nibHighlightCoverageFragment"),
              let fullVertex = library.makeFunction(name: "nibHighlightFullVertex"),
              let resolveFragment = library.makeFunction(name: "nibHighlightResolveFragment"),
              let alphaFragment = library.makeFunction(name: "nibHighlightAlphaFragment"),
              let overlayFragment = library.makeFunction(name: "nibHighlightOverlayFragment") else { return nil }
        device = r.device

        let e = MTLRenderPipelineDescriptor()
        e.label = "Nib highlighter (one pass)"
        e.vertexFunction = vertex
        e.fragmentFunction = exactFragment
        e.colorAttachments[0].pixelFormat = Self.colorFormat
        e.colorAttachments[1].pixelFormat = Self.baseFormat
        e.colorAttachments[2].pixelFormat = Self.tagFormat
        #if targetEnvironment(simulator)
        // The simulator cannot read render targets: this compile always failed there, and a failed compile is not
        // cached, so every launch asked the Metal compiler service again (0.3 to 47 s on a loaded Mac, the first
        // open's stall). Same result as before: the two-pass route.
        exact = nil
        exactError = "simulator: no programmable blending"
        #else
        do {
            exact = try r.device.makeRenderPipelineState(descriptor: e)
            exactError = nil
        } catch {
            exact = nil
            exactError = String(describing: error)
        }
        #endif

        let c = MTLRenderPipelineDescriptor()
        c.label = "Nib highlighter coverage (largest per pixel)"
        c.vertexFunction = vertex
        c.fragmentFunction = coverageFragment
        let cc = c.colorAttachments[0]!
        cc.pixelFormat = Self.coverageFormat
        cc.isBlendingEnabled = true
        cc.rgbBlendOperation = .max
        cc.alphaBlendOperation = .max
        cc.sourceRGBBlendFactor = .one
        cc.destinationRGBBlendFactor = .one
        cc.sourceAlphaBlendFactor = .one
        cc.destinationAlphaBlendFactor = .one

        let m = MTLRenderPipelineDescriptor()
        m.label = "Nib highlighter multiply"
        m.vertexFunction = fullVertex
        m.fragmentFunction = resolveFragment
        let mc = m.colorAttachments[0]!
        mc.pixelFormat = Self.colorFormat
        mc.isBlendingEnabled = true
        mc.rgbBlendOperation = .add
        mc.alphaBlendOperation = .add
        mc.sourceRGBBlendFactor = .destinationColor
        mc.destinationRGBBlendFactor = .zero
        mc.sourceAlphaBlendFactor = .zero
        mc.destinationAlphaBlendFactor = .one

        let a = MTLRenderPipelineDescriptor()
        a.label = "Nib highlighter (plain alpha, decision page only)"
        a.vertexFunction = vertex
        a.fragmentFunction = alphaFragment
        let ac = a.colorAttachments[0]!
        ac.pixelFormat = Self.colorFormat
        ac.isBlendingEnabled = true
        ac.rgbBlendOperation = .add
        ac.alphaBlendOperation = .add
        ac.sourceRGBBlendFactor = .one
        ac.sourceAlphaBlendFactor = .one
        ac.destinationRGBBlendFactor = .oneMinusSourceAlpha
        ac.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        let o = MTLRenderPipelineDescriptor()
        o.label = "Nib highlighter overlay"
        o.vertexFunction = fullVertex
        o.fragmentFunction = overlayFragment
        let oc = o.colorAttachments[0]!
        oc.pixelFormat = Self.colorFormat
        oc.isBlendingEnabled = true
        oc.rgbBlendOperation = .add
        oc.alphaBlendOperation = .add
        oc.sourceRGBBlendFactor = .one
        oc.sourceAlphaBlendFactor = .one
        oc.destinationRGBBlendFactor = .oneMinusSourceAlpha
        oc.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        guard let cp = try? device.makeRenderPipelineState(descriptor: c),
              let mp = try? device.makeRenderPipelineState(descriptor: m),
              let ap = try? device.makeRenderPipelineState(descriptor: a),
              let op = try? device.makeRenderPipelineState(descriptor: o) else { return nil }
        coverage = cp
        resolve = mp
        alpha = ap
        overlay = op
    }

    // MARK: Scratch attachments

    private var scratchSize = (0, 0)
    private var base: MTLTexture?
    private var tag: MTLTexture?
    private var coverageTexture: MTLTexture?
    /// Whether the one-pass scratch attachments live in tile memory only (no memory cost).
    private(set) var memoryless = false

    private func texture(_ format: MTLPixelFormat, _ w: Int, _ h: Int, _ mode: MTLStorageMode, read: Bool = false) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
        d.usage = read ? [.renderTarget, .shaderRead] : .renderTarget
        d.storageMode = mode
        return device.makeTexture(descriptor: d)
    }

    private func scratch(_ w: Int, _ h: Int) -> (MTLTexture, MTLTexture)? {
        if scratchSize != (w, h) || base == nil || tag == nil {
            #if targetEnvironment(simulator)
            let canMemoryless = false
            #else
            let canMemoryless = device.supportsFamily(.apple2)
            #endif
            memoryless = canMemoryless
            base = texture(Self.baseFormat, w, h, canMemoryless ? .memoryless : .private)
            tag = texture(Self.tagFormat, w, h, canMemoryless ? .memoryless : .private)
            scratchSize = (w, h)
        }
        guard let base, let tag else { return nil }
        return (base, tag)
    }

    private func coverageScratch(_ w: Int, _ h: Int) -> MTLTexture? {
        if coverageTexture?.width != w || coverageTexture?.height != h {
            coverageTexture = texture(Self.coverageFormat, w, h, .private, read: true)
        }
        return coverageTexture
    }

    // MARK: Buffers

    /// Three buffer pairs, one per frame in flight.
    private final class Slot { var segs: MTLBuffer?; var colors: MTLBuffer? }
    private let slots = (0..<3).map { _ in Slot() }
    private var next = 0

    private struct Upload {
        var segs: MTLBuffer
        var colors: MTLBuffer
        var count: Int
        /// Per stroke: its pieces and bounds (page points).
        var strokes: [(range: Range<Int>, bounds: CGRect)]
        var masks: InkMaskBuffers?
    }

    private func upload(_ strokes: [Stroke]) -> Upload? {
        var segs: [InkGPUSegment] = []
        var colors: [InkGPUStroke] = []
        var ranges: [(range: Range<Int>, bounds: CGRect)] = []
        var masked: [(first: Int, records: InkMaskRecords)] = []
        for s in strokes where !s.segments.isEmpty {
            let start = segs.count
            let last = s.segments.count - 1
            var bounds = CGRect.null
            for (j, q) in s.segments.enumerated() {
                var flags: UInt32 = (j > 0 ? 1 : 0) | (j < last ? 2 : 0)
                if let m = s.mask, j < m.pieces.count, m.pieces[j] != nil { flags |= InkMaskRecords.flag }
                segs.append(InkRenderer.gpuSegment(q, stroke: UInt32(colors.count), flags: flags))
                bounds = bounds.union(q.bounds)
            }
            if let m = s.mask { masked.append((start, m)) }
            ranges.append((start..<segs.count, bounds))
            colors.append(InkGPUStroke(color: SIMD4(Float(s.color.r), Float(s.color.g), Float(s.color.b), Float(s.color.a))))
        }
        guard !segs.isEmpty else { return nil }
        let slot = slots[next]
        next = (next + 1) % slots.count
        let segBytes = segs.count * MemoryLayout<InkGPUSegment>.stride
        let colorBytes = colors.count * MemoryLayout<InkGPUStroke>.stride
        if (slot.segs?.length ?? 0) < segBytes {
            slot.segs = device.makeBuffer(length: max(segBytes * 2, 16 * 1024), options: .storageModeShared)
        }
        if (slot.colors?.length ?? 0) < colorBytes {
            slot.colors = device.makeBuffer(length: max(colorBytes * 2, 1024), options: .storageModeShared)
        }
        guard let sb = slot.segs, let cb = slot.colors else { return nil }
        segs.withUnsafeBytes { sb.contents().copyMemory(from: $0.baseAddress!, byteCount: segBytes) }
        colors.withUnsafeBytes { cb.contents().copyMemory(from: $0.baseAddress!, byteCount: colorBytes) }
        return Upload(segs: sb, colors: cb, count: segs.count, strokes: ranges,
                      masks: InkMaskBuffers.make(device, pieceCount: segs.count, strokes: masked))
    }

    // MARK: Encode

    /// One frame of `strokes` (in order) into `target`: cleared to white (factor 1) for the multiply modes,
    /// to clear for `alpha`. `viewport`: the frame uses only this top-left part of a larger drawable (the
    /// surface's fixed drawable during a zoom); outside it the target keeps older pixels nothing shows.
    func encode(_ strokes: [Stroke], mode: Mode, uniforms: InkGPUUniforms, target: MTLTexture,
                viewport: MTLViewport? = nil, in cb: MTLCommandBuffer) {
        let mode: Mode = (mode == .exact && exact == nil) ? .passes : mode
        let up = upload(strokes)
        if mode == .passes || mode == .overlay {
            encodePasses(up, uniforms: uniforms, target: target, viewport: viewport, overlay: mode == .overlay, in: cb)
            return
        }
        let p = MTLRenderPassDescriptor()
        let c = p.colorAttachments[0]!
        c.texture = target
        c.loadAction = .clear
        c.clearColor = mode == .alpha ? MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            : MTLClearColor(red: 1, green: 1, blue: 1, alpha: 1)
        c.storeAction = .store
        if mode == .exact {
            guard let (b, t) = scratch(target.width, target.height) else { return }
            for (i, tex) in [(1, b), (2, t)] {
                let a = p.colorAttachments[i]!
                a.texture = tex
                a.loadAction = .clear
                a.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
                a.storeAction = .dontCare
            }
        }
        guard let enc = cb.makeRenderCommandEncoder(descriptor: p) else { return }
        enc.label = "Nib highlighter (\(mode.rawValue))"
        if let viewport { enc.setViewport(viewport) }
        defer { enc.endEncoding() }
        guard let up else { return }
        enc.setRenderPipelineState(mode == .exact ? exact! : alpha)
        var u = uniforms
        enc.setVertexBytes(&u, length: MemoryLayout<InkGPUUniforms>.stride, index: 1)
        enc.setFragmentBytes(&u, length: MemoryLayout<InkGPUUniforms>.stride, index: 1)
        enc.setVertexBuffer(up.segs, offset: 0, index: 0)
        enc.setFragmentBuffer(up.segs, offset: 0, index: 0)
        enc.setFragmentBuffer(up.colors, offset: 0, index: 2)
        InkRenderer.shared?.bindMasks(up.masks, enc)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: up.count)
    }

    /// Two passes per stroke: its largest coverage into the coverage texture, then the factor image times
    /// the factor of that coverage, both clipped to the stroke's pixels.
    private func encodePasses(_ up: Upload?, uniforms: InkGPUUniforms, target: MTLTexture, viewport: MTLViewport?,
                              overlay isOverlay: Bool = false, in cb: MTLCommandBuffer) {
        let clear = MTLRenderPassDescriptor()
        clear.colorAttachments[0].texture = target
        clear.colorAttachments[0].loadAction = .clear
        clear.colorAttachments[0].clearColor = isOverlay ? MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            : MTLClearColor(red: 1, green: 1, blue: 1, alpha: 1)
        clear.colorAttachments[0].storeAction = .store
        cb.makeRenderCommandEncoder(descriptor: clear)?.endEncoding()
        guard let up, let cov = coverageScratch(target.width, target.height) else { return }
        let w = viewport.map { min(target.width, Int($0.width)) } ?? target.width
        let h = viewport.map { min(target.height, Int($0.height)) } ?? target.height
        let view = InkViewport(origin: CGPoint(x: CGFloat(uniforms.origin.x), y: CGFloat(uniforms.origin.y)),
                               pixelsPerPoint: CGSize(width: CGFloat(uniforms.pixelsPerPoint.x), height: CGFloat(uniforms.pixelsPerPoint.y)),
                               pixel: Double(uniforms.pixel), width: w, height: h)
        let margin = Double(uniforms.pixel) * (Double(uniforms.ramp) + 2)
        var u = uniforms
        for (i, s) in up.strokes.enumerated() {
            guard let sc = view.scissor(s.bounds.insetBy(dx: -margin, dy: -margin)) else { continue }
            let a = MTLRenderPassDescriptor()
            a.colorAttachments[0].texture = cov
            a.colorAttachments[0].loadAction = .clear
            a.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            a.colorAttachments[0].storeAction = .store
            guard let e1 = cb.makeRenderCommandEncoder(descriptor: a) else { return }
            e1.label = "Nib highlighter coverage"
            if let viewport { e1.setViewport(viewport) }
            e1.setScissorRect(sc)
            e1.setRenderPipelineState(coverage)
            e1.setVertexBytes(&u, length: MemoryLayout<InkGPUUniforms>.stride, index: 1)
            e1.setFragmentBytes(&u, length: MemoryLayout<InkGPUUniforms>.stride, index: 1)
            e1.setVertexBuffer(up.segs, offset: 0, index: 0)
            e1.setFragmentBuffer(up.segs, offset: 0, index: 0)
            InkRenderer.shared?.bindMasks(up.masks, e1)
            e1.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: s.range.count,
                              baseInstance: s.range.lowerBound)
            e1.endEncoding()
            let b = MTLRenderPassDescriptor()
            b.colorAttachments[0].texture = target
            b.colorAttachments[0].loadAction = .load
            b.colorAttachments[0].storeAction = .store
            guard let e2 = cb.makeRenderCommandEncoder(descriptor: b) else { return }
            e2.label = isOverlay ? "Nib highlighter overlay" : "Nib highlighter multiply"
            e2.setScissorRect(sc)
            e2.setRenderPipelineState(isOverlay ? overlay : resolve)
            e2.setFragmentTexture(cov, index: 0)
            e2.setFragmentBuffer(up.colors, offset: i * MemoryLayout<InkGPUStroke>.stride, index: 0)
            e2.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            e2.endEncoding()
        }
    }
}
