import Darwin
import Foundation
import Testing
import NibMarkdown
@testable import NibVault

/// Speed of the vault index on 2,000 generated linked notes: reading the notes' records, building
/// the index, one note saved (upsert), and Quick Open's fuzzy filter over every title. Thread CPU time.
///
///     NIB_SPEED_BENCH=1 swift test -c release --filter SpeedVaultBench
@Suite(.serialized) struct SpeedVaultBench {
    static var enabled: Bool { ProcessInfo.processInfo.environment["NIB_SPEED_BENCH"] == "1" }

    static func cpuNs() -> UInt64 { clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) }

    static func emit(_ name: String, _ value: Double, _ unit: String, _ extra: [String: Any] = [:]) {
        var l = [Double](repeating: 0, count: 3)
        _ = getloadavg(&l, 3)
        var o: [String: Any] = ["name": name, "value": (value * 1000).rounded() / 1000, "unit": unit, "load1": l[0]]
        for (k, v) in extra { o[k] = v }
        let d = try! JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])
        print("NIBBENCH " + String(decoding: d, as: UTF8.self))
    }

    static func median(_ n: Int, _ body: () -> Void) -> Double {
        var v: [Double] = []
        for _ in 0..<n {
            let a = cpuNs()
            body()
            v.append(Double(cpuNs() - a) / 1e6)
        }
        return v.sorted()[v.count / 2]
    }

    /// A short linked note.
    static func note(_ n: Int, count: Int) -> (path: String, text: String) {
        var body = ["---", "tags: [area\(n % 20), gen]", "created: 2026-12-0\(1 + n % 9)", "---", "", "# Note \(n)", ""]
        for k in 0..<8 {
            body.append("Line \(k) of note \(n) with **bold** and a [[Note \((n * 7 + k) % count)]] link and #tag\(k).")
            body.append("")
            if k == 3 { body += ["- see [[Note \((n + 1) % count)]]", "- and [[Note \((n + 13) % count)#Section]]", "", "![[img-\(n % 20).png]]", ""] }
        }
        return ("Area \(n % 20)/Note \(n).md", body.joined(separator: "\n"))
    }

    @Test(.enabled(if: SpeedVaultBench.enabled)) func vault2000() {
        let count = 2000
        let files = (0..<count).map { Self.note($0, count: count) }
        let p: [String: Any] = ["notes": count]
        var notes: [VaultNote] = []
        Self.emit("vault.records", Self.median(3) { notes = files.map { VaultNote(path: $0.path, text: $0.text) } }, "ms", p)
        let attachments = (0..<20).map { "img-\($0).png" }
        var index = VaultIndex()
        Self.emit("vault.indexBuild", Self.median(3) { index = VaultIndex(notes: notes, attachments: attachments) }, "ms", p)
        let saved = files[1000]
        Self.emit("vault.upsertSaved", Self.median(9) {
            index.upsert(VaultNote(path: saved.path, text: saved.text + "\nmore [[Note 5]]"))
        }, "ms", p)
        let titles = files.map { VaultPath.title(of: $0.path) } + (0..<1000).map { "Item \($0)" }
        for q in ["n", "note 1", "nte19"] {
            var hits = 0
            let ms = Self.median(9) {
                hits = titles.compactMap { VaultCompletion.fuzzyScore(q, $0) }.count
            }
            Self.emit("vault.fuzzyFilter", ms, "ms", ["titles": titles.count, "query": q, "hits": hits])
        }
    }
}
