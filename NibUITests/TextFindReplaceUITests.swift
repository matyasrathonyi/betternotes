import XCTest

/// Text document find and replace, and word count (TextDocFind.swift, TextDocWordCount.swift): Cmd-F opens the system
/// find bar, the search finds text in a paragraph, a list item and a table cell, Replace All changes all of them, and
/// one undo takes the whole replace back. With `TEST_RUNNER_NIB_SHOT_DIR=<folder>` the screenshots (find bar, replace,
/// word count) and the accessibility tree at each step are written there.
@MainActor
final class TextFindReplaceUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    private var shotDirectory: URL? {
        ProcessInfo.processInfo.environment["NIB_SHOT_DIR"].map { URL(filePath: $0, directoryHint: .isDirectory) }
    }

    private func save(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: shot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = shotDirectory else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: dir.appending(path: "\(name).png"))
        try? Data(app.debugDescription.utf8).write(to: dir.appending(path: "\(name).tree.txt"))
    }

    private var text: String { app.element("textdoc.text").value as? String ?? "" }
    private func cell(_ r: Int, _ c: Int) -> String { app.element("textdoc.table.cell.\(r).\(c)").value as? String ?? "" }

    /// The sample document (DebugBoards.sampleText) has "organelles" in its first paragraph and in a check list item,
    /// and "Organelle" in the table's first cell.
    func testFindReplaceAllAndUndoInOneStep() {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "light", "-NibNewTextDoc", "Find Doc"] + TextMode.args
        app.launch()
        let textView = app.element("textdoc.text")
        XCTAssertTrue(textView.waitForExistence(timeout: 30), "text document did not open")
        XCTAssertTrue(app.element("textdoc.table.cell.0.0").waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 1.0)
        XCTAssertTrue(text.contains("organelles"))
        XCTAssertEqual(cell(0, 0), "Organelle")
        // A caret in the text, so the editor has the keyboard.
        textView.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
        Thread.sleep(forTimeInterval: 0.5)

        // Cmd-F with a hardware keyboard; the simulator sometimes runs with the software keyboard instead (another
        // test's setting), where key commands do not arrive, so More > Find and Replace is the second way in.
        app.typeKey("f", modifierFlags: .command)
        let anyField = app.searchFields.firstMatch
        if !anyField.waitForExistence(timeout: 4) {
            save("cmdf-missing")
            // Buttons only: the software keyboard has keys with the identifier "more" too.
            app.buttons.matching(identifier: "more").firstMatch.tap()
            let row = app.element("textdoc.more.find")
            XCTAssertTrue(row.waitForExistence(timeout: 5), "no Find and Replace in More")
            save("more-open")
            // Squeezed above the software keyboard the panel is shorter than its rows; the first one stays reachable.
            XCTAssertTrue(row.isHittable, "Find and Replace in More is not tappable: \(row.frame)")
            row.tap()
        }
        XCTAssertTrue(anyField.waitForExistence(timeout: 5), "no find bar from Cmd-F or More")
        anyField.tap()
        anyField.typeText("organelle")
        // The system bar's count reads "1 of 3" (or "1/3" when the replace field narrows it): the paragraph, the check
        // list item and the table cell.
        let count = app.element("find.resultLabel")
        if !count.waitForExistence(timeout: 5) { save("count-missing") }
        XCTAssertTrue(count.label.hasSuffix("/3") || count.label.hasSuffix(" of 3"), "count: \(count.label)")
        save("find-bar")

        // Next until the third match, the table cell. Where the bar starts depends on where the caret tap landed
        // (after the format bar strip, #324, it lands after the first match), so step and read the count each time.
        let atThird = { ["3/3", "3 of 3"].contains(self.app.element("find.resultLabel").label) }
        for _ in 0..<3 where !atThird() {
            let before = app.element("find.resultLabel").label
            app.element("find.nextButton").tap()
            _ = expectation(for: NSPredicate(format: "label != %@", before), evaluatedWith: app.element("find.resultLabel"))
            waitForExpectations(timeout: 3)
        }
        let current = app.element("find.resultLabel").label
        XCTAssertTrue(atThird(), "Next did not reach the third match: \(current)")
        save("find-cell")

        // Find and Replace (Opt-Cmd-F, or More > Find and Replace) shows the replace field.
        if !app.element("find.replaceField").exists {
            app.typeKey("f", modifierFlags: [.command, .alternate])
            Thread.sleep(forTimeInterval: 0.6)
        }
        let fields = app.descendants(matching: .any).matching(NSPredicate(format: "elementType == %d OR elementType == %d",
                                                                         XCUIElement.ElementType.searchField.rawValue,
                                                                         XCUIElement.ElementType.textField.rawValue))
        let replace = fields.matching(NSPredicate(format: "placeholderValue CONTAINS[c] 'replace'")).firstMatch
        if !replace.waitForExistence(timeout: 5) { save("replace-missing") }
        XCTAssertTrue(replace.exists, "no replace field")
        replace.tap()
        replace.typeText("ORGX")
        save("replace")
        // The system bar keeps Replace All in the Replace button's menu (press and hold).
        app.element("find.replaceButton").press(forDuration: 1.2)
        let all = app.buttons.matching(NSPredicate(format: "label ==[c] 'Replace All'")).firstMatch
        if !all.waitForExistence(timeout: 4) {
            save("all-missing")
            app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
            app.element("find.settingsButton").tap()
            _ = all.waitForExistence(timeout: 4)
            save("options-menu")
        }
        XCTAssertTrue(all.exists, "no Replace All")
        all.tap()
        Thread.sleep(forTimeInterval: 1.0)
        save("replaced")
        XCTAssertFalse(text.lowercased().contains("organelle"), "a match was left: \(text)")
        XCTAssertTrue(text.contains("ORGXs"), text)
        XCTAssertEqual(cell(0, 0), "ORGX")
        // After Replace All the system bar searches for the replacement itself and highlights what was replaced.
        let trace = { self.app.element("textdoc.findTrace").label }
        XCTAssertTrue(trace().hasSuffix("search 'ORGX' found 3") || trace().contains("search 'ORGX' found 3 |"), "trace: \(trace())")

        // One undo takes every replacement back.
        app.element("editor.undo").tap()
        Thread.sleep(forTimeInterval: 1.0)
        XCTAssertEqual(cell(0, 0), "Organelle", "the table cell was not restored by one undo")
        XCTAssertEqual(text.components(separatedBy: "organelles").count - 1, 2, "the text was not restored by one undo: \(text)")
        XCTAssertFalse(text.contains("ORGX"))
        // ...and the bar searches the field's text again and finds all three.
        let lastSearch = trace().components(separatedBy: " | ").last { $0.hasPrefix("search ") }
        XCTAssertEqual(lastSearch, "search 'organelle' found 3", "trace: \(trace())")
        XCTAssertTrue(app.element("find.resultLabel").label.hasSuffix("3"))
        save("undone")

        // Word count from the More panel, with the find bar closed.
        app.element("find.doneButton").tap()
        Thread.sleep(forTimeInterval: 0.6)
        app.buttons.matching(identifier: "more").firstMatch.tap()
        let row = app.element("textdoc.more.wordCount")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "no Word Count in More")
        save("more")
        row.tap()
        XCTAssertTrue(app.element("textdoc.wordCount.Words").waitForExistence(timeout: 5), "no word count panel")
        Thread.sleep(forTimeInterval: 0.6)
        save("word-count")
    }
}
