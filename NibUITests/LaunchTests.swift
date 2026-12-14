import XCTest

final class LaunchTests: XCTestCase {
    @MainActor
    func testLaunchShowsLibrary() throws {
        let app = XCUIApplication.freshLibrary()
        app.launch()
        XCTAssertTrue(app.navigationBars["Documents"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.element("library.empty").waitForExistence(timeout: 10))
    }
}
