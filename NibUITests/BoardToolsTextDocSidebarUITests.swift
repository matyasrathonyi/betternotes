import XCTest

/// Search, Laser Pointer, Page Text and Accessories on boards; the text doc sidebar
/// (Outline, Audio). Screenshots to `$NIB_SHOT_DIR` (`TEST_RUNNER_NIB_SHOT_DIR=<folder>`), also used
/// for 11 inch pixel measurements.
@MainActor
final class BoardToolsTextDocSidebarUITests: XCTestCase {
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

    private func scene(_ args: [String], appearance: String = "dark", ready: String) {
        app?.terminate()
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", appearance, "-editorPreferences", NibToolbarPrefs.full,
                                "-AppleLocale", "en_US", "-AppleLanguages", "(en)",
                                // The system Text Size is Small for these shots.
                                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryS"] + args
            // Scene shots: pageless documents.
            + ["-NibTextPageView", "NO"]
        app.launch()
        XCTAssertTrue(app.element(ready).waitForExistence(timeout: 25), "\(ready) did not appear for \(args)")
    }

    private let sample = ["-NibNewWhiteboard", "Showcase Board", "-NibBoardSample"]
    private let text = ["-NibHideSoftwareKeyboard", "-NibNewTextDoc", "Showcase Text"]

    func testBoardToolRowIsLive() {
        scene(sample, ready: "board.canvas")
        sleep(2)
        for id in ["editor.search", "tool.laser", "tool.record", "tool.accessories"] {
            XCTAssertTrue(app.element(id).isEnabled, "\(id) is dimmed on a board")
        }
        shot("w3-01-board-tool-row")
    }

    func testBoardSearch() {
        // Typed into the panel as a person would.
        scene(sample, ready: "board.canvas")
        sleep(2)
        app.element("editor.search").tap()
        let field = app.element("search.field")
        XCTAssertTrue(field.waitForExistence(timeout: 5), "no search panel")
        field.typeText("Doing")
        let row = app.cells["board.search.result.1"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "no result for a template label")
        XCTAssertTrue(app.element("find.bar").exists, "no find bar")
        XCTAssertTrue(app.element("search.highlights").exists, "no highlight over the match")
        shot("w3-02-board-search-typed")

        scene(sample + ["-NibBoardPanel", "search"], ready: "board.canvas")
        XCTAssertTrue(app.cells["board.search.result.1"].firstMatch.waitForExistence(timeout: 10))
        shot("w3-03-board-search-panel")
        app.element("search.close").tap()
        XCTAssertTrue(app.element("find.bar").waitForExistence(timeout: 3), "the find bar should stay with a query")
        shot("w3-04-board-find-bar")
        app.element("find.close").tap()
        sleep(1)
        XCTAssertFalse(app.element("find.bar").isHittable, "find bar still up after Close")

        scene(sample + ["-NibBoardPanel", "search", "-NibSearchQuery", "Nothingmatches"], ready: "board.canvas")
        XCTAssertTrue(app.element("search.empty").waitForExistence(timeout: 10))
        shot("w3-05-board-search-none")
    }

    func testBoardLaser() {
        scene(sample, ready: "board.canvas")
        sleep(2)
        let laser = app.element("tool.laser")
        laser.tap()
        XCTAssertEqual(laser.value as? String, "1", "laser not on")
        let canvas = app.element("board.canvas")
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5))
            .press(forDuration: 0.3, thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.5)))
        shot("w3-06-board-laser-on", settle: 0)
        laser.tap()
        XCTAssertTrue(app.element("laser.dot").waitForExistence(timeout: 5), "no Laser Pointer popover")
        shot("w3-07-board-laser-popover")
        app.element("laser.line").tap()
        // The first tap outside closes the popover; the next one picks Lasso.
        app.element("tool.lasso").tap()
        if laser.value as? String == "1" { app.element("tool.lasso").tap() }
        XCTAssertEqual(laser.value as? String, "0", "laser stays on after Lasso")
    }

    func testBoardAccessories() {
        scene(sample, ready: "board.canvas")
        sleep(2)
        app.element("tool.accessories").tap()
        shot("w3-09-board-accessories")
        let show = app.buttons["Show Recordings"].firstMatch
        XCTAssertTrue(show.waitForExistence(timeout: 5))
        XCTAssertTrue(show.isEnabled, "Show Recordings is dimmed on a board")
        show.tap()
        XCTAssertTrue(app.element("kind.audio").waitForExistence(timeout: 5), "Show Recordings did not open the Audio segment")
        shot("w3-10-board-show-recordings")
    }

    func testTextDocSidebar() {
        scene(text, ready: "textdoc.text")
        sleep(2)
        let button = app.element("nexus-content")
        XCTAssertTrue(button.isEnabled, "the text doc Sidebar button is disabled")
        button.tap()
        let heading = app.cells["textdoc.outline.1"].firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 5), "no outline rows")
        XCTAssertTrue(app.staticTexts["Membranes"].firstMatch.exists)
        XCTAssertTrue(app.staticTexts["To do"].firstMatch.exists)
        shot("w3-11-textdoc-sidebar-outline")
        heading.tap()
        shot("w3-12-textdoc-outline-jump")
        app.element("textdoc.sidebar.segments").buttons.element(boundBy: 1).tap()
        XCTAssertTrue(app.element("sidebar.audio.record").waitForExistence(timeout: 5), "no Record in the Audio segment")
        XCTAssertTrue(app.staticTexts["Audio"].firstMatch.exists, "sidebar title should read Audio")
        shot("w3-13-textdoc-sidebar-audio-empty")
        app.element("textdoc.sidebar.close").tap()
        sleep(1)
        XCTAssertFalse(app.element("textdoc.sidebar").isHittable, "sidebar still shown after close")

        scene(["-NibHideSoftwareKeyboard", "-NibNewTextDoc", "Text Audio", "-NibAudioSeed", "-NibTextPanel", "sidebarAudio"],
              ready: "textdoc.text")
        XCTAssertTrue(app.staticTexts["Recording 2"].firstMatch.waitForExistence(timeout: 20), "seeded recordings not listed")
        shot("w3-14-textdoc-sidebar-audio")
        // The long-press popover on the microphone is gone.
        app.element("nexus-audio").press(forDuration: 1.2)
        sleep(1)
        XCTAssertFalse(app.buttons["Show Recordings"].firstMatch.exists, "the old Show Recordings menu is still there")

        scene(["-NibHideSoftwareKeyboard", "-NibNewTextDoc", "Empty Doc", "-NibEmptyTextDoc", "-NibTextPanel", "sidebar"],
              ready: "textdoc.text")
        XCTAssertTrue(app.element("textdoc.outline.empty").waitForExistence(timeout: 5))
        shot("w3-15-textdoc-sidebar-empty")
    }

    func testLightAndMeasurementShots() {
        scene(sample, ready: "board.canvas")
        shot("w3-m1-board-first-open", settle: 3)
        scene(sample + ["-NibBoardPanel", "add"], ready: "import-menu-viewMore")
        shot("w3-m2-board-add")
        scene(sample + ["-NibBoardPanel", "more"], ready: "board.backgroundPattern")
        shot("w3-m3-board-more")
        scene(sample + ["-NibBoardPanel", "sidebar"], ready: "board.row.0")
        shot("w3-m4-board-sidebar")
        scene(sample + ["-NibBoardPanel", "minimap"], ready: "board.canvas")
        shot("w3-m5-board-minimap", settle: 3)
        scene(["-NibNewWhiteboard", "Showcase Board", "-NibBoardPanel", "gallery"], ready: "templates.addToBoard")
        shot("w3-m6-board-gallery")
        scene(["-NibNewTextDoc", "Showcase Text Empty", "-NibEmptyTextDoc"], ready: "textdoc.text")
        shot("w3-m7-textdoc-empty", settle: 3)
        scene(text + ["-NibTextPanel", "format"], ready: "textdoc.text")
        shot("w3-m8-textdoc-format", settle: 3)
        scene(text + ["-NibTextPanel", "more"], ready: "textdoc.text")
        shot("w3-m9-textdoc-more", settle: 3)
        scene(["-NibHideSoftwareKeyboard", "-NibNewTextDoc", "Showcase Text Slash", "-NibEmptyTextDoc", "-NibTextPanel", "slash"],
              ready: "textdoc.text")
        shot("w3-m10-textdoc-slash", settle: 3)
        scene(sample + ["-NibBoardPanel", "search"], appearance: "light", ready: "board.canvas")
        shot("w3-l1-board-search-light", settle: 4)
        scene(text + ["-NibTextPanel", "sidebar"], appearance: "light", ready: "textdoc.text")
        shot("w3-l2-textdoc-sidebar-light", settle: 3)
    }
}
