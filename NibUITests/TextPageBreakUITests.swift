import XCTest

/// Page breaks: Cmd-Return and the slash menu's Page Break end the page in the page view; the text after the break
/// opens the next sheet. Screenshots go to `NIB_SHOT_DIR` when set.
@MainActor
final class TextPageBreakUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    private func save(_ name: String, text: String? = nil) {
        let shot = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: shot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"].map({ URL(filePath: $0, directoryHint: .isDirectory) })
        else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: dir.appending(path: "\(name).png"))
        if let text { try? Data(text.utf8).write(to: dir.appending(path: "\(name).txt")) }
    }

    private func waitForReport(containing s: String, timeout: TimeInterval = 20) -> String {
        let check = app.element("textdoc.pagecheck")
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if check.exists, check.label.contains(s) { return check.label }
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        }
        return check.exists ? check.label : ""
    }

    func testBreakLineInDarkPageless() {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "dark", "-NibNewTextDoc", "Breaks", "-NibEmptyTextDoc",
                                "-NibTextPageView", "NO"]
        app.launch()
        let text = app.element("textdoc.text")
        XCTAssertTrue(text.waitForExistence(timeout: 30))
        sleep(1)
        text.typeText("Breaks\nBefore")
        app.typeKey("\n", modifierFlags: .command)
        text.typeText("After")
        XCTAssertTrue(app.element("textdoc.pageBreak").waitForExistence(timeout: 5), "no page break line")
        sleep(1)
        save("break-dark-pageless")
    }

    func testCommandReturnAndSlashMenuBreakThePage() {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "light", "-NibNewTextDoc", "Breaks", "-NibEmptyTextDoc",
                                "-NibTextPageView", "YES", "-NibTextPageOverlay", "NO"]
        app.launch()
        let text = app.element("textdoc.text")
        XCTAssertTrue(text.waitForExistence(timeout: 30))
        sleep(1)
        text.typeText("Breaks\nFirst page")
        // Cmd-Return in the middle of a line: the rest of it moves to the next page.
        text.typeText(" and second")
        for _ in 0..<" and second".count { app.typeKey(XCUIKeyboardKey.leftArrow.rawValue, modifierFlags: []) }
        // "\n", not "\r": XCUITest types "\r" as text, which drops the modifier; "\n" is a Return key press.
        app.typeKey("\n", modifierFlags: .command)
        // The caret is on the new page: typing goes to the second half, not into the break.
        text.typeText("Typed ")
        let two = waitForReport(containing: "pages 2/2")
        XCTAssertTrue(two.contains("pages 2/2"), two)
        XCTAssertTrue(two.contains("pageMismatch 0"), two)
        XCTAssertTrue(app.element("textdoc.pageBreak").exists, "no page break line")
        save("break-cmd-return", text: two)

        // Undo takes the typing and then the whole break back; redo puts the break back.
        app.element("editor.undo").tap()
        app.element("editor.undo").tap()
        let one = waitForReport(containing: "pages 1/1")
        XCTAssertTrue(one.contains("pages 1/1"), one)
        XCTAssertFalse(app.element("textdoc.pageBreak").exists, "undo left the break")
        app.element("editor.redo").tap()
        let again = waitForReport(containing: "pages 2/2")
        XCTAssertTrue(again.contains("pages 2/2"), again)

        // The slash menu's Page Break at the end of the text.
        app.typeKey(XCUIKeyboardKey.downArrow.rawValue, modifierFlags: .command)
        text.typeText("\n/")
        let row = app.staticTexts["Page Break"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "the slash menu has no Page Break")
        row.tap()
        text.typeText("Third page")
        let three = waitForReport(containing: "pages 3/3")
        XCTAssertTrue(three.contains("pages 3/3"), three)
        XCTAssertTrue(three.contains("pageMismatch 0"), three)
        sleep(1)
        save("break-slash-menu", text: three)

    }
}
