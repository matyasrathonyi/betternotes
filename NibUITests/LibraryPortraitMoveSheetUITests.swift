import XCTest

/// The portrait library after Nib comes back from another app, and the Move sheet that opens
/// folders, confirms with a button and can be undone.
@MainActor
final class LibraryPortraitMoveSheetUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    private func launchSeeded(_ extra: [String] = []) {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibSeedLibrary", "showcase", "-NibAppearance", "dark",
                                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryS"] + extra
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 20))
    }

    /// The control row and the covers sit inside the window, and the notebooks are listed.
    private func assertLibraryIntact(file: StaticString = #filePath, line: UInt = #line) {
        let window = app.frame
        let filter = app.element("library.filter")
        XCTAssertTrue(filter.waitForExistence(timeout: 10), "filter row missing", file: file, line: line)
        XCTAssertTrue(filter.isHittable, "filter row hidden", file: file, line: line)
        let new = app.element("library.new")
        XCTAssertLessThanOrEqual(new.frame.maxX, window.maxX, "+ New off-screen", file: file, line: line)
        XCTAssertTrue(app.element("library.viewOptions").isHittable, file: file, line: line)
        let biology = app.element("notebook.Biology")
        XCTAssertTrue(biology.waitForExistence(timeout: 10), "notebooks gone", file: file, line: line)
        XCTAssertGreaterThanOrEqual(biology.frame.minX, window.minX, file: file, line: line)
        // The right column (Research Paper is fourth in the seed's date order) ends inside the page.
        let fourth = app.element("notebook.Research Paper")
        XCTAssertTrue(fourth.waitForExistence(timeout: 10), file: file, line: line)
        XCTAssertLessThanOrEqual(fourth.frame.maxX, window.maxX - 8, "right column cut off", file: file, line: line)
    }

    /// Portrait, leave Nib for the Home Screen, come back: nothing in the library changed.
    /// (With the sidebar shown it overlays the page in portrait, so it starts hidden here.)
    func testPortraitLibrarySurvivesBackground() {
        XCUIDevice.shared.orientation = .portrait
        launchSeeded(["-NibSidebarHidden", "YES"])
        assertLibraryIntact()
        let newX = app.element("library.new").frame.maxX
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.wait(for: .runningBackgroundSuspended, timeout: 5))
        sleep(2)
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        assertLibraryIntact()
        XCTAssertEqual(app.element("library.new").frame.maxX, newX, accuracy: 1)
    }

    /// Rotating back to portrait: from landscape with the sidebar shown,
    /// rotate to portrait and close the sidebar overlay: the grid takes the portrait width.
    func testRotationToPortraitWithSidebarKeepsGridInside() {
        XCUIDevice.shared.orientation = .landscapeLeft
        launchSeeded()
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        // Close the sidebar overlay with a tap on the dimmed page (lower right, empty).
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.95)).tap()
        sleep(1)
        assertLibraryIntact()
    }

    /// A folder row opens the folder (nested folders are reachable), nothing moves until the
    /// Move button, and the library's toast puts the item back with Undo.
    func testMoveSheetNavigatesConfirmsAndUndoes() {
        XCUIDevice.shared.orientation = .landscapeLeft
        launchSeeded()
        app.element("notebook.Biology.menu").tap()
        app.menuItem("docmenu.move", label: "Move to Folder").tap()
        let school = app.element("move.destination.School")
        XCTAssertTrue(school.waitForExistence(timeout: 5))
        school.tap()
        // Opened, not moved: the sheet is still up, on School.
        XCTAssertTrue(app.navigationBars["School"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.element("move.confirm").exists)

        // A folder made here is nested in School, and can be opened in turn.
        app.element("move.newFolder").tap()
        let field = app.element("newFolder.name")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("Labs")
        app.element("newFolder.create").tap()
        let labs = app.element("move.destination.School/Labs")
        XCTAssertTrue(labs.waitForExistence(timeout: 10))
        labs.tap()
        XCTAssertTrue(app.navigationBars["Labs"].waitForExistence(timeout: 5))
        let confirm = app.element("move.confirm")
        XCTAssertTrue(confirm.label.contains("Labs"), confirm.label)
        confirm.tap()

        XCTAssertTrue(app.element("notebook.Biology").waitForNonExistence(timeout: 10))
        let undo = app.element("move.undo")
        XCTAssertTrue(undo.waitForExistence(timeout: 5))
        undo.tap()
        XCTAssertTrue(app.element("notebook.Biology").waitForExistence(timeout: 10))
        XCTAssertTrue(undo.waitForNonExistence(timeout: 5))
    }

    /// Where the item already is, the button cannot move it.
    func testMoveButtonDisabledInCurrentFolder() {
        XCUIDevice.shared.orientation = .landscapeLeft
        launchSeeded()
        app.element("notebook.Biology.menu").tap()
        app.menuItem("docmenu.move", label: "Move to Folder").tap()
        let confirm = app.element("move.confirm")
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        XCTAssertFalse(confirm.isEnabled)
        app.element("move.cancel").tap()
        XCTAssertTrue(app.element("notebook.Biology").waitForExistence(timeout: 5))
    }
}
