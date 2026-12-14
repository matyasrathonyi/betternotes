import XCTest

/// The ball pen draws an even line, so tip sharpness, pressure and flatness have no place in its options: the ball
/// pen's options show Stroke
/// Stabilization only, and the fountain and brush pens all four sliders, wherever pen options appear (the notebook's
/// and the whiteboard's pen popover). No test hooks: it runs on the Release (field) configuration too.
@MainActor
final class PenOptionsUITests: XCTestCase {
    var app: XCUIApplication!
    static let feelSliders = ["pen.tipSharpness", "pen.pressure", "pen.tipFlatness"]

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAppearance", "dark", "-NibCoaches", "off", "-editorPreferences", "<7b7d>"]
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 20))
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testPenSlidersPerPenInTheNotebook() {
        app.element("library.new").tap()
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let name = app.element("newNotebook.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Pen options")
        app.element("newNotebook.template.grid").tap()
        XCTAssertTrue(app.setSwitch("newNotebook.coverToggle", on: false))
        app.element("newNotebook.create").tap()
        checkPenPopover("notebook")
    }

    func testPenSlidersPerPenOnTheWhiteboard() {
        app.element("library.new").tap()
        app.menuItem("library.new.whiteboard", label: "Whiteboard").tap()
        XCTAssertTrue(app.element("board.canvas").waitForExistence(timeout: 20), "New > Whiteboard did not open a board")
        checkPenPopover("whiteboard")
    }

    // MARK: Helpers

    /// Picks each pen in the pen popover and checks its sliders, then closes and reopens it on the ball pen.
    private func checkPenPopover(_ place: String) {
        openPenPopover(place)
        for type in ["fountain", "ball", "brush", "ball", "fountain", "ball"] {
            app.element("penType.\(type)").tap()
            settle(0.8)
            expectSliders(for: type, "\(place), \(type) picked in the popover")
        }
        shot("\(place)-ball")
        close()
        openPenPopover(place)
        expectSliders(for: "ball", "\(place), popover reopened on the ball pen")
        shot("\(place)-ball-reopened")
        close()
    }

    private func expectSliders(for type: String, _ context: String) {
        XCTAssertTrue(app.sliders["pen.stabilization"].waitForExistence(timeout: 5), "\(context): no Stroke Stabilization")
        for id in Self.feelSliders {
            if type == "ball" {
                XCTAssertFalse(app.sliders[id].exists, "\(context): the ball pen shows \(id)")
            } else {
                XCTAssertTrue(app.sliders[id].exists, "\(context): the \(type) pen has no \(id)")
            }
        }
    }

    private func openPenPopover(_ place: String) {
        // The pen chip is in the options bar while a writing tool is selected; the top bar's writing tools button
        // selects one (a fresh library may start on another tool).
        let pen = app.element("tool.pen")
        if !pen.waitForExistence(timeout: 5) {
            let writing = app.element("tool.writing")
            XCTAssertTrue(writing.waitForExistence(timeout: 15), "\(place): no writing tools button")
            writing.tap()
            if !pen.waitForExistence(timeout: 3) { app.typeKey("p", modifierFlags: []) }
        }
        XCTAssertTrue(pen.waitForExistence(timeout: 10), "\(place): no pen button")
        for _ in 0..<3 {
            pen.tap()
            if app.element("penType.ball").waitForExistence(timeout: 2.5) { return }
        }
        XCTFail("\(place): the pen popover did not open")
    }

    private func close() {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.85)).tap()
        settle(1)
        if app.element("penType.ball").exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.85)).tap()
            settle(1)
        }
    }

    private func settle(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
