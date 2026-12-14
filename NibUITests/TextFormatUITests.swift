import XCTest

/// Text document formatting (TextFormatting.swift): the format bar sets alignment, font size and line spacing, the
/// keyboard shortcuts work, the result survives a relaunch (it was saved), and the formatting sample shows in pageless
/// and page view with the paginator's check. With `NIB_SHOT_DIR=<folder>` the screenshots and the check report are
/// written there.
@MainActor
final class TextFormatUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    private var shotDirectory: URL? {
        ProcessInfo.processInfo.environment["NIB_SHOT_DIR"].map { URL(filePath: $0, directoryHint: .isDirectory) }
    }

    private func save(_ name: String, text: String? = nil) {
        let shot = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: shot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = shotDirectory else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: dir.appending(path: "\(name).png"))
        if let text { try? Data(text.utf8).write(to: dir.appending(path: "\(name).txt")) }
    }

    private func isSelected(_ id: String) -> Bool { app.element(id).isSelected }


    /// Alignment end to end: the bar and the shortcuts change it, the size stepper and the spacing menu work, and
    /// after a relaunch the paragraph still shows what was set.
    func testFormatBarSetsAndKeepsParagraphAndCharacterFormatting() {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "light", "-NibNewTextDoc", "Format check", "-NibEmptyTextDoc",
                                // Pageless: the caret taps below are at the pageless column's line positions.
                                "-NibTextPageView", "NO"]
        app.launch()
        let body = app.element("textdoc.text")
        XCTAssertTrue(body.waitForExistence(timeout: 30), "text document did not open")
        body.tap()
        body.typeText("Format check\nA paragraph that will be centred and set larger.")
        let bar = app.element("textdoc.formatbar")
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "no format bar")
        XCTAssertTrue(isSelected("textdoc.align.left"), "a new paragraph is left-aligned")

        app.element("textdoc.align.center").tap()
        XCTAssertTrue(isSelected("textdoc.align.center"), "centre did not take")
        XCTAssertFalse(isSelected("textdoc.align.left"))
        // Undo and redo take the format back and forth, through the editor's own buttons. Not Cmd-Z: while the
        // simulator shows the full on-screen keyboard (a simulator that has not seen a hardware keyboard), UIKit drops
        // a hardware Cmd-Z, and the test failed whenever the simulator was in that state (on an M1: 3 of 3
        // Cmd-Z presses right after typing did nothing, with or without the format bar; Nib's own shortcuts arrived).
        app.element("editor.undo").tap()
        let undone = app.element("textdoc.align.left").waitForSelected()
        if !undone { save("bar-undo-failure") }
        XCTAssertTrue(undone, "undo did not take centre back")
        app.element("editor.redo").tap()
        XCTAssertTrue(app.element("textdoc.align.center").waitForSelected(), "redo did not centre again")

        // Keyboard shortcuts.
        app.typeKey("r", modifierFlags: [.command, .shift])
        XCTAssertTrue(isSelected("textdoc.align.right"), "Cmd-Shift-R did not right-align")
        app.typeKey("j", modifierFlags: [.command, .shift])
        XCTAssertTrue(isSelected("textdoc.align.justified"), "Cmd-Shift-J did not justify")
        app.typeKey("e", modifierFlags: [.command, .shift])
        XCTAssertTrue(isSelected("textdoc.align.center"), "Cmd-Shift-E did not centre")

        // Size: select everything and step up twice, then once by shortcut. The bar shows the selection's start, the
        // 37 pt title (40 after); the paragraph goes from 17 to 20, checked after the relaunch.
        let size = app.element("textdoc.size")
        XCTAssertEqual(size.label, "Font Size")
        XCTAssertEqual(size.value as? String, "17")
        app.typeKey("a", modifierFlags: .command)
        app.element("textdoc.size.up").tap()
        app.element("textdoc.size.up").tap()
        app.typeKey(".", modifierFlags: [.command, .shift])
        XCTAssertEqual(app.element("textdoc.size").value as? String, "40")

        // Line spacing: Double from the spacing menu.
        app.element("textdoc.spacing").tap()
        let double = app.buttons["Double"]
        XCTAssertTrue(double.waitForExistence(timeout: 5), "spacing menu did not open")
        save("bar-spacing-menu")
        double.tap()
        save("bar-after-edits")

        // Saved: relaunch into the same document and put the caret in the paragraph.
        sleep(3)
        app.terminate()
        app.launch()
        XCTAssertTrue(app.element("textdoc.text").waitForExistence(timeout: 30), "document did not reopen")
        let reopened = app.element("textdoc.text")
        // The caret at the end of the paragraph line (portrait 11 inch: the line's centre is 335 pt from the top).
        sleep(2)
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 600, dy: 335)).tap()
        app.typeKey(XCUIKeyboardKey.downArrow.rawValue, modifierFlags: .command)
        save("bar-after-relaunch-caret")
        XCTAssertTrue(app.element("textdoc.formatbar").waitForExistence(timeout: 5))
        let kept = expectation(for: NSPredicate(format: "isSelected == true"), evaluatedWith: app.element("textdoc.align.center"))
        wait(for: [kept], timeout: 10)
        XCTAssertEqual(app.element("textdoc.size").value as? String, "20", "the paragraph's size was not kept")
        app.element("textdoc.spacing").tap()
        XCTAssertTrue(app.buttons["Double"].waitForExistence(timeout: 5))
        save("bar-after-relaunch")
        XCTAssertTrue(app.buttons["Double"].isSelected || (app.buttons["Double"].value as? String) == "1",
                      "line spacing Double was not kept")
        app.buttons["Double"].tap()
        // Copying formatted text and pasting it keeps the editor alive (the attributes are archived on copy).
        app.typeKey("a", modifierFlags: .command)
        app.typeKey("c", modifierFlags: .command)
        app.typeKey(XCUIKeyboardKey.rightArrow.rawValue, modifierFlags: [])
        app.typeKey("v", modifierFlags: .command)
        sleep(1)
        XCTAssertEqual(app.state, .runningForeground, "the app quit after copy and paste")
        XCTAssertTrue(app.element("textdoc.text").exists)
    }

    /// Opens the formatting sample, pageless or in page view, and saves the screens (and the page check's report).
    private func openSample(pageView: Bool, pages: [Int]) -> String {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "light", "-NibNewTextDoc", "Formatting sample",
                                "-NibTextSample", "formatting"]
        if pageView {
            app.launchArguments += ["-NibTextPageView", "YES", "-NibTextPageOverlay", "YES",
                                    "-NibTextShotPages", pages.map(String.init).joined(separator: ",")]
        } else {
            app.launchArguments += ["-NibTextPageView", "NO"]
        }
        app.launch()
        XCTAssertTrue(app.element("textdoc.text").waitForExistence(timeout: 30), "text document did not open")
        guard pageView else { return "" }
        let check = app.element("textdoc.pagecheck")
        XCTAssertTrue(check.waitForExistence(timeout: 60), "the page view never applied its pages")
        return check.label
    }

    func testFormattingSampleInPageView() {
        let pages = [1, 2, 3]
        let report = openSample(pageView: true, pages: pages)
        print("NIB-PAGECHECK formatting: \(report)")
        XCTAssertTrue(report.contains("pages "), report)
        for p in pages {
            let shown = expectation(for: NSPredicate(format: "label == %@", "page \(p)"), evaluatedWith: app.element("textdoc.pageshot"))
            wait(for: [shown], timeout: 40)
            save("formatting-pageview-page\(p)", text: p == pages.first ? report : nil)
        }
    }

    /// The bar and its menus in dark mode and at the largest text size, on the formatting sample.
    func testFormatBarShots() {
        for (appearance, extra) in [("dark", [String]()), ("light", ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])] {
            app = XCUIApplication.freshLibrary()
            app.launchArguments += ["-NibAnyInput", "-NibAppearance", appearance, "-NibNewTextDoc", "Bar shots",
                                    "-NibTextSample", "formatting"] + extra + TextMode.args
            app.launch()
            let body = app.element("textdoc.text")
            XCTAssertTrue(body.waitForExistence(timeout: 30))
            body.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: 260)).tap()
            let name = extra.isEmpty ? appearance : "largest-text"
            save("bar-\(name)")
            app.element("textdoc.font").tap()
            XCTAssertTrue(app.buttons["Georgia"].waitForExistence(timeout: 5), "font menu did not open")
            save("bar-font-menu-\(name)")
            app.buttons["Georgia"].tap()
            app.element("textdoc.spacing").tap()
            XCTAssertTrue(app.buttons["Double"].waitForExistence(timeout: 5))
            save("bar-spacing-menu-\(name)")
            app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
            app.terminate()
        }
    }

    func testFormattingSamplePageless() {
        _ = openSample(pageView: false, pages: [])
        sleep(2)
        save("formatting-pageless-1")
        let body = app.element("textdoc.text")
        body.swipeUp(velocity: .slow)
        sleep(1)
        save("formatting-pageless-2")
        body.swipeUp(velocity: .slow)
        sleep(1)
        save("formatting-pageless-3")
        XCTAssertTrue(body.exists)
    }
}

private extension XCUIElement {
    func waitForSelected(_ timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if isSelected { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return isSelected
    }
}
