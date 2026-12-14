import Foundation
import CoreGraphics
import NibStroke

/// Reads Nib's field chunks (`*.nibfield`, written by the app's `InkFieldStream`: the frame ledger and
/// the field recorder's records, LZFSE blocks). The record layout is documented in the app's
/// `InkFrameLedger.swift` (kinds 1 to 8) and `InkFieldRecorder.swift` (16 and up); this file mirrors it.
/// `FieldEncoder` writes the same bytes, for tests and synthetic ledgers.
public enum FieldKind: UInt8, Sendable {
    case layerInfo = 1, present = 2, presented = 3, layerChange = 4, alias = 5, camera = 6, commit = 7, strokeInfo = 8, gpu = 9
    case touch = 16, hover = 17, frameTiming = 18, wetState = 19, event = 21
}

public enum LayerKind: UInt8, Sendable, Codable {
    case finished = 1, wet = 2, tile = 3, clock = 4, pencilKit = 5, surface = 6, other = 7
}

public enum LayerChange: UInt8, Sendable, Codable {
    case created = 1, destroyed = 2, shown = 3, hidden = 4, placed = 5, added = 6, removed = 7
}

public enum Gesture: UInt8, Sendable, Codable {
    case none = 0, scroll = 1, pinch = 2, zoomAnimation = 3, bake = 4, layout = 5
    /// An intended move that is not a gesture: page navigation, a window resize or rotation, opening.
    case jump = 6
}

public struct PresentFlags: OptionSet, Sendable, Codable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let lowLatency = PresentFlags(rawValue: 1)
    public static let transaction = PresentFlags(rawValue: 2)
    public static let empty = PresentFlags(rawValue: 4)
    public static let full = PresentFlags(rawValue: 8)
    public static let truncated = PresentFlags(rawValue: 16)
    public static let injected = PresentFlags(rawValue: 32)
    /// Scroll coverage: the frame drew its whole placement, more than the visible part; a
    /// camera inside that placement at the same scale is shown by it without a new frame (D15 rule C).
    public static let covers = PresentFlags(rawValue: 64)
}

public struct Camera: Sendable, Equatable, Codable {
    public var page: UInt64
    public var visible: CGRect
    public var scale: Double
    /// Camera records only: the page point under the pinch's centre and the pinch's touch count, while
    /// a pinch is down; nil in older logs and outside a pinch.
    public var pinch: CGPoint?
    public var touches: Int = 0
    public init(page: UInt64, visible: CGRect, scale: Double, pinch: CGPoint? = nil, touches: Int = 0) {
        self.page = page; self.visible = visible; self.scale = scale; self.pinch = pinch; self.touches = touches
    }
}

public struct Placement: Sendable, Equatable, Codable {
    public var pageRect: CGRect
    public var pixelsPerPoint: Double
    /// a, b, c, d, tx, ty (page points).
    public var transform: [Double]
    public init(pageRect: CGRect, pixelsPerPoint: Double, transform: [Double] = [1, 0, 0, 1, 0, 0]) {
        self.pageRect = pageRect; self.pixelsPerPoint = pixelsPerPoint; self.transform = transform
    }
    public static let none = Placement(pageRect: .null, pixelsPerPoint: 0)
    public var isIdentity: Bool { transform.count == 6 && transform == [1, 0, 0, 1, 0, 0] }
    /// Largest distance (page points) the transform moves a corner of the rect.
    public var offset: Double {
        guard transform.count == 6, !pageRect.isNull else { return 0 }
        let t = transform
        var m = 0.0
        for (x, y) in [(pageRect.minX, pageRect.minY), (pageRect.maxX, pageRect.maxY), (pageRect.minX, pageRect.maxY)] {
            let nx = t[0] * x + t[2] * y + t[4], ny = t[1] * x + t[3] * y + t[5]
            m = max(m, hypot(nx - x, ny - y))
        }
        return m
    }
}

/// One decoded record. `time` is CACurrentMediaTime on the device when it was written.
public enum FieldRecord: Sendable {
    case layerInfo(layer: UInt32, kind: LayerKind, page: UInt64, name: String)
    case present(Present)
    case presented(layer: UInt32, sequence: UInt64, presentedTime: Double)
    case layerChange(layer: UInt32, change: LayerChange, placement: Placement, tiles: [(UInt32, UInt32)])
    case alias(live: UInt64, stroke: UInt64)
    case camera(Camera, gesture: Gesture)
    case commit
    case strokeInfo(id: UInt64, page: UInt64, bounds: CGRect)
    /// When the GPU ran the frame a present showed (layer, content as in that present; Metal's gpuStartTime and
    /// gpuEndTime, the CACurrentMediaTime clock). Record flag 1: a frame drawn for a live stroke (input).
    case gpu(layer: UInt32, content: UInt64, start: Double, end: Double, input: Bool)
    case touch(Touch)
    case hover(page: UInt64, x: Double, y: Double, z: Double)
    case frameTiming([Double], lowLatency: Bool)
    case wetState(WetState)
    /// A JSON object with an "event" member (raw bytes; `FieldRecord.json` parses it).
    case event(name: String, json: Data)
    case unknown(UInt8)

    public struct Present: Sendable {
        public var layer: UInt32
        public var sequence: UInt64
        public var content: UInt64
        public var camera: Camera
        public var placement: Placement
        public var strokes: [UInt64]
        public var flags: PresentFlags
        public init(layer: UInt32, sequence: UInt64, content: UInt64, camera: Camera, placement: Placement,
                    strokes: [UInt64], flags: PresentFlags) {
            self.layer = layer; self.sequence = sequence; self.content = content; self.camera = camera
            self.placement = placement; self.strokes = strokes; self.flags = flags
        }
    }

    public struct Touch: Sendable {
        public var page: UInt64
        public var pageScale: Double
        /// UITouch.Phase raw value: 0 began, 1 moved, 2 stationary, 3 ended, 4 cancelled.
        public var phase: UInt8
        /// UITouch.TouchType raw value: 0 direct, 1 indirect, 2 pencil, 3 indirectPointer.
        public var type: UInt8
        /// 0 sample, 1 predicted, 2 estimated-property update.
        public var kind: UInt8
        public var engine: Bool
        public var touch: UInt32
        public var t: Double
        public var x: Double
        public var y: Double
        public var force: Double
        public var altitude: Double
        public var azimuth: Double
        public var roll: Double
        public var majorRadius: Double
        public var radiusTolerance: Double
        public var estimationIndex: Int32
        public var expects: UInt8
        public var props: UInt8
        public init(page: UInt64, pageScale: Double, phase: UInt8, type: UInt8, kind: UInt8, engine: Bool, touch: UInt32,
                    t: Double, x: Double, y: Double, force: Double = 0, altitude: Double = .pi / 2, azimuth: Double = 0,
                    roll: Double = 0, majorRadius: Double = 0, radiusTolerance: Double = 0, estimationIndex: Int32 = -1,
                    expects: UInt8 = 0, props: UInt8 = 0) {
            self.page = page; self.pageScale = pageScale; self.phase = phase; self.type = type; self.kind = kind
            self.engine = engine; self.touch = touch; self.t = t; self.x = x; self.y = y; self.force = force
            self.altitude = altitude; self.azimuth = azimuth; self.roll = roll; self.majorRadius = majorRadius
            self.radiusTolerance = radiusTolerance; self.estimationIndex = estimationIndex; self.expects = expects; self.props = props
        }
    }

    public struct WetState: Sendable {
        public var serial: UInt64
        public var viewFrame: CGRect
        public var rootPosition: CGPoint
        public var sublayerTransform: [Double]
        public var contentsScale: Double
        public var lineWidth: Double
        public var chunks: Int
        public var tail: Int
        public var chunkBounds: CGRect
        public var tailBounds: CGRect
        public var strokes: Int
        public var visible: CGRect
        public var scale: Double
        public var layerTransform: [Double]
        public var windowOrigin: CGPoint
    }
}

extension FieldRecord {
    /// The fields of an event record.
    public var json: [String: Any] {
        guard case .event(_, let d) = self else { return [:] }
        return (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
    }
}

public struct TimedRecord: Sendable {
    public var time: Double
    public var flags: UInt8
    public var record: FieldRecord
}

/// A decoded chunk: its header and records, oldest first.
public struct FieldChunk: Sendable {
    public var name: String
    public var header: [String: String]
    public var headerJSON: Data
    public var records: [TimedRecord]
    public var rawBytes: Int
    public var fileBytes: Int
}

public enum FieldDecodeError: Error, CustomStringConvertible {
    case notAChunk(String), corrupt(String)
    public var description: String {
        switch self {
        case .notAChunk(let s): "not a Nib field chunk: \(s)"
        case .corrupt(let s): "corrupt chunk: \(s)"
        }
    }
}

public enum FieldDecoder {
    public static let magic = Data("NIBFLD1\n".utf8)

    public static func decode(file url: URL) throws -> FieldChunk {
        let data = try Data(contentsOf: url)
        var c = try decode(data)
        c.name = url.lastPathComponent
        return c
    }

    public static func decode(_ data: Data) throws -> FieldChunk {
        guard data.count >= 12, data.prefix(8) == magic else { throw FieldDecodeError.notAChunk("magic") }
        var o = 8
        func u32(_ at: Int) -> Int { Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: UInt32.self).littleEndian }) }
        let hl = u32(o); o += 4
        guard o + hl <= data.count else { throw FieldDecodeError.corrupt("header") }
        let hj = data.subdata(in: o..<(o + hl)); o += hl
        var header: [String: String] = [:]
        if let obj = try? JSONSerialization.jsonObject(with: hj) as? [String: Any] {
            for (k, v) in obj { header[k] = "\(v)" }
        }
        var raw = Data()
        while o + 8 <= data.count {
            var packed = u32(o)
            let rawLen = u32(o + 4)
            o += 8
            // The crash tail (InkFieldCrashTail) writes the ring's last bytes uncompressed: marker 0xFFFFFFFF.
            if packed == 0xFFFF_FFFF {
                guard o + rawLen <= data.count else { break }
                raw.append(data.subdata(in: o..<(o + rawLen)))
                o += rawLen
                packed = 0
                continue
            }
            guard o + packed <= data.count else { break }  // a block cut by a crash: stop at the last whole one
            let block = data.subdata(in: o..<(o + packed))
            o += packed
            guard let out = try? (block as NSData).decompressed(using: .lzfse) as Data, out.count == rawLen else {
                throw FieldDecodeError.corrupt("block at \(o - packed)")
            }
            raw.append(out)
        }
        return FieldChunk(name: "", header: header, headerJSON: hj, records: records(raw), rawBytes: raw.count, fileBytes: data.count)
    }

    /// Parses raw ring bytes (whole records).
    public static func records(_ raw: Data) -> [TimedRecord] {
        var out: [TimedRecord] = []
        raw.withUnsafeBytes { b in
            var o = 0
            while o + 12 <= b.count {
                let kind = b[o], flags = b[o + 1]
                let len = Int(b.loadUnaligned(fromByteOffset: o + 2, as: UInt16.self).littleEndian)
                let time = Double(bitPattern: b.loadUnaligned(fromByteOffset: o + 4, as: UInt64.self).littleEndian)
                guard o + 12 + len <= b.count else { break }
                var r = Reader(b: UnsafeRawBufferPointer(rebasing: b[(o + 12)..<(o + 12 + len)]))
                out.append(TimedRecord(time: time, flags: flags, record: parse(kind, flags: flags, &r)))
                o += 12 + len
            }
        }
        return out
    }

    struct Reader {
        let b: UnsafeRawBufferPointer
        var o = 0
        var ok: Bool { o <= b.count }
        mutating func take<T: FixedWidthInteger>(_: T.Type) -> T {
            let n = MemoryLayout<T>.size
            guard o + n <= b.count else { o = b.count + 1; return 0 }
            defer { o += n }
            return T(littleEndian: b.loadUnaligned(fromByteOffset: o, as: T.self))
        }
        mutating func u8() -> UInt8 { take(UInt8.self) }
        mutating func u16() -> UInt16 { take(UInt16.self) }
        mutating func u32() -> UInt32 { take(UInt32.self) }
        mutating func u64() -> UInt64 { take(UInt64.self) }
        mutating func f32() -> Double { Double(Float(bitPattern: u32())) }
        mutating func f64() -> Double { Double(bitPattern: u64()) }
        mutating func rect() -> CGRect {
            let x = f32(), y = f32(), w = f32(), h = f32()
            return x.isNaN ? .null : CGRect(x: x, y: y, width: w, height: h)
        }
        mutating func camera() -> Camera { Camera(page: u64(), visible: rect(), scale: f32()) }
        mutating func placement() -> Placement {
            let r = rect(), k = f32()
            let t = (0..<6).map { _ in f32() }
            return Placement(pageRect: r, pixelsPerPoint: k, transform: t)
        }
        mutating func bytes(_ n: Int) -> Data {
            guard o + n <= b.count else { o = b.count + 1; return Data() }
            defer { o += n }
            return Data(b[o..<(o + n)])
        }
    }

    static func parse(_ kind: UInt8, flags: UInt8, _ r: inout Reader) -> FieldRecord {
        guard let k = FieldKind(rawValue: kind) else { return .unknown(kind) }
        switch k {
        case .layerInfo:
            let l = r.u32(), kind = LayerKind(rawValue: r.u8()) ?? .other, page = r.u64()
            let n = Int(r.u8())
            return .layerInfo(layer: l, kind: kind, page: page, name: String(decoding: r.bytes(n), as: UTF8.self))
        case .present:
            let l = r.u32(), seq = r.u64(), content = r.u64(), cam = r.camera(), place = r.placement()
            let n = Int(r.u16())
            var ids: [UInt64] = []
            ids.reserveCapacity(n)
            for _ in 0..<n { ids.append(r.u64()) }
            return .present(.init(layer: l, sequence: seq, content: content, camera: cam, placement: place, strokes: ids,
                                  flags: PresentFlags(rawValue: flags)))
        case .presented:
            return .presented(layer: r.u32(), sequence: r.u64(), presentedTime: r.f64())
        case .layerChange:
            let l = r.u32(), c = LayerChange(rawValue: r.u8()) ?? .placed, p = r.placement()
            let n = Int(r.u16())
            var tiles: [(UInt32, UInt32)] = []
            for _ in 0..<n { tiles.append((r.u32(), r.u32())) }
            return .layerChange(layer: l, change: c, placement: p, tiles: tiles)
        case .alias:
            return .alias(live: r.u64(), stroke: r.u64())
        case .camera:
            var c = r.camera()
            let g = Gesture(rawValue: r.u8()) ?? .none
            if r.o + 9 <= r.b.count {
                let x = r.f32(), y = r.f32()
                c.pinch = CGPoint(x: x, y: y)
                c.touches = Int(r.u8())
            }
            return .camera(c, gesture: g)
        case .commit:
            return .commit
        case .strokeInfo:
            return .strokeInfo(id: r.u64(), page: r.u64(), bounds: r.rect())
        case .gpu:
            return .gpu(layer: r.u32(), content: r.u64(), start: r.f64(), end: r.f64(), input: flags & 1 != 0)
        case .touch:
            let page = r.u64(), z = r.f32(), phase = r.u8(), type = r.u8(), kind = r.u8(), mode = r.u8(), id = r.u32()
            let t = r.f64(), x = r.f64(), y = r.f64()
            let force = r.f32(), alt = r.f32(), az = r.f32(), roll = r.f32(), mr = r.f32(), rt = r.f32()
            let est = Int32(bitPattern: r.u32()), ex = r.u8(), pr = r.u8()
            return .touch(.init(page: page, pageScale: z, phase: phase, type: type, kind: kind, engine: mode == 1, touch: id,
                                t: t, x: x, y: y, force: force, altitude: alt, azimuth: az, roll: roll, majorRadius: mr,
                                radiusTolerance: rt, estimationIndex: est, expects: ex, props: pr))
        case .hover:
            let page = r.u64(); _ = r.f32(); _ = r.u8()
            let x = r.f32(), y = r.f32(), z = r.f32()
            return .hover(page: page, x: x, y: y, z: z)
        case .frameTiming:
            let v = (0..<8).map { _ in r.f32() }
            return .frameTiming(v, lowLatency: r.u8() == 1)
        case .wetState:
            let serial = r.u64(), frame = r.rect(), pos = CGPoint(x: r.f32(), y: r.f32())
            let st = (0..<6).map { _ in r.f32() }
            let cs = r.f32(), lw = r.f32(), chunks = Int(r.u16()), tail = Int(r.u16())
            let cb = r.rect(), tb = r.rect(), strokes = Int(r.u16()), vis = r.rect(), scale = r.f32()
            let lt = (0..<6).map { _ in r.f32() }
            let wo = CGPoint(x: r.f32(), y: r.f32())
            return .wetState(.init(serial: serial, viewFrame: frame, rootPosition: pos, sublayerTransform: st, contentsScale: cs,
                                   lineWidth: lw, chunks: chunks, tail: tail, chunkBounds: cb, tailBounds: tb, strokes: strokes,
                                   visible: vis, scale: scale, layerTransform: lt, windowOrigin: wo))
        case .event:
            let n = Int(r.u16())
            let d = r.bytes(n)
            let obj = (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            return .event(name: obj["event"] as? String ?? "unparsed", json: d)
        }
    }
}

/// Writes ring records like the app does (tests, synthetic ledgers).
public struct FieldEncoder {
    public private(set) var data = Data()
    public init() {}

    private struct W {
        var d = Data()
        mutating func u8(_ v: UInt8) { d.append(v) }
        mutating func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        mutating func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        mutating func u64(_ v: UInt64) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        mutating func f32(_ v: Double) { u32(Float(v).bitPattern) }
        mutating func f64(_ v: Double) { u64(v.bitPattern) }
        mutating func rect(_ r: CGRect) {
            if r.isNull { f32(.nan); f32(.nan); f32(0); f32(0) } else { f32(r.minX); f32(r.minY); f32(r.width); f32(r.height) }
        }
        mutating func camera(_ c: Camera) { u64(c.page); rect(c.visible); f32(c.scale) }
        mutating func placement(_ p: Placement) { rect(p.pageRect); f32(p.pixelsPerPoint); for v in p.transform { f32(v) } }
    }

    private mutating func put(_ kind: FieldKind, flags: UInt8 = 0, time: Double, _ body: (inout W) -> Void) {
        var w = W()
        body(&w)
        var h = W()
        h.u8(kind.rawValue); h.u8(flags); h.u16(UInt16(w.d.count)); h.f64(time)
        data.append(h.d); data.append(w.d)
    }

    public mutating func layer(_ id: UInt32, _ kind: LayerKind, page: UInt64, name: String = "", time: Double) {
        put(.layerInfo, time: time) { w in
            w.u32(id); w.u8(kind.rawValue); w.u64(page)
            let b = Array(name.utf8.prefix(255)); w.u8(UInt8(b.count)); w.d.append(contentsOf: b)
        }
    }

    public mutating func present(_ layer: UInt32, seq: UInt64, content: UInt64, strokes: [UInt64], camera: Camera,
                                 placement: Placement, flags: PresentFlags = [], time: Double) {
        put(.present, flags: flags.rawValue, time: time) { w in
            w.u32(layer); w.u64(seq); w.u64(content); w.camera(camera); w.placement(placement)
            w.u16(UInt16(strokes.count)); for s in strokes { w.u64(s) }
        }
    }

    public mutating func presented(_ layer: UInt32, seq: UInt64, at t: Double, time: Double) {
        put(.presented, time: time) { w in w.u32(layer); w.u64(seq); w.f64(t) }
    }

    public mutating func change(_ layer: UInt32, _ c: LayerChange, placement: Placement = .none, time: Double) {
        put(.layerChange, time: time) { w in w.u32(layer); w.u8(c.rawValue); w.placement(placement); w.u16(0) }
    }

    public mutating func alias(live: UInt64, stroke: UInt64, time: Double) {
        put(.alias, time: time) { w in w.u64(live); w.u64(stroke) }
    }

    public mutating func camera(_ c: Camera, gesture: Gesture, time: Double) {
        put(.camera, time: time) { w in
            w.camera(c); w.u8(gesture.rawValue)
            if let p = c.pinch { w.f32(p.x); w.f32(p.y); w.u8(UInt8(min(max(c.touches, 0), 255))) }
        }
    }

    public mutating func commit(time: Double) { put(.commit, time: time) { _ in } }

    public mutating func strokeInfo(_ id: UInt64, page: UInt64, bounds: CGRect, time: Double) {
        put(.strokeInfo, time: time) { w in w.u64(id); w.u64(page); w.rect(bounds) }
    }

    public mutating func gpu(_ layer: UInt32, content: UInt64, start: Double, end: Double, input: Bool, time: Double) {
        put(.gpu, flags: input ? 1 : 0, time: time) { w in w.u32(layer); w.u64(content); w.f64(start); w.f64(end) }
    }

    public mutating func touch(_ t: FieldRecord.Touch, time: Double) {
        put(.touch, time: time) { w in
            w.u64(t.page); w.f32(t.pageScale); w.u8(t.phase); w.u8(t.type); w.u8(t.kind); w.u8(t.engine ? 1 : 0); w.u32(t.touch)
            w.f64(t.t); w.f64(t.x); w.f64(t.y); w.f32(t.force); w.f32(t.altitude); w.f32(t.azimuth); w.f32(t.roll)
            w.f32(t.majorRadius); w.f32(t.radiusTolerance); w.u32(UInt32(bitPattern: t.estimationIndex)); w.u8(t.expects); w.u8(t.props)
        }
    }

    public mutating func frameTiming(_ v: [Double], lowLatency: Bool, time: Double) {
        put(.frameTiming, time: time) { w in for x in v.prefix(8) { w.f32(x) }; w.u8(lowLatency ? 1 : 0) }
    }

    public mutating func event(_ fields: [String: Any], time: Double) {
        let d = (try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])) ?? Data("{}".utf8)
        put(.event, time: time) { w in w.u16(UInt16(d.count)); w.d.append(d) }
    }

    /// A whole chunk file: magic, header, one LZFSE block.
    public func chunk(header: [String: Any]) -> Data {
        var out = FieldDecoder.magic
        let hj = (try? JSONSerialization.data(withJSONObject: header, options: [.sortedKeys])) ?? Data("{}".utf8)
        withUnsafeBytes(of: UInt32(hj.count).littleEndian) { out.append(contentsOf: $0) }
        out.append(hj)
        if let packed = try? (data as NSData).compressed(using: .lzfse) as Data {
            withUnsafeBytes(of: UInt32(packed.count).littleEndian) { out.append(contentsOf: $0) }
            withUnsafeBytes(of: UInt32(data.count).littleEndian) { out.append(contentsOf: $0) }
            out.append(packed)
        }
        return out
    }
}
