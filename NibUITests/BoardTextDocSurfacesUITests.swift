import XCTest

/// Polish: every whiteboard and text doc surface in dark and light, one launch
/// per scene, screenshots to `$NIB_SHOT_DIR` (pass `TEST_RUNNER_NIB_SHOT_DIR=<folder>` to xcodebuild).
/// A fallback for scene captures when the simulator's device session is in use elsewhere.
@MainActor
final class BoardTextDocSurfacesUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    private var shotDirectory: URL? {
        ProcessInfo.processInfo.environment["NIB_SHOT_DIR"].map { URL(filePath: $0, directoryHint: .isDirectory) }
    }

    private func shot(_ name: String, settle: UInt32 = 2) {
        sleep(settle)
        let image = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: image)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = shotDirectory else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? image.pngRepresentation.write(to: dir.appending(path: "\(name).png"))
    }

    /// Launches a fresh library in `appearance` with `args`, waits for `ready`.
    private func scene(_ args: [String], appearance: String = "dark", ready: String) {
        app?.terminate()
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", appearance, "-editorPreferences", "<7b7d>"] + args
            // Scene shots: pageless documents.
            + ["-NibTextPageView", "NO"]
        app.launch()
        XCTAssertTrue(app.element(ready).waitForExistence(timeout: 25), "\(ready) did not appear for \(args)")
    }

    private let sample = ["-NibNewWhiteboard", "Polish Board", "-NibBoardSample"]
    private let plain = ["-NibNewWhiteboard", "Polish Board"]
    private let text = ["-NibNewTextDoc", "Cell Biology"]

    func testWhiteboardSurfaces() {
        scene(sample + ["-NibBoardPanel", "tip"], ready: "board.canvas")
        XCTAssertTrue(app.element("tip.gotIt").waitForExistence(timeout: 5))
        shot("wb-01-sample-first-open-tip")
        app.element("tip.gotIt").tap()
        shot("wb-02-sample-first-open", settle: 1)
        app.element("minimap_button").tap()
        XCTAssertTrue(app.element("board.minimap").waitForExistence(timeout: 5))
        shot("wb-03-sample-minimap", settle: 3)
        app.element("zoom_level_button").tap()
        shot("wb-04-zoom-menu")

        scene(plain + ["-NibBoardPanel", "add"], ready: "import-menu-viewMore")
        shot("wb-05-add")
        scene(plain + ["-NibBoardPanel", "gallery"], ready: "templates.addToBoard")
        shot("wb-06-templates")
        app.swipeUp()
        shot("wb-06b-templates-scrolled")
        scene(plain + ["-NibBoardPanel", "template"], ready: "board.canvas")
        shot("wb-07-template-added", settle: 3)
        scene(plain + ["-NibBoardPanel", "sidebar"], ready: "board.row.0")
        shot("wb-08-sidebar")
        app.element("Add Board").tap()
        shot("wb-08b-board-added")
        scene(plain + ["-NibBoardPanel", "more"], ready: "board.backgroundPattern")
        shot("wb-09-more")
        app.element("panel.pattern.popup").tap()
        shot("wb-10-pattern-menu")
        scene(plain + ["-NibBoardPanel", "more"], ready: "board.backgroundPattern")
        app.element("board.deleteSpecificItems").tap()
        XCTAssertTrue(app.element("board.deleteItems.pen").waitForExistence(timeout: 5))
        shot("wb-11-delete-items")
        // Record is live on boards (it was dimmed).
        XCTAssertTrue(app.element("tool.record").isEnabled, "board Record is disabled")
        scene(plain + ["-NibBoardStrokes", "400"], ready: "board.canvas")
        shot("wb-12-strokes-400-low-zoom", settle: 3)
    }

    func testWhiteboardLight() {
        scene(sample, appearance: "light", ready: "board.canvas")
        shot("wb-20-light", settle: 3)
        app.element("minimap_button").tap()
        shot("wb-21-light-minimap", settle: 3)
        scene(sample + ["-NibBoardPanel", "more"], appearance: "light", ready: "board.backgroundPattern")
        shot("wb-22-light-more")
        scene(sample + ["-NibBoardPanel", "add"], appearance: "light", ready: "import-menu-viewMore")
        shot("wb-23-light-add")
        scene(sample + ["-NibBoardPanel", "sidebar"], appearance: "light", ready: "board.row.0")
        shot("wb-24-light-sidebar")
    }

    func testTextDocSurfaces() {
        scene(["-NibNewTextDoc", "Empty Doc", "-NibEmptyTextDoc"], ready: "textdoc.text")
        shot("td-01-empty", settle: 3)
        scene(text, ready: "textdoc.text")
        shot("td-02-sample")
        scene(["-NibHideSoftwareKeyboard", "-NibNewTextDoc", "Slash Doc", "-NibEmptyTextDoc", "-NibTextPanel", "slash"], ready: "textdoc.text")
        XCTAssertTrue(app.element("textdoc.slashMenu").waitForExistence(timeout: 6))
        shot("td-03-slash-no-keyboard")
        scene(text + ["-NibTextPanel", "slash"], ready: "textdoc.text")
        XCTAssertTrue(app.element("textdoc.slashMenu").waitForExistence(timeout: 6))
        shot("td-04-slash-keyboard")
        scene(text + ["-NibTextPanel", "format"], ready: "format.style.heading1")
        shot("td-05-format")
        scene(text + ["-NibTextPanel", "more"], ready: "view_resolved_comment_threads")
        shot("td-06-more")
        XCTAssertTrue(app.element("nexus-audio").isEnabled, "text doc Record is disabled")
    }

    func testTextDocLight() {
        scene(text, appearance: "light", ready: "textdoc.text")
        shot("td-20-light")
        scene(text + ["-NibTextPanel", "format"], appearance: "light", ready: "format.style.heading1")
        shot("td-21-light-format")
        scene(text + ["-NibTextPanel", "more"], appearance: "light", ready: "view_resolved_comment_threads")
        shot("td-22-light-more")
        scene(["-NibHideSoftwareKeyboard", "-NibNewTextDoc", "Slash Doc", "-NibEmptyTextDoc", "-NibTextPanel", "slash"],
              appearance: "light", ready: "textdoc.text")
        shot("td-23-light-slash")
    }
}
