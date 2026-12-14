import XCTest

/// A folder opened by a tap lays out like Documents, nothing in the library moves
/// when + New or select mode opens, and the hidden sidebar turns into top tabs (sidebar-adaptable).
@MainActor
final class LibraryLayoutUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    private func launch(_ extra: [String] = []) {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibSeedLibrary", "showcase", "-NibAppearance", "dark",
                                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryS"] + extra
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 20))
    }

    /// m01: the filter row, + New and every cover sit inside the page, right of the sidebar.
    private func assertPageFits(left: CGFloat, file: StaticString = #filePath, line: UInt = #line) {
        let width = app.windows.firstMatch.frame.width
        let filter = app.element("library.filter")
        XCTAssertTrue(filter.waitForExistence(timeout: 10), file: file, line: line)
        XCTAssertGreaterThan(filter.frame.minX, left, "filter row under the sidebar", file: file, line: line)
        XCTAssertLessThanOrEqual(app.element("library.new").frame.maxX, width, "+ New cut off", file: file, line: line)
        XCTAssertLessThanOrEqual(app.element("library.viewOptions").frame.maxX, width, file: file, line: line)
        for cover in [app.element("notebook.History"), app.element("notebook.Literature")] {
            XCTAssertTrue(cover.waitForExistence(timeout: 10), file: file, line: line)
            XCTAssertGreaterThan(cover.frame.minX, left, "\(cover) under the sidebar", file: file, line: line)
            XCTAssertLessThanOrEqual(cover.frame.maxX, width, file: file, line: line)
        }
    }

    func testTappedFolderLaysOutLikeDocuments() {
        launch()
        let filterX = app.element("library.filter").frame.minX
        let newX = app.element("library.new").frame.maxX
        app.element("folder.School").tap()
        XCTAssertTrue(app.navigationBars["School"].waitForExistence(timeout: 10))
        assertPageFits(left: app.element("sidebar.documents").frame.maxX)
        // The same column as the Documents root: the control row did not shift.
        XCTAssertEqual(app.element("library.filter").frame.minX, filterX, accuracy: 1)
        XCTAssertEqual(app.element("library.new").frame.maxX, newX, accuracy: 1)
    }

    /// Pressing + New keeps the large title and the control row where they were.
    func testNewPanelMovesNothing() {
        launch()
        let title = app.staticTexts["Documents"].firstMatch
        let titleY = title.frame.minY
        let filterY = app.element("library.filter").frame.minY
        app.element("library.new").tap()
        XCTAssertTrue(app.element("library.new.notebook").waitForExistence(timeout: 5))
        XCTAssertEqual(app.element("library.filter").frame.minY, filterY, accuracy: 1)
        XCTAssertEqual(app.staticTexts["Documents"].firstMatch.frame.minY, titleY, accuracy: 1)
    }

    /// Select mode puts its action row where the large title was: the control row stays.
    func testSelectModeKeepsControlRow() {
        launch()
        let filterY = app.element("library.filter").frame.minY
        let coverY = app.element("notebook.Biology").frame.minY
        app.element("library.viewOptions").tap()
        app.menuItem("library.select", label: "Select").tap()
        XCTAssertTrue(app.element("selection.done").waitForExistence(timeout: 5))
        XCTAssertEqual(app.element("library.filter").frame.minY, filterY, accuracy: 1)
        XCTAssertEqual(app.element("notebook.Biology").frame.minY, coverY, accuracy: 1)
        app.element("selection.done").tap()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 5))
        XCTAssertEqual(app.element("library.filter").frame.minY, filterY, accuracy: 1)
    }

    /// The hidden sidebar is a bar of tabs at the top; Favorites switches there, and a folder fits.
    func testHiddenSidebarShowsTopTabs() {
        launch(["-NibSidebarHidden", "YES"])
        let favorites = app.buttons["Favorites"].firstMatch
        XCTAssertTrue(favorites.waitForExistence(timeout: 5))
        // A tab in the bar at the top, not a sidebar row (those start at y 78 under the toggle). The
        // launch hides the sidebar just after the first frame.
        let inTopBar = expectation(for: NSPredicate { _, _ in favorites.frame.minY < 60 }, evaluatedWith: nil)
        wait(for: [inTopBar], timeout: 5)
        app.element("folder.School").tap()
        XCTAssertTrue(app.navigationBars["School"].waitForExistence(timeout: 10))
        assertPageFits(left: 0)
        favorites.tap()
        XCTAssertTrue(app.navigationBars["Favorites"].waitForExistence(timeout: 5))
    }
}
