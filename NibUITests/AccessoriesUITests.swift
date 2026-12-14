import XCTest

/// Accessories (zoom window, ruler, time keeper) and Presentation Mode, on the sample
/// library's Biology notebook (dark, landscape). Saves a screenshot per state to `$NIB_SHOT_DIR`
/// when set (pass `TEST_RUNNER_NIB_SHOT_DIR=<folder>` to xcodebuild).
@MainActor
final class AccessoriesUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    /// `-editorPreferences`: the default preferences (`{}`), so a Tool Position another run stored on this simulator
    /// does not move the tool row; `toolsAtBottom` passes `{"toolPosition":"bottom"}`.
    private func launch(_ extra: [String] = [], toolsAtBottom: Bool = false) {
        app = XCUIApplication()
        let prefs = toolsAtBottom ? "<7b22746f6f6c506f736974696f6e223a22626f74746f6d227d>" : "<7b7d>"
        app.launchArguments = ["-NibStorageRoot", "s6a-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                               "-NibAppearance", "dark", "-NibOpenNotebook", "Biology",
                               "-NibTestHooks", "-NibAnyInput", "-ruler.angle", "0", "-editorPreferences", prefs] + extra
        app.launch()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 20), "the notebook did not open")
        XCTAssertTrue(app.element("canvas.0").waitForExistence(timeout: 10))
        sleep(1)
        // The pen, whatever tool an earlier run left selected.
        app.typeKey("p", modifierFlags: [])
    }

    private var status: String { (app.element("debug.status").value as? String) ?? "" }

    private func strokes() -> Int {
        guard let r = status.range(of: "strokes=") else { return -1 }
        return Int(status[r.upperBound...].prefix { $0.isNumber }) ?? -1
    }

    private func waitForStrokes(_ n: Int, _ message: String) {
        let deadline = Date().addingTimeInterval(10)
        while strokes() != n, Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        XCTAssertEqual(strokes(), n, "\(message); status is \(status)")
    }

    private func shot(_ name: String) {
        sleep(1)
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"].map({ URL(filePath: $0, directoryHint: .isDirectory) })
        else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appending(path: "\(name).png"))
    }

    private func openAccessory(_ title: String) {
        app.element("tool.accessories").tap()
        let row = app.buttons[title].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "Accessories menu has no \(title)")
        row.tap()
    }

    /// With `Tool Position` Bottom the Accessories popover opens over its button with every row on screen, and
    /// Zoom Window opens from it (the popover had kept its up arrow and opened 4 pt tall, with no rows).
    func testAccessoriesOpenWithToolsAtBottom() {
        launch(toolsAtBottom: true)
        let button = app.element("tool.accessories")
        XCTAssertGreaterThan(button.frame.minY, app.windows.firstMatch.frame.midY, "the tool row is not at the bottom")
        button.tap()
        for title in ["Zoom Window", "Ruler", "Time Keeper"] {
            let row = app.buttons[title].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5), "Accessories has no \(title) row with the tools at the bottom")
            XCTAssertTrue(row.isHittable, "\(title) is not on screen")
            XCTAssertLessThan(row.frame.maxY, button.frame.minY, "\(title) is not above the Accessories button")
        }
        shot("s6a-accessories-menu-bottom")
        app.buttons["Zoom Window"].firstMatch.tap()
        XCTAssertTrue(app.element("zoomWindow.pane").waitForExistence(timeout: 5), "no zoom pane")
    }

    /// The menu row opens the box and pane; writing in the pane lands on the
    /// page as one undoable stroke; the arrows and return move the box; `...` opens the options.
    func testZoomWindowWritesOnThePage() {
        launch()
        app.element("tool.accessories").tap()
        XCTAssertTrue(app.buttons["Zoom Window"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Ruler"].firstMatch.isEnabled)
        XCTAssertTrue(app.buttons["Time Keeper"].firstMatch.isEnabled)
        shot("s6a-accessories-menu")
        app.buttons["Zoom Window"].firstMatch.tap()

        let pane = app.element("zoomWindow.pane")
        XCTAssertTrue(pane.waitForExistence(timeout: 5), "no zoom pane")
        XCTAssertTrue(app.element("zoomWindow.box").exists, "no zoom box")
        shot("s6a-zoom-window")

        let before = strokes()
        let canvas = app.element("zoomWindow.canvas")
        XCTAssertTrue(canvas.waitForExistence(timeout: 5))
        let area = app.element("zoomWindow.pane")
        // Two arches in the middle of the writing area.
        let a = area.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.55))
        let b = area.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.45))
        a.press(forDuration: 0.05, thenDragTo: b)
        waitForStrokes(before + 1, "a stroke in the zoom pane should land on the page")
        shot("s6a-zoom-window-writing")

        app.element("zoomtool_right").tap()
        app.element("zoomtool_enter").tap()
        shot("s6a-zoom-window-new-line")

        app.element("editor.undo").tap()
        waitForStrokes(before, "undo should take the pane's stroke off the page")

        app.element("zoomtool_dots").tap()
        XCTAssertTrue(app.switches["zoomWindow.returnHeight.enabled"].waitForExistence(timeout: 5), "no options")
        shot("s6a-zoom-window-options")
        app.buttons["Close"].firstMatch.tap()

        app.element("zoomtool_close").tap()
        XCTAssertFalse(pane.waitForExistence(timeout: 1) && pane.isHittable, "the pane should close")
    }

    func testRulerSnapsAndTimeKeeperRuns() {
        launch()
        openAccessory("Ruler")
        let ruler = app.element("ruler")
        XCTAssertTrue(ruler.waitForExistence(timeout: 5), "no ruler")
        shot("s6a-ruler")

        // A finger stroke just under the band snaps to its bottom edge (fingers draw in this test).
        let before = strokes()
        let stack = app.element("editor.pageStack")
        let mid = stack.frame.midY
        let y = (mid + 64 + 12 - stack.frame.minY) / stack.frame.height
        let a = stack.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: y))
        let b = stack.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: y + 0.02))
        a.press(forDuration: 0.05, thenDragTo: b)
        waitForStrokes(before + 1, "a stroke along the ruler should be added")
        shot("s6a-ruler-line")

        // Tap the band: Set angle, 30.
        stack.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: (mid - stack.frame.minY) / stack.frame.height)).tap()
        sleep(1)
        shot("s6a-ruler-menu")
        let setAngle = app.menuItems["Set angle"].exists ? app.menuItems["Set angle"].firstMatch : app.buttons["Set angle"].firstMatch
        XCTAssertTrue(setAngle.waitForExistence(timeout: 5), "no ruler menu")
        setAngle.tap()
        let field = app.textFields["ruler.angleField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        shot("s6a-ruler-set-angle")
        field.typeText("30")
        app.buttons["Confirm"].tap()
        XCTAssertTrue(ruler.waitForValue("30 degrees", timeout: 5), "angle not set: \(ruler.value ?? "")")
        shot("s6a-ruler-30")

        // K opens the time keeper; play starts the countdown.
        app.typeKey("k", modifierFlags: [])
        let tile = app.element("timeKeeper.tile")
        XCTAssertTrue(tile.waitForExistence(timeout: 5), "K did not open the time keeper")
        XCTAssertEqual(tile.label, "Timer 05:00")
        shot("s6a-time-keeper")
        app.element("timeKeeper.addMinute").tap()
        XCTAssertEqual(tile.label, "Timer 06:00")
        app.element("timeKeeper.play").tap()
        sleep(3)
        XCTAssertNotEqual(tile.label, "Timer 06:00", "the timer did not run")
        tile.tap()
        XCTAssertTrue(app.element("timeKeeper.mode").waitForExistence(timeout: 5), "no time keeper panel")
        shot("s6a-time-keeper-panel")
    }

    /// Share > Present on a Display, with Your View (the presenter page) checked by default.
    func testSharePanelHasPresentationMode() {
        launch()
        app.element("editor.share").tap()
        app.element("share.present").tap()
        let presenter = app.element("present.mirrorPresenterPage")
        XCTAssertTrue(presenter.waitForExistence(timeout: 5), "no Present on a Display modes")
        XCTAssertTrue(app.element("present.mirrorEntireScreen").exists)
        XCTAssertTrue(app.element("present.mirrorFullPage").exists)
        shot("s6a-share-presentation")
        app.element("present.mirrorFullPage").tap()
        app.element("editor.share").tap()
        app.element("share.present").tap()
        XCTAssertTrue(presenter.waitForExistence(timeout: 5))
        XCTAssertTrue(app.element("present.mirrorFullPage").isSelected, "Full Page is not checked after it was picked")
        presenter.tap()
    }

    /// What an external display shows, through the DEBUG preview frame.
    func testPresentationAudienceView() {
        launch(["-NibPresentationPreview", "presenterPage"])
        XCTAssertTrue(app.element("presentation.preview").waitForExistence(timeout: 10), "no audience preview")
        shot("s6a-presentation-presenter-page")
    }
}
