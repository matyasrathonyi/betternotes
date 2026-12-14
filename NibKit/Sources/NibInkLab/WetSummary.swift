import Foundation
import CoreGraphics

/// Per live stroke, what the wet layer looked like (from the field recorder's wetState records) against
/// the finished stroke it became (ledger strokeInfo): the instrument for "the live stroke is in the wrong
/// place, too thick, or only a sliding piece". Boxes and transforms only, no stroke points.
public enum WetSummary {
    public struct Row: Codable, Sendable {
        /// The live serial of the stroke.
        public var serial: UInt64
        public var finished: UInt64?
        public var frames: Int
        public var seconds: Double
        public var lineWidth: ClosedRange<Double>
        /// Sublayer transform scale (a) and the wet view's own scale (points per page point).
        public var sublayerScale: ClosedRange<Double>
        public var viewScale: Double
        public var contentsScale: Double
        public var cameraScale: Double?
        public var viewFrame: CGRect
        public var windowOrigin: CGPoint
        public var rootPosition: CGPoint
        public var layerTransform: [Double]
        public var maxChunks: Int
        public var maxTail: Int
        /// What the wet layer covered at its last frame (chunks plus tail, page points as recorded).
        public var liveBox: CGRect
        /// The finished stroke's page bounds.
        public var finishedBox: CGRect?
        /// Centre offset (points) and size ratio of liveBox against finishedBox.
        public var centreOffset: Double?
        public var sizeRatio: Double?
        /// Largest tail box width while no chunk was frozen yet (a sliding piece shows a narrow tail only).
        public var tailOnlyWidth: Double
    }

    public static func rows(_ r: InkRun) -> [Row] {
        var groups: [UInt64: [(Double, FieldRecord.WetState)]] = [:]
        var order: [UInt64] = []
        var cameraAt: [UInt64: Camera] = [:]
        var lastCamera: Camera?
        var liveOf: [UInt64: UInt64] = [:]
        for rec in r.records {
            switch rec.record {
            case .camera(let c, _):
                lastCamera = c
            case .wetState(let w) where w.serial != 0:
                // `serial` is the frame's content id; the live stroke is the live serial its present shows.
                guard let key = liveOf[w.serial] else { continue }
                if groups[key] == nil { order.append(key); cameraAt[key] = lastCamera }
                groups[key, default: []].append((rec.time, w))
            case .present(let p):
                if let live = p.strokes.last(where: LedgerIDs.isLive) { liveOf[p.content] = live }
            default: break
            }
        }
        var out: [Row] = []
        for s in order {
            guard let g = groups[s], let first = g.first, let last = g.last else { continue }
            let widths = g.map { $0.1.lineWidth }
            let scales = g.map { $0.1.sublayerTransform.first ?? 1 }
            var tailOnly = 0.0
            for (_, w) in g where w.chunks == 0 && !w.tailBounds.isNull { tailOnly = max(tailOnly, w.tailBounds.width) }
            var live = CGRect.null
            for (_, w) in g.suffix(1) {
                if !w.chunkBounds.isNull, !w.chunkBounds.isEmpty || w.chunks > 0 { live = live.union(w.chunkBounds) }
                if !w.tailBounds.isNull { live = live.union(w.tailBounds) }
            }
            // The largest coverage seen (the last frame may already be empty after the lift).
            for (_, w) in g {
                var b = CGRect.null
                if w.chunks > 0, !w.chunkBounds.isNull { b = b.union(w.chunkBounds) }
                if !w.tailBounds.isNull { b = b.union(w.tailBounds) }
                if !b.isNull, live.isNull || b.width * b.height > live.width * live.height { live = b }
            }
            let fin = r.alias[s]
            let fb = fin.flatMap { r.strokeBounds[$0]?.bounds }
            var off: Double?, ratio: Double?
            if let fb, !live.isNull, fb.width + fb.height > 0 {
                off = hypot(live.midX - fb.midX, live.midY - fb.midY)
                ratio = (live.width + live.height) / (fb.width + fb.height)
            }
            out.append(Row(serial: s, finished: fin, frames: g.count, seconds: last.0 - first.0,
                           lineWidth: (widths.min() ?? 0)...(widths.max() ?? 0),
                           sublayerScale: (scales.min() ?? 1)...(scales.max() ?? 1),
                           viewScale: last.1.scale, contentsScale: last.1.contentsScale,
                           cameraScale: cameraAt[s]?.scale, viewFrame: last.1.viewFrame,
                           windowOrigin: last.1.windowOrigin, rootPosition: last.1.rootPosition,
                           layerTransform: last.1.layerTransform, maxChunks: g.map { $0.1.chunks }.max() ?? 0,
                           maxTail: g.map { $0.1.tail }.max() ?? 0, liveBox: live, finishedBox: fb,
                           centreOffset: off, sizeRatio: ratio, tailOnlyWidth: tailOnly))
        }
        return out
    }

    public static func markdown(_ rows: [Row]) -> String {
        func f(_ v: Double) -> String { String(format: "%.2f", v) }
        func r(_ b: CGRect) -> String { b.isNull ? "-" : "\(f(b.minX)),\(f(b.minY)) \(f(b.width))x\(f(b.height))" }
        var s = "| Live | Frames | s | Line width | Sublayer a | View scale | Contents scale | Camera scale | View frame | Window origin | Root pos | Layer transform | Chunks | Tail | Tail-only width | Live box | Finished box | Centre off (pt) | Size ratio |\n"
        s += "|" + String(repeating: "---|", count: 19) + "\n"
        for x in rows {
            s += "| \(x.serial) | \(x.frames) | \(f(x.seconds)) | \(f(x.lineWidth.lowerBound))-\(f(x.lineWidth.upperBound)) | "
            s += "\(f(x.sublayerScale.lowerBound))-\(f(x.sublayerScale.upperBound)) | \(f(x.viewScale)) | \(f(x.contentsScale)) | "
            s += "\(x.cameraScale.map(f) ?? "-") | \(r(x.viewFrame)) | \(f(x.windowOrigin.x)),\(f(x.windowOrigin.y)) | "
            s += "\(f(x.rootPosition.x)),\(f(x.rootPosition.y)) | \(x.layerTransform.map(f).joined(separator: " ")) | "
            s += "\(x.maxChunks) | \(x.maxTail) | \(f(x.tailOnlyWidth)) | \(r(x.liveBox)) | \(x.finishedBox.map(r) ?? "-") | "
            s += "\(x.centreOffset.map(f) ?? "-") | \(x.sizeRatio.map(f) ?? "-") |\n"
        }
        return s
    }
}
