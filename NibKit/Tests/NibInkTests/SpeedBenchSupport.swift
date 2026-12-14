import Darwin
import Foundation

/// Speed benchmarks. Every benchmark suite is skipped unless `NIB_SPEED_BENCH=1`; each result is printed as
/// one line `NIBBENCH {json}` for a script to collect.
/// Fixtures are generated in the test; nothing personal is read.
enum SpeedBench {
    static let enabled = ProcessInfo.processInfo.environment["NIB_SPEED_BENCH"] == "1"

    static var configuration: String {
        #if DEBUG
        "debug"
        #else
        "release"
        #endif
    }

    static var host: String {
        var buf = [CChar](repeating: 0, count: 256)
        gethostname(&buf, buf.count)
        let name = String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return name.split(separator: ".").first.map(String.init) ?? name
    }

    static func load1() -> Double {
        var l = [Double](repeating: 0, count: 3)
        return getloadavg(&l, 3) == 3 ? l[0] : -1
    }

    /// One result line. `load` is the 1 minute load average when the measurement started.
    static func emit(_ name: String, _ value: Double, _ unit: String, load: Double, extra: [String: Any] = [:]) {
        var o: [String: Any] = [
            "name": name, "value": value.isFinite ? (value * 1000).rounded() / 1000 : -1, "unit": unit,
            "host": host, "configuration": configuration, "load1": (load * 100).rounded() / 100,
            "date": ISO8601DateFormatter().string(from: Date()),
        ]
        if let label = ProcessInfo.processInfo.environment["NIB_SPEED_BENCH_LABEL"], !label.isEmpty { o["label"] = label }
        for (k, v) in extra { o[k] = v }
        guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]) else { return }
        print("NIBBENCH " + String(decoding: d, as: UTF8.self))
    }

    static func threadCPUns() -> UInt64 { clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) }

    static func median(_ v: [Double]) -> Double {
        let s = v.sorted()
        return s.isEmpty ? .nan : s[s.count / 2]
    }

    static func ms(_ d: Duration) -> Double {
        Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
    }

    /// Physical disk I/O of this process (bytes), from `proc_pid_rusage` (RUSAGE_INFO_V4). Process-wide:
    /// bench.sh runs each suite in its own `swift test` process, so this is the suite's own I/O.
    static func diskIO() -> (read: UInt64, written: UInt64) {
        var info = rusage_info_v4()
        let r = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return r == 0 ? (info.ri_diskio_bytesread, info.ri_diskio_byteswritten) : (0, 0)
    }
}
