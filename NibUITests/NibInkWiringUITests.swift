import XCTest

/// Nib's own ink file: notebook pages save to `ink/<pageID>.nibink` and load from it. Real finger
/// paths with every Nib Ink tool (ball, fountain and brush pens, highlighter, pencil), a Precision erase (a mask)
/// and a Standard erase (cut pieces) across them; then the notebook is closed and reopened from the library, and
/// the app is quit and relaunched on the same library. Each time the page's decoded engine ink (`debug.cmd`
/// `elength` and `inkboxes`) and its pixels must match what was drawn. A second test opens the old PencilKit
/// fixture (`-NibSeedLibrary ink-convert`, `.pkdrawing` pages, format 2): its pages open blank and writable,
/// and a stroke drawn there survives a relaunch.
@MainActor
final class NibInkWiringUITests: XCTestCase {
    var app: XCUIApplication!
    private var root = ""

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        root = "nibink-wiring-\(UUID().uuidString.prefix(8))"
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    private func launch(_ title: String, seed: String? = nil) {
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", root, "-libraryViewMode", "grid", "-librarySort", "modified",
                               "-NibTestHooks", "-NibAnyInput", "-NibCoaches", "off", "-NibNoPalmFilter",
                               "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>", "-NibOpenNotebook", title]
        if let seed { app.launchArguments += ["-NibSeedLibrary", seed] }
        app.launch()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 30), "the editor did not open")
        XCTAssertTrue(canvas.waitForExistence(timeout: 10))
        PathGesture.window = app.windows.firstMatch.frame
        settle(1.5)
        refresh()
    }

    func testEveryToolAndEraseSurviveCloseReopenAndRelaunch() throws {
        launch("Ink Wiring")
        waitForStatus("pages=1;")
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
        key("e")
        waitForStatus("tool=eraser;")
        // Precision across the three pens: a mask on each. Standard across highlighter and pencil: cut pieces.
        selectEraserMode("precision")
        try erase(from: point(0.3, 0.06), to: point(0.3, 0.32))
        selectEraserMode("standard")
        try erase(from: point(0.62, 0.33), to: point(0.62, 0.5))
        let drawn = ink()
        XCTAssertGreaterThanOrEqual(drawn.masked, 3, "the precision erase left no masks: \(drawn.raw)")
        XCTAssertGreaterThan(drawn.strokes, 5, "the standard erase cut nothing: \(drawn.raw)")
        XCTAssertEqual(drawn.pk, 0, "a PencilKit stroke on the page: \(drawn.raw)")
        print("[nibink-wiring] drawn \(drawn.raw) boxes \(drawn.boxes)")
        shot("wiring-1-drawn")

        // Leave the notebook (the close saves) and open it again from the library.
        let close = app.element("editor.close")
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        close.tap()
        let tile = app.element("notebook.Ink Wiring")
        XCTAssertTrue(tile.waitForExistence(timeout: 15), "the notebook is not in the library")
        settle(1)
        tile.tap()
        XCTAssertTrue(canvas.waitForExistence(timeout: 20))
        settle(1.5)
        refresh()
        let reopened = ink()
        print("[nibink-wiring] reopened \(reopened.raw)")
        shot("wiring-2-reopened")
        assertSame(reopened, drawn, "close and reopen")

        // Quit and launch again on the same library: the page comes from its file.
        settle(2)
        app.terminate()
        launch("Ink Wiring")
        let relaunched = ink()
        print("[nibink-wiring] relaunched \(relaunched.raw) status \(status)")
        shot("wiring-3-relaunched")
        assertSame(relaunched, drawn, "relaunch")
        XCTAssertEqual(count("undo"), 0, "loading the page made an undo step: \(status)")
    }

    /// An old notebook (`.pkdrawing` pages, format 2) opens with blank pages that take ink; the old files are
    /// not read (no PencilKit or engine strokes), and the new stroke is there after a relaunch.
    func testOldPencilKitNotebookOpensBlankAndWritable() throws {
        launch("Old Ink", seed: "ink-convert")
        let old = ink()
        print("[nibink-wiring] legacy open \(old.raw) status \(status)")
        shot("wiring-legacy-1-open")
        XCTAssertEqual(old.strokes, 0, "old ink showed: \(old.raw)")
        XCTAssertEqual(old.pk, 0, "old ink showed: \(old.raw)")
        // Writable: the stroke lands and is there after a relaunch (a read-only page takes no ink).
        pen("ball")
        waitForStatus("engine=nib;")
        try draw([point(0.2, 0.3), point(0.45, 0.31), point(0.7, 0.3)])
        let drawn = ink()
        XCTAssertEqual(drawn.strokes, 1, "the stroke did not land: \(drawn.raw) \(status)")
        shot("wiring-legacy-2-drawn")
        let close = app.element("editor.close")
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        close.tap()
        XCTAssertTrue(app.element("notebook.Old Ink").waitForExistence(timeout: 15))
        settle(2)
        app.terminate()
        launch("Old Ink")
        let again = ink()
        print("[nibink-wiring] legacy relaunch \(again.raw)")
        shot("wiring-legacy-3-relaunched")
        assertSame(again, drawn, "legacy relaunch")
    }

    /// Nib Ink in every build, for every tool: every tool draws Nib Ink and the page keeps it. (The
    /// switch, the tool set and the runtime override this test also set to PencilKit are gone.)
    func testEveryToolDrawsNibInkAndThePageKeepsIt() throws {
        launch("Ink Gate")
        waitForStatus("pages=1;")
        let rows: [(String, () -> Void)] = [
            ("ball", { self.pen("ball") }), ("fountain", { self.pen("fountain") }), ("brush", { self.pen("brush") }),
            ("highlighter", { self.key("h") }), ("pencil", { self.tapTool("tool.pencil") }),
        ]
        for (i, row) in rows.enumerated() {
            row.1()
            waitForStatus("engine=nib;", "\(row.0) draws with PencilKit")
            let y = 0.15 + Double(i) * 0.08
            try draw([point(0.2, y), point(0.45, y + 0.004), point(0.7, y)])
        }
        let drawn = ink()
        XCTAssertEqual(drawn.strokes, 5, "\(drawn.raw) \(status)")
        XCTAssertEqual(drawn.pk, 0, "PencilKit strokes on the page: \(drawn.raw)")
        settle(2)
        app.terminate()
        launch("Ink Gate")
        assertSame(ink(), drawn, "gate relaunch")
    }

    /// The session's own undo and redo across a save: two strokes, undo (saved), leave and reopen:
    /// one stroke; a stroke, undo, redo (saved), leave and reopen: it is there.
    func testUndoAndRedoSurviveLeavingTheNotebook() throws {
        launch("Ink Undo")
        waitForStatus("pages=1;")
        pen("ball")
        waitForStatus("engine=nib;")
        try draw([point(0.2, 0.2), point(0.45, 0.21), point(0.7, 0.2)])
        try draw([point(0.2, 0.3), point(0.45, 0.31), point(0.7, 0.3)])
        let two = ink()
        XCTAssertEqual(two.strokes, 2, two.raw)
        undo()
        let one = ink()
        XCTAssertEqual(one.strokes, 1, "undo: \(one.raw)")
        reopen("Ink Undo")
        let afterUndo = ink()
        shot("wiring-undo-reopened")
        assertSame(afterUndo, one, "undone, left and reopened")

        try draw([point(0.2, 0.4), point(0.45, 0.41), point(0.7, 0.4)])
        let drawn = ink()
        XCTAssertEqual(drawn.strokes, 2, drawn.raw)
        undo()
        XCTAssertEqual(ink().strokes, 1, "undo of the new stroke")
        redo()
        let redone = ink()
        XCTAssertEqual(redone.strokes, 2, "redo: \(redone.raw)")
        reopen("Ink Undo")
        let afterRedo = ink()
        shot("wiring-redo-reopened")
        assertSame(afterRedo, drawn, "redone, left and reopened")
    }

    // MARK: Helpers

    /// Leaves the notebook (the close saves) and opens it again from the library.
    private func reopen(_ title: String) {
        settle(1)
        let close = app.element("editor.close")
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        close.tap()
        let tile = app.element("notebook.\(title)")
        XCTAssertTrue(tile.waitForExistence(timeout: 15), "the notebook is not in the library")
        settle(1)
        tile.tap()
        XCTAssertTrue(canvas.waitForExistence(timeout: 20))
        settle(1.5)
        refresh()
    }

    private func undo() {
        app.typeKey("z", modifierFlags: .command)
        settle(0.8)
        refresh()
    }

    private func redo() {
        app.typeKey("z", modifierFlags: [.command, .shift])
        settle(0.8)
        refresh()
    }

    struct Ink {
        var raw: String
        var strokes: Int
        var pk: Int
        var points: Int
        var length: Double
        var visible: Double
        var masked: Int
        var boxes: String
        var pixels: Int
    }

    private func ink() -> Ink {
        let a = command("elength")
        func v(_ k: String) -> String {
            guard let r = a.range(of: "\(k)=") else { return "" }
            return String(a[r.upperBound...].prefix { $0 != ";" })
        }
        return Ink(raw: a, strokes: Int(v("estrokes")) ?? -1, pk: Int(v("pkstrokes")) ?? -1, points: Int(v("epts")) ?? -1,
                   length: Double(v("elen")) ?? -1, visible: Double(v("evis")) ?? -1, masked: Int(v("emasked")) ?? -1,
                   boxes: command("inkboxes"), pixels: PenAndShapeToolsUITests.darkPixels(canvas.screenshot().image))
    }

    /// The decoded ink matches: counts exactly, lengths and boxes to the file's 0.01 pt grid (shown at 0.1),
    /// pixels within 2 percent.
    private func assertSame(_ got: Ink, _ want: Ink, _ what: String) {
        XCTAssertEqual(got.strokes, want.strokes, "\(what): strokes \(got.raw) against \(want.raw)")
        XCTAssertEqual(got.pk, 0, "\(what): \(got.raw)")
        XCTAssertEqual(got.points, want.points, "\(what): points \(got.raw) against \(want.raw)")
        XCTAssertEqual(got.masked, want.masked, "\(what): masks \(got.raw) against \(want.raw)")
        XCTAssertEqual(got.length, want.length, accuracy: 0.2, "\(what): length")
        XCTAssertEqual(got.visible, want.visible, accuracy: 0.2, "\(what): visible length")
        let g = boxes(got.boxes), w = boxes(want.boxes)
        XCTAssertEqual(g.count, w.count, "\(what): boxes \(got.boxes) against \(want.boxes)")
        for (a, b) in zip(g, w) {
            for (x, y) in zip(a, b) { XCTAssertEqual(x, y, accuracy: 0.2, "\(what): boxes \(got.boxes) against \(want.boxes)") }
        }
        XCTAssertLessThan(abs(got.pixels - want.pixels), max(60, want.pixels / 50), "\(what): pixels \(got.pixels) against \(want.pixels)")
    }

    private func boxes(_ answer: String) -> [[Double]] {
        answer.replacingOccurrences(of: "inkboxes=", with: "").split(separator: "|")
            .map { $0.split(separator: ",").compactMap { Double($0) } }
    }

    private var canvas: XCUIElement { app.element("canvas.0") }
    private var status: String { (app.element("debug.status").value as? String) ?? "" }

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

    private func refresh() {
        let r = app.element("debug.refresh")
        if r.waitForExistence(timeout: 5) { r.tap() }
        settle(0.3)
    }

    private func point(_ x: Double, _ y: Double) -> CGPoint {
        let f = canvas.frame.intersection(app.windows.firstMatch.frame)
        return CGPoint(x: f.minX + f.width * x, y: f.minY + f.height * y)
    }

    private func key(_ k: String) {
        app.typeKey(k, modifierFlags: [])
        settle(0.4)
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
        let before = count("estrokes")
        try PathGesture.draw(points, duration: 0.5)
        let deadline = Date().addingTimeInterval(5)
        while count("estrokes") == before, Date() < deadline { settle(0.1) }
        settle(0.4)
    }

    private func erase(from a: CGPoint, to b: CGPoint) throws {
        let before = status
        try PathGesture.draw([a, CGPoint(x: (a.x + b.x) / 2 + 6, y: (a.y + b.y) / 2), b], duration: 0.7)
        let deadline = Date().addingTimeInterval(5)
        while status == before, Date() < deadline { settle(0.1) }
        settle(0.8)
        refresh()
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
