import XCTest

/// The scripted session the ink instruments judge. The in-notebook ink switch and its test went when PencilKit
/// was removed.
///
/// `testInstrumentedSession` writes the field log of one session with no person: the synthetic replay
/// (strokes 0.25 s apart, so several settle together), finger strokes, a zoom to 2.5x, a scroll to the
/// top edge of the page (where the finished ink's area touches one page edge), 6 s idle, a rotation to
/// portrait and back while zoomed, a programmatic zoom to 1.6x, a zoom back,
/// and the app leaving the foreground (the chunk closes). The script then pulls the Field folder and
/// runs nib-ink-check. Environment (xcodebuild passes TEST_RUNNER_ variables): `INK_DEFECT` injects a
/// defect (`-inkInjectDefect`), `INK_RING` is `all` (every Nib frame as PNG, pixel detectors) or `off`
/// (timing detectors without the ring's cost), `INK_ARGS` adds launch arguments.
@MainActor
final class InkInstrumentsUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibTestHooks", "-editorPreferences", "<7b7d>", "-NibNoPalmFilter"]
    }

    private var status: String { (app.element("debug.status").value as? String) ?? "" }

    private func waitForStatus(_ fragment: String, _ message: String = "", timeout: TimeInterval = 10) {
        // The status label refreshes on demand (debug.refresh).
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: timeout))
        let deadline = Date().addingTimeInterval(timeout)
        while !status.contains(fragment), Date() < deadline {
            Thread.sleep(forTimeInterval: 0.7)
            let refresh = app.element("debug.refresh")
            if refresh.exists, refresh.isHittable { refresh.tap() }
        }
        XCTAssertTrue(status.contains(fragment), "\(message) expected \(fragment), status is \(status)")
    }

    /// Launches straight into a notebook (DEBUG `-NibOpenNotebook`; created on grid paper in this test
    /// library), so no typing in the New Notebook sheet.
    private func launchInNotebook(_ title: String) {
        app.launchArguments += ["-NibOpenNotebook", title]
        app.launch()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 30))
        waitForStatus("pages=", timeout: 15)
    }

    private func pinch(_ factor: Double) {
        let field = app.element("debug.pinch")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("\(factor),0\n")
    }

    private func drag(_ canvas: XCUIElement, _ a: CGVector, _ b: CGVector, velocity: CGFloat = 500) {
        canvas.coordinate(withNormalizedOffset: a)
            .press(forDuration: 0.03, thenDragTo: canvas.coordinate(withNormalizedOffset: b), withVelocity: XCUIGestureVelocity(rawValue: velocity), thenHoldForDuration: 0)
    }

    /// A debug command (EditorViewController.debugCommand), through the hooks' command field.
    private func command(_ text: String) {
        let field = app.element("debug.cmd")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(text + "\n")
    }

    func testInstrumentedSession() {
        let env = ProcessInfo.processInfo.environment
        var args = ["-NibAnyInput",
                    "-NibInkReplay", "synthetic", "-NibInkReplayRepeat", "1", "-NibInkReplayGap", "0.25",
                    "-inkFieldChunkSeconds", "600"]
        if env["INK_RING"] ?? "all" == "all" { args += ["-inkRingDumpAll", "-inkRingScale", "1", "-inkRing", "4"] } else { args += ["-inkRing", "0"] }
        if let d = env["INK_DEFECT"], !d.isEmpty, d != "none" { args += ["-inkInjectDefect", d] }
        // `INK_ARGS`: more launch arguments for A/B runs (for example `-inkHoverSim YES`).
        args += (env["INK_ARGS"] ?? "").split(separator: " ").map(String.init)
        // INK_TOOL=fountain|brush runs the session with that pen (replay and finger strokes).
        let tool = env["INK_TOOL"].flatMap { ["fountain", "brush"].contains($0) ? $0 : nil }
        // And INK_TOOL=highlighter|pencil with that tool.
        if let tool = tool ?? env["INK_TOOL"].flatMap({ ["highlighter", "pencil"].contains($0) ? $0 : nil }) {
            args += ["-NibInkReplayTool", tool]
        }
        app.launchArguments += args
        launchInNotebook("Ink Instruments")
        // The replay starts about 3 s after the editor shows: 11 corpus strokes 0.25 s apart. The status
        // label refreshes on demand.
        let deadline = Date().addingTimeInterval(120)
        while !status.contains("replay=done"), Date() < deadline {
            Thread.sleep(forTimeInterval: 3)
            app.element("debug.refresh").tap()
        }
        XCTAssertTrue(status.contains("replay=done"), "the replay did not finish, status is \(status)")
        let canvas = app.element("canvas.0")
        XCTAssertTrue(canvas.waitForExistence(timeout: 10))
        // The Ball Pen (the engine's pen) for the finger strokes; the replay draws with it already.
        command(tool.map { ["highlighter", "pencil"].contains($0) ? $0 : "\($0)pen" } ?? "ballpen")
        waitForStatus("engine=nib;", "the pen does not draw with Nib Ink")
        // Finger strokes: three single lines that settle alone, then six short ones in a row.
        for k in 0..<3 {
            let y = 0.62 + 0.04 * Double(k)
            drag(canvas, CGVector(dx: 0.15, dy: y), CGVector(dx: 0.6, dy: y + 0.01), velocity: 300)
            Thread.sleep(forTimeInterval: 1.0)
        }
        for k in 0..<6 {
            let x = 0.15 + 0.07 * Double(k)
            drag(canvas, CGVector(dx: x, dy: 0.78), CGVector(dx: x + 0.04, dy: 0.80), velocity: 800)
        }
        Thread.sleep(forTimeInterval: 3)
        // Zoom in, then to the page's top edge (the finished ink's area touches one page edge).
        pinch(2.5)
        Thread.sleep(forTimeInterval: 2)
        command("scroll top")
        Thread.sleep(forTimeInterval: 1)
        // Idle at the edge: nothing may be presented now.
        Thread.sleep(forTimeInterval: 6)
        command("scroll 200")
        Thread.sleep(forTimeInterval: 1)
        // A window resize while zoomed (the resize path keeps the zoom factor relative to fit) and
        // back, then a programmatic zoom (debug.pinch: `zoom(factor:)`, then the snap): the detectors judge
        // both.
        XCUIDevice.shared.orientation = .portrait
        Thread.sleep(forTimeInterval: 2)
        XCUIDevice.shared.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 2)
        pinch(1.6)
        Thread.sleep(forTimeInterval: 2)
        pinch(1)
        Thread.sleep(forTimeInterval: 4)
        app.element("debug.refresh").tap()
        print("[ink-instruments] status \(status)")
        // Leaving the foreground closes the field chunk.
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 3)
    }
}
