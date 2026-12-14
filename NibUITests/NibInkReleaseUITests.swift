import XCTest

/// Nib Ink in every build: run against a plain Release build (no DEBUG, no NIB_INK, so no
/// test hooks): a new notebook, a ball pen stroke with a real finger path, close and reopen from the library,
/// the stroke is on screen both times. The Mac-side check reads the page's `.nibink` from the simulator and
/// counts its strokes (before this change, Release drew PencilKit, which a page does not store: nothing came back).
/// Uses the simulator's own library (Release ignores `-NibStorageRoot`); the notebook name is unique per run.
@MainActor
final class NibInkReleaseUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testReleaseBuildStrokeSurvivesCloseAndReopen() throws {
        app = XCUIApplication()
        app.launchArguments = ["-libraryViewMode", "grid", "-librarySort", "modified"]
        app.launch()
        let title = "Release Ink \(UUID().uuidString.prefix(6))"
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 30))
        // A first launch asks about a notebook import.
        let notNow = app.element("welcome.notNow")
        if notNow.waitForExistence(timeout: 3) { notNow.tap(); settle(1) }
        app.element("library.new").tap()
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let name = app.element("newNotebook.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText(title)
        app.element("newNotebook.template.grid").tap()
        _ = app.setSwitch("newNotebook.coverToggle", on: false)
        app.element("newNotebook.create").tap()
        let canvas = app.element("canvas.0")
        XCTAssertTrue(canvas.waitForExistence(timeout: 30), "the editor did not open")
        settle(2)
        closeHints()
        PathGesture.window = app.windows.firstMatch.frame
        let blank = pixels(canvas)
        app.typeKey("p", modifierFlags: [])
        settle(0.6)
        closeHints()
        let f = canvas.frame.intersection(app.windows.firstMatch.frame)
        func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: f.minX + f.width * x, y: f.minY + f.height * y) }
        try PathGesture.draw([p(0.2, 0.35), p(0.4, 0.37), p(0.6, 0.33), p(0.8, 0.36)], duration: 0.6)
        settle(2)
        let drawn = pixels(canvas)
        shot("release-1-drawn")
        XCTAssertGreaterThan(drawn - blank, 100, "no stroke on the page (\(blank) then \(drawn) dark pixels)")
        print("[nibink-release] title=\(title) blank=\(blank) drawn=\(drawn)")

        let close = app.element("editor.close")
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        close.tap()
        let tile = app.element("notebook.\(title)")
        XCTAssertTrue(tile.waitForExistence(timeout: 20), "the notebook is not in the library")
        settle(2)
        tile.tap()
        XCTAssertTrue(canvas.waitForExistence(timeout: 30))
        settle(3)
        closeHints()
        let reopened = pixels(canvas)
        shot("release-2-reopened")
        print("[nibink-release] reopened=\(reopened)")
        XCTAssertGreaterThan(reopened - blank, 100, "the stroke did not come back (\(blank) blank, \(reopened) now)")
        XCTAssertLessThan(abs(reopened - drawn), max(80, drawn / 20), "the page changed: \(drawn) then \(reopened)")
        app.element("editor.close").tap()
        settle(2)
    }

    private func pixels(_ canvas: XCUIElement) -> Int { PenAndShapeToolsUITests.darkPixels(canvas.screenshot().image) }

    private func closeHints() {
        let close = app.element("tip.gotIt")
        if close.waitForExistence(timeout: 1) { close.tap(); settle(0.6) }
    }

    private func settle(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
