import XCTest

/// Share in the notebook viewer and on a board brings up no keyboard. On the iPhone a software keyboard
/// came up with the Share menu and covered it (Whole Notebook under the keyboard); the text document's Share did not.
/// Runs on the iPhone simulator and on the iPad.
@MainActor
final class PhoneShareUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = PhoneRun.orientation
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testNotebookShareHasNoKeyboard() {
        launch(board: false)
        let cell = item("notebook.Biology")
        XCTAssertTrue(PhoneRun.reveal(cell, in: app), "no Biology notebook")
        cell.tap()
        XCTAssertTrue(item("canvas.0").waitForExistence(timeout: 20), "Biology did not open")
        settle(2)
        save("share-notebook-0-before")
        XCTAssertEqual(keysHeld(), true, "the editor does not hold the keys before any menu")
        item("editor.share").tap()
        let whole = app.buttons["Whole Notebook"].firstMatch
        XCTAssertTrue(whole.waitForExistence(timeout: 5), "Share did not offer the notebook")
        settle(1.2)
        save("share-notebook-1-menu")
        XCTAssertEqual(app.keyboards.count, 0, "a keyboard came up with Share")
        XCTAssertTrue(whole.isHittable, "Whole Notebook is not hittable")
        // Closing the menu gives the editor its keys back (first responder, read from the DEBUG test status; Cmd-F
        // typed by the test does not reach the editor even before any menu in this simulator, menu or not).
        tapOutside()
        XCTAssertEqual(app.keyboards.count, 0, "a keyboard stayed after the menu closed")
        XCTAssertEqual(keysHeld(), true, "the editor did not get its keys back after the menu closed")
        item("editor.share").tap()
        if !whole.waitForExistence(timeout: 5) {
            save("share-notebook-1b-second-failed")
            XCTFail("Share did not open a second time")
        }
        settle(1)
        whole.tap()
        XCTAssertTrue(item("export.sheet").waitForExistence(timeout: 5), "Whole Notebook did not open the export sheet")
        settle(1)
        save("share-notebook-2-export")
    }

    func testBoardShareHasNoKeyboard() {
        launch(board: true)
        settle(1.5)
        save("share-board-0-before")
        item("editor.share").tap()
        let export = app.buttons["Export"].firstMatch
        XCTAssertTrue(export.waitForExistence(timeout: 5), "Share did not offer Export")
        settle(1.2)
        save("share-board-1-menu")
        XCTAssertEqual(app.keyboards.count, 0, "a keyboard came up with Share")
        XCTAssertTrue(export.isHittable, "Export is not hittable")
        export.tap()
        XCTAssertTrue(item("export.boards").waitForExistence(timeout: 5), "Export did not open the export sheet")
        settle(1)
        save("share-board-2-export")
    }

    // MARK: Helpers

    private func launch(board: Bool) {
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "phoneshare-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                               "-NibAppearance", "light", "-libraryViewMode", "grid",
                               "-librarySort", "modified", "-AppleLocale", "en_US", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
                               "-NibCoaches", "off", "-NibNarrowWindow", "375", "-NibNoInkInput", "YES",
                               "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>", "-editorLassoOptions", "<7b7d>",
                               "-whiteboardTemplatesTipShown", "YES", "-NibPhoneLayout", "-NibTestHooks"]
            + (board ? ["-NibNewWhiteboard", "Phone Board", "-NibBoardSample"] : [])
        app.launchArguments = PhoneRun.arguments(app.launchArguments)
        app.launch()
        let ready = board ? item("board.canvas") : item("library.new")
        XCTAssertTrue(ready.waitForExistence(timeout: 30), board ? "the board did not open" : "the library did not appear")
        settle(1.5)
    }

    /// The editor's `keys=` in the DEBUG status (`-NibTestHooks`): whether it is first responder.
    private func keysHeld() -> Bool? {
        guard item("debug.refresh").exists else { return nil }
        item("debug.refresh").tap()
        settle(0.3)
        let status = item("debug.status").value as? String ?? ""
        if status.contains("keys=1") { return true }
        if status.contains("keys=0") { return false }
        return nil
    }

    /// A tap high on the page's left margin: the menu takes it and closes.
    /// A tap on the page at the window's left edge, clear of the menu (which opens at the right, and in landscape
    /// reaches down to where a fixed 230 pt from the top used to land: on This Page).
    private func tapOutside() {
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.45)).tap()
        settle(1)
    }

    private func item(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func save(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: shot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        if PhoneRun.save(shot, name: name) { return }
        let dir = NibRepo.root.appending(path: "build/phone-shots", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: dir.appending(path: "\(name).png"))
    }
}
