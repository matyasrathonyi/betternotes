import XCTest

/// The text doc's table after the sidebar opens, the slash menu with the keyboard up, the study set
/// card editor above the keyboard, the dark card menu and the Create Card sheet's labels. Keyboard states use `-NibSimulatedKeyboard`: the
/// simulator has a hardware keyboard connected, so the on-screen keyboard does not come up.
@MainActor
final class TextAndCardEditorLayoutUITests: XCTestCase {
    var app: XCUIApplication!
    /// 11 inch landscape: the keyboard's top at y 446 of 834.
    private let keyboard = "388"

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    private func launch(_ extra: [String]) {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "dark", "-editorPreferences", "<7b7d>",
                                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryS"] + extra
            // Scene shots: pageless documents.
            + ["-NibTextPageView", "NO"]
        app.launch()
    }

    /// The table keeps its place when the sidebar narrows the text view (it was drawn over the
    /// toggles, 96 pt higher).
    func testTableStaysPutWhenSidebarOpens() {
        launch(["-NibHideSoftwareKeyboard", "-NibNewTextDoc", "Table Doc"])
        let table = app.element("textdoc.table")
        XCTAssertTrue(table.waitForExistence(timeout: 25))
        Thread.sleep(forTimeInterval: 1.5)
        let before = table.frame
        app.element("nexus-content").tap()
        XCTAssertTrue(app.element("textdoc.sidebar").waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1.0)
        let after = table.frame
        XCTAssertEqual(after.minY, before.minY, accuracy: 2, "table moved from \(before) to \(after)")
        XCTAssertEqual(after.height, before.height, accuracy: 2)
    }

    /// With the keyboard up the menu opens under the caret, never over the tool row, and ends above
    /// the keyboard.
    func testSlashMenuStaysBelowCaretWithKeyboard() {
        for doc in [["-NibNewTextDoc", "Slash Empty", "-NibEmptyTextDoc"], ["-NibNewTextDoc", "Slash Long"]] {
            launch(["-NibSimulatedKeyboard", keyboard] + doc + ["-NibTextPanel", "slash"])
            let menu = app.element("textdoc.slashMenu")
            XCTAssertTrue(menu.waitForExistence(timeout: 25), "no slash menu for \(doc)")
            Thread.sleep(forTimeInterval: 1.0)
            let panel = app.element("debug.simulatedKeyboard")
            XCTAssertTrue(panel.exists, "no simulated keyboard")
            let toolRowBottom = app.element("nexus-text").frame.maxY
            let note = app.element("textdoc.debug").label
            XCTAssertGreaterThan(menu.frame.minY, toolRowBottom + 4, "menu over the tool row: \(menu.frame), \(note)")
            XCTAssertLessThanOrEqual(menu.frame.maxY, panel.frame.minY + 2, "menu under the keyboard: \(menu.frame), \(note)")
            if let caretY = Self.number("caretY", in: note) {
                XCTAssertGreaterThanOrEqual(menu.frame.minY, caretY, "menu above the caret: \(menu.frame), \(note)")
            } else {
                XCTFail("no placement note: \(note)")
            }
            XCTAssertGreaterThanOrEqual(menu.frame.height, 120, "menu too short: \(menu.frame)")
            app.terminate()
        }
    }

    /// Typing on a card side keeps the card at its full size (shrinking it to fit
    /// above the keyboard shrank the text to about 8 pt); the sheet scrolls so the lines being typed
    /// stay above the keyboard instead.
    func testCardEditorFitsAboveKeyboard() {
        launch(["-NibSimulatedKeyboard", keyboard, "-NibStudySet", "Spanish Verbs", "-NibStudyPanel", "front"])
        let card = app.element("cardEditor.card")
        XCTAssertTrue(card.waitForExistence(timeout: 25))
        Thread.sleep(forTimeInterval: 2.0)
        let panel = app.element("debug.simulatedKeyboard")
        XCTAssertTrue(panel.exists, "no simulated keyboard")
        XCTAssertGreaterThanOrEqual(card.frame.height, 400, "the card shrank with the keyboard up: \(card.frame)")
        let text = app.element("cardEditor.text")
        XCTAssertLessThanOrEqual(text.frame.minY + 60, panel.frame.minY, "the first lines are under the keyboard: \(text.frame)")
    }

    /// The card menu is the dark popover with every row.
    func testCardMenuIsDarkPopover() {
        launch(["-NibStudySet", "Spanish Verbs"])
        let more = app.element("studyset.card.0.more")
        XCTAssertTrue(more.waitForExistence(timeout: 25))
        more.tap()
        for id in ["addAbove", "addBelow", "duplicate", "delete"] {
            XCTAssertTrue(app.element("studyset.cardMenu.\(id)").waitForExistence(timeout: 5), "no \(id) row")
        }
        app.element("studyset.cardMenu.addBelow").tap()
        XCTAssertTrue(app.element("studyset.cardMenu.addBelow").waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["8 Cards"].waitForExistence(timeout: 5), "Add Card Below added no card")
    }

    private static func number(_ key: String, in note: String) -> CGFloat? {
        guard let r = note.range(of: "\(key)=") else { return nil }
        let digits = note[r.upperBound...].prefix { $0.isNumber || $0 == "-" }
        return Double(digits).map { CGFloat($0) }
    }
}
