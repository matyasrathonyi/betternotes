import Foundation

/// Honest latency attribution for a run report.
///
/// The on-device probe tags every Metal layer that is not Nib's as `pencilkit`. In one session
/// a second, unidentified Metal layer drew one drawable per frame during engine strokes, and those frames
/// were pooled into the PencilKit line (p50 18.28 ms instead of PencilKit's real 10.17 ms). Here each
/// stroke has an owner (who drew it: the engine or PencilKit), and frames are attributed by owner:
///
/// - `pencilkit`: frames tagged `pencilkit` in PencilKit strokes only.
/// - `engine`: the engine's exact newest-touch frames in engine strokes.
/// - `engine-probe`: the probe's frames of Nib's own Metal layers (sentinel, finished ink) in engine strokes.
/// - `other-metal`: frames tagged `pencilkit` inside engine strokes (some other Metal layer; not PencilKit
///   drawing the stroke, since PencilKit's drawing gesture is off while the engine draws).
///
/// The owner comes from the report (`owner`, in newer reports). Older reports without it
/// infer it: a stroke with any `engine` frames is an engine stroke.
public enum InkLatencyAttribution {
    public struct SourceFrames: Codable, Sendable {
        public var source: String
        public var frames: [InkMetrics.LatencyFrame]
        public init(source: String, frames: [InkMetrics.LatencyFrame]) { self.source = source; self.frames = frames }
    }

    /// The parts of a run report stroke this needs (decodes InkRunReport's JSON; other members ignored).
    public struct StrokeInput: Codable, Sendable {
        public var stroke: Int
        /// `engine` or `pencilkit`; nil in older reports.
        public var owner: String?
        public var sources: [SourceFrames]
        public init(stroke: Int, owner: String?, sources: [SourceFrames]) {
            self.stroke = stroke; self.owner = owner; self.sources = sources
        }

        /// The owner, or the inferred one for old reports.
        public var resolvedOwner: String {
            if let owner { return owner }
            return sources.contains { $0.source == "engine" && !$0.frames.isEmpty } ? "engine" : "pencilkit"
        }
    }

    /// The report's top level, as far as attribution needs it.
    public struct ReportInput: Codable, Sendable {
        public var strokes: [StrokeInput]
    }

    /// Latency buckets of the 120 Hz display with 240 Hz Pencil samples: values cluster about 4.17 ms
    /// apart. Upper edges in ms; the last bucket is open.
    public static let bucketEdges: [Double] = [12.5, 16.67, 20.83, 25.0, 29.17]
    public static let bucketLabels = ["~10", "~14", "~18", "~22.5", "~27", ">29"]

    public struct Line: Codable, Sendable, Equatable {
        public var source: String
        /// Percentiles interpolated between ranks (the analysis scripts' method).
        public var latency: InkMetrics.Distribution
        /// Share of frames per bucket (`bucketLabels`), 0 to 1.
        public var buckets: [Double]
        public var strokes: Int

        public var description: String {
            let shares = zip(InkLatencyAttribution.bucketLabels, buckets)
                .map { String(format: "%@ %.1f%%", $0.0, $0.1 * 100) }.joined(separator: ", ")
            return "\(source) \(latency.description) | strokes \(strokes) | \(shares)"
        }
    }

    /// The attributed source of `source` frames in a stroke owned by `owner` (nil: not counted).
    public static func attributed(source: String, owner: String) -> String? {
        switch (source, owner) {
        case ("pencilkit", "pencilkit"): "pencilkit"
        case ("pencilkit", _): "other-metal"
        case ("engine", "engine"), ("engine-probe", "engine"): source
        case ("engine-probe", _): "engine-probe-in-pencilkit"
        default: nil
        }
    }

    public static func buckets(_ values: [Double]) -> [Double] {
        var counts = [Int](repeating: 0, count: bucketLabels.count)
        for v in values {
            let i = bucketEdges.firstIndex { v < $0 } ?? bucketEdges.count
            counts[i] += 1
        }
        let n = Double(max(values.count, 1))
        return counts.map { Double($0) / n }
    }

    /// One line per attributed source, sorted by name.
    public static func lines(_ strokes: [StrokeInput]) -> [Line] {
        var values: [String: [Double]] = [:]
        var strokeCounts: [String: Int] = [:]
        for s in strokes {
            let owner = s.resolvedOwner
            for src in s.sources {
                guard let key = attributed(source: src.source, owner: owner), !src.frames.isEmpty else { continue }
                values[key, default: []] += src.frames.map(\.ms)
                strokeCounts[key, default: 0] += 1
            }
        }
        return values.keys.sorted().map { k in
            Line(source: k, latency: InkMetrics.Distribution(values[k] ?? [], interpolated: true), buckets: buckets(values[k] ?? []),
                 strokes: strokeCounts[k] ?? 0)
        }
    }

    /// Re-summarises a run report JSON (any version) with the attribution above.
    public static func lines(reportJSON data: Data) throws -> [Line] {
        try lines(JSONDecoder().decode(ReportInput.self, from: data).strokes)
    }
}
