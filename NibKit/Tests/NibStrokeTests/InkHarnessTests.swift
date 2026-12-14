import Testing
import Foundation
import CoreGraphics
@testable import NibStroke

/// Ink harness: recording format v2, the pencil-like synthetic corpus, the climb detector and
/// the offline feel report. `NIB_INK_REPORT_DIR` (optional) receives `feel-<variant>.json`; `NIB_INK_FIXTURES`
/// (optional) is a folder of `.nibinkrec.json` recordings replayed with the corpus.
@Suite struct InkHarnessTests {
    static var reportDir: URL? {
        ProcessInfo.processInfo.environment["NIB_INK_REPORT_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    @Test func formatV2RoundTripsAndReadsV1() throws {
        let e = InkRecording.Event(kind: .update, phase: "moved", handledAt: 1, t: 0.9, x: 1, y: 2, force: 0.5,
                                   estimationIndex: 3, roll: 0.4, majorRadius: 5.1, radiusTolerance: 1.2,
                                   props: ["force", "roll"])
        let hover = InkRecording.Event(kind: .hover, phase: "regionMoved", handledAt: 2, t: 2, x: 3, y: 4, zOffset: 0.3)
        let r = InkRecording(device: "test", pageScale: 1,
                             strokes: [.init(tool: "ballPen", width: 1, rgba: [0, 0, 0, 1], stabilization: 0,
                                             touchType: "pencil", events: [e])], hover: [hover])
        let back = try InkRecording.decode(try r.encoded())
        #expect(back == r)
        #expect(back.formatVersion == 2)
        let v1 = #"{"format":"nib.inkrec","formatVersion":1,"device":"d","pageScale":1,"strokes":[{"tool":"ballPen","width":1,"rgba":[0,0,0,1],"stabilization":0,"touchType":"pencil","events":[{"kind":"sample","phase":"began","handledAt":1,"t":1,"x":0,"y":0}]}]}"#
        let old = try InkRecording.decode(Data(v1.utf8))
        #expect(old.formatVersion == 1 && old.hover == nil && old.strokes[0].events[0].roll == nil)
    }

    @Test func climbSeesEngineOnesBackpressureAndNotAFlatLine() {
        // Engine 1: about 19 ms at the start, about 47 ms by the end of a 1 s stroke.
        let rising = (0..<120).map { InkMetrics.LatencyFrame(elapsed: Double($0) / 120, ms: 19 + 28 * Double($0) / 120) }
        let c = InkMetrics.climb(rising)
        #expect(c.rise > 10 && c.slopeMsPerSecond > 20)
        let flat = (0..<120).map { InkMetrics.LatencyFrame(elapsed: Double($0) / 120, ms: $0 % 2 == 0 ? 10 : 18) }
        let f = InkMetrics.climb(flat)
        #expect(abs(f.rise) < 1 && abs(f.slopeMsPerSecond) < 2)
    }

    @Test func pencilLikeCorpusIsDeliveredLikeAPencil() {
        let r = SyntheticInk.pencilLikeRecording()
        #expect(r.strokes.count == SyntheticInk.corpus.count)
        for s in r.strokes {
            let samples = s.events.filter { $0.kind == .sample }
            // Two samples per event at most, handled after their time, sorted by handling.
            #expect(zip(s.events, s.events.dropFirst()).allSatisfy { $0.handledAt <= $1.handledAt })
            #expect(samples.allSatisfy { $0.handledAt > $0.t })
            #expect(Set(samples.map(\.handledAt)).count >= (samples.count + 1) / 2)
            #expect(s.events.contains { $0.kind == .update })
        }
    }

    @Test func feelReportOnTheCorpus() throws {
        var recordings = [("synthetic", SyntheticInk.pencilLikeRecording())]
        if let dir = ProcessInfo.processInfo.environment["NIB_INK_FIXTURES"] {
            let url = URL(fileURLWithPath: dir, isDirectory: true)
            for f in (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
            where f.lastPathComponent.hasSuffix(".nibinkrec.json") {
                if let r = try? InkRecording.decode(Data(contentsOf: f)) { recordings.append((f.lastPathComponent, r)) }
            }
        }
        let variants: [(String, Double?, Bool)] = [("stab0-pred", 0, true), ("stab0-nopred", 0, false),
                                                   ("stab50-pred", 0.5, true)]
        for (name, rec) in recordings {
            for (variant, stab, pred) in variants {
                let report = InkMetrics.report(rec, variant: variant, style: { s in
                    var st = InkMetrics.style(of: s)
                    if let stab { st.stabilization = stab }
                    return st
                }, usePrediction: pred)
                #expect(!report.strokes.isEmpty)
                // The live line never strays far from the final one, and nothing jumps at lift on the
                // synthetic corpus (the engine draws the lift's samples exactly).
                if name == "synthetic" {
                    #expect(report.liftSnap.max < 0.5, "\(variant) lift snap \(report.liftSnap)")
                    #expect(report.tipOffPath.max.isFinite)
                    // The ball pen ignores late force: no width change.
                    #expect(report.lateUpdateWidthChange.max == 0)
                    if pred { #expect(report.predictionError.n > 0) }
                }
                if let dir = Self.reportDir {
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    let e = JSONEncoder()
                    e.outputFormatting = [.prettyPrinted, .sortedKeys]
                    try e.encode(report).write(to: dir.appending(path: "feel-\(name)-\(variant).json"))
                }
            }
        }
    }}
