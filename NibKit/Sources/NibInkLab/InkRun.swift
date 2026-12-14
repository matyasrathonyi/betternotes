import Foundation
import CoreGraphics
import NibStroke

/// One app launch's evidence: the ledger and field records of its chunks (oldest first), the frame
/// dumps written next to them, and what can be derived (aliases, stroke bounds, rebuilt strokes).
public final class InkRun {
    public let label: String
    public var header: [String: String]
    public var records: [TimedRecord]
    public var frames: FrameSet?
    /// Live serial to finished stroke id.
    public private(set) var alias: [UInt64: UInt64] = [:]
    public private(set) var layers: [UInt32: (kind: LayerKind, page: UInt64, name: String)] = [:]
    public private(set) var strokeBounds: [UInt64: (page: UInt64, bounds: CGRect)] = [:]
    /// (layer, content) to the present that showed it.
    public private(set) var presents: [Key: FieldRecord.Present] = [:]
    public private(set) var presentedTimes: [Key: Double] = [:]
    /// (layer, content) to when the GPU ran that frame (start, end; seconds, the device's media clock).
    public private(set) var gpuTimes: [Key: GPUSpan] = [:]

    public struct GPUSpan: Sendable, Equatable {
        public var start: Double
        public var end: Double
        /// A frame drawn for a live stroke.
        public var input: Bool
        public var milliseconds: Double { (end - start) * 1000 }
        public init(start: Double, end: Double, input: Bool) { self.start = start; self.end = end; self.input = input }
    }
    public var screenScale: Double
    public var maxFPS: Double

    public struct Key: Hashable, Sendable {
        public var layer: UInt32
        public var value: UInt64
        public init(layer: UInt32, value: UInt64) { self.layer = layer; self.value = value }
    }

    public init(label: String, chunks: [FieldChunk], frames: FrameSet? = nil) {
        self.label = label
        header = chunks.first?.header ?? [:]
        records = chunks.flatMap(\.records)
        self.frames = frames
        screenScale = 2
        maxFPS = 60
        if let h = chunks.first?.headerJSON, let obj = try? JSONSerialization.jsonObject(with: h) as? [String: Any],
           let s = obj["screen"] as? [String: Any] {
            screenScale = (s["scale"] as? Double) ?? 2
            maxFPS = (s["maxFPS"] as? Double) ?? Double((s["maxFPS"] as? Int) ?? 60)
        }
        index()
    }

    private func index() {
        var seqByContent: [Key: UInt64] = [:]
        for r in records {
            switch r.record {
            case .alias(let live, let stroke): alias[live] = stroke
            case .layerInfo(let l, let k, let p, let n): layers[l] = (k, p, n)
            case .strokeInfo(let id, let page, let b): strokeBounds[id] = (page, b)
            case .present(let p):
                presents[Key(layer: p.layer, value: p.content)] = p
                seqByContent[Key(layer: p.layer, value: p.sequence)] = p.content
            case .presented(let l, let seq, let t):
                if let c = seqByContent[Key(layer: l, value: seq)] { presentedTimes[Key(layer: l, value: c)] = t }
            case .gpu(let l, let c, let a, let b, let input):
                // Zeros: Metal had no times for the buffer (an error or the simulator).
                if b > a, a > 0 { gpuTimes[Key(layer: l, value: c)] = GPUSpan(start: a, end: b, input: input) }
            default: break
            }
        }
    }

    public func resolve(_ id: UInt64) -> UInt64 { alias[id] ?? id }
    public func kind(_ layer: UInt32) -> LayerKind { layers[layer]?.kind ?? .other }

    // MARK: Generic layer facts (no layer classes: the old wet and finished paths and any new surface)

    /// A layer that shows ink: everything except the ledger's clock sentinel and PencilKit's own layers.
    /// A new layer kind needs no change here.
    public func isInk(_ layer: UInt32) -> Bool {
        let k = kind(layer)
        return k != .clock && k != .pencilKit
    }

    /// Layers that announced themselves with `.created` start detached and attach at `.added` or
    /// `.shown`; layers that never announce (the old wet surface) are attached from their first present.
    public private(set) lazy var announcedLayers: Set<UInt32> = {
        var out = Set<UInt32>()
        for r in records { if case .layerChange(let l, .created, _, _) = r.record { out.insert(l) } }
        return out
    }()

    /// Layers that ever showed a finished stroke (a non-live id): the persistent ink of a page.
    public private(set) lazy var finishedContentLayers: Set<UInt32> = {
        var out = Set<UInt32>()
        for r in records {
            if case .present(let p) = r.record, isInk(p.layer), p.strokes.contains(where: { !LedgerIDs.isLive($0) }) { out.insert(p.layer) }
        }
        return out
    }()

    /// Whether a present shows a stroke that is still being drawn (a live serial).
    public func showsLive(_ p: FieldRecord.Present) -> Bool { p.strokes.contains(where: LedgerIDs.isLive) }

    public var injectedDefect: String? { header["injectedDefect"] }

    /// The live stroke path: the last `fact` event for it, else the chunk header's.
    public var livePath: String {
        var v = header["livePath"] ?? "unknown"
        for r in records {
            if case .event(let name, _) = r.record, name == "fact", r.record.json["key"] as? String == "livePath",
               let x = r.record.json["value"] as? String { v = x }
        }
        return v
    }
    public var isSimulator: Bool { (header["device"] ?? "").contains("simulator") }

    // MARK: Commit timeline

    /// What every layer shows after a main run loop turn (a ledger commit mark).
    public struct LayerState: Sendable {
        public var kind: LayerKind
        public var page: UInt64
        public var ids: [UInt64] = []
        /// The ids as presented (live serials not resolved).
        public var rawIDs: [UInt64] = []
        public var placement: Placement = .none
        public var camera: Camera?
        public var content: UInt64 = 0
        public var attached: Bool
        public var lastPresent: Double = 0
    }

    public struct Commit {
        public var time: Double
        public var index: Int
        /// Presents written in this turn, in order.
        public var presents: [FieldRecord.Present]
        public var changes: [(UInt32, LayerChange)]
    }

    /// Walks the records, calling `body` at every commit mark with the layers' states after it.
    public func walk(_ body: (Commit, [UInt32: LayerState], [UInt64: Camera]) -> Void) {
        var state: [UInt32: LayerState] = [:]
        var cameras: [UInt64: Camera] = [:]
        var turn: [FieldRecord.Present] = []
        var changes: [(UInt32, LayerChange)] = []
        var n = 0
        func ensure(_ l: UInt32) {
            if state[l] == nil {
                let info = layers[l]
                let k = info?.kind ?? .other
                // Wet surfaces are in the tree from the start; areas from their `added`.
                state[l] = LayerState(kind: k, page: info?.page ?? 0, attached: !announcedLayers.contains(l))
            }
        }
        for r in records {
            switch r.record {
            case .present(let p):
                ensure(p.layer)
                state[p.layer]!.ids = p.strokes.map(resolve)
                state[p.layer]!.rawIDs = p.strokes
                state[p.layer]!.placement = p.placement
                state[p.layer]!.content = p.content
                state[p.layer]!.lastPresent = r.time
                if p.camera.page != 0 { state[p.layer]!.page = p.camera.page }
                if p.camera.scale > 0 { state[p.layer]!.camera = p.camera }
                turn.append(p)
            case .layerChange(let l, let c, let place, _):
                ensure(l)
                switch c {
                case .added, .shown: state[l]!.attached = true
                case .removed, .hidden, .destroyed: state[l]!.attached = false
                case .placed, .created: break
                }
                if c == .placed || c == .added, !place.pageRect.isNull { state[l]!.placement = place }
                changes.append((l, c))
            case .camera(let c, _):
                cameras[c.page] = c
            case .commit:
                body(Commit(time: r.time, index: n, presents: turn, changes: changes), state, cameras)
                n += 1
                turn.removeAll(keepingCapacity: true)
                changes.removeAll(keepingCapacity: true)
            default: break
            }
        }
    }

    // MARK: Input

    public struct Stroke {
        public var touch: UInt32
        public var engine: Bool
        public var page: UInt64
        public var began: Double
        public var ended: Double
        public var recording: InkRecording.Stroke
        public var rebuilt: EngineStroke?
        public var id: UInt64?
    }

    /// The strokes the touches drew, rebuilt through the engine's StrokeBuilder with the style the tool
    /// events logged (engine strokes), so `id` is the frame ledger's stroke id when the rebuild matches.
    public lazy var strokes: [Stroke] = rebuildStrokes()

    private func rebuildStrokes() -> [Stroke] {
        var style: [String: Any]?
        var open: [UInt32: Stroke] = [:]
        var done: [Stroke] = []
        let phases = ["began", "moved", "stationary", "ended", "cancelled"]
        let types = ["direct", "indirect", "pencil", "indirectPointer"]
        for r in records {
            if case .event(let name, _) = r.record, name == "tool" {
                style = r.record.json["engineStyle"] as? [String: Any]
                continue
            }
            guard case .touch(let t) = r.record else { continue }
            if open[t.touch] == nil {
                guard t.phase == 0, t.kind == 0 else { continue }
                let rgba = (style?["rgba"] as? [Double]) ?? [0x1E / 255.0, 0x1B / 255.0, 0x1B / 255.0, 1]
                let s = InkRecording.Stroke(tool: t.engine ? ((style?["tool"] as? String) ?? "ballPen") : "pencilKit",
                                            width: (style?["width"] as? Double) ?? 1.36, rgba: rgba,
                                            stabilization: (style?["stabilization"] as? Double) ?? 0,
                                            touchType: Int(t.type) < types.count ? types[Int(t.type)] : "type\(t.type)",
                                            events: [], pageScale: t.pageScale)
                open[t.touch] = Stroke(touch: t.touch, engine: t.engine, page: t.page, began: t.t, ended: t.t, recording: s)
            }
            let kind: InkRecording.Event.Kind = t.kind == 1 ? .predicted : t.kind == 2 ? .update : .sample
            let phase = Int(t.phase) < phases.count ? phases[Int(t.phase)] : "moved"
            let pencil = t.type == 2
            let est: Int? = t.estimationIndex >= 0 && (t.kind == 2 || t.expects != 0) ? Int(t.estimationIndex) : nil
            open[t.touch]!.recording.events.append(.init(
                kind: kind, phase: phase, handledAt: r.time, t: t.t, x: t.x, y: t.y,
                force: t.force, altitude: pencil ? t.altitude : .pi / 2, azimuth: pencil ? t.azimuth : 0,
                estimationIndex: est, roll: pencil ? t.roll : nil, majorRadius: t.majorRadius, radiusTolerance: t.radiusTolerance))
            open[t.touch]!.ended = t.t
            if t.kind == 0, t.phase == 3 || t.phase == 4 {
                var s = open.removeValue(forKey: t.touch)!
                if s.engine, t.phase == 3 {
                    let st = StrokeStyle(tool: EngineTool(name: s.recording.tool) ?? .ballPen,
                                         color: InkColor(r: s.recording.rgba[0], g: s.recording.rgba[1], b: s.recording.rgba[2],
                                                         a: s.recording.rgba[3]),
                                         width: s.recording.width, stabilization: s.recording.stabilization)
                    s.rebuilt = InkReplayer.replay(s.recording, style: st).stroke
                    s.id = s.rebuilt.map(LedgerIDs.strokeID)
                }
                done.append(s)
            }
        }
        return done
    }

    /// Rebuilt strokes by ledger id (those whose rebuild matched a stroke the ledger saw).
    public lazy var rebuiltByID: [UInt64: EngineStroke] = {
        var m: [UInt64: EngineStroke] = [:]
        for s in strokes { if let id = s.id, let e = s.rebuilt { m[id] = e } }
        return m
    }()

    /// Whether the run has glass times: a device run whose drawables' presented handlers reported a time
    /// (a simulator run has none, or only zeros).
    public var hasGlassTimes: Bool { presentedTimes.values.contains { $0 > 0 } }

    /// GPU milliseconds of each present that has GPU times (`input`: only frames drawn for a live stroke, or
    /// only the others; nil: all), in record order.
    public func gpuMilliseconds(input: Bool? = nil) -> [Double] {
        records.compactMap { r -> Double? in
            guard case .present(let p) = r.record, let g = gpuTimes[Key(layer: p.layer, value: p.content)] else { return nil }
            if let input, g.input != input { return nil }
            return g.milliseconds
        }
    }

    /// Seconds a `layout` camera record may follow real input and still count as caused by it (a scroll
    /// settling back from the page edge or a zoom bounce is labelled layout). INFERENCE: UIScrollView's
    /// bounce takes about 0.5 s; in iPad runs every layout move came within 10 ms of a
    /// touch or a gesture camera record, except the one at launch.
    public static let layoutFollowSeconds = 1.0

    /// Real input: touch records, camera records of a gesture (scroll, pinch, zoom animation, bake) and
    /// replay marks.
    public lazy var realInputTimes: [Double] = records.compactMap { r -> Double? in
        switch r.record {
        case .touch: return r.time
        case .camera(_, let g) where g != .layout && g != .none: return r.time
        case .event(let name, _) where name == "replay": return r.time
        default: return nil
        }
    }

    /// Input activity, sorted: real input, plus `layout` camera records that move the camera within
    /// `layoutFollowSeconds` of real input (caused by the gesture). A layout move with no gesture before it
    /// (a layout loop, a camera that keeps changing on its own) is not input, however often it moves.
    public lazy var inputTimes: [Double] = {
        var last: [UInt64: Camera] = [:]
        var lastReal = -1e9
        return records.compactMap { r -> Double? in
            switch r.record {
            case .touch: lastReal = r.time; return r.time
            case .camera(let c, let g):
                defer { last[c.page] = c }
                if g != .layout && g != .none { lastReal = r.time; return r.time }
                return last[c.page] != c && r.time - lastReal <= Self.layoutFollowSeconds ? r.time : nil
            case .event(let name, _) where name == "replay": lastReal = r.time; return r.time
            default: return nil
            }
        }
    }()

    /// Intervals during which a finger or the Pencil was down.
    public lazy var downIntervals: [ClosedRange<Double>] = {
        var down: [UInt32: Double] = [:]
        var out: [ClosedRange<Double>] = []
        var replayDown: Double?
        for r in records {
            // Replayed strokes (InkReplayDriver) have no touches, only began and ended marks.
            if case .event(let name, _) = r.record, name == "replay" {
                let phase = r.record.json["phase"] as? String
                if phase == "began" { replayDown = r.time }
                if phase != "began", let s = replayDown { out.append(s...r.time); replayDown = nil }
                continue
            }
            guard case .touch(let t) = r.record, t.kind == 0 else { continue }
            if t.phase == 0 { down[t.touch] = r.time }
            if t.phase == 3 || t.phase == 4, let s = down.removeValue(forKey: t.touch) { out.append(s...r.time) }
        }
        return out.sorted { $0.lowerBound < $1.lowerBound }
    }()

    /// Exports the touches as a nib.inkrec recording (InkReplayDriver and host tests replay it).
    public func recording() -> InkRecording {
        InkRecording(device: "\(header["device"] ?? "?"), \(header["os"] ?? "?"), build \(header["build"] ?? "?")",
                     pageScale: strokes.last?.recording.pageScale ?? 1, strokes: strokes.map(\.recording))
    }
}

/// The app's stroke fingerprint (InkFrameLedger.strokeID), the same arithmetic.
public enum LedgerIDs {
    public static func strokeID(_ s: EngineStroke) -> UInt64 {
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

    /// A live serial (a stroke still being drawn; aliased to its finished id at the lift): top bit clear.
    public static func isLive(_ id: UInt64) -> Bool { id != 0 && id & (1 << 63) == 0 }

    public static func pageKey(_ id: String) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in id.utf8 { h = (h ^ UInt64(b)) &* 0x0000_0100_0000_01b3 }
        return h
    }
}
