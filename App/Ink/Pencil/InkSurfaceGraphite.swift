import CoreGraphics
import Metal
import NibStroke

/// One surface's graphite strokes on the GPU (moved here from InkSurfaceInk, which keeps
/// only call sites). `InkSurfaceInk` lists every stroke in one order; a graphite entry holds a `Span` into this
/// object's stamp and resolve-quad lists, and draws through `draw` between pen strokes. The stroke under the pen draws
/// through `drawLive` from its own ring of buffers. A frame that draws graphite carries the deposit as its
/// passes' colour attachment 1 (`attach`), and InkSurfaceInk draws those passes with its pipelines' deposit variants.
@MainActor final class InkSurfaceGraphite {
    /// A graphite entry's stamps and resolve quads (8 quads to a chunk, `GraphiteResolve.group` stamps each).
    struct Span {
        var stamps: Range<Int> = 0..<0
        var rects: Range<Int> = 0..<0
        var chunks: [GraphiteChunk] = []
        var isEmpty: Bool { stamps.isEmpty }
    }

    /// A span's contents, kept across a rebuild of the lists.
    struct Saved {
        var stamps: [InkGPUGraphiteStamp]
        var rects: [SIMD4<Float>]
        var chunks: [GraphiteChunk]
    }

    /// Pencil strokes draw graphite: the pass is built (graphite only, the old pencil look is gone).
    static var draws: Bool { InkGraphitePass.ready != nil }
    /// A GPU that can never draw graphite (`InkGraphitePass.unsupported`: the simulator's, or one without
    /// programmable blending).
    static let unsupportedGPU: Bool = InkRenderer.shared.map { InkGraphitePass.unsupported($0.device) != nil } ?? true
    /// Graphite only: pencil strokes draw as plain pen lines in their colour and width, so they stay visible,
    /// selectable and erasable, on a GPU that cannot draw graphite and after a failed pass build
    /// (`InkSurfaceView.graphiteReady` then lists every surface's pencil strokes again, as pen pieces). While the pass
    /// builds on a device that can draw graphite, a pencil stroke is listed as graphite and draws nothing until the
    /// pass is ready (`InkSurfaceInk.noteGraphiteReady`; about 0.2 s after launch on the iPad Pro M4). Export draws
    /// graphite on every device (the CPU twin).
    static var plain: Bool { unsupportedGPU || InkGraphitePass.unavailable != nil }
    /// The pass is still building on a device that can draw graphite: pencil strokes wait for it.
    static var waits: Bool { !plain && InkGraphitePass.ready == nil }
    /// DEBUG `pencillook` and the self-test: what pencil strokes draw now (graphite, plain on a GPU that cannot draw
    /// graphite, or waiting for the pass), and the pass state.
    static var lookReport: String {
        let pass = InkGraphitePass.ready != nil ? "ready" : InkGraphitePass.unavailable.map { "unavailable (\($0))" } ?? "not built"
        return "drawn=\(draws ? "graphite" : plain ? "plain" : "waiting");graphite=\(pass)"
    }

    private var items: [InkGPUGraphiteStamp] = []
    private var rects: [SIMD4<Float>] = []
    private var itemBuffer: MTLBuffer?
    private var rectBuffer: MTLBuffer?
    private var itemsWritten = 0
    private var rectsWritten = 0
    /// Changes whenever the stamp and quad lists change (eraser masks: the quads' mask records follow the quads).
    private(set) var listVersion = 0
    /// Eraser masks: per quad of `rects` its mask record (`setMasks`), and the masked spans' first
    /// quads; nil when no listed stroke is masked.
    private var masks: (buffers: InkMaskBuffers, quads: Int, spans: Set<Int>)?
    /// This frame's deposit and parameters (`prepare`), nil when the frame draws no graphite.
    private var frame: (deposit: MTLTexture, params: InkGPUGraphiteParams, pipelines: InkGraphitePass.DepositPipelines)?
    nonisolated(unsafe) private var holding = false

    var count: Int { items.count }
    var isEmpty: Bool { items.isEmpty }
    /// An empty span at the lists' ends (pen entries, and pencil entries drawn plain or waiting for the pass).
    var here: Span { Span(stamps: items.count..<items.count, rects: rects.count..<rects.count) }

    deinit {
        // `hold` changes main-thread state, and the last reference to a surface can drop off the main
        // thread (page-open stamping's task): the release then runs on the main thread.
        guard holding else { return }
        if Thread.isMainThread { InkGraphitePass.ready?.hold(false) } else { DispatchQueue.main.async { InkGraphitePass.ready?.hold(false) } }
    }

    // MARK: lists

    func removeAll() {
        items.removeAll(keepingCapacity: true)
        rects.removeAll(keepingCapacity: true)
        listVersion &+= 1
        hold()
    }

    /// Drops everything from `span` on (an append before the ended strokes rebuilds from there).
    func truncate(at span: Span) {
        items.removeSubrange(span.stamps.lowerBound...)
        rects.removeSubrange(span.rects.lowerBound...)
        itemsWritten = min(itemsWritten, span.stamps.lowerBound)
        rectsWritten = min(rectsWritten, span.rects.lowerBound)
        listVersion &+= 1
        hold()
    }

    /// A stroke's stamps under colour-table entry `stroke`; its bounds (nil when it left no stamp).
    func add(_ st: [GraphiteStamp], stroke: UInt32) -> (span: Span, bounds: CGRect?) {
        let start = items.count, rstart = rects.count
        items.append(contentsOf: st.lazy.map { InkGraphitePass.gpu($0, stroke: stroke) })
        rects.append(contentsOf: GraphiteResolve.rects(st).lazy.map(InkGraphitePass.rect))
        let chunks = GraphiteChunk.chunks(st)
        let b = chunks.reduce(CGRect.null) { $0.union($1.bounds) }
        listVersion &+= 1
        hold()
        return (Span(stamps: start..<items.count, rects: rstart..<rects.count, chunks: chunks), b.isNull ? nil : b)
    }

    func save(_ s: Span) -> Saved { Saved(stamps: Array(items[s.stamps]), rects: Array(rects[s.rects]), chunks: s.chunks) }

    /// The listed stamps and resolve quads (self-test: strokes stamped off the main thread or kept through a replace
    /// list exactly what stamping them again lists). `InkGPUGraphiteStamp` and the quads have no padding bytes.
    var digest: (count: Int, hash: Int) {
        var h = Hasher()
        items.withUnsafeBytes { h.combine(bytes: $0) }
        rects.withUnsafeBytes { h.combine(bytes: $0) }
        return (items.count, h.finalize())
    }

    /// Re-adds a saved span under a new colour-table entry.
    func restore(_ k: Saved, stroke: UInt32) -> Span {
        let start = items.count, rstart = rects.count
        for var s in k.stamps { s.stroke = stroke; items.append(s) }
        rects.append(contentsOf: k.rects)
        listVersion &+= 1
        hold()
        return Span(stamps: start..<items.count, rects: rstart..<rects.count, chunks: k.chunks)
    }

    /// The pass keeps its deposit while any surface lists graphite.
    private func hold() {
        let want = !items.isEmpty
        guard want != holding, let pass = InkGraphitePass.ready else { return }
        holding = want
        pass.hold(want)
    }

    // MARK: GPU

    func invalidate() {
        itemBuffer = nil
        rectBuffer = nil
        itemsWritten = 0
        rectsWritten = 0
    }

    func upload(_ device: MTLDevice) {
        Self.ensure(&itemBuffer, &itemsWritten, items, device)
        Self.ensure(&rectBuffer, &rectsWritten, rects, device)
    }

    /// A span's resolve quads as page rects (the boxes its mask records are built for, `InkMaskRecords(rects:mask:)`).
    func quadRects(_ s: Span) -> [CGRect] {
        guard s.rects.upperBound <= rects.count else { return [] }
        return rects[s.rects].map { r in CGRect(x: CGFloat(r.x), y: CGFloat(r.y), width: CGFloat(r.z), height: CGFloat(r.w)) }
    }

    /// Eraser masks: the masked strokes' spans (as listed now) and their quads' records (`quadRects`,
    /// built once per stroke and mask by InkSurfaceInk's cache). New buffers each time (frames in flight keep theirs).
    func setMasks(_ masked: [(span: Span, records: InkMaskRecords)], device: MTLDevice) {
        let strokes = masked.filter { !$0.span.rects.isEmpty && $0.span.rects.upperBound <= rects.count
            && $0.records.pieces.count == $0.span.rects.count }.map { (first: $0.span.rects.lowerBound, records: $0.records) }
        guard let b = InkMaskBuffers.make(device, pieceCount: rects.count, strokes: strokes, unmasked: InkMaskBuffers.none) else {
            masks = nil
            return
        }
        masks = (b, rects.count, Set(strokes.map { $0.first }))
    }

    /// As InkSurfaceInk's buffers: a buffer that must grow is replaced, appended items are written past what the
    /// GPU reads.
    private static func ensure<T>(_ buf: inout MTLBuffer?, _ written: inout Int, _ items: [T], _ device: MTLDevice) {
        let need = max(items.count, 1) * MemoryLayout<T>.stride
        if buf == nil || buf!.length < need {
            var cap = max(need, 64 * 1024)
            if let b = buf { cap = max(cap, b.length * 2) }
            buf = device.makeBuffer(length: cap, options: .storageModeShared)
            written = 0
        }
        guard let b = buf, written < items.count else { return }
        items.withUnsafeBytes { src in
            let stride = MemoryLayout<T>.stride
            (b.contents() + written * stride).copyMemory(from: src.baseAddress! + written * stride, byteCount: (items.count - written) * stride)
        }
        written = items.count
    }

    /// Before anything of the frame draws: whether it draws graphite, its deposit (sized as `target`) and parameters.
    func prepare(_ target: MTLTexture, pixelsPerPoint: Double, in cb: MTLCommandBuffer, live: Bool) {
        frame = nil
        guard !items.isEmpty || live, let pass = InkGraphitePass.ready,
              let d = pass.deposit(width: target.width, height: target.height) else { return }
        frame = (d, pass.params(pixelsPerPoint: pixelsPerPoint), pass.pipelines)
    }

    /// This frame's passes carry the deposit (colour attachment 1), so every pipeline in them must be a deposit
    /// variant: these (the pass's own). Nil when the frame draws no graphite.
    var depositPipelines: InkGraphitePass.DepositPipelines? { frame?.pipelines }

    /// `p`, or a copy of it with this frame's deposit at colour attachment 1 when the frame draws graphite.
    func attach(_ p: MTLRenderPassDescriptor) -> MTLRenderPassDescriptor {
        guard let f = frame, let c = p.copy() as? MTLRenderPassDescriptor else { return p }
        InkGraphitePass.attachDeposit(f.deposit, to: c)
        return c
    }

    /// One listed graphite stroke (in `region` only its chunks that meet it) into the open ink encoder; the caller
    /// sets its own pipeline again afterwards.
    func draw(_ s: Span, stroke: UInt32, enc: MTLRenderCommandEncoder, colors: MTLBuffer, region: CGRect?) {
        guard let pass = InkGraphitePass.ready, let f = frame, let ib = itemBuffer, let rb = rectBuffer else { return }
        var st: [Range<Int>] = [], rc: [Range<Int>] = []
        if let region, GraphiteResolve.perGroup(s.rects, stamps: s.stamps.count) {
            let g = GraphiteChunk.size / GraphiteResolve.group
            for c in s.chunks where c.bounds.intersects(region) {
                let a = (s.stamps.lowerBound + c.range.lowerBound)..<(s.stamps.lowerBound + c.range.upperBound)
                let q0 = s.rects.lowerBound + c.range.lowerBound / GraphiteResolve.group
                let b = q0..<min(q0 + g, s.rects.upperBound)
                if let p = st.last, p.upperBound == a.lowerBound { st[st.count - 1] = p.lowerBound..<a.upperBound } else { st.append(a) }
                if let p = rc.last, p.upperBound == b.lowerBound { rc[rc.count - 1] = p.lowerBound..<b.upperBound } else { rc.append(b) }
            }
        } else {
            // Whole stroke, or one box quad (the scissor keeps a region frame inside its region).
            st = [s.stamps]
            rc = [s.rects]
        }
        // Its quads' mask records, when it is masked and they were built for the lists as they are.
        let m = masks.flatMap { $0.spans.contains(s.rects.lowerBound) && s.rects.upperBound <= $0.quads ? $0.buffers : nil }
        pass.encode(enc, stamps: ib, stampRanges: st, strokeStart: s.stamps.lowerBound, rects: rb, rectRanges: rc, stroke: stroke,
                    colors: colors, params: f.params, masks: m)
    }

    // MARK: the stroke under the pen

    private final class Slot {
        var stamps: MTLBuffer?
        var rects: MTLBuffer?
        var color: MTLBuffer?
        var written = 0
        var rectsWritten = 0
        var serial: UInt64 = 0
    }
    private let slots = (0..<3).map { _ in Slot() }
    private var nextSlot = 0

    /// The live stroke: its settled stamps (written once per slot) and quads of whole groups, then the preview's.
    func drawLive(_ g: GraphiteLive, color: InkColor, serial: UInt64, enc: MTLRenderCommandEncoder, device: MTLDevice) {
        guard let pass = InkGraphitePass.ready, let f = frame else { return }
        let slot = slots[nextSlot]
        nextSlot = (nextSlot + 1) % slots.count
        let settled = g.stamps, preview = g.preview
        let n = settled.count + preview.count
        guard n > 0 else { return }
        let stride = MemoryLayout<InkGPUGraphiteStamp>.stride, rstride = MemoryLayout<SIMD4<Float>>.stride
        let group = GraphiteResolve.group
        let quads = (n + group - 1) / group + 2
        if slot.stamps == nil || slot.stamps!.length < n * stride {
            var cap = max(2048, (slot.stamps?.length ?? 0) / stride)
            while cap < n { cap *= 2 }
            slot.stamps = device.makeBuffer(length: cap * stride, options: .storageModeShared)
            slot.written = 0
        }
        if slot.rects == nil || slot.rects!.length < quads * rstride {
            var cap = max(128, (slot.rects?.length ?? 0) / rstride)
            while cap < quads { cap *= 2 }
            slot.rects = device.makeBuffer(length: cap * rstride, options: .storageModeShared)
            slot.rectsWritten = 0
        }
        if slot.color == nil { slot.color = device.makeBuffer(length: 16, options: .storageModeShared) }
        guard let buf = slot.stamps, let rbuf = slot.rects, let cbuf = slot.color else { return }
        var c = InkRenderer.strokeInfo(color)
        cbuf.contents().copyMemory(from: &c, byteCount: 16)
        if slot.serial != serial || slot.written > settled.count { slot.written = 0; slot.rectsWritten = 0 }
        slot.serial = serial
        let out = buf.contents().bindMemory(to: InkGPUGraphiteStamp.self, capacity: buf.length / stride)
        for i in slot.written..<settled.count { out[i] = InkGraphitePass.gpu(settled[i], stroke: 0) }
        slot.written = settled.count
        for (k, s) in preview.enumerated() { out[settled.count + k] = InkGraphitePass.gpu(s, stroke: 0) }
        // Quads: whole groups of settled stamps once per slot; the rest (the last settled group and the preview) now.
        let r = rbuf.contents().bindMemory(to: SIMD4<Float>.self, capacity: rbuf.length / rstride)
        let whole = settled.count / group
        if slot.rectsWritten < whole {
            let done = GraphiteResolve.rects(Array(settled[(slot.rectsWritten * group)..<(whole * group)]), collapse: false)
            for (k, q) in done.enumerated() { r[slot.rectsWritten + k] = InkGraphitePass.rect(q) }
            slot.rectsWritten = whole
        }
        let rest = GraphiteResolve.rects(Array(settled[(whole * group)...]) + preview, collapse: false)
        for (k, q) in rest.enumerated() { r[whole + k] = InkGraphitePass.rect(q) }
        // Dense shading: one box quad when the group quads would cover more (`GraphiteResolve.rects`).
        var box = CGRect.null, sum = 0.0
        for k in 0..<(whole + rest.count) {
            let q = CGRect(x: CGFloat(r[k].x), y: CGFloat(r[k].y), width: CGFloat(r[k].z), height: CGFloat(r[k].w))
            box = box.union(q)
            sum += GraphiteResolve.area([q])
        }
        var quadRange = 0..<(whole + rest.count)
        if quadRange.count > 1, sum >= GraphiteResolve.area([box]) {
            r[quadRange.upperBound] = InkGraphitePass.rect(box)
            quadRange = quadRange.upperBound..<(quadRange.upperBound + 1)
        }
        pass.encode(enc, stamps: buf, stampRanges: [0..<n], strokeStart: 0, rects: rbuf, rectRanges: [quadRange], stroke: 0,
                    colors: cbuf, params: f.params)
    }
}
