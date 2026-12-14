import XCTest

/// Zooming into a PDF showed its text at low resolution. In a screen recording the PDF text was the old tiles stretched by up to 5x for the whole pinch, sharp only 17 to 80 ms after it came
/// to rest. Now a picture of the visible part is drawn at the live zoom during the pinch (`PDFLiveDetail`).
///
/// Measured from the always-on `zoom` field event (`ZoomPerf`, test hook `zoomperf?`): `pdfSoftPct` is the share of
/// pinch frames where a visible PDF page showed less than 0.8 of the pixel density its zoom needed. The same binary
/// with `TEST_RUNNER_PDFZOOM_OLD=1` runs the old logic (`-NibPDFLiveOff YES`) and fails.
///
/// The PDF is generated (no private content): `TEST_RUNNER_PDFZOOM_PDF=<path>`, default
/// `/tmp/nib-pdfzoom/text.pdf`. Simulator timings are relative only.
@MainActor
final class PDFZoomSharpUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testPDFTextSharpDuringPinch() throws {
        let env = ProcessInfo.processInfo.environment
        let old = env["PDFZOOM_OLD"] == "1"
        let path = env["PDFZOOM_PDF"] ?? "/tmp/nib-pdfzoom/text.pdf"
        try XCTSkipUnless(FileManager.default.fileExists(atPath: path), "no PDF at \(path) (tools/bench/makepdf.swift)")
        launch(pdf: path, old: old)
        // Page 3 near the top of the screen: a neighbour above and below it.
        _ = command("scroll place 2 0.15")
        settle(3)
        let w = app.windows.firstMatch.frame
        let c = CGPoint(x: w.midX, y: w.midY + 40)
        // In about 3.7x, in again to the maximum, then back out to the fit (each after its picture is sharp).
        try pinch(at: c, from: 120, to: 440, over: 0.6)
        settle(2.5)
        print("[pdfzoom] after in 1: \(command("probe paper?"))")
        // Long enough for a picture of an image-heavy page (about 150 ms to draw in the simulator) to land.
        try pinch(at: c, from: 150, to: 330, over: 1.0)
        settle(2.5)
        print("[pdfzoom] after in 2: \(command("probe paper?"))")
        print("[pdfzoom] surf: \(command("surf"))")
        try pinch(at: c, from: 440, to: 80, over: 0.6)
        settle(2.5)
        print("[pdfzoom] after out: \(command("probe paper?"))")
        let events = command("zoomperf?")
        print("[pdfzoom] old=\(old ? 1 : 0) zoom events: \(events)")
        let zooms = events.components(separatedBy: " | ").compactMap { line -> [String: Any]? in
            guard let d = line.data(using: .utf8) else { return nil }
            return try? JSONSerialization.jsonObject(with: d) as? [String: Any]
        }
        let ins = zooms.filter { ($0["dir"] as? String) == "in" && ($0["paper"] as? String) == "pdf" }
        XCTAssertGreaterThanOrEqual(ins.count, 2, "two pinches in on PDF paper: \(events)")
        for (i, z) in ins.enumerated() {
            let soft = (z["pdfSoftPct"] as? NSNumber)?.doubleValue ?? 100
            let frames = (z["pdfFrames"] as? NSNumber)?.intValue ?? 0
            XCTAssertGreaterThan(frames, 5, "pinch \(i): PDF frames counted: \(z)")
            // The first step (1.2x) and one picture's drawing time are soft; the rest of the pinch must not be.
            XCTAssertLessThan(soft, 45, "pinch \(i): PDF text soft in \(soft)% of the pinch's frames: \(z)")
            XCTAssertEqual(z["end"] as? String, "complete", "pinch \(i): \(z)")
        }
        // Nothing stays at rest: after the pinch out every live picture is gone.
        XCTAssertTrue(command("probe paper?").contains("live=-;"), "a live picture stayed at rest")
    }

    // MARK: Helpers

    /// Two fingers on the diagonal around `c`, `from` to `to` points apart, over `d` seconds.
    private func pinch(at c: CGPoint, from: Double, to: Double, over d: Double) throws {
        func path(_ s: Double) -> MultiTouch.Path {
            let k = 0.7071 / 2
            var steps: [MultiTouch.Step] = [.init(point: CGPoint(x: c.x + s * from * k, y: c.y + s * from * k), time: 0)]
            for i in 1...30 {
                let t = Double(i) / 30
                let r = (from + (to - from) * t) * k
                steps.append(.init(point: CGPoint(x: c.x + s * r, y: c.y + s * r), time: 0.05 + d * t))
            }
            return .init(steps: steps, liftAt: d + 0.06)
        }
        PathGesture.window = app.windows.firstMatch.frame
        try MultiTouch.perform([path(-1), path(1)])
    }

    private func launch(pdf: String, old: Bool) {
        app = XCUIApplication()
        app.launchArguments += ["-NibTestHooks", "-NibCoaches", "off", "-NibNoPalmFilter", "-editorPreferences", "<7b7d>",
                                "-editorToolState", "<7b7d>", "-NibPencilOnly",
                                "-NibStorageRoot", "pdfzoom-\(UUID().uuidString.prefix(8))", "-NibImportPDF", pdf]
        if old { app.launchArguments += ["-NibPDFLiveOff", "YES"] }
        app.launch()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 60))
        XCTAssertTrue(app.element("canvas.0").waitForExistence(timeout: 30))
        PathGesture.window = app.windows.firstMatch.frame
        settle(2)
    }

    private func settle(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    private func command(_ text: String) -> String {
        let field = app.element("debug.cmd")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let answer = app.element("debug.answer")
        let before = (answer.value as? String) ?? ""
        field.tap()
        field.typeText(text + "\n")
        let end = Date().addingTimeInterval(5)
        while ((answer.value as? String) ?? "") == before, Date() < end { settle(0.1) }
        return (answer.value as? String) ?? ""
    }
}
