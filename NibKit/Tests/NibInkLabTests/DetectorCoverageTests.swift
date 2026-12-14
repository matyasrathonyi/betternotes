import XCTest
import CoreGraphics
import NibStroke
@testable import NibInkLab

/// D14 (never shown) and the judged/total counts every detector reports.
final class DetectorCoverageTests: XCTestCase {
    static let page: UInt64 = 0xABCD
    let surf: UInt32 = 1
    let cam = Camera(page: page, visible: CGRect(x: 0, y: 0, width: 600, height: 800), scale: 1)
    let place = Placement(pageRect: CGRect(x: 0, y: 0, width: 600, height: 800), pixelsPerPoint: 2)

    /// A device session on the core's one surface: a stroke, a pinch and a scroll, every frame with a
    /// presented record. `never` picks the frames whose presentedTime is 0 (by phase and frame number).
    func session(simulator: Bool = false, never: (String, Int) -> Bool = { _, _ in false }) -> InkRun {
        var e = FieldEncoder()
        let period = 1.0 / 120
        e.layer(surf, .surface, page: 0, time: 0)
        e.change(surf, .created, time: 0)
        e.camera(cam, gesture: .layout, time: 0.01)
        var seq: UInt64 = 0
        func frame(_ ids: [UInt64], _ c: Camera, _ at: Double, _ phase: String, _ n: Int) {
            seq += 1
            e.present(surf, seq: seq, content: seq, strokes: ids, camera: c, placement: place, time: at)
            e.commit(time: at + 0.0005)
            if !simulator { e.presented(surf, seq: seq, at: never(phase, n) ? 0 : at + 0.015, time: at + 0.016) }
        }
        frame([0x8000_0000_0000_0002], cam, 0.02, "idle", 0)  // the page opens with ink
        let fin: UInt64 = 0x8000_0000_0000_0001
        for f in 0..<40 {
            let taken = 10 + Double(f) * period
            e.touch(.init(page: Self.page, pageScale: 1, phase: f == 0 ? 0 : (f == 39 ? 3 : 1), type: 0, kind: 0, engine: true,
                          touch: 1, t: taken, x: 50 + Double(f), y: 50), time: taken + 0.002)
            if f < 39 { frame([1], cam, taken + 0.004, "pen down", f) }
        }
        e.alias(live: 1, stroke: fin, time: 10.4)
        frame([fin], cam, 10.4, "pen up", 0)
        for k in 0..<20 {
            let at = 11 + Double(k) * period
            var c = cam
            c.scale = 1 + 0.01 * Double(k)
            e.camera(c, gesture: .pinch, time: at - 0.001)
            frame([fin], c, at, "pinch", k)
        }
        for k in 0..<20 {
            let at = 12 + Double(k) * period
            var c = cam
            c.visible.origin.y = Double(k)
            e.camera(c, gesture: .scroll, time: at - 0.001)
            frame([fin], c, at, "scroll", k)
        }
        let header: [String: Any] = ["format": "nib.field", "launch": "d14", "device": simulator ? "iPad Pro 11 (simulator)" : "iPad16,3",
                                     "screen": ["scale": 2, "maxFPS": 120]]
        return InkRun(label: "d14", chunks: [try! FieldDecoder.decode(e.chunk(header: header))])
    }

    func testEveryFrameShownPassesD14() {
        let d = Detectors().d14(session())
        XCTAssertEqual(d.verdict, .pass, d.findings.joined(separator: "; "))
        XCTAssertEqual(d.judged, d.total)
        XCTAssertEqual(d.findings.first, "never shown by phase: pinch 0 of 20, scroll 0 of 20, pen down 0 of 39, pen up 0 of 1, idle 0 of 1")
    }

    /// The review's case: pinch frames that never reach the screen, a few scroll and pen-down frames, and the
    /// lift's frame. Counted by phase.
    func testNeverShownFramesFailD14ByPhase() {
        let d = Detectors().d14(session { phase, n in
            phase == "pinch" ? n % 10 != 0 : phase == "scroll" ? n % 4 == 0 : phase == "pen down" ? n % 13 == 5 : phase == "pen up"
        })
        XCTAssertEqual(d.verdict, .fail)
        XCTAssertEqual(d.findings.first, "never shown by phase: pinch 18 of 20, scroll 5 of 20, pen down 3 of 39, pen up 1 of 1, idle 0 of 1")
        XCTAssertTrue(d.findings.contains { $0.contains("last frame before a pause") }, "the lift's frame never showed and nothing followed it")
        XCTAssertEqual(d.count, 27)
    }

    /// One frame of the stroke never shown is enough (the limit is 0).
    func testOneNeverShownFrameFailsD14() {
        XCTAssertEqual(Detectors().d14(session { phase, n in phase == "pen down" && n == 20 }).verdict, .fail)
    }

    /// The simulator has no presentedTime: D14 skips and says so; a skip is never green.
    func testSimulatorSkipsD14() {
        let r = session(simulator: true)
        let d = Detectors().d14(r)
        XCTAssertEqual(d.verdict, .skip)
        XCTAssertTrue(d.basis.contains("simulator"))
        XCTAssertNotEqual(RunReport(run: r, results: Detectors().run(r)).overall, "pass")
    }

    /// D12 on the same session: never-shown frames count at the next shown frame, and first ink is reported.
    func testD12ReportsFirstInkAndCarriedFrames() {
        let d = Detectors().d12(session { phase, n in phase == "pen down" && n < 3 })
        XCTAssertTrue(d.findings.contains { $0.hasPrefix("first ink on glass per stroke") }, d.findings.joined(separator: "; "))
        XCTAssertTrue(d.findings[0].contains("(3 never shown"), d.findings[0])
    }

    /// Every detector that judged something says how much of what was there (judged/total).
    func testEveryDetectorReportsJudgedOfTotal() {
        let results = Detectors().run(session())
        XCTAssertEqual(results.map(\.id), Detectors.all.map(\.id))
        for d in results where d.verdict != .skip {
            XCTAssertNotNil(d.judged, d.id)
            XCTAssertNotNil(d.total, d.id)
            XCTAssertFalse(d.coverage.isEmpty, d.id)
        }
        XCTAssertTrue(RunReport(run: session(), results: results).markdown.contains("| Judged |"))
    }

    /// Ring frames the ring skipped (its writer was busy) show as presents without a frame: the pixel
    /// detectors report judged < total and the report marks the pass as partial, never a silent pass.
    func testSkippedRingFramesArePartialNotSilent() throws {
        let r = session()
        // Frames for only the first 5 of the 20 pinch presents (content 42 to 46): GPU drawables with a bar.
        let d = FileManager.default.temporaryDirectory.appending(path: "nib-inklab-cov-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        var lines = ""
        let (w, h) = (300, 200)
        for c in 42...46 {
            var bytes = [UInt8](repeating: 0, count: w * h * 4)
            for y in 50..<60 { for x in 20..<280 { bytes[(y * w + x) * 4 + 3] = 255 } }
            let img = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                              provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
            let dest = CGImageDestinationCreateWithURL(d.appending(path: "1-\(c).png") as CFURL, "public.png" as CFString, 1, nil)!
            CGImageDestinationAddImage(dest, img, nil)
            CGImageDestinationFinalize(dest)
            let o: [String: Any] = ["layer": 1, "content": c, "file": "1-\(c).png", "width": w, "height": h, "downsample": 1, "source": "drawable"]
            lines += String(decoding: try JSONSerialization.data(withJSONObject: o), as: UTF8.self) + "\n"
        }
        try Data(lines.utf8).write(to: d.appending(path: "index.jsonl"))
        r.frames = FrameSet(directories: [d])
        let d9 = Detectors().d9(r)
        XCTAssertEqual(d9.verdict, .pass)
        XCTAssertEqual(d9.judged, 5)
        XCTAssertGreaterThan(d9.total ?? 0, 5)
        XCTAssertTrue(d9.partial)
        let rep = RunReport(run: r, results: [d9])
        XCTAssertTrue(rep.markdown.contains("PASS (partial)"), rep.markdown)
        XCTAssertEqual(Detectors().presentsWithoutFrames(r).missing, (Detectors().presentsWithoutFrames(r).presents) - 5)
    }

    /// D8 and D9 judge the same frames on every run: all of them, or `pixelSampleFrames` evenly spaced.
    func testEvenlySpacedIsDeterministic() {
        XCTAssertEqual(Detectors.evenlySpaced(Array(0..<10), 20), Array(0..<10))
        XCTAssertEqual(Detectors.evenlySpaced(Array(0..<101), 5), [0, 25, 50, 75, 100])
        XCTAssertEqual(Detectors.evenlySpaced(Array(0..<1000), 400).count, 400)
        XCTAssertEqual(Detectors.evenlySpaced(Array(0..<1000), 400).last, 999)
    }
}
