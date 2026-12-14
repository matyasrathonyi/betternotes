import XCTest

/// The iPhone companion's documents:
/// `-NibPhoneTitleMenu YES` puts a back chevron and the title in place of the tab strip (the title opens a menu with
/// the open documents, the tab menu's actions and Close); `-NibPhoneNotebookReader YES` opens a notebook as a reader
/// with one Edit button. Each check captures today's screen (no argument) beside the new one, light and dark; run once
/// more with `TEST_RUNNER_NIB_PHONE_ORIENTATION=landscape`. Shots: `build/phone-shots/iphone-<orientation>/companion-*`.
/// iPhone simulator only.
@MainActor
final class PhoneCompanionDocumentUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        try XCTSkipUnless(PhoneRun.isPhone, "an iPhone simulator check")
        XCUIDevice.shared.orientation = PhoneRun.orientation
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    /// Two notebooks open; before and after, light and dark: the top row, then (after) the title menu.
    func testTitleMenuBeforeAndAfter() {
        for light in [true, false] {
            let scheme = light ? "light" : "dark"
            for after in [false, true] {
                launch(light: light, extra: ["-NibPhoneTitleMenu", after ? "YES" : "NO"])
                openNotebook("Biology")
                item("editor.close").tap()
                openNotebook("Math")
                save("companion-title-\(after ? "after" : "before")-\(scheme)")
                guard after else { continue }
                let back = item("editor.close")
                XCTAssertTrue(back.isHittable, "no back chevron")
                XCTAssertGreaterThanOrEqual(min(back.frame.width, back.frame.height), 44, "back is \(back.frame.size)")
                XCTAssertFalse(item("editor.tabSwitcher").isHittable, "the tab switcher still shows")
                let title = item("editor.tabMenu")
                XCTAssertTrue(title.isHittable, "no title button")
                XCTAssertGreaterThanOrEqual(title.frame.height, 44, "title is \(title.frame.size)")
                title.tap()
                XCTAssertTrue(item("editor.tabSwitcher.0").waitForExistence(timeout: 5), "the title menu lists no documents")
                XCTAssertTrue(item("editor.tabClose").exists, "the title menu has no Close")
                // The tab menu's rows follow (in a short landscape menu they may be below the fold).
                if !PhoneRun.isLandscape { XCTAssertTrue(item("tabMenu.rename").exists, "the title menu lost the tab menu's Rename") }
                settle(1)
                save("companion-title-menu-\(scheme)")
                if light {
                    // Switch to the other document from the menu.
                    item("editor.tabSwitcher.0").tap()
                    XCTAssertTrue(waitForTitle("Biology"), "the menu did not switch to Biology")
                    // Close from the menu: the other open document shows; closing that one goes back to the library.
                    item("editor.tabMenu").tap()
                    XCTAssertTrue(item("editor.tabClose").waitForExistence(timeout: 5), "no Close")
                    item("editor.tabClose").tap()
                    XCTAssertTrue(waitForTitle("Math"), "Close did not show the other open document")
                    item("editor.tabMenu").tap()
                    XCTAssertTrue(item("editor.tabClose").waitForExistence(timeout: 5), "no Close")
                    item("editor.tabClose").tap()
                    XCTAssertTrue(item("library.new").waitForExistence(timeout: 15), "closing the last document did not go back to the library")
                }
            }
        }
    }

    /// The reader: no object tools and no undo until Edit; Done goes back. Before and after, light and dark.
    func testNotebookReaderBeforeAndAfter() {
        for light in [true, false] {
            let scheme = light ? "light" : "dark"
            for after in [false, true] {
                launch(light: light, extra: ["-NibPhoneNotebookReader", after ? "YES" : "NO"])
                openNotebook("Math")
                save("companion-reader-\(after ? "after" : "before")-\(scheme)")
                guard after else { continue }
                let edit = item("editor.readerEdit")
                XCTAssertTrue(edit.isHittable, "no Edit button")
                // The row's buttons are 36 pt tall (Share and More beside it); Edit is as tall and at least 44 pt wide.
                XCTAssertGreaterThanOrEqual(edit.frame.width, 44, "Edit is \(edit.frame.size)")
                XCTAssertTrue(app.staticTexts["Read Only"].exists == false, "the reader shows a Read Only title")
                XCTAssertFalse(item("tool.lasso").isHittable, "the lasso shows while reading")
                for id in ["editor.sidebar", "editor.search", "editor.share", "editor.more"] {
                    XCTAssertTrue(item(id).isHittable, "\(id) is gone from the reader")
                }
                edit.tap()
                settle(1)
                XCTAssertTrue(item("tool.lasso").isHittable, "Edit did not bring the tools")
                XCTAssertEqual(edit.label, "Done", "Edit did not turn into Done")
                checkDoneWhole(edit)
                save("companion-reader-editing-\(scheme)")
                edit.tap()
                settle(1)
                XCTAssertFalse(item("tool.lasso").isHittable, "Done did not go back to reading")
            }
        }
    }

    /// A whiteboard opens as a reader too: no tools and no undo until Edit; Done goes back. Before and after, light and
    /// dark.
    func testWhiteboardReaderBeforeAndAfter() {
        for light in [true, false] {
            let scheme = light ? "light" : "dark"
            for after in [false, true] {
                launch(light: light, extra: ["-NibNewWhiteboard", "Reader board", "-NibBoardSample"]
                       + (["-NibPhoneNotebookReader", after ? "YES" : "NO"]), waitFor: "board.canvas")
                settle(2)
                save("companion-board-reader-\(after ? "after" : "before")-\(scheme)")
                let edit = item("editor.readerEdit")
                guard after else {
                    XCTAssertFalse(edit.exists && edit.isHittable, "today's board shows an Edit button")
                    continue
                }
                XCTAssertTrue(edit.isHittable, "no Edit button on the board")
                XCTAssertGreaterThanOrEqual(edit.frame.width, 44, "Edit is \(edit.frame.size)")
                XCTAssertEqual(edit.label, "Edit")
                XCTAssertFalse(app.staticTexts["Read Only"].exists, "the board reader shows a Read Only title")
                XCTAssertFalse(item("editor.undo").isHittable, "undo shows while reading")
                XCTAssertFalse(item("tool.lasso").isHittable, "the lasso shows while reading")
                for id in ["editor.share", "editor.more"] {
                    XCTAssertTrue(item(id).isHittable, "\(id) is gone from the board reader")
                }
                edit.tap()
                settle(1)
                XCTAssertEqual(edit.label, "Done", "Edit did not turn into Done")
                checkDoneWhole(edit)
                XCTAssertTrue(item("tool.lasso").isHittable, "Edit did not bring the tools")
                XCTAssertTrue(item("editor.undo").isHittable, "Edit did not bring undo")
                save("companion-board-reader-editing-\(scheme)")
                edit.tap()
                settle(1)
                XCTAssertFalse(item("tool.lasso").isHittable, "Done did not go back to reading")
            }
        }
    }

    /// "Done" never clipped: the button is as wide as the word in semibold plus its insets (57.7 pt at the default
    /// size, where nothing squeezes it; it lost its "e" at 54.7 and more at 42.7), and Share starts after it.
    private func checkDoneWhole(_ done: XCUIElement) {
        XCTAssertGreaterThanOrEqual(done.frame.width, 57, "Done is clipped: \(done.frame.size)")
        let share = item("editor.share")
        XCTAssertLessThanOrEqual(done.frame.maxX, share.frame.minX + 0.5, "Done \(done.frame) runs into Share \(share.frame)")
        print("DONE \(PhoneRun.isLandscape ? "landscape" : "portrait") \(done.frame) share \(share.frame) window \(app.windows.firstMatch.frame.size)")
    }

    // MARK: Helpers

    private func launch(light: Bool, extra: [String], waitFor: String = "library.new") {
        app?.terminate()
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "companiondoc-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                               "-NibAppearance", light ? "light" : "dark", "-libraryViewMode", "grid",
                               "-librarySort", "modified", "-AppleLocale", "en_US", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
                               "-NibCoaches", "off", "-NibNoInkInput", "YES",
                               "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>", "-editorLassoOptions", "<7b7d>"]
            + extra
        app.launch()
        XCTAssertTrue(item(waitFor).waitForExistence(timeout: 30), "\(waitFor) did not appear")
        settle(1.5)
    }

    private func openNotebook(_ title: String) {
        let cell = item("notebook.\(title)")
        XCTAssertTrue(PhoneRun.reveal(cell, in: app), "no \(title) notebook")
        cell.tap()
        XCTAssertTrue(item("canvas.0").waitForExistence(timeout: 20), "\(title) did not open")
        settle(2)
    }

    private func waitForTitle(_ title: String) -> Bool {
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if item("editor.tabMenu").label.hasPrefix(title) { return true }
            settle(0.3)
        }
        return false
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
        _ = PhoneRun.save(shot, name: name)
    }
}
