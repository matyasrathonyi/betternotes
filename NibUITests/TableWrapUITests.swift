import XCTest

/// Table cells wrap: typing a long text into a cell grows its row live, in the pageless
/// editor and in the page view, the caret stays where the typing goes, and the whole text stays visible
/// (`textdoc.table.fit`, a DEBUG probe that compares each cell's text height with its row).
@MainActor
final class TableWrapUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    private func typeALongTextIntoACell(pageView: Bool) {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "light", "-NibNewTextDoc", "Cell Biology"]
        app.launchArguments += ["-NibTextPageView", pageView ? "YES" : "NO"]
        app.launch()
        XCTAssertTrue(app.element("textdoc.text").waitForExistence(timeout: 30), "text document did not open")
        let cell = app.element("textdoc.table.cell.1.1")
        XCTAssertTrue(cell.waitForExistence(timeout: 10), "the table's live cells are not in the document")
        let before = cell.frame
        let below = app.element("textdoc.table.cell.2.1")
        XCTAssertEqual(below.frame.minY, before.maxY, accuracy: 1)

        // A tap after the text puts the caret at its end, where it was touched.
        cell.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).tap()
        let focused = expectation(for: NSPredicate(format: "hasKeyboardFocus == true"), evaluatedWith: cell)
        wait(for: [focused], timeout: 10)
        let more = " and the genetic code, copied into messenger RNA whenever a gene is read, so this cell wraps over several lines"
        app.typeText(more)

        // Every character landed at the end: the caret never jumped while the row grew.
        XCTAssertEqual(cell.value as? String, "Holds DNA" + more)
        let after = cell.frame
        XCTAssertGreaterThan(after.height, before.height + 30, "the row did not grow")
        XCTAssertEqual(app.element("textdoc.table.cell.1.0").frame.height, after.height, accuracy: 0.5, "the row's cells differ")
        // The next row follows the grown one, or in the page view opens the next sheet when the row no longer fits.
        if pageView {
            XCTAssertGreaterThanOrEqual(below.frame.minY, after.maxY - 1, "the next row did not move down")
        } else {
            XCTAssertEqual(below.frame.minY, after.maxY, accuracy: 1, "the next row did not move down")
        }
        let fit = app.element("textdoc.table.fit")
        XCTAssertTrue(fit.waitForExistence(timeout: 5))
        XCTAssertEqual(fit.label, "fits")
        let name = pageView ? "table-typed-pageview" : "table-typed-pageless"
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
        if let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] {
            let url = URL(filePath: dir, directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: url.appending(path: "\(name).png"))
        }
    }

    func testTypingALongTextGrowsTheRowPageless() { typeALongTextIntoACell(pageView: false) }
    func testTypingALongTextGrowsTheRowInPageView() { typeALongTextIntoACell(pageView: true) }
}
