import Foundation
import CoreGraphics
import QuartzCore
import NibStroke
#if NIB_INK
import Synchronization
#endif

/// The frame ledger: what every Nib ink layer was told to show, frame by
/// frame. Any ink layer calls it; the detectors (NibKit `NibInkLab`) read it back offline.
///
/// Stable API for the display core. Calls cost nothing in builds without `NIB_INK` (the App Store
/// Release build): every method is an empty inline stub there and `isEnabled` is a constant false.
///
/// What to call, and when:
/// 1. `makeLayer(_:page:name:)` once per layer object (a CAMetalLayer, a shape layer tree, a tile
///    layer). Keep the returned `Layer`; ids are never reused in a process.
/// 2. `present(_:content:strokes:camera:placement:flags:)` every time the layer is given new content,
///    at the moment the content is handed to Core Animation: `drawable.present()` (or `contents`, or
///    the paths of a shape layer) for the frame. `content` is any id that changes exactly when the
///    pixels change (a render job number, a frame number). `strokes` are the ids (`strokeID(_:)`, or the
///    live serial while the pen is down) of every stroke whose pixels this frame of the layer holds.
///    The call returns the present's sequence number for that layer.
/// 3. `presented(_:sequence:at:)` from `MTLDrawable.addPresentedHandler`, from any thread, with the
///    drawable's `presentedTime` (0 means the drawable was never shown). Device only; the simulator
///    has no presented handlers.
/// 4. `layer(_:_:placement:tiles:)` whenever the layer is added, removed, hidden, shown or moved, and
///    with the tile versions it shows when it is a tiled surface.
/// 5. `camera(_:gesture:)` from the page stack on every scroll, zoom step and bake.
/// 6. Live strokes: the input calls `beginLiveStroke()` at pen down; the wet layer reads
///    `liveStroke` and lists it in its presents; at lift the input calls `alias(live:stroke:)` with the
///    finished stroke, so the detectors know the live serial and the finished stroke id are one stroke.
///
/// Budget: one `present` with up to 64 stroke ids
/// is under 0.05 ms on the main thread and allocates nothing in steady state: records go into one
/// preallocated byte ring under an uncontended lock; `InkFieldStream` drains it off the main thread.
/// When the ring is full the oldest records are dropped and counted (`droppedBytes`).
///
/// Wire format (version 1, little endian), read by NibKit `NibInkLab.FieldDecoder`:
/// `[kind u8][flags u8][length u16][time f64 CACurrentMediaTime][payload of length bytes]`.
/// Kinds and payloads are listed in `Kind`. Change the format only by adding kinds or appending fields
/// at the end of a payload (readers skip what they do not know), and bump `formatVersion`.
nonisolated enum InkFrameLedger {
    static let formatVersion: UInt16 = 1

    /// A layer known to the ledger.
    struct Layer: Hashable, Sendable {
        let id: UInt32
        static let none = Layer(id: 0)
    }

    enum LayerKind: UInt8, Sendable {
        /// Finished ink in its own layers (the r2 path's areas). Detectors do not depend on kinds: they
        /// judge every layer except `clock` and `pencilKit` by what its presents show (live serials or
        /// finished ids), so a new kind needs no detector change.
        case finished = 1
        /// A surface for the stroke being drawn (the older path's wet layer).
        case wet = 2
        /// One tile of a tiled surface.
        case tile = 3
        /// A 1x1 transaction clock: presented with a Core Animation transaction to learn when it hit
        /// the screen (the ledger's own clock; never counted as ink).
        case clock = 4
        /// PencilKit's canvas (seen, not drawn by Nib).
        case pencilKit = 5
        /// A single display surface for a whole viewport (the display core).
        case surface = 6
        case other = 7
    }

    /// Where a layer's pixels sit: the page rect its content covers and its pixels per page point.
    struct Placement: Equatable, Sendable {
        var pageRect: CGRect
        var pixelsPerPoint: CGFloat
        /// Extra transform the layer tree applies on top (a stretched area during a bake, a sublayer
        /// transform of a shape tree), as `[a, b, c, d, tx, ty]` in page points. Identity when none.
        var transform: CGAffineTransform = .identity
        static let none = Placement(pageRect: .null, pixelsPerPoint: 0)
    }

    /// The camera: the visible part of the page in page points and screen points per page point.
    struct Camera: Equatable, Sendable {
        var page: UInt64 = 0
        var visible: CGRect
        var scale: CGFloat
        static let none = Camera(visible: .null, scale: 0)
    }

    struct PresentFlags: OptionSet, Sendable {
        let rawValue: UInt8
        /// Presented in the update's low-latency commit.
        static let lowLatency = PresentFlags(rawValue: 1)
        /// Joined a Core Animation transaction (`presentsWithTransaction`).
        static let transaction = PresentFlags(rawValue: 2)
        /// The frame holds no ink at all (a cleared layer).
        static let empty = PresentFlags(rawValue: 4)
        /// Everything was drawn again (a new area, not an incremental update).
        static let full = PresentFlags(rawValue: 8)
        /// The stroke list was longer than `maxStrokeIDs` and is cut off (readers treat it as unknown).
        static let truncated = PresentFlags(rawValue: 16)
        /// A defect was injected into this frame (`-inkInjectDefect`).
        static let injected = PresentFlags(rawValue: 32)
        /// Scroll coverage: the frame drew more than the visible part, its placement; camera changes
        /// inside that placement at the same scale show it without a new frame.
        static let covers = PresentFlags(rawValue: 64)
    }

    enum LayerChange: UInt8, Sendable {
        case created = 1, destroyed = 2, shown = 3, hidden = 4, placed = 5, added = 6, removed = 7
    }

    enum Gesture: UInt8, Sendable {
        case none = 0, scroll = 1, pinch = 2, zoomAnimation = 3, bake = 4, layout = 5
        /// An intended move that is not a gesture: page navigation, a window resize or rotation, opening.
        case jump = 6
    }

    struct TileVersion: Sendable {
        var tile: UInt32
        var version: UInt32
        init(tile: UInt32, version: UInt32) { self.tile = tile; self.version = version }
    }

    /// Record kinds (payloads after the 12-byte header).
    enum Kind: UInt8, Sendable {
        /// layer u32, layerKind u8, page u64, name (u8 length + UTF-8).
        case layerInfo = 1
        /// layer u32, seq u64, content u64, camera (page u64, visible 4 x f32, scale f32), placement
        /// (rect 4 x f32, pixelsPerPoint f32, transform 6 x f32), count u16, ids count x u64. Record
        /// flags: PresentFlags.
        case present = 2
        /// layer u32, seq u64, presentedTime f64 (0: never shown).
        case presented = 3
        /// layer u32, change u8, placement (as in present), count u16, count x (tile u32, version u32).
        case layerChange = 4
        /// live serial u64, stroke id u64.
        case alias = 5
        /// camera (page u64, visible 4 x f32, scale f32), gesture u8.
        case camera = 6
        /// No payload: the main run loop finished a turn (Core Animation committed) after ledger records
        /// were written. Detectors judge the picture at these marks, not between records of one turn.
        case commit = 7
        /// stroke id u64, page u64, bounds (4 x f32, page points): once per stroke the finished ink takes.
        case strokeInfo = 8
        /// layer u32, content u64, gpuStart f64, gpuEnd f64 (Metal's times for the command buffer that drew that
        /// content; zeros when Metal had none). Record flag 1: a frame drawn for a live stroke. Written from the
        /// buffer's completed handler, after its present record.
        case gpu = 9
        // 16 and up: InkFieldRecorder (touches, tools, timings, anomalies). See InkFieldRecorder.Kind.
    }

    /// Most stroke ids one present lists (a page with more finished strokes is flagged `truncated`).
    static let maxStrokeIDs = 8000

    // MARK: Stroke ids

    /// A stroke's id: a fingerprint of what does not change when it is stored and loaded again (tool,
    /// colour, point count, first and last point to 1/16 pt, transform), so the same stroke has the same
    /// id in the wet layer, the finished layer and after a page reload. Never 0.
    static func strokeID(_ s: EngineStroke) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        @inline(__always) func mix(_ v: UInt64) { h = (h ^ v) &* 0x0000_0100_0000_01b3 }
        mix(UInt64(s.tool.rawValue))
        mix(UInt64(s.points.count))
        let c = s.color
        mix(UInt64(bitPattern: Int64((c.r * 255).rounded())) << 24 | UInt64(bitPattern: Int64((c.g * 255).rounded())) << 16
            | UInt64(bitPattern: Int64((c.b * 255).rounded())) << 8 | UInt64(bitPattern: Int64((c.a * 255).rounded())))
        if let f = s.points.first, let l = s.points.last {
            for v in [f.x, f.y, l.x, l.y] { mix(UInt64(bitPattern: Int64((v * 16).rounded()))) }
        }
        let t = s.transform
        if t != .identity {
            for v in [t.a, t.b, t.c, t.d, t.tx, t.ty] { mix(UInt64(bitPattern: Int64((Double(v) * 1024).rounded()))) }
        }
        return h == 0 ? 1 : h | 1 << 63
    }

    /// A page's key in ledger records: FNV-1a of its id string (stable across launches).
    static func pageKey(_ id: String) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in id.utf8 { h = (h ^ UInt64(b)) &* 0x0000_0100_0000_01b3 }
        return h
    }

    /// Live serials have the top bit clear, stroke ids set, so the two never collide.
    static func isLiveSerial(_ id: UInt64) -> Bool { id != 0 && id & (1 << 63) == 0 }

    #if NIB_INK

    // MARK: Implementation (NIB_INK builds)

    /// The ledger records (and the field recorder runs) unless launched with `-inkField NO`.
    static let isEnabled: Bool = {
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "-inkField"), i + 1 < a.count { return !["NO", "0", "false"].contains(a[i + 1]) }
        return true
    }()

    private static let nextLayer = Atomic<UInt32>(1)
    private static let nextLive = Atomic<UInt64>(1)
    private static let currentLive = Atomic<UInt64>(0)
    private static let sequences = Mutex<[UInt32: UInt64]>([:])

    static func makeLayer(_ kind: LayerKind, page: UInt64 = 0, name: StaticString) -> Layer {
        guard isEnabled else { return .none }
        let id = nextLayer.wrappingAdd(1, ordering: .relaxed).oldValue
        let layer = Layer(id: id)
        InkFieldRing.shared.write(.layerInfo, time: CACurrentMediaTime()) { w in
            w.u32(id); w.u8(kind.rawValue); w.u64(page)
            name.withUTF8Buffer { b in
                let n = min(b.count, 255)
                w.u8(UInt8(n))
                w.bytes(UnsafeRawBufferPointer(rebasing: UnsafeRawBufferPointer(b)[0..<n]))
            }
        }
        return layer
    }

    /// The live stroke being drawn now (0 when none). Set by `beginLiveStroke`, cleared by `endLiveStroke`.
    static var liveStroke: UInt64 { currentLive.load(ordering: .relaxed) }

    @discardableResult static func beginLiveStroke() -> UInt64 {
        guard isEnabled else { return 0 }
        let s = nextLive.wrappingAdd(1, ordering: .relaxed).oldValue
        currentLive.store(s, ordering: .relaxed)
        return s
    }

    static func endLiveStroke() { currentLive.store(0, ordering: .relaxed) }

    /// The live serial `live` became the finished stroke `stroke` (pen lift).
    static func alias(live: UInt64, stroke: UInt64) {
        guard isEnabled, live != 0 else { return }
        InkFieldRing.shared.write(.alias, time: CACurrentMediaTime()) { w in w.u64(live); w.u64(stroke) }
    }

    @discardableResult
    static func present(_ layer: Layer, content: UInt64, strokes: UnsafeBufferPointer<UInt64>,
                        camera: Camera = .none, placement: Placement = .none, flags: PresentFlags = []) -> UInt64 {
        guard isEnabled, layer.id != 0 else { return 0 }
        let seq = sequences.withLock { s -> UInt64 in
            let n = (s[layer.id] ?? 0) &+ 1
            s[layer.id] = n
            return n
        }
        let n = min(strokes.count, maxStrokeIDs)
        var f = flags
        if strokes.count > maxStrokeIDs { f.insert(.truncated) }
        if InkDefects.active != nil, InkDefects.injectedThisFrame { f.insert(.injected) }
        InkFieldRing.shared.write(.present, flags: f.rawValue, time: CACurrentMediaTime()) { w in
            w.u32(layer.id); w.u64(seq); w.u64(content)
            w.camera(camera); w.placement(placement)
            w.u16(UInt16(n))
            if n > 0 { w.bytes(UnsafeRawBufferPointer(UnsafeBufferPointer(rebasing: strokes[0..<n]))) }
        }
        return seq
    }

    @discardableResult
    static func present(_ layer: Layer, content: UInt64, strokes: [UInt64], camera: Camera = .none,
                        placement: Placement = .none, flags: PresentFlags = []) -> UInt64 {
        strokes.withUnsafeBufferPointer { present(layer, content: content, strokes: $0, camera: camera,
                                                  placement: placement, flags: flags) }
    }

    /// From a presented handler, any thread.
    static func presented(_ layer: Layer, sequence: UInt64, at time: CFTimeInterval) {
        guard isEnabled, layer.id != 0, sequence != 0 else { return }
        InkFieldRing.shared.write(.presented, time: CACurrentMediaTime()) { w in
            w.u32(layer.id); w.u64(sequence); w.f64(time)
        }
    }

    /// From a command buffer's completed handler, any thread: when the GPU ran the frame that showed `content`.
    static func gpu(_ layer: Layer, content: UInt64, start: CFTimeInterval, end: CFTimeInterval, input: Bool) {
        guard isEnabled, layer.id != 0 else { return }
        InkFieldRing.shared.write(.gpu, flags: input ? 1 : 0, time: CACurrentMediaTime()) { w in
            w.u32(layer.id); w.u64(content); w.f64(start); w.f64(end)
        }
    }

    static func layer(_ layer: Layer, _ change: LayerChange, placement: Placement = .none,
                      tiles: UnsafeBufferPointer<TileVersion> = UnsafeBufferPointer(start: nil, count: 0)) {
        guard isEnabled, layer.id != 0 else { return }
        let n = min(tiles.count, 4096)
        InkFieldRing.shared.write(.layerChange, time: CACurrentMediaTime()) { w in
            w.u32(layer.id); w.u8(change.rawValue); w.placement(placement); w.u16(UInt16(n))
            for i in 0..<n { w.u32(tiles[i].tile); w.u32(tiles[i].version) }
        }
    }

    /// `pinch`: the page point (page points) under the pinch's centre, and its touch count;
    /// written after the gesture byte, so older readers skip it.
    static func camera(_ c: Camera, gesture: Gesture, pinch: CGPoint? = nil, touches: Int = 0) {
        guard isEnabled else { return }
        InkFieldRing.shared.write(.camera, time: CACurrentMediaTime()) { w in
            w.camera(c); w.u8(gesture.rawValue)
            if let pinch { w.f32(Float(pinch.x)); w.f32(Float(pinch.y)); w.u8(UInt8(min(max(touches, 0), 255))) }
        }
    }

    /// A finished stroke's page bounds (detectors judge a gap only where the camera looks).
    static func strokeInfo(_ id: UInt64, page: UInt64, bounds: CGRect) {
        guard isEnabled else { return }
        InkFieldRing.shared.write(.strokeInfo, time: CACurrentMediaTime()) { w in w.u64(id); w.u64(page); w.rect(bounds) }
    }

    nonisolated(unsafe) private static var commitObserver: CFRunLoopObserver?
    nonisolated(unsafe) private static var recordsAtCommit = 0

    /// A main run loop observer after Core Animation's commit (order 2000000) writes a `.commit` mark
    /// when the turn wrote ledger records. It runs only when the run loop wakes anyway (no wake-ups).
    /// A fact about the running display path that every field chunk header carries from now on (and
    /// a `fact` event records at once), e.g. `fact("livePath", "surface")`. Any thread.
    static func fact(_ key: String, _ value: String) {
        guard isEnabled else { return }
        InkFieldStream.setHeaderFact(key, value)
    }

    @MainActor static func installCommitMarker() {
        guard isEnabled, commitObserver == nil else { return }
        let o = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue,
                                                   true, 2_100_000) { _, _ in
            markCommit()
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes)
        commitObserver = o
    }

    /// A `.commit` mark when records were written since the last one. The run loop observer misses the
    /// commits UIKit makes inside an update's low-latency section (a whole stroke fell into one commit),
    /// so the frame pacer also calls this after every commit of its update link. Main thread.
    static func markCommit() {
        guard isEnabled else { return }
        let n = InkFieldRing.shared.recordCount
        guard n != recordsAtCommit else { return }
        InkFieldRing.shared.write(.commit, time: CACurrentMediaTime()) { _ in }
        recordsAtCommit = InkFieldRing.shared.recordCount
    }

    #else

    // MARK: Stubs (builds without NIB_INK: nothing is recorded, nothing is linked)

    static let isEnabled = false
    @inline(__always) static func makeLayer(_ kind: LayerKind, page: UInt64 = 0, name: StaticString) -> Layer { .none }
    @inline(__always) static var liveStroke: UInt64 { 0 }
    @inline(__always) @discardableResult static func beginLiveStroke() -> UInt64 { 0 }
    @inline(__always) static func endLiveStroke() {}
    @inline(__always) static func markCommit() {}
    @inline(__always) static func alias(live: UInt64, stroke: UInt64) {}
    @inline(__always) @discardableResult
    static func present(_ layer: Layer, content: UInt64, strokes: UnsafeBufferPointer<UInt64>, camera: Camera = .none,
                        placement: Placement = .none, flags: PresentFlags = []) -> UInt64 { 0 }
    @inline(__always) @discardableResult
    static func present(_ layer: Layer, content: UInt64, strokes: [UInt64], camera: Camera = .none,
                        placement: Placement = .none, flags: PresentFlags = []) -> UInt64 { 0 }
    @inline(__always) static func presented(_ layer: Layer, sequence: UInt64, at time: CFTimeInterval) {}
    @inline(__always) static func gpu(_ layer: Layer, content: UInt64, start: CFTimeInterval, end: CFTimeInterval, input: Bool) {}
    @inline(__always) static func layer(_ layer: Layer, _ change: LayerChange, placement: Placement = .none,
                                        tiles: UnsafeBufferPointer<TileVersion> = UnsafeBufferPointer(start: nil, count: 0)) {}
    @inline(__always) static func camera(_ c: Camera, gesture: Gesture, pinch: CGPoint? = nil, touches: Int = 0) {}
    @inline(__always) static func strokeInfo(_ id: UInt64, page: UInt64, bounds: CGRect) {}
    @inline(__always) static func fact(_ key: String, _ value: String) {}

    #endif
}

#if NIB_INK

/// Main-thread time the instruments take (ring writes, touch and wet-frame records, the wet ledger),
/// self-timed for the cost report. Only the outermost timed section on the main thread counts; the
/// stream adds the running totals to every block it writes (a `cost` event).
nonisolated enum InkInstrumentCost {
    nonisolated(unsafe) static var mainNs: UInt64 = 0
    nonisolated(unsafe) static var mainSections: UInt64 = 0
    nonisolated(unsafe) private static var depth = 0

    @inline(__always) static func begin() -> UInt64 {
        guard pthread_main_np() != 0 else { return 0 }
        depth += 1
        return depth == 1 ? clock_gettime_nsec_np(CLOCK_UPTIME_RAW) : 0
    }

    @inline(__always) static func end(_ t0: UInt64) {
        guard pthread_main_np() != 0 else { return }
        depth -= 1
        if t0 != 0 { mainNs &+= clock_gettime_nsec_np(CLOCK_UPTIME_RAW) &- t0; mainSections &+= 1 }
    }
}

/// The byte ring every ledger and field record goes into (one per process). Writers append under a
/// lock into preallocated memory; `InkFieldStream` takes the bytes out on its own queue. Full: the
/// oldest whole records are dropped.
nonisolated final class InkFieldRing: @unchecked Sendable {
    static let shared = InkFieldRing(capacity: 8 << 20)

    struct State {
        var head = 0   // next write offset (monotonic)
        var tail = 0   // oldest byte not yet taken (monotonic)
        var dropped = 0
        var records = 0
    }

    let capacity: Int
    private let base: UnsafeMutableRawPointer
    private let state = Mutex(State())
    /// Plain copies of head and tail for the crash handler (written under the lock; read without it).
    nonisolated(unsafe) private(set) var crashHead = 0
    nonisolated(unsafe) private(set) var crashTail = 0
    var crashBase: UnsafeMutableRawPointer { base }

    /// Called (outside the lock, on the writing thread) when the ring goes from empty to holding data.
    nonisolated(unsafe) var onData: (@Sendable () -> Void)?

    init(capacity: Int) {
        self.capacity = capacity
        base = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 16)
    }

    /// Writes one record: the header, then whatever `body` writes. The payload is at most 65535 bytes.
    @inline(__always)
    func write(_ kind: InkFrameLedger.Kind, flags: UInt8 = 0, time: CFTimeInterval, _ body: (inout Writer) -> Void) {
        write(raw: kind.rawValue, flags: flags, time: time, body)
    }

    func write(raw kind: UInt8, flags: UInt8 = 0, time: CFTimeInterval, _ body: (inout Writer) -> Void) {
        let t0 = InkInstrumentCost.begin()
        defer { InkInstrumentCost.end(t0) }
        // Records are built in a small stack buffer (most are under 1 KB); large ones in a heap scratch.
        withUnsafeTemporaryAllocation(byteCount: 4096, alignment: 8) { tmp in
            var w = Writer(buffer: tmp)
            w.u8(kind); w.u8(flags); w.u16(0); w.f64(time)
            body(&w)
            if let big = w.finished() {
                // Rare: a present with thousands of stroke ids.
                big.withUnsafeBytes { append($0) }
            } else {
                let len = w.count - 12
                tmp.storeBytes(of: UInt16(clamping: len).littleEndian, toByteOffset: 2, as: UInt16.self)
                append(UnsafeRawBufferPointer(rebasing: tmp[0..<w.count]))
            }
        }
    }

    /// One record's bytes outside the ring (the stream's own cost record, written straight into a block
    /// so it never wakes another drain).
    static func record(raw kind: UInt8, time: CFTimeInterval, _ body: (inout Writer) -> Void) -> Data {
        withUnsafeTemporaryAllocation(byteCount: 4096, alignment: 8) { tmp in
            var w = Writer(buffer: tmp)
            w.u8(kind); w.u8(0); w.u16(0); w.f64(time)
            body(&w)
            if let big = w.finished() { return big }
            tmp.storeBytes(of: UInt16(clamping: w.count - 12).littleEndian, toByteOffset: 2, as: UInt16.self)
            return Data(bytes: tmp.baseAddress!, count: w.count)
        }
    }

    private func append(_ bytes: UnsafeRawBufferPointer) {
        let n = bytes.count
        guard n <= capacity / 4 else { return }
        let wasEmpty = state.withLock { s -> Bool in
            let empty = s.head == s.tail
            // Drop the oldest records until the new one fits.
            while s.head + n - s.tail > capacity {
                let len = Int(readU16(at: s.tail + 2)) + 12
                s.tail += len
                s.dropped += len
            }
            copyIn(bytes, at: s.head)
            s.head += n
            crashHead = s.head
            crashTail = s.tail
            s.records += 1
            return empty
        }
        if wasEmpty { onData?() }
    }

    private func copyIn(_ bytes: UnsafeRawBufferPointer, at offset: Int) {
        let o = offset % capacity
        let first = min(bytes.count, capacity - o)
        (base + o).copyMemory(from: bytes.baseAddress!, byteCount: first)
        if first < bytes.count {
            base.copyMemory(from: bytes.baseAddress! + first, byteCount: bytes.count - first)
        }
    }

    private func readU16(at offset: Int) -> UInt16 {
        var v: UInt16 = 0
        withUnsafeMutableBytes(of: &v) { d in
            for i in 0..<2 { d[i] = base.load(fromByteOffset: (offset + i) % capacity, as: UInt8.self) }
        }
        return UInt16(littleEndian: v)
    }

    /// Takes every byte written so far (whole records) into `out`. Returns the bytes dropped since the
    /// last call.
    func take(into out: inout Data) -> Int {
        state.withLock { s -> Int in
            let n = s.head - s.tail
            if n > 0 {
                let o = s.tail % capacity
                let first = min(n, capacity - o)
                out.append(UnsafeRawBufferPointer(start: base + o, count: first).assumingMemoryBound(to: UInt8.self))
                if first < n { out.append(UnsafeRawBufferPointer(start: base, count: n - first).assumingMemoryBound(to: UInt8.self)) }
                s.tail = s.head
                crashTail = s.tail
            }
            let d = s.dropped
            s.dropped = 0
            return d
        }
    }

    var pendingBytes: Int { state.withLock { $0.head - $0.tail } }
    var recordCount: Int { state.withLock { $0.records } }

    /// Builds one record's bytes.
    struct Writer {
        let buffer: UnsafeMutableRawBufferPointer
        var count = 0
        /// Set when the record outgrew the stack buffer.
        var overflow: Data?

        init(buffer: UnsafeMutableRawBufferPointer) { self.buffer = buffer }

        @inline(__always) private mutating func put<T: FixedWidthInteger>(_ v: T) {
            let size = MemoryLayout<T>.size
            if overflow == nil, count + size <= buffer.count {
                buffer.storeBytes(of: v.littleEndian, toByteOffset: count, as: T.self)
                count += size
            } else {
                spill()
                withUnsafeBytes(of: v.littleEndian) { overflow!.append(contentsOf: $0) }
                count += size
            }
        }

        private mutating func spill() {
            guard overflow == nil else { return }
            overflow = Data(bytes: buffer.baseAddress!, count: count)
        }

        mutating func u8(_ v: UInt8) { put(v) }
        mutating func u16(_ v: UInt16) { put(v) }
        mutating func u32(_ v: UInt32) { put(v) }
        mutating func u64(_ v: UInt64) { put(v) }
        mutating func i64(_ v: Int64) { put(v) }
        mutating func f32(_ v: Float) { put(v.bitPattern) }
        mutating func f64(_ v: Double) { put(v.bitPattern) }
        mutating func f32(_ v: CGFloat) { f32(Float(v)) }

        mutating func bytes(_ b: UnsafeRawBufferPointer) {
            if overflow == nil, count + b.count <= buffer.count {
                if b.count > 0 { (buffer.baseAddress! + count).copyMemory(from: b.baseAddress!, byteCount: b.count) }
                count += b.count
            } else {
                spill()
                overflow!.append(contentsOf: b)
                count += b.count
            }
        }

        mutating func string(_ s: String) {
            var s = s
            s.withUTF8 { b in
                let n = min(b.count, 65535)
                u16(UInt16(n))
                bytes(UnsafeRawBufferPointer(rebasing: UnsafeRawBufferPointer(b)[0..<n]))
            }
        }

        mutating func rect(_ r: CGRect) {
            if r.isNull { f32(Float.nan); f32(Float.nan); f32(Float(0)); f32(Float(0)); return }
            f32(r.minX); f32(r.minY); f32(r.width); f32(r.height)
        }

        mutating func camera(_ c: InkFrameLedger.Camera) { u64(c.page); rect(c.visible); f32(c.scale) }

        mutating func placement(_ p: InkFrameLedger.Placement) {
            rect(p.pageRect); f32(p.pixelsPerPoint)
            let t = p.transform
            f32(t.a); f32(t.b); f32(t.c); f32(t.d); f32(t.tx); f32(t.ty)
        }

        /// Patches the header length when the record overflowed (done by the ring).
        func finished() -> Data? {
            guard var o = overflow else { return nil }
            let len = UInt16(clamping: o.count - 12)
            o[2] = UInt8(len & 0xff); o[3] = UInt8(len >> 8)
            return o
        }
    }
}

#endif
