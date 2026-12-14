import XCTest

/// Templates for typed notes: New > From Template makes a Markdown Note or a Document
/// from a built-in template; Save as Template copies a note into the library's `Templates` folder, and the chooser
/// then offers it. The library lives in a fresh folder under the test runner's temporary directory, which the
/// simulator app can read, so the test checks the files themselves. Runs on the iPad (`test 11`); the first test
/// also on the iPhone (`test phone`).
@MainActor
final class NoteTemplatesUITests: XCTestCase {
    var app: XCUIApplication!
    var root: URL!

    override func setUp() async throws {
        continueAfterFailure = false
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        root = URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
            .appending(path: "notetemplates-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private var documents: URL { root.appending(path: "Documents", directoryHint: .isDirectory) }

    private func launch() {
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", root.path, "-NibMarkdownAutoNameOff", "YES", "-libraryViewMode", "grid",
                               "-librarySort", "modified", "-NibAnyInput", "-NibAppearance", "light", "-NibCoaches", "off",
                               "-AppleLocale", "en_US", "-AppleLanguages", "(en)"]
        app.launch()
    }

    private func bytes(_ path: String) -> String? {
        (try? Data(contentsOf: documents.appending(path: path))).map { String(decoding: $0, as: UTF8.self) }
    }

    private func waitUntil(_ what: String, timeout: TimeInterval = 15, _ check: @escaping () -> Bool) {
        let e = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in check() }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [e], timeout: timeout), .completed, what)
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] else { return }
        let url = URL(filePath: dir, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: url.appending(path: "\(name).png"))
    }

    private var today: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    /// New > From Template: the chooser, as a sheet, set to make a Document or a Markdown Note (it remembers the last
    /// kind across launches, so every test sets it).
    private func openChooser(document: Bool = false) {
        let new = app.element("library.new")
        XCTAssertTrue(new.waitForExistence(timeout: 30), "the library did not appear")
        if UIDevice.current.userInterfaceIdiom == .phone { new.press(forDuration: 0.8) } else { new.tap() }
        let row = app.element("library.new.fromTemplate")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "New has no From Template")
        row.tap()
        XCTAssertTrue(app.element("templates.cancel").waitForExistence(timeout: 5), "the template chooser did not open")
        let kind = app.element("templates.kind")
        XCTAssertTrue(kind.waitForExistence(timeout: 5))
        let segment = kind.buttons[document ? "Document" : "Markdown Note"]
        segment.tap()
        waitUntil("the kind switch did not change") { segment.isSelected }
    }

    /// A built-in template as a Markdown Note: the file holds the template's text with its title filled in.
    func testNewFromBuiltInTemplate() throws {
        launch()
        openChooser()
        shot("templates-chooser")
        let todo = app.element("templates.builtIn.To-Do List")
        XCTAssertTrue(todo.waitForExistence(timeout: 5), "the chooser has no To-Do List")
        todo.tap()
        XCTAssertTrue(app.element("mdnote.text").waitForExistence(timeout: 20), "the note did not open")
        waitUntil("To-Do List.md was not made from the template") {
            self.bytes("To-Do List.md")?.hasPrefix("# To-Do List\n\n- [ ] \n- [ ] \n") == true
        }
        shot("templates-todo-note")
    }

    /// A built-in template as a Document: a text document package named after the filled title (Daily Note: the date).
    func testNewDocumentFromBuiltInTemplate() throws {
        launch()
        openChooser(document: true)
        app.element("templates.builtIn.Daily Note").tap()
        XCTAssertTrue(app.element("textdoc.text").waitForExistence(timeout: 20), "the document did not open")
        waitUntil("no document was made for today's daily note") {
            FileManager.default.fileExists(atPath: self.documents.appending(path: "\(self.today).nibnote").path)
        }
        XCTAssertNil(bytes("\(today).md"), "a Markdown file was made for a Document")
    }

    /// Save as Template copies a Markdown note into Templates (bytes unchanged); the chooser offers it, and a note made
    /// from it has its placeholders filled.
    func testSaveAsTemplateThenUseIt() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .phone, "the iPad's document menu")
        let text = "# {{title}}\nDate: {{date}}\n\n## Wins\n- \n"
        try Data(text.utf8).write(to: documents.appending(path: "Weekly Review.md"))
        launch()
        let menu = app.element("notebook.Weekly Review.menu")
        XCTAssertTrue(menu.waitForExistence(timeout: 30), "the note is not in the library")
        menu.tap()
        app.menuItem("docmenu.saveAsTemplate", label: "Save as Template").tap()
        waitUntil("Save as Template did not copy the note") { self.bytes("Templates/Weekly Review.md") == text }
        XCTAssertEqual(bytes("Weekly Review.md"), text, "the original changed")
        openChooser()
        let mine = app.element("templates.user.Weekly Review")
        XCTAssertTrue(mine.waitForExistence(timeout: 5), "the chooser does not offer the saved template")
        shot("templates-chooser-user")
        mine.tap()
        XCTAssertTrue(app.element("mdnote.text").waitForExistence(timeout: 20), "the note did not open")
        waitUntil("the new note was not made from the user's template") {
            self.bytes("Weekly Review 2.md") == "# Weekly Review 2\nDate: \(self.today)\n\n## Wins\n- \n"
        }
    }
}
