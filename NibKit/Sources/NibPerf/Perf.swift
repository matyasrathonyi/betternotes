import Foundation
import os
import Synchronization

/// Timing for every slice's `perf` rows: an `os_signpost` interval (visible in Instruments' Points of
/// Interest / os_signpost track, subsystem `com.matyasrathonyi.nib`, category `perf`) plus a duration
/// kept in memory while `Perf.isRecording` is on, so a launch with `-NibPerfLog` can print a table.
///
/// ```swift
/// let library = Perf.measure("library.load") { try loadLibrary() }
/// let interval = Perf.begin("editor.open"); ...; interval.end()
/// Perf.mark("library.firstFrame")          // event, plus time since process start
/// print(Perf.report())                       // name, count, median, p95, max in ms
/// ```
public enum Perf {
    public static let subsystem = "com.matyasrathonyi.nib"
    static let signposter = OSSignposter(subsystem: subsystem, category: "perf")

    private struct Samples: Sendable {
        var recording = false
        var durations: [String: [Double]] = [:]
        var marks: [(String, Double)] = []
    }
    private static let samples = Mutex(Samples())

    /// Whether durations are kept for `report()`. Signposts are emitted either way (they cost nothing
    /// when no tool is listening).
    public static var isRecording: Bool {
        get { samples.withLock { $0.recording } }
        set { samples.withLock { $0.recording = newValue } }
    }

    /// An open interval; call `end()` once.
    public struct Interval: Sendable {
        let name: StaticString
        let state: OSSignpostIntervalState
        let start: ContinuousClock.Instant

        @discardableResult
        public func end() -> Double {
            Perf.signposter.endInterval(name, state)
            let ms = Perf.milliseconds(ContinuousClock.now - start)
            Perf.record(String(describing: name), ms)
            return ms
        }
    }

    public static func begin(_ name: StaticString) -> Interval {
        Interval(name: name, state: signposter.beginInterval(name, id: signposter.makeSignpostID()),
                 start: .now)
    }

    @discardableResult
    public static func measure<T>(_ name: StaticString, _ body: () throws -> T) rethrows -> T {
        let interval = begin(name)
        defer { interval.end() }
        return try body()
    }

    @discardableResult
    public static func measure<T>(_ name: StaticString, isolation: isolated (any Actor)? = #isolation,
                                  _ body: () async throws -> T) async rethrows -> T {
        let interval = begin(name)
        defer { interval.end() }
        return try await body()
    }

    /// An event, recorded with the time since the process started (cold launch milestones).
    @discardableResult
    public static func mark(_ name: StaticString) -> Double? {
        let since = sinceProcessStart()
        if let since {
            signposter.emitEvent(name, "\(since, format: .fixed(precision: 1), privacy: .public) ms since process start")
        } else {
            signposter.emitEvent(name)
        }
        if let since {
            samples.withLock { if $0.recording { $0.marks.append((String(describing: name), since)) } }
        }
        return since
    }

    /// Adds a duration measured some other way.
    public static func record(_ name: String, _ ms: Double) {
        samples.withLock { s in
            guard s.recording else { return }
            s.durations[name, default: []].append(ms)
        }
    }

    /// Milliseconds since this process was created (kernel start time), or nil if unavailable.
    public static func sinceProcessStart() -> Double? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        let started = Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000
        return (Date().timeIntervalSince1970 - started) * 1000
    }

    /// Recorded durations: name, count, median, p95, max (ms), plus marks.
    public static func report() -> String {
        let s = samples.withLock { $0 }
        var lines = ["name | count | median ms | p95 ms | max ms"]
        for name in s.durations.keys.sorted() {
            let v = s.durations[name]!.sorted()
            lines.append("\(name) | \(v.count) | \(fmt(percentile(v, 0.5))) | \(fmt(percentile(v, 0.95))) | \(fmt(v.last ?? 0))")
        }
        for (name, ms) in s.marks { lines.append("\(name) (since process start) | 1 | \(fmt(ms)) | | ") }
        return lines.joined(separator: "\n")
    }

    /// Clears recorded durations and marks.
    public static func reset() {
        samples.withLock { s in s.durations = [:]; s.marks = [] }
    }

    public static func percentile(_ sorted: [Double], _ p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let i = min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * p).rounded())))
        return sorted[i]
    }

    static func milliseconds(_ d: Duration) -> Double {
        Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
    }

    private static func fmt(_ v: Double) -> String { String(format: "%.1f", v) }
}
