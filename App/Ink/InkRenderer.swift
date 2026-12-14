import Metal
import CoreGraphics
import NibStroke

// GPU structs; layouts must match NibInk.metal. Nonisolated: the display core builds and encodes them
// on the main thread; the self-tests and checkers may use other threads.

/// One quadratic piece: p0 in page points, a = p1 - p0, b = p0 - 2 p1 + p2 (computed in Double so the
/// shader's p0-relative maths keeps its precision), the three radii, the stroke's table index and
/// whether the piece's neighbours in its stroke are in the same buffer right before and after it
/// (bit 0 previous, bit 1 next).
nonisolated struct InkGPUSegment {
    var p0: SIMD2<Float>
    var a: SIMD2<Float>
    var b: SIMD2<Float>
    var r0: Float
    var r1: Float
    var r2: Float
    var stroke: UInt32
    /// Bit 0: has a previous piece in its stroke, bit 1: has a next one; bits 16...31: the nib's
    /// (1 - minor over major axis) x 65535, 0 for a round nib (every tool but the fountain pen).
    var flags: UInt32
    /// A flat nib's cos and sin of its angle, two snorm16 values (low half cos), so the fragment stage does not
    /// evaluate them per pixel. 0 for a round nib.
    var nib: UInt32 = 0
}

/// Per stroke: premultiplied colour.
nonisolated struct InkGPUStroke {
    var color: SIMD4<Float>
}

/// Eraser masks (InkMask.h): one masked piece's record, page points. Layout must match InkMaskPiece.
nonisolated struct InkGPUMaskPiece {
    var ref: SIMD2<Float>
    var winding: Int32
    var edgeStart: UInt32
    var edgeCount: UInt32
    var pad: UInt32 = 0
}

/// One mask edge, page points. Layout must match InkMaskEdge.
nonisolated struct InkGPUMaskEdge {
    var a: SIMD2<Float>
    var b: SIMD2<Float>
}

/// A masked stroke's pieces for the GPU, built once per stroke: per piece (in order) nil when the piece shows whole
/// (no edge near it, inside the region: drawn as unmasked), else its record, whose `edgeStart` counts from the
/// start of `edges`.
nonisolated struct InkMaskRecords: Sendable {
    var pieces: [InkGPUMaskPiece?]
    var edges: [InkGPUMaskEdge]

    init(pieces: [InkGPUMaskPiece?], edges: [InkGPUMaskEdge]) {
        self.pieces = pieces; self.edges = edges
    }

    /// Each piece's record from its box: its control points' box grown by 1.5 x its largest radius plus 16 page points.
    /// The GPU draws a piece inside an oriented box grown by its radius plus (ramp / 2 + 1) pixels, whose axis-aligned
    /// box is at most sqrt 2 times that past the control points; with the ramp's reach for the edge distance this
    /// box holds every pixel the piece draws, and every edge near enough to change it, while a pixel is at most
    /// 3.8 page points (the page stack's smallest zoom is well inside that).
    init(_ segments: [QuadSegment], mask: InkMask) {
        self.init(boxes: segments.map { seg in
            let g = 1.5 * seg.maxRadius + 16
            return CGRect(x: min(seg.p0.x, seg.p1.x, seg.p2.x), y: min(seg.p0.y, seg.p1.y, seg.p2.y),
                          width: max(seg.p0.x, seg.p1.x, seg.p2.x) - min(seg.p0.x, seg.p1.x, seg.p2.x),
                          height: max(seg.p0.y, seg.p1.y, seg.p2.y) - min(seg.p0.y, seg.p1.y, seg.p2.y))
                .insetBy(dx: -g, dy: -g)
        }, mask: mask)
    }

    /// A graphite stroke's resolve quads (page rects, `GraphiteResolve.rects`). The GPU resolves a quad
    /// over its rect grown by one pixel (NibGraphite.metal); the rect grown by 16 page points holds that pixel (at
    /// most 3.8 page points, as above) and every edge within the ramp's reach of it.
    init(rects: [CGRect], mask: InkMask) {
        self.init(boxes: rects.map { $0.insetBy(dx: -16, dy: -16) }, mask: mask)
    }

    /// One record per box (nil: the box lies inside the region with no edge in it).
    private init(boxes: [CGRect], mask: InkMask) {
        var pieces: [InkGPUMaskPiece?] = []
        var edges: [InkGPUMaskEdge] = []
        pieces.reserveCapacity(boxes.count)
        for box in boxes {
            let l = mask.local(in: box)
            if l.edges.isEmpty, l.winding != 0 { pieces.append(nil); continue }
            pieces.append(InkGPUMaskPiece(ref: SIMD2(Float(l.reference.x), Float(l.reference.y)), winding: Int32(l.winding),
                                          edgeStart: UInt32(edges.count), edgeCount: UInt32(l.edges.count)))
            for e in l.edges {
                edges.append(InkGPUMaskEdge(a: SIMD2(Float(e.a.x), Float(e.a.y)), b: SIMD2(Float(e.b.x), Float(e.b.y))))
            }
        }
        self.pieces = pieces
        self.edges = edges
    }

    /// Flag 4 (masked) of `InkGPUSegment.flags`.
    static let flag: UInt32 = 4
}

/// The mask buffers of one draw: per piece its record index (read only for pieces with the flag), the records and the
/// edges. `InkRenderer.bindMasks` binds them, or a placeholder when a draw has none.
nonisolated struct InkMaskBuffers {
    var index: MTLBuffer
    var pieces: MTLBuffer
    var edges: MTLBuffer

    /// The index of a graphite resolve quad without a record (NibGraphite.metal).
    static let none: UInt32 = 0xFFFF_FFFF

    /// Collects records for pieces `segments` (the GPU pieces, flags set) from `(first piece, records)` per masked
    /// stroke, in any order; nil when there are none. `unmasked`: the index of a piece without a record (graphite's
    /// resolve quads, which have no flags, read `InkMaskBuffers.none`).
    static func make(_ device: MTLDevice, pieceCount: Int, strokes: [(first: Int, records: InkMaskRecords)],
                     unmasked: UInt32 = 0) -> InkMaskBuffers? {
        guard !strokes.isEmpty, pieceCount > 0 else { return nil }
        var index = [UInt32](repeating: unmasked, count: pieceCount)
        var pieces: [InkGPUMaskPiece] = []
        var edges: [InkGPUMaskEdge] = []
        for (first, r) in strokes {
            let base = UInt32(edges.count)
            edges.append(contentsOf: r.edges)
            for (i, p) in r.pieces.enumerated() {
                guard var p, first + i < pieceCount else { continue }
                p.edgeStart += base
                index[first + i] = UInt32(pieces.count)
                pieces.append(p)
            }
        }
        if pieces.isEmpty { pieces.append(InkGPUMaskPiece(ref: .zero, winding: 0, edgeStart: 0, edgeCount: 0)) }
        if edges.isEmpty { edges.append(InkGPUMaskEdge(a: .zero, b: .zero)) }
        func buffer<T>(_ a: [T]) -> MTLBuffer? {
            a.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
        }
        guard let i = buffer(index), let p = buffer(pieces), let e = buffer(edges) else { return nil }
        i.label = "Nib ink mask index"
        return InkMaskBuffers(index: i, pieces: p, edges: e)
    }
}

nonisolated struct InkGPUUniforms {
    var origin: SIMD2<Float>
    var pixelsPerPoint: SIMD2<Float>
    var viewSize: SIMD2<Float>
    /// Page points per pixel: the coverage ramp, the box margin and the straight-piece tolerance.
    var pixel: Float
    /// Width of the edge's coverage ramp in pixels (`InkEdge.rampPixels`; 2.3, PencilKit's).
    var ramp: Float = Float(InkEdge.rampPixels)
}

/// Where a render target sits on the page.
nonisolated struct InkViewport: Equatable, Sendable {
    /// Page point at the target's top-left corner.
    var origin: CGPoint
    /// Target pixels per page point along x and y (equal unless the target was rounded to whole pixels).
    var pixelsPerPoint: CGSize
    /// Page points per pixel for the anti-aliasing ramp.
    var pixel: Double
    var width: Int
    var height: Int

    var uniforms: InkGPUUniforms {
        InkGPUUniforms(origin: SIMD2(Float(origin.x), Float(origin.y)),
                       pixelsPerPoint: SIMD2(Float(pixelsPerPoint.width), Float(pixelsPerPoint.height)),
                       viewSize: SIMD2(Float(width), Float(height)), pixel: Float(pixel))
    }

    /// The page rect the target covers.
    var pageRect: CGRect {
        CGRect(x: origin.x, y: origin.y, width: Double(width) / pixelsPerPoint.width,
               height: Double(height) / pixelsPerPoint.height)
    }

    /// Whole target pixels covering `rect` (page points), clipped to the target; nil when they miss it.
    func scissor(_ rect: CGRect) -> MTLScissorRect? {
        guard !rect.isNull else { return nil }
        let x0 = max(0, Int(floor((rect.minX - origin.x) * pixelsPerPoint.width)))
        let y0 = max(0, Int(floor((rect.minY - origin.y) * pixelsPerPoint.height)))
        let x1 = min(width, Int(ceil((rect.maxX - origin.x) * pixelsPerPoint.width)))
        let y1 = min(height, Int(ceil((rect.maxY - origin.y) * pixelsPerPoint.height)))
        guard x1 > x0, y1 > y0 else { return nil }
        return MTLScissorRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }
}

/// Strokes uploaded for drawing: every piece in one buffer, one colour per stroke. Built for one render
/// and dropped after it (finished ink), or rewritten in place (the live ring).
nonisolated final class InkBatch: @unchecked Sendable {
    var segments: MTLBuffer?
    var strokes: MTLBuffer?
    var strokeCount: Int
    var segmentCount: Int
    /// The masked strokes' records (nil: no masked piece).
    var masks: InkMaskBuffers?

    init(segments: MTLBuffer?, strokes: MTLBuffer?, strokeCount: Int, segmentCount: Int, masks: InkMaskBuffers? = nil) {
        self.segments = segments; self.strokes = strokes; self.strokeCount = strokeCount; self.segmentCount = segmentCount
        self.masks = masks
    }

    static var empty: InkBatch { InkBatch(segments: nil, strokes: nil, strokeCount: 0, segmentCount: 0) }
}

/// Nib's Metal ink renderer: pipelines and encoding shared by every ink view and the self test. One
/// render pass per target: an optional copy of a background texture, an optional clear of the scissor
/// rect, then one instanced draw of every piece (4 vertices each, a triangle strip). Immutable after
/// init, so it is used from the main thread and the ink render queue alike.
nonisolated final class InkRenderer: @unchecked Sendable {
    static let shared: InkRenderer? = InkRenderer()

    static let colorFormat = MTLPixelFormat.bgra8Unorm

    let device: MTLDevice
    let queue: MTLCommandQueue
    let strokePipeline: MTLRenderPipelineState
    /// Full-target copy of a texture (read by pixel) and full-target clear (no blending); the display core
    /// uses them to start a frame from the previous one.
    let copyPipeline: MTLRenderPipelineState
    let clearPipeline: MTLRenderPipelineState
    /// The stroke pipeline's descriptor (today's functions), kept for the speed C2 pipeline and its test.
    let strokeDescriptor: MTLRenderPipelineDescriptor
    /// The copy and clear descriptors, from which the graphite pass builds their variants for
    /// passes that carry its deposit (`InkGraphitePass.DepositPipelines`, only when the look is graphite).
    let copyDescriptor: MTLRenderPipelineDescriptor
    let clearDescriptor: MTLRenderPipelineDescriptor

    /// Speed C2 (`-inkCoreTightQuads YES`, default off): `strokePipeline` draws with `inkStrokeVertexTight` and
    /// `inkStrokeFragmentTight` (quads grown 0.05 pixel past the coverage ramp, a neighbour box test before the join
    /// test's distances; round nibs only, flat nibs as today). Pixel-identical by the bound in NibInk.metal and by
    /// `-NibInkTightQuadsTest` on the simulator's GPU; not yet on the iPad's. Off: today's pipeline, built as before.
    static let tightQuads: Bool = {
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "-inkCoreTightQuads"), i + 1 < a.count { return ["YES", "1", "true"].contains(a[i + 1]) }
        return false
    }()

    /// The speed C2 stroke pipeline on `base` (the stroke descriptor). The C2 test also builds it with today's vertex
    /// function (`vertex: "inkStrokeVertex"`) and with its counting fragment (`counting`, a float target, additive).
    static func tightPipeline(_ device: MTLDevice, _ library: MTLLibrary, _ base: MTLRenderPipelineDescriptor,
                              vertex: String = "inkStrokeVertexTight", counting: Bool = false) -> MTLRenderPipelineState? {
        guard let v = library.makeFunction(name: vertex),
              let f = library.makeFunction(name: counting ? "inkStrokeFragmentTightCount" : "inkStrokeFragmentTight"),
              let d = base.copy() as? MTLRenderPipelineDescriptor else { return nil }
        d.label = "Nib ink strokes (C2)"
        d.vertexFunction = v
        d.fragmentFunction = f
        return try? device.makeRenderPipelineState(descriptor: d)
    }

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary(),
              let strokeVertex = library.makeFunction(name: "inkStrokeVertex"),
              let strokeFragment = library.makeFunction(name: "inkStrokeFragment"),
              let fullVertex = library.makeFunction(name: "inkFullVertex"),
              let copyFragment = library.makeFunction(name: "inkCopyFragment"),
              let clearFragment = library.makeFunction(name: "inkClearFragment") else { return nil }
        self.device = device
        self.queue = queue
        queue.label = "Nib ink"

        let stroke = MTLRenderPipelineDescriptor()
        stroke.label = "Nib ink strokes"
        stroke.vertexFunction = strokeVertex
        stroke.fragmentFunction = strokeFragment
        let c = stroke.colorAttachments[0]!
        c.pixelFormat = Self.colorFormat
        // Premultiplied source over.
        c.isBlendingEnabled = true
        c.rgbBlendOperation = .add
        c.alphaBlendOperation = .add
        c.sourceRGBBlendFactor = .one
        c.sourceAlphaBlendFactor = .one
        c.destinationRGBBlendFactor = .oneMinusSourceAlpha
        c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        let copy = MTLRenderPipelineDescriptor()
        copy.label = "Nib ink copy"
        copy.vertexFunction = fullVertex
        copy.fragmentFunction = copyFragment
        copy.colorAttachments[0].pixelFormat = Self.colorFormat
        let clear = MTLRenderPipelineDescriptor()
        clear.label = "Nib ink clear"
        clear.vertexFunction = fullVertex
        clear.fragmentFunction = clearFragment
        clear.colorAttachments[0].pixelFormat = Self.colorFormat
        guard let strokeState = try? device.makeRenderPipelineState(descriptor: stroke),
              let copyState = try? device.makeRenderPipelineState(descriptor: copy),
              let clearState = try? device.makeRenderPipelineState(descriptor: clear) else { return nil }
        strokeDescriptor = stroke
        strokePipeline = Self.tightQuads ? (Self.tightPipeline(device, library, stroke) ?? strokeState) : strokeState
        copyPipeline = copyState
        clearPipeline = clearState
        copyDescriptor = copy
        clearDescriptor = clear
        guard let none = device.makeBuffer(length: 64, options: .storageModeShared) else { return nil }
        none.label = "Nib ink no masks"
        noMasks = none
        assert(MemoryLayout<InkGPUSegment>.stride == 48)
        assert(MemoryLayout<InkGPUStroke>.stride == 16)
        assert(MemoryLayout<InkGPUUniforms>.stride == 32)
        assert(MemoryLayout<InkGPUMaskPiece>.stride == 24)
        assert(MemoryLayout<InkGPUMaskEdge>.stride == 16)
    }

    /// Bound in place of mask buffers for draws without a masked piece (no piece has the flag, so the shaders
    /// never read it; bound so every buffer the stroke functions take is set).
    let noMasks: MTLBuffer

    /// Binds a draw's mask buffers to fragment buffers 3, 4 and 5 (NibInk.metal and NibHighlight.metal), or the
    /// placeholder.
    func bindMasks(_ masks: InkMaskBuffers?, _ enc: MTLRenderCommandEncoder) {
        enc.setFragmentBuffer(masks?.index ?? noMasks, offset: 0, index: 3)
        enc.setFragmentBuffer(masks?.pieces ?? noMasks, offset: 0, index: 4)
        enc.setFragmentBuffer(masks?.edges ?? noMasks, offset: 0, index: 5)
    }

    // MARK: Uploads

    /// Uploads finished strokes (page space, back to front).
    func makeBatch(_ strokes: [EngineStroke]) -> InkBatch {
        makeBatch(strokes, indices: strokes.indices, meeting: nil, margin: 0)
    }

    /// Uploads the pieces of `strokes[indices]` that can draw a pixel inside `rect` (page points; nil:
    /// all of them), in stroke order (rule 14, cull before the GPU): strokes by their stored bounds,
    /// then pieces by their control boxes. `margin` is the page
    /// distance beyond a piece's swept area that still counts (the anti-aliasing ramp, at least one
    /// pixel). A piece keeps its neighbour flag only when the neighbour is kept too: a dropped neighbour
    /// is farther than `margin` from every pixel of `rect`, so wherever it would win the join test the
    /// kept piece's coverage is 0 anyway, and the pixels come out the same as with every piece.
    func makeBatch(_ strokes: [EngineStroke], indices: Range<Int>, meeting rect: CGRect?, margin: Double) -> InkBatch {
        var segs: [InkGPUSegment] = []
        var table: [InkGPUStroke] = []
        var masked: [(first: Int, records: InkMaskRecords)] = []
        for i in indices {
            let stroke = strokes[i]
            if let rect, !stroke.bounds.insetBy(dx: -margin, dy: -margin).intersects(rect) {
                continue
            }
            let pieces = stroke.segments
            guard !pieces.isEmpty else { continue }
            let index = UInt32(table.count)
            let before = segs.count
            let records = stroke.pageMask.map { InkMaskRecords(pieces, mask: $0) }
            let kept = Self.append(pieces, stroke: index, meeting: rect, margin: margin, to: &segs)
            if segs.count > before { table.append(Self.strokeInfo(stroke.color)) }
            if let records {
                // The kept pieces' records, in the order they were appended.
                var r = InkMaskRecords(pieces: [], edges: records.edges)
                for (k, j) in kept.enumerated() {
                    r.pieces.append(records.pieces[j])
                    if records.pieces[j] != nil { segs[before + k].flags |= InkMaskRecords.flag }
                }
                masked.append((before, r))
            }
        }
        let batch = makeBatch(segs, table)
        batch.masks = InkMaskBuffers.make(device, pieceCount: segs.count, strokes: masked)
        return batch
    }

    /// Uploads one stroke in progress from its shaped points (page space).
    func makeLiveBatch(_ points: [StrokePoint], color: InkColor) -> InkBatch {
        let pieces = QuadFitter.segments(points)
        var segs: [InkGPUSegment] = []
        Self.append(pieces, stroke: 0, meeting: nil, margin: 0, to: &segs)
        return makeBatch(segs, [Self.strokeInfo(color)])
    }

    private func makeBatch(_ segs: [InkGPUSegment], _ table: [InkGPUStroke]) -> InkBatch {
        guard !segs.isEmpty,
              let segBuffer = segs.withUnsafeBytes({
                  device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
              }),
              let strokeBuffer = table.withUnsafeBytes({
                  device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
              }) else { return .empty }
        segBuffer.label = "Nib ink segments"
        return InkBatch(segments: segBuffer, strokes: strokeBuffer, strokeCount: table.count, segmentCount: segs.count)
    }

    static func gpuSegment(_ s: QuadSegment, stroke: UInt32, flags: UInt32) -> InkGPUSegment {
        let ax = Double(s.p1.x - s.p0.x), ay = Double(s.p1.y - s.p0.y)
        let bx = Double(s.p0.x - 2 * s.p1.x + s.p2.x), by = Double(s.p0.y - 2 * s.p1.y + s.p2.y)
        return InkGPUSegment(p0: SIMD2(Float(s.p0.x), Float(s.p0.y)), a: SIMD2(Float(ax), Float(ay)),
                             b: SIMD2(Float(bx), Float(by)), r0: Float(s.r0), r1: Float(s.r1), r2: Float(s.r2),
                             stroke: stroke, flags: flags | nibFlags(ratio: s.nibRatio),
                             nib: nibBits(angle: s.nibAngle, ratio: s.nibRatio))
    }

    /// The upper half of `InkGPUSegment.flags` for a nib axis ratio: (1 - ratio) x 65535, 0 for a round nib.
    static func nibFlags(ratio: Float) -> UInt32 {
        guard ratio < 1, ratio.isFinite else { return 0 }
        return UInt32(min(max(((1 - max(ratio, 0.01)) * 65535).rounded(), 1), 65535)) << 16
    }

    /// `InkGPUSegment.nib` for a nib angle (radians): cos (low half) and sin as snorm16, as Metal's
    /// unpack_snorm2x16_to_float reads them; 0 for a round nib.
    static func nibBits(angle: Float, ratio: Float) -> UInt32 {
        guard ratio < 1, ratio.isFinite, angle.isFinite else { return 0 }
        func snorm(_ v: Float) -> UInt32 { UInt32(UInt16(bitPattern: Int16((min(max(v, -1), 1) * 32767).rounded()))) }
        return snorm(sin(angle)) << 16 | snorm(cos(angle))
    }

    /// Appends the pieces that meet `rect` (all without one); returns their indices in `pieces`.
    @discardableResult
    private static func append(_ pieces: [QuadSegment], stroke: UInt32, meeting rect: CGRect?, margin: Double,
                               to segs: inout [InkGPUSegment]) -> [Int] {
        segs.reserveCapacity(segs.count + pieces.count)
        let last = pieces.count - 1
        var previousKept = false
        var kept: [Int] = []
        for (i, s) in pieces.enumerated() {
            if let rect {
                let m = s.maxRadius + margin
                let minX = min(s.p0.x, s.p1.x, s.p2.x) - m, maxX = max(s.p0.x, s.p1.x, s.p2.x) + m
                let minY = min(s.p0.y, s.p1.y, s.p2.y) - m, maxY = max(s.p0.y, s.p1.y, s.p2.y) + m
                guard maxX >= rect.minX, minX <= rect.maxX, maxY >= rect.minY, minY <= rect.maxY else {
                    if previousKept { segs[segs.count - 1].flags &= ~2 }
                    previousKept = false
                    continue
                }
            }
            let flags: UInt32 = (previousKept ? 1 : 0) | (i < last ? 2 : 0)
            segs.append(gpuSegment(s, stroke: stroke, flags: flags))
            kept.append(i)
            previousKept = true
        }
        return kept
    }

    static func strokeInfo(_ c: InkColor) -> InkGPUStroke {
        let a = Float(min(max(c.a, 0), 1))
        return InkGPUStroke(color: SIMD4(Float(c.r) * a, Float(c.g) * a, Float(c.b) * a, a))
    }

    // MARK: Targets

    func makeColorTexture(width: Int, height: Int) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.colorFormat, width: max(width, 1),
                                                         height: max(height, 1), mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        return device.makeTexture(descriptor: d)
    }

    // MARK: Encoding

    /// One render pass into `target`: `background` copied in whole (or the target cleared to `clear`);
    /// then, inside `scissor` when given, the scissor rect cleared to transparent when `clearsScissor`,
    /// and `batch` drawn over it.
    func encode(_ batch: InkBatch?, viewport: InkViewport, target: MTLTexture, background: MTLTexture?,
                clear: MTLClearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0),
                scissor: MTLScissorRect? = nil, clearsScissor: Bool = false,
                in commandBuffer: MTLCommandBuffer) {
        let pass = MTLRenderPassDescriptor()
        let color = pass.colorAttachments[0]!
        color.texture = target
        color.loadAction = background == nil ? .clear : .dontCare
        color.clearColor = clear
        color.storeAction = .store
        guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        enc.label = "Nib ink"
        if let background {
            enc.setRenderPipelineState(copyPipeline)
            enc.setFragmentTexture(background, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        if let scissor { enc.setScissorRect(scissor) }
        if clearsScissor {
            enc.setRenderPipelineState(clearPipeline)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        if let batch, batch.segmentCount > 0, let segs = batch.segments, let strokes = batch.strokes {
            var uniforms = viewport.uniforms
            enc.setRenderPipelineState(strokePipeline)
            enc.setVertexBuffer(segs, offset: 0, index: 0)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<InkGPUUniforms>.stride, index: 1)
            enc.setFragmentBuffer(segs, offset: 0, index: 0)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<InkGPUUniforms>.stride, index: 1)
            enc.setFragmentBuffer(strokes, offset: 0, index: 2)
            bindMasks(batch.masks, enc)
            // Pieces are in stroke order, so instance order is the blend order (back to front).
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: batch.segmentCount)
        }
        enc.endEncoding()
    }
}
