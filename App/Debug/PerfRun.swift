import NibPerf
import UIKit

/// DEBUG only: `-NibPerfRun <plan file>` runs the plan's steps once the library is shown and writes one JSON line per
/// result to `<plan file>.out`. Numbers are main-thread
/// CPU time (thread counters, so they hold on a loaded Mac) plus wall time for reference, and the process footprint.
///
/// Plan lines: `wait <s>`, `mem <label>`, `open <path in Documents>`, `type <count> <end|middle|start>`,
/// `scroll <steps> <points per step>`, `librarysearch <text>`, `librarysort`, `libraryscroll <steps> <points per step>`, `quit`.
@MainActor
enum PerfRun {
    #if DEBUG
    private static var plan: URL?
    private static var out: URL?
    private static var mainPort: thread_act_t = 0
    /// Steps that only the current code has (Markdown and text document typing), registered by its own files.
    static var extraSteps: [String: ([Substring]) async -> [String: Any]] = [:]
    #endif

    static func start() {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-NibPerfRun"), i + 1 < args.count, plan == nil else { return }
        let shown = Perf.sinceProcessStart() ?? -1
        plan = URL(fileURLWithPath: args[i + 1])
        out = URL(fileURLWithPath: args[i + 1] + ".out")
        mainPort = mach_thread_self()
        try? FileManager.default.removeItem(at: out!)
        write(["step": "launch", "libraryShownMs": shown, "footprintMB": footprintMB()])
        Task { @MainActor in await run() }
        #endif
    }

    #if DEBUG
    /// Main thread CPU time in ms (user plus system).
    static func mainCPU() -> Double {
        var info = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { thread_info(mainPort, thread_flavor_t(THREAD_BASIC_INFO), $0, &count) }
        }
        guard r == KERN_SUCCESS else { return -1 }
        return Double(info.user_time.seconds + info.system_time.seconds) * 1000
            + Double(info.user_time.microseconds + info.system_time.microseconds) / 1000
    }

    /// The process's physical footprint in MB (what Activity Monitor shows as Memory).
    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return r == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }

    static func write(_ fields: [String: Any]) {
        guard let out, let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]) else { return }
        let line = data + Data("\n".utf8)
        if let h = try? FileHandle(forWritingTo: out) {
            h.seekToEndOfFile(); h.write(line); try? h.close()
        } else {
            try? line.write(to: out)
        }
        NSLog("[NibPerfRun] %@", String(decoding: data, as: UTF8.self))
    }

    private static func run() async {
        guard let plan, let text = try? String(contentsOf: plan, encoding: .utf8) else { write(["error": "no plan"]); return }
        try? await Task.sleep(for: .milliseconds(1500))
        for raw in text.split(separator: "\n") {
            let parts = raw.split(separator: " ")
            guard let cmd = parts.first else { continue }
            let args = Array(parts.dropFirst())
            var result: [String: Any] = ["step": String(cmd)]
            switch cmd {
            case "wait":
                try? await Task.sleep(for: .milliseconds(Int((Double(args.first ?? "1") ?? 1) * 1000)))
                continue
            case "mem":
                result["label"] = args.first.map(String.init) ?? ""
                result["footprintMB"] = footprintMB()
            case "open":
                result.merge(await open(args.map(String.init).joined(separator: " ")), uniquingKeysWith: { $1 })
            case "librarysearch":
                result.merge(librarySearch(String(args.first ?? "note")), uniquingKeysWith: { $1 })
            case "libraryscroll":
                result.merge(await libraryScroll(args), uniquingKeysWith: { $1 })
            case "librarysort":
                result.merge(librarySortCheck(), uniquingKeysWith: { $1 })
            case "quit":
                write(["step": "quit"])
                exit(0)
            default:
                if let step = extraSteps[String(cmd)] {
                    result.merge(await step(args), uniquingKeysWith: { $1 })
                } else {
                    result["error"] = "unknown step"
                }
            }
            write(result)
        }
    }

    /// Main-thread work until the app goes quiet: from now until no frame for `quiet` seconds had more than 2 ms of
    /// main-thread CPU (at most `limit` seconds). Returns busy wall ms (to the last busy frame) and CPU ms.
    static func settle(from t0: CFTimeInterval, cpu0: Double, quiet: Double = 0.6, limit: Double = 20) async -> (wall: Double, cpu: Double) {
        var lastBusy = t0
        var lastCPU = cpu0
        var busyCPU = cpu0
        while true {
            try? await Task.sleep(for: .milliseconds(16))
            let now = CACurrentMediaTime()
            let c = mainCPU()
            if c - lastCPU > 2 { lastBusy = now; busyCPU = c }
            lastCPU = c
            if now - lastBusy > quiet || now - t0 > limit { break }
        }
        return ((lastBusy - t0) * 1000, busyCPU - cpu0)
    }

    /// `librarysearch <text>`: the library's title search (what each keystroke in the search field runs) for every
    /// prefix of `text`, main-thread CPU per keystroke.
    private static func librarySearch(_ text: String) -> [String: Any] {
        guard let store = StorageSession.current?.store else { return ["error": "no store"] }
        var per: [Double] = []
        var hits = 0
        for n in 1...max(1, text.count) {
            let q = String(text.prefix(n))
            let c0 = mainCPU()
            hits = store.sortedSearch(q).count
            per.append(mainCPU() - c0)
        }
        return ["query": text, "items": store.items.count, "hitsLast": hits,
                "cpuPerKeyMedianMs": Perf.percentile(per.sorted(), 0.5), "cpuPerKeyMaxMs": per.max() ?? 0]
    }

    /// `librarysort`: the library's order for every sort and direction against the comparison of whole items it
    /// replaced, and the title search of every one- and two-letter prefix against sorting its hits.
    private static func librarySortCheck() -> [String: Any] {
        guard let store = StorageSession.current?.store else { return ["error": "no store"] }
        let items = store.items
        func reference(_ sort: LibrarySort, _ reversed: Bool) -> [LibraryItem] {
            let ordered = items.sorted { a, b in
                switch sort {
                case .type:
                    if a.isFolder != b.isFolder { return a.isFolder }
                case .modified:
                    let x = a.modified ?? .distantPast, y = b.modified ?? .distantPast
                    if x != y { return x > y }
                case .created:
                    let x = a.created ?? .distantPast, y = b.created ?? .distantPast
                    if x != y { return x > y }
                case .name:
                    break
                }
                let order = a.title.localizedStandardCompare(b.title)
                if order != .orderedSame { return order == .orderedAscending }
                return a.entry.relativePath < b.entry.relativePath
            }
            return reversed ? Array(ordered.reversed()) : ordered
        }
        var orders = 0, orderMismatches = 0
        for sort in LibrarySort.allCases {
            for reversed in [false, true] {
                orders += 1
                if sort.sorted(items, reversed: reversed).map(\.id) != reference(sort, reversed).map(\.id) { orderMismatches += 1 }
            }
        }
        let letters = Set(items.compactMap { $0.title.lowercased().first }).filter(\.isLetter).sorted()
        var queries = letters.map { String($0) }
        for a in letters.prefix(6) { for b in letters.prefix(6) { queries.append(String([a, b])) } }
        var searchMismatches = 0
        for q in queries where store.sortedSearch(q).map(\.id) != store.sorted(store.search(q)).map(\.id) { searchMismatches += 1 }
        return ["items": items.count, "orders": orders, "orderMismatches": orderMismatches,
                "queries": queries.count, "searchMismatches": searchMismatches]
    }

    /// `libraryscroll <steps> <points>`: scrolls the largest scroll view on screen (the library grid) down one step
    /// per 16 ms, main-thread CPU per step.
    private static func libraryScroll(_ args: [Substring]) async -> [String: Any] {
        var best: UIScrollView?
        var views = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).map { $0 as UIView }
        while !views.isEmpty {
            let v = views.removeFirst()
            if let sv = v as? UIScrollView, sv.window != nil, !sv.isHidden, sv.contentSize.height > sv.bounds.height,
               sv.bounds.width * sv.bounds.height > (best.map { $0.bounds.width * $0.bounds.height } ?? 0) { best = sv }
            views += v.subviews
        }
        guard let sv = best else { return ["error": "no scroll view"] }
        let steps = Int(args.first ?? "200") ?? 200
        let dy = CGFloat(Double(args.count > 1 ? String(args[1]) : "60") ?? 60)
        sv.setContentOffset(.zero, animated: false)
        _ = await settle(from: CACurrentMediaTime(), cpu0: mainCPU(), quiet: 0.4)
        var per: [Double] = []
        for _ in 0..<steps {
            let c0 = mainCPU()
            let maxY = max(0, sv.contentSize.height - sv.bounds.height)
            sv.contentOffset.y = min(maxY, sv.contentOffset.y + dy)
            try? await Task.sleep(for: .milliseconds(16))
            per.append(mainCPU() - c0)
            if sv.contentOffset.y >= maxY { break }
        }
        let sorted = per.sorted()
        return ["steps": per.count, "points": dy, "contentHeight": sv.contentSize.height, "view": String(describing: type(of: sv)),
                "cpuPerStepMedianMs": Perf.percentile(sorted, 0.5), "cpuPerStepP95Ms": Perf.percentile(sorted, 0.95),
                "cpuPerStepMaxMs": sorted.last ?? 0, "stepsOver8ms": per.filter { $0 > 8 }.count, "footprintMB": footprintMB()]
    }

    private static func open(_ path: String) async -> [String: Any] {
        guard let store = StorageSession.current?.store, let seam = store.liveSeams.first else { return ["error": "no store"] }
        let url = store.root.documents.appending(path: path)
        let mem0 = footprintMB()
        let t0 = CACurrentMediaTime()
        let cpu0 = mainCPU()
        store.open(url: url, in: seam)
        let (wall, cpu) = await settle(from: t0, cpu0: cpu0)
        return ["path": path, "busyWallMs": wall, "mainCPUMs": cpu, "footprintMB": footprintMB(), "footprintDeltaMB": footprintMB() - mem0]
    }
    #endif
}
