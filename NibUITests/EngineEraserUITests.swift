import XCTest

/// The eraser on every Nib Ink tool (ball, fountain and brush pens, highlighter, pencil)
/// with real finger paths, in its three modes, with the eraser filter set in the real Advanced
/// Settings popover, and one undo step per erase gesture.
@MainActor
final class EngineEraserUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    private func launch(_ extra: [String] = []) {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibTestHooks", "-NibAnyInput", "-NibCoaches", "off", "-NibNoPalmFilter",
                                "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>"] + extra
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 20))
        app.element("library.new").tap()
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let name = app.element("newNotebook.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Engine Eraser")
        app.element("newNotebook.template.grid").tap()
        XCTAssertTrue(app.setSwitch("newNotebook.coverToggle", on: false))
        app.element("newNotebook.create").tap()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 20))
        waitForStatus("pages=1;")
        XCTAssertTrue(canvas.waitForExistence(timeout: 10))
        PathGesture.window = app.windows.firstMatch.frame
        settle(1)
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testEraserOnEveryEngineToolWithFilterAndModes() throws {
        launch()
        // One horizontal stroke per engine tool, top to bottom.
        let rows: [(String, () -> Void)] = [
            ("ball", { self.pen("ball") }), ("fountain", { self.pen("fountain") }), ("brush", { self.pen("brush") }),
            ("highlighter", { self.key("h") }), ("pencil", { self.tapTool("tool.pencil") }),
        ]
        for (i, row) in rows.enumerated() {
            row.1()
            waitForStatus("engine=nib;", "\(row.0) does not draw with Nib Ink")
            let y = 0.12 + Double(i) * 0.08
            try draw([point(0.15, y), point(0.45, y + 0.004), point(0.75, y)])
            XCTAssertEqual(count("estrokes"), i + 1, "\(row.0) did not make an engine stroke: \(status)")
        }
        shot("engine-eraser-five-tools")
        let all = count("estrokes")
        let length0 = inkLength()
        let pixels0 = inkPixels

        key("e")
        waitForStatus("tool=eraser;")

        // Precision, highlighter and pencil filtered out: the three pens are cut (a cut is a mask on the
        // stroke, so the count stays and three strokes carry a mask), the rest stay whole.
        selectEraserMode("precision")
        setFilter("highlighter", on: false)
        setFilter("pencil", on: false)
        try erase(x: 0.45)
        XCTAssertEqual(count("estrokes"), all, "precision with the filter: \(status)")
        XCTAssertEqual(maskedCount(), 3, "precision with the filter should mask the three pens: \(command("elength"))")
        XCTAssertLessThan(inkLength(), length0, "precision with the filter erased nothing")
        shot("engine-eraser-precision-filtered")
        undoIsOneStep(back: all, length0, pixels0, erased: all, "precision filtered")

        // Stroke eraser, every tool on: all five go in one gesture, one undo step.
        setFilter("highlighter", on: true)
        setFilter("pencil", on: true)
        selectEraserMode("stroke")
        try erase(x: 0.45)
        XCTAssertEqual(count("estrokes"), 0, "stroke eraser: \(status)")
        undoIsOneStep(back: all, length0, pixels0, erased: 0, "stroke")

        // Standard against Precision at the same place: Standard takes whole node-to-node segments (nodes at
        // most 30 pt apart), so more ink than the exact cut, which takes about the eraser's width. An exact
        // cut in Standard fails here.
        selectEraserMode("precision")
        try erase(x: 0.3)
        let precisionRemoved = length0 - inkLength()
        let precisionCount = count("estrokes")
        undoIsOneStep(back: all, length0, pixels0, erased: precisionCount, "precision")
        selectEraserMode("standard")
        try erase(x: 0.3)
        let standardRemoved = length0 - inkLength()
        let standard = count("estrokes")
        shot("engine-eraser-standard")
        XCTAssertGreaterThan(precisionRemoved, 1, "precision removed nothing")
        XCTAssertGreaterThan(standardRemoved, 1.2 * precisionRemoved,
                             "standard removed \(standardRemoved) pt, precision \(precisionRemoved) pt: standard cuts exactly")
        XCTAssertLessThan(standardRemoved, length0, "standard took every stroke whole")
        undoIsOneStep(back: all, length0, pixels0, erased: standard, "standard")
    }

    /// The detectors while erasing (gate: D1, D2, D8): the field recorder and the frame ring on, ball pen
    /// rows, then one Precision, one Standard and one Stroke gesture on different rows, idle, background
    /// (closes the field chunk). The Field folder can then be checked offline.
    func testInstrumentedErase() throws {
        launch(["-inkFieldChunkSeconds", "600", "-inkRingDumpAll", "-inkRingScale", "1", "-inkRing", "4"])
        pen("ball")
        waitForStatus("engine=nib;")
        for i in 0..<9 {
            let y = 0.1 + Double(i) * 0.045
            try draw([point(0.15, y), point(0.45, y + 0.004), point(0.8, y)])
        }
        settle(2)
        key("e")
        waitForStatus("tool=eraser;")
        // Precision masks 3 rows (the count stays, 3 masked); Standard takes the touched segments, leaving
        // one or two pieces per row (finger rows have inner nodes; one run: two each); Stroke takes 3 rows (-3).
        var counts = [count("estrokes")]
        var lengths = [inkLength()]
        for (mode, y0, y1) in [("precision", 0.07, 0.2), ("standard", 0.23, 0.33), ("stroke", 0.37, 0.48)] {
            selectEraserMode(mode)
            // The slots are 25, 50 and 100 pt: the default 50 pt circle also clipped the fourth
            // row. The small slot (25 pt, the old default was 32) keeps the cut on the three rows.
            if mode != "stroke" {
                let small = app.element("options.eraserSize.0")
                XCTAssertTrue(small.waitForExistence(timeout: 5), "no small eraser slot")
                small.tap()
            }
            settle(1)
            try erase(from: point(0.4, y0), to: point(0.4, y1))
            counts.append(count("estrokes"))
            lengths.append(inkLength())
            shot("instrumented-erase-\(mode)")
            print("[erase] \(mode) estrokes \(counts.last!) status \(status)")
        }
        XCTAssertEqual(Array(counts.prefix(2)), [9, 9], "precision: \(counts)")
        XCTAssertTrue((9...12).contains(counts[2]), "standard: \(counts)")
        // Both took 3 rows; Standard whole node-to-node segments, Precision the eraser's width.
        let precisionRemoved = lengths[0] - lengths[1], standardRemoved = lengths[1] - lengths[2]
        XCTAssertGreaterThan(standardRemoved, 1.2 * precisionRemoved, "standard cut exactly: \(lengths)")
        XCTAssertEqual(counts[3], counts[2] - 3, "stroke: \(counts)")
        // Idle, then leave the foreground (closes the field chunk).
        settle(5)
        XCUIDevice.shared.press(.home)
        settle(3)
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
        // Close the popover without drawing: Escape, else the pen button again.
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

    /// One eraser drag between two window points; waits for the model.
    private func erase(from a: CGPoint, to b: CGPoint) throws {
        let before = status
        try PathGesture.draw([a, CGPoint(x: (a.x + b.x) / 2 + 8, y: (a.y + b.y) / 2), b], duration: 0.8)
        let deadline = Date().addingTimeInterval(5)
        while status == before, Date() < deadline { settle(0.1) }
        settle(0.8)
        app.element("debug.refresh").tap()
        settle(0.3)
    }

    /// The page's engine ink length in page points (`debug.cmd elength`).
    /// The engine ink's visible centre-line length (`evis`: masks taken off; Precision masks instead of
    /// cutting, so the stored length stays).
    private func inkLength() -> Double {
        let answer = command("elength")
        guard let r = answer.range(of: "evis=") else { XCTFail("elength: \(answer)"); return -1 }
        return Double(answer[r.upperBound...].prefix { $0 != ";" }) ?? -1
    }

    /// Engine strokes with a mask (`emasked`).
    private func maskedCount() -> Int {
        let answer = command("elength")
        guard let r = answer.range(of: "emasked=") else { XCTFail("elength: \(answer)"); return -1 }
        return Int(answer[r.upperBound...].prefix { $0.isNumber }) ?? -1
    }

    /// Dark pixels of the canvas on screen (the ink; the grid is light).
    private var inkPixels: Int { PenAndShapeToolsUITests.darkPixels(canvas.screenshot().image) }

    /// The gesture just made was exactly one undo step: one undo brings back `back` engine strokes, the
    /// ink length and the pixels on screen (the surface, not only the model); redo erases again to
    /// `erased` and leaves nothing more to redo; a last undo leaves the page as before the gesture.
    private func undoIsOneStep(back: Int, _ length: Double, _ pixels: Int, erased: Int, _ what: String) {
        undo()
        XCTAssertEqual(count("estrokes"), back, "\(what): one undo: \(status)")
        XCTAssertEqual(inkLength(), length, accuracy: 0.5, "\(what): undo ink length")
        let p = inkPixels
        XCTAssertLessThan(abs(p - pixels), max(40, pixels / 50), "\(what): undo pixels \(p) against \(pixels)")
        app.typeKey("z", modifierFlags: [.command, .shift])
        settle(0.8)
        app.element("debug.refresh").tap()
        settle(0.3)
        XCTAssertEqual(count("estrokes"), erased, "\(what): redo: \(status)")
        waitForStatus("redo=0;", "\(what): more than one step to redo")
        undo()
        XCTAssertEqual(count("estrokes"), back, "\(what): undo after redo: \(status)")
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
        closePopover(tile)
    }

    private func setFilter(_ tool: String, on: Bool) {
        let options = app.element("options.eraserOptions")
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        options.tap()
        let row = app.element("eraser.filter.\(tool)")
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        if (row.value as? String == "1") != on { row.tap(); settle(0.3) }
        XCTAssertEqual(row.value as? String, on ? "1" : "0", "filter \(tool)")
        closePopover(row)
    }

    /// A tap far from the strokes closes a tool popover (with the eraser it erases nothing there).
    private func closePopover(_ inside: XCUIElement) {
        // C2: one tap, then wait until the popover is gone (a second tap would erase on the page while it closes).
        app.closePopover(inside, tapAt: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.95)))
        settle(0.5)
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
