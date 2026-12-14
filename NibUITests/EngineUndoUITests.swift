import XCTest

/// Undo on Nib Ink, one test per tool and per edit kind. One undo step per stroke (each
/// engine tool and Draw Shape), per erase gesture (EngineEraserUITests) and per transform (a lasso move
/// and a lasso resize). Each undo restores the model (counts, ink length, box) and the screen (pixels);
/// redo goes forward one step and no further. The field recorder and frame ring are on, so
/// the undo and redo frames can be checked afterwards.
@MainActor
final class EngineUndoUITests: XCTestCase {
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
        app.launchArguments += ["-NibTestHooks", "-NibAnyInput", "-NibCoaches", "off", "-NibNoPalmFilter",
                                "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>", "-editorShapeTool", "<7b7d>",
                                "-inkFieldChunkSeconds", "600", "-inkRingDumpAll", "-inkRingScale", "1", "-inkRing", "4"]
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 20))
        app.element("library.new").tap()
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let name = app.element("newNotebook.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Engine Undo")
        app.element("newNotebook.template.grid").tap()
        XCTAssertTrue(app.setSwitch("newNotebook.coverToggle", on: false))
        app.element("newNotebook.create").tap()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 20))
        waitForStatus("pages=1;")
        XCTAssertTrue(canvas.waitForExistence(timeout: 10))
        PathGesture.window = app.windows.firstMatch.frame
        settle(1)
    }

    /// One stroke per tool, each undone and redone on its own, then every stroke undone in turn.
    func testUndoPerToolStroke() throws {
        launch()
        let tools: [(String, () -> Void)] = [
            ("ball", { self.pen("ball") }), ("fountain", { self.pen("fountain") }), ("brush", { self.pen("brush") }),
            ("highlighter", { self.key("h") }), ("pencil", { self.tapTool("tool.pencil") }), ("drawShape", { self.key("d") }),
        ]
        var states: [Ink] = [ink()]
        for (i, tool) in tools.enumerated() {
            tool.1()
            waitForStatus("engine=nib;", "\(tool.0) does not draw with Nib Ink")
            let y = 0.15 + Double(i) * 0.07
            // Pixels only in this stroke's rows, so tool options elsewhere on the canvas do not count.
            band = max(0, y - 0.03)...(y + 0.04)
            // A tool's first-use hint (Draw Shape) sits over the canvas: closed, so the pixels are ink only.
            let close = app.element("tip.gotIt")
            if close.waitForExistence(timeout: 1) { close.tap(); settle(0.6) }
            let before = ink()
            // Draw Shape snaps the line; the others keep it as drawn.
            try draw([point(0.15, y), point(0.45, y + 0.006), point(0.75, y)])
            let after = ink()
            XCTAssertEqual(after.strokes, before.strokes + 1, "\(tool.0): one engine stroke: \(status)")
            stepBackAndForth(from: after, to: before, tool.0)
            states.append(after)
        }
        band = nil
        shot("undo-six-tools")
        // Back through every stroke, one step each, then forward again.
        // (Pixels are not compared here: the tool's options were different when each state was taken.)
        for (i, state) in states.dropLast().enumerated().reversed() {
            undo()
            assertInk(state, "undo to \(i) strokes", pixels: false)
        }
        waitForStatus("undo=0;", "a step left after the first stroke")
        for state in states.dropFirst() {
            redo()
            assertInk(state, "redo to \(state.strokes) strokes", pixels: false)
        }
        waitForStatus("redo=0;")
    }

    /// A lasso move of engine strokes: one step, undo puts the ink back exactly. (Resize and rotate come
    /// with the lasso surface hook after merge 1.)
    func testUndoPerTransform() throws {
        launch()
        pen("ball")
        waitForStatus("engine=nib;")
        for i in 0..<3 {
            let y = 0.2 + Double(i) * 0.05
            try draw([point(0.2, y), point(0.35, y + 0.01), point(0.5, y)])
        }
        let drawn = ink()
        key("v")
        waitForStatus("tool=lasso;")
        // A loop around the three strokes.
        try PathGesture.draw([point(0.15, 0.15), point(0.55, 0.15), point(0.55, 0.36), point(0.15, 0.36), point(0.15, 0.16)],
                             duration: 1)
        settle(1.2)
        shot("undo-lasso-selected")
        // Drag from inside the selection.
        try PathGesture.draw([point(0.35, 0.25), point(0.4, 0.35), point(0.45, 0.45)], duration: 0.8, hold: 0.2)
        settle(1)
        // Put the selection down (a tap away from it), so its outline and bar are not in the pixels.
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.92)).tap()
        settle(0.8)
        let lift = command("lastlift")
        XCTAssertTrue(lift.hasPrefix("lastlift=engine;covers=1"), "the drag did not lift Nib Ink on an engine surface covering it: \(lift)")
        let moved = ink()
        XCTAssertEqual(moved.strokes, drawn.strokes)
        XCTAssertEqual(moved.length, drawn.length, accuracy: 0.5, "a move keeps the ink")
        XCTAssertGreaterThan(abs(moved.box.minY - drawn.box.minY), 20, "the lasso drag did not move the ink: \(moved.box)")
        shot("undo-lasso-moved")
        stepBackAndForth(from: moved, to: drawn, "lasso move")
    }

    // MARK: Helpers

    struct Ink: Equatable {
        var strokes: Int
        var length: Double
        var box: CGRect
        var pixels: Int
    }

    /// The canvas rows the pixel check looks at (fractions of the canvas height); nil: the whole canvas.
    private var band: ClosedRange<Double>?

    private func ink() -> Ink {
        let a = command("elength")
        func v(_ k: String) -> String {
            guard let r = a.range(of: "\(k)=") else { return "" }
            return String(a[r.upperBound...].prefix { $0 != ";" })
        }
        let b = v("ebox").split(separator: ",").compactMap { Double($0) }
        return Ink(strokes: Int(v("estrokes")) ?? -1, length: Double(v("elen")) ?? -1,
                   box: b.count == 4 ? CGRect(x: b[0], y: b[1], width: b[2], height: b[3]) : .null,
                   pixels: PenAndShapeToolsUITests.darkPixels(bandImage()))
    }

    /// The canvas screenshot, cut to `band` when one is set (tool options above it do not count).
    private func bandImage() -> UIImage {
        let image = canvas.screenshot().image
        guard let band, let cg = image.cgImage else { return image }
        let h = Double(cg.height)
        let rect = CGRect(x: 0, y: band.lowerBound * h, width: Double(cg.width), height: (band.upperBound - band.lowerBound) * h)
        return cg.cropping(to: rect.integral).map { UIImage(cgImage: $0) } ?? image
    }

    private func assertInk(_ want: Ink, _ what: String, pixels: Bool = true) {
        let got = ink()
        XCTAssertEqual(got.strokes, want.strokes, "\(what): strokes \(status)")
        XCTAssertEqual(got.length, want.length, accuracy: 0.5, "\(what): ink length")
        XCTAssertEqual(got.box.minX, want.box.minX, accuracy: 0.5, "\(what): box")
        XCTAssertEqual(got.box.minY, want.box.minY, accuracy: 0.5, "\(what): box")
        if pixels {
            XCTAssertLessThan(abs(got.pixels - want.pixels), max(40, want.pixels / 50), "\(what): pixels \(got.pixels) against \(want.pixels)")
        }
    }

    /// One undo goes from `after` to `before`; redo comes back to `after` and nothing is left to redo.
    private func stepBackAndForth(from after: Ink, to before: Ink, _ what: String) {
        undo()
        settle(0.5)
        shot("undo-\(what.replacingOccurrences(of: " ", with: "-"))-after-undo")
        assertInk(before, "\(what): one undo")
        redo()
        assertInk(after, "\(what): redo")
        waitForStatus("redo=0;", "\(what): more than one step")
    }

    private var canvas: XCUIElement { app.element("canvas.0") }
    private var status: String { (app.element("debug.status").value as? String) ?? "" }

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
        let before = status
        try PathGesture.draw(points, duration: 0.5)
        let deadline = Date().addingTimeInterval(5)
        while status == before, Date() < deadline { settle(0.1) }
        settle(0.6)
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

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
