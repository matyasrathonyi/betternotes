import XCTest

/// Suggested edits (TextDocSuggestions.swift): in Suggesting mode typed text is kept as an insertion and deleted text as
/// a struck deletion, both listed in the comments panel; Accept and Reject one, Accept All; Viewing is read only. With
/// `TEST_RUNNER_NIB_SHOT_DIR=<folder>` the screenshots go there.
@MainActor
final class TextSuggestionsUITests: XCTestCase {
    var app: XCUIApplication!
    private var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = isPhone ? .portrait : .landscapeLeft
    }

    override func tearDown() async throws { app?.terminate() }

    private func save(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: shot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"].map({ URL(filePath: $0, directoryHint: .isDirectory) }) else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: dir.appending(path: "\(name).png"))
    }

    private func settle(_ s: TimeInterval = 0.8) { Thread.sleep(forTimeInterval: s) }
    private var text: String { app.element("textdoc.text").value as? String ?? "" }

    private func setMode(_ title: String) {
        if isPhone {
            app.buttons.matching(identifier: "more").firstMatch.tap()
            let row = app.element("textdoc.more.mode")
            XCTAssertTrue(row.waitForExistence(timeout: 5), "no Mode in More")
            row.tap()
            let b = app.sheets.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
            XCTAssertTrue(b.waitForExistence(timeout: 5), "no \(title) in the mode sheet")
            b.tap()
        } else {
            app.element("textdoc.modeButton").tap()
            let b = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
            XCTAssertTrue(b.waitForExistence(timeout: 5), "no \(title) in the mode menu")
            b.tap()
        }
        settle()
    }

    private func openPanel() {
        if isPhone {
            app.buttons.matching(identifier: "more").firstMatch.tap()
            app.element("textdoc.more.comments").tap()
        } else if !app.element("textdoc.comments").exists {
            app.element("textdoc.commentsButton").tap()
        }
        settle()
    }

    /// The sample document has "organelles" in its first paragraph.
    func testSuggestAcceptRejectAndView() {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "light", "-NibNewTextDoc", "Suggest Doc",
                                "-NibTextPanel", "select:organelles"] + TextMode.args
        app.launch()
        let textView = app.element("textdoc.text")
        XCTAssertTrue(textView.waitForExistence(timeout: 30), "text document did not open")
        settle(1.5)
        let prefix = isPhone ? "phone" : "ipad"
        let before = text

        setMode("Suggesting")
        // Typing over the selected word: the word is struck, the new one inserted after it; nothing is removed.
        app.element("textdoc.text").typeText("cells")
        settle(1.2)
        XCTAssertTrue(text.contains("organellescells"), "the struck word or the insertion is missing: \(text)")
        openPanel()
        let cards = app.descendants(matching: .any).matching(identifier: "textdoc.suggestion.card")
        XCTAssertEqual(cards.count, 2, "expected a deletion and an insertion card")
        save("\(prefix)-suggest-cards")

        // Reject the insertion: its text goes; accept the deletion: the word goes.
        let rejects = app.buttons.matching(identifier: "textdoc.suggestion.reject")
        let texts = app.descendants(matching: .any).matching(identifier: "textdoc.suggestion.text")
        let insertIndex = (0..<texts.count).first { texts.element(boundBy: $0).label.hasPrefix("Add") } ?? 1
        rejects.element(boundBy: insertIndex).tap()
        settle()
        XCTAssertFalse(text.contains("cells."), "the rejected insertion is still there: \(text)")
        XCTAssertTrue(text.contains("organelles"), "rejecting the insertion touched the deletion: \(text)")
        app.element("textdoc.suggestions.acceptAll").tap()
        settle()
        XCTAssertFalse(text.contains("organelles."), "the accepted deletion is still there: \(text)")
        XCTAssertEqual(cards.count, 0, "cards left after Accept All")
        let expected = before.range(of: "organelles").map { before.replacingCharacters(in: $0, with: "") } ?? before
        XCTAssertEqual(text, expected, "text changed beyond the accepted deletion")
        save("\(prefix)-suggest-accepted")

        // Viewing: read only.
        if isPhone { app.swipeDown(velocity: .fast); settle() }
        setMode("Viewing")
        let viewing = text
        textView.tap()
        settle()
        // Read only: a tap gives no caret, so nothing can be typed (the text view is not editable).
        XCTAssertFalse(textView.hasFocusForTyping, "the text takes typing in Viewing")
        XCTAssertEqual(text, viewing)
        save("\(prefix)-viewing")
    }
}

private extension XCUIElement {
    /// Whether this element has the keyboard focus (an editable text view after a tap).
    var hasFocusForTyping: Bool { (value(forKey: "hasKeyboardFocus") as? Bool) ?? false }
}
