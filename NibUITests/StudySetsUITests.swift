import XCTest

/// Study sets end to end on the simulator: + New > Study Set makes and opens a set; Add Card with
/// typed front and back; a study session through flip, both answers and the finish screen.
@MainActor
final class StudySetsUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    private func launch(_ extra: [String]) {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "dark",
                                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryS"] + extra
        app.launch()
    }

    private func shot(_ name: String, settle: UInt32 = 1) {
        sleep(settle)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"].map({ URL(filePath: $0, directoryHint: .isDirectory) }) else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appending(path: "\(name).png"))
    }

    /// Screens for a visual check (no assertions beyond opening): the editor, the card editor, study states.
    func testScreens() {
        launch(["-NibStudySet", "Spanish Verbs"])
        XCTAssertTrue(app.element("studyset.study").waitForExistence(timeout: 20))
        shot("01-editor", settle: 2)
        // The List is lazy: card 3 is created once it scrolls near the screen.
        let third = app.element("studyset.card.2.back")
        for _ in 0..<4 where !third.exists { app.element("studyset.card.0").swipeUp() }
        third.tap()
        XCTAssertTrue(app.element("cardEditor.card").waitForExistence(timeout: 5))
        shot("02-side-editor", settle: 2)
        app.element("cardEditor.side").buttons["Front"].tap()
        shot("03-side-editor-front-ink", settle: 2)
        app.element("cardEditor.cancel").tap()
        // The List is lazy: tapping card 3 scrolled the header away, so Study comes from the tool row.
        XCTAssertTrue(app.element("studyset.card.2").waitForExistence(timeout: 5))
        app.element("studyset.tool.study").tap()
        XCTAssertTrue(app.element("study.card").waitForExistence(timeout: 5))
        shot("04-study-front")
        app.element("study.card").tap()
        shot("05-study-flipped")
    }

    func testNewPanelCreatesStudySet() {
        launch([])
        let new = app.element("library.new")
        XCTAssertTrue(new.waitForExistence(timeout: 20))
        new.tap()
        let row = app.buttons["Study Set"]
        shot("00-new-panel")
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.isEnabled, "Study Set is live")
        row.tap()
        XCTAssertTrue(app.element("studyset.title").waitForExistence(timeout: 15), "the new set opens in a tab")
        XCTAssertEqual(app.element("studyset.title").label, "Untitled Study Set")
        XCTAssertTrue(app.element("studyset.addCard").exists)
    }

    func testAddCardWithTypedSides() {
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
        app.element("cardEditor.side").buttons["Back"].tap()
        app.element("cardEditor.mode").buttons["Type"].tap()
        app.element("cardEditor.text").tap()
        app.element("cardEditor.text").typeText("hello")
        app.element("cardEditor.done").tap()
        XCTAssertTrue(app.element("studyset.card.0").waitForExistence(timeout: 5))
        XCTAssertEqual(app.element("studyset.count").label, "1 Card")
        XCTAssertEqual(app.element("studyset.card.0.front").label, "hola")
        XCTAssertEqual(app.element("studyset.card.0.back").label, "hello")
    }

    /// X on a new card's editor adds nothing to the set.
    func testCancelNewCardAddsNothing() {
        launch(["-NibStudySet", "Typed", "-NibStudySetEmpty"])
        let add = app.element("studyset.addCard")
        XCTAssertTrue(add.waitForExistence(timeout: 20))
        add.tap()
        let cancel = app.element("cardEditor.cancel")
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        cancel.tap()
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        sleep(1)
        XCTAssertFalse(app.element("studyset.card.0").exists, "cancelling the new card still added it")
    }

    func testStudySessionToFinish() {
        launch(["-NibStudySet", "Spanish Verbs"])
        let study = app.element("studyset.practice")
        XCTAssertTrue(study.waitForExistence(timeout: 20))
        study.tap()
        let card = app.element("study.card")
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        // The first card: Still Learning, so it comes back at the end.
        card.tap()
        let still = app.element("study.stillLearning")
        XCTAssertTrue(still.waitForExistence(timeout: 3))
        still.tap()
        // Every card until the finish screen.
        for _ in 0..<20 {
            if app.element("study.finished").exists { break }
            app.element("study.card").tap()
            let knew = app.element("study.knewIt")
            XCTAssertTrue(knew.waitForExistence(timeout: 3))
            knew.tap()
        }
        XCTAssertTrue(app.element("study.finished").waitForExistence(timeout: 3))
        shot("06-finish")
        XCTAssertTrue(app.element("study.nextReview").exists)
        app.element("study.done").tap()
        // Back in the set: progress shows answers (no card is Not Studied any more).
        XCTAssertTrue(app.element("studyset.progress").waitForExistence(timeout: 5))
        XCTAssertTrue(app.element("studyset.progress").label.contains("Not Studied 0"), app.element("studyset.progress").label)
    }
}
