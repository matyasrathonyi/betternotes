import XCTest

/// The notebook Zoom Window's pane writes and erases with Nib Ink, as the page does. A real
/// finger path in the pane makes a Nib Ink stroke on the page (the model's engine strokes, the pane's Nib Ink surface
/// and the page slot's surface all show it, nothing lands on a PencilKit canvas), each eraser mode erases it in the pane,
/// and every stroke and erase gesture is one undo step. Previously the pane drew a PencilKit stroke with the
/// page's PencilKit tool even while the page drew Nib Ink, so the first assertion failed (`estrokes` stayed 0).
@MainActor
final class ZoomWindowNibInkUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    private func launch() {
        app = XCUIApplication.freshLibrary()
        // Auto Advance off (`zoomWindowAutoAdvance`): the box stays over the strokes the eraser crosses.
        app.launchArguments += ["-NibTestHooks", "-NibAnyInput", "-NibCoaches", "off", "-NibNoPalmFilter",
                                "-editorPreferences", "<7b227a6f6f6d57696e646f774175746f416476616e6365223a66616c73657d>", "-editorToolState", "<7b7d>"]
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 20))
        app.element("library.new").tap()
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let name = app.element("newNotebook.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Zoom Ink")
        app.element("newNotebook.template.grid").tap()
        XCTAssertTrue(app.setSwitch("newNotebook.coverToggle", on: false))
        app.element("newNotebook.create").tap()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 20))
        waitForStatus("pages=1;")
        XCTAssertTrue(app.element("canvas.0").waitForExistence(timeout: 10))
        PathGesture.window = app.windows.firstMatch.frame
        settle(1)
        app.element("tool.accessories").tap()
        let row = app.buttons["Zoom Window"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "no Zoom Window row")
        row.tap()
        XCTAssertTrue(area.waitForExistence(timeout: 5), "no zoom pane")
        settle(1)
        XCTAssertTrue(zoomPane().contains("open=1;"), "the pane did not open: \(zoomPane())")
    }

    /// A ball pen stroke in the pane is a Nib Ink stroke on the page, shown on the pane's and the page's Nib Ink
    /// surfaces at once, and one undo step.
    func testPaneWritesNibInkAndUndoIsOneStep() throws {
        launch()
        pen("ball")
        waitForStatus("engine=nib;")
        try drawInPane(y: 0.5)
        XCTAssertEqual(count("estrokes"), 1, "the pane's stroke is not a Nib Ink stroke: \(status)")
        XCTAssertEqual(count("strokes"), 1, "\(status)")
        var z = zoomPane()
        XCTAssertEqual(value(z, "psurface"), 1, "the pane's surface should show the stroke: \(z)")
        XCTAssertEqual(value(z, "pcanvas"), 0, "nothing on the pane's PencilKit canvas: \(z)")
        XCTAssertEqual(value(z, "page"), 1, "the page's surface should show the stroke at once: \(z)")
        XCTAssertEqual(value(z, "pagecanvas"), 0, "\(z)")
        XCTAssertEqual(value(z, "pnib"), 1, "Nib Ink takes the pen in the pane: \(z)")
        XCTAssertEqual(value(z, "ppk"), 0, "PencilKit's drawing gesture is off in the pane: \(z)")
        shot("zoom-pane-nib-stroke")

        undo()
        XCTAssertEqual(count("estrokes"), 0, "one undo should take the pane's stroke off: \(status)")
        waitForStatus("undo=0;", "the stroke was more than one undo step")
        z = zoomPane()
        XCTAssertEqual(value(z, "psurface"), 0, "undo should take the stroke off the pane: \(z)")
        XCTAssertEqual(value(z, "page"), 0, "\(z)")
        redo()
        XCTAssertEqual(count("estrokes"), 1, "redo: \(status)")
        waitForStatus("redo=0;")
        z = zoomPane()
        XCTAssertEqual(value(z, "psurface"), 1, "redo shows the stroke in the pane again: \(z)")

        // A second stroke on the page itself shows in the pane (the page and the pane show the same strokes).
        try drawOnPage()
        XCTAssertEqual(count("estrokes"), 2, "\(status)")
        z = zoomPane()
        XCTAssertEqual(value(z, "psurface"), 2, "a stroke on the page should show in the pane: \(z)")
    }

    /// Each eraser mode (Precision, Standard, Stroke) erases the pane's Nib Ink strokes in the pane, the page shows the
    /// result at once, and each erase gesture is one undo step.
    func testPaneErasesWithEachModeAndUndoIsOneStep() throws {
        launch()
        pen("ball")
        waitForStatus("engine=nib;")
        for y in [0.3, 0.5, 0.7] { try drawInPane(y: y) }
        XCTAssertEqual(count("estrokes"), 3, "three Nib Ink strokes from the pane: \(status)")
        let length0 = inkLength()
        XCTAssertGreaterThan(length0, 10)

        key("e")
        waitForStatus("tool=eraser;")
        for mode in ["precision", "standard", "stroke"] {
            selectEraserMode(mode)
            try eraseInPane(x: 0.5)
            let after = count("estrokes")
            let length = inkLength()
            switch mode {
            case "precision":
                XCTAssertEqual(after, 3, "precision masks, the count stays: \(status)")
                XCTAssertEqual(maskedCount(), 3, "precision should mask the three strokes: \(command("elength"))")
                XCTAssertLessThan(length, length0 - 1, "precision erased nothing in the pane")
            case "standard":
                XCTAssertLessThan(length, length0 - 1, "standard erased nothing in the pane")
            default:
                XCTAssertEqual(after, 0, "the stroke eraser should take the three strokes: \(status)")
            }
            let z = zoomPane()
            XCTAssertEqual(value(z, "psurface"), after, "\(mode): the pane shows the erase: \(z)")
            XCTAssertEqual(value(z, "page"), after, "\(mode): the page shows the erase at once: \(z)")
            XCTAssertEqual(value(z, "pcanvas"), 0, "\(z)")
            shot("zoom-pane-erase-\(mode)")
            // One undo step brings the three strokes back whole; redo erases again with nothing more to redo.
            undo()
            XCTAssertEqual(count("estrokes"), 3, "\(mode): one undo: \(status)")
            XCTAssertEqual(inkLength(), length0, accuracy: 0.5, "\(mode): one undo should bring the ink back")
            XCTAssertEqual(maskedCount(), 0, "\(mode): undo leaves no mask")
            redo()
            XCTAssertEqual(count("estrokes"), after, "\(mode): redo: \(status)")
            waitForStatus("redo=0;", "\(mode): more than one step to redo")
            undo()
            XCTAssertEqual(count("estrokes"), 3, "\(mode): undo after redo: \(status)")
            XCTAssertEqual(value(zoomPane(), "psurface"), 3, "\(mode): the pane after undo")
        }
    }

    // MARK: Helpers

    private var area: XCUIElement { app.element("zoomWindow.area") }
    private var status: String { (app.element("debug.status").value as? String) ?? "" }

    private func value(_ text: String, _ key: String) -> Int {
        guard let r = text.range(of: ";\(key)=") ?? (text.hasPrefix("\(key)=") ? text.range(of: "\(key)=") : nil) else { return -99 }
        return Int(text[r.upperBound...].prefix { $0.isNumber || $0 == "-" }) ?? -99
    }

    private func count(_ key: String) -> Int {
        guard let r = status.range(of: "\(key)=") else { return -1 }
        return Int(status[r.upperBound...].prefix { $0.isNumber }) ?? -1
    }

    private func waitForStatus(_ fragment: String, _ message: String = "", timeout: TimeInterval = 10) {
        let predicate = NSPredicate(format: "value CONTAINS %@", fragment)
        let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: app.element("debug.status"))],
                                      timeout: timeout)
        XCTAssertEqual(result, .completed, "\(message) expected \(fragment), status is \(status)")
    }

    private func settle(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    /// A point in the pane's writing area (fractions of it).
    private func panePoint(_ x: Double, _ y: Double) -> CGPoint {
        let f = area.frame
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

    /// One left-to-right stroke across the pane at `y` (a fraction of the writing area); waits for the model.
    private func drawInPane(y: Double) throws {
        let before = status
        try PathGesture.draw([panePoint(0.2, y), panePoint(0.5, y + 0.03), panePoint(0.8, y)], duration: 0.5)
        let deadline = Date().addingTimeInterval(5)
        while status == before, Date() < deadline { settle(0.1) }
        settle(0.6)
        app.element("debug.refresh").tap()
        settle(0.3)
    }

    /// One stroke on the page itself, right of the zoom box, above the pane.
    private func drawOnPage() throws {
        // Below the zoom box (a finger on the box moves it) and above the pane.
        let f = app.element("canvas.0").frame.intersection(app.windows.firstMatch.frame)
        let boxBottom = app.element("zoomWindow.box").frame.maxY
        let paneTop = min(f.maxY, app.element("zoomWindow.pane").frame.minY)
        let y = (boxBottom + paneTop) / 2
        let before = status
        try PathGesture.draw([CGPoint(x: f.minX + f.width * 0.55, y: y), CGPoint(x: f.minX + f.width * 0.8, y: y + 4)],
                             duration: 0.5)
        let deadline = Date().addingTimeInterval(5)
        while status == before, Date() < deadline { settle(0.1) }
        settle(0.6)
        app.element("debug.refresh").tap()
        settle(0.3)
    }

    /// One vertical eraser drag across the pane at `x`; waits for the model.
    private func eraseInPane(x: Double) throws {
        let before = status
        try PathGesture.draw([panePoint(x, 0.12), panePoint(x + 0.005, 0.5), panePoint(x, 0.9)], duration: 0.6)
        let deadline = Date().addingTimeInterval(5)
        while status == before, Date() < deadline { settle(0.1) }
        settle(0.8)
        app.element("debug.refresh").tap()
        settle(0.3)
    }

    /// The engine ink's visible centre-line length on the page (`debug.cmd elength`, masks taken off).
    private func inkLength() -> Double {
        let answer = command("elength")
        guard let r = answer.range(of: "evis=") else { XCTFail("elength: \(answer)"); return -1 }
        return Double(answer[r.upperBound...].prefix { $0 != ";" }) ?? -1
    }

    private func maskedCount() -> Int {
        let answer = command("elength")
        guard let r = answer.range(of: "emasked=") else { XCTFail("elength: \(answer)"); return -1 }
        return Int(answer[r.upperBound...].prefix { $0.isNumber }) ?? -1
    }

    private func zoomPane() -> String { command("zoompane?") }

    private func command(_ text: String) -> String {
        let field = app.element("debug.cmd")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let answer = app.element("debug.answer")
        // A marker first, so the same answer twice in a row is still seen as new.
        field.tap()
        field.typeText("noop\n")
        settle(0.2)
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
        // A tap on the page far from the strokes (top right, above the pane) closes the popover; it erases nothing.
        app.closePopover(tile, tapAt: app.element("canvas.0").coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.12)))
        settle(0.5)
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"].map({ URL(filePath: $0, directoryHint: .isDirectory) })
        else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appending(path: "\(name).png"))
    }
}
