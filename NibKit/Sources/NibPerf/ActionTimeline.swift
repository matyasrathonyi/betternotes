import Foundation

/// One user-felt action (open a notebook, switch tabs, add a page, launch) as the field log stores it: the steps it
/// went through in ms since its start, the end marks it waits for, counts and sizes. The app's `FieldPerf` keeps one
/// in flight and writes it as one `perf` event when the end marks are in, when it times out or when the next action
/// replaces it. Pure value type, so the event's shape is unit tested here.
///
/// Event fields: `action`, `kind`, `ms` (step name to ms since the start;
/// the first mark of a step wins), `total` (ms to the last end mark, or to the end when it timed out), `end`
/// (`complete`, `timeout` or `replaced`), `missing` (end marks that never came), plus `n` (counts and sizes).
public struct ActionTimeline: Sendable, Equatable {
    public let action: String
    public var kind: String
    /// Seconds, in the caller's clock (CACurrentMediaTime in the app).
    public let start: Double
    /// End marks this action waits for.
    public private(set) var ends: [String]
    public private(set) var steps: [Step] = []
    public private(set) var numbers: [String: Double] = [:]

    public struct Step: Sendable, Equatable {
        public let name: String
        public let ms: Double
    }

    public init(action: String, kind: String, start: Double, ends: [String]) {
        self.action = action
        self.kind = kind
        self.start = start
        self.ends = ends
    }

    /// Records `name` at `time` (seconds, same clock as `start`). False when it was already marked.
    @discardableResult
    public mutating func mark(_ name: String, at time: Double) -> Bool {
        mark(name, ms: (time - start) * 1000)
    }

    /// Records `name` at `ms` since the start. False when it was already marked.
    @discardableResult
    public mutating func mark(_ name: String, ms: Double) -> Bool {
        guard !has(name) else { return false }
        steps.append(Step(name: name, ms: ms))
        return true
    }

    public func has(_ name: String) -> Bool { steps.contains { $0.name == name } }

    public func ms(_ name: String) -> Double? { steps.first { $0.name == name }?.ms }

    public mutating func set(_ name: String, _ value: Double) { numbers[name] = value }

    public mutating func add(_ name: String, _ value: Double = 1) { numbers[name, default: 0] += value }

    /// Adds end marks (an action that turned out to go further: a new notebook that is opened next).
    public mutating func expect(_ more: [String]) {
        for e in more where !ends.contains(e) { ends.append(e) }
    }

    /// Drops end marks this action will never get (a whiteboard has no paper tiles).
    public mutating func drop(_ names: [String]) { ends.removeAll { names.contains($0) } }

    public var missing: [String] { ends.filter { !has($0) } }

    public var isComplete: Bool { missing.isEmpty }

    public enum End: String, Sendable { case complete, timeout, replaced }

    /// The event's fields (without "event"). `time`: when it ended (seconds); `total` is the last end mark when all
    /// came in, otherwise the time to `time`.
    public func fields(endedAt time: Double, end: End) -> [String: Any] {
        var f: [String: Any] = ["action": action, "kind": kind, "end": end.rawValue]
        var ms: [String: Decimal] = [:]
        for s in steps { ms[s.name] = Self.json(s.ms) }
        f["ms"] = ms
        f["total"] = Self.json(total(endedAt: time))
        if !missing.isEmpty { f["missing"] = missing }
        if !numbers.isEmpty { f["n"] = numbers.mapValues { Self.json($0) } }
        return f
    }

    /// Ms to the last end mark when all came in, otherwise to `time`.
    public func total(endedAt time: Double) -> Double {
        isComplete && !ends.isEmpty ? (ends.compactMap { ms($0) }.max() ?? 0) : (time - start) * 1000
    }

    /// One decimal: the field log is read by people, sub-0.1 ms noise is not.
    public static func round(_ v: Double) -> Double { (v * 10).rounded() / 10 }

    /// `v` with one decimal as JSON writes it (`16.7`, not `16.699999999999999` as a Double prints); -1 when not
    /// finite (JSON has no NaN).
    public static func json(_ v: Double) -> Decimal {
        guard v.isFinite else { return -1 }
        return Decimal(string: String(format: "%.1f", v), locale: Locale(identifier: "en_US_POSIX")) ?? -1
    }

    /// The median of `values` (0 when empty), for per-page timings.
    public static func median(_ values: [Double]) -> Double {
        let s = values.sorted()
        guard !s.isEmpty else { return 0 }
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }
}

/// Library cover batches: a screenful of covers that had to load. Opens with the first request after a quiet period,
/// closes once nothing is outstanding and no request came for `quiet` seconds.
public struct CoverBatch: Sendable, Equatable {
    public private(set) var start: Double?
    public private(set) var lastDone: Double = 0
    public private(set) var outstanding = 0
    public private(set) var loaded = 0
    public private(set) var cached = 0
    /// Covers in a plain colour: no image to load, drawn at once.
    public private(set) var plain = 0
    public private(set) var slowest = 0.0

    public init() {}

    public mutating func requested(cachedHit: Bool, at time: Double) {
        if start == nil { start = time; lastDone = time }
        if cachedHit { cached += 1; lastDone = max(lastDone, time) } else { outstanding += 1 }
    }

    /// A cover with no image (a plain colour): done as soon as it is asked for.
    public mutating func plain(at time: Double) {
        if start == nil { start = time; lastDone = time }
        plain += 1
        lastDone = max(lastDone, time)
    }

    public mutating func loaded(after seconds: Double, at time: Double) {
        outstanding = max(0, outstanding - 1)
        loaded += 1
        slowest = max(slowest, seconds * 1000)
        lastDone = max(lastDone, time)
    }

    public var isIdle: Bool { start != nil && outstanding == 0 }

    /// The event fields of a closed batch; nil when it never started.
    public func fields() -> [String: Any]? {
        guard let start else { return nil }
        return ["ms": ActionTimeline.json((lastDone - start) * 1000), "loaded": loaded, "cached": cached,
                "plain": plain, "slowestMs": ActionTimeline.json(slowest)]
    }
}

/// Frames while something scrolls: hitches are frames that took over two refresh intervals.
public struct HitchCounter: Sendable, Equatable {
    public private(set) var frames = 0
    public private(set) var hitches = 0
    public private(set) var longest = 0.0
    public private(set) var first: Double?
    public private(set) var last: Double?

    public init() {}

    /// A display frame at `time` with the expected refresh `interval` (seconds).
    public mutating func frame(at time: Double, interval: Double) {
        if let last {
            let dt = time - last
            // Idle gaps (nothing changing) are not frames.
            if dt < 0.25 {
                frames += 1
                longest = max(longest, dt)
                if dt > interval * 2 { hitches += 1 }
            }
        } else {
            first = time
        }
        last = time
    }

    public func fields() -> [String: Any] {
        ["ms": ActionTimeline.json(((last ?? 0) - (first ?? 0)) * 1000), "frames": frames, "hitches": hitches,
         "longestMs": ActionTimeline.json(longest * 1000)]
    }
}
