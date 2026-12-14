#if NIB_INK
import UIKit
import NibStroke

/// The always-on field recorder: everything normal use shows about ink, written
/// into the same byte ring as the frame ledger (`InkFieldRing`) and from there, compressed, to disk
/// (`InkFieldStream`).
///
/// Records (kinds 16 and up, after the ledger's): every touch that reaches a page canvas in both ink
/// modes (coalesced, predicted, estimated-property updates; phase, type, force, altitude, azimuth,
/// roll, radius, timestamps, page and zoom), Pencil hover, the tool and its settings, the ink mode,
/// per-frame wet surface state and timings (touch to commit to present), and events (JSON): tool and
/// mode changes, memory, anomalies found by `InkFieldMonitor`, deletions, lifecycle.
///
/// Main thread cost per touch event: one record per sample, about 80 bytes, no allocation. Nothing
/// runs when nothing happens.
@MainActor final class InkFieldRecorder {
    static let shared: InkFieldRecorder? = InkFrameLedger.isEnabled ? InkFieldRecorder() : nil

    enum Kind: UInt8 {
        /// page u64, pageScale f32, phase u8, touchType u8, sample kind u8 (0 sample, 1 predicted,
        /// 2 update), mode u8 (0 PencilKit, 1 Nib ink), touch u32, t f64, x f64, y f64, force f32,
        /// altitude f32, azimuth f32, roll f32, majorRadius f32, radiusTolerance f32, estimation index
        /// i32 (-1 none), expects u8, props u8 (bits: force 1, altitude 2, azimuth 4, location 8, roll 16).
        case touch = 16
        /// page u64, pageScale f32, phase u8 (0 entered, 1 moved, 2 exited), x f32, y f32, zOffset f32,
        /// altitude f32, azimuth f32, roll f32.
        case hover = 17
        /// touchToDeliver, deliverToRender, renderToCommit, commitToPresent, presentMinusEstimate, total,
        /// commitMinusDeadline, renderAfterModel (f32 ms each), lowLatency u8.
        case frameTiming = 18
        /// The wet surface after a present: serial u64, view frame rect, root position (2 f32), root
        /// sublayer transform (6 f32), contents scale f32, line width f32, chunks u16, tail pieces u16,
        /// open chunk path bounds rect, tail path bounds rect, strokes u16, visible rect, scale f32,
        /// layer transform (6 f32), window position of the view's origin (2 f32).
        case wetState = 19
        /// u16 length + UTF-8 JSON object with "event".
        case event = 21
    }

    private var touchIDs: [ObjectIdentifier: UInt32] = [:]
    private var nextTouch: UInt32 = 1
    private var lastTool = ""

    private init() {}

    // MARK: Touches (PageCanvasView's passive TouchObserver: both ink modes)

    func touches(_ phase: UITouch.Phase, touch: UITouch, event: UIEvent?, canvas: any InkCanvasGeometry, page: UInt64, engine: Bool) {
        let t0 = InkInstrumentCost.begin()
        defer { InkInstrumentCost.end(t0) }
        let id = touchID(touch, phase: phase)
        if phase == .began, FieldPerf.watchesPenDown { FieldPerf.penDown(at: touch.timestamp, touchType: touch.type.rawValue) }
        let z = canvas.zoomScale > 0 ? canvas.zoomScale : 1
        let now = CACurrentMediaTime()
        let coalesced = event?.coalescedTouches(for: touch) ?? [touch]
        for c in coalesced { write(c, kind: 0, phase: phase, id: id, z: z, canvas: canvas, page: page, engine: engine, now: now) }
        if phase != .ended, phase != .cancelled, let future = event?.predictedTouches(for: touch) {
            for p in future { write(p, kind: 1, phase: phase, id: id, z: z, canvas: canvas, page: page, engine: engine, now: now) }
        }
        if phase == .ended || phase == .cancelled { touchIDs[ObjectIdentifier(touch)] = nil }
    }

    func updates(_ touches: Set<UITouch>, canvas: any InkCanvasGeometry, page: UInt64, engine: Bool) {
        let t0 = InkInstrumentCost.begin()
        defer { InkInstrumentCost.end(t0) }
        let z = canvas.zoomScale > 0 ? canvas.zoomScale : 1
        let now = CACurrentMediaTime()
        for t in touches {
            let id = touchIDs[ObjectIdentifier(t)] ?? 0
            write(t, kind: 2, phase: t.phase, id: id, z: z, canvas: canvas, page: page, engine: engine, now: now)
        }
    }

    private func touchID(_ t: UITouch, phase: UITouch.Phase) -> UInt32 {
        let key = ObjectIdentifier(t)
        if let id = touchIDs[key] { return id }
        let id = nextTouch
        nextTouch &+= 1
        touchIDs[key] = id
        return id
    }

    private func write(_ t: UITouch, kind: UInt8, phase: UITouch.Phase, id: UInt32, z: CGFloat, canvas: any InkCanvasGeometry,
                       page: UInt64, engine: Bool, now: CFTimeInterval) {
        let p = t.preciseLocation(in: canvas)
        let pencil = t.type == .pencil
        InkFieldRing.shared.write(raw: Kind.touch.rawValue, time: now) { w in
            w.u64(page); w.f32(z)
            w.u8(UInt8(truncatingIfNeeded: phase.rawValue)); w.u8(UInt8(truncatingIfNeeded: t.type.rawValue))
            w.u8(kind); w.u8(engine ? 1 : 0); w.u32(id)
            w.f64(t.timestamp); w.f64(Double(p.x / z)); w.f64(Double(p.y / z))
            w.f32(t.force); w.f32(pencil ? t.altitudeAngle : .pi / 2); w.f32(pencil ? t.azimuthAngle(in: canvas) : 0)
            w.f32(pencil ? t.rollAngle : 0); w.f32(t.majorRadius); w.f32(t.majorRadiusTolerance)
            w.u32(UInt32(bitPattern: Int32(t.estimationUpdateIndex?.int32Value ?? -1)))
            w.u8(Self.bits(t.estimatedPropertiesExpectingUpdates)); w.u8(kind == 2 ? Self.bits(t.estimatedProperties) : 0)
        }
    }

    static func bits(_ p: UITouch.Properties) -> UInt8 {
        var b: UInt8 = 0
        if p.contains(.force) { b |= 1 }
        if p.contains(.altitude) { b |= 2 }
        if p.contains(.azimuth) { b |= 4 }
        if p.contains(.location) { b |= 8 }
        if p.contains(.roll) { b |= 16 }
        return b
    }

    func hover(_ g: UIHoverGestureRecognizer, canvas: any InkCanvasGeometry, page: UInt64) {
        let z = canvas.zoomScale > 0 ? canvas.zoomScale : 1
        let p = g.location(in: canvas)
        let phase: UInt8 = g.state == .began ? 0 : g.state == .changed ? 1 : 2
        InkFieldRing.shared.write(raw: Kind.hover.rawValue, time: CACurrentMediaTime()) { w in
            w.u64(page); w.f32(z); w.u8(phase); w.f32(p.x / z); w.f32(p.y / z); w.f32(g.zOffset)
            w.f32(g.altitudeAngle); w.f32(g.azimuthAngle(in: canvas)); w.f32(g.rollAngle)
        }
    }

    // MARK: Tool and mode

    /// The editor's tool after every change (`applyTools`): logged when it differs from the last one.
    func tool(name: String, penType: String, rgba: [Double], width: Double, stabilization: Double, engine: StrokeStyle?,
              fingerDraws: Bool) {
        let key = "\(name)|\(penType)|\(rgba)|\(width)|\(stabilization)|\(String(describing: engine))|\(fingerDraws)"
        guard key != lastTool else { return }
        lastTool = key
        var f: [String: Any] = ["tool": name, "rgba": rgba, "widthSlot": width,
                                "stabilization": stabilization, "inkMode": engine != nil ? "nib" : "none",
                                "engineAvailable": InkEngine.isAvailable,
                                // Pencil Only off: one finger draws (an earlier field log could not show it).
                                "fingerDraws": fingerDraws]
        if !penType.isEmpty { f["penType"] = penType }
        if let e = engine {
            // The engine's style exactly, so offline tools rebuild the same strokes from the touches.
            f["engineStyle"] = ["tool": e.tool.name, "rgba": [e.color.r, e.color.g, e.color.b, e.color.a],
                                "width": e.width, "stabilization": e.stabilization, "feel": e.feel != nil,
                                "dash": e.dash.map { "\($0)" } ?? "solid"]
        }
        Self.event("tool", f)
    }

    // MARK: Frames

    /// One frame of a view-backed ink layer (`InkInstrumentHooks.surfacePresented`).
    func surfaceFrame(_ v: any InkInstrumentedSurface, content: UInt64) {
        let t0 = InkInstrumentCost.begin()
        defer { InkInstrumentCost.end(t0) }
        let st = v.instrumentFrameState
        let t = st.sublayerTransform, lt = st.layerTransform
        InkFieldRing.shared.write(raw: Kind.wetState.rawValue, time: CACurrentMediaTime()) { w in
            w.u64(content); w.rect(st.viewFrame); w.f32(st.rootPosition.x); w.f32(st.rootPosition.y)
            w.f32(t.a); w.f32(t.b); w.f32(t.c); w.f32(t.d); w.f32(t.tx); w.f32(t.ty)
            w.f32(st.contentsScale); w.f32(st.lineWidth)
            w.u16(UInt16(clamping: st.chunks)); w.u16(UInt16(clamping: st.tail))
            w.rect(st.chunkBounds); w.rect(st.tailBounds); w.u16(UInt16(clamping: st.strokes))
            w.rect(st.visible); w.f32(st.scale)
            w.f32(lt.a); w.f32(lt.b); w.f32(lt.c); w.f32(lt.d); w.f32(lt.tx); w.f32(lt.ty)
            w.f32(st.windowOrigin.x); w.f32(st.windowOrigin.y)
        }
    }

    nonisolated static func frameTiming(_ s: InkFrameTiming.Step) {
        guard InkFrameLedger.isEnabled else { return }
        InkFieldRing.shared.write(raw: Kind.frameTiming.rawValue, time: CACurrentMediaTime()) { w in
            for v in [s.touchToDeliver, s.deliverToRender, s.renderToCommit, s.commitToPresent, s.presentMinusEstimate,
                      s.total, s.commitMinusDeadline, s.renderAfterModel] { w.f32(Float(v)) }
            w.u8(s.lowLatency ? 1 : 0)
        }
    }

    // MARK: Events

    /// A JSON event (rare things: tool changes, memory, anomalies, lifecycle). Any thread.
    nonisolated static func event(_ name: String, _ fields: [String: Any] = [:]) {
        guard InkFrameLedger.isEnabled else { return }
        var f = fields
        f["event"] = name
        guard let data = InkSafeJSON.data(f), let s = String(data: data, encoding: .utf8) else { return }
        InkFieldRing.shared.write(raw: Kind.event.rawValue, time: CACurrentMediaTime()) { w in w.string(s) }
    }

    /// Process memory now (MB), for events.
    /// (See `InkSafeJSON` below for why events never go to JSONSerialization directly.)
    nonisolated static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return r == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }
}

/// JSON for the field log that can never take the app down. JSONSerialization raises an Objective-C exception
/// (not a Swift error: `try?` does not catch it) for NaN or infinite numbers. Once an infinite
/// conversion centre-line error (a converted stroke with no engine points) aborted the app at every notebook
/// open, so it crashed at every launch. Non-finite numbers become the strings "nan", "inf" or "-inf", and
/// anything still invalid is dropped.
enum InkSafeJSON {
    nonisolated static func clean(_ v: Any) -> Any {
        switch v {
        case let d as Double: return d.isFinite ? d : (d.isNaN ? "nan" : (d > 0 ? "inf" : "-inf"))
        case let f as Float: return f.isFinite ? f : (f.isNaN ? "nan" : (f > 0 ? "inf" : "-inf"))
        case let c as CGFloat: return c.isFinite ? c : (c.isNaN ? "nan" : (c > 0 ? "inf" : "-inf"))
        case let m as [String: Any]: return m.mapValues { clean($0) }
        case let a as [Any]: return a.map { clean($0) }
        default: return v
        }
    }

    nonisolated static func data(_ object: [String: Any]) -> Data? {
        let c = clean(object)
        guard JSONSerialization.isValidJSONObject(c) else { return nil }
        return try? JSONSerialization.data(withJSONObject: c, options: [.sortedKeys])
    }
}
#endif
