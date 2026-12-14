import XCTest

/// C2 (test harness reliability): tool popovers seemed to stay up after the first tap outside (POPOVER-RETAP in
/// ToolPopoverSlidersUITests). Under load the tap lands and the popover goes seconds later (`UITestWaits.swift`).
/// This opens and closes the pen, highlighter and tape popovers 18 times in one launch with the shared helper, one tap
/// outside each and no second tap, and logs how long each close took.
@MainActor
final class PopoverDismissUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibTestHooks", "-NibAnyInput", "-NibAppearance", "dark", "-NibCoaches", "off",
                                "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>", "-editorShapeTool", "<7b7d>"]
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 20))
        app.element("library.new").tap()
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let name = app.element("newNotebook.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Popovers")
        app.element("newNotebook.template.grid").tap()
        XCTAssertTrue(app.setSwitch("newNotebook.coverToggle", on: false))
        app.element("newNotebook.create").tap()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 20))
        settle(1)
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testOneTapOutsideClosesToolPopovers() {
        var misses: [String] = []
        var closes = 0
        for round in 0..<6 {
            app.typeKey("p", modifierFlags: [])
            settle(0.5)
            open("tool.pen", until: "pen.tipFlatness")
            if let m = close("popover.penType", round) { misses.append(m) }
            closes += 1

            app.element("tool.highlighter").tap()
            settle(0.5)
            open("tool.highlighter", until: "highlighter.stabilization")
            toggle(app.switches["highlighter.straightLine"])
            if let m = close("popover.inkOptions", round) { misses.append(m) }
            closes += 1

            app.element("tool.tape").tap()
            settle(0.5)
            open("tool.tape", until: "tape.straight")
            toggle(app.switches["tape.straight"])
            if let m = close("popover.tapeOptions", round) { misses.append(m) }
            closes += 1
        }
        print("POPOVER-SUMMARY closes=\(closes) misses=\(misses.count)")
        XCTAssertEqual(misses, [], "first taps outside that left the popover up, of \(closes)")
    }

    /// Taps a switch and waits until its value changed.
    private func toggle(_ sw: XCUIElement) {
        let was = sw.value as? String
        sw.tap()
        XCTAssertNotEqual(sw.waitForValueChange(from: was), was, "\(sw) did not switch")
    }

    private func open(_ button: String, until id: String) {
        app.openPopover(app.element(button), until: app.element(id))
    }

    /// One tap outside with the shared helper (no second tap); returns a description when the popover stayed up.
    private func close(_ id: String, _ round: Int) -> String? {
        let t0 = Date()
        let closed = app.closePopover(app.element(id), tapAt: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.85)))
        print(String(format: "POPOVER-CLOSE %@ round %d closed=%d after %.1f s", id, round, closed ? 1 : 0, Date().timeIntervalSince(t0)))
        settle(0.5)
        return closed ? nil : "\(id) round \(round)"
    }

    private func settle(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
}
