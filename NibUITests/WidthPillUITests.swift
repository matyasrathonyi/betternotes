import XCTest

/// Width pill: while a finger holds a width slider's knob it grows upward into a tall pill
/// with the width's dot near its top, and shrinks back on lift. A real finger drag (held before the lift) on the pen's
/// and the pencil's Stroke Settings slider, in light and dark. The app's DEBUG probe (`popovers` verb) counts the
/// pills shown, says whether one is on screen and gives its grown size and how far its bottom sits under the track
/// (`52x88+22`: 104 x 176 px at 2x with its bottom 44 px under the track). It also counts page
/// rebuilds and popover moves: the menu must not flash while dragging.
///
/// The `Shots` tests launch with `-NibWidthPillHold` (the pill stays after the lift) and write rest and drag
/// screenshots to `NIB_PILL_SHOTS` when it is set (`TEST_RUNNER_NIB_PILL_SHOTS`).
@MainActor
final class WidthPillUITests: XCTestCase {
    var app: XCUIApplication!

    private var light: Bool { name.contains("Light") }
    private var holds: Bool { name.contains("Shots") }

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibTestHooks", "-NibAnyInput", "-NibAppearance", light ? "light" : "dark", "-NibCoaches", "off",
                                "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>", "-editorShapeTool", "<7b7d>"]
            + (holds ? ["-NibWidthPillHold"] : [])
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 20))
        app.element("library.new").tap()
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let name = app.element("newNotebook.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Pill")
        app.element("newNotebook.template.grid").tap()
        XCTAssertTrue(app.setSwitch("newNotebook.coverToggle", on: false))
        app.element("newNotebook.create").tap()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 20))
        waitForStatus("pages=1;")
        settle(1)
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testPillWhileDraggingDark() { pillWhileDragging() }
    func testPillWhileDraggingLight() { pillWhileDragging() }
    func testPillShotsDark() { shots() }
    func testPillShotsLight() { shots() }

    /// Pen, then pencil: the pill shows during the drag at the measured size, is gone after the lift, and the popover
    /// neither rebuilds nor moves.
    private func pillWhileDragging() {
        for tool in ["pen", "pencil"] {
            selectTool(tool)
            let before = probe()
            let slider = openThickness()
            let popover = app.element("popover.thickness")
            let frame = popover.frame
            let label = app.element("thickness.value").label
            dragKnob(slider, to: 0.85)
            XCTAssertNotEqual(app.element("thickness.value").label, label, "\(tool): the width did not change")
            assertSame(popover.frame, frame, "\(tool): the popover moved or resized")
            closePopover()
            let after = probe()
            XCTAssertEqual(delta(before, after, "pills"), 1, "\(tool): no pill while dragging: \(before) to \(after)")
            XCTAssertEqual(after["pillUp"], "0", "\(tool): the pill stayed after the lift: \(after)")
            XCTAssertEqual(after["pill"], "52x88+22", "\(tool): the pill's size: \(after)")
            XCTAssertEqual(delta(before, after, "rebuilds"), 0, "\(tool): the page was rebuilt (the menu flashes): \(before) to \(after)")
            XCTAssertEqual(delta(before, after, "moves"), 0, "\(tool): the popover moved during the drag: \(before) to \(after)")
        }
    }

    /// Rest and drag screenshots of the pen's and the pencil's Stroke Settings (the pill held after the lift).
    private func shots() {
        let look = light ? "light" : "dark"
        for tool in ["pen", "pencil"] {
            selectTool(tool)
            let slider = openThickness()
            shot("\(tool)-rest-\(look)")
            dragKnob(slider, to: 0.5)
            shot("\(tool)-drag-\(look)")
            closePopover()
            XCTAssertEqual(probe()["pillUp"], "0", "\(tool): the held pill outlived its popover")
        }
    }

    // MARK: Helpers

    private func selectTool(_ tool: String) {
        app.typeKey("p", modifierFlags: [])
        waitForStatus("tool=pen;")
        if tool != "pen" {
            let button = app.element("tool.\(tool)")
            XCTAssertTrue(button.waitForExistence(timeout: 5))
            button.tap()
            waitForStatus("tool=\(tool);")
        }
        settle(0.5)
    }

    /// Opens Stroke Settings from the selected width slot.
    private func openThickness() -> XCUIElement {
        let slot = (0..<3).map { app.element("options.width.\($0)") }.first { ($0.value as? String) == "1" }
        XCTAssertNotNil(slot, "no selected width slot")
        slot?.tap()
        let slider = app.sliders["thickness.slider"]
        XCTAssertTrue(slider.waitForExistence(timeout: 5), "Stroke Settings did not open")
        settle(0.8)
        return slider
    }

    /// Presses on the knob, drags it to `to` (0...1) and holds 0.6 s before the lift, like a finger.
    private func dragKnob(_ slider: XCUIElement, to: Double) {
        // The knob's centre runs from about 4.5% to 95.5% of the slider's width.
        func x(_ v: Double) -> Double { 0.045 + 0.91 * v }
        let a = slider.coordinate(withNormalizedOffset: CGVector(dx: x(Double(slider.normalizedSliderPosition)), dy: 0.5))
        let b = slider.coordinate(withNormalizedOffset: CGVector(dx: x(to), dy: 0.5))
        a.press(forDuration: 0.3, thenDragTo: b, withVelocity: 150, thenHoldForDuration: 0.6)
        settle(0.6)
    }

    private func closePopover() {
        app.closePopover(app.element("popover.thickness"), tapAt: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.85)))
        settle(0.5)
    }

    private func probe() -> [String: String] {
        var out: [String: String] = [:]
        for part in command("popovers").split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2 { out[kv[0]] = kv[1] }
        }
        return out
    }

    private func delta(_ a: [String: String], _ b: [String: String], _ key: String) -> Int {
        (Int(b[key] ?? "") ?? -1000) - (Int(a[key] ?? "") ?? 0)
    }

    /// Types a `debug.cmd` command and returns the editor's answer.
    private func command(_ text: String) -> String {
        let field = app.element("debug.cmd")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let answer = app.element("debug.answer")
        let before = (answer.value as? String) ?? ""
        field.tap()
        field.typeText(text + "\n")
        let end = Date().addingTimeInterval(2)
        while ((answer.value as? String) ?? "") == before, Date() < end { Thread.sleep(forTimeInterval: 0.1) }
        if app.keyboards.count > 0, app.element("debug.refresh").exists { app.element("debug.refresh").tap() }
        settle(0.4)
        return (answer.value as? String) ?? ""
    }

    private func assertSame(_ a: CGRect, _ b: CGRect, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        let same = abs(a.minX - b.minX) <= 1 && abs(a.minY - b.minY) <= 1 && abs(a.width - b.width) <= 1
            && abs(a.height - b.height) <= 1
        XCTAssertTrue(same, "\(message): \(b) to \(a)", file: file, line: line)
    }

    private func waitForStatus(_ fragment: String, timeout: TimeInterval = 10) {
        let predicate = NSPredicate(format: "value CONTAINS %@", fragment)
        let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: app.element("debug.status"))],
                                      timeout: timeout)
        XCTAssertEqual(result, .completed, "expected \(fragment), status is \((app.element("debug.status").value as? String) ?? "")")
    }

    private func settle(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    private func shot(_ name: String) {
        let screen = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: screen)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_PILL_SHOTS"] else { return }
        try? screen.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }
}
