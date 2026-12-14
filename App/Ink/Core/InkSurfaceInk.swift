import Metal
import CoreGraphics
import NibStroke

/// The strokes one `InkSurfaceView` draws, as GPU pieces.
///
/// One ordered list: the page's finished strokes, then the strokes that ended under the pen and wait
/// for the editor (`ended`), each with its pieces exactly as the input frames drew them. The pieces of
/// all of them sit in one buffer in this order (a piece's neighbours in its stroke are next to it, as
/// the shader's join test needs), with one colour per stroke. Appending writes only the new pieces;
/// any other change rebuilds the buffer (a new one, so frames still on the GPU keep theirs).
///
/// The stroke under the pen is written per frame into a small ring of buffers (`LiveRing`): its frozen
/// pieces once per ring slot, the open tail every frame.
///
/// A pencil stroke is a graphite entry: stamps and resolve quads in
/// `InkSurfaceGraphite`'s own lists, with chunks so a region redraw draws only the stamps near it. Every frame draws
/// the entries in list order: a run of pen strokes in one instanced draw, then a pencil stroke, then the next run,
/// so pencil and pen overlap in stroke order. A pen entry has an empty graphite span and a pencil entry an empty
/// piece range, so code that counts pieces is unchanged. On a GPU that cannot draw graphite, or after a failed pass
/// build (`InkSurfaceGraphite.plain`, `relistPencilPlain`), a pencil stroke is listed as plain pen pieces.
/// A page open stamps its pencil strokes off the main thread, and a full replace keeps the stamps of the strokes it
/// did not change (`GraphiteKey`).
@MainActor final class InkSurfaceInk {
    struct Entry {
        var id: UInt64
        var color: InkColor
        var bounds: CGRect
        /// Pieces drawn (page points).
        var range: Range<Int>
        /// Ended under the pen; the editor has not committed it yet.
        var ended: Bool
        /// A graphite stroke's stamps and resolve quads (InkSurfaceGraphite).
        var graphite = InkSurfaceGraphite.Span()
        /// A finished graphite stroke's content (`GraphiteKey`); nil for pen strokes and strokes ended under the pen
        /// until the editor commits them.
        var graphiteKey: GraphiteKey? = nil
        /// A graphite entry's stroke: stamped off the main thread at page open, and listed again as pen pieces if the
        /// graphite pass fails to build (`relistPencilPlain`).
        var pencil: EngineStroke? = nil
        /// Listed at page open; its stamps are built off the main thread and filled in when they land.
        var stampsPending = false
        /// A masked pen stroke's mask records (eraser masks, InkMask.h), one per piece of `range`; nil unmasked.
        var mask: InkMaskRecords? = nil
    }

    /// What a finished pencil stroke's stamps
    /// follow from (points, width, transform; the page width is fixed). A full replace (erase, undo, lasso, paste)
    /// keeps the stamps of the strokes it did not change instead of stamping every pencil stroke of the page again on
    /// the main thread.
    struct GraphiteKey: Hashable, Sendable {
        var hash: Int
        var count: Int
        var width: Double
        var transform: [CGFloat]

        init(_ s: EngineStroke) {
            var h = Hasher()
            for p in s.points {
                h.combine(p.x); h.combine(p.y); h.combine(p.t); h.combine(p.r)
                h.combine(p.force); h.combine(p.altitude); h.combine(p.azimuth)
            }
            hash = h.finalize()
            count = s.points.count
            width = s.width
            let t = s.transform
            transform = [t.a, t.b, t.c, t.d, t.tx, t.ty]
        }
    }

    private(set) var entries: [Entry] = []
    private var pieces: [InkGPUSegment] = []
    private var colors: [InkGPUStroke] = []
    private var segBuffer: MTLBuffer?
    private var colorBuffer: MTLBuffer?
    /// Pieces and colours already in the buffers (the rest is written before the next encode).
    private var segWritten = 0
    private var colorWritten = 0
    /// Graphite strokes on the GPU (InkSurfaceGraphite.swift).
    private let graphiteInk = InkSurfaceGraphite()
    /// The masked entries' records for the GPU (nil: none), rebuilt in `upload` after `masksDirty` (a masked entry
    /// added, or pieces moved).
    private var maskBuffers: InkMaskBuffers?
    private var masksDirty = false
    /// The graphite lists' version the graphite mask records were built for (`InkSurfaceGraphite.setMasks`).
    private var graphiteMaskVersion = -1

    /// Masked strokes' GPU records by content, so a full replace (every eraser move)
    /// builds records only for the strokes whose geometry or mask changed. The key holds the mask's path identity
    /// (kept alive by the cached stroke, so it stays unique) and the stroke's content hash; a hit is checked with `==`.
    /// `maskCache` holds what was looked up since the last replace began, `maskCacheLast` the rest of what the
    /// previous replace listed, until the next upload.
    private struct MaskCacheKey: Hashable {
        var mask: ObjectIdentifier
        var stroke: GraphiteKey
        var graphite: Bool
    }
    private struct MaskCached {
        var stroke: EngineStroke
        var records: InkMaskRecords
    }
    private var maskCache: [MaskCacheKey: MaskCached] = [:]
    private var maskCacheLast: [MaskCacheKey: MaskCached] = [:]
    /// Masked strokes whose records were built (not taken from the cache) since launch (self-test).
    private(set) static var maskRecordBuilds = 0

    /// `s`'s mask records (pen pieces, or graphite quads with `graphite`), from the cache or `build`.
    private func cachedRecords(_ s: EngineStroke, graphite: Bool, build: () -> InkMaskRecords) -> InkMaskRecords? {
        guard let m = s.mask else { return nil }
        let key = MaskCacheKey(mask: ObjectIdentifier(m.path), stroke: GraphiteKey(s), graphite: graphite)
        if let c = maskCache[key] ?? maskCacheLast[key], c.stroke == s {
            maskCache[key] = c
            return c.records
        }
        let r = build()
        Self.maskRecordBuilds += 1
        maskCache[key] = MaskCached(stroke: s, records: r)
        return r
    }
    /// A frame of this surface was drawn with graphite in it before the graphite pass was built (`noteGraphiteReady`).
    private var graphiteMissed = false
    var ledgerPage: UInt64 = 0
    /// Changes with every change of what the listed strokes draw (the surface skips the ink layer's present
    /// while only the highlighter changes).
    private(set) var version = 0
    /// The page width the pencil's grain is computed for, live and finished alike (its slots are page points
    /// on a 612 pt page, `PencilGrain.lineWidth`).
    static let pencilPageWidth = 612.0
    /// Lifts whose finished pencil stamps differed from the last frame's (a late force value).
    private(set) static var pencilLiftMismatches = 0

    var count: Int { entries.count - endedCount }
    private(set) var endedCount = 0

    // MARK: Changes

    /// A full replace. `pencilOffMain` (page load from the surface view): when none of the strokes is listed
    /// already (a page being opened), their graphite stamps are built off the main thread, all strokes at once, and
    /// drawn when ready (`onPencilReady`); otherwise the changed strokes are stamped here and the rest keep theirs.
    func setFinished(_ strokes: [EngineStroke], pencilOffMain: Bool = false) {
        let graphite = !InkSurfaceGraphite.plain
        // Mask records listed so far stay findable until the next upload (`cachedRecords`).
        maskCacheLast.merge(maskCache) { kept, _ in kept }
        maskCache.removeAll(keepingCapacity: true)
        // The stamps already built, by content.
        var built: [GraphiteKey: Built] = [:]
        if graphite {
            for e in entries where !e.ended && !e.stampsPending {
                if let k = e.graphiteKey { built[k] = (graphiteInk.save(e.graphite), e.bounds) }
            }
        }
        let keep = entries.filter(\.ended).map(snapshot)
        let fresh: [GraphiteKey] = graphite ? strokes.filter { $0.tool == .pencil }.map(GraphiteKey.init) : []
        let offMain = pencilOffMain && !fresh.isEmpty && !fresh.contains { built[$0] != nil }
        entries.removeAll(keepingCapacity: true)
        pieces.removeAll(keepingCapacity: true)
        colors.removeAll(keepingCapacity: true)
        graphiteInk.removeAll()
        pencilGeneration &+= 1
        var pending: [(entry: Int, key: GraphiteKey, stroke: EngineStroke)] = []
        var k = 0
        for s in strokes {
            guard graphite, s.tool == .pencil else { addStroke(s, ended: false); continue }
            let key = fresh[k]
            k += 1
            if let b = built[key] ?? Self.dropped[key] {
                InkGraphitePass.startLoading()
                let index = UInt32(colors.count)
                colors.append(InkRenderer.strokeInfo(s.color))
                entries.append(Entry(id: Self.id(s), color: s.color, bounds: b.bounds, range: pieces.count..<pieces.count,
                                     ended: false, graphite: graphiteInk.restore(b.saved, stroke: index), graphiteKey: key,
                                     pencil: s))
            } else if offMain {
                // Drawn when the background stamping lands (`fillGraphite`).
                InkGraphitePass.startLoading()
                pending.append((entries.count, key, s))
                colors.append(InkRenderer.strokeInfo(s.color))
                entries.append(Entry(id: Self.id(s), color: s.color, bounds: s.bounds, range: pieces.count..<pieces.count,
                                     ended: false, graphite: graphiteInk.here, graphiteKey: key, pencil: s, stampsPending: true))
            } else {
                addStroke(s, ended: false, key: key)
            }
        }
        for k in keep { addRaw(k) }
        endedCount = keep.count
        let listed = Set(fresh)
        let left = built.filter { !listed.contains($0.key) }
        if !left.isEmpty { Self.dropped = left }
        version &+= 1
        invalidateBuffers()
        noteStrokeInfo(entries.indices)
        if !pending.isEmpty { stampOffMain(pending, generation: pencilGeneration) }
    }

    /// A finished graphite stroke's stamps, resolve quads and chunks, and its stamped bounds, as a replace finds them.
    private typealias Built = (saved: InkSurfaceGraphite.Saved, bounds: CGRect)
    /// The pencil strokes the last replace that dropped any dropped, on any
    /// surface. A lasso lift drops the selection from the page's surface and lists it on the overlay's lift surface; a
    /// cancelled drag and the undo of an erase list it on the page again. They take these stamps instead of stamping
    /// the strokes again on the main thread. Holds those stamps until a later replace drops something.
    private static var dropped: [GraphiteKey: Built] = [:]
    /// Pencil strokes stamped (main thread or background) since launch: the self-test's count of stamping passes.
    private(set) static var pencilStampings = 0

    /// Changes with every full replace; a background stamping for an older one is dropped.
    private var pencilGeneration = 0
    /// Background pencil stamping in flight (page open; DEBUG self-test waits on it).
    private(set) var pencilPending = 0
    /// Called on the main thread when background-built pencil stamps were added (the view redraws).
    var onPencilReady: (() -> Void)?

    /// Stamps `pending` off the main thread, one task per stroke, then adds them where their entries wait.
    private func stampOffMain(_ pending: [(entry: Int, key: GraphiteKey, stroke: EngineStroke)], generation: Int) {
        let strokes = pending.map(\.stroke), pageWidth = Self.pencilPageWidth
        Self.pencilStampings += strokes.count
        let at: [(entry: Int, key: GraphiteKey)] = pending.map { (entry: $0.entry, key: $0.key) }
        pencilPending += 1
        Task.detached(priority: .userInitiated) { [weak self] in
            let stamps = await withTaskGroup(of: (Int, [GraphiteStamp]).self) { g in
                for (i, s) in strokes.enumerated() {
                    g.addTask { (i, GraphiteEntry(stroke: s, pageWidth: pageWidth).stamps) }
                }
                var out = [[GraphiteStamp]](repeating: [], count: strokes.count)
                for await (i, st) in g { out[i] = st }
                return out
            }
            await self?.fillGraphite(stamps, at: at, generation: generation)
        }
    }

    private func fillGraphite(_ stamps: [[GraphiteStamp]], at: [(entry: Int, key: GraphiteKey)], generation: Int) {
        pencilPending -= 1
        guard generation == pencilGeneration else { return }
        var fill: [Int: [GraphiteStamp]] = [:]
        for (n, a) in at.enumerated() where a.entry < entries.count && entries[a.entry].graphiteKey == a.key
            && entries[a.entry].stampsPending {
            fill[a.entry] = stamps[n]
        }
        guard !fill.isEmpty else { return }
        // The graphite lists follow the entries' order: rebuilt with the new stamps in their places.
        let saved = entries.map { graphiteInk.save($0.graphite) }
        graphiteInk.removeAll()
        for i in entries.indices {
            // Entry i is colour i (`add`, `addGraphite` and `addRaw` append one of each).
            if let st = fill[i] {
                let g = graphiteInk.add(st, stroke: UInt32(i))
                entries[i].graphite = g.span
                if let b = g.bounds { entries[i].bounds = b }
                entries[i].stampsPending = false
            } else {
                entries[i].graphite = graphiteInk.restore(saved[i], stroke: UInt32(i))
            }
        }
        version &+= 1
        invalidateBuffers()
        noteStrokeInfo(entries.indices)
        onPencilReady?()
    }

    /// The graphite pass failed to build, so every pencil stroke listed as graphite (finished,
    /// ended under the pen, or waiting for its page-open stamps) is listed again as plain pen pieces. True when any was.
    func relistPencilPlain() -> Bool {
        guard entries.contains(where: { $0.pencil != nil }) else { return false }
        let old = entries.map(snapshot)
        entries.removeAll(keepingCapacity: true)
        pieces.removeAll(keepingCapacity: true)
        colors.removeAll(keepingCapacity: true)
        graphiteInk.removeAll()
        pencilGeneration &+= 1
        for k in old {
            if let s = k.entry.pencil {
                add(s.segments, color: s.color, id: k.entry.id, bounds: s.bounds, ended: k.entry.ended, mask: s.pageMask)
            } else {
                addRaw(k)
            }
        }
        version &+= 1
        invalidateBuffers()
        noteStrokeInfo(entries.indices)
        return true
    }

    func appendFinished(_ s: EngineStroke) {
        version &+= 1
        if endedCount == 0 {
            addStroke(s, ended: false)
            noteStrokeInfo(entries.count - 1..<entries.count)
            return
        }
        // Before the ended strokes, which stay on top: rebuild from there.
        let first = entries.firstIndex(where: \.ended) ?? entries.count
        let tail = entries[first...].map(snapshot)
        let cut = entries[first].range.lowerBound
        let graphiteCut = entries[first].graphite
        entries.removeSubrange(first...)
        pieces.removeSubrange(cut...)
        graphiteInk.truncate(at: graphiteCut)
        colors.removeSubrange(first...)
        addStroke(s, ended: false)
        noteStrokeInfo(entries.count - 1..<entries.count)
        for k in tail { addRaw(k) }
        segWritten = min(segWritten, cut)
        masksDirty = true
        colorWritten = min(colorWritten, first)
        invalidateBuffers()
    }

    /// A stroke ended under the pen with the pieces its frames drew.
    func addEnded(_ p: [QuadSegment], stroke: EngineStroke) {
        add(p, color: stroke.color, id: Self.id(stroke), bounds: stroke.bounds, ended: true)
        endedCount += 1
        version &+= 1
        if InkDefects.on(.stale) { endedSources.append((p, stroke)) }
        noteStrokeInfo(entries.count - 1..<entries.count)
    }

    /// A stroke ended under the pen, as its last frame drew it: a pen stroke's pieces, a graphite stroke's stamps.
    func addEnded(live l: LiveStroke, stroke: EngineStroke) {
        if l.graphite != nil, InkSurfaceGraphite.plain {
            // The pass failed to build while this stroke was drawn: plain pen pieces.
            addEnded(stroke.segments, stroke: stroke)
            return
        }
        if let g = l.graphite {
            if InkFrameLedger.isEnabled {
                // Off the main thread: the stroke finish stays under 2 ms on main.
                Task.detached(priority: .utility) {
                    guard !g.finish(stroke).liftMatches else { return }
                    await MainActor.run {
                        Self.pencilLiftMismatches += 1
                        InkFrameLedger.fact("pencil", "finished graphite stamps differ from the last frame (late force)")
                        #if NIB_INK
                        InkFieldRecorder.event("pencilLiftMismatch", ["look": "graphite", "count": Self.pencilLiftMismatches])
                        #endif
                    }
                }
            }
            addGraphite(g.frameStamps, color: stroke.color, id: Self.id(stroke), fallback: stroke.bounds, ended: true)
            entries[entries.count - 1].pencil = stroke
            endedCount += 1
            version &+= 1
            noteStrokeInfo(entries.count - 1..<entries.count)
            return
        }
        addEnded(l.pieces, stroke: stroke)
    }

    /// The editor commits `s`: when it is the oldest ended stroke it is that stroke (same id), which
    /// stays where it is with its pieces. True when adopted.
    func adopt(_ s: EngineStroke) -> Bool {
        guard endedCount > 0 else { return false }
        let id = Self.id(s)
        guard let i = entries.firstIndex(where: { $0.ended && $0.id == id }) else { return false }
        if entries[..<i].contains(where: \.ended) {
            // Out of order (an older ended stroke was not committed): it keeps its place on screen
            // anyway; the order only matters for overlapping translucent ink.
        }
        entries[i].ended = false
        endedCount -= 1
        // A graphite stroke drawn this session keeps its stamps through later replaces.
        if entries[i].pencil != nil { entries[i].graphiteKey = GraphiteKey(s) }
        return true
    }

    /// The ended strokes' pieces (injected D6 keeps them to show them again).
    /// The newest stroke's id (ended under the pen, or else the last listed), for injected defects.
    var newestEndedID: UInt64? { (entries.last(where: \.ended) ?? entries.last)?.id }

    func endedStrokes() -> [(pieces: [QuadSegment], stroke: EngineStroke)] {
        endedSources
    }
    private var endedSources: [(pieces: [QuadSegment], stroke: EngineStroke)] = []

    /// Drops every ended stroke (the editor will not commit them). True when any was dropped.
    func dropEnded() -> Bool {
        guard endedCount > 0 else { return false }
        let finished = entries.filter { !$0.ended }.map(snapshot)
        entries.removeAll(keepingCapacity: true)
        pieces.removeAll(keepingCapacity: true)
        colors.removeAll(keepingCapacity: true)
        graphiteInk.removeAll()
        for k in finished { addRaw(k) }
        endedCount = 0
        version &+= 1
        endedSources.removeAll()
        invalidateBuffers()
        return true
    }

    /// Frees the finished-ink texture (the slot left the screen or memory is low).
    func dropCaches() {
        cache = nil
        cacheKey = nil
        lastTarget = nil
    }

    private func add(_ p: [QuadSegment], color: InkColor, id: UInt64, bounds: CGRect, ended: Bool, mask: InkMask? = nil,
                     records cached: InkMaskRecords? = nil) {
        let start = pieces.count
        let index = UInt32(colors.count)
        let last = p.count - 1
        let records = mask.map { m in cached.flatMap { $0.pieces.count == p.count ? $0 : nil } ?? InkMaskRecords(p, mask: m) }
        for (i, s) in p.enumerated() {
            var flags: UInt32 = (i > 0 ? 1 : 0) | (i < last ? 2 : 0)
            if records?.pieces[i] != nil { flags |= InkMaskRecords.flag }
            pieces.append(InkRenderer.gpuSegment(s, stroke: index, flags: flags))
        }
        colors.append(InkRenderer.strokeInfo(color))
        entries.append(Entry(id: id, color: color, bounds: bounds, range: start..<pieces.count, ended: ended,
                             graphite: graphiteInk.here, mask: records))
        if records != nil { masksDirty = true }
    }

    /// A finished stroke: a pencil stroke's graphite stamps (from its points, `GraphiteEntry`) or a pen stroke's
    /// pieces. On a GPU that cannot draw graphite (`InkSurfaceGraphite.plain`) a pencil stroke is pen pieces too.
    private func addStroke(_ s: EngineStroke, ended: Bool, key: GraphiteKey? = nil) {
        if s.tool == .pencil, !InkSurfaceGraphite.plain {
            InkGraphitePass.startLoading()
            Self.pencilStampings += 1
            addGraphite(GraphiteEntry(stroke: s, pageWidth: Self.pencilPageWidth).stamps, color: s.color, id: Self.id(s),
                        fallback: s.bounds, ended: ended)
            entries[entries.count - 1].pencil = s
            if !ended { entries[entries.count - 1].graphiteKey = key ?? GraphiteKey(s) }
        } else {
            let records = s.pageMask.flatMap { m in cachedRecords(s, graphite: false) { InkMaskRecords(s.segments, mask: m) } }
            add(s.segments, color: s.color, id: Self.id(s), bounds: s.bounds, ended: ended, mask: s.pageMask, records: records)
        }
    }

    /// A graphite stroke's stamps and resolve quads.
    private func addGraphite(_ st: [GraphiteStamp], color: InkColor, id: UInt64, fallback: CGRect, ended: Bool) {
        let g = graphiteInk.add(st, stroke: UInt32(colors.count))
        colors.append(InkRenderer.strokeInfo(color))
        entries.append(Entry(id: id, color: color, bounds: g.bounds ?? fallback, range: pieces.count..<pieces.count, ended: ended,
                             graphite: g.span))
    }

    /// Graphite only: pencil strokes are listed as graphite from the start (stamped on the CPU); until the pass is
    /// built (about 0.2 s after launch on the iPad Pro M4) they draw nothing. The first frame after it redraws
    /// everything when a frame drew without them, since frames kept from before (reuse, age, texture) lack them.
    private func noteGraphiteReady(live: Bool) {
        if InkSurfaceGraphite.draws {
            guard graphiteMissed else { return }
            graphiteMissed = false
            version &+= 1
            invalidateBuffers()
        } else if !graphiteInk.isEmpty || live {
            graphiteMissed = true
        }
    }

    private typealias Snapshot = (entry: Entry, pieces: [InkGPUSegment], graphite: InkSurfaceGraphite.Saved)
    private func snapshot(_ e: Entry) -> Snapshot {
        (e, Array(pieces[e.range]), graphiteInk.save(e.graphite))
    }

    /// Re-adds an entry kept from an earlier build under a new stroke index.
    private func addRaw(_ k: Snapshot) {
        let start = pieces.count
        let index = UInt32(colors.count)
        for var s in k.pieces { s.stroke = index; pieces.append(s) }
        colors.append(InkRenderer.strokeInfo(k.entry.color))
        if k.entry.mask != nil { masksDirty = true }
        var n = k.entry
        n.range = start..<pieces.count
        n.graphite = graphiteInk.restore(k.graphite, stroke: index)
        entries.append(n)
    }

    private func invalidateBuffers() {
        segBuffer = nil
        colorBuffer = nil
        graphiteInk.invalidate()
        segWritten = 0
        colorWritten = 0
        masksDirty = true
        epoch &+= 1
    }

    /// Listed pieces (DEBUG probes).
    var pieceCount: Int { pieces.count }

    /// The listed graphite stamps (self-test: page open off the main thread and the stamp cache).
    struct Digest: Equatable { var count: Int; var hash: Int }
    var pencilStampDigest: Digest { let d = graphiteInk.digest; return Digest(count: d.count, hash: d.hash) }
    static func id(_ s: EngineStroke) -> UInt64 { InkFrameLedger.isEnabled ? InkFrameLedger.strokeID(s) : 0 }

    private func noteStrokeInfo(_ r: Range<Int>) {
        guard InkFrameLedger.isEnabled else { return }
        for i in r { InkFrameLedger.strokeInfo(entries[i].id, page: ledgerPage, bounds: entries[i].bounds) }
    }

    func appendIDs(into out: inout [UInt64]) {
        for e in entries { out.append(e.id) }
    }

    // MARK: GPU

    /// Makes sure the buffers hold every piece and colour. A buffer that must grow is replaced (frames in
    /// flight keep the old one); appended pieces are written past the end of what the GPU reads.
    private func upload(_ device: MTLDevice) {
        func ensure<T>(_ buf: inout MTLBuffer?, _ written: inout Int, _ items: [T]) {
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
                (b.contents() + written * stride).copyMemory(from: src.baseAddress! + written * stride,
                                                             byteCount: (items.count - written) * stride)
            }
            written = items.count
        }
        ensure(&segBuffer, &segWritten, pieces)
        ensure(&colorBuffer, &colorWritten, colors)
        if masksDirty {
            // New buffers each time (frames in flight keep theirs); none without a masked entry.
            masksDirty = false
            maskBuffers = InkMaskBuffers.make(device, pieceCount: pieces.count,
                                              strokes: entries.compactMap { e in e.mask.map { (e.range.lowerBound, $0) } })
        }
        graphiteInk.upload(device)
        // Eraser masks on graphite strokes: records per resolve quad, rebuilt when the lists changed.
        if graphiteInk.listVersion != graphiteMaskVersion {
            graphiteMaskVersion = graphiteInk.listVersion
            let graphite = graphiteInk
            graphiteInk.setMasks(entries.compactMap { e in
                guard !e.graphite.isEmpty, let s = e.pencil, let m = s.pageMask,
                      let r = cachedRecords(s, graphite: true, build: { InkMaskRecords(rects: graphite.quadRects(e.graphite), mask: m) })
                else { return nil }
                return (span: e.graphite, records: r)
            }, device: device)
        }
        maskCacheLast.removeAll(keepingCapacity: true)
    }

    /// What decides a dense page: pieces, and graphite stamps (step 2) at a quarter each.
    private var weight: Int { pieces.count + graphiteInk.count / 4 }
    /// A page dense by its pencil stamps takes the dense path too.
    private var stampsDense: Bool { Self.cacheThreshold >= 0 && weight >= max(Self.cacheThreshold, 1) }

    /// When the open encoder's pass carries the graphite deposit (colour attachment 1,
    /// `InkSurfaceGraphite.attach`), the graphite pass's deposit variants of these pipelines (all three exist whenever the
    /// pass does); nil otherwise. Set where each ink encoder is made.
    private var deposit: InkGraphitePass.DepositPipelines?
    private func penPipeline(_ r: InkRenderer) -> MTLRenderPipelineState { deposit?.pen ?? r.strokePipeline }
    /// Sets the pen pipeline with the listed strokes' mask buffers (or the placeholder) on fragment buffers 3 to 5.
    private func setPen(_ enc: MTLRenderCommandEncoder, _ r: InkRenderer) {
        enc.setRenderPipelineState(penPipeline(r))
        r.bindMasks(maskBuffers, enc)
    }
    private func copyPipeline(_ r: InkRenderer) -> MTLRenderPipelineState { deposit?.copy ?? r.copyPipeline }
    private func clearPipeline(_ r: InkRenderer) -> MTLRenderPipelineState { deposit?.clear ?? r.clearPipeline }
    /// Draws the listed entries `indices` (ascending) in order into an encoder whose uniforms are set: runs of
    /// adjacent pen strokes in one instanced draw, each graphite stroke's stamps and resolve quads (in `region` only
    /// its chunks that meet it). Leaves the stroke pipeline and the piece buffers set.
    private func drawEntries<S: Sequence>(_ indices: S, enc: MTLRenderCommandEncoder, renderer: InkRenderer,
                                          region: CGRect? = nil) where S.Element == Int {
        guard let segs = segBuffer, let cols = colorBuffer else { return }
        func penState() {
            setPen(enc, renderer)
            enc.setVertexBuffer(segs, offset: 0, index: 0)
            enc.setFragmentBuffer(segs, offset: 0, index: 0)
            enc.setFragmentBuffer(cols, offset: 0, index: 2)
        }
        penState()
        var run: Range<Int>?
        func flush() {
            if let r = run, !r.isEmpty {
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: r.count, baseInstance: r.lowerBound)
            }
            run = nil
        }
        for i in indices {
            let e = entries[i]
            if !e.graphite.isEmpty {
                // Stamps then resolve quads (InkSurfaceGraphite), in `region` only its chunks.
                flush()
                graphiteInk.draw(e.graphite, stroke: UInt32(i), enc: enc, colors: cols, region: region)
                penState()
                continue
            }
            if let r = run, r.upperBound == e.range.lowerBound { run = r.lowerBound..<e.range.upperBound } else { flush(); run = e.range }
        }
        flush()
    }

    private let ring = LiveRing()
    /// The frame's part of a larger drawable (zoom: the drawable keeps its size while the camera
    /// changes, the fixed-size drawable): every pass of a frame draws, clears and copies only
    /// there (top-left, from pixel 0, 0). Nil when the frame fills its drawable.
    var viewport: MTLViewport?

    private func applyViewport(_ enc: MTLRenderCommandEncoder) {
        if let v = viewport { enc.setViewport(v) }
    }

    /// The frame's pixel size inside `target`.
    private func frameSize(_ target: MTLTexture) -> (width: Int, height: Int) {
        guard let v = viewport else { return (target.width, target.height) }
        return (min(target.width, Int(v.width)), min(target.height, Int(v.height)))
    }

    /// Deliberate defects for the detectors' self-test (`InkDefects`), per frame.
    struct Injection {
        /// Page offset of every listed stroke (shift, misregistration).
        var listedOffset = CGPoint.zero
        /// Page offset of the live strokes (flicker).
        var liveOffset = CGPoint.zero
        /// Leave out the newest ended stroke (gap) or draw it twice (double).
        var hideNewestEnded = false
        var doubleNewestEnded = false
        /// Live radii times this (pop).
        var liveRadius = 1.0
        /// Draw nothing (blank).
        var blank = false
    }

    // MARK: Finished-ink texture (dense pages)

    /// Listed pieces from which input frames draw the finished ink from a texture instead of as vectors
    /// (`-inkCoreCache <n>`; 0 always, -1 never). Measured on an iPad (iPad16,3): a page of
    /// 1500 strokes cost 5.1 ms GPU p50, 7.9 ms p95 per input frame as vectors (budget: 1 ms p95).
    static let cacheThreshold: Int = {
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "-inkCoreCache"), i + 1 < a.count, let n = Int(a[i + 1]) { return n }
        return 8192
    }()
    private struct CacheKey: Equatable {
        var origin: SIMD2<Float>
        var density: Float
        var width: Int
        var height: Int
        /// The frame's pixel size inside the drawable: with a drawable larger than the
        /// frame, a scroll that keeps the top edge while more page shows changed only this, and the age chain and
        /// the texture cache took the old (smaller) picture as current, so the new band stayed blank.
        var view: SIMD2<Float>
    }
    /// The key's frame size; DEBUG `-inkCacheKeyNoView` leaves it out (the old key, for a test's proof).
    private static func keyView(_ v: SIMD2<Float>) -> SIMD2<Float> {
        #if DEBUG
        if keyIgnoresView { return .zero }
        #endif
        return v
    }
    #if DEBUG
    static let keyIgnoresView = ProcessInfo.processInfo.arguments.contains("-inkCacheKeyNoView")
    #endif
    private var cache: MTLTexture?
    private var cacheKey: CacheKey?
    #if DEBUG
    private var probeLastKey: CacheKey?
    private var probeLastView = SIMD2<Float>(0, 0)
    nonisolated(unsafe) static var probeViewOnlyChanges = 0
    /// Age frames drawn into a drawable whose last frame was smaller (the new band is never drawn).
    nonisolated(unsafe) static var probeGrownAgeFrames = 0
    #endif
    /// Pieces drawn into the cache, and the buffer epoch they came from (any rebuild starts over).
    private var cachedCount = 0
    private var cacheEpoch = -1
    private var epoch = 0
    /// Frames drawn from the cache, full cache renders, appended-only cache renders (run reports).
    private(set) static var cacheFrames = 0
    private(set) static var cacheBuilds = 0
    private(set) static var cacheAppends = 0
    var cacheBytes: Int { cache.map { $0.width * $0.height * 4 } ?? 0 }

    /// Draws the finished ink from the texture when the page is dense and a stroke is live (or the
    /// texture already matches the camera); false when the caller draws everything as vectors.
    /// The texture follows the listed pieces: appended ones are drawn into it, any other change or
    /// a camera change renders it again. During a zoom (camera changes every frame, no live stroke) it
    /// is not used, so a zoom never pays for a texture it throws away.
    private func encodeFromCache(live: [LiveStroke], uniforms: InkGPUUniforms, target: MTLTexture,
                                 renderer: InkRenderer, in cb: MTLCommandBuffer) -> Bool {
        let t = Self.cacheThreshold
        // Graphite's share restarts every frame, so a page with graphite never draws from this texture.
        guard t >= 0, weight >= max(t, 1), segBuffer != nil, colorBuffer != nil, graphiteInk.isEmpty else {
            if cache != nil, t < 0 || weight < max(t, 1) { dropCaches() }
            return false
        }
        let key = CacheKey(origin: uniforms.origin, density: uniforms.pixelsPerPoint.x, width: target.width, height: target.height,
                       view: Self.keyView(uniforms.viewSize))
        let matches = cacheKey == key && cache != nil
        guard matches || !live.isEmpty else { return false }
        if cache == nil || cache!.width != target.width || cache!.height != target.height {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: target.pixelFormat, width: target.width,
                                                             height: target.height, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            cache = renderer.device.makeTexture(descriptor: d)
            cache?.label = "Nib finished ink"
            cacheKey = nil
        }
        guard let cache else { return false }
        let full = cacheKey != key || cacheEpoch != epoch || cachedCount > entries.count
        if full || cachedCount < entries.count {
            let p = MTLRenderPassDescriptor()
            let c = p.colorAttachments[0]!
            c.texture = cache
            c.loadAction = full ? .clear : .load
            c.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            c.storeAction = .store
            guard let enc = cb.makeRenderCommandEncoder(descriptor: p) else { return false }
            deposit = nil
            enc.label = full ? "Nib finished ink texture" : "Nib finished ink texture append"
            applyViewport(enc)
            setPen(enc, renderer)
            var u = uniforms
            enc.setVertexBytes(&u, length: MemoryLayout<InkGPUUniforms>.stride, index: 1)
            enc.setFragmentBytes(&u, length: MemoryLayout<InkGPUUniforms>.stride, index: 1)
            // Entries (not pieces) since the last render: pencil strokes have no pieces.
            drawEntries((full ? 0 : cachedCount)..<entries.count, enc: enc, renderer: renderer)
            enc.endEncoding()
            if full { Self.cacheBuilds += 1 } else { Self.cacheAppends += 1 }
            cacheKey = key
            cacheEpoch = epoch
            cachedCount = entries.count
        }
        let p = MTLRenderPassDescriptor()
        let c = p.colorAttachments[0]!
        c.texture = target
        c.loadAction = .dontCare
        c.storeAction = .store
        // A live graphite stroke over a dense pen page (r3).
        guard let enc = cb.makeRenderCommandEncoder(descriptor: graphiteInk.attach(p)) else { return false }
        deposit = graphiteInk.depositPipelines
        enc.label = "Nib ink surface from texture"
        applyViewport(enc)
        enc.setRenderPipelineState(copyPipeline(renderer))
        enc.setFragmentTexture(cache, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        setPen(enc, renderer)
        var u = uniforms
        enc.setVertexBytes(&u, length: MemoryLayout<InkGPUUniforms>.stride, index: 1)
        enc.setFragmentBytes(&u, length: MemoryLayout<InkGPUUniforms>.stride, index: 1)
        encodeLive(live, enc: enc, renderer: renderer, radius: 1)
        enc.endEncoding()
        Self.cacheFrames += 1
        return true
    }

    private func encodeLive(_ live: [LiveStroke], enc: MTLRenderCommandEncoder, renderer: InkRenderer, radius: Double) {
        for l in live {
            if let g = l.graphite {
                graphiteInk.drawLive(g, color: l.color, serial: l.serial, enc: enc, device: renderer.device)
                setPen(enc, renderer)
                continue
            }
            guard let (segs, cols, n) = ring.write(l, device: renderer.device, radius: radius), n > 0 else { continue }
            enc.setVertexBuffer(segs, offset: 0, index: 0)
            enc.setFragmentBuffer(segs, offset: 0, index: 0)
            enc.setFragmentBuffer(cols, offset: 0, index: 2)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: n)
        }
    }

    // MARK: Previous frame reuse (dense pages)

    /// How input frames on dense pages draw the finished ink (`-inkCoreDense reuse|texture|vector`):
    /// `reuse` copies the previous frame and redraws only where something changed (no extra render
    /// target); `age` draws into the drawable's own last frame and redraws what changed since that
    /// drawable was last rendered (no copy, no extra target); `texture` keeps a finished-ink texture (one
    /// more full-size target); `vector` draws every piece every frame.
    enum DenseMode: String { case reuse, age, texture, vector }
    static let denseMode: DenseMode = {
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "-inkCoreDense"), i + 1 < a.count, let m = DenseMode(rawValue: a[i + 1]) { return m }
        // `age` (iPad dense page, 3 drawables): GPU per input frame 0.24 / 1.46 ms p50 / p95 against
        // reuse 1.00 / 2.50 and texture 0.72 / 2.11; 61 checked frames on the iPad's
        // drawables byte-identical to a full render.
        return .age
    }()
    private var lastTarget: MTLTexture?
    private var lastKey: CacheKey?
    private var lastEpoch = -1
    private var lastCount = 0
    /// What the last frame's live stroke drew that the next frame may change (its tail and last frozen
    /// piece), and how many frozen pieces it had, for which live stroke.
    private var lastLiveDirty = CGRect.null
    private var lastLiveFrozen = 0
    private var lastLiveID: UInt64 = 0
    private(set) static var reuseFrames = 0
    private(set) static var reuseFallbacks = 0

    /// The next frame cannot start from the last one (the drawable was changed after encoding, or the
    /// slot left the screen).
    func forgetLastFrame() {
        lastTarget = nil
        ages.removeAll()
    }

    // MARK: Per-drawable damage (dense pages, the default: `-inkCoreDense age`)

    /// The frame (in `ageFrame` numbers) each drawable texture last received. Weak: a texture the layer
    /// let go of never matches a new one at the same address.
    private struct DrawableAge { weak var texture: MTLTexture?; var frame: Int; var view = SIMD2<Float>(0, 0) }
    private var ages: [DrawableAge] = []
    /// `damage[i]`: the page region where frame `damageStart + i` differs from the frame before it.
    private var damage: [CGRect] = []
    private var damageStart = 1
    private var ageFrame = 0
    private(set) static var ageFrames = 0
    private(set) static var ageMisses = 0

    /// Where this frame differs from the last one (the last frame's changing live part, strokes appended
    /// since, this frame's changed live part); nil when the last frame is no base (camera, list rebuilt,
    /// first frame, an injected defect).
    private func stepDirty(_ live: [LiveStroke], id: UInt64, key: CacheKey) -> CGRect? {
        // Counted in entries (pencil strokes have no pieces).
        guard lastTarget != nil, lastKey == key, lastEpoch == epoch, lastCount <= entries.count else { return nil }
        var dirty = lastLiveDirty
        for e in entries[lastCount...] { dirty = dirty.union(e.bounds) }
        return dirty.union(liveRegions(live, id: id).changed)
    }

    /// Numbers this frame and extends the damage chain (or restarts it). Runs for every frame in `age`
    /// mode, dense or not, so a drawable's damage never misses a frame.
    private func advanceAge(_ live: [LiveStroke], id: UInt64, key: CacheKey, injected: Bool) {
        ageFrame += 1
        if !injected, let step = stepDirty(live, id: id, key: key) {
            if damage.isEmpty { damageStart = ageFrame }
            damage.append(step)
            if damage.count > 16 { damage.removeFirst(); damageStart += 1 }
        } else {
            ages.removeAll()
            damage.removeAll()
            damageStart = ageFrame + 1
        }
    }

    private func noteAge(_ target: MTLTexture, view: SIMD2<Float> = .zero) {
        ages.removeAll { $0.texture == nil || $0.texture === target }
        ages.append(DrawableAge(texture: target, frame: ageFrame, view: view))
    }

    /// What changed since `target` was last rendered, or nil when it holds no usable frame.
    private func ageDamage(_ target: MTLTexture) -> CGRect? {
        guard let a = ages.first(where: { $0.texture === target }), a.frame + 1 >= damageStart,
              a.frame < ageFrame, ageFrame - damageStart < damage.count else { return nil }
        return damage[(a.frame + 1 - damageStart)...(ageFrame - damageStart)].reduce(CGRect.null) { $0.union($1) }
    }

    private func liveRegions(_ live: [LiveStroke], id: UInt64) -> (changed: CGRect, keep: CGRect, frozen: Int) {
        var changed = CGRect.null, keep = CGRect.null, frozen = 0
        for l in live {
            if let g = l.graphite {
                frozen = g.stamps.count
                let start = (id == lastLiveID && lastLiveFrozen <= frozen) ? lastLiveFrozen : 0
                for s in g.stamps[start...] { changed = changed.union(s.bounds) }
                for s in g.preview { changed = changed.union(s.bounds); keep = keep.union(s.bounds) }
                continue
            }
            frozen = l.pieces.count
            let start = (id == lastLiveID && lastLiveFrozen <= frozen) ? max(0, lastLiveFrozen - 1) : 0
            for p in l.pieces[start...] { changed = changed.union(p.bounds) }
            for p in l.tail { changed = changed.union(p.bounds); keep = keep.union(p.bounds) }
            if let last = l.pieces.last { keep = keep.union(last.bounds) }
        }
        return (changed, keep, frozen)
    }

    private func remember(_ target: MTLTexture?, key: CacheKey?, live: [LiveStroke], id: UInt64) {
        let r = liveRegions(live, id: id)
        lastTarget = target
        lastKey = key
        lastEpoch = epoch
        lastCount = entries.count
        lastLiveDirty = r.keep
        lastLiveFrozen = r.frozen
        lastLiveID = id
    }

    /// Copies the previous frame into `target`, clears the region that changed since (the live stroke's
    /// changing part, strokes appended to the list) and draws there, clipped, every listed stroke that
    /// crosses it and the live strokes. False when the previous frame cannot be used (camera, list rebuilt,
    /// first frame, or a change covering half the target): the caller draws everything.
    private func encodeReuse(live: [LiveStroke], liveID: UInt64, uniforms: InkGPUUniforms, key: CacheKey,
                             target: MTLTexture, renderer: InkRenderer, in cb: MTLCommandBuffer) -> Bool {
        guard let prev = lastTarget, prev !== target, prev.width == target.width, prev.height == target.height,
              let dirty = stepDirty(live, id: liveID, key: key) else { return false }
        return encodeRegion(dirty, from: prev, live: live, uniforms: uniforms, target: target, renderer: renderer, in: cb)
    }

    /// `target` starts as `prev` (copied) or as its own last frame (`prev` nil: loaded), then `dirty`
    /// (page points) is cleared and redrawn, clipped: every listed stroke that crosses it and the live
    /// strokes. False when `dirty` covers half the target (the caller draws everything).
    private func encodeRegion(_ dirty: CGRect, from prev: MTLTexture?, live: [LiveStroke], uniforms: InkGPUUniforms,
                              target: MTLTexture, renderer: InkRenderer, in cb: MTLCommandBuffer) -> Bool {
        let d = CGFloat(uniforms.pixelsPerPoint.x)
        let o = CGPoint(x: CGFloat(uniforms.origin.x), y: CGFloat(uniforms.origin.y))
        var px = MTLRegion()
        let size = frameSize(target)
        if !dirty.isNull {
            let pad = 3 / max(d, 0.01)
            let r = dirty.insetBy(dx: -pad, dy: -pad)
            let x0 = max(0, Int(floor((r.minX - o.x) * d))), y0 = max(0, Int(floor((r.minY - o.y) * d)))
            let x1 = min(size.width, Int(ceil((r.maxX - o.x) * d))), y1 = min(size.height, Int(ceil((r.maxY - o.y) * d)))
            if x1 > x0, y1 > y0 { px = MTLRegionMake2D(x0, y0, x1 - x0, y1 - y0) }
        }
        if px.size.width * px.size.height * 2 > size.width * size.height {
            Self.reuseFallbacks += 1
            return false
        }
        // One pass: the previous frame (copied or loaded), the changed region cleared, then what crosses
        // it (clipped).
        let p = MTLRenderPassDescriptor()
        p.colorAttachments[0].texture = target
        p.colorAttachments[0].loadAction = prev == nil ? .load : .dontCare
        p.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: graphiteInk.attach(p)) else { return false }
        deposit = graphiteInk.depositPipelines
        applyViewport(enc)
        if let prev {
            enc.label = "Nib ink surface from previous frame"
            enc.setRenderPipelineState(copyPipeline(renderer))
            enc.setFragmentTexture(prev, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            Self.reuseFrames += 1
        } else {
            enc.label = "Nib ink surface from its own last frame"
            Self.ageFrames += 1
        }
        guard px.size.width > 0 else { enc.endEncoding(); return true }
        enc.setScissorRect(MTLScissorRect(x: px.origin.x, y: px.origin.y, width: px.size.width, height: px.size.height))
        enc.setRenderPipelineState(clearPipeline(renderer))
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        setPen(enc, renderer)
        var u = uniforms
        enc.setVertexBytes(&u, length: MemoryLayout<InkGPUUniforms>.stride, index: 1)
        enc.setFragmentBytes(&u, length: MemoryLayout<InkGPUUniforms>.stride, index: 1)
        if !entries.isEmpty {
            let region = CGRect(x: o.x + CGFloat(px.origin.x) / d, y: o.y + CGFloat(px.origin.y) / d,
                                width: CGFloat(px.size.width) / d, height: CGFloat(px.size.height) / d)
            // Strokes crossing the region, in list order (adjacent pen strokes in one draw, a pencil stroke's
            // chunks that cross it).
            let ramp = 3 / max(d, 0.01)
            let padded = region.insetBy(dx: -ramp, dy: -ramp)
            drawEntries(entries.indices.lazy.filter { self.entries[$0].bounds.intersects(padded) }, enc: enc, renderer: renderer,
                        region: padded)
        }
        encodeLive(live, enc: enc, renderer: renderer, radius: 1)
        enc.endEncoding()
        return true
    }

    /// One frame into `pass`'s target: the listed strokes (as vectors, or on dense pages from the previous
    /// frame or the finished-ink texture), then the live ones.
    func encode(live: [LiveStroke], liveID: UInt64 = 0, uniforms: InkGPUUniforms, pass: MTLRenderPassDescriptor,
                renderer: InkRenderer, in cb: MTLCommandBuffer, inject: Injection? = nil) {
        noteGraphiteReady(live: live.contains { $0.graphite != nil })
        upload(renderer.device)
        guard let target = pass.colorAttachments[0].texture else { return }
        graphiteInk.prepare(target, pixelsPerPoint: Double(uniforms.pixelsPerPoint.x), in: cb, live: live.contains { $0.graphite != nil })
        let key = CacheKey(origin: uniforms.origin, density: uniforms.pixelsPerPoint.x, width: target.width, height: target.height,
                       view: Self.keyView(uniforms.viewSize))
        let dense = Self.cacheThreshold >= 0 && pieces.count >= max(Self.cacheThreshold, 1)
        let ageMode = Self.denseMode == .age
        #if DEBUG
        // Probe: frames whose key differs from the last one only in the frame size (same origin, density, drawable).
        var noView = key
        noView.view = .zero
        if let k = probeLastKey, k == noView, probeLastView != uniforms.viewSize, dense { Self.probeViewOnlyChanges += 1 }
        probeLastKey = noView
        probeLastView = uniforms.viewSize
        #endif
        if ageMode { advanceAge(live, id: liveID, key: key, injected: inject != nil) }
        if inject == nil, dense || stampsDense {
            switch Self.denseMode {
            case .age:
                #if DEBUG
                let lastView = ages.first(where: { $0.texture === target })?.view ?? .zero
                #endif
                if let dirty = ageDamage(target),
                   encodeRegion(dirty, from: nil, live: live, uniforms: uniforms, target: target, renderer: renderer, in: cb) {
                    #if DEBUG
                    if lastView.x < uniforms.viewSize.x || lastView.y < uniforms.viewSize.y { Self.probeGrownAgeFrames += 1 }
                    #endif
                    remember(target, key: key, live: live, id: liveID)
                    noteAge(target, view: uniforms.viewSize)
                    #if DEBUG
                    if AgeVerify.every > 0, Self.ageFrames % AgeVerify.every == 0 {
                        verifyAge(target, live: live, uniforms: uniforms, renderer: renderer, in: cb)
                    }
                    #endif
                    return
                }
                Self.ageMisses += 1
            case .reuse:
                if encodeReuse(live: live, liveID: liveID, uniforms: uniforms, key: key, target: target, renderer: renderer, in: cb) {
                    remember(target, key: key, live: live, id: liveID)
                    return
                }
            case .texture:
                if encodeFromCache(live: live, uniforms: uniforms, target: target, renderer: renderer, in: cb) {
                    remember(nil, key: nil, live: live, id: liveID)
                    return
                }
            case .vector: break
            }
        }
        if cache != nil, !((dense || stampsDense) && Self.denseMode == .texture) { dropCaches() }
        remember(inject == nil ? target : nil, key: key, live: live, id: liveID)
        if ageMode, inject == nil { noteAge(target, view: uniforms.viewSize) }
        encodeAll(live: live, uniforms: uniforms, pass: pass, renderer: renderer, in: cb, inject: inject)
    }

    /// Every listed piece as vectors, then the live strokes, into `pass` (no reuse state touched).
    private func encodeAll(live: [LiveStroke], uniforms: InkGPUUniforms, pass: MTLRenderPassDescriptor,
                           renderer: InkRenderer, in cb: MTLCommandBuffer, inject: Injection?) {
        guard let enc = cb.makeRenderCommandEncoder(descriptor: graphiteInk.attach(pass)) else { return }
        deposit = graphiteInk.depositPipelines
        enc.label = "Nib ink surface"
        applyViewport(enc)
        if inject?.blank == true { enc.endEncoding(); return }
        func setUniforms(_ offset: CGPoint) {
            var u = uniforms
            u.origin -= SIMD2(Float(offset.x), Float(offset.y))
            enc.setVertexBytes(&u, length: MemoryLayout<InkGPUUniforms>.stride, index: 1)
            enc.setFragmentBytes(&u, length: MemoryLayout<InkGPUUniforms>.stride, index: 1)
        }
        setPen(enc, renderer)
        setUniforms(inject?.listedOffset ?? .zero)
        if !entries.isEmpty {
            // Injected gap and double act on the newest stroke: the one ended under the pen, or (once the
            // editor adopted it at the lift) the last listed one.
            let newest = entries.lastIndex(where: \.ended) ?? entries.count - 1
            if inject?.hideNewestEnded == true {
                drawEntries(entries.indices.lazy.filter { $0 != newest }, enc: enc, renderer: renderer)
            } else if graphiteInk.isEmpty, let segs = segBuffer, let cols = colorBuffer {
                // No pencil: every piece in one draw, as before (r3: without the `graphiteInk` check a page whose
                // pencil was all graphite drew only its pens here, the device's blank finished strokes).
                enc.setVertexBuffer(segs, offset: 0, index: 0)
                enc.setFragmentBuffer(segs, offset: 0, index: 0)
                enc.setFragmentBuffer(cols, offset: 0, index: 2)
                if !pieces.isEmpty {
                    enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: pieces.count)
                }
            } else {
                drawEntries(entries.indices, enc: enc, renderer: renderer)
            }
            if inject?.doubleNewestEnded == true {
                drawEntries([newest], enc: enc, renderer: renderer)
            }
        }
        if let inject, inject.liveOffset != inject.listedOffset { setUniforms(inject.liveOffset) }
        encodeLive(live, enc: enc, renderer: renderer, radius: inject?.liveRadius ?? 1)
        enc.endEncoding()
    }

    #if DEBUG
    /// Check of `age` mode on real drawables (`-inkCoreAgeVerify N`, DEBUG): every Nth frame drawn
    /// from a drawable's own last frame is also drawn in full into a scratch texture, and both are read
    /// back and compared byte for byte when the GPU is done. Metal does not promise that a drawable keeps
    /// its pixels; this shows whether the iPad's do. Counts go to `surf` (`age check`).
    final class AgeVerify: @unchecked Sendable {
        static let every: Int = {
            let a = ProcessInfo.processInfo.arguments
            if let i = a.firstIndex(of: "-inkCoreAgeVerify"), i + 1 < a.count, let n = Int(a[i + 1]) { return max(0, n) }
            return 0
        }()
        static let shared = AgeVerify()
        private let lock = NSLock()
        private var checked = 0, bad = 0, worst = 0
        func add(_ differing: Int) {
            lock.lock(); defer { lock.unlock() }
            checked += 1
            if differing > 0 { bad += 1; worst = max(worst, differing) }
        }
        var summary: String {
            lock.lock(); defer { lock.unlock() }
            return "age check \(checked) frames, \(bad) differ (worst \(worst) px)"
        }
        /// Frames checked and frames that differed (for the self-test).
        var counts: (checked: Int, bad: Int) {
            lock.lock(); defer { lock.unlock() }
            return (checked, bad)
        }
    }
    private var verifyScratch: MTLTexture?

    private func verifyAge(_ target: MTLTexture, live: [LiveStroke], uniforms: InkGPUUniforms, renderer: InkRenderer,
                           in cb: MTLCommandBuffer) {
        let dev = renderer.device
        if verifyScratch?.width != target.width || verifyScratch?.height != target.height {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: target.pixelFormat, width: target.width,
                                                             height: target.height, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            verifyScratch = dev.makeTexture(descriptor: d)
        }
        guard let scratch = verifyScratch else { return }
        let p = MTLRenderPassDescriptor()
        p.colorAttachments[0].texture = scratch
        p.colorAttachments[0].loadAction = .clear
        p.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        p.colorAttachments[0].storeAction = .store
        graphiteInk.prepare(scratch, pixelsPerPoint: Double(uniforms.pixelsPerPoint.x), in: cb, live: live.contains { $0.graphite != nil })
        encodeAll(live: live, uniforms: uniforms, pass: p, renderer: renderer, in: cb, inject: nil)
        // The frame's part only (outside it a larger drawable keeps older frames, which nothing shows).
        let fs = frameSize(target)
        let n = fs.width * fs.height * 4
        guard let a = dev.makeBuffer(length: n, options: .storageModeShared), let b = dev.makeBuffer(length: n, options: .storageModeShared),
              let blit = cb.makeBlitCommandEncoder() else { return }
        for (t, buf) in [(target, a), (scratch, b)] {
            blit.copy(from: t, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                      sourceSize: MTLSize(width: fs.width, height: fs.height, depth: 1), to: buf,
                      destinationOffset: 0, destinationBytesPerRow: fs.width * 4, destinationBytesPerImage: n)
        }
        blit.endEncoding()
        cb.addCompletedHandler { _ in
            let x = a.contents().bindMemory(to: UInt32.self, capacity: n / 4)
            let y = b.contents().bindMemory(to: UInt32.self, capacity: n / 4)
            var d = 0
            for i in 0..<(n / 4) where x[i] != y[i] { d += 1 }
            AgeVerify.shared.add(d)
        }
    }
    #endif

    // MARK: The stroke under the pen

    struct LiveStroke {
        let color: InkColor
        /// Unique per stroke: a ring slot rewrites from the first piece when it meets a new stroke.
        let serial: UInt64
        nonisolated(unsafe) private static var nextSerial: UInt64 = 0
        /// Frozen pieces, then (at lift) the tail's final fit.
        private(set) var pieces: [QuadSegment] = []
        private var tailInput = QuadFitter.Tail(capacity: 128)
        private(set) var tail: [QuadSegment] = []
        private var tailFitted = true
        /// A pencil stroke's graphite stamps instead of pieces (settled stamps grow; the settle
        /// window and the prediction are a preview, new each frame). Nil on a GPU that cannot draw graphite, where
        /// it is drawn as pen pieces (`InkSurfaceGraphite.plain`).
        private(set) var graphite: GraphiteLive?
        private var points: [StrokePoint] = []
        private var settledTail: [StrokePoint] = []
        /// A dashed or dotted stroke keeps only its pattern's on parts, cut with the pattern the
        /// finished stroke gets (`EngineStroke.segments`), so nothing moves at the lift. `walker` has walked the
        /// frozen pieces (the builder's first `frozenSeen`); the tail is cut from a copy of it each frame.
        private var walker: QuadDash.Walker?
        private var frozenSeen = 0
        private var tailLine: [QuadSegment] = []

        init(style: StrokeStyle) {
            color = style.color
            Self.nextSerial &+= 1
            serial = Self.nextSerial
            if style.tool == .pencil, !InkSurfaceGraphite.plain {
                InkGraphitePass.startLoading()
                graphite = GraphiteLive(width: style.width, pageWidth: InkSurfaceInk.pencilPageWidth)
                return
            }
            walker = style.dash.map { QuadDash.Walker(StrokeDash.Pattern($0, width: style.width)) }
            pieces.reserveCapacity(512)
            tail.reserveCapacity(128)
        }

        /// New frozen pieces (copied, so the builder keeps sole ownership of its arrays) and the open
        /// tail's input.
        mutating func update(from builder: StrokeBuilder) {
            if graphite != nil {
                // The stroke as it would finish now (no prediction), split where the builder's settle window
                // starts: settled points are stamped once, the window and the prediction previewed.
                builder.livePoints(into: &points, includePrediction: false)
                let settled = min(max(0, builder.body.count - builder.settleCount), points.count)
                settledTail.removeAll(keepingCapacity: true)
                settledTail.append(contentsOf: points[settled...])
                graphite!.update(body: builder.body, settleCount: builder.settleCount, tail: settledTail + builder.predicted)
                return
            }
            let f = builder.frozenSegments
            if var w = walker {
                if f.count < frozenSeen {
                    pieces.removeAll(keepingCapacity: true)
                    w = w.restarted()
                    frozenSeen = 0
                }
                if f.count > frozenSeen { w.cut(f[frozenSeen...], into: &pieces) }
                frozenSeen = f.count
                walker = w
            } else {
                if f.count < pieces.count { pieces.removeAll(keepingCapacity: true) }
                if f.count > pieces.count { pieces.append(contentsOf: f[pieces.count...]) }
            }
            builder.liveTail(into: &tailInput)
            tailFitted = false
        }

        mutating func fitTail() {
            guard !tailFitted else { return }
            if var w = walker {
                tailInput.fit(into: &tailLine)
                tail.removeAll(keepingCapacity: true)
                w.cut(tailLine, into: &tail)
            } else {
                tailInput.fit(into: &tail)
            }
            tailFitted = true
        }

        /// At lift: the tail's fit of the final points joins the pieces (the last input frame drew it). A pencil
        /// stroke's preview drops the prediction.
        mutating func finishTail() {
            if graphite != nil { graphite!.setPreview(tail: settledTail); return }
            fitTail()
            pieces.append(contentsOf: tail)
            tail.removeAll(keepingCapacity: true)
        }
    }

    /// Three buffer slots for the live stroke, one per frame in flight; frozen pieces are copied once
    /// per slot.
    final class LiveRing {
        private final class Slot {
            var segs: MTLBuffer?
            var color: MTLBuffer?
            var written = 0
            var frozenCount = 0
            /// The stroke whose frozen pieces `written` counts (a slot kept the previous
            /// stroke's first pieces when the new stroke already had as many when it first used the slot).
            var serial: UInt64 = 0
        }
        private let slots = (0..<3).map { _ in Slot() }
        private var next = 0
        func write(_ l: LiveStroke, device: MTLDevice, radius k: Double = 1) -> (MTLBuffer, MTLBuffer, Int)? {
            var s = l
            s.fitTail()
            let slot = slots[next]
            next = (next + 1) % slots.count
            let n = s.pieces.count + s.tail.count
            guard n > 0 else { return nil }
            let stride = MemoryLayout<InkGPUSegment>.stride
            if slot.segs == nil || slot.segs!.length < n * stride {
                var cap = max(1024, (slot.segs?.length ?? 0) / stride)
                while cap < n { cap *= 2 }
                slot.segs = device.makeBuffer(length: cap * stride, options: .storageModeShared)
                slot.written = 0
            }
            if slot.color == nil { slot.color = device.makeBuffer(length: 16, options: .storageModeShared) }
            guard let segs = slot.segs, let color = slot.color else { return nil }
            var c = InkRenderer.strokeInfo(s.color)
            color.contents().copyMemory(from: &c, byteCount: 16)
            let out = segs.contents().bindMemory(to: InkGPUSegment.self, capacity: segs.length / stride)
            if slot.serial != s.serial || slot.written > s.pieces.count || k != 1 { slot.written = 0 }
            slot.serial = s.serial
            func seg(_ p: QuadSegment, _ flags: UInt32) -> InkGPUSegment {
                var g = InkRenderer.gpuSegment(p, stroke: 0, flags: flags)
                if k != 1 { g.r0 *= Float(k); g.r1 *= Float(k); g.r2 *= Float(k) }
                return g
            }
            // The last frozen piece's next flag depends on whether a tail follows: always rewrite it.
            var i = max(0, slot.written - 1)
            while i < s.pieces.count {
                out[i] = seg(s.pieces[i], (i > 0 ? 1 : 0) | (i < n - 1 ? 2 : 0))
                i += 1
            }
            slot.written = s.pieces.count
            for (k, p) in s.tail.enumerated() {
                let j = s.pieces.count + k
                out[j] = seg(p, (j > 0 ? 1 : 0) | (j < n - 1 ? 2 : 0))
            }
            return (segs, color, n)
        }
    }
}
