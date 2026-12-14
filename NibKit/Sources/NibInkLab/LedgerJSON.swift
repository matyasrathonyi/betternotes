import Foundation
import CoreGraphics

/// One JSON object per record (`nib-ink-check decode` writes ledger.jsonl), for scripts and people.
public enum LedgerJSON {
    static func rect(_ r: CGRect) -> Any { r.isNull ? NSNull() : [r.minX, r.minY, r.width, r.height] }
    static func cam(_ c: Camera) -> [String: Any] { ["page": String(c.page, radix: 16), "visible": rect(c.visible), "scale": c.scale] }
    static func place(_ p: Placement) -> [String: Any] { ["rect": rect(p.pageRect), "ppp": p.pixelsPerPoint, "transform": p.transform] }
    static func hex(_ v: UInt64) -> String { String(v, radix: 16) }

    public static func object(_ r: TimedRecord) -> [String: Any] {
        var o: [String: Any] = ["t": r.time]
        switch r.record {
        case .layerInfo(let l, let k, let p, let n): o["k"] = "layer"; o["layer"] = l; o["kind"] = "\(k)"; o["page"] = hex(p); o["name"] = n
        case .present(let p):
            o["k"] = "present"; o["layer"] = p.layer; o["seq"] = p.sequence; o["content"] = p.content
            o["camera"] = cam(p.camera); o["placement"] = place(p.placement); o["strokes"] = p.strokes.map(hex); o["flags"] = p.flags.rawValue
        case .presented(let l, let s, let t): o["k"] = "presented"; o["layer"] = l; o["seq"] = s; o["presentedTime"] = t
        case .layerChange(let l, let c, let p, let tiles): o["k"] = "change"; o["layer"] = l; o["change"] = "\(c)"; o["placement"] = place(p); o["tiles"] = tiles.map { [$0.0, $0.1] }
        case .alias(let a, let b): o["k"] = "alias"; o["live"] = hex(a); o["stroke"] = hex(b)
        case .camera(let c, let g):
            o["k"] = "camera"; o["camera"] = cam(c); o["gesture"] = "\(g)"
            if let p = c.pinch { o["pinch"] = [p.x, p.y]; o["touches"] = c.touches }
        case .commit: o["k"] = "commit"
        case .strokeInfo(let id, let p, let b): o["k"] = "stroke"; o["id"] = hex(id); o["page"] = hex(p); o["bounds"] = rect(b)
        case .gpu(let l, let c, let a, let b, let input):
            o["k"] = "gpu"; o["input"] = input; o["layer"] = l; o["content"] = c; o["gpuStart"] = a; o["gpuEnd"] = b; o["gpuMs"] = (b - a) * 1000
        case .touch(let t):
            o["k"] = "touch"; o["touch"] = t.touch; o["phase"] = t.phase; o["type"] = t.type; o["sample"] = t.kind; o["engine"] = t.engine
            o["ts"] = t.t; o["x"] = t.x; o["y"] = t.y; o["force"] = t.force; o["altitude"] = t.altitude; o["azimuth"] = t.azimuth
            o["roll"] = t.roll; o["radius"] = t.majorRadius; o["est"] = t.estimationIndex; o["page"] = hex(t.page); o["zoom"] = t.pageScale
        case .hover(let p, let x, let y, let z): o["k"] = "hover"; o["page"] = hex(p); o["x"] = x; o["y"] = y; o["z"] = z
        case .frameTiming(let v, let low): o["k"] = "timing"; o["ms"] = v; o["lowLatency"] = low
        case .wetState(let w):
            o["k"] = "wet"; o["serial"] = w.serial; o["frame"] = rect(w.viewFrame); o["rootPosition"] = [w.rootPosition.x, w.rootPosition.y]
            o["sublayerTransform"] = w.sublayerTransform; o["contentsScale"] = w.contentsScale; o["lineWidth"] = w.lineWidth
            o["chunks"] = w.chunks; o["tail"] = w.tail; o["chunkBounds"] = rect(w.chunkBounds); o["tailBounds"] = rect(w.tailBounds)
            o["strokes"] = w.strokes; o["visible"] = rect(w.visible); o["scale"] = w.scale; o["layerTransform"] = w.layerTransform
            o["windowOrigin"] = [w.windowOrigin.x, w.windowOrigin.y]
        case .event(let name, _): o["k"] = "event"; o["event"] = name; o["fields"] = r.record.json
        case .unknown(let k): o["k"] = "unknown"; o["kind"] = k
        }
        return o
    }

    public static func line(_ r: TimedRecord) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: object(r), options: [.sortedKeys]) else { return "{}" }
        return String(decoding: d, as: UTF8.self)
    }
}
