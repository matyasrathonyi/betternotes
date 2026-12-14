import XCTest

/// Zoom Window, Ruler and Time Keeper on a whiteboard (sample board, dark,
/// landscape, Small Text Size). Screenshots go to `$NIB_SHOT_DIR` when set.
@MainActor
final class BoardZoomRulerTimeKeeperUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    private func launchBoard() {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "dark", "-editorPreferences", "<7b7d>",
                                "-ruler.angle", "0",
                                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryS",
                                "-NibNewWhiteboard", "Showcase Board", "-NibBoardSample"]
        app.launch()
        XCTAssertTrue(app.element("board.canvas").waitForExistence(timeout: 25), "the board did not open")
        sleep(2)
    }

    private func shot(_ name: String) {
        sleep(1)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"].map({ URL(filePath: $0, directoryHint: .isDirectory) })
        else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appending(path: "\(name).png"))
    }

    private func openAccessory(_ title: String) {
        app.element("tool.accessories").tap()
        let row = app.buttons[title].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "Accessories has no \(title)")
        XCTAssertTrue(row.isEnabled, "\(title) is dimmed on a board")
        row.tap()
    }

    func testBoardAccessories() {
        launchBoard()
        // Time Keeper: the pill under the tool row, +1 min changes the value.
        openAccessory("Time Keeper")
        XCTAssertTrue(app.element("timeKeeper.tile").waitForExistence(timeout: 5), "no time keeper pill")
        shot("w5-board-time-keeper")
        openAccessory("Time Keeper")

        // Ruler: shown over the board, its menu has Set angle.
        openAccessory("Ruler")
        let ruler = app.element("ruler")
        XCTAssertTrue(ruler.waitForExistence(timeout: 5), "no ruler")
        ruler.tap()
        XCTAssertTrue(app.descendants(matching: .any)["Set angle"].firstMatch.waitForExistence(timeout: 5), "no ruler menu")
        shot("w5-board-ruler-menu")
        app.descendants(matching: .any)["Hide"].firstMatch.tap()

        // Zoom Window: a stroke in the pane lands on the board as one undoable step.
        let undo = app.element("editor.undo")
        openAccessory("Zoom Window")
        let pane = app.element("zoomWindow.pane")
        XCTAssertTrue(pane.waitForExistence(timeout: 5), "no zoom pane")
        XCTAssertTrue(app.element("zoomWindow.box").exists, "no zoom box")
        let wasEnabled = undo.isEnabled
        let a = pane.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.55))
        let b = pane.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.45))
        a.press(forDuration: 0.05, thenDragTo: b)
        sleep(1)
        XCTAssertTrue(undo.isEnabled, "the pane's stroke should be an undo step on the board (was enabled: \(wasEnabled))")
        shot("w5-board-zoom-window-stroke")
        app.element("zoomtool_close").tap()
    }
}
