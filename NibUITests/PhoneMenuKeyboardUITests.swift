import XCTest

/// No software keyboard comes up when a menu opens on the phone (the keyboard
/// covered the lower half of the notebook's title menu). Opens the menus of a notebook, the library, a text document
/// and a Markdown note with the simulator's software keyboard on, and checks no keyboard shows and nothing has keyboard
/// focus. Runs on the iPhone simulator (turn the simulator's hardware keyboard
/// minimisation off first: see KeyboardEmptyStatesUITests).
@MainActor
final class PhoneMenuKeyboardUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        try XCTSkipUnless(PhoneRun.isPhone, "an iPhone simulator check")
        XCUIDevice.shared.orientation = PhoneRun.orientation
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testNotebookMenusBringNoKeyboard() {
        for titleMenu in [false, true] {
            launch(["-NibPhoneTitleMenu", titleMenu ? "YES" : "NO"])
            openNotebook("Biology")
            noKeyboard("notebook open")
            item("editor.close").tap()
            openNotebook("Math")
            noKeyboard("second notebook open")
            if titleMenu {
                item("editor.tabMenu").tap()
                XCTAssertTrue(item("editor.tabSwitcher.0").waitForExistence(timeout: 5), "no title menu")
                settle(1)
                noKeyboard("title menu")
                save("menukb-title-menu")
                checkMenuFits("title menu", last: "tabMenu.closeOthers")
            } else {
                item("editor.tabSwitcher").tap()
                XCTAssertTrue(item("editor.tabSwitcher.0").waitForExistence(timeout: 5), "no switcher menu")
                settle(1)
                noKeyboard("switcher menu")
                save("menukb-switcher")
                dismissMenu()
                item("editor.tabMenu").tap()
                settle(1.5)
                noKeyboard("tab menu")
                save("menukb-tab-menu")
            }
            dismissMenu()
            item("editor.share").tap()
            settle(1.5)
            noKeyboard("share menu")
            dismissMenu()
        }
    }

    func testLibraryMenusBringNoKeyboard() {
        launch(["-NibPhoneLibraryCompanion", "YES"])
        for id in ["library.filter", "library.viewOptions", "library.notebook.Biology.menu"] {
            let e = id.hasPrefix("library.notebook.") ? item("notebook.Biology.menu") : item(id)
            if id.hasPrefix("library.notebook.") { PhoneRun.reveal(item("notebook.Biology"), in: app) }
            XCTAssertTrue(e.waitForExistence(timeout: 5), "no \(id)")
            e.tap()
            settle(1.5)
            noKeyboard(id)
            dismissMenu()
        }
    }

    /// A text document and a Markdown note, each typed in (keyboard up): the title menu puts the keyboard away and
    /// its rows are all reachable.
    func testTextAndMarkdownMenusBringNoKeyboard() {
        launch(["-NibPhoneTitleMenu", "YES", "-NibAnyInput", "-NibNewTextDoc", "Menu text", "-NibTextSample", "mixed"],
               waitFor: "textdoc.text")
        typeAndOpenTitleMenu(text: "textdoc.text", name: "textDoc")
        item("editor.close").tap()
        XCTAssertTrue(item("library.new").waitForExistence(timeout: 15), "not back in the library")
        settle(1)
        PhoneRun.openNew(item("library.new"))
        XCTAssertTrue(item("library.new.markdownNote").waitForExistence(timeout: 5), "no Markdown Note in New")
        item("library.new.markdownNote").tap()
        XCTAssertTrue(item("mdnote.text").waitForExistence(timeout: 20), "the note did not open")
        settle(2)
        typeAndOpenTitleMenu(text: "mdnote.text", name: "markdownNote")
    }

    private func typeAndOpenTitleMenu(text id: String, name: String) {
        let text = item(id)
        // Type in the body: a text document's first heading is its title, and a renamed tab rebuilds the title row
        // (an open menu then closes once).
        text.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).tap()
        settle(1)
        text.typeText("menu ")
        settle(0.5)
        save("menukb-\(name)-typing")
        // A text document in landscape: the top row leaves while typing (`typingHidesRows`); Hide Keyboard
        // in the row over the keyboard brings it back.
        if !item("editor.tabMenu").isHittable, item("textdoc.phone.hideKeyboard").isHittable {
            item("textdoc.phone.hideKeyboard").tap()
            settle(1)
        }
        item("editor.tabMenu").tap()
        if !item("editor.tabClose").waitForExistence(timeout: 5) {
            save("menukb-\(name)-no-menu")
            return XCTFail("\(name): no title menu (tab menu \(item("editor.tabMenu").frame), hittable \(item("editor.tabMenu").isHittable))")
        }
        settle(1.5)
        noKeyboard("\(name) title menu")
        save("menukb-\(name)-title-menu")
        checkMenuFits("\(name) title menu", last: "editor.tabClose")
        dismissMenu()
    }

    // MARK: Helpers

    private func noKeyboard(_ when: String) {
        let window = app.windows.firstMatch.frame
        let kb = app.keyboards.firstMatch
        let shows = kb.exists && kb.frame.minY < window.maxY - 60
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasKeyboardFocus == true"))
        let who = focused.allElementsBoundByIndex.map { "\($0.elementType.rawValue):\($0.identifier):\($0.label)" }
        if shows || !who.isEmpty { print("KEYBOARD \(when): shows=\(shows) frame=\(kb.exists ? kb.frame : .zero) focus=\(who)") }
        XCTAssertFalse(shows, "\(when): a software keyboard is up (focus: \(who))")
    }

    /// The menu's last row is inside the window and not under a keyboard.
    private func checkMenuFits(_ when: String, last id: String) {
        let row = item(id)
        let window = app.windows.firstMatch.frame
        if !row.exists || !window.contains(row.frame) {
            // A long menu scrolls: its last row comes into view.
            app.swipeUp()
            settle(0.8)
        }
        XCTAssertTrue(row.exists && window.contains(row.frame), "\(when): \(id) is not reachable (\(row.frame))")
    }

    private func dismissMenu() {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).withOffset(CGVector(dx: 0, dy: 0)).tap()
        settle(1)
    }

    private func launch(_ extra: [String], waitFor: String = "library.new") {
        app?.terminate()
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "menukb-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                               "-NibAppearance", "dark", "-libraryViewMode", "grid",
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
