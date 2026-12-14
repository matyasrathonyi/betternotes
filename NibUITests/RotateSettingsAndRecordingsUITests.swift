import XCTest

/// Rotate Page and the Settings rows (now in the More menu), the sidebar window
/// below the undo capsule.
extension EditorTests {
    /// More redesign: Rotate is a row of the More panel with its three turns inline.
    func testRotatePanelFitsItsRows() {
        openNewNotebook("More S4w4")
        app.element("editor.more").tap()
        let rotate = app.element("more.rotatePage")
        XCTAssertTrue(rotate.waitForExistence(timeout: 5))
        let clockwise = app.element("more.rotate.1")
        XCTAssertTrue(clockwise.waitForExistence(timeout: 5))
        XCTAssertTrue(app.element("more.rotate.3").exists)
        XCTAssertTrue(app.element("more.rotate.2").exists)
        attachScreenshot("s4w4-rotate-fit")
        clockwise.tap()
        waitForStatus("undo=1;")
    }

    /// More redesign: Quick Settings holds the switches, in its order, then Editor Settings, the last row of the
    /// section. Editor Settings opens Settings on Editor, which holds what the old submenu had, top to bottom: This
    /// Notebook's Lock, Scrolling Direction, the Pencil and Touch link, Show Resolved Comments, Sidebar; Pencil and
    /// Touch opens from the sidebar.
    func testMoreSettingsRowsAndPages() {
        openNewNotebook("Settings S4w4")
        app.element("editor.more").tap()
        let order = ["more.settings.pencilOnly", "more.alignGuides", "more.settings"]
        var lastY: CGFloat = -1
        for id in order {
            let row = app.element(id)
            XCTAssertTrue(row.waitForExistence(timeout: 3), "Quick Settings has no \(id)")
            XCTAssertGreaterThan(row.frame.minY, lastY, "\(id) is out of order")
            lastY = row.frame.minY
        }
        let quick = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'more.settings.' OR identifier == 'more.alignGuides'"))
            .allElementsBoundByIndex.filter { $0.frame.minY > lastY }.map(\.identifier)
        XCTAssertEqual(quick, [], "Quick Settings has rows after Editor Settings")
        attachScreenshot("s4w4-more-settings")
        app.element("more.settings").tap()
        XCTAssertTrue(app.navigationBars["Editor"].waitForExistence(timeout: 5), "Editor Settings did not open Settings on Editor")
        // The page by its id: a query through one of its rows stops matching once that row scrolls away.
        let list = app.collectionViews["settings.editor.list"]
        XCTAssertTrue(list.waitForExistence(timeout: 5), "Settings > Editor has no settings.editor.list")
        lastY = -1
        for id in ["settings.lockNotebook", "settings.scrollingDirection", "settings.editor.pencilAndTouch",
                   "settings.resolvedComments", "settings.sidebarPosition"] {
            let row = app.element(id)
            for _ in 0..<6 where !(row.exists && row.isHittable) {
                list.swipeUp(velocity: .slow)
                lastY = -1  // the list moved: order is checked within one screen
            }
            XCTAssertTrue(row.exists && row.isHittable, "Editor has no \(id)")
            XCTAssertGreaterThan(row.frame.minY, lastY, "\(id) is out of order")
            lastY = row.frame.minY
        }
        let stylus = app.element("settings.handwriting")  // Smart Stylus is on Handwriting
        XCTAssertTrue(stylus.waitForExistence(timeout: 5))
        stylus.tap()
        XCTAssertTrue(app.staticTexts["Smart Stylus"].firstMatch.waitForExistence(timeout: 5),
                      "Smart Stylus is not on Handwriting")
        attachScreenshot("s4w4-stylus-page")
    }

    func testSidebarWindowClearsUndoCapsule() {
        openNewNotebook("Window S4w4")
        app.element("editor.sidebar").tap()
        app.element("sidebar.more").tap()
        app.buttons["Show As"].firstMatch.tap()
        app.element("sidebar.showAs.window").tap()
        sleep(1)
        let more = app.element("sidebar.more")
        let undo = app.element("editor.undo")
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        if undo.exists {
            XCTAssertFalse(more.frame.intersects(undo.frame), "the undo capsule covers the window's ... (\(more.frame), \(undo.frame))")
        }
        attachScreenshot("s4w4-sidebar-window")
        // Back to the docked sidebar so later tests start from the default.
        more.tap()
        app.buttons["Show As"].firstMatch.tap()
        app.element("sidebar.showAs.sidebar").tap()
    }
}

/// Recordings on whiteboards (sidebar Audio segment) and text documents (Show Recordings
/// popover), seeded with `-NibAudioSeed`.
@MainActor
final class KindRecordingsUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    private func launch(_ extra: [String]) {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "dark", "-NibAudioSeed", "-NibKindRecordings"] + extra
        app.launch()
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    func testBoardRecordingsPlay() {
        launch(["-NibNewWhiteboard", "Board Audio Test"])
        let row = app.cells["audio.row.1"].firstMatch
        let anyRow = app.staticTexts["Lecture"].firstMatch
        XCTAssertTrue(anyRow.waitForExistence(timeout: 20), "the board's Audio segment shows no recordings")
        XCTAssertTrue(app.staticTexts["Audio"].firstMatch.exists, "the sidebar title should read Audio")
        XCTAssertTrue(app.element("kind.audio").exists || row.exists)
        shot("s4w4-board-recordings")
        anyRow.tap()
        XCTAssertTrue(app.element("audio.player.play").waitForExistence(timeout: 5), "no player card")
        XCTAssertFalse(app.element("audio.player.replay").isHittable, "Note Replay is for notebooks only")
        shot("s4w4-board-player")
        app.element("audio.player.close").tap()
    }

    func testTextDocShowRecordings() {
        launch(["-NibHideSoftwareKeyboard", "-NibNewTextDoc", "Text Audio Test"] + TextMode.args)
        XCTAssertTrue(app.staticTexts["Recording 2"].firstMatch.waitForExistence(timeout: 20), "no recordings popover")
        XCTAssertTrue(app.element("sidebar.audio.record").exists, "the popover has no Record")
        shot("s4w4-textdoc-recordings")
    }
}
