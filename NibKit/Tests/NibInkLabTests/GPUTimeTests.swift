import XCTest
import CoreGraphics
import NibStroke
@testable import NibInkLab

/// The ledger's GPU time records (kind 9), joined to presents by layer and content.
final class GPUTimeTests: XCTestCase {
    let surf: UInt32 = 1
    let cam = Camera(page: 7, visible: CGRect(x: 0, y: 0, width: 600, height: 800), scale: 1)
    let place = Placement(pageRect: CGRect(x: 0, y: 0, width: 600, height: 800), pixelsPerPoint: 2)
    let header: [String: Any] = ["format": "nib.field", "launch": "g", "device": "iPad16,3", "screen": ["scale": 2, "maxFPS": 120]]

    /// Ten input frames of 1..10 ms and two other frames of 20 ms. The GPU record arrives after its present
    /// (the completed handler runs later) and one has zero times (Metal gave none), so it is left out.
    func makeRun() throws -> InkRun {
        var e = FieldEncoder()
        e.layer(surf, .surface, page: 7, time: 0)
        var t = 10.0
        for i in 1...12 {
            let content = UInt64(100 + i), input = i <= 10
            e.present(surf, seq: UInt64(i), content: content, strokes: [1], camera: cam, placement: place, time: t)
            let ms = input ? Double(i) : 20
            e.gpu(surf, content: content, start: t - 0.03, end: t - 0.03 + ms / 1000, input: input, time: t + 0.02)
            t += 1.0 / 120
        }
        e.present(surf, seq: 13, content: 113, strokes: [1], camera: cam, placement: place, time: t)
        e.gpu(surf, content: 113, start: 0, end: 0, input: true, time: t + 0.02)
        return InkRun(label: "g", chunks: [try FieldDecoder.decode(e.chunk(header: header))])
    }

    func testRecordRoundTripsAndJoinsPresents() throws {
        let r = try makeRun()
        XCTAssertEqual(r.gpuTimes.count, 12)
        let g = try XCTUnwrap(r.gpuTimes[InkRun.Key(layer: surf, value: 103)])
        XCTAssertEqual(g.milliseconds, 3, accuracy: 1e-6)
        XCTAssertTrue(g.input)
        XCTAssertNil(r.gpuTimes[InkRun.Key(layer: surf, value: 113)])
        XCTAssertEqual(r.gpuMilliseconds(input: true).count, 10)
        let other = r.gpuMilliseconds(input: false)
        XCTAssertEqual(other.count, 2)
        for ms in other { XCTAssertEqual(ms, 20, accuracy: 1e-6) }
        XCTAssertEqual(r.gpuMilliseconds().count, 12)
        let json = r.records.map(LedgerJSON.object).filter { ($0["k"] as? String) == "gpu" }
        XCTAssertEqual(json.count, 13)
        XCTAssertEqual(json[0]["content"] as? UInt64, 101)
        XCTAssertEqual(json[0]["input"] as? Bool, true)
    }

    func testReportShowsPercentiles() throws {
        let rep = RunReport(run: try makeRun(), results: [])
        XCTAssertEqual(rep.costs["gpu.input.frames"], 10)
        XCTAssertEqual(rep.costs["gpu.input.p50Ms"] ?? 0, 5, accuracy: 1e-6)
        XCTAssertEqual(rep.costs["gpu.input.p95Ms"] ?? 0, 10, accuracy: 1e-6)
        XCTAssertEqual(rep.costs["gpu.other.frames"], 2)
        XCTAssertTrue(rep.markdown.contains("GPU time of live stroke frames: p50 5.00 ms, p95 10.00 ms"))
    }
}
