import Foundation
import NibStroke

/// Loads a pulled Field folder (chunks plus `frames/`) into one `InkRun` per app launch.
public enum FieldFolder {
    public static func chunkFiles(_ inputs: [URL]) -> [URL] {
        var out: [URL] = []
        let fm = FileManager.default
        for u in inputs {
            var dir: ObjCBool = false
            guard fm.fileExists(atPath: u.path, isDirectory: &dir) else { continue }
            if dir.boolValue {
                let items = (try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: nil)) ?? []
                out += items.filter { $0.pathExtension == "nibfield" || $0.lastPathComponent.hasSuffix(".nibfield.open") }
            } else {
                out.append(u)
            }
        }
        return out.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Chunks grouped by launch, in time order; each with the frame folders of that launch.
    public static func runs(_ inputs: [URL], frames extra: [URL] = []) throws -> [InkRun] {
        let files = chunkFiles(inputs)
        var byLaunch: [String: [FieldChunk]] = [:]
        var order: [String] = []
        for f in files {
            let c = try FieldDecoder.decode(file: f)
            let launch = c.header["launch"] ?? f.lastPathComponent
            if byLaunch[launch] == nil { order.append(launch) }
            byLaunch[launch, default: []].append(c)
        }
        let fm = FileManager.default
        var frameDirs: [URL] = extra
        for u in inputs {
            let fd = u.appending(path: "frames")
            if let items = try? fm.contentsOfDirectory(at: fd, includingPropertiesForKeys: nil) { frameDirs += items }
        }
        return order.map { launch in
            let chunks = byLaunch[launch]!.sorted { (Int($0.header["chunk"] ?? "0") ?? 0) < (Int($1.header["chunk"] ?? "0") ?? 0) }
            let dirs = frameDirs.filter { $0.lastPathComponent.contains(launch) || extra.contains($0) }
            let frames = dirs.isEmpty ? nil : FrameSet(directories: dirs)
            return InkRun(label: launch, chunks: chunks, frames: frames)
        }
    }
}

/// Which detector each injected defect must make fail (harness piece H5).
public enum DefectMap {
    public static let detector: [String: String] = [
        "gap": "D1", "double": "D2", "pop": "D3", "shift": "D4", "flicker": "D5", "stale": "D6", "blur": "D7",
        "blank": "D8", "seam": "D9", "misreg": "D10", "pacing": "D11", "latency": "D12", "idle": "D13",
        "nevershown": "D14", "camjump": "D15", "nodrawable": "D10",
    ]
}

public struct RunReport: Codable, Sendable {
    public var label: String
    public var device: String
    public var build: String
    public var injected: String?
    public var records: Int
    public var frames: Int
    public var seconds: Double
    public var results: [DetectorResult]
    /// For an injected run: whether the detector for that defect failed (the self-test).
    public var selfTest: String?
    public var costs: [String: Double]
    /// The live stroke path the app ran (`-inkLivePath` / saved setting, from the chunk header).
    public var livePath: String
    /// `pass` only when every detector passed; `fail` when any failed; otherwise `incomplete` (some
    /// skipped: a skipped detector judged nothing and never counts as a pass).
    public var overall: String
    public var skipped: [String]

    public init(run r: InkRun, results: [DetectorResult]) {
        label = r.label
        device = "\(r.header["device"] ?? "?"), \(r.header["os"] ?? "?")"
        build = r.header["build"] ?? "?"
        injected = r.injectedDefect
        records = r.records.count
        frames = r.frames?.count ?? 0
        let times = r.records.map(\.time)
        seconds = (times.max() ?? 0) - (times.min() ?? 0)
        self.results = results
        livePath = r.livePath
        skipped = results.filter { $0.verdict == .skip }.map { "\($0.id): \($0.basis)" }
        overall = results.contains { $0.verdict == .fail } ? "fail" : (skipped.isEmpty && !results.isEmpty ? "pass" : "incomplete")
        if let d = injected, let id = DefectMap.detector[d] {
            let v = results.first { $0.id == id }?.verdict
            selfTest = v == .fail ? "\(id) failed on injected \(d): detector proven" : "\(id) did NOT fail on injected \(d) (\(v?.rawValue ?? "missing"))"
        }
        var kinds: [String: Double] = [:]
        for rec in r.records {
            let k: String = switch rec.record {
            case .present: "present"
            case .touch: "touch"
            case .commit: "commit"
            case .wetState: "wetState"
            case .camera: "camera"
            case .event: "event"
            default: "other"
            }
            kinds["records." + k, default: 0] += 1
        }
        // The stream's running cost totals (the last `cost` event of the launch).
        var last: [String: Any]?
        for rec in r.records {
            if case .event(let name, _) = rec.record, name == "cost" {
                last = rec.record.json
            }
        }
        if let c = last {
            func num(_ k: String) -> Double { (c[k] as? Double) ?? Double((c[k] as? Int) ?? 0) }
            let mainMs = num("mainMs")
            let presents = max(kinds["records.present"] ?? 0, 1)
            kinds["instrument.mainMs"] = mainMs
            kinds["instrument.mainSections"] = num("sections")
            kinds["instrument.mainMsPerPresent"] = mainMs / presents
            kinds["instrument.mainMsPerCommit"] = mainMs / max(kinds["records.commit"] ?? 0, 1)
            kinds["stream.rawBytes"] = num("rawBytes")
            kinds["stream.packedBytes"] = num("packedBytes")
            kinds["stream.drains"] = num("drains")
            kinds["stream.idleWakeups"] = num("idleWakeups")
            kinds["stream.dropped"] = num("dropped")
            let minutes = seconds / 60
            if minutes > 0 {
                kinds["stream.packedBytesPerMinute"] = num("packedBytes") / minutes
                kinds["stream.rawBytesPerMinute"] = num("rawBytes") / minutes
            }
        }
        // GPU time per shown frame (the ledger's gpu records, joined to presents by layer and content).
        for (name, input) in [("gpu.input", true), ("gpu.other", false)] {
            let ms = r.gpuMilliseconds(input: input).sorted()
            guard !ms.isEmpty else { continue }
            kinds[name + ".frames"] = Double(ms.count)
            kinds[name + ".p50Ms"] = Self.percentile(ms, 0.50)
            kinds[name + ".p95Ms"] = Self.percentile(ms, 0.95)
            kinds[name + ".maxMs"] = ms.last!
        }
        costs = kinds
    }

    /// Nearest-rank percentile of sorted values.
    static func percentile(_ sorted: [Double], _ q: Double) -> Double {
        sorted[min(sorted.count - 1, max(0, Int((q * Double(sorted.count)).rounded(.up)) - 1))]
    }

    /// Detectors that passed on part of what was there (judged less than the total).
    public var partial: [String] { results.filter { $0.verdict == .pass && $0.partial }.map { "\($0.id) \($0.coverage)" } }

    public var markdown: String {
        var s = "## Run \(label)\n\n"
        s += "- Device: \(device), build \(build)\n- Records: \(records) over \(String(format: "%.1f", seconds)) s; ring frames: \(frames)\n"
        s += "- Live path: \(livePath)\n"
        s += "- Overall: **\(overall.uppercased())**" + (skipped.isEmpty ? "" : " (\(skipped.count) detectors skipped: they judged nothing; not a pass)") + "\n"
        if !partial.isEmpty { s += "- Passed on part of the run (judged/total): \(partial.joined(separator: ", "))\n" }
        if let injected { s += "- Injected defect: `\(injected)`\n" }
        if let selfTest { s += "- Self-test: \(selfTest)\n" }
        if let ms = costs["instrument.mainMs"] {
            s += String(format: "- Instrument cost: main thread %.1f ms in all (%.3f ms per present, %.3f ms per main run loop turn that wrote records); stream %.0f KB packed (%.0f KB raw), %.0f KB per minute packed; %.0f drains, %.0f idle wake-ups, %.0f bytes dropped\n",
                        ms, costs["instrument.mainMsPerPresent"] ?? 0, costs["instrument.mainMsPerCommit"] ?? 0,
                        (costs["stream.packedBytes"] ?? 0) / 1024, (costs["stream.rawBytes"] ?? 0) / 1024,
                        (costs["stream.packedBytesPerMinute"] ?? 0) / 1024, costs["stream.drains"] ?? 0,
                        costs["stream.idleWakeups"] ?? 0, costs["stream.dropped"] ?? 0)
        }
        if let n = costs["gpu.input.frames"] {
            s += String(format: "- GPU time of live stroke frames: p50 %.2f ms, p95 %.2f ms, max %.2f ms over %.0f frames",
                        costs["gpu.input.p50Ms"] ?? 0, costs["gpu.input.p95Ms"] ?? 0, costs["gpu.input.maxMs"] ?? 0, n)
            if let m = costs["gpu.other.frames"] {
                s += String(format: "; other frames p50 %.2f ms, p95 %.2f ms over %.0f", costs["gpu.other.p50Ms"] ?? 0,
                            costs["gpu.other.p95Ms"] ?? 0, m)
            }
            s += "\n"
        }
        s += "\n| Detector | Verdict | Judged | Count | Basis | First findings |\n|---|---|---|---|---|---|\n"
        for r in results {
            let f = r.findings.prefix(3).joined(separator: "; ").replacingOccurrences(of: "|", with: "/")
            let ev = r.evidence.isEmpty ? "" : " (evidence: \(r.evidence.joined(separator: ", ")))"
            // A detector that judged part of what was there says so: PASS (partial), never a silent pass.
            let v = r.verdict == .skip ? "SKIPPED" : r.verdict.rawValue.uppercased() + (r.verdict == .pass && r.partial ? " (partial)" : "")
            s += "| \(r.id) \(r.name) | \(v) | \(r.coverage.isEmpty ? "n/a" : r.coverage) | \(r.count) | \(r.basis) | \(f)\(ev) |\n"
        }
        return s
    }
}
