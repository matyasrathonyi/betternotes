#if NIB_INK
import UIKit
import Darwin
import os
import Synchronization
import NibHangProbe

/// Always-on main-thread hang detector (NIB_INK builds: Debug and the field install; no launch flag).
///
/// Two run loop observers on the main thread write a timestamp when a pass starts (after waking, and before its
/// sources, so back-to-back passes each count on their own) and clear it right before the run loop sleeps (after
/// Core Animation's commit, so a long layout in the commit counts). A watchdog thread looks every 50 ms; when one
/// pass has run for more than `threshold` it samples the main thread's call stack (`nib_hang_sample`: mach thread
/// suspend, frame pointer walk with `vm_read_overwrite`, resume; no signals, no allocation while suspended) at 250,
/// 500 ms, 1, 2, 4, 8, 16 and 32 s of the hang, and when the pass ends writes one `hang` event into the field log
/// (`FieldPerf.emit`): its length, the `perf` action in flight and its last step, and the distinct stacks as image
/// offsets (symbolicated offline; `dladdr` names ride along as a hint). A hang
/// still running at 5 s also writes the event once with `end: "ongoing"`, so a kill does not lose it.
///
/// Cost on the main thread: a `mach_absolute_time` store per observer call (two or three per run loop pass) and,
/// at most a few times a second, a semaphore signal when the watchdog was parked. The watchdog parks after 200 ms of
/// an idle main thread and while the app is in the background, so an idle app does not wake it. Background time
/// never counts: the flag is set at `didEnterBackground` and the watchdog drops a hang across its own gap of
/// more than 3 s (the process was suspended). Not under a debugger (a breakpoint is not a hang).
/// Caps: 40 events per launch, 8 samples and 64 frames per sample, at most 4 distinct stacks per event.
/// Never titles, file names or handwriting: code addresses, image paths of the app and system frameworks, durations.
nonisolated final class FieldHang: @unchecked Sendable {
    static let threshold = 0.25
    private static let tick = 0.05
    private static let ongoingAfter = 5.0
    private static let maxEvents = 40
    private static let maxFrames = 64
    private static let maxStacks = 4
    private static let sampleAt: [Double] = [0.25, 0.5, 1, 2, 4, 8, 16, 32]

    /// Mach time the current main run loop pass started; 0 while the run loop sleeps.
    private static let passStart = Atomic<UInt64>(0)
    /// Mach time the main run loop last went to sleep (the end of an idle-ending hang).
    private static let idleSince = Atomic<UInt64>(0)
    private static let parked = Atomic<Bool>(false)
    private static let background = Atomic<Bool>(false)
    private static let wake = DispatchSemaphore(value: 0)

    nonisolated(unsafe) private static var mainThread: mach_port_t = 0
    @MainActor private static var started = false
    private static let timebase: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1e9
    }()

    @inline(__always) private static func seconds(_ ticks: UInt64) -> Double { Double(ticks) * timebase }

    /// Once, at launch, on the main thread (NibApp).
    @MainActor static func start() {
        guard FieldPerf.isOn, !started else { return }
        started = true
        mainThread = nib_hang_current_thread()
        _ = launchTime
        let run = CFRunLoopGetMain()
        let busy = CFRunLoopObserverCreateWithHandler(
            kCFAllocatorDefault, CFRunLoopActivity.entry.rawValue | CFRunLoopActivity.beforeSources.rawValue
                | CFRunLoopActivity.afterWaiting.rawValue, true, CFIndex.min) { _, _ in
            FieldHang.passStart.store(mach_absolute_time(), ordering: .relaxed)
            if FieldHang.parked.load(ordering: .relaxed) {
                FieldHang.parked.store(false, ordering: .relaxed)
                FieldHang.wake.signal()
            }
        }
        let idle = CFRunLoopObserverCreateWithHandler(
            kCFAllocatorDefault, CFRunLoopActivity.beforeWaiting.rawValue, true, CFIndex.max) { _, _ in
            FieldHang.idleSince.store(mach_absolute_time(), ordering: .relaxed)
            FieldHang.passStart.store(0, ordering: .relaxed)
        }
        CFRunLoopAddObserver(run, busy, .commonModes)
        CFRunLoopAddObserver(run, idle, .commonModes)
        passStart.store(mach_absolute_time(), ordering: .relaxed)
        let nc = NotificationCenter.default
        nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { _ in
            FieldHang.background.store(true, ordering: .relaxed)
        }
        nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil) { _ in
            FieldHang.background.store(false, ordering: .relaxed)
            FieldHang.wake.signal()
        }
        let t = Thread { FieldHang().run() }
        t.name = "Nib hang watchdog"
        t.qualityOfService = .userInteractive
        t.start()
    }

    // MARK: Watchdog thread

    private var events = 0
    private var dropped = 0
    private let buffer = UnsafeMutablePointer<UInt>.allocate(capacity: FieldHang.maxFrames)

    private struct Hang {
        let start: UInt64
        var samples: [(at: Double, frames: [UInt])] = []
        var next = 0
        var lateMs = 0.0
        var ongoingSent = false
        var action: FieldPerf.InFlight?
    }

    private func run() {
        var hang: Hang?
        var idleTicks = 0
        var last = mach_absolute_time()
        while true {
            Thread.sleep(forTimeInterval: Self.tick)
            let now = mach_absolute_time()
            let gap = Self.seconds(now &- last)
            last = now
            if Self.background.load(ordering: .relaxed) || gap > 3 {
                // Suspended or in the background: whatever ran across it is not a hang the user waited on.
                hang = nil
                if Self.background.load(ordering: .relaxed) { park(); last = mach_absolute_time() }
                continue
            }
            let start = Self.passStart.load(ordering: .relaxed)
            if var h = hang, start != h.start {
                // The pass ended: at the next pass's start, or when the run loop went to sleep.
                let end = start != 0 ? start : max(Self.idleSince.load(ordering: .relaxed), h.start)
                h.lateMs = max(h.lateMs, (gap - Self.tick) * 1000)
                emit(h, ms: Self.seconds(end &- h.start) * 1000, end: "ended")
                hang = nil
            }
            if start == 0 {
                idleTicks += 1
                if idleTicks >= 4 {
                    idleTicks = 0
                    Self.parked.store(true, ordering: .relaxed)
                    // A pass that began between the check and the store already found `parked` false: look again.
                    if Self.passStart.load(ordering: .relaxed) == 0 { park() } else { Self.parked.store(false, ordering: .relaxed) }
                    last = mach_absolute_time()
                }
                continue
            }
            idleTicks = 0
            // A pass that began after `now` was read: its age would wrap to centuries. Look at it next tick.
            guard start <= now else { continue }
            let age = Self.seconds(now &- start)
            guard age >= Self.threshold else { continue }
            if hang == nil {
                guard events < Self.maxEvents else { dropped += 1; continue }
                if Self.debuggerAttached() { continue }
                hang = Hang(start: start)
                hang?.action = FieldPerf.inFlight.withLock { $0 }
            }
            guard var h = hang else { continue }
            h.lateMs = max(h.lateMs, (gap - Self.tick) * 1000)
            if h.next < Self.sampleAt.count, age >= Self.sampleAt[h.next] {
                let n = Int(nib_hang_sample(Self.mainThread, buffer, Int32(Self.maxFrames)))
                // The main thread may have finished the pass while we suspended it: keep only stacks of this hang.
                if n > 0, Self.passStart.load(ordering: .relaxed) == h.start {
                    h.samples.append((age * 1000, Array(UnsafeBufferPointer(start: buffer, count: n))))
                }
                while h.next < Self.sampleAt.count, age >= Self.sampleAt[h.next] { h.next += 1 }
            }
            if !h.ongoingSent, age >= Self.ongoingAfter {
                h.ongoingSent = true
                emit(h, ms: age * 1000, end: "ongoing", counts: false)
            }
            hang = h
        }
    }

    private func park() {
        Self.parked.store(true, ordering: .relaxed)
        Self.wake.wait()
        Self.parked.store(false, ordering: .relaxed)
    }

    // MARK: Event

    private func emit(_ h: Hang, ms: Double, end: String, counts: Bool = true) {
        if counts { events += 1 }
        var f: [String: Any] = ["ms": ms.rounded(), "end": end, "samples": h.samples.count,
                                "lateMs": max(0, h.lateMs).rounded(),
                                "sinceLaunchMs": ((Self.seconds(h.start) - Self.launchTime) * 1000).rounded()]
        if let a = h.action {
            f["action"] = a.action
            f["kind"] = a.kind
            if let step = a.step { f["step"] = step }
            // How long the action had run when the hang began.
            f["actionMs"] = max(0, (Self.seconds(h.start) - a.start) * 1000).rounded()
        }
        var load = [Double](repeating: 0, count: 1)
        if getloadavg(&load, 1) == 1 { f["load1"] = (load[0] * 10).rounded() / 10 }
        if dropped > 0 { f["dropped"] = dropped }
        let (images, stacks) = Self.describe(h.samples)
        f["images"] = images
        f["stacks"] = stacks
        FieldPerf.emit("hang", f)
        #if DEBUG
        // The unified log cuts `[NibField]` lines at about 1 KB: simulator runs read whole events from this file.
        if let d = InkSafeJSON.data(f) {
            let url = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "nib-hangs.jsonl")
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile(); h.write(d + Data("\n".utf8)); try? h.close()
            } else {
                try? (d + Data("\n".utf8)).write(to: url)
            }
        }
        #endif
    }

    /// Process start on the mach clock (`CACurrentMediaTime`'s), from the kernel's wall-clock start time.
    private static let launchTime: Double = {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        let now = seconds(mach_absolute_time())
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return now }
        let started = Double(info.kp_proc.p_starttime.tv_sec) + Double(info.kp_proc.p_starttime.tv_usec) / 1e6
        return now - (Date().timeIntervalSince1970 - started)
    }()

    /// Distinct stacks (identical samples merged, at most `maxStacks`), each frame `"<image index>:<hex offset>"`,
    /// and `"<symbol>+<offset>"` from `dladdr` beside it (the nearest exported symbol: a hint, not the truth).
    private static func describe(_ samples: [(at: Double, frames: [UInt])]) -> ([[String: Any]], [[String: Any]]) {
        var images: [[String: Any]] = []
        var imageIndex: [UInt: Int] = [:]
        var stacks: [[String: Any]] = []
        var seen: [[UInt]: Int] = [:]
        for s in samples {
            if let i = seen[s.frames] {
                stacks[i]["n"] = (stacks[i]["n"] as? Int ?? 1) + 1
                continue
            }
            guard stacks.count < maxStacks else { continue }
            var frames: [String] = []
            var symbols: [String] = []
            for addr in s.frames {
                var info = Dl_info()
                guard dladdr(UnsafeRawPointer(bitPattern: addr), &info) != 0, let base = info.dli_fbase else {
                    frames.append("?:" + String(addr, radix: 16))
                    symbols.append("?")
                    continue
                }
                let b = UInt(bitPattern: base)
                let index: Int
                if let i = imageIndex[b] {
                    index = i
                } else {
                    index = images.count
                    imageIndex[b] = index
                    var image: [String: Any] = ["base": "0x" + String(b, radix: 16)]
                    if let p = info.dli_fname { image["path"] = String(cString: p) }
                    var uuid = [UInt8](repeating: 0, count: 16)
                    if nib_hang_image_uuid(base, &uuid) == 1 {
                        image["uuid"] = uuid.map { String(format: "%02X", $0) }.joined()
                    }
                    images.append(image)
                }
                frames.append("\(index):" + String(addr &- b, radix: 16))
                if let s = info.dli_sname, let sa = info.dli_saddr {
                    let name = String(cString: s)
                    symbols.append(String(name.prefix(120)) + "+" + String(addr &- UInt(bitPattern: sa)))
                } else {
                    symbols.append("?")
                }
            }
            seen[s.frames] = stacks.count
            stacks.append(["atMs": s.at.rounded(), "n": 1, "frames": frames, "symbols": symbols])
        }
        return (images, stacks)
    }

    private static func debuggerAttached() -> Bool {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return false }
        return info.kp_proc.p_flag & P_TRACED != 0
    }
}
#endif
