import XCTest

/// A notebook page's input canvas (`PageCanvasView`) is a plain view, not a `PKCanvasView`.
/// No PencilKit gesture recogniser is installed on the page, VoiceOver sees the page as one element (not a scroll view
/// with PencilKit's per-stroke elements), and the pen still draws through Nib Ink on it.
///
/// Fails on the old code: the canvas was a `PKCanvasView` (a scroll view for XCUITest, `pkcanvas=1`) with
/// PencilKit's drawing gesture recogniser on it, and `debug.cmd canvashost` did not exist.
@MainActor
final class PageCanvasPlainViewUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testPageCanvasIsAPlainViewWithoutPencilKit() throws {
        launch()
        let canvas = app.element("canvas.0")
        XCTAssertNotEqual(canvas.elementType, .scrollView, "the page canvas is still a scroll view (PKCanvasView)")
        // The page stack names each page by its number (stage 5d, `PageStackView.setIndex`).
        XCTAssertEqual(canvas.label, "Page 1", "the page is not one accessibility element")

        let host = fields(command("canvashost"))
        print("[5e] canvas host: \(host)")
        XCTAssertEqual(host["canvashost"], "PageCanvasView", "\(host)")
        XCTAssertEqual(host["pkcanvas"], "0", "the page canvas is a PKCanvasView: \(host)")
        XCTAssertEqual(host["pkrecognizers"], "0", "PencilKit gesture recognisers on the page: \(host)")
        XCTAssertEqual(host["scroll"], "0", "\(host)")
        XCTAssertEqual(host["ax"], "1", "the page is not one accessibility element: \(host)")
        XCTAssertEqual(host["pinch"], "0", "\(host)")

        // The pen (a finger, any input on) still draws on the plain canvas through Nib Ink, and one undo (the bar's Undo) takes it back.
        let w = app.windows.firstMatch.frame
        try PathGesture.draw([CGPoint(x: w.midX - 120, y: w.midY), CGPoint(x: w.midX, y: w.midY + 30),
                              CGPoint(x: w.midX + 120, y: w.midY)], duration: 0.4, settle: 0.6)
        waitFor("estrokes", "1")
        // Undo through the bar: the debug command field keeps the keyboard focus after `command`, and takes Cmd-Z itself.
        app.element("editor.undo").tap()
        waitFor("estrokes", "0")
    }

    // MARK: Helpers

    private func launch() {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibTestHooks", "-NibAnyInput", "-NibCoaches", "off", "-NibNoPalmFilter",
                                "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>"]
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 20))
        app.element("library.new").tap()
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let name = app.element("newNotebook.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Plain Canvas")
        app.element("newNotebook.template.blank").tap()
        XCTAssertTrue(app.setSwitch("newNotebook.coverToggle", on: false))
        app.element("newNotebook.create").tap()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 20))
        XCTAssertTrue(app.element("canvas.0").waitForExistence(timeout: 10))
        PathGesture.window = app.windows.firstMatch.frame
        settle(1)
    }

    /// Waits up to 5 s for `key` in the engine ink status (`debug.cmd elength`) to read `value`.
    private func waitFor(_ key: String, _ value: String) {
        let end = Date().addingTimeInterval(5)
        var last: [String: String] = [:]
        repeat {
            last = fields(command("elength"))
            if last[key] == value { return }
            settle(0.3)
        } while Date() < end
        XCTFail("\(key) is not \(value): \(last)")
    }

    private func fields(_ s: String) -> [String: String] {
        var out: [String: String] = [:]
        for part in s.split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1)
            if kv.count == 2 { out[String(kv[0])] = String(kv[1]) }
        }
        return out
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
