import XCTest
import CoreGraphics
import NibStroke
@testable import NibInkLab

/// Detector rules D8, D11, D12 and D13. These tests use only the verdicts, so they also compile against
/// the older rules: each new case was shown failing there.
final class DetectorRuleTests: XCTestCase {
    static let page: UInt64 = 0xABCD
    let surf: UInt32 = 1
    let cam = Camera(page: page, visible: CGRect(x: 0, y: 0, width: 600, height: 800), scale: 1)
    let place = Placement(pageRect: CGRect(x: 0, y: 0, width: 600, height: 800), pixelsPerPoint: 2)
    let device: [String: Any] = ["format": "nib.field", "launch": "dev", "device": "iPad16,3", "screen": ["scale": 2, "maxFPS": 120]]

    func run(_ e: FieldEncoder, _ header: [String: Any]) -> InkRun {
        InkRun(label: "t", chunks: [try! FieldDecoder.decode(e.chunk(header: header))])
    }

    func touch(_ e: inout FieldEncoder, _ f: Int, of n: Int, taken: Double, delivered: Double, id: UInt32 = 1) {
        e.touch(.init(page: Self.page, pageScale: 1, phase: f == 0 ? 0 : (f == n - 1 ? 3 : 1), type: 0, kind: 0, engine: true,
                      touch: id, t: taken, x: 50 + Double(f), y: 50), time: delivered)
    }

    // MARK: D11

    /// The review's counter-example: 120 Hz finger samples, every second frame dropped (16.7 ms between
    /// frames), each frame 3 ms after its sample. The old rule took the first sample after the previous
    /// frame (11.3 ms before the next frame, under the 12.5 ms limit) and passed the 60 Hz stroke.
    func testSixtyHzStrokeFailsD11() {
        let period = 1.0 / 120
        var e = FieldEncoder()
        e.layer(surf, .surface, page: Self.page, time: 0)
        var seq: UInt64 = 0
        for f in 0..<60 {
            let taken = 10 + Double(f) * period
            touch(&e, f, of: 60, taken: taken, delivered: taken + 0.001)
            guard f % 2 == 0 else { continue }  // every second frame is never made
            seq += 1
            e.present(surf, seq: seq, content: seq, strokes: [1], camera: cam, placement: place, time: taken + 0.003)
            e.commit(time: taken + 0.0035)
            e.presented(surf, seq: seq, at: taken + 0.003 + 0.012, time: taken + 0.016)
        }
        XCTAssertEqual(Detectors().d11(run(e, device)).verdict, .fail)
    }

    /// The false positive the display core builder fixed, on glass: frames made as samples arrive
    /// (immediate presentation), samples that come unevenly (WebDriverAgent under load), glass times on the
    /// 120 Hz grid. A long gap with no sample waiting is not a missed frame.
    func testUnevenImmediateIntervalsPassD11() {
        let period = 1.0 / 120
        var e = FieldEncoder()
        e.layer(surf, .surface, page: Self.page, time: 0)
        var taken = 10.0
        for f in 0..<60 {
            // Mostly 8.3 ms, every 6th sample 14 ms late, every 6th + 3 a 20 ms hole.
            taken += f % 6 == 5 ? 0.014 : (f % 6 == 2 ? 0.020 : period)
            let delivered = taken + 0.001
            touch(&e, f, of: 60, taken: taken, delivered: delivered)
            let commit = delivered + 0.002
            let seq = UInt64(f + 1)
            e.present(surf, seq: seq, content: seq, strokes: [1], camera: cam, placement: place, time: commit)
            e.commit(time: commit + 0.0005)
            // On glass at the first vsync 7 ms or more after the commit.
            let glass = (ceil((commit + 0.007) / period)) * period
            e.presented(surf, seq: seq, at: glass, time: glass + 0.0005)
        }
        XCTAssertEqual(Detectors().d11(run(e, device)).verdict, .pass)
    }

    // MARK: D12

    /// A frame that never reached the screen shows its touches at the next frame that did. Two of every
    /// three frames never shown, the shown ones 20 ms after their touch: the frame timings (shown frames
    /// only) say 20 ms; glass says 28 ms p50.
    func testNeverShownFramesCountInD12() {
        func make(drop: Bool) -> InkRun {
            let period = 1.0 / 120
            var e = FieldEncoder()
            e.layer(surf, .surface, page: Self.page, time: 0)
            for f in 0..<60 {
                let taken = 10 + Double(f) * period
                touch(&e, f, of: 60, taken: taken, delivered: taken + 0.002)
                let seq = UInt64(f + 1)
                e.present(surf, seq: seq, content: seq, strokes: [1], camera: cam, placement: place, time: taken + 0.004)
                e.commit(time: taken + 0.0045)
                let shown = !drop || f % 3 == 0
                e.presented(surf, seq: seq, at: shown ? taken + 0.020 : 0, time: taken + 0.021)
                if shown { e.frameTiming([2, 2, 0.5, 15.5, 0, 20, 0, 0], lowLatency: false, time: taken + 0.021) }
            }
            return run(e, device)
        }
        XCTAssertEqual(Detectors().d12(make(drop: false)).verdict, .pass)
        XCTAssertEqual(Detectors().d12(make(drop: true)).verdict, .fail)
    }

    /// First ink on glass: strokes whose first four frames never reach the screen (first ink 51 ms after
    /// touch-down) fail, though the per-frame p50 and p95 stay under their limits.
    func testSlowFirstInkFailsD12() {
        func make(firstShownAfter: Int) -> InkRun {
            let period = 1.0 / 120
            var e = FieldEncoder()
            e.layer(surf, .surface, page: Self.page, time: 0)
            var seq: UInt64 = 0
            for s in 0..<3 {
                let t0 = 10 + Double(s)
                for f in 0..<80 {
                    let taken = t0 + Double(f) * period
                    touch(&e, f, of: 80, taken: taken, delivered: taken + 0.002, id: UInt32(s + 1))
                    seq += 1
                    e.present(surf, seq: seq, content: seq, strokes: [UInt64(s + 1)], camera: cam, placement: place, time: taken + 0.004)
                    e.commit(time: taken + 0.0045)
                    e.presented(surf, seq: seq, at: f < firstShownAfter ? 0 : taken + 0.018, time: taken + 0.019)
                }
            }
            return run(e, device)
        }
        XCTAssertEqual(Detectors().d12(make(firstShownAfter: 0)).verdict, .pass)
        XCTAssertEqual(Detectors().d12(make(firstShownAfter: 4)).verdict, .fail, "first ink 51 ms after touch-down")
    }

    /// Touches that draw no ink (tape on Nib Ink is a transparent engine stroke) before pen strokes.
    /// Each touch-down took the next unseen live ink, so the pen strokes' first ink was charged to the tape
    /// touch-downs seconds before (6 to 15 s in the instrumented tape run) and D12 failed.
    func testInklessTouchesDoNotTakeTheNextStrokesFirstInk() {
        let period = 1.0 / 120
        var e = FieldEncoder()
        e.layer(surf, .surface, page: Self.page, time: 0)
        for s in 0..<3 {
            let t0 = 2 + Double(s)
            for f in 0..<40 {
                let taken = t0 + Double(f) * period
                touch(&e, f, of: 40, taken: taken, delivered: taken + 0.002, id: UInt32(100 + s))
            }
        }
        var seq: UInt64 = 0
        for s in 0..<3 {
            let t0 = 10 + Double(s)
            for f in 0..<80 {
                let taken = t0 + Double(f) * period
                touch(&e, f, of: 80, taken: taken, delivered: taken + 0.002, id: UInt32(s + 1))
                seq += 1
                e.present(surf, seq: seq, content: seq, strokes: [UInt64(s + 1)], camera: cam, placement: place, time: taken + 0.004)
                e.commit(time: taken + 0.0045)
                e.presented(surf, seq: seq, at: taken + 0.018, time: taken + 0.019)
            }
        }
        let d = Detectors().d12(run(e, device))
        XCTAssertEqual(d.verdict, .pass, d.findings.joined(separator: "; "))
        XCTAssertTrue(d.findings.contains { $0.contains("over 3 strokes") }, d.findings.joined(separator: "; "))
    }

    /// The wait before a stroke's first shown frame is an interval. Strokes whose first five
    /// frames never reach the screen (the display waking at pen-down) fail; the intervals between shown
    /// frames are all one period, so the old rule passed them.
    func testWaitBeforeFirstInkCountsInD11() {
        func make(firstShownAfter: Int) -> InkRun {
            let period = 1.0 / 120
            var e = FieldEncoder()
            e.layer(surf, .surface, page: Self.page, time: 0)
            var seq: UInt64 = 0
            for s in 0..<3 {
                let t0 = 10 + Double(s)
                for f in 0..<80 {
                    let taken = t0 + Double(f) * period
                    touch(&e, f, of: 80, taken: taken, delivered: taken + 0.002, id: UInt32(s + 1))
                    seq += 1
                    e.present(surf, seq: seq, content: seq, strokes: [UInt64(s + 1)], camera: cam, placement: place, time: taken + 0.004)
                    e.commit(time: taken + 0.0045)
                    e.presented(surf, seq: seq, at: f < firstShownAfter ? 0 : taken + 0.018, time: taken + 0.019)
                }
            }
            return run(e, device)
        }
        XCTAssertEqual(Detectors().d11(make(firstShownAfter: 0)).verdict, .pass)
        XCTAssertEqual(Detectors().d11(make(firstShownAfter: 5)).verdict, .fail, "first ink waited 5 refreshes")
    }

    // MARK: D7

    /// A pinch whose frames never reach the screen leaves the pre-pinch frame on screen,
    /// stretched, though every committed frame is drawn at its camera's density. The old rule judged the
    /// committed frames and passed.
    func testStalePinchFrameFailsD7() {
        func make(shown: Bool) -> InkRun {
            let period = 1.0 / 120
            var e = FieldEncoder()
            e.layer(surf, .surface, page: Self.page, time: 0)
            e.change(surf, .created, time: 0)
            e.change(surf, .shown, time: 0.001)
            var seq: UInt64 = 0
            func frame(_ c: Camera, _ at: Double, show: Bool) {
                seq += 1
                var p = place
                p.pixelsPerPoint = c.scale * 2
                e.present(surf, seq: seq, content: seq, strokes: [0x8000_0000_0000_0001], camera: c, placement: p, time: at)
                e.commit(time: at + 0.0005)
                e.presented(surf, seq: seq, at: show ? at + 0.015 : 0, time: at + 0.016)
            }
            e.camera(cam, gesture: .layout, time: 0.01)
            frame(cam, 0.02, show: true)
            for k in 1...40 {
                let at = 11 + Double(k) * period
                var c = cam
                c.scale = 1 + 0.025 * Double(k)
                e.camera(c, gesture: .pinch, time: at - 0.001)
                frame(c, at, show: shown)
            }
            return run(e, device)
        }
        XCTAssertEqual(Detectors().d7(make(shown: true)).verdict, .pass)
        XCTAssertEqual(Detectors().d7(make(shown: false)).verdict, .fail, "the screen kept the 1x frame while the camera reached 2x")
    }

    /// An instant zoom (debug pinch, keyboard) is ledgered as a jump. Its frame at the 0.8 zoom
    /// floor belongs to the zoom (the snap starts in the same transaction), not to a page at rest; a frame that is
    /// still magnified 0.6 s later is settled blur. A jump that keeps the scale (a page landing) is no zoom step.
    func testInstantZoomIsAZoomStepForD7() {
        func make(laterFrame: Bool, scaleChanges: Bool = true) -> InkRun {
            var e = FieldEncoder()
            e.layer(surf, .surface, page: Self.page, time: 0)
            e.change(surf, .created, time: 0)
            e.change(surf, .shown, time: 0.001)
            var seq: UInt64 = 0
            func frame(_ c: Camera, _ at: Double, density: Double) {
                seq += 1
                var p = place
                p.pixelsPerPoint = density
                e.present(surf, seq: seq, content: seq, strokes: [0x8000_0000_0000_0001], camera: c, placement: p, time: at)
                e.commit(time: at + 0.0005)
            }
            e.camera(cam, gesture: .layout, time: 0.01)
            frame(cam, 0.02, density: 2)
            e.camera(cam, gesture: .pinch, time: 5)  // an earlier zoom, so the run counts as zoomed
            var c = cam
            c.scale = scaleChanges ? 2 : 1
            e.camera(c, gesture: .jump, time: 10)
            frame(c, 10.01, density: c.scale * 2 * 0.8)
            if laterFrame { frame(c, 10.7, density: c.scale * 2 * 0.8) }
            return run(e, device)
        }
        XCTAssertEqual(Detectors().d7(make(laterFrame: false)).verdict, .pass, "the instant zoom's frame is a zoom frame")
        XCTAssertEqual(Detectors().d7(make(laterFrame: true)).verdict, .fail, "still at the floor 0.7 s after the zoom")
        XCTAssertEqual(Detectors().d7(make(laterFrame: false, scaleChanges: false)).verdict, .fail,
                       "a jump that keeps the scale is no zoom: a magnified frame there is blur at rest")
    }

    // MARK: D14

    /// A never-shown frame replaced within one period counts as wasted work only when the
    /// replacement reached the screen; two never-shown frames in a row are a stale screen.
    func testUnshownReplacementIsNotWastedD14() {
        func make(replacementShown: Bool) -> DetectorResult {
            var e = FieldEncoder()
            e.layer(surf, .surface, page: Self.page, time: 0)
            var seq: UInt64 = 0
            func frame(_ at: Double, show: Bool) {
                seq += 1
                e.present(surf, seq: seq, content: seq, strokes: [0x8000_0000_0000_0001], camera: cam, placement: place, time: at)
                e.commit(time: at + 0.0005)
                e.presented(surf, seq: seq, at: show ? at + 0.015 : 0, time: at + 0.016)
            }
            frame(10, show: true)
            frame(11, show: false)
            frame(11.004, show: replacementShown)
            frame(12, show: true)
            return Detectors().d14(run(e, device))
        }
        let wasted = make(replacementShown: true).findings.joined(separator: "; ")
        let stale = make(replacementShown: false).findings.joined(separator: "; ")
        XCTAssertTrue(wasted.contains("1 of 1 never-shown frames were replaced"), wasted)
        XCTAssertTrue(stale.contains("0 of 2 never-shown frames were replaced"), stale)
    }

    // MARK: D13

    /// A layout loop: the camera alternates between two places with no touch, and the surface presents
    /// each step. The old rule counted every layout record that moved the camera as input and passed it.
    func testLayoutLoopFailsD13() {
        var e = FieldEncoder()
        e.layer(surf, .surface, page: Self.page, time: 0)
        e.camera(cam, gesture: .layout, time: 1)
        e.present(surf, seq: 1, content: 1, strokes: [0x8000_0000_0000_0001], camera: cam, placement: place, time: 1.001)
        e.commit(time: 1.002)
        var b = cam
        b.visible.origin.y += 0.5
        for k in 0..<600 {
            let at = 2 + Double(k) / 60
            let c = k % 2 == 0 ? b : cam
            e.camera(c, gesture: .layout, time: at)
            e.present(surf, seq: UInt64(k + 2), content: UInt64(k + 2), strokes: [0x8000_0000_0000_0001], camera: c, placement: place, time: at + 0.001)
            e.commit(time: at + 0.002)
        }
        XCTAssertEqual(Detectors().d13(run(e, ["launch": "loop"])).verdict, .fail)
    }

    /// A surface destroyed and created again every second with no input: each new surface's first present
    /// used to be excused as "the page appearing".
    func testSurfaceRecreatedInALoopFailsD13() {
        var e = FieldEncoder()
        e.camera(cam, gesture: .layout, time: 0.5)
        for k in 0..<10 {
            let l = UInt32(10 + k), at = 1 + Double(k)
            if k > 0 { e.change(UInt32(9 + k), .destroyed, time: at - 0.01) }
            e.layer(l, .surface, page: 0, time: at)
            e.change(l, .created, time: at)
            e.change(l, .shown, placement: place, time: at)
            e.present(l, seq: 1, content: 1, strokes: [0x8000_0000_0000_0001], camera: cam, placement: place, time: at + 0.01)
            e.commit(time: at + 0.02)
        }
        XCTAssertEqual(Detectors().d13(run(e, ["launch": "recreate"])).verdict, .fail)
    }

    /// The page-open case the builder fixed still passes with a surface that is created, shown and presents
    /// once at launch, then is used for a stroke and goes quiet.
    func testPageOpenThenWritingPassesD13() {
        var e = FieldEncoder()
        e.layer(surf, .surface, page: 0, time: 0)
        e.change(surf, .created, time: 0)
        e.camera(cam, gesture: .layout, time: 0.02)
        e.present(surf, seq: 1, content: 1, strokes: [0x8000_0000_0000_0001], camera: cam, placement: place, time: 0.05)
        e.commit(time: 0.06)
        for f in 0..<20 {
            let taken = 10 + Double(f) / 120
            touch(&e, f, of: 20, taken: taken, delivered: taken + 0.002)
            e.present(surf, seq: UInt64(f + 2), content: UInt64(f + 2), strokes: [0x8000_0000_0000_0001, 2], camera: cam, placement: place, time: taken + 0.004)
            e.commit(time: taken + 0.005)
        }
        XCTAssertEqual(Detectors().d13(run(e, ["launch": "open"])).verdict, .pass)
    }

    // MARK: D8

    /// A finished frame whose ink is thicker than its strokes: the old D8 looked for missing ink only.
    func testThickerInkFailsD8() throws {
        func make(thicken: Int) throws -> DetectorResult.Verdict {
            var e = FieldEncoder()
            e.event(["event": "tool", "engineStyle": ["tool": "ballPen", "rgba": [0, 0, 0, 1], "width": 1.36, "stabilization": 0]], time: 1)
            for i in 0..<40 {
                e.touch(.init(page: 1, pageScale: 1, phase: i == 0 ? 0 : (i == 39 ? 3 : 1), type: 2, kind: 0, engine: true, touch: 7,
                              t: 10 + Double(i) / 240, x: 20 + Double(i) * 2, y: 30 + Double(i)), time: 10 + Double(i) / 240)
            }
            var b = StrokeBuilder(style: StrokeStyle(tool: .ballPen, color: InkColor(r: 0, g: 0, b: 0), width: 1.36))
            b.add((0..<40).map { InkSample(x: 20 + Double($0) * 2, y: 30 + Double($0), t: 10 + Double($0) / 240, force: 0, altitude: 1.0, azimuth: 0) })
            guard let stroke = b.finish() else { XCTFail("no stroke"); return .skip }
            let id = LedgerIDs.strokeID(stroke)
            let k = 2.0, (w, h) = (240, 200)
            let rect = CGRect(x: 0, y: 0, width: 120, height: 100)
            e.layer(surf, .finished, page: Self.page, time: 11)
            e.present(surf, seq: 1, content: 1, strokes: [id], camera: cam, placement: Placement(pageRect: rect, pixelsPerPoint: k), time: 11)
            e.commit(time: 11)
            let ref = ReferenceRenderer.coverage([stroke], box: rect, density: k, size: (w, h))
            var a = ref.alpha
            if thicken > 0 {
                for y in 0..<h { for x in 0..<w where ref.at(x, y) > 0.5 {
                    for d in -thicken...thicken where y + d >= 0 && y + d < h { a[(y + d) * w + x] = 1 }
                } }
            }
            let dir = try frameDir([(surf, 1, Coverage(width: w, height: h, alpha: a))])
            let r = InkRun(label: "d8", chunks: [try FieldDecoder.decode(e.chunk(header: ["launch": "d8"]))], frames: FrameSet(directories: [dir]))
            XCTAssertNotNil(r.rebuiltByID[id])
            return Detectors().d8(r).verdict
        }
        XCTAssertEqual(try make(thicken: 0), .pass)
        XCTAssertEqual(try make(thicken: 3), .fail)
    }

    /// Writes coverage PNGs and an index like the drawable ring (GPU frames).
    func frameDir(_ frames: [(UInt32, UInt64, Coverage)]) throws -> URL {
        let d = FileManager.default.temporaryDirectory.appending(path: "nib-inklab-rules-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        var lines = ""
        for (l, c, cov) in frames {
            var bytes = [UInt8](repeating: 0, count: cov.width * cov.height * 4)
            for i in 0..<(cov.width * cov.height) { bytes[i * 4 + 3] = UInt8(max(0, min(255, cov.alpha[i] * 255))) }
            let img = CGImage(width: cov.width, height: cov.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: cov.width * 4,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                              provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
            let name = "\(l)-\(c).png"
            let dest = CGImageDestinationCreateWithURL(d.appending(path: name) as CFURL, "public.png" as CFString, 1, nil)!
            CGImageDestinationAddImage(dest, img, nil)
            CGImageDestinationFinalize(dest)
            let o: [String: Any] = ["layer": l, "content": c, "file": name, "width": cov.width, "height": cov.height, "downsample": 1, "source": "drawable"]
            lines += String(decoding: try JSONSerialization.data(withJSONObject: o), as: UTF8.self) + "\n"
        }
        try Data(lines.utf8).write(to: d.appending(path: "index.jsonl"))
        return d
    }
}
