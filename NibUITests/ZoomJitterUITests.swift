import XCTest

/// Zoom smoothness probe (zooming was rough, on the Mac and the iPhone too): real two-finger
/// pinches (XCTest's event synthesizer, `MultiTouch`) on a grid notebook full of ink, each traced frame by frame inside
/// the app (`ZoomTrace`: the content under the pinch's centre, each frame's scale step, missed frames). Prints one
/// `[zoomjitter]` line per pinch. Runs on the iPhone and the iPad.
/// Not a gate: simulator frame times are relative only. `TEST_RUNNER_NIB_EXTRA_ARGS` adds launch arguments.
@MainActor
final class ZoomJitterUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = PhoneRun.orientation
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    /// The notebook (on the phone: in edit mode, as the ink goes in).
    func testPinchTrace() throws { try trace(.notebook) }
    /// The phone's notebook reader: ink put in through Edit, then Done, and the pinches in the reader.
    func testPinchTraceReader() throws { try trace(.reader) }
    /// A whiteboard with 400 strokes.
    func testPinchTraceBoard() throws { try trace(.board) }
    /// A PDF notebook (`TEST_RUNNER_ZOOM_PDF`, default `/tmp/zj-pdf/text.pdf`, a generated PDF).
    func testPinchTracePDF() throws { try trace(.pdf) }

    enum Surface { case notebook, reader, board, pdf }

    private func trace(_ surface: Surface) throws {
        var open: [String]
        switch surface {
        case .notebook, .reader: open = ["-NibInjectEngine", "600", "-NibOpenNotebook", "Zoom Jitter"]
        case .board: open = ["-NibNewWhiteboard", "Zoom Board", "-NibBoardStrokes", "400"]
        case .pdf:
            let path = ProcessInfo.processInfo.environment["ZOOM_PDF"] ?? "/tmp/zj-pdf/text.pdf"
            try XCTSkipUnless(FileManager.default.fileExists(atPath: path), "no PDF at \(path)")
            open = ["-NibImportPDF", path]
        }
        app = XCUIApplication()
        app.launchArguments += PhoneRun.arguments(["-NibTestHooks", "-NibCoaches", "off", "-NibOnboarding", "off",
                                                   "-NibPencilOnly",
                                                   "-NibStorageRoot", "zoomjitter-\(UUID().uuidString.prefix(8))"] + open)
        app.launch()
        XCTAssertTrue(app.element("debug.cmd").waitForExistence(timeout: 60))
        if surface != .board { XCTAssertTrue(app.element("canvas.0").waitForExistence(timeout: 30)) }
        if surface == .notebook || surface == .reader {
            // The phone opens notebooks as a reader, where nothing can be written: Edit first, so the ink goes in.
            if app.buttons["Edit"].exists { app.buttons["Edit"].tap(); settle(1) }
            if app.element("debug.inject").waitForExistence(timeout: 5) { app.element("debug.inject").tap() }
            settle(2)
            if surface == .reader, app.buttons["Done"].exists { app.buttons["Done"].tap() }
        }
        settle(2)
        print("[zoomjitter] surface \(surface) reader-edit-button \(app.buttons["Edit"].exists)")
        let w = app.windows.firstMatch.frame
        PathGesture.window = w
        let phone = PhoneRun.isPhone
        // In at the middle, out at the middle, then in and out off centre (a third from the left, below the middle).
        let middle = CGPoint(x: w.midX, y: w.midY)
        let side = CGPoint(x: w.minX + w.width * 0.3, y: w.minY + w.height * 0.6)
        let near = phone ? 70.0 : 120.0, far = phone ? 230.0 : 400.0
        for (name, c, from, to) in [("in-middle", middle, near, far), ("out-middle", middle, far, near),
                                    ("in-side", side, near, far), ("out-side", side, far, near * 0.8)] {
            print("[zoomjitter] \(name) start: \(command(String(format: "zoomtrace %.0f,%.0f", c.x, c.y)))")
            try pinch(at: c, from: from, to: to, over: 0.8)
            settle(1.5)
            print("[zoomjitter] \(name): \(command("zoomtrace?"))")
            settle(0.5)
        }
    }

    /// Two fingers on the diagonal around `c`, `from` to `to` points apart, over `d` seconds at 60 steps a second.
    private func pinch(at c: CGPoint, from: Double, to: Double, over d: Double) throws {
        let n = Int(d * 60)
        func path(_ s: Double) -> MultiTouch.Path {
            let k = 0.7071 / 2
            var steps: [MultiTouch.Step] = [.init(point: CGPoint(x: c.x + s * from * k, y: c.y + s * from * k), time: 0)]
            for i in 1...n {
                let t = Double(i) / Double(n)
                // Geometric: the distance grows by the same factor each step, so an even zoom has even steps.
                let r = from * pow(to / from, t) * k
                steps.append(.init(point: CGPoint(x: c.x + s * r, y: c.y + s * r), time: 0.05 + d * t))
            }
            return .init(steps: steps, liftAt: d + 0.06)
        }
        try MultiTouch.perform([path(-1), path(1)], orientation: PhoneRun.isPhone && !PhoneRun.isLandscape ? .portrait : .landscapeRight)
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
