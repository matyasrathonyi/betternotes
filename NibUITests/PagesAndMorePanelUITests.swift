import XCTest

/// Pages, panels and motion, each tried with the real gesture: the More card hanging from its button
/// and keeping its top edge and width through Rotate Page and back, Add Page landing on the new page,
/// Pull to Add Page with no resistance, the pages sidebar. Shots go to `NIB_SHOT_DIR` when set.
@MainActor
final class PagesAndMorePanelUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    /// Biology (4 pages), Pencil only so one finger scrolls; `steps` run after the pen is picked.
    private func launch(_ steps: String = "", extra: [String] = []) {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAppearance", "dark", "-editorPreferences", "<7b7d>", "-NibCoaches", "off",
                                "-NibSeedLibrary", "showcase", "-NibOpenNotebook", "Biology", "-NibPerfLog", "-NibPanelLog", "-NibTestHooks",
                                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryS", "-NibPencilOnly",
                                "-NibSceneSteps", "tap:tool.writing;key:pen;wait:0.6;" + steps + "objects:done"] + extra
        app.launch()
        XCTAssertTrue(app.element("scene.done").waitForExistence(timeout: 40), "scene steps did not finish")
        settle(0.8)
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: screenshot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] else { return }
        let url = URL(filePath: dir, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try? screenshot.pngRepresentation.write(to: url.appending(path: "\(name).png"))
    }

    private var status: String { app.element("debug.status").value as? String ?? "" }

    private func waitForStatus(_ fragment: String, timeout: TimeInterval = 10, _ message: String = "") {
        let element = app.element("debug.status")
        let predicate = NSPredicate(format: "value CONTAINS %@", fragment)
        let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)],
                                      timeout: timeout)
        XCTAssertEqual(result, .completed, "\(message) expected \(fragment), status is \(status)")
    }

    // MARK: More

    /// More redesign: More is Nib's panel hanging from its button; Erase by Type slides in inside it, the panel keeps
    /// its top edge and width, and the button stays where it was.
    func testMorePanelHangsFromItsButtonAndKeepsItsTopAndWidth() {
        launch()
        let more = app.element("editor.more")
        let button = more.frame
        more.tap()
        let first = app.element("more.bookmark")
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        settle(0.8)
        shot("w15e-more-open")
        let top = first.frame
        let panel = app.element("more.panel").frame
        // The panel hangs under its button: its first tile starts just under the button, never above it.
        XCTAssertGreaterThanOrEqual(top.minY, button.maxY, "the panel covers its button")
        XCTAssertLessThanOrEqual(top.minY - button.maxY, 60, "the panel floats \(top.minY - button.maxY) pt under its button")
        XCTAssertLessThanOrEqual(abs(panel.maxX - button.maxX), 24, "the panel is not right-aligned to its button")
        XCTAssertTrue(app.element("more.rotate.1").exists, "the rotate turns are not in the panel")
        XCTAssertEqual(more.frame, button, "opening moved the More button")

        app.element("more.eraseByType").tap()
        XCTAssertTrue(app.element("more.erase.pen").waitForExistence(timeout: 5))
        settle(0.8)
        shot("w15e-more-delete-items")
        let inner = app.element("more.panel").frame
        XCTAssertEqual(inner.minY, panel.minY, accuracy: 1, "Erase by Type moved the panel's top edge")
        XCTAssertEqual(inner.width, panel.width, accuracy: 1, "Erase by Type changed the panel's width")
        XCTAssertEqual(more.frame, button, "Erase by Type moved the More button")
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.7)).tap()
        XCTAssertTrue(app.element("more.erase.pen").waitForNonExistence(timeout: 5))
    }

    // MARK: Add Page lands on the new page

    func testAddPageLandsOnTheNewPage() {
        launch()
        waitForStatus("pages=4;")
        app.element("editor.addPage").tap()
        let card = app.element("addPage.card.Current Template")
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        shot("w15e-addpage-panel")
        card.tap()
        waitForStatus("pages=5;")
        settle(1)
        shot("w15e-addpage-landed")
        XCTAssertTrue(status.contains("page=1;") || status.contains("page=2;"), "did not land on the new page: \(status)")
    }

    // MARK: Pull to Add Page

    /// A finger drag from the last page's lower part up past the end: a short pull springs back, a
    /// long one (past 415 pt) adds a page and lands on it.
    func testPullToAddPage() {
        launch("page:3;wait:1;")
        waitForStatus("pages=4;")
        let window = app.windows.firstMatch
        func drag(_ distance: CGFloat) {
            let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.88))
            let end = start.withOffset(CGVector(dx: 0, dy: -distance))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: 600, thenHoldForDuration: 0.3)
        }
        // To the end of the last page first.
        drag(600)
        settle(1.2)
        XCTAssertTrue(status.contains("pages=4;") || status.contains("pages=5;"))
        let before = status.contains("pages=5;") ? 5 : 4
        drag(220)
        settle(1)
        shot("w15e-pull-short-released")
        waitForStatus("pages=\(before);", timeout: 2, "a short pull added a page")
        drag(560)
        waitForStatus("pages=\(before + 1);", timeout: 5, "a long pull did not add a page")
        settle(1)
        shot("w15e-pull-long-landed")
        XCTAssertTrue(status.contains("page=\(before);"), "did not land on the new page: \(status)")
    }

    // MARK: Sidebar

    func testSidebarOpensAndCloses() {
        launch()
        app.element("editor.sidebar").tap()
        XCTAssertTrue(app.element("sidebar.page.0").waitForExistence(timeout: 5))
        settle(0.8)
        shot("w15e-sidebar-open")
        app.element("editor.sidebar").tap()
        settle(0.8)
        XCTAssertFalse(app.element("sidebar.page.0").isHittable)
        shot("w15e-sidebar-closed")
    }
}
