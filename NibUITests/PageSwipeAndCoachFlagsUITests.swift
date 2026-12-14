import XCTest

/// One horizontal swipe turns at most one page, and `-NibCoaches on` starts coach
/// tests clean even when an earlier run saved the Text tool hint as closed.
@MainActor
final class PageSwipeAndCoachFlagsUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    private func launchPaging() {
        app = XCUIApplication()
        let hex = #"{"scrollDirection":"horizontal"}"#.utf8.map { String(format: "%02x", $0) }.joined()
        app.launchArguments = ["-NibStorageRoot", "w12b-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                               "-NibAppearance", "dark", "-NibOpenNotebook", "Biology", "-NibTestHooks",
                               "-NibPencilOnly", "-editorPreferences", "<\(hex)>", "-NibCoaches", "off"]
        app.launch()
        XCTAssertTrue(app.element("canvas.0").waitForExistence(timeout: 25), "the notebook did not open")
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 10))
        settle(1.5)
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private var page: String {
        settle(2)
        app.element("debug.refresh").tap()
        let s = (app.element("debug.status").value as? String) ?? ""
        guard let r = s.range(of: "page=") else { return "" }
        return String(s[r.upperBound...].prefix { $0 != ";" })
    }

    private func swipe(from a: CGFloat, to b: CGFloat) {
        let window = app.windows.firstMatch
        window.coordinate(withNormalizedOffset: CGVector(dx: a, dy: 0.55))
            .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: b, dy: 0.56)),
                   withVelocity: .fast, thenHoldForDuration: 0)
    }

    /// A long fast swipe (about 480 pt in landscape: the next page is under the centre before the
    /// finger lifts) turns one page, forwards and back.
    func testLongFastSwipeTurnsOnePage() {
        launchPaging()
        XCTAssertEqual(page, "0")
        swipe(from: 0.8, to: 0.4)
        XCTAssertEqual(page, "1", "a long swipe should turn exactly one page")
        swipe(from: 0.8, to: 0.4)
        XCTAssertEqual(page, "2", "a second long swipe should turn exactly one more page")
        swipe(from: 0.2, to: 0.6)
        XCTAssertEqual(page, "1", "a long swipe back should turn exactly one page")
        // A short flick still turns one page.
        swipe(from: 0.6, to: 0.45)
        XCTAssertEqual(page, "2", "a short flick should turn one page")
    }

    private func launchText(_ steps: String) {
        app = XCUIApplication()
        app.launchArguments = ["-NibCoaches", "on", "-editorPreferences", "<7b7d>",
                               "-NibStorageRoot", "w12b-coach-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                               "-NibAppearance", "dark", "-NibOpenNotebook", "Biology",
                               "-NibSceneSteps", "tap:tool.writing;key:pen;wait:0.6;" + steps + ";objects:done"]
        app.launch()
        XCTAssertTrue(app.element("scene.done").waitForExistence(timeout: 40), "scene steps did not finish")
    }

    /// A device where the hint was closed once (saved for good) still shows it under `-NibCoaches on`.
    func testCoachesOnForgetsSavedClosedFlags() {
        launchText("tap:tool.text;wait:0.8")
        let coach = app.element("text.coach")
        XCTAssertTrue(coach.waitForExistence(timeout: 10))
        app.element("tip.gotIt").tap()
        settle(0.8)
        XCTAssertFalse(coach.isHittable, "Close did not hide the hint")
        app.terminate()
        // The close is saved; the next coach test must still start clean.
        launchText("tap:tool.text;wait:0.8")
        XCTAssertTrue(app.element("text.coach").waitForExistence(timeout: 10),
                      "-NibCoaches on kept the saved closed flag")
        // One tip at a time: the pin coach follows the text tip.
        app.element("tip.gotIt").tap()
        XCTAssertTrue(app.element("coach.pin").waitForExistence(timeout: 5))
    }
}
