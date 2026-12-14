import XCTest

/// The notebook's object tools on a whiteboard (Shapes, Sticky Note, Text, Element, the
/// object bars with More, the rotate handle, the lasso). Screenshots go to `$NIB_SHOT_DIR` when set
/// (pass `TEST_RUNNER_NIB_SHOT_DIR=<folder>` to xcodebuild).
@MainActor
final class BoardObjectsUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    private func board(_ extra: [String] = []) {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-editorPreferences", NibToolbarPrefs.full, "-NibAnyInput", "-NibAppearance", "light", "-NibNewWhiteboard", "S3 Board"] + extra
        app.launch()
        XCTAssertTrue(app.element("board.canvas").waitForExistence(timeout: 25), "whiteboard did not open")
        sleep(1)
    }

    private func shot(_ name: String, settle: UInt32 = 1) {
        sleep(settle)
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] else { return }
        let url = URL(filePath: dir, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: url.appending(path: "\(name).png"))
    }

    @discardableResult
    private func wait(_ id: String, _ timeout: TimeInterval = 10) -> XCUIElement {
        let e = app.element(id)
        XCTAssertTrue(e.waitForExistence(timeout: timeout), "\(id) did not appear")
        return e
    }

    /// A point of the canvas, as fractions of its size.
    private func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
        app.element("board.canvas").coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
    }

    private func drag(_ from: (CGFloat, CGFloat), _ to: (CGFloat, CGFloat)) {
        at(from.0, from.1).press(forDuration: 0.05, thenDragTo: at(to.0, to.1), withVelocity: .slow, thenHoldForDuration: 0.1)
    }

    /// A template added with `+` is selected as one group with the lasso's Transform bar (049).
    func testTemplateSelectedAsGroup() {
        board(["-NibBoardPanel", "template"])
        wait("selection.actions", 15)
        wait("selection.more")
        shot("b01-template-group-selected")
        // A tap on empty board clears it; a tap on one piece selects the whole template again.
        at(0.9, 0.92).tap()
        XCTAssertTrue(app.element("selection.actions").waitForNonExistence(timeout: 5))
        // A tap on any piece selects the whole template (some points are gaps between pieces).
        for p in [(0.45, 0.45), (0.5, 0.5), (0.55, 0.55), (0.4, 0.6)] where !app.element("selection.actions").exists {
            at(p.0, p.1).tap()
            _ = app.element("selection.actions").waitForExistence(timeout: 2)
        }
        wait("selection.actions")
        shot("b02-template-tapped")
    }

    /// Shapes on a board: draw, the shape bar with More, rotate, edit points, undo.
    func testShapeOnBoard() {
        board()
        wait("tool.shapes").tap()
        wait("shapeTool.rectangle").tap()
        drag((0.35, 0.4), (0.55, 0.6))
        wait("shape.color")
        wait("shape.edit")
        shot("b03-shape-selected")
        wait("selection.more").tap()
        shot("b04-shape-more")
        app.tap()
        // Rotate with the handle under the shape.
        at(0.45, 0.5).tap()
        sleep(1)
        shot("b05-shape-retapped")
        wait("selection.delete").tap()
        XCTAssertTrue(app.element("shape.color").waitForNonExistence(timeout: 5), "shape was not deleted")
        wait("editor.undo").tap()
        sleep(1)
        at(0.45, 0.5).tap()
        wait("shape.color")
    }

    /// The Sticky Note tool places a note with a tap; the note bar shows when it is selected.
    func testStickyNoteOnBoard() {
        board()
        wait("tool.stickyNote").tap()
        at(0.4, 0.45).tap()
        sleep(1)
        shot("b06-sticky-placed")
        at(0.9, 0.92).tap()
        sleep(1)
        // The Sticky Note tool went back to Lasso after the one note (a second Lasso tap would open its options).
        at(0.4, 0.45).tap()
        wait("selection.actions")
        shot("b07-sticky-selected")
    }

    /// Text boxes are typed in place with the text tool's bar.
    func testTextBoxOnBoard() {
        board(["-NibHideSoftwareKeyboard"])
        wait("tool.text").tap()
        at(0.3, 0.3).tap()
        // The text view sits inside the canvas, which keeps its subviews out of the accessibility
        // tree (so XCUITest cannot type into it); the format bar shows that typing started.
        wait("text.format")
        shot("b08-text-typing")
    }

    /// Element opens the Elements popover from the board's tool row.
    func testElementsOnBoard() {
        board()
        wait("tool.element").tap()
        sleep(1)
        shot("b10-elements")
    }

    /// The comment popover from a board mark (the mark itself sits in the canvas, out of the
    /// accessibility tree; the screenshot shows it).
    func testCommentOnBoard() {
        board(["-NibBoardPanel", "comment"])
        shot("b11-board-comment-mark", settle: 2)
        app.terminate()
        board(["-NibBoardPanel", "commentOpen"])
        let text = wait("comment.text")
        XCTAssertEqual(text.value as? String, "Ask about the second step")
        shot("b12-board-comment-open")
    }

    // MARK: Notebook: tape in the lasso, comment marks

    private func notebook(_ steps: String) {
        app = XCUIApplication()
        app.launchArguments = ["-editorPreferences", NibToolbarPrefs.full, "-NibStorageRoot", "uitest-s3w4-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                               "-NibAppearance", "dark", "-NibOpenNotebook", "Biology",
                               "-NibSceneSteps", "tap:tool.writing;key:pen;wait:0.6;" + steps + ";objects:done"]
        app.launch()
        XCTAssertTrue(app.element("scene.done").waitForExistence(timeout: 40), "scene steps did not finish")
    }

    /// The lasso selects a tape strip; Delete removes it (one undo step brings it back).
    /// A Tape stroke on a board becomes a tape strip, not ink.
    func testTapeStrokeOnBoard() {
        board()
        wait("tool.writing").tap()
        if !app.element("tool.tape").exists { app.element("tool.writing").tap() } // A second tap on the selected Writing hides its sub-bar
        let tape = wait("tool.tape")
        tape.tap()
        drag((0.3, 0.5), (0.6, 0.5))
        let canvas = app.element("board.canvas")
        let made = NSPredicate(format: "value == %@", "tape 1")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: made, object: canvas)], timeout: 8), .completed,
                       "the stroke did not become tape (value \(String(describing: canvas.value)))")
        shot("b07-board-tape")
    }

    func testLassoSelectsAndDeletesTape() {
        notebook("objects:addTape=80,620,460,620;wait:0.8;tap:tool.lasso;wait:0.6;lasso:40,580,520,80;wait:1")
        let tape = app.otherElements["page.tape"]
        XCTAssertTrue(tape.waitForExistence(timeout: 5))
        XCTAssertEqual(tape.label, "1 tape strip")
        wait("selection.actions")
        shot("t01-tape-lassoed")
        wait("selection.delete").tap()
        XCTAssertTrue(tape.waitForNonExistence(timeout: 5), "tape was not deleted")
        wait("editor.undo").tap()
        XCTAssertTrue(tape.waitForExistence(timeout: 5), "undo did not bring the tape back")
    }

    /// A comment shows a mark on the page; the mark opens the comment; Resolve hides the mark.
    func testCommentMarkOnNotebook() {
        notebook("tap:tool.shapes;wait:0.5;tap:shapeTool.rectangle;drag:100,420,280,520;wait:1;objects:comment=Check this step;wait:0.5;tap:tool.writing;key:pen;wait:0.6")
        let mark = wait("comment.mark")
        shot("c01-comment-mark")
        mark.tap()
        let text = wait("comment.text")
        XCTAssertEqual(text.value as? String, "Check this step")
        shot("c02-comment-open")
        wait("comment.resolve").tap()
        // Closing the popover writes the change. The tap goes to the surround left of the page
        // (the popover now opens on the side of the mark clear of the bars, often under it, so a point
        // relative to it could fall outside the window).
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.6)).tap()
        XCTAssertTrue(app.element("comment.mark").waitForNonExistence(timeout: 5), "a resolved comment kept its mark")
        shot("c03-comment-resolved")
    }
}
