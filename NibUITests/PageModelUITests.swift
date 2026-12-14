import XCTest

/// A notebook page's ink is Nib's own model (`NibDrawing`). Writing with every pen type,
/// the pencil, undo and redo, the three erasers, saving and reopening convert no stroke to or from the tagged PencilKit
/// form (`debug.cmd pkconv?`, which counts `EngineInk.encode` and `EngineInk.decode`), and the reopened page holds what
/// was drawn. Previously every pen lift encoded a PencilKit stroke and every save decoded the whole page, so the
/// count was above zero after the first stroke.
@MainActor
final class PageModelUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    private func launch(fresh: Bool) {
        app = fresh ? XCUIApplication.freshLibrary() : XCUIApplication()
        if !fresh { app.launchArguments = ["-NibStorageRoot", "uitest-\(UUID().uuidString)"] }
        app.launchArguments += ["-NibTestHooks", "-NibAnyInput", "-NibCoaches", "off", "-NibNoPalmFilter",
                                "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>"]
        app.launch()
    }

    func testPagePathMakesNoPencilKitConversions() throws {
        launch(fresh: true)
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 20))
        app.element("library.new").tap()
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let name = app.element("newNotebook.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Page Model")
        app.element("newNotebook.template.grid").tap()
        XCTAssertTrue(app.setSwitch("newNotebook.coverToggle", on: false))
        app.element("newNotebook.create").tap()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 20))
        waitForStatus("pages=1;")
        XCTAssertTrue(canvas.waitForExistence(timeout: 10))
        PathGesture.window = app.windows.firstMatch.frame
        settle(1)
        XCTAssertTrue(command("pkconv0").hasPrefix("pkconv="), "no pkconv command: \(command("pkconv?"))")

        // Every pen type and the pencil, one row each.
        for (i, type) in ["ball", "fountain", "brush"].enumerated() {
            pen(type)
            waitForStatus("engine=nib;")
            let y = 0.12 + Double(i) * 0.08
            try draw([point(0.15, y), point(0.45, y + 0.004), point(0.75, y)])
        }
        tapTool("tool.pencil")
        try draw([point(0.15, 0.36), point(0.45, 0.364), point(0.75, 0.36)])
        XCTAssertEqual(count("estrokes"), 4, status)

        // Undo and redo the last stroke.
        undo()
        XCTAssertEqual(count("estrokes"), 3, "undo: \(status)")
        redo()
        XCTAssertEqual(count("estrokes"), 4, "redo: \(status)")

        // The three erasers across every row, each undone but the last.
        key("e")
        waitForStatus("tool=eraser;")
        for mode in ["precision", "standard", "stroke"] {
            selectEraserMode(mode)
            try erase(x: 0.45)
            if mode != "stroke" { undo() }
        }
        XCTAssertEqual(count("estrokes"), 0, "the stroke eraser took every row: \(status)")
        undo()
        XCTAssertEqual(count("estrokes"), 4, "undo of the stroke eraser: \(status)")
        settle(2)
        let length = inkLength()
        XCTAssertGreaterThan(length, 100, "no ink: \(command("elength"))")

        let editing = command("pkconv?")
        XCTAssertEqual(editing, "pkconv=0", "the page's pen, eraser and undo paths converted strokes to or from PencilKit")

        // Saved and read back: the same ink, and no conversion from the editing above through the save on close, the
        // library and the reopen (the counter is not reset in between: it is still 0 from the check above).
        let close = app.element("editor.close")
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        close.tap()
        let tile = app.element("notebook.Page Model")
        XCTAssertTrue(tile.waitForExistence(timeout: 15))
        settle(2)
        tile.tap()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 20))
        waitForStatus("estrokes=4;", timeout: 20)
        XCTAssertEqual(inkLength(), length, accuracy: 0.05, "the reopened page's ink differs")
        app.element("debug.refresh").tap()
        settle(1)
        XCTAssertEqual(command("pkconv?"), "pkconv=0", "closing, saving, the library or reopening the page converted strokes")
    }

    // MARK: Helpers

    private var canvas: XCUIElement { app.element("canvas.0") }
    private var status: String { (app.element("debug.status").value as? String) ?? "" }

    private func value(_ key: String) -> String {
        guard let r = status.range(of: "\(key)=") else { return "" }
        return String(status[r.upperBound...].prefix { $0 != ";" })
    }

    private func count(_ key: String) -> Int { Int(value(key).prefix { $0.isNumber }) ?? -1 }

    private func waitForStatus(_ fragment: String, _ message: String = "", timeout: TimeInterval = 10) {
        let predicate = NSPredicate(format: "value CONTAINS %@", fragment)
        let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: app.element("debug.status"))],
                                      timeout: timeout)
        XCTAssertEqual(result, .completed, "\(message) expected \(fragment), status is \(status)")
    }

    private func settle(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    private func point(_ x: Double, _ y: Double) -> CGPoint {
        let f = canvas.frame.intersection(app.windows.firstMatch.frame)
        return CGPoint(x: f.minX + f.width * x, y: f.minY + f.height * y)
    }

    private func key(_ k: String) {
        app.typeKey(k, modifierFlags: [])
        settle(0.4)
    }

    private func undo() {
        app.typeKey("z", modifierFlags: .command)
        settle(0.8)
        app.element("debug.refresh").tap()
        settle(0.3)
    }

    private func redo() {
        app.typeKey("z", modifierFlags: [.command, .shift])
        settle(0.8)
        app.element("debug.refresh").tap()
        settle(0.3)
    }

    private func tapTool(_ id: String) {
        let b = app.element(id)
        if !b.waitForExistence(timeout: 2) || !b.isHittable { key("w") }
        XCTAssertTrue(b.waitForExistence(timeout: 5))
        b.tap()
        settle(0.5)
    }

    /// The pen with `type` (fountain, ball, brush) from the pen popover.
    private func pen(_ type: String) {
        key("p")
        waitForStatus("tool=pen;")
        let pen = app.element("tool.pen")
        XCTAssertTrue(pen.waitForExistence(timeout: 5))
        pen.tap()
        let tile = app.element("penType.\(type)")
        if !tile.waitForExistence(timeout: 2) { pen.tap() }
        XCTAssertTrue(tile.waitForExistence(timeout: 5), "pen popover did not open")
        tile.tap()
        settle(0.4)
        app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
        settle(0.5)
        if tile.exists, tile.isHittable { pen.tap(); settle(0.5) }
    }

    private func draw(_ points: [CGPoint]) throws {
        let before = count("estrokes")
        try PathGesture.draw(points, duration: 0.5)
        let deadline = Date().addingTimeInterval(5)
        while count("estrokes") == before, Date() < deadline { settle(0.1) }
        settle(0.4)
    }

    /// One vertical eraser drag across all rows at `x`; waits for the model (the erase lands 0.12 s after lift).
    private func erase(x: Double) throws {
        let before = status
        try PathGesture.draw([point(x, 0.06), point(x + 0.005, 0.25), point(x, 0.5)], duration: 0.6)
        let deadline = Date().addingTimeInterval(5)
        while status == before, Date() < deadline { settle(0.1) }
        settle(0.8)
        app.element("debug.refresh").tap()
        settle(0.3)
    }

    /// The engine ink's visible centre-line length (`debug.cmd elength`, `evis`).
    private func inkLength() -> Double {
        let answer = command("elength")
        guard let r = answer.range(of: "evis=") else { XCTFail("elength: \(answer)"); return -1 }
        return Double(answer[r.upperBound...].prefix { $0 != ";" }) ?? -1
    }

    private func command(_ text: String) -> String {
        let field = app.element("debug.cmd")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let answer = app.element("debug.answer")
        let before = (answer.value as? String) ?? ""
        field.tap()
        field.typeText(text + "\n")
        let end = Date().addingTimeInterval(2)
        while ((answer.value as? String) ?? "") == before, Date() < end { settle(0.1) }
        return (answer.value as? String) ?? ""
    }

    private func selectEraserMode(_ mode: String) {
        let style = app.element("options.eraserMode")
        XCTAssertTrue(style.waitForExistence(timeout: 5))
        style.tap()
        let tile = app.element("eraserType.\(mode)")
        XCTAssertTrue(tile.waitForExistence(timeout: 5))
        tile.tap()
        app.closePopover(tile, tapAt: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.95)))
        settle(0.5)
    }
}
