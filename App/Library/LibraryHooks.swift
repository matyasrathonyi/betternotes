import SwiftUI
import os

/// Library timings: signposts for Instruments ("Points of Interest" in the `Library` category) and,
/// in DEBUG, one `[NibPerf]` log line per measurement so a simulator run can be read from the log.
enum LibraryPerf {
    nonisolated static let signposter = OSSignposter(subsystem: "com.matyasrathonyi.nib", category: "Library")
    nonisolated private static let log = Logger(subsystem: "com.matyasrathonyi.nib", category: "Perf")

    /// Runs `body`, records a signpost interval and logs its duration in milliseconds.
    @discardableResult
    static func measure<T>(_ name: StaticString, detail: @autoclosure () -> String = "", _ body: () throws -> T) rethrows -> T {
        let state = signposter.beginInterval(name)
        let start = ContinuousClock.now
        defer {
            signposter.endInterval(name, state)
            report(name, ms: milliseconds(since: start), detail: detail())
        }
        return try body()
    }

    nonisolated static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let d = ContinuousClock.now - start
        return Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
    }

    /// DEBUG builds always log; Release builds only with `-NibPerfLog` (device and Release
    /// simulator measurements).
    nonisolated static let logs: Bool = {
        #if DEBUG
        true
        #else
        ProcessInfo.processInfo.arguments.contains("-NibPerfLog")
        #endif
    }()

    nonisolated static func report(_ name: StaticString, ms: Double, detail: String = "") {
        guard logs else { return }
        log.notice("[NibPerf] \(name, privacy: .public) \(String(format: "%.1f", ms), privacy: .public) ms \(detail, privacy: .public) \(cpuDetail(), privacy: .public)")
    }

    /// `cpuMain=<ms> cpuProc=<ms>`: CPU time so far of the main thread and of the whole process (user plus system).
    /// Holds on a loaded Mac where wall times do not.
    nonisolated static func cpuDetail() -> String {
        var info = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
        // Launch marks run on the main thread; elsewhere only the process total is known.
        let port = pthread_mach_thread_np(pthread_self())
        let r = Thread.isMainThread ? withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { thread_info(port, thread_flavor_t(THREAD_BASIC_INFO), $0, &count) }
        } : KERN_FAILURE
        let main = r == KERN_SUCCESS
            ? Double(info.user_time.seconds + info.system_time.seconds) * 1000
                + Double(info.user_time.microseconds + info.system_time.microseconds) / 1000
            : -1
        var u = rusage()
        getrusage(RUSAGE_SELF, &u)
        let proc = Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) * 1000
            + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1000
        return String(format: "cpuMain=%.1f cpuProc=%.1f", main, proc)
    }

    // MARK: Launch

    private static var launchTaskStart: Double?
    private static var reportedLaunch = false

    /// Milliseconds since the process started (kernel start time of this process).
    nonisolated static func msSinceProcessStart() -> Double? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return nil }
        let start = info.kp_proc.p_starttime
        let started = Double(start.tv_sec) + Double(start.tv_usec) / 1e6
        return (Date().timeIntervalSince1970 - started) * 1000
    }

    static func markLaunchTaskStart() {
        guard launchTaskStart == nil else { return }
        launchTaskStart = msSinceProcessStart()
        signposter.emitEvent("launch.firstTask")
    }

    private static var reportedScan = false

    /// The library listing is on screen: process start to interactive library. `source` is
    /// `catalog` (the saved listing, shown first) or `scan` (the checked listing after the scan).
    static func markLibraryLoaded(itemCount: Int, source: String) {
        guard let total = msSinceProcessStart() else { return }
        if source == "scan" {
            guard !reportedScan else { return }
            reportedScan = true
            signposter.emitEvent("launch.libraryChecked")
            report("launch.toCheckedLibrary", ms: total, detail: "items=\(itemCount)")
            FieldPerf.launchMark("libraryChecked", ms: total)
        }
        guard !reportedLaunch else { return }
        reportedLaunch = true
        LibraryLaunchCovers.libraryShown()
        // Metal pipelines after the grid's first frame, not during it (this mark comes a few frames before that frame).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { InkMetalWarmup.start() }
        signposter.emitEvent("launch.libraryShown")
        FieldPerf.launchMark("libraryShown", ms: total, items: itemCount)
        LaunchPrewarm.libraryShown()
        report("launch.toLibrary", ms: total,
               detail: "items=\(itemCount) source=\(source) firstTaskAt=\(String(format: "%.0f", launchTaskStart ?? -1))ms")
        // The main thread's first free turn after the grid's first frame: when a tap on a tile is handled.
        if logs {
            DispatchQueue.main.async {
                DispatchQueue.main.async {
                    if let ms = msSinceProcessStart() { report("launch.libraryIdle", ms: ms) }
                }
            }
        }
    }
}

/// `-NibFrameMonitor` (any build): counts frames and late frames while the screen updates (for
/// library scrolling). Logs one `[NibPerf] frames` line per 2 s window that had frames: total, late
/// (over 1.5x the refresh interval), longest frame, hitch time per second. Off unless the flag is set.
@MainActor
final class FrameMonitor: NSObject {
    static let shared = FrameMonitor()
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var windowStart: CFTimeInterval = 0
    private var frames = 0
    private var late = 0
    private var longest: CFTimeInterval = 0
    private var hitch: CFTimeInterval = 0
    private var counts: [String: Int] = [:]
    static let enabled = ProcessInfo.processInfo.arguments.contains("-NibFrameMonitor")

    /// Counts a view body evaluation (or any event) in the current window; logged with the frames.
    static func count(_ name: String) {
        guard enabled else { return }
        shared.counts[name, default: 0] += 1
    }

    static func startIfRequested() {
        guard enabled, shared.link == nil else { return }
        let link = CADisplayLink(target: shared, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        shared.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        let expected = link.targetTimestamp - link.timestamp
        if last > 0 {
            let dt = now - last
            // Idle gaps (nothing changing) are not frames.
            if dt < 0.25 {
                frames += 1
                longest = max(longest, dt)
                if dt > expected * 1.5 {
                    late += 1
                    hitch += dt - expected
                }
            }
        } else {
            windowStart = now
        }
        last = now
        if now - windowStart >= 2 {
            if frames > 0 {
                let seconds = now - windowStart
                LibraryPerf.report("frames", ms: longest * 1000,
                                   detail: "longest; frames=\(frames) late=\(late) hitch=\(String(format: "%.1f", hitch * 1000 / seconds))ms/s interval=\(String(format: "%.1f", expected * 1000))ms \(counts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))")
            }
            windowStart = now
            frames = 0; late = 0; longest = 0; hitch = 0; counts = [:]
        }
    }
}
