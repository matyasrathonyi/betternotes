import XCTest

/// The snap zoom is display-link driven (`FrameAnimator`). This runs the width snap
/// (on Nib Ink, the only engine) and logs each snap's pacing (`zanim=` frames / refreshes
/// missed / largest gap ms / step cost p50 / max ms) as `ZANIM <label> <value>` lines in the test log.
/// Environment: `TEST_RUNNER_ZOOM_CLOCK=now|target` picks FrameAnimator's progress clock.
@MainActor
final class SnapPacingUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        let env = ProcessInfo.processInfo.environment
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "snap-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                               "-NibAppearance", "dark", "-NibOpenNotebook", "Biology", "-NibTestHooks",
                               "-NibAnyInput", "-editorPreferences", "<7b7d>", "-NibCoaches", "off",
                               "-zoomAnimClock", env["ZOOM_CLOCK"] ?? "target"]
        app.launch()
        XCTAssertTrue(app.element("canvas.0").waitForExistence(timeout: 25), "the notebook did not open")
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 10))
        try await Task.sleep(nanoseconds: 1_000_000_000)
    }

    private func value(_ key: String) -> String {
        app.element("debug.refresh").tap()
        let s = (app.element("debug.status").value as? String) ?? ""
        guard let r = s.range(of: "\(key)=") else { return "" }
        return String(s[r.upperBound...].prefix { $0 != ";" })
    }

    private func pinch(to factor: Double, velocity: Double, _ label: String) {
        let field = app.element("debug.pinch")
        field.tap()
        field.typeText(String(format: "%.3f,%.2f\n", factor, velocity))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        print("ZANIM \(label) \(value("zanim")) engine=\(value("engine"))")
    }

    func testSnapZoomPacing() {
        let width = Double(value("fitw")) ?? 1.5
        for round in 0..<3 {
            pinch(to: width * 0.95, velocity: 1, "r\(round)-toWidth")
            pinch(to: width * 0.8, velocity: -10, "r\(round)-back")
            pinch(to: 1.3, velocity: 10, "r\(round)-quickOut")
            pinch(to: width * 1.2, velocity: -10, "r\(round)-fromAbove")
        }
        XCTAssertNotEqual(value("zanim"), "-", "no snap ran")
    }
}

/// The display core's drawable memory at fit, at the width, zoomed in and back
/// (`surf` debug command: render-target bytes of the visible surfaces, drawable sizes, Metal allocated).
/// Logs `SURF <label> <line>`. Environment: `TEST_RUNNER_MEM_ARGS` adds launch arguments (for example
/// `-inkCoreDrawables 2`), `TEST_RUNNER_MEM_PORTRAIT=0` runs in landscape.
@MainActor
final class SurfaceMemoryUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        let env = ProcessInfo.processInfo.environment
        XCUIDevice.shared.orientation = env["MEM_PORTRAIT"] == "0" ? .landscapeLeft : .portrait
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibTestHooks", "-editorPreferences", "<7b7d>", "-NibNoPalmFilter", "-NibAnyInput", "-NibInjectEngine", "200"]
        app.launchArguments += (env["MEM_ARGS"] ?? "").split(separator: " ").map(String.init)
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 15))
    }

    private var status: String { (app.element("debug.status").value as? String) ?? "" }

    private func value(_ key: String) -> String {
        app.element("debug.refresh").tap()
        guard let r = status.range(of: "\(key)=") else { return "" }
        return String(status[r.upperBound...].prefix { $0 != ";" })
    }

    @discardableResult
    private func command(_ text: String) -> String {
        let field = app.element("debug.cmd")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let answer = app.element("debug.answer")
        let before = (answer.value as? String) ?? ""
        field.tap()
        field.typeText(text + "\n")
        let end = Date().addingTimeInterval(2)
        while ((answer.value as? String) ?? "") == before, Date() < end { Thread.sleep(forTimeInterval: 0.1) }
        return (answer.value as? String) ?? ""
    }

    private func pinch(to factor: Double) {
        let field = app.element("debug.pinch")
        field.tap()
        field.typeText(String(format: "%.3f,0\n", factor))
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
    }

    private func surf(_ label: String) {
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        print("SURF \(label) zoom=\(value("zoom")) \(command("surf"))")
    }

    /// A tap right after launch can be lost (the New panel never opens: "Menu item Notebook not
    /// found" on the zoom branch), so + New is tapped again until its menu shows, as InkLivePathUITests does.
    private func openNewNotebook(_ title: String) {
        for _ in 0..<3 {
            app.element("library.new").tap()
            if app.element("library.new.notebook").waitForExistence(timeout: 3) || app.buttons["Notebook"].exists { break }
        }
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let name = app.element("newNotebook.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText(title)
        app.element("newNotebook.template.grid").tap()
        app.setNewNotebookCover(false)
        app.element("newNotebook.create").tap()
    }

    func testDrawableMemoryAcrossZoom() {
        openNewNotebook("Memory")
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 15))
        app.element("debug.inject").tap()
        let filled = XCTWaiter().wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in (Int(self.value("estrokes")) ?? 0) >= 180 }, object: nil)], timeout: 30)
        XCTAssertEqual(filled, .completed, "the page did not fill, status \(status)")
        surf("fit")
        let width = Double(value("fitw")) ?? 1
        pinch(to: width)
        surf("width")
        pinch(to: 2)
        surf("zoom2")
        pinch(to: 3)
        surf("zoom3")
        command("scroll 600")
        surf("zoom3-scrolled")
        pinch(to: 1)
        surf("backfit")
    }

    /// More > Mark Ink Problem runs the mark (the debug status counts marks).
    func testMarkInkProblem() {
        openNewNotebook("Mark")
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 15))
        app.element("editor.more").tap()
        let row = app.element("more.ink.markProblem")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "no Mark Ink Problem item")
        row.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        let answer = command("surf")
        XCTAssertTrue(answer.contains("marks 1"), "mark not run: \(answer.suffix(80))")
    }

    /// Idle cost on a page with ink (hover wake A/B: `TEST_RUNNER_MEM_ARGS="-inkHoverSim YES"` keeps the
    /// wake on the whole time, `-inkHoverWake off` never wakes): process CPU over 20 s of nothing.
    func testIdleCost() {
        openNewNotebook("Idle")
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 15))
        app.element("debug.inject").tap()
        RunLoop.current.run(until: Date().addingTimeInterval(5))
        let a = command("surf")
        Thread.sleep(forTimeInterval: 20)
        let b = command("surf")
        func cpu(_ s: String) -> Double {
            guard let r = s.range(of: "cpu ") else { return -1 }
            return Double(s[r.upperBound...].prefix { $0 != " " }) ?? -1
        }
        print(String(format: "IDLE args=%@ cpu %.3f s over 20 s (%.2f%%) | %@", ProcessInfo.processInfo.environment["MEM_ARGS"] ?? "",
                     cpu(b) - cpu(a) - 0, (cpu(b) - cpu(a)) / 20 * 100, b))
    }
}
