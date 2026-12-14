import XCTest

/// The pencil's thickness offers only 0.3,
/// 0.9 and 1.5 mm. A drag on Stroke Settings' slider lands on one of them, and the slider ends at 1.5 mm. VoiceOver's
/// adjust steps between them. (No pencil draws with PencilKit, so it has no test here.)
@MainActor
final class PencilSizesUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    /// Nib Ink pencil: drags land on the three sizes and the end is 1.5 mm.
    func testPencilThicknessSnapsToSlotSizes() {
        open()
        let seen = dragThickness()
        XCTAssertEqual(seen.last, "1.5 mm", "the slider's end is not 1.5 mm: \(seen)")
        XCTAssertGreaterThanOrEqual(Set(seen).count, 2, "the thickness did not change: \(seen)")
        shot("pencil-sizes")
    }

    /// VoiceOver's adjust on the pencil's thickness slider (`a11ystep` runs it on the slider as Stroke Settings
    /// sets it up): up three times from 0.3 mm, then down once. `TEST_RUNNER_NIB_A11Y_OLD=1`: UISlider's own adjust,
    /// which the snap pulled back to 0.3 mm (the test fails).
    func testVoiceOverAdjustStepsBetweenPencilSizes() {
        open()
        let old = ProcessInfo.processInfo.environment["NIB_A11Y_OLD"] == "1"
        let answer = command(old ? "a11ystep old" : "a11ystep")
        print("PENCIL-SIZES \(answer)")
        XCTAssertEqual(answer, "a11ystep=4,7,7,4", "VoiceOver's adjust did not step 0.3 > 0.9 > 1.5 (end) > 0.9 mm")
    }

    // MARK: Helpers

    private func open() {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibTestHooks", "-NibAnyInput", "-NibAppearance", "dark", "-NibCoaches", "off",
                                "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>"]
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 20))
        app.element("library.new").tap()
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let name = app.element("newNotebook.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Pencil sizes")
        app.element("newNotebook.template.grid").tap()
        XCTAssertTrue(app.setSwitch("newNotebook.coverToggle", on: false))
        app.element("newNotebook.create").tap()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 20))
    }

    /// Opens the pencil's Stroke Settings and drags its slider four times; returns the readout after each.
    private func dragThickness() -> [String] {
        app.typeKey("p", modifierFlags: [])
        let pencil = app.element("tool.pencil")
        XCTAssertTrue(pencil.waitForExistence(timeout: 5))
        pencil.tap()
        let slot = (0..<3).map { app.element("options.width.\($0)") }.first { ($0.value as? String) == "1" }
        XCTAssertNotNil(slot, "no selected width slot")
        guard let slot else { return [] }
        slot.tap()
        let slider = app.sliders["thickness.slider"]
        XCTAssertTrue(slider.waitForExistence(timeout: 5), "Stroke Settings did not open")
        let sizes = ["0.3 mm", "0.9 mm", "1.5 mm"]
        var seen: [String] = []
        for (from, to) in [(0.5, 0.62), (0.3, 0.05), (0.2, 0.42), (0.4, 1.0)] {
            let a = slider.coordinate(withNormalizedOffset: CGVector(dx: from, dy: 0.5))
            let b = slider.coordinate(withNormalizedOffset: CGVector(dx: to, dy: 0.5))
            a.press(forDuration: 0.3, thenDragTo: b, withVelocity: 150, thenHoldForDuration: 0.3)
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
            let shown = app.element("thickness.value").label
            seen.append(shown)
            XCTAssertTrue(sizes.contains(shown), "the pencil's thickness landed on \(shown), not on 0.3, 0.9 or 1.5 mm")
        }
        return seen
    }

    /// Types a `debug.cmd` command and returns the editor's answer.
    private func command(_ text: String) -> String {
        let field = app.element("debug.cmd")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let answer = app.element("debug.answer")
        let before = (answer.value as? String) ?? ""
        field.tap()
        field.typeText(text + "\n")
        let end = Date().addingTimeInterval(3)
        while ((answer.value as? String) ?? "") == before, Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        return (answer.value as? String) ?? ""
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
