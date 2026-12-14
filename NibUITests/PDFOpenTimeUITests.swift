import XCTest

/// PDF open time: library opens of a PDF notebook, for paired runs of builds or launch arguments in ONE test
/// run. Asks the app nothing, so the same runner drives older builds too: the timings come from the DEBUG open trace
/// (`-NibOpenTrace <path>`: each open's field `perf` event, every paper tile's draw and landing, readiness ticks), read on
/// the host.
///
/// `TEST_RUNNER_OPEN_VARIANTS="<name>=<bundle id>[|<launch args, '+' for spaces>];..."` (default: one variant `M`, this
/// build's app): each round launches every variant once, in an order rotated per round, so machine load hits all alike.
/// Older builds run side by side when installed under their own bundle ids.
/// `TEST_RUNNER_OPEN_TRACE_DIR=<dir>` (required, else skipped; traces go to `<dir>/<name>.trace`),
/// `TEST_RUNNER_OPEN_ROUNDS` (default 2), `TEST_RUNNER_OPEN_COUNT` (opens per launch, default 4),
/// `TEST_RUNNER_TABPICS_DIR=<dir>` with "Bench text.pdf", a generated PDF (no private content; default
/// `/tmp/nib-tabpdf`). Simulator timings are relative only.
@MainActor
final class PDFOpenTimeUITests: XCTestCase {
    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    func testPDFLibraryOpens() throws {
        let env = ProcessInfo.processInfo.environment
        let dir = env["TABPICS_DIR"] ?? "/tmp/nib-tabpdf"
        let text = dir + "/Bench text.pdf"
        try XCTSkipUnless(FileManager.default.fileExists(atPath: text), "no bench PDF in \(dir)")
        let traces = try XCTUnwrap(env["OPEN_TRACE_DIR"], "TEST_RUNNER_OPEN_TRACE_DIR not set")
        let variants: [(name: String, bundle: String?, args: [String])] = (env["OPEN_VARIANTS"] ?? "M=").split(separator: ";").map { spec in
            let parts = spec.split(separator: "=", maxSplits: 1).map(String.init)
            let rest = parts.count > 1 ? parts[1] : ""
            let bits = rest.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            let bundle = bits.first.flatMap { $0.isEmpty ? nil : $0 }
            let args = bits.count > 1 ? bits[1].split(separator: "+").map(String.init) : []
            return (parts[0], bundle, args)
        }
        let rounds = Int(env["OPEN_ROUNDS"] ?? "") ?? 2
        let count = Int(env["OPEN_COUNT"] ?? "") ?? 4
        for r in 0..<rounds {
            for i in 0..<variants.count {
                let v = variants[(i + r) % variants.count]
                let app = v.bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
                app.launchArguments += ["-NibTestHooks", "-NibCoaches", "off", "-NibNoPalmFilter", "-editorPreferences", "<7b7d>",
                                        "-editorToolState", "<7b7d>", "-NibPencilOnly", "-NibOpenTrace", "\(traces)/\(v.name).trace",
                                        "-NibStorageRoot", "pdfopen-\(UUID().uuidString.prefix(8))", "-NibImportPDF", text]
                app.launchArguments += v.args
                app.launch()
                XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 90), "\(v.name) launched")
                XCTAssertTrue(app.element("canvas.0").waitForExistence(timeout: 30), "\(v.name) opened")
                settle(2)
                for _ in 0..<count {
                    let close = app.element("editor.close")
                    XCTAssertTrue(close.waitForExistence(timeout: 10))
                    close.tap()
                    settle(1.5)
                    let cell = app.element("notebook.Bench text")
                    XCTAssertTrue(cell.waitForExistence(timeout: 10))
                    cell.tap()
                    settle(2.5)
                }
                app.terminate()
            }
        }
    }

    private func settle(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
}
