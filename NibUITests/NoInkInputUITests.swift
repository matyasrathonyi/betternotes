import XCTest

/// No ink input (`-NibNoInkInput YES`, `InkInputPolicy`): the Mac and iPhone mode, forced on the iPad simulator. A drag
/// on the page adds no stroke, a drawing tool's key does nothing, Writing and Eraser are gone from the tool row, a text
/// box can still be added, and the lasso still moves and deletes ink that is already on the page (each one undo step).
/// Both tests save a screenshot of the notebook (tool row included) to `NIB_NO_INK_SHOTS` when it is set
/// (`TEST_RUNNER_NIB_NO_INK_SHOTS`).
@MainActor
final class NoInkInputUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testNoInkInputKeepsObjectsAndLassoButDrawsNothing() throws {
        launch(noInk: true)
        newNotebook("No Ink")
        XCTAssertTrue(app.element("tool.lasso").exists)
        XCTAssertFalse(app.element("tool.writing").exists, "Writing is shown without ink input")
        XCTAssertFalse(app.element("tool.eraser").exists, "Eraser is shown without ink input")
        XCTAssertTrue(app.element("tool.text").exists)
        waitForStatus("tool=lasso;")
        shot("no-ink-on")

        // Ink already on the page (as from an iPad): two strokes through the test hook, not through input.
        let inject = app.element("debug.inject")
        inject.tap()
        settle(0.5)
        inject.tap()
        settle(0.8)
        let start = ink()
        XCTAssertEqual(start.strokes, 2, "seeded strokes: \(ask("elength"))")

        // A finger drag on blank paper (finger drawing is on, -NibAnyInput) adds no stroke.
        let canvas = app.element("canvas.0").frame
        let blankY = canvas.minY + canvas.height * 0.7
        try PathGesture.draw([CGPoint(x: canvas.minX + 80, y: blankY), CGPoint(x: canvas.midX, y: blankY + 30),
                              CGPoint(x: canvas.maxX - 80, y: blankY)], duration: 0.6)
        settle(1)
        XCTAssertEqual(ink().strokes, 2, "a drag drew: \(ask("elength"))")
        // The pen's key does not bring the pen back, and a drag after it draws nothing either.
        tapBlank()
        app.typeKey("p", modifierFlags: [])
        settle(0.6)
        waitForStatus("tool=lasso;")
        try PathGesture.draw([CGPoint(x: canvas.minX + 80, y: blankY + 60), CGPoint(x: canvas.maxX - 80, y: blankY + 70)],
                             duration: 0.5)
        settle(1)
        XCTAssertEqual(ink().strokes, 2, "a drag after the pen key drew: \(ask("elength"))")
        _ = ask("objects deselect")

        // A text box: the Text tool, a tap on the page, typing.
        app.element("tool.text").tap()
        settle(0.6)
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: canvas.midX, dy: canvas.minY + canvas.height * 0.55)).tap()
        settle(1)
        app.typeText("No ink")
        settle(0.6)
        // A tap off the box ends typing (the Text tool is one-shot: the Lasso is back already, and a second tap on
        // it would open its options over the debug field).
        tapBlank()
        settle(1)
        waitForStatus("tool=lasso;")
        let boxes = ask("objframes")
        XCTAssertTrue(boxes.contains("text:"), "no text box: \(boxes)")
        XCTAssertEqual(ink().strokes, 2)

        // Lasso the seeded ink and move it: the strokes keep their size and move with the drag; undo puts them back.
        // The hook's strokes run from x 90 to the page width less 120, so the page is the box's right edge plus 120.
        let scale = canvas.width / (start.box.maxX + 120)
        func screen(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: canvas.minX + x * scale, y: canvas.minY + y * scale) }
        let a = screen(start.box.minX - 30, start.box.minY - 30), b = screen(start.box.maxX + 30, start.box.maxY + 30)
        lasso(around: CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y))
        let grab = screen(start.box.midX, start.box.minY + 2)
        let origin = app.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: grab.x, dy: grab.y))
            .press(forDuration: 0.3, thenDragTo: origin.withOffset(CGVector(dx: grab.x + 40, dy: grab.y + 120)),
                   withVelocity: 400, thenHoldForDuration: 0.2)
        settle(1)
        let moved = ink()
        XCTAssertEqual(moved.strokes, 2)
        XCTAssertGreaterThan(moved.box.minY - start.box.minY, 30, "the lasso did not move the ink: \(start.box) -> \(moved.box)")
        XCTAssertEqual(moved.box.width, start.box.width, accuracy: 0.5, "the move changed the ink's size")
        app.element("editor.undo").tap()
        settle(0.8)
        XCTAssertEqual(ink().box.minY, start.box.minY, accuracy: 0.5, "undo of the move")
        app.element("editor.redo").tap()
        settle(0.8)
        XCTAssertEqual(ink().box.minY, moved.box.minY, accuracy: 0.5, "redo of the move")

        // Delete through the lasso, then undo.
        let c = screen(moved.box.minX - 30, moved.box.minY - 30), d = screen(moved.box.maxX + 30, moved.box.maxY + 30)
        lasso(around: CGRect(x: c.x, y: c.y, width: d.x - c.x, height: d.y - c.y))
        let transform = app.element("selection.transform")
        XCTAssertTrue(transform.waitForExistence(timeout: 5), "no lasso bar")
        transform.tap()
        settle(0.5)
        let delete = app.element("selection.delete")
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        delete.tap()
        settle(0.8)
        XCTAssertEqual(ink().strokes, 0, "delete: \(ask("elength"))")
        app.element("editor.undo").tap()
        settle(0.8)
        XCTAssertEqual(ink().strokes, 2, "undo of delete: \(ask("elength"))")
    }

    /// The same notebook without the launch argument: Writing and Eraser are there and a drag draws (the iPad as
    /// before), for the screenshot beside the no-ink one.
    func testWithoutTheArgumentTheIPadStillDraws() throws {
        launch(noInk: false)
        newNotebook("Ink")
        XCTAssertTrue(app.element("tool.writing").exists)
        XCTAssertTrue(app.element("tool.eraser").exists)
        app.typeKey("p", modifierFlags: [])
        waitForStatus("tool=pen;")
        shot("no-ink-off")
        let canvas = app.element("canvas.0").frame
        let y = canvas.minY + canvas.height * 0.4
        try PathGesture.draw([CGPoint(x: canvas.minX + 80, y: y), CGPoint(x: canvas.maxX - 80, y: y + 20)], duration: 0.6)
        settle(1)
        XCTAssertEqual(ink().strokes, 1, "the pen drew nothing: \(ask("elength"))")
    }

    // MARK: Helpers

    struct Ink {
        var strokes: Int
        /// The ink's centre-line box, page points.
        var box: CGRect
    }

    private func ink() -> Ink {
        let f = fields(ask("elength"))
        let b = (f["ebox"] ?? "").split(separator: ",").compactMap { Double($0) }
        return Ink(strokes: Int(f["estrokes"] ?? "") ?? -1,
                   box: b.count == 4 ? CGRect(x: b[0], y: b[1], width: b[2], height: b[3]) : .null)
    }

    /// A loop round `r` (window points) with the Lasso; the selection bar shows.
    private func lasso(around r: CGRect) {
        _ = ask("objects deselect")
        if !status.contains("tool=lasso;") { app.element("tool.lasso").tap() }
        waitForStatus("tool=lasso;")
        tapBlank()
        let loop = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY),
                    CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.minX, y: r.minY + 10)]
        XCTAssertNoThrow(try PathGesture.draw(loop, duration: 1.0))
        XCTAssertTrue(app.element("selection.actions").waitForExistence(timeout: 5), "the lasso selected nothing: \(ask("elength"))")
        settle(0.5)
    }

    /// A tap on blank paper low on the page: it takes the focus from the command field and puts a selection down.
    private func tapBlank() {
        let canvas = app.element("canvas.0").frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: canvas.maxX - 60, dy: canvas.maxY - 60)).tap()
        settle(0.4)
    }

    private func launch(noInk: Bool) {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibTestHooks", "-NibAnyInput", "-NibCoaches", "off", "-NibNoPalmFilter",
                                "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>", "-editorLassoOptions", "<7b7d>",
                                // The software keyboard would cover the paper the test taps to end typing.
                                "-NibHideSoftwareKeyboard"]
        if noInk { app.launchArguments += ["-NibNoInkInput", "YES"] }
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 20))
    }

    private func newNotebook(_ title: String) {
        app.element("library.new").tap()
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let name = app.element("newNotebook.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText(title)
        app.element("newNotebook.template.blank").tap()
        XCTAssertTrue(app.setSwitch("newNotebook.coverToggle", on: false))
        app.element("newNotebook.create").tap()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 20))
        waitForStatus("pages=1;")
        XCTAssertTrue(app.element("canvas.0").waitForExistence(timeout: 10))
        PathGesture.window = app.windows.firstMatch.frame
        settle(1)
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let dir = ProcessInfo.processInfo.environment["NIB_NO_INK_SHOTS"], !dir.isEmpty else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }

    private var status: String { (app.element("debug.status").value as? String) ?? "" }

    private func fields(_ s: String) -> [String: String] {
        var out: [String: String] = [:]
        for part in s.split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2 { out[kv[0]] = kv[1] }
        }
        return out
    }

    private func waitForStatus(_ fragment: String, timeout: TimeInterval = 10) {
        let predicate = NSPredicate(format: "value CONTAINS %@", fragment)
        let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: app.element("debug.status"))],
                                      timeout: timeout)
        XCTAssertEqual(result, .completed, "expected \(fragment), status is \(status)")
    }

    private func settle(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    private func ask(_ text: String) -> String {
        let field = app.element("debug.cmd")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let answer = app.element("debug.answer")
        let before = (answer.value as? String) ?? ""
        field.tap()
        field.typeText(text + "\n")
        let end = Date().addingTimeInterval(2)
        while ((answer.value as? String) ?? "") == before, Date() < end { settle(0.1) }
        let value = (answer.value as? String) ?? ""
        let gone = Date().addingTimeInterval(3)
        while app.keyboards.count > 0, Date() < gone { settle(0.1) }
        return value
    }
}
