import Foundation
import NibInkLab
import NibStroke

/// nib-ink-check: the ink instruments' offline side.
///
///   nib-ink-check check <field folder or chunks...> --out <dir> [--frames <dir>...] [--expect-defect <name>]
///       Runs D1 to D14 on every app launch in the input; writes report.md and report.json. With
///       --expect-defect the exit status is 1 unless the detector for that defect failed (self-test).
///       Otherwise: 0 only when every detector passed on every launch, 1 on any failure, 3 when a
///       detector skipped (judged nothing) and none failed.
///   nib-ink-check decode <field folder or chunks...> --out <dir>
///       Verifies every chunk and writes per launch: header.json, ledger.jsonl (one record per line)
///       and recording.nibinkrec.json (the touches as a nib.inkrec v2 recording for InkReplayDriver).
///   nib-ink-check reference <field folder> --layer <id> --content <id> --out <png>
///       The CPU reference render of the strokes a present lists (harness piece H4).
///   nib-ink-check wet <field folder> --out <dir>
///       Per live stroke: the wet layer's width, transforms, view frame, chunks and boxes against the
///       finished stroke (wet.md); the instrument for a live stroke in the wrong place or too thick.
///   Every command takes `--build <uuid>`: only launches of that build (LC_UUID, the chunk header's
///   `build`); check exits 4 when none is there.
///   nib-ink-check verify <chunks...>
///       Decodes each chunk; prints name, bytes, records; exit 1 on any corrupt chunk.

var args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else {
    print("usage: nib-ink-check check|decode|reference|verify ..."); exit(2)
}
args.removeFirst()

@MainActor func option(_ name: String) -> [String] {
    var out: [String] = []
    var i = 0
    while i < args.count {
        if args[i] == name, i + 1 < args.count { out.append(args[i + 1]); args.removeSubrange(i...(i + 1)) } else { i += 1 }
    }
    return out
}

let outDir = option("--out").first.map { URL(filePath: $0) }
let frameDirs = option("--frames").map { URL(filePath: $0) }
let expect = option("--expect-defect").first
let layerArg = option("--layer").first.flatMap { UInt32($0) }
let contentArg = option("--content").first.flatMap { UInt64($0) }
let buildFilter = option("--build").first?.uppercased()
let inputs = args.map { URL(filePath: $0) }

/// The launches to judge: with `--build <uuid>` only those of that build (another builder's install may
/// have run in between on a shared iPad).
@MainActor func selectedRuns() throws -> [InkRun] {
    let all = try FieldFolder.runs(inputs, frames: frameDirs)
    guard let buildFilter else { return all }
    let mine = all.filter { ($0.header["build"] ?? "").uppercased() == buildFilter }
    print("--build \(buildFilter): \(mine.count) of \(all.count) launches")
    return mine
}

@MainActor func write(_ s: String, _ name: String) {
    guard let outDir else { print(s); return }
    try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
    try? Data(s.utf8).write(to: outDir.appending(path: name))
}

do {
    switch command {
    case "verify":
        var bad = 0
        for f in FieldFolder.chunkFiles(inputs) {
            do {
                let c = try FieldDecoder.decode(file: f)
                print("\(f.lastPathComponent)\t\(c.fileBytes) bytes\t\(c.rawBytes) raw\t\(c.records.count) records\tlaunch \(c.header["launch"] ?? "?")")
            } catch {
                bad += 1
                print("\(f.lastPathComponent)\tCORRUPT \(error)")
            }
        }
        exit(bad == 0 ? 0 : 1)

    case "decode":
        guard let outDir else { print("--out needed"); exit(2) }
        let runs = try selectedRuns()
        for (i, r) in runs.enumerated() {
            let d = outDir.appending(path: "launch-\(i + 1)")
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: r.header, options: [.prettyPrinted, .sortedKeys]).write(to: d.appending(path: "header.json"))
            var lines = ""
            for rec in r.records { lines += LedgerJSON.line(rec) + "\n" }
            try Data(lines.utf8).write(to: d.appending(path: "ledger.jsonl"))
            try r.recording().encoded().write(to: d.appending(path: "recording.nibinkrec.json"))
            let rebuilt = r.strokes.filter { $0.id != nil }.count
            print("launch \(i + 1): \(r.records.count) records, \(r.strokes.count) strokes (\(rebuilt) engine strokes rebuilt), \(r.frames?.count ?? 0) frames -> \(d.path)")
        }

    case "wet":
        guard let outDir else { print("--out needed"); exit(2) }
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        var md = "# Wet layer per live stroke\n\n"
        for (i, r) in try selectedRuns().enumerated() {
            let rows = WetSummary.rows(r)
            md += "## Launch \(i + 1) (\(r.header["device"] ?? "?"))\n\n" + WetSummary.markdown(rows) + "\n"
            print("launch \(i + 1): \(rows.count) live strokes")
        }
        write(md, "wet.md")

    case "reference":
        guard let layerArg, let contentArg, let outDir else { print("--layer, --content and --out needed"); exit(2) }
        for r in try FieldFolder.runs(inputs, frames: frameDirs) {
            guard let p = r.presents[InkRun.Key(layer: layerArg, value: contentArg)] else { continue }
            let strokes = p.strokes.map(r.resolve).compactMap { r.rebuiltByID[$0] }
            let box = p.placement.pageRect
            let k = p.placement.pixelsPerPoint
            let c = ReferenceRenderer.coverage(strokes, box: box, density: k)
            ReferenceRenderer.png(c, to: outDir)
            print("reference of \(strokes.count) of \(p.strokes.count) strokes, \(c.width)x\(c.height) -> \(outDir.path)")
            exit(0)
        }
        print("no such present"); exit(1)

    case "check":
        guard let outDir else { print("--out needed"); exit(2) }
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let runs = try selectedRuns()
        if runs.isEmpty { print("no launch to judge"); exit(buildFilter != nil ? 4 : 3) }
        var md = "# Ink instruments report\n\nInputs: \(inputs.map(\.lastPathComponent).joined(separator: ", "))\n\n"
        var reports: [RunReport] = []
        var selfTestFailed = false
        for (i, r) in runs.enumerated() {
            let ev = outDir.appending(path: "evidence-\(i + 1)")
            try FileManager.default.createDirectory(at: ev, withIntermediateDirectories: true)
            let results = Detectors(evidenceDirectory: ev).run(r)
            let rep = RunReport(run: r, results: results)
            reports.append(rep)
            md += rep.markdown.replacingOccurrences(of: "(evidence: ", with: "(evidence-\(i + 1)/: ") + "\n"
            if let expect, rep.injected == expect, let id = DefectMap.detector[expect],
               results.first(where: { $0.id == id })?.verdict != .fail { selfTestFailed = true }
            print("launch \(i + 1) \(rep.injected.map { "[\($0)] " } ?? "")[live \(rep.livePath)] \(rep.overall.uppercased()): " +
                  results.map { "\($0.id) \($0.verdict == .skip ? "SKIPPED" : $0.verdict.rawValue)" + ($0.coverage.isEmpty ? "" : " (\($0.coverage))") }.joined(separator: ", "))
            if let s = rep.selfTest { print("  self-test: \(s)") }
        }
        write(md, "report.md")
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(reports).write(to: outDir.appending(path: "report.json"))
        print("report: \(outDir.appending(path: "report.md").path)")
        if expect != nil {
            if selfTestFailed || !reports.contains(where: { $0.injected == expect }) { exit(1) }
        } else if reports.contains(where: { $0.overall == "fail" }) {
            exit(1)
        } else if reports.isEmpty || reports.contains(where: { $0.overall != "pass" }) {
            exit(3)  // incomplete: some detector skipped (never green)
        }

    default:
        print("unknown command \(command)"); exit(2)
    }
} catch {
    print("error: \(error)")
    exit(1)
}
