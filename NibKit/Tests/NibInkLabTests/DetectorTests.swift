import XCTest
import CoreGraphics
import NibStroke
@testable import NibInkLab

/// Host self-tests of the detectors (harness piece H5 on synthetic ledgers): a clean session passes,
/// and each defect, written into the ledger the way the app would record it, fails its detector.
final class DetectorTests: XCTestCase {
    static let page: UInt64 = 0xABCD
    let wet: UInt32 = 1, area: UInt32 = 2, area2: UInt32 = 3, clock: UInt32 = 4
    let cam = Camera(page: page, visible: CGRect(x: 0, y: 0, width: 600, height: 800), scale: 1)
    let place = Placement(pageRect: CGRect(x: 0, y: 0, width: 600, height: 800), pixelsPerPoint: 2)

    /// A writing session: `n` strokes drawn at 60 Hz, each settles 0.35 s after its lift: the finished
    /// area presents it and the wet surface drops it in the same turn. Then 6 s idle.
    struct Script {
        var gapAtSettle = false
        var doubleAtSettle = false
        var staleOnNext = false
        var idlePresents = false
        var blankRender = false
        var misplacedArea = false
        var stall = false
        var slowFrames = false
        var zoom = false
    }

    func session(_ s: Script = Script(), strokes n: Int = 4) -> InkRun {
        var e = FieldEncoder()
        var t = 100.0
        let period = 1.0 / 60
        e.layer(wet, .wet, page: Self.page, time: t)
        e.layer(area, .finished, page: Self.page, time: t)
        e.change(area, .created, placement: place, time: t)
        e.change(area, .added, placement: place, time: t)
        e.camera(cam, gesture: .layout, time: t)
        e.commit(time: t)
        var finished: [UInt64] = []
        var wetIDs: [UInt64] = []
        var wetSeq: UInt64 = 0, finSeq: UInt64 = 0
        var left: [UInt64] = []
        for k in 0..<n {
            let live = UInt64(k + 1)
            let final = UInt64(0x8000_0000_0000_1000) + UInt64(k)
            e.strokeInfo(final, page: Self.page, bounds: CGRect(x: 50, y: 50 + 30 * Double(k), width: 300, height: 4), time: t)
            if s.staleOnNext, k == 2, let back = left.first { wetIDs.insert(back, at: 0) }
            for f in 0..<20 {
                t += period
                let touch = FieldRecord.Touch(page: Self.page, pageScale: 1, phase: f == 0 ? 0 : (f == 19 ? 3 : 1), type: 0, kind: 0,
                                              engine: true, touch: UInt32(k + 1), t: t - 0.004, x: 50 + Double(f) * 15, y: 52 + 30 * Double(k))
                e.touch(touch, time: t - 0.003)
                if s.stall, f == 10 { t += 0.08 }
                let commitAt = t + (s.slowFrames ? 0.03 : 0.002)
                wetSeq += 1
                e.present(wet, seq: wetSeq, content: wetSeq, strokes: wetIDs + [live], camera: cam, placement: place, time: commitAt)
                e.commit(time: commitAt + 0.0005)
            }
            e.alias(live: live, stroke: final, time: t)
            wetIDs.append(live)
            // Settle 0.35 s later.
            t += 0.35
            finSeq += 1
            finished.append(final)
            if s.gapAtSettle {
                wetIDs.removeAll { $0 == live }
                wetSeq += 1
                e.present(wet, seq: wetSeq, content: wetSeq, strokes: wetIDs, camera: cam, placement: place, time: t)
                e.commit(time: t + 0.0005)
                t += period
            }
            let shown: [UInt64] = s.blankRender && k == 2 ? [] : finished
            var p = place
            if s.misplacedArea { p.transform = [1, 0, 0, 1, 0, 3] }
            e.present(area, seq: finSeq, content: finSeq, strokes: shown, camera: cam, placement: p,
                      flags: shown.isEmpty ? [.transaction, .empty] : [.transaction], time: t)
            if s.blankRender, k == 2 {
                e.commit(time: t + 0.001)
                t += period
                finSeq += 1
                e.present(area, seq: finSeq, content: finSeq, strokes: finished, camera: cam, placement: place, time: t)
            }
            if !s.gapAtSettle {
                if s.doubleAtSettle { e.commit(time: t + 0.001); t += 4 * period }
                wetIDs.removeAll { $0 == live }
                left.append(live)  // the app re-shows a stale group under its live serial
                wetSeq += 1
                e.present(wet, seq: wetSeq, content: wetSeq, strokes: wetIDs, camera: cam, placement: place, time: t + 0.0001)
            }
            e.commit(time: t + 0.001)
            t += 0.1
        }
        if s.zoom {
            for i in 1...10 {
                t += period
                e.camera(Camera(page: Self.page, visible: cam.visible, scale: 1 + 0.1 * Double(i)), gesture: .pinch, time: t)
                e.commit(time: t + 0.001)
            }
            t += period
            e.camera(Camera(page: Self.page, visible: cam.visible, scale: 2), gesture: .bake, time: t)
            e.commit(time: t + 0.001)
            // The sharp render lands 0.1 s later.
            t += 0.1
            finSeq += 1
            e.present(area, seq: finSeq, content: finSeq, strokes: finished, camera: Camera(page: Self.page, visible: cam.visible, scale: 2),
                      placement: Placement(pageRect: place.pageRect, pixelsPerPoint: 4), time: t)
            e.commit(time: t + 0.001)
        }
        // Idle.
        for i in 0..<6 {
            t += 1
            if s.idlePresents, i >= 3 {
                finSeq += 1
                e.present(area, seq: finSeq, content: finSeq, strokes: finished, camera: cam, placement: place, flags: [.full], time: t)
                e.commit(time: t + 0.001)
            }
        }
        let data = e.chunk(header: ["format": "nib.field", "launch": "test", "device": "test (simulator)",
                                    "screen": ["scale": 2, "maxFPS": 60]])
        let chunk = try! FieldDecoder.decode(data)
        return InkRun(label: "test", chunks: [chunk])
    }

    func verdicts(_ r: InkRun) -> [String: DetectorResult.Verdict] {
        Dictionary(uniqueKeysWithValues: Detectors().run(r).map { ($0.id, $0.verdict) })
    }

    func testDecoderRoundTrip() throws {
        let r = session()
        XCTAssertGreaterThan(r.records.count, 100)
        XCTAssertEqual(r.alias.count, 4)
        XCTAssertEqual(r.screenScale, 2)
        XCTAssertEqual(r.maxFPS, 60)
        guard case .touch(let t) = r.records.first(where: { if case .touch = $0.record { true } else { false } })!.record else { return XCTFail() }
        XCTAssertEqual(t.x, 50, accuracy: 1e-9)
    }

    func testCleanSessionPassesLedgerDetectors() {
        let v = verdicts(session())
        for id in ["D1", "D2", "D6", "D8", "D10", "D11", "D12", "D13"] {
            XCTAssertEqual(v[id], .pass, "\(id) on a clean session")
        }
        XCTAssertEqual(v["D7"], .skip, "no zoom in a clean session")
    }

    func testGapFailsD1() { XCTAssertEqual(verdicts(session(Script(gapAtSettle: true)))["D1"], .fail) }
    func testDoubleFailsD2() { XCTAssertEqual(verdicts(session(Script(doubleAtSettle: true)))["D2"], .fail) }
    func testStaleFailsD6() { XCTAssertEqual(verdicts(session(Script(staleOnNext: true)))["D6"], .fail) }
    func testIdleFailsD13() { XCTAssertEqual(verdicts(session(Script(idlePresents: true)))["D13"], .fail) }
    /// A notebook opened at launch shows its ink once with no input before it (only layout camera changes):
    /// not idle. Presents after that with no input still are.
    func testPageOpenedWithInkIsNotIdleButLaterPresentsAre() {
        func run(extra: Bool) -> DetectorResult.Verdict {
            var e = FieldEncoder()
            e.layer(area, .finished, page: Self.page, time: 0)
            e.present(area, seq: 1, content: 1, strokes: [1, 2], camera: cam, placement: place, time: 10)
            e.commit(time: 10.001)
            // A scroll step: the present comes 30 us before its camera record. Not idle.
            e.present(area, seq: 2, content: 2, strokes: [1, 2], camera: cam, placement: place, time: 15)
            e.camera(cam, gesture: .scroll, time: 15.00003)
            e.commit(time: 15.001)
            if extra {
                e.present(area, seq: 3, content: 3, strokes: [1, 2], camera: cam, placement: place, time: 20)
                e.commit(time: 20.001)
            }
            let r = InkRun(label: "o", chunks: [try! FieldDecoder.decode(e.chunk(header: ["launch": "o"]))])
            return Detectors().d13(r).verdict
        }
        XCTAssertEqual(run(extra: false), .pass)
        XCTAssertEqual(run(extra: true), .fail)
    }
    /// A scroll settling back from the page edge is recorded as layout camera changes that move the camera:
    /// right after the scroll they are input and its presents are not idle. Layout records that repeat the
    /// camera do not excuse a present, and layout moves with no gesture before them do not
    /// either.
    func testLayoutThatMovesTheCameraIsInput() {
        func run(moves: Bool, scrolled: Bool = true) -> DetectorResult.Verdict {
            var e = FieldEncoder()
            e.layer(area, .finished, page: Self.page, time: 0)
            e.present(area, seq: 1, content: 1, strokes: [1], camera: cam, placement: place, time: 1)
            e.camera(cam, gesture: .layout, time: 1.0001)
            e.commit(time: 1.001)
            // The scroll that ends at the page edge, then its settle steps (layout, within 1 s of it), then a
            // present 2.9 s after the last settle step: not idle only when the settle steps were input.
            if scrolled { e.camera(cam, gesture: .scroll, time: 6.3) }
            var c = cam
            for k in 1...5 {
                if moves { c.visible.origin.y += 10 }
                let at = 6.3 + Double(k) * 0.18
                e.present(area, seq: UInt64(k + 1), content: UInt64(k + 1), strokes: [1], camera: c, placement: place, time: at)
                e.camera(c, gesture: .layout, time: at + 0.0001)
                e.commit(time: at + 0.001)
            }
            e.present(area, seq: 7, content: 7, strokes: [1], camera: c, placement: place, time: 10.1)
            e.commit(time: 10.101)
            let r = InkRun(label: "y", chunks: [try! FieldDecoder.decode(e.chunk(header: ["launch": "y"]))])
            return Detectors().d13(r).verdict
        }
        XCTAssertEqual(run(moves: true), .pass)
        XCTAssertEqual(run(moves: false), .fail)
        XCTAssertEqual(run(moves: true, scrolled: false), .fail, "layout moves with no gesture before them are not input")
    }

    /// D2 on the core's one layer: a stroke listed twice in one surface present is a double draw.
    func testSurfaceDoubleFailsD2() {
        func run(double: Bool) -> DetectorResult.Verdict {
            var e = FieldEncoder()
            e.layer(wet, .surface, page: Self.page, time: 0)
            let id: UInt64 = 0x8000_0000_0000_0001
            e.present(wet, seq: 1, content: 1, strokes: double ? [id, id] : [id], camera: cam, placement: place, time: 1)
            e.commit(time: 1.001)
            let r = InkRun(label: "d", chunks: [try! FieldDecoder.decode(e.chunk(header: ["launch": "d"]))])
            return Detectors().d2(r).verdict
        }
        XCTAssertEqual(run(double: false), .pass)
        XCTAssertEqual(run(double: true), .fail)
    }

    /// D11: a gap in the samples themselves (nothing to draw) is not a missed frame; a frame that comes
    /// late after a sample was taken is.
    func testInputGapIsNotAMissedFrame() {
        func run(stallApp: Bool) -> DetectorResult.Verdict {
            var e = FieldEncoder()
            e.layer(wet, .surface, page: Self.page, time: 0)
            var t = 10.0
            for f in 0..<40 {
                // Samples every 8.3 ms, with a 30 ms hole every 5 samples (the input's own gap).
                t += f % 5 == 4 ? 0.030 : 1.0 / 120
                e.touch(.init(page: Self.page, pageScale: 1, phase: f == 0 ? 0 : (f == 39 ? 3 : 1), type: 0, kind: 0, engine: true,
                              touch: 1, t: t, x: 50 + Double(f), y: 50), time: t + 0.001)
                let drawn = t + 0.003 + (stallApp && f % 10 == 5 ? 0.030 : 0)
                e.present(wet, seq: UInt64(f + 1), content: UInt64(f + 1), strokes: [1], camera: cam, placement: place, time: drawn)
                e.commit(time: drawn + 0.0005)
                t = max(t, drawn - 0.003)
            }
            let r = InkRun(label: "g", chunks: [try! FieldDecoder.decode(e.chunk(header: ["launch": "g", "screen": ["maxFPS": 120]]))])
            return Detectors().d11(r).verdict
        }
        XCTAssertEqual(run(stallApp: false), .pass)
        XCTAssertEqual(run(stallApp: true), .fail)
    }

    func testBlankFailsD8() { XCTAssertEqual(verdicts(session(Script(blankRender: true)))["D8"], .fail) }
    func testMisplacedFailsD10() { XCTAssertEqual(verdicts(session(Script(misplacedArea: true)))["D10"], .fail) }
    func testStallFailsD11() { XCTAssertEqual(verdicts(session(Script(stall: true)))["D11"], .fail) }
    func testSlowFramesFailD12() { XCTAssertEqual(verdicts(session(Script(slowFrames: true)))["D12"], .fail) }
    func testBitmapZoomFailsD7() { XCTAssertEqual(verdicts(session(Script(zoom: true)))["D7"], .fail) }

    // MARK: Pixel detectors on synthetic frames

    /// Writes coverage PNGs and an index like the drawable ring.
    func frameDir(_ frames: [(UInt32, UInt64, Coverage, String, CGRect?)]) throws -> URL {
        let d = FileManager.default.temporaryDirectory.appending(path: "nib-inklab-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        var lines = ""
        for (l, c, cov, source, rect) in frames {
            // Coverage as alpha of black ink.
            var bytes = [UInt8](repeating: 0, count: cov.width * cov.height * 4)
            for i in 0..<(cov.width * cov.height) { bytes[i * 4 + 3] = UInt8(max(0, min(255, cov.alpha[i] * 255))) }
            let provider = CGDataProvider(data: Data(bytes) as CFData)!
            let img = CGImage(width: cov.width, height: cov.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: cov.width * 4,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                              provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
            let name = "\(l)-\(c).png"
            let dest = CGImageDestinationCreateWithURL(d.appending(path: name) as CFURL, "public.png" as CFString, 1, nil)!
            CGImageDestinationAddImage(dest, img, nil)
            CGImageDestinationFinalize(dest)
            var o: [String: Any] = ["layer": l, "content": c, "file": name, "width": cov.width, "height": cov.height, "downsample": 1, "source": source]
            if let rect { o["pageRect"] = [rect.minX, rect.minY, rect.width, rect.height]; o["pixelsPerPoint"] = 2.0 }
            lines += String(decoding: try JSONSerialization.data(withJSONObject: o), as: UTF8.self) + "\n"
        }
        try Data(lines.utf8).write(to: d.appending(path: "index.jsonl"))
        return d
    }

    /// A horizontal bar of coverage 1 from x0 to x1 (pixels), rows y0..<y1, on a w x h image.
    func bar(_ w: Int, _ h: Int, x0: Int, x1: Int, y0: Int, y1: Int, cut: [Int] = []) -> Coverage {
        var a = [Float](repeating: 0, count: w * h)
        for y in y0..<y1 { for x in x0..<x1 where !cut.contains(x) { a[y * w + x] = 1 } }
        return Coverage(width: w, height: h, alpha: a)
    }

    func testSeamFailsD9AndCleanPasses() throws {
        func run(cut: [Int]) throws -> DetectorResult.Verdict {
            var e = FieldEncoder()
            e.layer(area, .finished, page: Self.page, time: 1)
            e.present(area, seq: 1, content: 1, strokes: [1], camera: cam, placement: place, time: 2)
            e.commit(time: 2)
            let dir = try frameDir([(area, 1, bar(600, 200, x0: 10, x1: 590, y0: 50, y1: 80, cut: cut), "drawable", nil)])
            let r = InkRun(label: "s", chunks: [try FieldDecoder.decode(e.chunk(header: ["launch": "s"]))], frames: FrameSet(directories: [dir]))
            return Detectors().d9(r).verdict
        }
        XCTAssertEqual(try run(cut: []), .pass)
        XCTAssertEqual(try run(cut: [256, 512]), .fail)
    }

    func testFlickerFailsD5AndSteadyGrowthPasses() throws {
        func run(jump: Bool) throws -> DetectorResult.Verdict {
            var e = FieldEncoder()
            e.layer(wet, .wet, page: Self.page, time: 1)
            var frames: [(UInt32, UInt64, Coverage, String, CGRect?)] = []
            for k in 1...6 {
                let dy = jump && k == 3 ? 4 : 0
                frames.append((wet, UInt64(k), bar(200, 100, x0: 10, x1: 30 + 20 * k, y0: 40 + dy, y1: 46 + dy), "cpu-render",
                               CGRect(x: 0, y: 0, width: 100, height: 50)))
                e.present(wet, seq: UInt64(k), content: UInt64(k), strokes: [1], camera: cam, placement: place, time: 1 + Double(k) / 60)
                e.commit(time: 1 + Double(k) / 60)
            }
            let r = InkRun(label: "f", chunks: [try FieldDecoder.decode(e.chunk(header: ["launch": "f"]))],
                           frames: FrameSet(directories: [try frameDir(frames)]))
            return Detectors().d5(r).verdict
        }
        XCTAssertEqual(try run(jump: false), .pass)
        XCTAssertEqual(try run(jump: true), .fail)
    }

    /// D3 and D4: the wet frame before the handoff and the finished frame after it; the same bar passes,
    /// a wider one pops, a moved one shifts.
    func testHandoffPopAndShift() throws {
        func run(width extra: Int, shift: Int) throws -> (DetectorResult.Verdict, DetectorResult.Verdict) {
            var e = FieldEncoder()
            e.layer(wet, .wet, page: Self.page, time: 1)
            e.layer(area, .finished, page: Self.page, time: 1)
            e.change(area, .added, placement: place, time: 1)
            e.strokeInfo(0x8000_0000_0000_0001, page: Self.page, bounds: CGRect(x: 20, y: 20, width: 60, height: 5), time: 1)
            e.alias(live: 1, stroke: 0x8000_0000_0000_0001, time: 1)
            e.present(wet, seq: 1, content: 1, strokes: [1], camera: cam, placement: place, time: 2)
            e.present(area, seq: 1, content: 1, strokes: [], camera: cam, placement: place, flags: [.empty], time: 2)
            e.commit(time: 2)
            e.present(area, seq: 2, content: 2, strokes: [0x8000_0000_0000_0001], camera: cam, placement: place, time: 3)
            e.present(wet, seq: 2, content: 2, strokes: [], camera: cam, placement: place, time: 3)
            e.commit(time: 3)
            let w = 200, h = 100
            let wetBar = bar(w, h, x0: 40, x1: 160, y0: 42, y1: 50)
            let finBar = bar(w, h, x0: 40 + shift, x1: 160 + shift, y0: 42, y1: 50 + extra)
            let dir = try frameDir([(wet, 1, wetBar, "cpu-render", CGRect(x: 0, y: 0, width: 100, height: 50)),
                                    (wet, 2, Coverage(width: w, height: h, alpha: .init(repeating: 0, count: w * h)), "cpu-render", CGRect(x: 0, y: 0, width: 100, height: 50)),
                                    (area, 1, Coverage(width: w, height: h, alpha: .init(repeating: 0, count: w * h)), "drawable", nil),
                                    (area, 2, finBar, "drawable", nil)])
            let r = InkRun(label: "h", chunks: [try FieldDecoder.decode(e.chunk(header: ["launch": "h"]))], frames: FrameSet(directories: [dir]))
            let (a, b) = Detectors().d3d4(r)
            return (a.verdict, b.verdict)
        }
        XCTAssertEqual(try run(width: 0, shift: 0).0, .pass)
        XCTAssertEqual(try run(width: 0, shift: 0).1, .pass)
        XCTAssertEqual(try run(width: 3, shift: 0).0, .fail)
        XCTAssertEqual(try run(width: 0, shift: 2).1, .fail)
    }

    /// The core's lift: the live frame that draws the lift's samples and the finished frame go out in one
    /// commit. Growth since the last committed live frame is not a pop; a finished frame that differs from
    /// that same-commit live frame still is.
    func testLiftInOneCommitIsGrowthNotPop() throws {
        func run(widerFinished: Bool) throws -> DetectorResult.Verdict {
            var e = FieldEncoder()
            e.layer(area, .finished, page: Self.page, time: 1)
            e.strokeInfo(0x8000_0000_0000_0001, page: Self.page, bounds: CGRect(x: 20, y: 20, width: 60, height: 5), time: 1)
            e.present(area, seq: 1, content: 1, strokes: [1], camera: cam, placement: place, time: 2)
            e.commit(time: 2)
            e.alias(live: 1, stroke: 0x8000_0000_0000_0001, time: 3)
            e.present(area, seq: 2, content: 2, strokes: [1], camera: cam, placement: place, time: 3)
            e.present(area, seq: 3, content: 3, strokes: [0x8000_0000_0000_0001], camera: cam, placement: place, time: 3.001)
            e.commit(time: 3.002)
            let (w, h) = (200, 100)
            let dir = try frameDir([(area, 1, bar(w, h, x0: 40, x1: 120, y0: 42, y1: 50), "drawable", nil),
                                    (area, 2, bar(w, h, x0: 40, x1: 160, y0: 42, y1: 50), "drawable", nil),
                                    (area, 3, bar(w, h, x0: 40, x1: 160, y0: 42, y1: widerFinished ? 53 : 50), "drawable", nil)])
            let r = InkRun(label: "l", chunks: [try FieldDecoder.decode(e.chunk(header: ["launch": "l"]))], frames: FrameSet(directories: [dir]))
            return Detectors().d3d4(r).0.verdict
        }
        XCTAssertEqual(try run(widerFinished: false), .pass)
        XCTAssertEqual(try run(widerFinished: true), .fail)
    }

    /// D8's drop check judges committed frames: a frame that loses its ink and gets it back fails when it
    /// was committed, and passes when the same transaction replaced it (a zoom bake's intermediate camera).
    func testD8DropCountsOnlyCommittedFrames() throws {
        func run(superseded: Bool) throws -> DetectorResult.Verdict {
            var e = FieldEncoder()
            e.layer(area, .finished, page: Self.page, time: 1)
            let (w, h) = (200, 100)
            let full = bar(w, h, x0: 10, x1: 190, y0: 20, y1: 80), little = bar(w, h, x0: 10, x1: 40, y0: 20, y1: 30)
            var frames: [(UInt32, UInt64, Coverage, String, CGRect?)] = []
            var t = 2.0
            for k in 1...5 {
                frames.append((area, UInt64(k), k == 3 ? little : full, "drawable", nil))
                e.present(area, seq: UInt64(k), content: UInt64(k), strokes: [0x8000_0000_0000_0001], camera: cam, placement: place, time: t)
                if superseded, k == 3 { t += 0.001; continue }   // frame 4 follows in the same commit
                e.commit(time: t + 0.001)
                t += 1.0 / 60
            }
            let r = InkRun(label: "b", chunks: [try FieldDecoder.decode(e.chunk(header: ["launch": "b"]))],
                           frames: FrameSet(directories: [try frameDir(frames)]))
            return Detectors().d8(r).verdict
        }
        XCTAssertEqual(try run(superseded: false), .fail)
        XCTAssertEqual(try run(superseded: true), .pass)
    }

    /// H4: the reference render of a rebuilt stroke covers its centre line.
    func testReferenceRendererDrawsAStroke() {
        var b = StrokeBuilder(style: StrokeStyle(tool: .ballPen, color: .inkBlack, width: 2))
        b.add((0...40).map { InkSample(x: 10 + Double($0), y: 20, t: Double($0) / 240) })
        guard let s = b.finish() else { return XCTFail("no stroke") }
        let c = ReferenceRenderer.coverage([s], box: CGRect(x: 0, y: 0, width: 60, height: 40), density: 2)
        XCTAssertGreaterThan(c.at(60, 40), 0.9)
        XCTAssertLessThan(c.at(60, 10), 0.01)
        XCTAssertEqual(LedgerIDs.strokeID(s), LedgerIDs.strokeID(s))
    }

    /// D8 reference: a frame whose width / ppp * ppp rounds up one pixel (497 px at 0.8124 px/pt, as in a
    /// pinch on the iPad) must line up with its reference; a blank frame of the same present still fails.
    func testReferenceMatchesFrameSizeAndBlankStillFailsD8() throws {
        func run(blank: Bool) throws -> DetectorResult.Verdict {
            var e = FieldEncoder()
            e.event(["event": "tool", "engineStyle": ["tool": "ballPen", "rgba": [0, 0, 0, 1], "width": 1.36, "stabilization": 0]], time: 1)
            for i in 0..<60 {
                e.touch(.init(page: 1, pageScale: 1, phase: i == 0 ? 0 : (i == 59 ? 3 : 1), type: 2, kind: 0, engine: true, touch: 7,
                              t: 10 + Double(i) / 240, x: 60 + Double(i) * 8, y: 200 + Double(i) * 3), time: 10 + Double(i) / 240)
            }
            var b = StrokeBuilder(style: StrokeStyle(tool: .ballPen, color: InkColor(r: 0, g: 0, b: 0), width: 1.36))
            b.add((0..<60).map { InkSample(x: 60 + Double($0) * 8, y: 200 + Double($0) * 3, t: 10 + Double($0) / 240, force: 0, altitude: 1.0, azimuth: 0) })
            guard let stroke = b.finish() else { XCTFail("no stroke"); return .skip }
            let id = LedgerIDs.strokeID(stroke)
            let k = 1.624728798866272 / 2
            let rect = CGRect(x: -0.073, y: -0.087, width: 612.41, height: 792.13)
            let (w, h) = (497, 643)
            XCTAssertEqual(Int(ceil(Double(w) / k * k)), w + 1, "the case needs a width that rounds up")
            e.layer(area, .finished, page: Self.page, time: 11)
            e.present(area, seq: 1, content: 1, strokes: [id], camera: cam, placement: Placement(pageRect: rect, pixelsPerPoint: k), time: 11)
            e.commit(time: 11)
            let ref = ReferenceRenderer.coverage([stroke], box: CGRect(x: rect.minX, y: rect.minY, width: Double(w) / k, height: Double(h) / k),
                                                 density: k, size: (w, h))
            let frame = blank ? Coverage(width: w, height: h, alpha: .init(repeating: 0, count: w * h)) : ref
            let dir = try frameDir([(area, 1, frame, "drawable", nil)])
            let r = InkRun(label: "d8", chunks: [try FieldDecoder.decode(e.chunk(header: ["launch": "d8"]))], frames: FrameSet(directories: [dir]))
            XCTAssertNotNil(r.rebuiltByID[id], "the touches rebuild the presented stroke")
            return Detectors().d8(r).verdict
        }
        XCTAssertEqual(try run(blank: false), .pass)
        XCTAssertEqual(try run(blank: true), .fail)
    }

    /// The touches of a run rebuild the engine's strokes, and the rebuilt stroke has the app's id.
    func testStrokesRebuildFromTouches() throws {
        var e = FieldEncoder()
        e.event(["event": "tool", "engineStyle": ["tool": "ballPen", "rgba": [0, 0, 0, 1], "width": 1.36, "stabilization": 0]], time: 1)
        for i in 0..<30 {
            e.touch(.init(page: 1, pageScale: 1, phase: i == 0 ? 0 : (i == 29 ? 3 : 1), type: 2, kind: 0, engine: true, touch: 7,
                          t: 10 + Double(i) / 240, x: 100 + Double(i) * 2, y: 200), time: 10 + Double(i) / 240)
        }
        let r = InkRun(label: "r", chunks: [try FieldDecoder.decode(e.chunk(header: ["launch": "r"]))])
        XCTAssertEqual(r.strokes.count, 1)
        XCTAssertNotNil(r.strokes.first?.id)
        var b = StrokeBuilder(style: StrokeStyle(tool: .ballPen, color: InkColor(r: 0, g: 0, b: 0), width: 1.36))
        b.add((0..<30).map { InkSample(x: 100 + Double($0) * 2, y: 200, t: 10 + Double($0) / 240, force: 0, altitude: 1.0, azimuth: 0) })
        let direct = b.finish().map(LedgerIDs.strokeID)
        XCTAssertEqual(r.strokes.first?.recording.events.count, 30)
        XCTAssertNotNil(direct)
        let rec = r.recording()
        XCTAssertEqual(rec.strokes.count, 1)
        XCTAssertNoThrow(try rec.encoded())
    }

    /// Replayed strokes (InkReplayDriver) have no touches: their began and ended marks count as input,
    /// so presents during a replay are not idle presents and D11 sees the stroke as "down".
    func testReplayMarksCountAsInput() throws {
        var e = FieldEncoder()
        e.layer(wet, .wet, page: Self.page, time: 0)
        var t = 10.0
        e.event(["event": "replay", "phase": "began"], time: t)
        for i in 0..<30 {
            t += 1.0 / 60
            e.present(wet, seq: UInt64(i + 1), content: UInt64(i + 1), strokes: [1], camera: cam, placement: place, time: t)
            e.commit(time: t + 0.001)
        }
        e.event(["event": "replay", "phase": "ended"], time: t)
        e.event(["event": "cost", "mainMs": 12.5, "sections": 40, "rawBytes": 6000, "packedBytes": 2000, "drains": 3,
                 "idleWakeups": 0, "dropped": 0], time: t + 1)
        let data = e.chunk(header: ["format": "nib.field", "launch": "replay", "device": "test (simulator)"])
        let r = InkRun(label: "replay", chunks: [try FieldDecoder.decode(data)])
        XCTAssertEqual(r.downIntervals.count, 1)
        XCTAssertEqual(Detectors().d13(r).verdict, .pass)
        let rep = RunReport(run: r, results: [])
        XCTAssertEqual(rep.costs["instrument.mainMs"], 12.5)
        XCTAssertEqual(rep.costs["instrument.mainMsPerPresent"] ?? 0, 12.5 / 30, accuracy: 1e-9)
        XCTAssertEqual(rep.costs["stream.idleWakeups"], 0)
    }

    /// The display core's shape: one `.surface` layer per page that announces itself
    /// (`.created`, then `.shown`), shows the live serial while drawing and the finished id after the
    /// lift, in the same layer. The generic detectors judge it; none may skip for want of a layer class.
    func surfaceSession(gap: Bool = false, staleLive: Bool = false) -> InkRun {
        var e = FieldEncoder()
        let surf: UInt32 = 7
        var t = 50.0
        let period = 1.0 / 60
        e.layer(surf, .surface, page: Self.page, time: t)
        e.change(surf, .created, time: t)
        e.change(surf, .shown, placement: place, time: t)
        e.camera(cam, gesture: .layout, time: t)
        e.commit(time: t)
        var finished: [UInt64] = []
        var seq: UInt64 = 0
        for k in 0..<3 {
            let live = UInt64(k + 1), final = UInt64(0x8000_0000_0000_2000) + UInt64(k)
            e.strokeInfo(final, page: Self.page, bounds: CGRect(x: 50, y: 50 + 30 * Double(k), width: 300, height: 4), time: t)
            for f in 0..<20 {
                t += period
                let touch = FieldRecord.Touch(page: Self.page, pageScale: 1, phase: f == 0 ? 0 : (f == 19 ? 3 : 1), type: 0, kind: 0,
                                              engine: true, touch: UInt32(k + 1), t: t - 0.004, x: 50 + Double(f) * 15, y: 52 + 30 * Double(k))
                e.touch(touch, time: t - 0.003)
                seq += 1
                var ids = finished + [live]
                if staleLive, k == 2, f == 5 { ids.append(1) }  // the first stroke's live serial again
                e.present(surf, seq: seq, content: seq, strokes: ids, camera: cam, placement: place, flags: [.transaction], time: t + 0.002)
                e.commit(time: t + 0.0025)
            }
            e.alias(live: live, stroke: final, time: t)
            finished.append(final)
            t += period
            seq += 1
            // The lift: the same surface now shows the finished id (or, with the gap, nothing of it for a frame).
            if gap, k == 1 {
                e.present(surf, seq: seq, content: seq, strokes: Array(finished.dropLast()), camera: cam, placement: place, time: t)
                e.commit(time: t + 0.001)
                t += period
                seq += 1
            }
            e.present(surf, seq: seq, content: seq, strokes: finished, camera: cam, placement: place, time: t)
            e.commit(time: t + 0.001)
            t += 0.3
        }
        t += 6
        let data = e.chunk(header: ["format": "nib.field", "launch": "surface", "device": "test (simulator)", "livePath": "surface",
                                    "screen": ["scale": 2, "maxFPS": 60]])
        return InkRun(label: "surface", chunks: [try! FieldDecoder.decode(data)])
    }

    func testSurfaceSessionIsJudgedNotSkipped() {
        let v = verdicts(surfaceSession())
        for id in ["D1", "D2", "D6", "D8", "D10", "D11", "D12", "D13"] { XCTAssertEqual(v[id], .pass, "\(id) on the surface") }
        XCTAssertEqual(verdicts(surfaceSession(gap: true))["D1"], .fail)
        XCTAssertEqual(verdicts(surfaceSession(staleLive: true))["D6"], .fail)
        let rep = RunReport(run: surfaceSession(), results: Detectors().run(surfaceSession()))
        XCTAssertEqual(rep.livePath, "surface")
        XCTAssertEqual(rep.overall, "incomplete", "D3, D4, D5, D7 and D9 skip without frames or zoom: not green")
    }
}
