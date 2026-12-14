import XCTest

/// The whiteboard's Zoom Window pane writes and erases with Nib Ink, as the board does. Real
/// finger paths in the pane make Nib Ink strokes on the board (the board's model, the pane's surface; nothing on a
/// PencilKit canvas), each of the three erasers is Nib's in the pane (PencilKit's bitmap eraser dropped the Nib Ink mask
/// flag there), and every stroke and erase gesture is one undo step in the board's document. Before
/// this the pane drew PencilKit strokes with the board's PencilKit tool (`engine` stayed 0).
@MainActor
final class BoardZoomWindowNibInkUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    private func launch() {
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "uitest-boardzoom-\(UUID().uuidString)", "-libraryViewMode", "grid",
                               "-librarySort", "modified", "-NibTestHooks", "-editorPreferences",
                               // Auto Advance off: the box stays over the strokes the eraser crosses.
                               "<7b227a6f6f6d57696e646f774175746f416476616e6365223a66616c73657d>",
                               "-editorToolState", "<7b7d>", "-NibAnyInput", "-NibAppearance", "light",
                               "-NibNewWhiteboard", "Zoom Board", "-NibAccessory", "zoom"]
        app.launch()
        XCTAssertTrue(app.element("board.canvas").waitForExistence(timeout: 30), "whiteboard did not open")
        XCTAssertTrue(app.element("debug.cmd").waitForExistence(timeout: 10), "no board test hooks")
        XCTAssertTrue(area.waitForExistence(timeout: 15), "the zoom pane did not open")
        PathGesture.window = app.windows.firstMatch.frame
        settle(1)
    }

    /// Ball pen strokes in the pane are Nib Ink strokes on the board, one undo step each; each eraser mode erases them
    /// in the pane as Nib's eraser, one undo step per gesture.
    func testPaneDrawsAndErasesNibInkWithOneUndoStep() throws {
        launch()
        let picked = fields(command("btool ball"))
        XCTAssertEqual(picked["nib"], "1", "\(picked)")
        try drawInPane(y: 0.5)
        var f = status()
        XCTAssertEqual(int(f, "engine"), 1, "the pane's stroke is not a Nib Ink stroke: \(f)")
        XCTAssertEqual(int(f, "pk"), 0, "\(f)")
        XCTAssertEqual(int(f, "surface"), 1, "the board's surface should show the pane's stroke: \(f)")
        var z = fields(command("zoompane?"))
        XCTAssertEqual(z["psurface"], "1", "the pane's surface should show the stroke: \(z)")
        XCTAssertEqual(z["pcanvas"], "0", "\(z)")
        XCTAssertEqual(z["pnib"], "1", "\(z)")
        XCTAssertEqual(z["ppk"], "0", "\(z)")
        shot("board-zoom-pane-nib-stroke")
        undo()
        f = status()
        XCTAssertEqual(int(f, "engine"), 0, "one undo should take the pane's stroke off: \(f)")
        XCTAssertEqual(f["undo"], "0", "the stroke was more than one undo step: \(f)")
        XCTAssertEqual(fields(command("zoompane?"))["psurface"], "0", "undo should take the stroke off the pane")
        redo()
        XCTAssertEqual(int(status(), "engine"), 1, "redo")

        for y in [0.3, 0.7] { try drawInPane(y: y) }
        XCTAssertEqual(int(status(), "engine"), 3, "\(status())")
        for mode in ["precision", "standard", "stroke"] {
            let before = status()
            let tool = fields(command("btool \(mode)"))
            XCTAssertEqual(tool["tool"], "eraser", "\(tool)")
            try eraseInPane(x: 0.5)
            let after = status()
            XCTAssertEqual(int(after, "pk"), 0, "\(mode): erasing left PencilKit strokes: \(after)")
            switch mode {
            case "precision":
                XCTAssertEqual(int(after, "masked"), 3, "\(mode) should mask the three strokes: \(after)")
                XCTAssertEqual(int(after, "engine"), 3, "\(after)")
            case "standard":
                XCTAssertGreaterThan(int(after, "engine"), int(before, "engine"), "\(mode) split nothing: \(after)")
            default:
                XCTAssertEqual(int(after, "engine"), 0, "\(mode) should take the three strokes: \(after)")
            }
            z = fields(command("zoompane?"))
            XCTAssertEqual(z["psurface"], after["engine"], "\(mode): the pane shows the erase: \(z)")
            XCTAssertEqual(z["pcanvas"], "0", "\(mode): \(z)")
            XCTAssertEqual(z["ppk"], "0", "\(mode): PencilKit's gesture is on with the eraser: \(z)")
            shot("board-zoom-pane-erase-\(mode)")
            undo()
            let undone = status()
            XCTAssertEqual(undone["engine"], before["engine"], "\(mode): one undo: \(undone)")
            XCTAssertEqual(undone["masked"], before["masked"], "\(mode): undo masks: \(undone)")
            redo()
            let redone = status()
            XCTAssertEqual(redone["engine"], after["engine"], "\(mode): redo: \(redone)")
            XCTAssertEqual(redone["masked"], after["masked"], "\(mode): redo masks: \(redone)")
            XCTAssertEqual(redone["redo"], "0", "\(mode): more than one step to redo")
            undo()
            XCTAssertEqual(status()["engine"], before["engine"], "\(mode): undo after redo")
        }
    }

    // MARK: Helpers

    private var area: XCUIElement { app.element("zoomWindow.area") }

    private func settle(_ s: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }

    private func command(_ text: String) -> String {
        let field = app.element("debug.cmd")
        let answer = app.element("debug.answer")
        // A marker first, so the same answer twice in a row is still seen as new.
        field.tap()
        field.typeText("noop\n")
        settle(0.2)
        let before = (answer.value as? String) ?? ""
        field.tap()
        field.typeText(text + "\n")
        let end = Date().addingTimeInterval(3)
        while ((answer.value as? String) ?? "") == before, Date() < end { settle(0.1) }
        return (answer.value as? String) ?? ""
    }

    private func status() -> [String: String] { fields(command("bstatus")) }

    private func fields(_ s: String) -> [String: String] {
        var out: [String: String] = [:]
        for part in s.split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2 { out[kv[0]] = kv[1] }
        }
        return out
    }

    private func int(_ f: [String: String], _ k: String) -> Int { Int(f[k] ?? "") ?? -1 }

    private func undo() { app.element("editor.undo").tap(); settle(0.6) }
    private func redo() { app.element("editor.redo").tap(); settle(0.6) }

    private func panePoint(_ x: Double, _ y: Double) -> CGPoint {
        let f = area.frame
        return CGPoint(x: f.minX + f.width * x, y: f.minY + f.height * y)
    }

    private func drawInPane(y: Double) throws {
        try PathGesture.draw([panePoint(0.2, y), panePoint(0.5, y + 0.03), panePoint(0.8, y)], duration: 0.5)
        settle(0.8)
    }

    private func eraseInPane(x: Double) throws {
        try PathGesture.draw([panePoint(x, 0.12), panePoint(x + 0.005, 0.5), panePoint(x, 0.9)], duration: 0.6)
        settle(0.8)
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] else { return }
        let url = URL(filePath: dir, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: url.appending(path: "\(name).png"))
    }
}
