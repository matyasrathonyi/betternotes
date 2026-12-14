/// Energy guards: what keeps the display or the main thread awake, as counters, so an idle
/// regression shows up in a UI test and in the field log instead of on the user's battery.
///
/// The app counts (App/System/EnergyRegistry.swift); this file holds the logic that needs no UIKit: the counts at one
/// moment, the difference between two moments, the test hook line, and when the field log gets an idle report.

/// What the app has counted so far, and what is alive now. Counters (`ticks`, `timers`, `inkFrames`, `wakes`) only
/// grow; the rest is the state at `time`.
public struct EnergyCounts: Sendable, Equatable {
    /// Seconds on a monotonic clock.
    public var time: Double
    /// Display link callbacks so far, by owner.
    public var ticks: [String: Int]
    /// Display links alive and not paused now, by owner.
    public var running: [String: Int]
    /// Update links enabled now, by owner (an enabled link without continuous updates fires only on updates that
    /// happen anyway).
    public var updateEnabled: [String: Int]
    /// Update links enabled and asking for continuous updates now, by owner: these keep the display awake.
    public var updateContinuous: [String: Int]
    /// Repeating timer fires so far, by owner (only the timers that count themselves).
    public var timers: [String: Int]
    /// Ink frames presented so far (`InkSurfaceView.framesPresented`).
    public var inkFrames: Int
    /// Main run loop wake-ups so far, or nil when not counted.
    public var wakes: Int?
    /// Core Animation animations alive now that repeat forever or run longer than a minute, by the owner of their
    /// layer.
    public var infinite: [String: Int]

    public init(time: Double, ticks: [String: Int] = [:], running: [String: Int] = [:],
                updateEnabled: [String: Int] = [:], updateContinuous: [String: Int] = [:],
                timers: [String: Int] = [:], inkFrames: Int = 0, wakes: Int? = nil, infinite: [String: Int] = [:]) {
        self.time = time
        self.ticks = ticks
        self.running = running
        self.updateEnabled = updateEnabled
        self.updateContinuous = updateContinuous
        self.timers = timers
        self.inkFrames = inkFrames
        self.wakes = wakes
        self.infinite = infinite
    }

    // MARK: Test hook line

    /// `ticks=12;running=0;cont=0;enabled=3;eframes=40;inf=0;wakes=88;timers=2;t=12.500;detail=ticks:a/3,b/9|...`:
    /// totals first (what a UI test compares), the owners last.
    public var line: String {
        var s = "ticks=\(ticks.total);running=\(running.total);cont=\(updateContinuous.total);"
        s += "enabled=\(updateEnabled.total);eframes=\(inkFrames);inf=\(infinite.total);"
        s += "wakes=\(wakes ?? -1);timers=\(timers.total);t=\(Self.format(time));"
        let parts = [("ticks", ticks), ("running", running), ("cont", updateContinuous), ("enabled", updateEnabled),
                     ("timers", timers), ("inf", infinite)]
            .filter { !$0.1.isEmpty }
            .map { "\($0.0):" + Self.owners($0.1) }
        s += "detail=" + parts.joined(separator: "|")
        return s
    }

    /// The counts back from `line` (owners included). Nil when a total is missing.
    public init?(line: String) {
        var f: [String: String] = [:]
        for part in line.split(separator: ";") {
            guard let eq = part.firstIndex(of: "=") else { continue }
            f[String(part[..<eq])] = String(part[part.index(after: eq)...])
        }
        guard let t = f["t"].flatMap(Double.init), let frames = f["eframes"].flatMap(Int.init) else { return nil }
        var groups: [String: [String: Int]] = [:]
        for group in (f["detail"] ?? "").split(separator: "|") {
            guard let colon = group.firstIndex(of: ":") else { continue }
            var owners: [String: Int] = [:]
            for item in group[group.index(after: colon)...].split(separator: ",") {
                guard let slash = item.lastIndex(of: "/"), let n = Int(item[item.index(after: slash)...]) else { continue }
                owners[String(item[..<slash])] = n
            }
            groups[String(group[..<colon])] = owners
        }
        let wakes = f["wakes"].flatMap(Int.init)
        self.init(time: t, ticks: groups["ticks"] ?? [:], running: groups["running"] ?? [:],
                  updateEnabled: groups["enabled"] ?? [:], updateContinuous: groups["cont"] ?? [:],
                  timers: groups["timers"] ?? [:], inkFrames: frames, wakes: wakes.flatMap { $0 < 0 ? nil : $0 },
                  infinite: groups["inf"] ?? [:])
    }

    /// `name/count,name/count`, names sorted, with the line's separators in a name turned into `_` (a generic view
    /// class has commas).
    static func owners(_ d: [String: Int]) -> String {
        d.sorted { $0.key < $1.key }.map { "\(safe($0.key))/\($0.value)" }.joined(separator: ",")
    }

    static func safe(_ name: String) -> String {
        String(name.map { ";|,/:=".contains($0) ? "_" : $0 })
    }

    static func format(_ x: Double) -> String {
        let ms = Int((x * 1000).rounded())
        let frac = String(abs(ms) % 1000)
        return "\(ms / 1000).\(String(repeating: "0", count: 3 - frac.count))\(frac)"
    }
}

extension Dictionary where Value == Int {
    var total: Int { values.reduce(0, +) }
}

/// What happened between two counts: the growth of the counters and the state at the end.
public struct EnergyWindow: Sendable, Equatable {
    public let seconds: Double
    /// Display link callbacks in the window, owners with at least one.
    public let ticks: [String: Int]
    /// Timer fires in the window, owners with at least one.
    public let timers: [String: Int]
    public let inkFrames: Int
    /// Main run loop wake-ups in the window, when counted at both ends.
    public let wakes: Int?
    /// State at the end of the window.
    public let running: [String: Int]
    public let updateContinuous: [String: Int]
    public let updateEnabled: [String: Int]
    public let infinite: [String: Int]

    public init(from a: EnergyCounts, to b: EnergyCounts) {
        seconds = max(0, b.time - a.time)
        ticks = Self.growth(a.ticks, b.ticks)
        timers = Self.growth(a.timers, b.timers)
        inkFrames = max(0, b.inkFrames - a.inkFrames)
        if let w0 = a.wakes, let w1 = b.wakes { wakes = max(0, w1 - w0) } else { wakes = nil }
        running = b.running.filter { $0.value > 0 }
        updateContinuous = b.updateContinuous.filter { $0.value > 0 }
        updateEnabled = b.updateEnabled.filter { $0.value > 0 }
        infinite = b.infinite.filter { $0.value > 0 }
    }

    private static func growth(_ a: [String: Int], _ b: [String: Int]) -> [String: Int] {
        var out: [String: Int] = [:]
        for (k, v) in b where v - (a[k] ?? 0) > 0 { out[k] = v - (a[k] ?? 0) }
        return out
    }

    /// What kept the display awake in the window, one short phrase each, owners sorted. Empty when idle is idle.
    /// Timers and wake-ups are reported (`fields`) but are not on this list: a visible caret blinks by design.
    public var awake: [String] {
        var out: [String] = []
        for (k, v) in ticks.sorted(by: { $0.key < $1.key }) { out.append("display link \(k): \(v) frames") }
        for (k, v) in running.sorted(by: { $0.key < $1.key }) where ticks[k] == nil { out.append("display link \(k): \(v) running") }
        for (k, v) in updateContinuous.sorted(by: { $0.key < $1.key }) { out.append("update link \(k): \(v) continuous") }
        if inkFrames > 0 { out.append("ink: \(inkFrames) frames") }
        for (k, v) in infinite.sorted(by: { $0.key < $1.key }) { out.append("animation \(k): \(v) endless") }
        return out
    }

    public var isQuiet: Bool { awake.isEmpty }

    /// The field event's fields: numbers and owner names only.
    public var fields: [String: Any] {
        var f: [String: Any] = ["s": Int(seconds.rounded()), "inkFrames": inkFrames]
        if !ticks.isEmpty { f["linkFrames"] = ticks }
        if !running.isEmpty { f["linksRunning"] = running }
        if !updateContinuous.isEmpty { f["updateContinuous"] = updateContinuous }
        if !updateEnabled.isEmpty { f["updateEnabled"] = updateEnabled }
        if !timers.isEmpty { f["timerFires"] = timers }
        if !infinite.isEmpty { f["endlessAnimations"] = infinite }
        if let wakes { f["wakes"] = wakes }
        return f
    }
}

/// When the field log gets an idle report: once a window (a minute), only when something kept the display awake and
/// nothing was touched for `inputQuiet` seconds, at most `cap` reports a process (then one last report says so).
public struct EnergyReportGate: Sendable {
    public let interval: Double
    public let inputQuiet: Double
    public let cap: Int
    public private(set) var sent = 0

    public init(interval: Double = 60, inputQuiet: Double = 10, cap: Int = 30) {
        self.interval = interval
        self.inputQuiet = inputQuiet
        self.cap = cap
    }

    public enum Decision: Equatable, Sendable {
        case skip
        case report
        /// The last report: the cap is reached and nothing more is written this process.
        case lastReport
    }

    /// `lastInput`: the time of the last touch, key or text change (same clock as the counts), nil if none yet.
    public mutating func decide(_ w: EnergyWindow, now: Double, lastInput: Double?) -> Decision {
        guard sent < cap, !w.isQuiet else { return .skip }
        if let lastInput, now - lastInput < inputQuiet { return .skip }
        sent += 1
        return sent == cap ? .lastReport : .report
    }
}
