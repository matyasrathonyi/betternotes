import XCTest

/// Blank PDF paper on a pinch out (seen on a device: 15 zooms with blank paper, up to 100% of a page for up to 67
/// frames, each with the live PDF pictures at their 64 MB cap). Paired in one build: the old logic (`-NibPreviewDropOld
/// YES -NibPDFLiveKeepAway YES`: the low-resolution preview goes once the tiles cover, live pictures stay on pages off
/// screen) and the new one, alternating. Tiles are slowed (`-NibSlowTiles`) as a scanned page draws on the iPad.
///
/// Each cycle: a page at rest (tiles cover it), a pinch in far (live pictures), then a pinch out below the fit, which
/// shows parts of the page and its neighbours the tiles never drew. Prints the app's `paperGap` events (`probe gap?`)
/// and `zoom` events (`zoomperf?`: `pdfLiveHeldMB`, `pdfLiveEvicted`, `pdfLive` skipped count) per mode.
///
/// A generated PDF of images (no private content): `TEST_RUNNER_PINCHOUT_PDF`, default
/// `/tmp/nib-pinchout/images.pdf`.
@MainActor
final class PDFPinchOutPaperUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testPinchOutPaperPaired() throws {
        let path = ProcessInfo.processInfo.environment["PINCHOUT_PDF"] ?? "/tmp/nib-pinchout/images.pdf"
        try XCTSkipUnless(FileManager.default.fileExists(atPath: path), "no PDF at \(path) (tools/bench/makepdf.swift)")
        var rows: [String] = []
        for run in 0..<4 {
            let old = run % 2 == 1
            launch(pdf: path, extra: ["-NibSlowTiles", "0.3"] + (old ? ["-NibPreviewDropOld", "YES", "-NibPDFLiveKeepAway", "YES"] : []))
            let w = app.windows.firstMatch.frame
            let c = CGPoint(x: w.midX, y: w.midY + 40)
            for (i, page) in [2, 5, 8, 11].enumerated() {
                _ = command("scroll place \(page) 0.1")
                waitCovered()
                try pinch(at: c, from: 100, to: 460, over: 0.5)
                settle(2)
                try pinch(at: c, from: 460, to: 60, over: 0.4)
                settle(0.15)
                if run < 2, i == 3 { shot("pinchout-\(old ? "old" : "new")") }
                settle(2)
            }
            let gap = command("probe gap?")
            let zoom = command("zoomperf?")
            rows.append("[pinchout] \(old ? "old" : "new") run \(run): gap \(gap) || zoom \(zoom)")
            app.terminate()
        }
        for r in rows { print(r) }
    }

    private func waitCovered() {
        let end = Date().addingTimeInterval(30)
        while !command("probe paper?").contains("fresh=1.00"), Date() < end { settle(0.5) }
        settle(0.5)
    }

    private func shot(_ name: String) {
        let image = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: image)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"].map({ URL(filePath: $0, directoryHint: .isDirectory) })
        else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? image.pngRepresentation.write(to: dir.appending(path: "\(name).png"))
    }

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

    private func launch(pdf: String, extra: [String]) {
        app = XCUIApplication()
        app.launchArguments += ["-NibTestHooks", "-NibCoaches", "off", "-NibNoPalmFilter", "-editorPreferences", "<7b7d>",
                                "-editorToolState", "<7b7d>", "-NibPencilOnly",
                                "-NibStorageRoot", "pinchout-\(UUID().uuidString.prefix(8))", "-NibImportPDF", pdf] + extra
        app.launch()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 90))
        XCTAssertTrue(app.element("canvas.0").waitForExistence(timeout: 60))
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
