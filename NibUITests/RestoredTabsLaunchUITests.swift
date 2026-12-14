import XCTest

/// Restored tabs at launch: a window whose saved tabs show the editor comes back to it with
/// the saved listing, before the scan, when every tab's file is there; a tab whose document was deleted while the
/// app was closed sends the window down the old path (after the scan), which drops that tab. The library lives in a
/// folder under the test runner's temporary directory, so the test can delete a file between launches.
@MainActor
final class RestoredTabsLaunchUITests: XCTestCase {
    var app: XCUIApplication!
    var root: URL!

    override func setUp() async throws {
        continueAfterFailure = false
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        root = URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
            .appending(path: "restore-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    override func tearDown() async throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private var documents: URL { root.appending(path: "Documents", directoryHint: .isDirectory) }

    private func launch() {
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", root.path, "-libraryViewMode", "grid", "-librarySort", "modified",
                               "-NibAnyInput", "-NibAppearance", "light", "-NibCoaches", "off",
                               "-AppleLocale", "en_US", "-AppleLanguages", "(en)"]
        app.launch()
    }

    private func waitUntil(_ what: String, timeout: TimeInterval = 15, _ check: @escaping () -> Bool) {
        let e = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in check() }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [e], timeout: timeout), .completed, what)
    }

    private func open(_ title: String) {
        let tile = app.element("notebook.\(title)")
        XCTAssertTrue(tile.waitForExistence(timeout: 30), "the library did not show \(title)")
        tile.tap()
        XCTAssertTrue(app.element("mdnote.text").waitForExistence(timeout: 20), "\(title) did not open")
    }

    private func home() {
        let close = app.element("editor.close")
        XCTAssertTrue(close.waitForExistence(timeout: 10), "no Home button")
        close.tap()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 15), "no library after Home")
    }

    /// Background (the tabs are saved), then quit.
    private func quit() {
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 2)
        app.terminate()
    }

    private func tabCount() -> Int { app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'editor.tab.'")).count }

    func testRestoredTabsComeBackAndAGoneTabIsDropped() throws {
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try Data("# Alpha\n\nThe first note.\n".utf8).write(to: documents.appending(path: "Alpha.md"))
        try Data("# Beta\n\nThe second note.\n".utf8).write(to: documents.appending(path: "Beta.md"))
        launch()
        open("Alpha")
        home()
        open("Beta")
        waitUntil("two tabs did not show") { self.tabCount() == 2 }
        quit()

        // Every tab's file is there: the editor comes back on Beta with both tabs (with the saved listing).
        launch()
        let text = app.element("mdnote.text")
        XCTAssertTrue(text.waitForExistence(timeout: 30), "the editor did not come back")
        waitUntil("the editor did not come back on Beta") { (text.value as? String) == "# Beta\n\nThe second note.\n" }
        waitUntil("the restored editor does not show two tabs") { self.tabCount() == 2 }
        quit()

        // Alpha was deleted while the app was closed: the window comes back after the scan, on Beta, without Alpha.
        try FileManager.default.removeItem(at: documents.appending(path: "Alpha.md"))
        launch()
        XCTAssertTrue(text.waitForExistence(timeout: 30), "the editor did not come back without Alpha")
        waitUntil("the editor did not come back on Beta") { (text.value as? String) == "# Beta\n\nThe second note.\n" }
        waitUntil("the gone tab was not dropped") { self.tabCount() < 2 }
    }
}
