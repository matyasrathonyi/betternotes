import XCTest

/// Long PDF fast scroll (white pages showed while scrolling a long imported PDF quickly on the iPad). Imports one long notebook into a fresh test library, opens it, and flings through
/// it in bursts; prints the `scrollBlank` events (`ScrollBlankWatch`: blank page time, hitches) and the preview state.
///
/// `TEST_RUNNER_LONGPDF=<path>`: a notebook document (imported through the real importer) or a `.pdf` (a native Nib PDF
/// notebook, `-NibImportPDF`); skipped when unset. Private files stay on the host; the test prints numbers only, never a
/// title. `TEST_RUNNER_LONGPDF_ARGS=<args, '+' for spaces>` adds launch arguments (`-NibScrollPreviewOff+YES` for the old
/// behaviour). `TEST_RUNNER_LONGPDF_BURSTS` (default 3) bursts of `TEST_RUNNER_LONGPDF_FLINGS` (default 16) flings, and
/// `TEST_RUNNER_LONGPDF_WARM` (seconds before the first fling, default 2; previews are drawn in the background meanwhile).
@MainActor
final class LongPDFScrollUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    func testFastFlingsThroughLongPDF() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["LONGPDF"], FileManager.default.fileExists(atPath: path) else {
            throw XCTSkip("TEST_RUNNER_LONGPDF not set or missing")
        }
        let isPDF = path.lowercased().hasSuffix(".pdf")
        let bursts = Int(env["LONGPDF_BURSTS"] ?? "") ?? 3
        let flings = Int(env["LONGPDF_FLINGS"] ?? "") ?? 16
        let warm = Double(env["LONGPDF_WARM"] ?? "") ?? 2
        app = XCUIApplication()
        app.launchArguments = ["-NibTestHooks", "-NibCoaches", "off", "-NibNoPalmFilter", "-editorPreferences", "<7b7d>",
                               "-editorToolState", "<7b7d>", "-NibPencilOnly",
                               "-NibStorageRoot", "longpdf-\(UUID().uuidString.prefix(8))",
                               isPDF ? "-NibImportPDF" : "-NibLibraryImport", path]
        app.launchArguments += (env["LONGPDF_ARGS"] ?? "").split(separator: "+").map(String.init).filter { !$0.isEmpty }
        let t0 = Date()
        app.launch()
        if !isPDF {
            XCTAssertTrue(app.element("report.imported").waitForExistence(timeout: 600), "import finished")
            print("[longpdf] import took \(Int(Date().timeIntervalSince(t0))) s")
            app.element("libraryImport.close").tap()
            XCTAssertTrue(app.element("libraryImport.sheet").waitForNonExistence(timeout: 10), "report closed")
            settle(2)
            let cell = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'notebook.'")).firstMatch
            XCTAssertTrue(cell.waitForExistence(timeout: 20), "an imported notebook in the library")
            cell.tap()
        }
        XCTAssertTrue(app.element("canvas.0").waitForExistence(timeout: 120), "editor open")
        settle(warm)
        print("[longpdf] previews before: \(command("previews?"))")
        // Back-to-back flings in one injected record (`MultiTouch`): XCUITest's own drags wait for the scroll to rest
        // between gestures, so each moved only about one page. Each fling moves the finger up 60 % of the window in
        // 80 ms (about 6,000 pt/s), the next starts 250 ms later and adds to the momentum, like a hand flicking on.
        let w = app.windows.firstMatch.frame
        PathGesture.window = w
        for b in 0..<bursts {
            var paths: [MultiTouch.Path] = []
            for f in 0..<flings {
                let t0 = Double(f) * 0.25
                let x = w.width * 0.5, y0 = w.height * 0.8, dy = -w.height * 0.6
                var steps: [MultiTouch.Step] = [.init(point: CGPoint(x: x, y: y0), time: t0)]
                for i in 1...8 { steps.append(.init(point: CGPoint(x: x, y: y0 + dy * Double(i) / 8), time: t0 + 0.02 + 0.08 * Double(i) / 8)) }
                paths.append(.init(steps: steps, liftAt: t0 + 0.101))
            }
            try MultiTouch.perform(paths)
            settle(4)
            print("[longpdf] burst \(b + 1) done; previews: \(command("previews?"))")
        }
        print("[longpdf] scrollBlank: \(command("scrollblank?"))")
        print("[longpdf] scrollperf: \(command("scrollperf?"))")
        app.terminate()
    }

    private func settle(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    private func command(_ text: String) -> String {
        let field = app.element("debug.cmd")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let answer = app.element("debug.answer")
        let before = (answer.value as? String) ?? ""
        field.tap()
        field.typeText(text + "\n")
        let end = Date().addingTimeInterval(3)
        while ((answer.value as? String) ?? "") == before, Date() < end { settle(0.1) }
        return (answer.value as? String) ?? ""
    }
}
