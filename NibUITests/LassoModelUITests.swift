import XCTest

/// The lasso, its actions and the clipboard on Nib's own page model. Two Nib Ink strokes are
/// lassoed, moved, resized, rotated, deleted, copied and pasted (on the same page and into another notebook) and turned
/// into text, each one undo step; the page's ink (`elength`: stroke count and box, page points) follows every step and
/// every undo, and the selection image holds the selected ink (`selimage`).
@MainActor
final class LassoModelUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testLassoActionsOnTheModelWithUndo() throws {
        launch()
        newNotebook("Lasso Model")
        let w = app.windows.firstMatch.frame
        app.typeKey("p", modifierFlags: [])
        waitForStatus("tool=pen;")
        let y = w.midY - 60
        try PathGesture.draw([CGPoint(x: w.midX - 200, y: y), CGPoint(x: w.midX - 60, y: y + 10), CGPoint(x: w.midX + 40, y: y)],
                             duration: 0.6)
        settle(0.6)
        try PathGesture.draw([CGPoint(x: w.midX - 200, y: y + 60), CGPoint(x: w.midX - 60, y: y + 50), CGPoint(x: w.midX + 40, y: y + 64)],
                             duration: 0.6)
        settle(1)
        let start = ink()
        XCTAssertEqual(start.strokes, 2, "two strokes: \(ask("elength"))")

        // Lasso both.
        // The loop starts on the page (a loop begun on the grey round the page does not start a lasso).
        let around = CGRect(x: w.midX - 225, y: y - 70, width: 330, height: 200)
        lassoAll(around: around)

        // Move: a drag from the selected ink.
        let origin = app.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: w.midX - 60, dy: y + 8))
            .press(forDuration: 0.3, thenDragTo: origin.withOffset(CGVector(dx: w.midX + 90, dy: y + 108)), withVelocity: 400,
                   thenHoldForDuration: 0.2)
        settle(1)
        let moved = ink()
        // Where the moved ink is on screen: the loop moved with the drag (150, 100 window points).
        let movedLoop = around.offsetBy(dx: 150, dy: 100).insetBy(dx: -10, dy: -20)
        XCTAssertEqual(moved.strokes, 2)
        XCTAssertGreaterThan(moved.box.minX - start.box.minX, 30, "the move did not move the ink: \(start.box) -> \(moved.box)")
        XCTAssertGreaterThan(moved.box.minY - start.box.minY, 20, "the move did not move the ink: \(start.box) -> \(moved.box)")
        XCTAssertEqual(moved.box.width, start.box.width, accuracy: 0.5, "a move changed the ink's size")
        undo()
        assertBox(ink().box, start.box, "undo of the move")
        redo()
        assertBox(ink().box, moved.box, "redo of the move")

        // Resize (1.5x about the selection's centre) and rotate (the Transform handle), each one step.
        lassoAll(around: movedLoop)
        _ = ask("objects scaleBy=1.5,1.5")
        settle(0.8)
        let scaled = ink()
        XCTAssertEqual(scaled.box.width, moved.box.width * 1.5, accuracy: 3, "resize: \(moved.box) -> \(scaled.box)")
        XCTAssertEqual(scaled.strokes, 2)
        undo()
        assertBox(ink().box, moved.box, "undo of the resize")

        lassoAll(around: movedLoop)
        app.element("selection.transform").tap()
        settle(0.6)
        let rotation = ask("objects dragHandle=rotate,160,160")
        settle(1)
        let rotated = ink()
        XCTAssertGreaterThan(abs(rotated.box.height - moved.box.height), 10, "rotate did not turn the ink (\(rotation)): \(moved.box) -> \(rotated.box)")
        undo()
        assertBox(ink().box, moved.box, "undo of the rotate")

        // Selection image: the selected Nib Ink.
        lassoAll(around: movedLoop)
        let image = fields(ask("selimage"))
        XCTAssertEqual(image["strokes"], "2", "selimage: \(image)")
        XCTAssertGreaterThan(Int(image["nib"] ?? "") ?? 0, 300, "the selection image has no ink: \(image)")

        // Delete, then undo.
        barButton("selection.delete")
        XCTAssertEqual(ink().strokes, 0, "delete: \(ask("elength"))")
        undo()
        XCTAssertEqual(ink().strokes, 2, "undo of delete: \(ask("elength"))")
        assertBox(ink().box, moved.box, "undo of delete")

        // Copy and paste on the same page: two more strokes, 20 pt further; undo takes them away.
        lassoAll(around: movedLoop)
        barButton("selection.copy")
        pasteOnBlank()
        let pasted = ink()
        XCTAssertEqual(pasted.strokes, 4, "paste: \(ask("elength"))")
        XCTAssertEqual(pasted.box.maxX - moved.box.maxX, 20, accuracy: 1, "the paste lands 20 pt further: \(moved.box) -> \(pasted.box)")
        undo()
        XCTAssertEqual(ink().strokes, 2, "undo of paste: \(ask("elength"))")

        // Convert to Text: the two strokes become one text box (the recogniser's text replaced by typed text, so the
        // check does not depend on what the simulator reads), one undo step.
        lassoAll(around: movedLoop)
        app.element("selection.editHandwriting").tap()
        let text = app.element("handwriting.text")
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        let convert = app.element("handwriting.convert")
        let ready = NSPredicate(format: "isEnabled == true")
        _ = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != nil"), object: text)], timeout: 10)
        settle(2)
        text.tap()
        text.typeKey("a", modifierFlags: .command)
        text.typeText("Nib")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: ready, object: convert)], timeout: 5), .completed)
        convert.tap()
        settle(1.2)
        XCTAssertEqual(ink().strokes, 0, "convert left ink: \(ask("elength"))")
        XCTAssertTrue(ask("objframes").contains("text:"), "no text box: \(ask("objframes"))")
        undo()
        XCTAssertEqual(ink().strokes, 2, "undo of convert: \(ask("elength"))")
        XCTAssertFalse(ask("objframes").contains("text:"), "undo left the text box: \(ask("objframes"))")

        // Copy here, paste into another notebook: the strokes arrive there.
        lassoAll(around: movedLoop)
        barButton("selection.copy")
        app.element("editor.close").tap()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 10))
        newNotebook("Lasso Paste")
        XCTAssertEqual(ink().strokes, 0)
        app.element("tool.lasso").tap()
        settle(0.6)
        pasteOnBlank()
        let other = ink()
        XCTAssertEqual(other.strokes, 2, "paste into another notebook: \(ask("elength"))")
        XCTAssertEqual(other.box.width, moved.box.width, accuracy: 0.5, "the pasted ink changed size")
        undo()
        XCTAssertEqual(ink().strokes, 0, "undo of the cross-notebook paste: \(ask("elength"))")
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

    private func assertBox(_ a: CGRect, _ b: CGRect, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.minX, b.minX, accuracy: 0.5, "\(what): \(a) vs \(b)", file: file, line: line)
        XCTAssertEqual(a.minY, b.minY, accuracy: 0.5, "\(what): \(a) vs \(b)", file: file, line: line)
        XCTAssertEqual(a.width, b.width, accuracy: 0.5, "\(what): \(a) vs \(b)", file: file, line: line)
        XCTAssertEqual(a.height, b.height, accuracy: 0.5, "\(what): \(a) vs \(b)", file: file, line: line)
    }

    /// The Lasso, a loop round `r` (window points); the selection bar shows.
    private func lassoAll(around r: CGRect) {
        _ = ask("objects deselect")
        // The Lasso button, as EngineRendersUITests does (a tap on it while it is the tool opens its options instead).
        if !status.contains("tool=lasso;") { app.element("tool.lasso").tap() }
        waitForStatus("tool=lasso;")
        // The command field keeps the focus after `ask`; a tap on blank paper takes it, so the loop's first touch
        // draws the loop.
        let w = app.windows.firstMatch.frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: w.midX + 300, dy: w.maxY - 90)).tap()
        settle(0.4)
        let loop = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY),
                    CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.minX, y: r.minY + 10)]
        XCTAssertNoThrow(try PathGesture.draw(loop, duration: 1.0))
        XCTAssertTrue(app.element("selection.actions").waitForExistence(timeout: 5), "the lasso selected nothing: \(ask("elength"))")
        settle(0.5)
    }

    private func launch() {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibTestHooks", "-NibAnyInput", "-NibCoaches", "off", "-NibNoPalmFilter",
                                "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>",
                                // Lasso options saved by other tests on this simulator (a filter) would change what a
                                // loop selects.
                                "-editorLassoOptions", "<7b7d>"]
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

    private func undo() { app.element("editor.undo").tap(); settle(0.8) }
    private func redo() { app.element("editor.redo").tap(); settle(0.8) }

    /// A button of the selection's Transform bar (Copy, Delete).
    private func barButton(_ id: String) {
        let transform = app.element("selection.transform")
        XCTAssertTrue(transform.waitForExistence(timeout: 5), "no lasso bar")
        transform.tap()
        settle(0.5)
        let b = app.element(id)
        XCTAssertTrue(b.waitForExistence(timeout: 5), "no \(id)")
        b.tap()
        settle(0.8)
    }

    /// With the Lasso: a tap on blank paper (it takes the focus from the command field and puts any selection down),
    /// then Cmd-V.
    private func pasteOnBlank() {
        let w = app.windows.firstMatch.frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: w.midX + 300, dy: w.maxY - 90)).tap()
        settle(0.5)
        app.typeKey("v", modifierFlags: .command)
        settle(1)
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
