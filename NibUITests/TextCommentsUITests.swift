import XCTest

/// Comments on text documents (TextDocComments.swift): select text, Add, the comment's card shows in the comments
/// column (iPad) or sheet (iPhone), typing at the end of the range does not grow it, reply, resolve (hidden unless Show
/// Resolved Comments is on), reopen, delete. With `TEST_RUNNER_NIB_SHOT_DIR=<folder>` the screenshots go there.
@MainActor
final class TextCommentsUITests: XCTestCase {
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

    private func post(_ text: String, field: String, button: String) {
        let f = app.element(field)
        XCTAssertTrue(f.waitForExistence(timeout: 5), "no \(field)")
        f.typeText(text)
        app.alerts.buttons[button].tap()
        settle()
    }

    /// iPad landscape with the keyboard up: the More panel is squeezed above the keyboard and its last rows (Settings,
    /// Show Resolved Comments) are below its fold. It scrolls, so the switch is a swipe away, as for a person.
    private func reveal(_ element: XCUIElement) {
        guard !element.isHittable else { return }
        app.element("textdoc.more.find").swipeUp(velocity: .slow)
        settle()
        XCTAssertTrue(element.isHittable, "\(element.identifier) cannot be reached in the More panel")
    }

    /// Closes More through its Comments row, which keeps the comments column (iPad) or opens the sheet (iPhone). A tap
    /// in the text does not close it: the text is a passthrough view of the popover.
    private func closeMore() {
        let row = app.element("textdoc.more.comments")
        // Not on the switch: a swipe that starts on it flips it.
        if !row.isHittable { app.element("textdoc.more.versions").swipeDown(velocity: .slow); settle() }
        row.tap()
        settle()
    }

    /// The sample document has "organelles" in its first paragraph.
    func testCommentThreadLifecycle() {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "light", "-NibNewTextDoc", "Comment Doc",
                                "-NibTextPanel", "select:organelles"] + TextMode.args
        app.launch()
        let textView = app.element("textdoc.text")
        XCTAssertTrue(textView.waitForExistence(timeout: 30), "text document did not open")
        settle(1.5)
        let prefix = isPhone ? "phone" : "ipad"

        // Open the panel: the tool row's Comments on the iPad, More > Comments on the phone (a sheet).
        if isPhone {
            app.buttons.matching(identifier: "more").firstMatch.tap()
            let row = app.element("textdoc.more.comments")
            XCTAssertTrue(row.waitForExistence(timeout: 5), "no Comments in More")
            row.tap()
        } else {
            app.element("textdoc.commentsButton").tap()
        }
        let add = app.element("textdoc.comments.add")
        XCTAssertTrue(add.waitForExistence(timeout: 5), "the comments panel did not open")
        settle()
        save("\(prefix)-comments-empty")
        XCTAssertTrue(add.isEnabled, "Add is off with text selected")
        add.tap()
        post("Spell this out", field: "textdoc.comment.field", button: "Comment")
        let card = app.element("textdoc.comment.card")
        XCTAssertTrue(card.waitForExistence(timeout: 5), "no comment card")
        XCTAssertEqual(app.element("textdoc.comment.text").label, "Spell this out")
        XCTAssertEqual(app.element("textdoc.comment.quote").label, "\u{201C}organelles\u{201D}")
        save("\(prefix)-comment-added")

        // Typing right after the range does not grow it (the caret is at its end after posting).
        if !isPhone {
            textView.typeText(" xyz")
            settle(1.2)
            XCTAssertEqual(app.element("textdoc.comment.quote").label, "\u{201C}organelles\u{201D}", "typing at the end grew the comment")
        }

        app.element("textdoc.comment.reply").tap()
        post("Done", field: "textdoc.comment.replyField", button: "Reply")
        XCTAssertEqual(app.element("textdoc.comment.replyText").label, "Done")
        save("\(prefix)-comment-reply")

        app.element("textdoc.comment.resolve").tap()
        settle()
        XCTAssertFalse(app.element("textdoc.comment.card").exists, "a resolved comment still shows")
        save("\(prefix)-comment-resolved-hidden")

        // Show Resolved Comments (More) brings it back, greyed, with Reopen.
        if isPhone { app.swipeDown(velocity: .fast); settle() }
        app.buttons.matching(identifier: "more").firstMatch.tap()
        let show = app.switches["view_resolved_comment_threads"]
        XCTAssertTrue(show.waitForExistence(timeout: 5), "no Show Resolved Comments")
        settle()
        save("\(prefix)-more-open")
        reveal(show)
        save("\(prefix)-more-scrolled")
        show.tap()
        settle()
        closeMore()
        XCTAssertTrue(app.element("textdoc.comment.reopen").waitForExistence(timeout: 5), "no resolved card with Show Resolved on")
        save("\(prefix)-comment-resolved-shown")
        app.element("textdoc.comment.reopen").tap()
        settle()
        XCTAssertTrue(app.element("textdoc.comment.resolve").exists, "Reopen did not reopen")

        app.element("textdoc.comment.delete").tap()
        let delete = app.alerts.buttons["Delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 5), "no delete confirmation")
        delete.tap()
        settle()
        XCTAssertFalse(app.element("textdoc.comment.card").exists, "the deleted comment still shows")
        // Leave the shared setting as it was.
        if isPhone { app.swipeDown(velocity: .fast); settle() }
        app.buttons.matching(identifier: "more").firstMatch.tap()
        let again = app.switches["view_resolved_comment_threads"]
        if again.waitForExistence(timeout: 5) {
            settle()
            reveal(again)
            again.tap()
        }
    }
}
