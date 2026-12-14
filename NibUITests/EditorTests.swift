import XCTest

/// Editor flows. Each test starts from an empty library, creates a notebook and edits it.
/// Uses the DEBUG hooks: `debug.status` (strokes, pages, undo, redo) and `debug.inject`.
@MainActor
final class EditorTests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibTestHooks", "-NibAnyInput", "-NibPerfLog",
                                // Default Settings: other slices' tests leave Toolbar Customization
                                // behind, which hid the Writing tool (testTapeStripAndReveal on the 13 inch).
                                "-editorPreferences", NibToolbarPrefs.full]
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 15))
    }

    /// Does a plain XCUITest drag on the canvas make a PencilKit stroke (finger drawing on)?
    func testDragDrawsAStroke() {
        openNewNotebook("Drag Test")
        // The tool persists between runs (an earlier test can leave the eraser): pick the pen.
        selectWriting()
        XCTAssertTrue(app.element("tool.pen").waitForExistence(timeout: 5))
        if !status.contains("tool=pen;") { app.element("tool.pen").tap() }
        waitForStatus("tool=pen;")
        let canvas = app.element("canvas.0")
        XCTAssertTrue(canvas.waitForExistence(timeout: 10))
        let from = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.3))
        let to = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.35))
        from.press(forDuration: 0.05, thenDragTo: to)
        waitForStatus("strokes=1;", "press(forDuration:thenDragTo:) did not draw")
        waitForStatus("undo=1;")
        attachScreenshot("editor-drag-stroke")
    }

    func testUndoRedoAddPageAndReopen() {
        openNewNotebook("Persist")
        inject()
        waitForStatus("strokes=1;")
        inject()
        waitForStatus("strokes=2;")

        app.element("editor.undo").tap()
        waitForStatus("strokes=1;")
        waitForStatus("redo=1;")
        app.element("editor.redo").tap()
        waitForStatus("strokes=2;")
        waitForStatus("redo=0;")

        app.element("editor.addPage").tap()
        // Add Page opens the add-page panel; its Current Template card adds the page.
        let card = app.element("addPage.card.Current Template")
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.tap()
        waitForStatus("pages=2;")
        // The "2 of 2" pill shows only while the pages scroll: check the
        // current page through the status instead.
        waitForStatus("page=1;")
        inject()
        waitForStatus("strokes=3;")
        attachScreenshot("editor-two-pages")

        app.element("editor.close").tap()
        let item = app.element("notebook.Persist")
        XCTAssertTrue(item.waitForExistence(timeout: 15))
        item.tap()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 15))
        waitForStatus("pages=2;")
        // No swipe: with finger drawing on (-NibAnyInput) a swipe on the page draws a fourth stroke.
        // The notebook reopens on page 2 and page 1 loads with it.
        waitForStatus("strokes=3;", "strokes did not persist after close and reopen")
    }

    func testToolSelectionAndOptions() {
        openNewNotebook("Tools")
        selectWriting()
        app.element("tool.highlighter").tap()
        waitForStatus("tool=highlighter;")
        XCTAssertTrue(app.element("options.width.2").exists)
        app.element("tool.eraser").tap()
        waitForStatus("tool=eraser;")
        XCTAssertTrue(app.element("options.eraserMode").exists)
        app.element("tool.lasso").tap()
        waitForStatus("tool=lasso;")
        // Writing goes back to the Writing sub-tool used last, then Pen in its capsule.
        selectWriting()
        waitForStatus("tool=highlighter;")
        app.element("tool.pen").tap()
        waitForStatus("tool=pen;")
        // Sticky Note is in the row before its feature exists; Laser Pointer is live.
        XCTAssertTrue(app.element("tool.stickyNote").exists)
        XCTAssertTrue(app.element("tool.laser").isEnabled)
        // A tap on the selected slot opens its colour popover, so select another slot first. The pen's slot persists
        // across launches (ToolbarMotionUITests leaves slot 1), so start from whichever of slots 0 and 1 is not selected.
        let first = (app.element("options.color.0").value as? String) == "1" ? 1 : 0
        for i in [first, 1 - first] {
            app.element("options.color.\(i)").tap()
            XCTAssertTrue(app.element("options.color.\(i)").waitForValue("1", timeout: 5), "colour slot \(i) was not selected")
        }
        // Text is enabled.
        XCTAssertTrue(app.element("tool.text").isEnabled)
        // Tape and Draw Shape are live sub-tools.
        app.element("tool.drawShape").tap()
        waitForStatus("tool=drawShape;")
        app.element("tool.tape").tap()
        waitForStatus("tool=tape;")
        attachScreenshot("editor-pen-options")
        // Laser Pointer: on, then its popover (Dot, Line), then Writing takes over again.
        let laser = app.element("tool.laser")
        laser.tap()
        XCTAssertTrue(laser.waitForValue("1", timeout: 5))
        laser.tap()
        XCTAssertTrue(app.element("laser.line").waitForExistence(timeout: 5))
        app.element("laser.line").tap()
        attachScreenshot("editor-laser-popover")
        // The first tap outside a popover only closes it (UIKit); the second picks Writing.
        app.element("tool.writing").tap()
        app.element("tool.writing").tap()
        XCTAssertTrue(laser.waitForValue("0", timeout: 5))
        waitForStatus("tool=tape;")
    }

    /// A tape stroke becomes a strip (not ink) and a finger tap reveals it.
    func testTapeStripAndReveal() {
        openNewNotebook("Tape")
        // The tool persists between runs, and a tap on the selected Tape opens its popover, so tap
        // Tape only when Writing brought back another sub-tool.
        selectWriting()
        XCTAssertTrue(app.element("tool.tape").waitForExistence(timeout: 5))
        if !status.contains("tool=tape;") { app.element("tool.tape").tap() }
        waitForStatus("tool=tape;")
        let canvas = app.element("canvas.0")
        XCTAssertTrue(canvas.waitForExistence(timeout: 10))
        let from = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
        let to = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5))
        from.press(forDuration: 0.05, thenDragTo: to)
        let tape = app.otherElements["page.tape"]
        XCTAssertTrue(tape.waitForExistence(timeout: 5), "no tape view after the drag")
        XCTAssertEqual(tape.label, "1 tape strip")
        waitForStatus("strokes=0;", "the tape stroke stayed ink")
        waitForStatus("undo=1;")
        attachScreenshot("editor-tape-strip")
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5)).tap()
        XCTAssertTrue(tape.waitForValue("1 revealed", timeout: 5), "tap did not reveal the strip")
        attachScreenshot("editor-tape-revealed")
        app.element("editor.undo").tap()
        waitForStatus("undo=0;")
    }

    /// Toolbar pass: prints the chrome's frames in points and
    /// attaches a screenshot.
    func testChromeFrames() {
        openNewNotebook("Frames")
        // The tool is remembered across launches (shared defaults on this simulator): start from Pen.
        selectWriting()
        app.element("tool.pen").tap()
        let ids = ["editor.close", "editor.tab.0", "editor.tabMenu", "editor.tabClose", "editor.sidebar", "editor.search",
                   "editor.editingMode", "tool.lasso", "tool.writing", "tool.eraser", "tool.text", "tool.laser", "tool.record",
                   "tool.accessories", "editor.addPage", "editor.share", "editor.more", "editor.undo", "editor.redo",
                   "editor.toolOptions", "tool.pen", "tool.pencil", "tool.drawShape", "options.width.0", "options.width.2",
                   "options.color.0", "options.color.2", "options.addSlot"]
        for id in ids {
            let e = app.element(id)
            guard e.exists else { print("FRAME \(id) missing"); continue }
            let f = e.frame
            print("FRAME \(id) \(f.minX) \(f.minY) \(f.width) \(f.height)")
        }
        attachScreenshot("editor-chrome-frames")
        app.element("tool.eraser").tap()
        attachScreenshot("editor-chrome-eraser")
    }

    // MARK: Steps

    func openNewNotebook(_ title: String) {
        app.element("library.new").tap()
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let name = app.element("newNotebook.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText(title)
        app.element("newNotebook.template.grid").tap()
        app.setNewNotebookCover(false)
        app.element("newNotebook.create").tap()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 15))
        waitForStatus("pages=1;")
    }

    /// Picks Writing with its sub-bar shown. A tap on Writing when it is already selected
    /// hides the sub-bar, so a second tap brings it back.
    func selectWriting() {
        let pen = app.element("tool.pen")
        app.element("tool.writing").tap()
        // The tap waits for the app to go idle, so the sub-bar's fade has ended here.
        if !pen.exists { app.element("tool.writing").tap() }
        XCTAssertTrue(pen.waitForExistence(timeout: 5), "the Writing sub-bar did not show")
    }

    func inject() {
        app.element("debug.inject").tap()
    }

    var status: String { (app.element("debug.status").value as? String) ?? "" }

    func waitForStatus(_ fragment: String, _ message: String = "", timeout: TimeInterval = 10) {
        let element = app.element("debug.status")
        let predicate = NSPredicate(format: "value CONTAINS %@", fragment)
        let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)],
                                      timeout: timeout)
        XCTAssertEqual(result, .completed, "\(message) expected \(fragment), status is \(status)")
    }

    func attachScreenshot(_ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}

extension XCUIElement {
    func waitForValue(_ value: String, timeout: TimeInterval) -> Bool {
        let predicate = NSPredicate(format: "value == %@", value)
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: self)],
                                timeout: timeout) == .completed
    }
}
