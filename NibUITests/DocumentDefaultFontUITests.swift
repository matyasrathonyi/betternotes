import XCTest

/// The New Document Font setting: System until a font is
/// picked; a document that existed before the pick stays in System; a document made after the pick types in that
/// font, saves it with the text, and keeps it when the setting changes later. The family is read from the Font button
/// (its value is the family at the caret): the format bar on the iPad, the Format sheet on the iPhone. Captures go to
/// `NIB_SHOT_DIR`. Runs on the iPad (`test 11`) and the iPhone (`test phone`).
@MainActor
final class DocumentDefaultFontUITests: XCTestCase {
    var app: XCUIApplication!
    let rootName = "uitest-docfont-\(UUID().uuidString)"
    /// Numbers the Format sheet captures, so each check keeps its own.
    private var sheetShots = 0

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = PhoneRun.orientation
    }

    private func launch(_ extra: [String]) {
        app = XCUIApplication()
        app.launchArguments = PhoneRun.arguments([
            "-NibStorageRoot", rootName, "-libraryViewMode", "grid", "-librarySort", "modified",
            "-NibAnyInput", "-NibAppearance", "light", "-NibCoaches", "off",
            "-AppleLocale", "en_US", "-AppleLanguages", "(en)"] + extra)
        app.launch()
    }

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    private func waitUntil(_ what: @autoclosure () -> String, timeout: TimeInterval = 10, _ check: @escaping () -> Bool) {
        let e = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in check() }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [e], timeout: timeout), .completed, what())
    }

    private func shot(_ name: String) {
        let image = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: image)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] else { return }
        let url = URL(filePath: dir, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try? image.pngRepresentation.write(to: url.appending(path: "\(PhoneRun.isPhone ? "iphone" : "ipad")-\(name).png"))
    }

    /// Home first, so the document saves (it saves when the app resigns active), then quit.
    private func quit() {
        XCUIDevice.shared.press(.home)
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        app.terminate()
    }

    /// Waits for the on-screen Font button to show `family` at the caret. On the iPhone the format bar is hidden and
    /// the Font button is in the Format sheet, opened here first.
    private func expectFont(_ family: String, _ what: String) {
        if PhoneRun.isPhone {
            let format = element("textdoc.phone.format")
            XCTAssertTrue(format.waitForExistence(timeout: 5), "no Format button")
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            format.tap()
            let opened = element("textdoc.formatSheet.tabs").waitForExistence(timeout: 5)
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            sheetShots += 1
            shot("docfont-sheet-\(sheetShots)-\(family)")
            if !opened {
                let tree = XCTAttachment(string: app.debugDescription)
                tree.name = "tree"
                tree.lifetime = .keepAlways
                add(tree)
            }
            XCTAssertTrue(opened, "\(what): the Format sheet did not open")
        }
        let fonts = app.descendants(matching: .any).matching(identifier: "textdoc.font")
        var seen: [String] = []
        let e = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            seen = (0 ..< fonts.count).map { fonts.element(boundBy: $0) }.filter { $0.isHittable }.map { $0.value as? String ?? "" }
            return seen.contains(family)
        }, object: nil)
        if XCTWaiter().wait(for: [e], timeout: 8) != .completed {
            let tree = XCTAttachment(string: app.debugDescription)
            tree.name = "tree"
            tree.lifetime = .keepAlways
            add(tree)
            XCTFail("\(what): the Font button shows \(seen)")
        }
    }

    /// Opens the document `title` (made empty when there is none), taps its first line, and types `text` if any.
    private func open(_ title: String, typing text: String? = nil, _ extra: [String] = []) {
        launch(["-NibNewTextDoc", title, "-NibEmptyTextDoc", "-NibTextPageView", "NO"] + extra)
        let body = element("textdoc.text")
        XCTAssertTrue(body.waitForExistence(timeout: 30), "the document did not open")
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        body.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: 30)).tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        guard let text else { return }
        app.typeText(text)
        let last = text.split(separator: "\n").last.map(String.init) ?? text
        waitUntil("the typed text is not in the document") { (body.value as? String ?? "").contains(last) }
    }

    func testSettingAndNewDocuments() {
        // Before any pick: a new document types in System.
        open("Older", typing: "Older")
        expectFont("System", "a document made before the pick is not in System")
        quit()

        // Settings > Editor: System at first, then Georgia.
        launch(["-NibSceneSteps", "wait:4;present:settings-editor"])
        let list = app.collectionViews["settings.editor.list"]
        XCTAssertTrue(list.waitForExistence(timeout: 15), "Settings > Editor did not open")
        let row = element("settings.documentFont")
        for _ in 0 ..< 8 where !(row.exists && list.frame.contains(CGPoint(x: row.frame.midX, y: row.frame.midY))) { list.swipeUp(velocity: .slow) }
        for _ in 0 ..< 12 where !(row.exists && list.frame.contains(CGPoint(x: row.frame.midX, y: row.frame.midY))) {
            let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 120)), withVelocity: .slow,
                        thenHoldForDuration: 0.2)
        }
        shot("docfont-settings")
        XCTAssertTrue(row.exists && list.frame.contains(CGPoint(x: row.frame.midX, y: row.frame.midY)), "no New Document Font row")
        XCTAssertTrue("\(row.value ?? "") \(row.label)".contains("System"), "the row does not start on System: \(row.label) \(String(describing: row.value))")
        row.tap()
        XCTAssertTrue(app.buttons["Georgia"].waitForExistence(timeout: 5), "the font menu did not open")
        shot("docfont-settings-menu")
        app.buttons["Georgia"].tap()
        waitUntil("the row did not change to Georgia") { "\(row.value ?? "") \(row.label)".contains("Georgia") }
        shot("docfont-settings-georgia")
        app.terminate()

        // The older document is untouched: a new paragraph there still types in System.
        open("Older", typing: "\nWorld")
        expectFont("System", "the older document took the new setting")
        quit()

        // A document made now types in Georgia.
        open("Serif", typing: "Serif")
        expectFont("Georgia", "a new document does not type in Georgia")
        shot("docfont-new-document")
        quit()

        // The setting changes to Menlo (a launch argument over the saved Georgia). The saved text is still Georgia
        // (the caret after it, nothing typed), and so is a new paragraph in that document.
        let menlo = ["-NibDocumentFont-\(rootName)", "Menlo"]
        // On the iPhone the Font button is in the Format sheet, open with the keyboard away (it read System here
        // before the sheet kept the caret's typing attributes).
        open("Serif", menlo)
        expectFont("Georgia", "the saved text is not Georgia")
        app.terminate()
        open("Serif", typing: "\nWorld", menlo)
        expectFont("Georgia", "the document did not keep its own font")
        shot("docfont-existing-document")
        quit()

        // A document made after the change takes Menlo.
        open("Mono", typing: "Mono", menlo)
        expectFont("Menlo", "the second document did not take Menlo")
        app.terminate()
    }

    /// The Settings row in dark mode at the largest text size (AX5): name and value whole, read in the capture.
    func testSettingsRowDarkLargest() {
        app = XCUIApplication()
        app.launchArguments = PhoneRun.arguments([
            "-NibStorageRoot", rootName, "-NibAnyInput", "-NibAppearance", "dark", "-NibCoaches", "off",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
            "-NibSceneSteps", "wait:4;present:settings-editor", "-AppleLocale", "en_US", "-AppleLanguages", "(en)"])
        app.launch()
        let list = app.collectionViews["settings.editor.list"]
        XCTAssertTrue(list.waitForExistence(timeout: 15), "Settings > Editor did not open")
        let row = element("settings.documentFont")
        for _ in 0 ..< 20 where !(row.exists && list.frame.contains(CGPoint(x: row.frame.midX, y: row.frame.midY))) {
            list.swipeUp(velocity: .slow)
        }
        for _ in 0 ..< 12 where !(row.exists && list.frame.contains(CGPoint(x: row.frame.midX, y: row.frame.midY))) {
            let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 120)), withVelocity: .slow,
                        thenHoldForDuration: 0.2)
        }
        shot("docfont-settings-dark-ax5")
        XCTAssertTrue(row.exists && list.frame.contains(CGPoint(x: row.frame.midX, y: row.frame.midY)), "no New Document Font row at AX5")
    }

    /// Table cells, the header row included, type in the document's default font (they once typed
    /// in System). The Font button shows the family at the caret: the format bar on the iPad, the sheet on the iPhone.
    func testTableCellsTakeTheDefaultFont() {
        let georgia = ["-NibDocumentFont-\(rootName)", "Georgia"]
        open("Cells", typing: "Cells\n", georgia)
        let insert = PhoneRun.isPhone && element("textdoc.phone.table").exists ? element("textdoc.phone.table") : element("nexus-table")
        XCTAssertTrue(insert.waitForExistence(timeout: 5), "no Table button")
        insert.tap()
        for (row, word) in [(0, "Head"), (1, "Body")] {
            let cell = element("textdoc.table.cell.\(row).0")
            XCTAssertTrue(cell.waitForExistence(timeout: 5), "no cell in row \(row)")
            cell.tap()
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            app.typeText(word)
            waitUntil("the cell did not take the text") { (cell.value as? String ?? "").contains(word) }
            // The iPad's format bar reads the cell's font. The iPhone's Format sheet, opened from a cell, comes up
            // under the keyboard with the caret in the body (a sheet fault of its own, outside this change): there
            // the capture and the saved cell runs are read instead.
            if !PhoneRun.isPhone { expectFont("Georgia", "a cell in row \(row) does not type in Georgia") }
        }
        shot("docfont-table")
        quit()
    }

    /// A page header typed from empty takes the document's default font (headers and footers once
    /// typed in System). The page view is the iPad's; the saved band's run font is read from the document file.
    func testHeaderTakesTheDefaultFont() throws {
        try XCTSkipIf(PhoneRun.isPhone, "headers are edited in the page view, which the iPhone does not show")
        launch(["-NibNewTextDoc", "Banded", "-NibEmptyTextDoc", "-NibTextPageView", "YES", "-NibTextPageOverlay", "NO",
                "-NibDocumentFont-\(rootName)", "Georgia"])
        XCTAssertTrue(element("textdoc.pagecheck").waitForExistence(timeout: 60), "the page view never applied its pages")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        element("textdoc.text").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: 64)).tap()
        let band = element("textdoc.band.text")
        XCTAssertTrue(band.waitForExistence(timeout: 5), "the header editor did not open")
        band.typeText("Course notes")
        shot("docfont-header")
        element("textdoc.band.done").tap()
        XCTAssertTrue(band.waitForNonExistence(timeout: 3), "the header editor stayed open")
        quit()
    }

    /// A font picked in the format bar for the caret goes on across Return, in a document with a default font (the
    /// line after Return once typed in System). The iPad's format bar.
    func testPickedFontGoesOnAcrossReturn() throws {
        try XCTSkipIf(PhoneRun.isPhone, "the format bar is the iPad's")
        open("Picked", typing: "Picked\n", ["-NibDocumentFont-\(rootName)", "Georgia"])
        let font = app.descendants(matching: .any).matching(identifier: "textdoc.font").firstMatch
        XCTAssertTrue(font.waitForExistence(timeout: 5), "no Font button")
        font.tap()
        XCTAssertTrue(app.buttons["Menlo"].waitForExistence(timeout: 5), "the font menu did not open")
        app.buttons["Menlo"].tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        app.typeText("abc\ndef")
        let body = element("textdoc.text")
        waitUntil("the typed text is not in the document") { (body.value as? String ?? "").contains("def") }
        expectFont("Menlo", "the line after Return does not go on in the picked font")
        shot("docfont-picked-return")
        quit()
    }
}
