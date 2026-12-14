#if NIB_INK
import Foundation
import QuartzCore

/// Cheap on-device checks over the records the field stream drains (its queue, about once a second
/// while something happens, never on the main thread). Each finding is an `anomaly` event in the log
/// and, at most once per 30 s, a dump of the drawable ring (`InkDrawableRing.dump`).
///
/// Checks, judged at the ledger's commit marks (one main run loop turn):
/// - `gap`: a stroke left the wet surface while no finished layer of its page holds it.
/// - `double`: a stroke is on the wet surface and in a finished layer at once.
/// - `redundant`: a finished layer of a page presented the same strokes at the same place again.
/// - `layerWhileDrawing`: a layer was created while a finger or the Pencil was down.
/// - `idlePresent`: a present more than 5 s after the last touch or camera change.
/// - `neverShown`: a drawable whose presented handler said it never reached the screen (device).
/// The offline detectors (NibKit NibInkLab) do the full job; these only mark where to look.
nonisolated final class InkFieldMonitor: @unchecked Sendable {
    private struct LayerState {
        var kind: UInt8 = 0
        var page: UInt64 = 0
        var ids: Set<UInt64> = []
        var placement = [Float](repeating: 0, count: 11)
        var attached = true
    }

    private var layers: [UInt32: LayerState] = [:]
    private var alias: [UInt64: UInt64] = [:]
    private var down: Set<UInt32> = []
    private var lastInput: CFTimeInterval = 0
    private var replayDown = false
    private var lastDump: CFTimeInterval = -100
    private var lastByType: [String: CFTimeInterval] = [:]
    private var pendingLeaves: [(id: UInt64, page: UInt64)] = []
    private(set) var anomalies = 0

    func scan(_ data: Data, stream: InkFieldStream) {
        data.withUnsafeBytes { raw in
            var o = 0
            while o + 12 <= raw.count {
                let kind = raw[o]
                let len = Int(raw.loadUnaligned(fromByteOffset: o + 2, as: UInt16.self).littleEndian)
                let time = Double(bitPattern: raw.loadUnaligned(fromByteOffset: o + 4, as: UInt64.self).littleEndian)
                guard o + 12 + len <= raw.count else { break }
                let p = UnsafeRawBufferPointer(rebasing: raw[(o + 12)..<(o + 12 + len)])
                handle(kind, flags: raw[o + 1], time: time, p)
                o += 12 + len
            }
        }
    }

    @inline(__always) private func u32(_ p: UnsafeRawBufferPointer, _ o: Int) -> UInt32 { p.loadUnaligned(fromByteOffset: o, as: UInt32.self).littleEndian }
    @inline(__always) private func u64(_ p: UnsafeRawBufferPointer, _ o: Int) -> UInt64 { p.loadUnaligned(fromByteOffset: o, as: UInt64.self).littleEndian }
    @inline(__always) private func f32(_ p: UnsafeRawBufferPointer, _ o: Int) -> Float { Float(bitPattern: u32(p, o)) }

    private func resolve(_ id: UInt64) -> UInt64 { alias[id] ?? id }

    private func handle(_ kind: UInt8, flags: UInt8, time: Double, _ p: UnsafeRawBufferPointer) {
        switch kind {
        case InkFrameLedger.Kind.layerInfo.rawValue where p.count >= 13:
            layers[u32(p, 0), default: LayerState()].kind = p[4]
            layers[u32(p, 0)]?.page = u64(p, 5)
        case InkFrameLedger.Kind.present.rawValue where p.count >= 94:
            let layer = u32(p, 0)
            var st = layers[layer] ?? LayerState()
            // Payload: layer 4, seq 8, content 8, camera 28 (page 8 + 5 f32), placement 44, count 2, ids.
            let place = (0..<11).map { f32(p, 48 + 4 * $0) }
            let n = Int(p.loadUnaligned(fromByteOffset: 92, as: UInt16.self).littleEndian)
            var ids = Set<UInt64>()
            for i in 0..<n where 94 + 8 * i + 8 <= p.count { ids.insert(u64(p, 94 + 8 * i)) }
            if st.kind == InkFrameLedger.LayerKind.wet.rawValue {
                for id in st.ids where !ids.contains(id) { pendingLeaves.append((id, st.page)) }
            } else if st.kind == InkFrameLedger.LayerKind.finished.rawValue {
                // The same strokes at the same place as the page's last finished present: wasted work.
                let samePage = layers.first { $0.key != layer && $0.value.kind == st.kind && $0.value.page == st.page && $0.value.attached }
                let prev = st.ids.isEmpty && samePage != nil ? samePage!.value : st
                if !ids.isEmpty, prev.ids == ids, prev.placement == place, flags & InkFrameLedger.PresentFlags.full.rawValue != 0 {
                    report("redundant", time, ["layer": layer, "strokes": ids.count])
                }
            }
            if down.isEmpty, !replayDown, time - lastInput > 5, lastInput > 0 {
                report("idlePresent", time, ["layer": layer, "kind": Int(st.kind)])
            }
            st.ids = ids
            st.placement = place
            layers[layer] = st
        case InkFrameLedger.Kind.presented.rawValue where p.count >= 20:
            let t = Double(bitPattern: u64(p, 12))
            if t == 0 { report("neverShown", time, ["layer": u32(p, 0), "seq": u64(p, 4)]) }
        case InkFrameLedger.Kind.layerChange.rawValue where p.count >= 5:
            let layer = u32(p, 0), change = p[4]
            if change == InkFrameLedger.LayerChange.created.rawValue, !down.isEmpty {
                report("layerWhileDrawing", time, ["layer": layer])
            }
            if change == InkFrameLedger.LayerChange.removed.rawValue || change == InkFrameLedger.LayerChange.destroyed.rawValue {
                layers[layer]?.attached = false
                layers[layer]?.ids = []
            }
            if change == InkFrameLedger.LayerChange.added.rawValue { layers[layer]?.attached = true }
        case InkFrameLedger.Kind.alias.rawValue where p.count >= 16:
            alias[u64(p, 0)] = u64(p, 8)
            if alias.count > 4096 { alias.removeAll() }
        case InkFrameLedger.Kind.camera.rawValue:
            lastInput = time
        case InkFrameLedger.Kind.commit.rawValue:
            checkCommit(time)
        case InkFieldRecorder.Kind.event.rawValue:
            // Replayed strokes (DEBUG InkReplayDriver) have no touches, only began and ended events.
            let text = String(decoding: p, as: UTF8.self)
            if text.contains("\"event\":\"replay\"") {
                lastInput = time
                replayDown = text.contains("\"phase\":\"began\"")
            }
        case InkFieldRecorder.Kind.touch.rawValue where p.count >= 24:
            lastInput = time
            let phase = p[12], id = u32(p, 16)
            if phase == UInt8(truncatingIfNeeded: 0) { down.insert(id) }   // began
            if phase == 3 || phase == 4 { down.remove(id) }                 // ended, cancelled
        default:
            break
        }
    }

    private func checkCommit(_ time: Double) {
        let finished = layers.values.filter { $0.kind == InkFrameLedger.LayerKind.finished.rawValue && $0.attached }
        for (id, page) in pendingLeaves {
            let f = resolve(id)
            let held = finished.contains { $0.page == page && $0.ids.contains(f) }
            if !held { report("gap", time, ["stroke": String(f, radix: 16)]) }
        }
        pendingLeaves.removeAll(keepingCapacity: true)
        for w in layers.values where w.kind == InkFrameLedger.LayerKind.wet.rawValue {
            for id in w.ids {
                let f = resolve(id)
                if f != id, finished.contains(where: { $0.page == w.page && $0.ids.contains(f) }) {
                    report("double", time, ["stroke": String(f, radix: 16)])
                }
            }
        }
    }

    private func report(_ type: String, _ time: Double, _ fields: [String: Any]) {
        // At most one event per type per 10 s, one ring dump per 30 s.
        if let last = lastByType[type], time - last < 10 { return }
        lastByType[type] = time
        anomalies += 1
        var f = fields
        f["type"] = type
        f["at"] = time
        let dump = time - lastDump >= 30
        if dump {
            lastDump = time
            f["dump"] = InkDrawableRing.shared?.dump(reason: type) ?? ""
        }
        InkFieldRecorder.event("anomaly", f)
    }
}
#endif
