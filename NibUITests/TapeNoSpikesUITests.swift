import XCTest

/// Tape drew spikes while drawing: a wide
/// strip drawn in tight loops, held before the lift. The DEBUG verb `tapeedge` measures the
/// last live frame's drawn edge with the live layer's own join: it must stay within half the strip's width.
///
/// `NIB_OLD_TAPE=1` (test runner environment) launches with `-NibTapeMiterEdge`, the old miter edge: the test fails.
/// `NIB_SHOT_DIR` writes `tape-live-marker` when the held stroke starts, for a host screenshot of the live strip.
@MainActor
final class TapeNoSpikesUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication.freshLibrary()
        let old = ProcessInfo.processInfo.environment["NIB_OLD_TAPE"] == "1" ? ["-NibTapeMiterEdge"] : []
        app.launchArguments += ["-NibTestHooks", "-NibAnyInput", "-NibAppearance", "dark", "-NibCoaches", "off",
                                "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>", "-editorShapeTool", "<7b7d>"] + old
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 20))
        app.element("library.new").tap()
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let name = app.element("newNotebook.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Tape")
        app.element("newNotebook.template.grid").tap()
        XCTAssertTrue(app.setSwitch("newNotebook.coverToggle", on: false))
        app.element("newNotebook.create").tap()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 20))
        waitForStatus("pages=1;")
        PathGesture.window = app.windows.firstMatch.frame
        settle(1)
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testWideTapeInTightLoopsHasNoSpikes() throws {
        app.typeKey("a", modifierFlags: [])
        waitForStatus("tool=tape;")
        // The widest tape slot width (60 page points), as wide as the reported strip.
        XCTAssertTrue(command("width 60").contains("tool=tape"))
        let canvas = app.element("canvas.0")
        XCTAssertTrue(canvas.waitForExistence(timeout: 10))
        let f = canvas.frame.intersection(app.windows.firstMatch.frame)
        // Five tight loops left to right (radius 22 to 28 screen points: tighter than the strip is wide).
        let loops = (0...300).map { i -> CGPoint in
            let u = Double(i) / 300
            let a = u * 2 * .pi * 5
            return CGPoint(x: f.minX + f.width * (0.25 + 0.3 * u) + 22 * cos(a), y: f.minY + f.height * 0.45 + 28 * sin(a))
        }
        if let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? Data().write(to: URL(filePath: dir).appending(path: "tape-live-marker"))
        }
        try PathGesture.draw(loops, duration: 2.5, hold: 2.5)
        settle(1)
        waitForStatus("tape=1;")
        shot("tape-loops-finished")
        let edge = command("tapeedge")
        let over = Double(edge.split(separator: ";").first { $0.hasPrefix("tapeEdge=") }?.dropFirst(9) ?? "") ?? .infinity
        XCTAssertLessThanOrEqual(over, 0.6, "the live strip's edge reaches past the strip (spikes): \(edge)")
        XCTAssertTrue(edge.contains("join=round"), edge)
    }

    // MARK: Helpers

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

    private func waitForStatus(_ fragment: String, timeout: TimeInterval = 10) {
        let predicate = NSPredicate(format: "value CONTAINS %@", fragment)
        let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: app.element("debug.status"))],
                                      timeout: timeout)
        XCTAssertEqual(result, .completed, "expected \(fragment), status is \((app.element("debug.status").value as? String) ?? "")")
    }

    private func settle(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    private func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: screenshot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] else { return }
        try? screenshot.pngRepresentation.write(to: URL(filePath: dir).appending(path: "\(name).png"))
    }
}
