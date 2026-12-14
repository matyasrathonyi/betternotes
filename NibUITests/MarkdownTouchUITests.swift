import XCTest

/// Markdown by touch: the row over the
/// on-screen keyboard in a Markdown note on the iPhone and the iPad, its commands typing Markdown into the file's
/// bytes; Find from the tool row; Format in the edit menu; Return continuing a list typed on the on-screen keyboard.
/// On an iPad simulator with a hardware keyboard connected there is no on-screen keyboard, and the row must not show.
/// Runs on the iPhone and the iPad simulators. Shots:
/// `build/md-touch-shots/<iphone|ipad>/`.
@MainActor
final class MarkdownTouchUITests: XCTestCase {
    var app: XCUIApplication!
    var root: URL!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = PhoneRun.orientation
        root = URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
            .appending(path: "mdtouch-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    override func tearDown() async throws {
        app?.terminate()
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private var documents: URL { root.appending(path: "Documents", directoryHint: .isDirectory) }

    func testFormattingRowFindAndEditMenu() throws {
        let source = "Hello world\nsecond line\n"
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try Data(source.utf8).write(to: documents.appending(path: "Touch.md"))
        app = XCUIApplication()
        app.launchArguments = PhoneRun.arguments(["-NibStorageRoot", root.path, "-libraryViewMode", "grid",
                                                  "-librarySort", "modified", "-NibAnyInput", "-NibAppearance", "light",
                                                  "-NibCoaches", "off", "-AppleLocale", "en_US", "-AppleLanguages", "(en)",
                                                  "-NibMarkdownCaret", "5"]
                                                 // The iPad simulator has a hardware keyboard connected (a setting
                                                 // other tests rely on): a stand-in on-screen keyboard
                                                 // (DebugKeyboard.swift). The iPhone's own keyboard shows.
                                                 + (PhoneRun.isPhone ? [] : ["-NibSimulatedKeyboard", "390"]))
        app.launch()
        let tile = item("notebook.Touch")
        XCTAssertTrue(PhoneRun.reveal(tile, in: app), "the library did not show Touch")
        tile.tap()
        let text = item("mdnote.text")
        XCTAssertTrue(text.waitForExistence(timeout: 20), "the note did not open")
        waitUntil("the note did not load") { (text.value as? String) == source }
        settle(1.5)
        let stand = item("debug.simulatedKeyboard")
        let keyboard = stand.exists ? stand : app.keyboards.firstMatch
        let onScreen = keyboard.exists && keyboard.frame.height > 150
        let row = item("mdnote.phoneRow")
        shot("01-opened")
        print("MDTOUCH \(PhoneRun.isPhone ? "iphone" : "ipad"): on-screen keyboard \(onScreen) \(onScreen ? keyboard.frame : .zero), row \(row.exists) \(row.exists ? row.frame : .zero)")
        guard onScreen || PhoneRun.isPhone else {
            // A hardware keyboard: the iPad note is as before, no row.
            XCTAssertFalse(row.exists && row.isHittable, "the row shows with a hardware keyboard")
            findChecks(text)
            return
        }
        XCTAssertTrue(row.waitForExistence(timeout: 5) && row.isHittable, "no row over the keyboard")
        if onScreen {
            XCTAssertLessThanOrEqual(row.frame.maxY, keyboard.frame.minY + 0.5, "the row \(row.frame) is under the keyboard \(keyboard.frame)")
        }

        // Attach (Insert Picture or File) is in the row of the first note opened.
        let attach = item("mdnote.phone.attach")
        XCTAssertTrue(attach.exists && attach.frame.width > 0, "no Attach in the row")
        // Bold wraps the word at the caret; Undo takes it back.
        tapInRow("bold")
        expectFile("**Hello** world\nsecond line\n", "Bold")
        shot("02-bold")
        tapInRow("undo")
        expectFile(source, "Undo after Bold")
        // Heading from its menu, then Quote on and off.
        tapInRow("heading")
        let h2 = menuItem("Heading 2")
        XCTAssertTrue(h2.waitForExistence(timeout: 3), "the Heading menu has no Heading 2")
        shot("03-heading-menu")
        h2.tap()
        expectFile("## Hello world\nsecond line\n", "Heading 2")
        XCTAssertTrue(item("mdnote.phone.heading").isSelected, "Heading is not shown selected on a heading")
        tapInRow("quote")
        expectFile("> ## Hello world\nsecond line\n", "Quote on")
        shot("04-quote")
        tapInRow("quote")
        expectFile("## Hello world\nsecond line\n", "Quote off")
        tapInRow("heading")
        let none = menuItem("No Heading")
        XCTAssertTrue(none.waitForExistence(timeout: 3), "the Heading menu has no No Heading")
        none.tap()
        expectFile(source, "No Heading")
        // A list, a check box, inline code, an internal link.
        tapInRow("bulletList")
        expectFile("- Hello world\nsecond line\n", "Bullet List")
        tapInRow("task")
        expectFile("- [ ] Hello world\nsecond line\n", "Check Box")
        tapInRow("code")
        waitUntil("Code typed no backticks: \(bytes()?.debugDescription ?? "")") { self.bytes()?.contains("`") == true }
        tapInRow("undo")
        expectFile("- [ ] Hello world\nsecond line\n", "Undo after Code")
        tapInRow("wikilink")
        waitUntil("Internal Link typed no brackets: \(bytes()?.debugDescription ?? "")") { self.bytes()?.contains("[[]]") == true }
        shot("05-wikilink")
        tapInRow("undo")
        expectFile("- [ ] Hello world\nsecond line\n", "Undo after Internal Link")
        // Return at the item's end, typed on the on-screen keyboard: a new box.
        if onScreen, !stand.exists {
            text.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0)).withOffset(CGVector(dx: 0, dy: firstLineY)).tap()
            settle(1)
            app.typeText("\n")
            settle(1)
            print("MDTOUCH after Return: \(bytes()?.debugDescription ?? "")")
            waitUntil("Return did not continue the list: \(bytes()?.debugDescription ?? "")") {
                self.bytes()?.hasPrefix("- [ ] Hello world\n- [ ] ") == true
            }
            shot("06-return-list")
        }
        // The edit menu over a selection: Format with the note's commands.
        let word = text.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0)).withOffset(CGVector(dx: 60, dy: firstLineY))
        word.doubleTap()
        settle(1.2)
        shot("07-edit-menu")
        let format = menuItem("Format")
        // One Format on screen (the iPad's menu bar has its own, out of sight).
        let shownFormats = (app.menuItems.matching(NSPredicate(format: "label == 'Format'")).allElementsBoundByIndex
            + app.buttons.matching(NSPredicate(format: "label == 'Format'")).allElementsBoundByIndex).filter(\.isHittable)
        XCTAssertLessThanOrEqual(shownFormats.count, 1, "the edit menu shows \(shownFormats.count) Format entries")
        if !format.waitForExistence(timeout: 3) {
            let labels = app.menuItems.allElementsBoundByIndex.map(\.label) + app.buttons.allElementsBoundByIndex.map(\.label)
            XCTFail("no Format in the edit menu; menu items and buttons: \(labels)")
            findChecks(text)
            return
        }
        format.tap()
        settle(0.8)
        shot("08-edit-menu-format")
        let bold = menuItem("Bold")
        XCTAssertTrue(bold.waitForExistence(timeout: 3), "Format has no Bold")
        let before = bytes() ?? ""
        bold.tap()
        waitUntil("Format > Bold changed nothing: \(bytes()?.debugDescription ?? "")") {
            (self.bytes() ?? "") != before && (self.bytes() ?? "").contains("**")
        }
        shot("09-edit-menu-bold")
        findChecks(text)
    }

    /// Captures for a visual check (light and dark; run again with `TEST_RUNNER_NIB_PHONE_ORIENTATION=landscape`):
    /// the row at rest, the Heading menu open, the row scrolled to its end, Find open; on the iPhone also the text
    /// document's typing row in the same state, and the two rows measured against each other: height,
    /// button size, Hide Keyboard's place. Shots: `build/md-touch-shots/<device>[-landscape]/look-*`.
    func testRowLook() throws {
        for dark in [false, true] {
            let scheme = dark ? "dark" : "light"
            try openNote(appearance: scheme)
            let row = item("mdnote.phoneRow")
            XCTAssertTrue(row.waitForExistence(timeout: 5), "\(scheme): no row")
            settle(1)
            shot("look-\(scheme)-1-row")
            tapInRow("heading")
            XCTAssertTrue(menuItem("Heading 2").waitForExistence(timeout: 3), "\(scheme): no Heading menu")
            shot("look-\(scheme)-2-heading-menu")
            menuItem("Heading 2").tap()
            settle(0.8)
            shot("look-\(scheme)-3-heading-selected")
            let last = item("mdnote.phone.indent")
            let scroll = item("mdnote.phoneRow.scroll")
            for _ in 0..<8 where !last.isHittable {
                let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: -150, dy: 0)), withVelocity: .slow,
                            thenHoldForDuration: 0.3)
                settle(0.5)
            }
            settle(0.8)
            shot("look-\(scheme)-4-row-end")
            let md = (row: row.frame, hide: item("mdnote.phone.hideKeyboard").frame, bold: item("mdnote.phone.bold").frame)
            item("mdnote.find").tap()
            settle(1.2)
            shot("look-\(scheme)-5-find")
            print("MDLOOK \(scheme) md row \(md.row) hide \(md.hide) bold \(md.bold)")
            guard PhoneRun.isPhone else { continue }
            // The text document's typing row in the same window.
            app.terminate()
            app = XCUIApplication()
            app.launchArguments = PhoneRun.arguments(["-NibStorageRoot", "mdlook-\(UUID().uuidString)", "-NibAppearance", scheme,
                                                      "-NibCoaches", "off", "-NibAnyInput", "-NibNewTextDoc", "Typing text",
                                                      "-NibTextSample", "mixed", "-AppleLocale", "en_US", "-AppleLanguages", "(en)",
                                                      "-NibPhoneTitleMenu", "YES"])
            app.launch()
            let doc = item("textdoc.text")
            XCTAssertTrue(doc.waitForExistence(timeout: 30), "no text document")
            settle(2)
            let docRow = item("textdoc.phoneRow")
            for _ in 0..<3 where !(docRow.exists && docRow.isHittable) {
                doc.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
                settle(1.5)
            }
            XCTAssertTrue(docRow.exists && docRow.isHittable, "\(scheme): no text document row")
            shot("look-\(scheme)-6-document-row")
            let d = (row: docRow.frame, hide: item("textdoc.phone.hideKeyboard").frame, bold: item("textdoc.phone.bold").frame)
            print("MDLOOK \(scheme) doc row \(d.row) hide \(d.hide) bold \(d.bold)")
            XCTAssertEqual(md.row.height, d.row.height, accuracy: 0.5, "\(scheme): row heights differ")
            XCTAssertEqual(md.row.minY, d.row.minY, accuracy: 0.5, "\(scheme): rows sit at different heights")
            XCTAssertEqual(md.hide.minX, d.hide.minX, accuracy: 0.5, "\(scheme): Hide Keyboard sits elsewhere")
            XCTAssertEqual(md.hide.size, d.hide.size, "\(scheme): Hide Keyboard sizes differ")
            XCTAssertEqual(md.bold.size, d.bold.size, "\(scheme): button sizes differ")
        }
    }

    private func openNote(appearance: String) throws {
        app?.terminate()
        try? FileManager.default.removeItem(at: root)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try Data("Hello world\nsecond line\n".utf8).write(to: documents.appending(path: "Touch.md"))
        app = XCUIApplication()
        app.launchArguments = PhoneRun.arguments(["-NibStorageRoot", root.path, "-libraryViewMode", "grid",
                                                  "-librarySort", "modified", "-NibAnyInput", "-NibAppearance", appearance,
                                                  "-NibCoaches", "off", "-AppleLocale", "en_US", "-AppleLanguages", "(en)",
                                                  "-NibMarkdownCaret", "5"]
                                                 + (PhoneRun.isPhone ? [] : ["-NibSimulatedKeyboard", "390"]))
        app.launch()
        let tile = item("notebook.Touch")
        XCTAssertTrue(PhoneRun.reveal(tile, in: app), "the library did not show Touch")
        tile.tap()
        XCTAssertTrue(item("mdnote.text").waitForExistence(timeout: 20), "the note did not open")
        settle(1.5)
    }

    /// Find from the tool row: the system find bar, a search, Next, the match in view.
    private func findChecks(_ text: XCUIElement) {
        let find = item("mdnote.find")
        XCTAssertTrue(find.waitForExistence(timeout: 3), "no Find in the tool row")
        find.tap()
        settle(1.2)
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3), "Find opened no find bar")
        // A selection on one line comes in as the search (the system's Use Selection for Find): clear it first.
        if let v = field.value as? String, !v.isEmpty, v != field.placeholderValue {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: v.count))
        }
        field.typeText("line")
        settle(1)
        shot("10-find")
        let next = app.buttons["Next"].exists ? app.buttons["Next"] : app.buttons["chevron.down"]
        if next.exists { next.tap(); settle(0.8) }
        shot("11-find-next")
        print("MDTOUCH find bar: \(field.frame), value \(field.value ?? "nil"), next \(next.exists)")
    }

    // MARK: Helpers

    /// A menu's item by title, never the row's button of the same name.
    private func menuItem(_ title: String) -> XCUIElement {
        // The iPad's menu bar has a Format menu too, out of sight: the one on screen.
        let items = app.menuItems.matching(NSPredicate(format: "label == %@", title))
        if let shown = items.allElementsBoundByIndex.first(where: { $0.isHittable }) { return shown }
        if items.count > 0 { return items.firstMatch }
        return app.buttons.matching(NSPredicate(format: "label == %@ AND NOT (identifier BEGINSWITH 'mdnote.')", title)).firstMatch
    }

    /// A row button, the row scrolled sideways until it shows.
    private func tapInRow(_ id: String) {
        let b = item("mdnote.phone.\(id)")
        XCTAssertTrue(b.waitForExistence(timeout: 3), "no \(id) in the row")
        // Short drags (a swipe flings past buttons in the middle): left up to six times, then back right.
        let scroll = item("mdnote.phoneRow.scroll")
        for i in 0..<12 where !b.isHittable {
            let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: i < 6 ? -120 : 120, dy: 0)),
                        withVelocity: .slow, thenHoldForDuration: 0.3)
            settle(0.5)
        }
        XCTAssertTrue(b.isHittable, "\(id) is not reachable in the row")
        b.tap()
        settle(0.6)
    }

    /// The first text line's middle, from the text view's top (the note's top inset).
    private var firstLineY: CGFloat { PhoneRun.isPhone ? 28 : 44 }

    private func bytes() -> String? {
        (try? Data(contentsOf: documents.appending(path: "Touch.md"))).map { String(decoding: $0, as: UTF8.self) }
    }

    private func expectFile(_ want: String, _ what: String) {
        waitUntil("\(what): the file holds \(bytes()?.debugDescription ?? "nothing"), not \(want.debugDescription)") {
            self.bytes() == want
        }
    }

    private func waitUntil(_ what: @autoclosure () -> String, timeout: TimeInterval = 10, _ check: @escaping () -> Bool) {
        let e = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in check() }, object: nil)
        if XCTWaiter().wait(for: [e], timeout: timeout) != .completed { XCTFail(what()) }
    }

    private func item(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func shot(_ name: String) {
        let s = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: s)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        let device = (PhoneRun.isPhone ? "iphone" : "ipad") + (PhoneRun.isLandscape ? "-landscape" : "")
        let dir = NibRepo.root.appending(path: "build/md-touch-shots/\(device)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? s.pngRepresentation.write(to: dir.appending(path: "\(name).png"))
    }
}
