import XCTest

/// The card editor's Front / Back switch with the keyboard up and its discard prompt, the study
/// session's options popover, the study set title clear of the undo capsule in portrait, a new
/// board's undo state and the Add Link sheet.
@MainActor
final class CardEditorAndSheetsUITests: XCTestCase {
    var app: XCUIApplication!
    /// 11 inch landscape: the keyboard's top at y 446 of 834.
    private let keyboard = "388"

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    private func launch(_ extra: [String]) {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "dark", "-editorPreferences", "<7b7d>",
                                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryS"] + extra
        app.launch()
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] else { return }
        let url = URL(filePath: dir, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: url.appending(path: "\(name).png"))
    }

    /// QA2-018: with the keyboard up, Front / Back stays whole under the sheet's header and a tap on
    /// Back switches sides.
    func testCardSidesSwitchStaysVisibleWithKeyboard() {
        launch(["-NibSimulatedKeyboard", keyboard, "-NibStudySet", "Spanish Verbs", "-NibStudyPanel", "front"])
        let side = app.element("cardEditor.side")
        XCTAssertTrue(side.waitForExistence(timeout: 25))
        Thread.sleep(forTimeInterval: 2.0)
        XCTAssertTrue(app.element("debug.simulatedKeyboard").exists, "no simulated keyboard")
        let header = app.navigationBars.firstMatch
        XCTAssertGreaterThanOrEqual(side.frame.minY, header.frame.maxY - 0.5, "the switch is under the header: \(side.frame) \(header.frame)")
        shot("w11b-card-side-keyboard")
        side.buttons["Back"].tap()
        XCTAssertTrue(side.buttons["Back"].isSelected, "Back did not switch the side")
    }

    /// QA2-019: X on a card with typed text asks first; Discard Changes closes without adding it.
    func testCardEditorAsksBeforeDiscarding() {
        launch(["-NibStudySet", "Typed", "-NibStudySetEmpty"])
        let add = app.element("studyset.addCard")
        XCTAssertTrue(add.waitForExistence(timeout: 20))
        add.tap()
        let mode = app.element("cardEditor.mode")
        XCTAssertTrue(mode.waitForExistence(timeout: 5))
        mode.buttons["Type"].tap()
        let text = app.element("cardEditor.text")
        text.tap()
        text.typeText("hola")
        app.element("cardEditor.cancel").tap()
        let discard = app.buttons["Discard Changes"]
        XCTAssertTrue(discard.waitForExistence(timeout: 5), "no discard prompt")
        XCTAssertTrue(app.buttons["Save Card"].exists)
        shot("w11b-card-discard-prompt")
        discard.tap()
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        sleep(1)
        XCTAssertFalse(app.element("studyset.card.0").exists, "the discarded card was added")
    }

    /// QA2-019: an untouched card still closes at once.
    func testUntouchedCardClosesWithoutPrompt() {
        launch(["-NibStudySet", "Typed", "-NibStudySetEmpty"])
        let add = app.element("studyset.addCard")
        XCTAssertTrue(add.waitForExistence(timeout: 20))
        add.tap()
        let cancel = app.element("cardEditor.cancel")
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        cancel.tap()
        XCTAssertFalse(app.buttons["Discard Changes"].waitForExistence(timeout: 2), "an untouched card asked")
        XCTAssertTrue(add.waitForExistence(timeout: 5))
    }

    /// QA2-020: the session's options open below the button, one title column, clear of the progress.
    func testStudyOptionsBelowButtonOneColumn() {
        launch(["-NibStudySet", "Spanish Verbs"])
        let practice = app.element("studyset.practice")
        XCTAssertTrue(practice.waitForExistence(timeout: 20))
        practice.tap()
        let options = app.element("study.options")
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        options.tap()
        let ids = ["frontFirst", "backFirst", "shuffle", "startOver"]
        for id in ids { XCTAssertTrue(app.element("study.option.\(id)").waitForExistence(timeout: 5), "no \(id) row") }
        let rows = ids.map { app.element("study.option.\($0)").frame }
        XCTAssertGreaterThanOrEqual(rows[0].minY, options.frame.maxY, "the menu covers its button")
        let progress = app.element("study.progressText")
        if progress.exists {
            XCTAssertFalse(rows.contains { $0.intersects(progress.frame) }, "the menu covers the progress")
        }
        XCTAssertLessThan(Set(rows.map { Int($0.minX.rounded()) }).count, 2, "rows not in one column: \(rows)")
        shot("w11b-study-options")
        // A state choice keeps the menu open; Back First checks.
        app.element("study.option.backFirst").tap()
        XCTAssertTrue(app.element("study.option.backFirst").isSelected)
    }

    /// QA2-022: in portrait the set's title starts clear of the floating undo capsule.
    func testStudySetTitleClearOfUndoInPortrait() {
        launch(["-NibStudySet", "Spanish Verbs"])
        let title = app.element("studyset.title")
        XCTAssertTrue(title.waitForExistence(timeout: 20))
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        let undo = app.element("editor.undo")
        XCTAssertTrue(undo.exists)
        XCTAssertFalse(title.frame.intersects(undo.frame.insetBy(dx: -4, dy: -4)), "title \(title.frame) under undo \(undo.frame)")
        shot("w11b-studyset-portrait")
    }

    /// QA2-028: a new board opens with Undo and Redo disabled.
    func testNewBoardHasNothingToUndo() {
        launch(["-NibNewWhiteboard", "Undo Board"])
        let undo = app.element("editor.undo")
        XCTAssertTrue(undo.waitForExistence(timeout: 25))
        sleep(2)
        XCTAssertFalse(undo.isEnabled, "Undo enabled on a new board")
        XCTAssertFalse(app.element("editor.redo").isEnabled, "Redo enabled on a new board")
    }

    private func launchNotebook(_ steps: String) {
        app = XCUIApplication()
        app.launchArguments = ["-editorPreferences", "<7b7d>", "-NibAnyInput",
                               "-NibStorageRoot", "uitest-w11b-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                               "-NibAppearance", "dark", "-NibOpenNotebook", "Biology",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryS",
                               "-NibSceneSteps", "tap:tool.writing;key:pen;wait:0.6;" + steps + ";objects:done"]
        app.launch()
        XCTAssertTrue(app.element("scene.done").waitForExistence(timeout: 40), "scene steps did not finish")
    }

    /// QA2-003: Add Link is a sheet whose Cancel and Add stay in its bar, with the page choices listed.
    func testAddLinkSheetKeepsCancel() {
        launchNotebook("tap:tool.lasso;wait:0.6;objects:longPress=300,600;wait:1")
        let item = app.menuItems["Add Link"].exists ? app.menuItems["Add Link"] : app.buttons["Add Link"]
        XCTAssertTrue(item.waitForExistence(timeout: 5), "no Add Link in the long-press menu")
        item.tap()
        let cancel = app.element("link.cancel")
        XCTAssertTrue(cancel.waitForExistence(timeout: 5), "no link sheet")
        XCTAssertTrue(cancel.isHittable, "Cancel is not reachable")
        XCTAssertTrue(app.element("link.field").exists)
        XCTAssertTrue(app.element("link.page.Next Page").exists, "no page choices")
        XCTAssertFalse(app.element("link.add").isEnabled, "Add enabled with an empty field")
        shot("w11b-link-sheet")
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
    }
}
