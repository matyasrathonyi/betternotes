import XCTest

/// Version history (TextDocVersions.swift): an edit keeps the document as it was opened, Name Current Version adds a
/// named one, a version previews read only, and Restore brings its text back with the current one kept in the list.
/// With `TEST_RUNNER_NIB_SHOT_DIR=<folder>` the screenshots go there.
@MainActor
final class TextVersionHistoryUITests: XCTestCase {
    var app: XCUIApplication!
    private var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = isPhone ? .portrait : .landscapeLeft
    }

    override func tearDown() async throws { app?.terminate() }

    private func save(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: shot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"].map({ URL(filePath: $0, directoryHint: .isDirectory) }) else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: dir.appending(path: "\(name).png"))
    }

    private func settle(_ s: TimeInterval = 0.8) { Thread.sleep(forTimeInterval: s) }
    private var text: String { app.element("textdoc.text").value as? String ?? "" }

    private func openHistory() {
        app.buttons.matching(identifier: "more").firstMatch.tap()
        let row = app.element("textdoc.more.versions")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "no Version History in More")
        row.tap()
        XCTAssertTrue(app.element("textdoc.versions").waitForExistence(timeout: 5), "the history did not open")
        settle()
    }

    func testKeepNameAndRestore() {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "light", "-NibNewTextDoc", "History Doc",
                                "-NibTextPanel", "caretEnd"] + TextMode.args
        app.launch()
        let textView = app.element("textdoc.text")
        XCTAssertTrue(textView.waitForExistence(timeout: 30), "text document did not open")
        settle(1.5)
        let original = text
        textView.typeText("Added line")
        settle(2.5)   // the save runs 1 s after typing; the first save keeps the opened document as a version
        let edited = text
        XCTAssertNotEqual(original, edited)
        let prefix = isPhone ? "phone" : "ipad"

        openHistory()
        XCTAssertTrue(app.element("textdoc.versions.row.0").waitForExistence(timeout: 5), "no version kept after the first save")
        app.element("textdoc.versions.name").tap()
        let field = app.element("textdoc.versions.nameField")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("Before cleanup")
        app.alerts.buttons["Save"].tap()
        settle(1.5)
        XCTAssertTrue(app.staticTexts["Before cleanup"].waitForExistence(timeout: 5), "the named version is not listed")
        save("\(prefix)-history-list")

        // The oldest row is the document as opened: preview it and restore it.
        let rows = app.cells.matching(NSPredicate(format: "identifier BEGINSWITH 'textdoc.versions.row.'"))
        rows.element(boundBy: rows.count - 1).tap()
        let preview = app.element("textdoc.versions.preview")
        XCTAssertTrue(preview.waitForExistence(timeout: 5), "no preview")
        settle()
        XCTAssertFalse((preview.value as? String ?? "").contains("Added line"), "the preview is not the opened version")
        save("\(prefix)-history-preview")
        app.element("textdoc.versions.restore").tap()
        app.alerts.buttons["Restore"].tap()
        settle(2.5)
        XCTAssertFalse(text.contains("Added line"), "the restore did not bring the opened text back: \(text)")

        // The edited document was kept: the list has a version kept before the restore.
        openHistory()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Kept before a restore'")).firstMatch
            .waitForExistence(timeout: 5), "the current document was not kept before the restore")
        save("\(prefix)-history-after-restore")
    }
}
