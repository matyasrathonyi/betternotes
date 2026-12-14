import Foundation
import CoreGraphics

/// The ink measurement harness: the parts of "feel" a machine can measure, from recorded or synthetic input.
///
/// Two kinds of numbers:
/// - Latency analysis of on-device frames (touch timestamp to `presentedTime`), per stroke, with the
///   climb within a stroke that engine 1 showed (19 ms at the start, 47 ms in the second half): first
///   half against second half and a least-squares slope.
/// - Model-level feel proxies from a replay through `StrokeBuilder` (no UIKit, deterministic): UIKit's
///   prediction error against the samples that arrived later, how far the drawn tip strays from the
///   final line and runs ahead of the nib, the jump at pen lift, the width change late force updates
///   cause, and the width-vs-force curve.
///
/// Page points throughout; `mm` values assume 100% page zoom (1 pt = 25.4 / 72 mm on paper).
public enum InkMetrics {
    public static let millimetresPerPoint = 25.4 / 72

    // MARK: Distributions

    /// Nearest-rank percentile of sorted values (0 for none).
    public static func percentile(_ sorted: [Double], _ p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let rank = Int((p * Double(sorted.count)).rounded(.up)) - 1
        return sorted[min(max(rank, 0), sorted.count - 1)]
    }

    /// Linear interpolation between closest ranks (numpy's default) of sorted values (0 for none).
    public static func interpolatedPercentile(_ sorted: [Double], _ p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let k = Double(sorted.count - 1) * p
        let f = Int(k.rounded(.down)), c = min(f + 1, sorted.count - 1)
        return sorted[f] + (sorted[c] - sorted[f]) * (k - Double(f))
    }

    public struct Distribution: Codable, Sendable, Equatable, CustomStringConvertible {
        public var n: Int
        public var p50: Double
        public var p90: Double
        public var p95: Double
        public var max: Double
        public var mean: Double

        /// `interpolated`: linear interpolation between ranks (numpy's default, the analysis scripts'
        /// method); otherwise nearest rank.
        public init(_ values: [Double]) { self.init(values, interpolated: false) }

        public init(_ values: [Double], interpolated: Bool) {
            let v = values.filter(\.isFinite).sorted()
            n = v.count
            func pct(_ p: Double) -> Double {
                interpolated ? InkMetrics.interpolatedPercentile(v, p) : InkMetrics.percentile(v, p)
            }
            p50 = pct(0.5)
            p90 = pct(0.9)
            p95 = pct(0.95)
            max = v.last ?? 0
            mean = v.isEmpty ? 0 : v.reduce(0, +) / Double(v.count)
        }

        public var description: String {
            String(format: "p50 %.2f p90 %.2f p95 %.2f max %.2f mean %.2f (n %d)", p50, p90, p95, max, mean, n)
        }
    }

    // MARK: Latency within strokes

    /// One presented frame: seconds since the stroke's first touch, and touch-to-present in ms.
    public struct LatencyFrame: Codable, Sendable, Equatable {
        public var elapsed: Double
        public var ms: Double
        public init(elapsed: Double, ms: Double) { self.elapsed = elapsed; self.ms = ms }
    }

    /// Whether latency grows during a stroke (backpressure). `slope` is ms per second of stroke time
    /// (least squares); engine 1's strokes would show about +30 ms over the stroke.
    public struct Climb: Codable, Sendable, Equatable, CustomStringConvertible {
        public var firstHalfP50: Double
        public var secondHalfP50: Double
        public var slopeMsPerSecond: Double
        public var frames: Int

        /// Second-half median minus first-half median, ms.
        public var rise: Double { secondHalfP50 - firstHalfP50 }

        public var description: String {
            String(format: "first half p50 %.2f, second half p50 %.2f (rise %+.2f ms), slope %+.2f ms/s (n %d)",
                   firstHalfP50, secondHalfP50, rise, slopeMsPerSecond, frames)
        }
    }

    /// The climb of one stroke's frames (in presentation order). Halves split by stroke time.
    public static func climb(_ frames: [LatencyFrame]) -> Climb {
        guard let last = frames.map(\.elapsed).max(), frames.count >= 2 else {
            let v = frames.map(\.ms).sorted()
            return Climb(firstHalfP50: percentile(v, 0.5), secondHalfP50: percentile(v, 0.5), slopeMsPerSecond: 0,
                         frames: frames.count)
        }
        let mid = last / 2
        let a = frames.filter { $0.elapsed <= mid }.map(\.ms).sorted()
        let b = frames.filter { $0.elapsed > mid }.map(\.ms).sorted()
        let n = Double(frames.count)
        let mx = frames.reduce(0) { $0 + $1.elapsed } / n
        let my = frames.reduce(0) { $0 + $1.ms } / n
        var sxy = 0.0, sxx = 0.0
        for f in frames {
            sxy += (f.elapsed - mx) * (f.ms - my)
            sxx += (f.elapsed - mx) * (f.elapsed - mx)
        }
        return Climb(firstHalfP50: percentile(a, 0.5), secondHalfP50: percentile(b.isEmpty ? a : b, 0.5),
                     slopeMsPerSecond: sxx > 0 ? sxy / sxx : 0, frames: frames.count)
    }

    /// Pooled climb over strokes: the medians of the per-stroke halves (strokes with at least
    /// `minimumFrames` frames, so taps do not count) and the median slope.
    public static func pooledClimb(_ strokes: [[LatencyFrame]], minimumFrames: Int = 12) -> Climb {
        let c = strokes.filter { $0.count >= minimumFrames }.map(climb)
        return Climb(firstHalfP50: percentile(c.map(\.firstHalfP50).sorted(), 0.5),
                     secondHalfP50: percentile(c.map(\.secondHalfP50).sorted(), 0.5),
                     slopeMsPerSecond: percentile(c.map(\.slopeMsPerSecond).sorted(), 0.5),
                     frames: c.reduce(0) { $0 + $1.frames })
    }

    // MARK: Model-level feel proxies

    /// Feel proxies of one replayed stroke.
    public struct StrokeFeel: Codable, Sendable {
        public var index: Int
        public var samples: Int
        public var frames: Int
        public var durationMs: Double
        /// UIKit's predicted samples against where the pen really was at their time (pt), all horizons.
        public var predictionError: Distribution
        /// Same, by horizon bucket: up to 8.4 ms, up to 16.7 ms, beyond.
        public var predictionErrorByHorizon: [String: Distribution]
        /// The drawn tip (newest point of each frame, prediction included) to the final line (pt).
        public var tipOffPath: Distribution
        /// The drawn tip ahead of the newest real sample (pt; how far prediction reaches).
        public var tipAhead: Distribution
        /// The last frame before lift against the finished stroke, without its predicted tail: the
        /// largest distance of the drawn line from the final line (pt). Shape that jumps at lift.
        public var liftSnap: Double
        /// The predicted tail of that frame beyond the final line (pt): ink that vanishes at lift.
        public var liftOvershoot: Double
        /// Width change (pt) when a late force or angle update lands on a sample.
        public var lateUpdateWidthChange: Distribution
        /// Final stroke width (pt) by force bin (`"0.0-0.5"` ...).
        public var widthByForce: [String: Double]
    }

    public struct Report: Codable, Sendable {
        public var variant: String
        public var source: String
        public var strokes: [StrokeFeel]
        public var predictionError: Distribution
        public var tipOffPath: Distribution
        public var tipAhead: Distribution
        public var liftSnap: Distribution
        public var liftOvershoot: Distribution
        public var lateUpdateWidthChange: Distribution
    }

    /// Replays every stroke of `recording` with `style` (nil: each stroke's recorded style) and reports.
    public static func report(_ recording: InkRecording, variant: String, style: ((InkRecording.Stroke) -> StrokeStyle)? = nil,
                              usePrediction: Bool = true) -> Report {
        var out: [StrokeFeel] = []
        for (i, s) in recording.strokes.enumerated() where s.events.contains(where: { $0.kind == .sample }) {
            let st = style?(s)
            out.append(feel(s, index: i, style: st, usePrediction: usePrediction))
        }
        func pool(_ k: (StrokeFeel) -> Distribution) -> Distribution {
            // Pools the per-stroke maxima and p95s is lossy; recompute from per-stroke p50/p95 is not
            // possible, so pool the p95s: "a typical stroke's worst 5%".
            Distribution(out.map { k($0).p95 })
        }
        return Report(variant: variant, source: recording.device, strokes: out,
                      predictionError: pool(\.predictionError), tipOffPath: pool(\.tipOffPath),
                      tipAhead: Distribution(out.map(\.tipAhead.p50)), liftSnap: Distribution(out.map(\.liftSnap)),
                      liftOvershoot: Distribution(out.map(\.liftOvershoot)),
                      lateUpdateWidthChange: pool(\.lateUpdateWidthChange))
    }

    /// Feel proxies of one stroke.
    public static func feel(_ s: InkRecording.Stroke, index: Int = 0, style override: StrokeStyle? = nil,
                            usePrediction: Bool = true) -> StrokeFeel {
        var stroke = s
        if !usePrediction { stroke.events.removeAll { $0.kind == .predicted } }
        let replay = InkReplayer.replay(stroke, style: override)
        let real = stroke.events.filter { $0.kind == .sample && $0.phase != "cancelled" }
        let final = replay.stroke?.points ?? []

        // Prediction error: each predicted sample against the real path at its time.
        var errors: [Double] = []
        var byHorizon: [String: [Double]] = ["0-8ms": [], "8-17ms": [], "17ms+": []]
        var newestReal: Double = -.infinity
        for e in stroke.events {
            if e.kind == .sample { newestReal = max(newestReal, e.t) }
            guard e.kind == .predicted, let truth = position(at: e.t, in: real) else { continue }
            let d = hypot(e.x - truth.x, e.y - truth.y)
            errors.append(d)
            let h = (e.t - newestReal) * 1000
            byHorizon[h <= 8.4 ? "0-8ms" : (h <= 16.7 ? "8-17ms" : "17ms+"), default: []].append(d)
        }

        // Tip against the final line and against the nib.
        var off: [Double] = [], ahead: [Double] = []
        var realIndex = 0
        var nib: (x: Double, y: Double)?
        // Frames come one per handled batch; the nib of frame k is the newest real sample up to it.
        let batches = handledBatches(stroke)
        for (k, frame) in replay.frames.enumerated() {
            guard let tip = frame.last else { continue }
            off.append(distance(tip.x, tip.y, to: final))
            if k < batches.count {
                while realIndex < real.count, real[realIndex].handledAt <= batches[k] {
                    nib = (real[realIndex].x, real[realIndex].y)
                    realIndex += 1
                }
            }
            if let nib { ahead.append(hypot(tip.x - nib.x, tip.y - nib.y)) }
        }

        // Lift: the last frame before the ended batch against the final line.
        var snap = 0.0, overshoot = 0.0
        if replay.frames.count >= 2 {
            let k = replay.frames.count - 2
            let before = replay.frames[k]
            let predictedCount = k < replay.predictedCounts.count ? replay.predictedCounts[k] : 0
            for (j, p) in before.enumerated() {
                let d = distance(p.x, p.y, to: final)
                if j >= before.count - predictedCount { overshoot = max(overshoot, d) } else { snap = max(snap, d) }
            }
        }

        // Late updates: width before and after, for the same sample.
        let probe = StrokeBuilder(style: override ?? style(of: s))
        var forceByIndex: [Int: InkSample] = [:]
        var widthChanges: [Double] = []
        for e in stroke.events {
            if e.kind == .sample, let i = e.estimationIndex { forceByIndex[i] = e.sample }
            if e.kind == .update, let i = e.estimationIndex, var old = forceByIndex[i] {
                let before = probe.radius(for: old) * 2
                if let f = e.force { old.force = f }
                if let a = e.altitude { old.altitude = a }
                if let z = e.azimuth { old.azimuth = z }
                widthChanges.append(abs(probe.radius(for: old) * 2 - before))
                forceByIndex[i] = old
            }
        }

        // Width by force.
        var bins: [String: [Double]] = [:]
        for p in final {
            let lo = (p.force / 0.5).rounded(.down) * 0.5
            bins[String(format: "%.1f-%.1f", lo, lo + 0.5), default: []].append(2 * p.r)
        }
        let first = real.first?.t ?? 0, lastT = real.last?.t ?? first
        return StrokeFeel(index: index, samples: real.count, frames: replay.frames.count,
                          durationMs: (lastT - first) * 1000, predictionError: Distribution(errors),
                          predictionErrorByHorizon: byHorizon.mapValues(Distribution.init),
                          tipOffPath: Distribution(off), tipAhead: Distribution(ahead), liftSnap: snap,
                          liftOvershoot: overshoot,
                          lateUpdateWidthChange: Distribution(widthChanges),
                          widthByForce: bins.mapValues { $0.reduce(0, +) / Double($0.count) })
    }

    /// The recorded style of a stroke (ball pen for unknown tools).
    public static func style(of s: InkRecording.Stroke) -> StrokeStyle {
        let tool = EngineTool(name: s.tool) ?? .ballPen
        let color = s.rgba.count == 4 ? InkColor(r: s.rgba[0], g: s.rgba[1], b: s.rgba[2], a: s.rgba[3]) : .inkBlack
        return StrokeStyle(tool: tool, color: color, width: s.width, stabilization: s.stabilization)
    }

    /// The `handledAt` of each frame `InkReplayer.replay` produces (one per handled batch with samples
    /// or predictions), in order.
    static func handledBatches(_ s: InkRecording.Stroke) -> [Double] {
        var out: [Double] = []
        var last: Double?
        var pending = false
        for e in s.events where e.kind != .hover {
            if let l = last, e.handledAt != l, pending { out.append(l); pending = false }
            last = e.handledAt
            if e.kind == .sample || e.kind == .predicted { pending = true }
        }
        if pending, let l = last { out.append(l) }
        return out
    }

    /// Linear interpolation of the real path at time `t` (nil outside it).
    static func position(at t: Double, in real: [InkRecording.Event]) -> (x: Double, y: Double)? {
        guard let first = real.first, let last = real.last, t >= first.t, t <= last.t else { return nil }
        var lo = 0, hi = real.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if real[mid].t <= t { lo = mid } else { hi = mid }
        }
        let a = real[lo], b = real[hi]
        let u = b.t > a.t ? (t - a.t) / (b.t - a.t) : 0
        return (a.x + u * (b.x - a.x), a.y + u * (b.y - a.y))
    }

    /// Distance from a point to a polyline (to the point itself for one point; infinity for none).
    public static func distance(_ x: Double, _ y: Double, to line: [StrokePoint]) -> Double {
        guard let f = line.first else { return .infinity }
        var best = hypot(x - f.x, y - f.y)
        if line.count < 2 { return best }
        for i in 1..<line.count {
            let a = line[i - 1], b = line[i]
            let dx = b.x - a.x, dy = b.y - a.y
            let l2 = dx * dx + dy * dy
            var u = l2 > 0 ? ((x - a.x) * dx + (y - a.y) * dy) / l2 : 0
            u = min(max(u, 0), 1)
            best = min(best, hypot(x - (a.x + u * dx), y - (a.y + u * dy)))
        }
        return best
    }
}

extension SyntheticInk {
    /// The corpus as a recording delivered like an Apple Pencil Pro on an iPad Pro 11 M4 (every
    /// constant measured on one recording, 67 strokes, 12,876 callbacks):
    /// - one 240 Hz sample per callback, handled 0.6 to 2.3 ms after it (p05 to p95, p50 1.35 ms);
    /// - predicted touches only when the pen moves faster than about 200 pt/s (none below 200, two
    ///   thirds of callbacks at 200 to 300, all above 300), and only after a warm-up of 30 to 130 ms per
    ///   stroke; 1 to 4 predicted samples, 4.2 ms apart (mostly 4 at 300 to 700 pt/s, 2 or 3 above);
    /// - the first sample's force is 0.333 (UIKit's placeholder), later samples' estimate is 90% of the
    ///   true force, and every sample's true force arrives as a late update 24 to 39 ms after it.
    /// - the pen speeds up after landing and slows down before the lift (`eased`), so, as in recorded strokes,
    ///   the last frame before a lift mostly has no predicted ink.
    /// Delays and warm-ups are drawn from a seeded generator, so the recording is the same every time.
    public static func pencilLikeRecording(width: Double = 0.6) -> InkRecording {
        InkRecording(device: "synthetic pencil-like", pageScale: 1, strokes: corpus.enumerated().map { (k, item) in
            var g = Generator(seed: UInt64(1000 + k))
            var events: [InkRecording.Event] = []
            let samples = Self.eased(item.samples)
            let n = samples.count
            let warmUp = 0.030 + 0.100 * g.next()
            var pendingUpdates: [(due: Double, index: Int, force: Double)] = []
            for i in 0..<n {
                let s = samples[i]
                let handled = s.t + 0.0006 + 0.0017 * g.next()
                let phase = i == 0 ? "began" : (i == n - 1 ? "ended" : "moved")
                // Late force for samples whose update is due by now.
                for u in pendingUpdates where u.due <= handled {
                    events.append(.init(kind: .update, phase: "moved", handledAt: u.due, t: samples[u.index].t,
                                        x: samples[u.index].x, y: samples[u.index].y, force: u.force,
                                        estimationIndex: u.index + 1, props: ["force"]))
                }
                pendingUpdates.removeAll { $0.due <= handled }
                let u = Double(i) / Double(max(n - 1, 1))
                let trueForce = 0.4 + 2.2 * sin(.pi * u)
                events.append(.init(kind: .sample, phase: phase, handledAt: handled, t: s.t, x: s.x, y: s.y,
                                    force: i == 0 ? 0.333 : trueForce * 0.9, altitude: s.altitude, azimuth: s.azimuth,
                                    estimationIndex: i + 1, expects: ["force"]))
                pendingUpdates.append((due: s.t + 0.024 + 0.015 * g.next(), index: i, force: trueForce))
                // Speed over the last three intervals, as UIKit's predictor sees the pen.
                guard phase != "ended", i >= 3, s.t - samples[0].t >= warmUp else { continue }
                let a = samples[i - 3]
                let dt = max(s.t - a.t, 1e-4)
                let speed = hypot(s.x - a.x, s.y - a.y) / dt
                let count: Int
                switch speed {
                case ..<200: count = 0
                case ..<300: count = g.next() < 0.67 ? 1 + Int(g.next() * 3) : 0
                case ..<700: count = g.next() < 0.75 ? 4 : 3
                default: count = g.next() < 0.5 ? 3 : 2
                }
                guard count > 0 else { continue }
                let b = samples[i - 1]
                let vdt = max(s.t - b.t, 1e-4)
                let vx = (s.x - b.x) / vdt, vy = (s.y - b.y) / vdt
                for h in 1...count {
                    let ht = Double(h) / 240
                    events.append(.init(kind: .predicted, phase: phase, handledAt: handled, t: s.t + ht,
                                        x: s.x + vx * ht, y: s.y + vy * ht, force: s.force,
                                        altitude: s.altitude, azimuth: s.azimuth))
                }
            }
            for u in pendingUpdates {
                events.append(.init(kind: .update, phase: "ended", handledAt: u.due, t: samples[u.index].t,
                                    x: samples[u.index].x, y: samples[u.index].y, force: u.force,
                                    estimationIndex: u.index + 1, props: ["force"]))
            }
            events.sort { $0.handledAt < $1.handledAt }
            return .init(tool: "ballPen", width: width, rgba: [0x1E / 255.0, 0x1B / 255.0, 0x1B / 255.0, 1],
                         stabilization: 0, touchType: "pencil", events: events)
        })
    }

    /// The same path and duration, with the pen's speed profile: the position at a sample's time is the
    /// path's at `u - 0.8 sin(2 pi u) / (2 pi)` (speed 0.2 of the mean at landing and lift, 1.8 in the
    /// middle). Samples stay 240 Hz apart; positions are interpolated along the original samples.
    static func eased(_ samples: [InkSample]) -> [InkSample] {
        let n = samples.count
        guard n > 2 else { return samples }
        return samples.enumerated().map { i, s in
            let u = Double(i) / Double(n - 1)
            let e = min(max(u - 0.8 * sin(2 * .pi * u) / (2 * .pi), 0), 1) * Double(n - 1)
            let k = min(Int(e), n - 2), f = e - Double(k)
            var out = s
            out.x = samples[k].x + f * (samples[k + 1].x - samples[k].x)
            out.y = samples[k].y + f * (samples[k + 1].y - samples[k].y)
            return out
        }
    }
}
