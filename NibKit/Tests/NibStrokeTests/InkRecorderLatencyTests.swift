import Testing
import Foundation
@testable import NibStroke

/// Recorder late values and honest latency attribution.
///
/// Real session files (handwriting) are never committed. Tests that use them read a local research folder
/// (or `NIB_INK_SESSION_DIR`) and skip when it is missing.
@Suite struct InkRecorderLatencyTests {
    static var sessionDir: URL {
        if let d = ProcessInfo.processInfo.environment["NIB_INK_SESSION_DIR"] { return URL(fileURLWithPath: d, isDirectory: true) }
        return URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "research/ink/r2/session-2026-11-09", directoryHint: .isDirectory)
    }

    static func sessionFile(_ name: String) -> URL? {
        let url = sessionDir.appending(path: name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// The recorded live report re-summarised: the analyst's PencilKit-only line (10.17 ms p50, 1500
    /// frames, 61.5% at about 10 ms) and the unknown layer's 1008 frames moved out of it.
    @Test(.enabled(if: sessionFile("20261109-214002-live.json") != nil))
    func sessionReSummaryGivesPencilKitAlone() throws {
        let data = try Data(contentsOf: Self.sessionFile("20261109-214002-live.json")!)
        let lines = try InkLatencyAttribution.lines(reportJSON: data)
        let by = Dictionary(uniqueKeysWithValues: lines.map { ($0.source, $0) })
        for l in lines { print("[s1b] \(l.description)") }
        let pk = try #require(by["pencilkit"])
        #expect(pk.latency.n == 1500)
        #expect(abs(pk.latency.p50 - 10.17) < 0.005, "PencilKit p50 \(pk.latency.p50)")
        #expect(abs(pk.latency.p90 - 19.31) < 0.02, "PencilKit p90 \(pk.latency.p90)")
        #expect(abs(pk.buckets[0] - 0.615) < 0.002, "share at ~10 ms \(pk.buckets[0])")
        let engine = try #require(by["engine"])
        #expect(engine.latency.n == 1014 && abs(engine.latency.p50 - 14.25) < 0.005)
        #expect(by["other-metal"]?.latency.n == 1008)
    }

    /// An engine-only run has no `pencilkit` line, even when an unregistered Metal layer drew.
    @Test func engineOnlyRunHasNoPencilKitFrames() {
        let f = [InkMetrics.LatencyFrame(elapsed: 0, ms: 14.2), .init(elapsed: 0.01, ms: 14.2)]
        let strokes = [
            InkLatencyAttribution.StrokeInput(stroke: 1, owner: "engine", sources: [
                .init(source: "engine", frames: f), .init(source: "pencilkit", frames: f),
                .init(source: "engine-probe", frames: f),
            ]),
            // Old reports: no owner, inferred from the engine frames.
            InkLatencyAttribution.StrokeInput(stroke: 2, owner: nil, sources: [
                .init(source: "engine", frames: f), .init(source: "pencilkit", frames: f),
            ]),
        ]
        let keys = Set(InkLatencyAttribution.lines(strokes).map(\.source))
        #expect(keys == ["engine", "engine-probe", "other-metal"])
        let pkOnly = InkLatencyAttribution.lines([.init(stroke: 3, owner: nil, sources: [.init(source: "pencilkit", frames: f)])])
        #expect(pkOnly.map(\.source) == ["pencilkit"])
        #expect(InkLatencyAttribution.buckets([10, 14, 18, 22, 27, 31]) == [1, 1, 1, 1, 1, 1].map { $0 / 6.0 })
    }

    /// Recordings made after the fix (they carry `pageScale` per stroke): at least 95% of update events
    /// carry a force value. The earlier recording (before the fix) carries none, which this documents.
    @Test func recordedUpdatesCarryLateValues() throws {
        var files: [URL] = []
        for dir in [Self.sessionDir] + (ProcessInfo.processInfo.environment["NIB_INK_FIXTURES"].map { [URL(fileURLWithPath: $0)] } ?? []) {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
            files += names.filter { $0.hasSuffix(".nibinkrec.json") }.map { dir.appending(path: $0) }
        }
        for url in files {
            let r = try InkRecording.decode(Data(contentsOf: url))
            let updates = r.strokes.flatMap(\.events).filter { $0.kind == .update }
            guard !updates.isEmpty else { continue }
            let withForce = Double(updates.filter { $0.force != nil }.count) / Double(updates.count)
            let fixed = r.strokes.contains { $0.pageScale != nil }
            print("[s1b] \(url.lastPathComponent): \(updates.count) updates, \(Int(withForce * 100))% with force, after fix 1: \(fixed)")
            if fixed {
                #expect(withForce >= 0.95, "\(url.lastPathComponent): \(withForce)")
            } else {
                #expect(withForce == 0, "pre-fix recording unexpectedly has late force")
            }
        }
        // Format: the new per-stroke members round-trip and old files read without them.
        let s = InkRecording.Stroke(tool: "pencilKit", width: 1.8, rgba: [0.118, 0.106, 0.106, 1], stabilization: 0,
                                    touchType: "pencil", events: [], pageScale: 1.0782, inkType: "monoline",
                                    canvasRGBA: [0.894, 0.886, 0.863, 1])
        let r = InkRecording(device: "t", pageScale: 1, strokes: [s])
        #expect(try InkRecording.decode(r.encoded()) == r)
    }

    /// Fix 4: the engine's ball pen width follows PencilKit's measured on-screen width per slot, clamped
    /// to the monoline range like `pkTool`.
    @Test func ballPenWidthMatchesPencilKitAndClamps() {
        #expect(BallPenSlots.lineWidth(slot: 4.5) == BallPenSlots.lineWidth(slot: 4.0))
        #expect(BallPenSlots.lineWidth(slot: 14) == BallPenSlots.lineWidth(slot: 4.0))
        #expect(BallPenSlots.lineWidth(slot: 0.1) == BallPenSlots.lineWidth(slot: 0.5))
        for (slot, width) in BallPenSlots.measured {
            #expect(abs(BallPenSlots.lineWidth(slot: slot) - width) < 1e-9)
            // PencilKit's law on the device: twice the tool width (within 0.035 pt).
            #expect(abs(width - 2 * slot) < 0.035)
        }
        let mid = BallPenSlots.lineWidth(slot: 2.25)
        #expect(mid > 3.578 && mid < 5.431)
    }
}
