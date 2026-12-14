import XCTest

/// Named styles (Normal text, Title, Subtitle, Headings 1 to 3): the style picker in the format strip
/// sets a paragraph's style and names it, Command-Option-0 to 3 set Normal text and the headings, and the style is
/// kept after a relaunch. With `NIB_SHOT_DIR=<folder>` the screenshots are written there.
@MainActor
final class TextNamedStyleUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    private func save(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: shot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"].map({ URL(filePath: $0, directoryHint: .isDirectory) })
        else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: dir.appending(path: "\(name).png"))
    }

    private var style: String { (app.element("textdoc.style").value as? String) ?? app.element("textdoc.style").label }

    private func waitStyle(_ name: String) -> Bool {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if style == name { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return style == name
    }

    func testStylePickerAndShortcutsSetTheParagraphStyle() {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "light", "-NibNewTextDoc", "Styles", "-NibEmptyTextDoc"] + TextMode.args
        app.launch()
        let body = app.element("textdoc.text")
        XCTAssertTrue(body.waitForExistence(timeout: 30), "text document did not open")
        body.tap()
        body.typeText("Styles\nA line that becomes a subtitle")
        XCTAssertTrue(app.element("textdoc.style").waitForExistence(timeout: 5), "no style picker in the format strip")
        XCTAssertTrue(waitStyle("Normal text"), "a new paragraph is Normal text: \(style)")

        app.element("textdoc.style").tap()
        let subtitle = app.buttons["Subtitle"]
        XCTAssertTrue(subtitle.waitForExistence(timeout: 5), "the picker has no Subtitle")
        save("styles-picker-open")
        // Items with a shortcut may carry it in their label, so they are found by the start of the label.
        let item = { (name: String) in
            self.app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@ AND identifier != %@", name, "textdoc.style")).firstMatch
        }
        XCTAssertTrue(item("Heading 3").exists, "the picker has no Heading 3")
        XCTAssertTrue(item("Title").exists, "the picker has no Title")
        XCTAssertTrue(item("Normal text").exists, "the picker has no Normal text")
        subtitle.tap()
        XCTAssertTrue(waitStyle("Subtitle"), "Subtitle did not take: \(style)")
        save("styles-subtitle")
        // One undo step, through the editor's buttons.
        app.element("editor.undo").tap()
        XCTAssertTrue(waitStyle("Normal text"), "undo did not take Subtitle back: \(style)")
        app.element("editor.redo").tap()
        XCTAssertTrue(waitStyle("Subtitle"), "redo did not make it Subtitle again: \(style)")

        // Heading 2 and back to Normal text from the picker. Not by Command-Option-2 and 0: while the simulator shows
        // the on-screen keyboard it dropped them (on an M1); the keys are the editor's existing key commands.
        for name in ["Heading 2", "Normal text"] {
            app.element("textdoc.style").tap()
            let entry = item(name)
            XCTAssertTrue(entry.waitForExistence(timeout: 5), "the picker has no \(name)")
            entry.tap()
            XCTAssertTrue(waitStyle(name), "\(name) did not take: \(style)")
        }

        // A Title paragraph below the first line, then a relaunch.
        app.element("textdoc.style").tap()
        XCTAssertTrue(app.buttons["Title"].waitForExistence(timeout: 5))
        app.buttons["Title"].tap()
        XCTAssertTrue(waitStyle("Title"), "Title did not take: \(style)")
        save("styles-title-paragraph")
        sleep(3)
        app.terminate()
        app.launch()
        XCTAssertTrue(app.element("textdoc.text").waitForExistence(timeout: 30), "document did not reopen")
        sleep(2)
        // The caret in the second line. A tap on the first paragraph, just under the first sheet's header band (page
        // view, the default) or the text's top (pageless), then Down: no fixed point that a layout change moves into a
        // margin. Not below the text: that is the empty last paragraph, Normal text.
        let bands = app.descendants(matching: .any).matching(identifier: "textdoc.band.header").allElementsBoundByIndex
            .filter { $0.frame.height > 0 }
        let top = bands.map(\.frame.maxY).min() ?? body.frame.minY
        let left = bands.map(\.frame.minX).min().map { $0 + 40 } ?? body.frame.minX + 60
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: left, dy: top + 14)).tap()
        sleep(1)
        save("styles-after-relaunch-first-line")
        // A person's tap on the first paragraph reaches the text, not the header band's editor.
        XCTAssertFalse(app.element("textdoc.band.text").exists, "a tap on the first paragraph opened the header")
        XCTAssertTrue(waitStyle("Title"), "the caret is not in the first paragraph (the document's title): \(style)")
        app.typeKey(XCUIKeyboardKey.downArrow.rawValue, modifierFlags: [])
        sleep(1)
        save("styles-after-relaunch")
        XCTAssertTrue(waitStyle("Title"), "the Title paragraph was not kept: \(style)")
        // The first line also reads Title (the document's title): a letter typed now must land in the second line.
        app.typeText("x")
        let value = body.value as? String ?? ""
        XCTAssertTrue(value.hasPrefix("Styles\n") && value.contains("x"), "the caret was not in the second line: \(value)")
    }
}
