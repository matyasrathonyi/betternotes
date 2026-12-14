import XCTest

/// Nib's own ink file: page ink save and load times and sizes in the app, read from the DEBUG
/// `[NibField]` `inkSave` / `inkLoad` lines (`log show` on the simulator). Two phases, run one after the other:
/// - `testA`: "Measure Light" and "Measure Dense" in the test library `nibink-measure` (wiped first), filled through the
///   editor's undo and save path with 48 and 500 synthetic ball pen strokes (`-NibInjectEngine`), closed (save)
///   and opened again (load).
/// - Between the phases a script may put a page file into each notebook's `ink/` (light and
///   dense sample pages); it comes back as page 2 (an unlisted `.nibink`).
/// - `testB`: page 2 of each is loaded, gets one more stroke (save), and is loaded again after a relaunch.
///   Skipped when no page was added.
@MainActor
final class NibInkMeasureUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    /// `wipe`: the library starts empty (`-NibFixture empty`); testA's first launch, so earlier runs leave nothing behind.
    private func launch(_ title: String, inject: Int, wipe: Bool = false) {
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "nibink-measure", "-libraryViewMode", "grid", "-librarySort", "modified",
                               "-NibTestHooks", "-NibPencilOnly", "-NibCoaches", "off", "-editorPreferences", "<7b7d>",
                               "-NibInjectEngine", "\(inject)", "-NibOpenNotebook", title]
        if wipe { app.launchArguments += ["-NibFixture", "empty"] }
        app.launch()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 30), "the editor did not open")
        settle(2)
    }

    func testA() throws {
        for (title, n) in [("Measure Light", 48), ("Measure Dense", 500)] {
            launch(title, inject: n, wipe: title == "Measure Light")
            app.element("debug.inject").tap()
            waitForStatus("estrokes=\(n);", timeout: 20)
            settle(3)
            closeEditor(title)
            app.terminate()
            launch(title, inject: n)
            waitForStatus("estrokes=\(n);", timeout: 20)
            print("[nibink-measure] \(title) reopened \(status)")
            app.terminate()
        }
    }

    func testB() throws {
        for (title, n) in [("Measure Light", 48), ("Measure Dense", 500)] {
            launch(title, inject: 1)
            guard status.contains("pages=2;") else { throw XCTSkip("no page file was added to \(title): \(status)") }
            _ = command("scroll bottom")
            settle(2)
            waitForStatus("estrokes=\(2 * n);", timeout: 20)
            app.element("debug.inject").tap()
            waitForStatus("estrokes=\(2 * n + 1);", timeout: 20)
            settle(3)
            closeEditor(title)
            app.terminate()
            launch(title, inject: 1)
            _ = command("scroll bottom")
            settle(2)
            refresh()
            waitForStatus("estrokes=\(2 * n + 1);", timeout: 20)
            print("[nibink-measure] \(title) page 2 reopened \(status)")
            app.terminate()
        }
    }

    private var status: String { (app.element("debug.status").value as? String) ?? "" }

    private func closeEditor(_ title: String) {
        let close = app.element("editor.close")
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        close.tap()
        XCTAssertTrue(app.element("notebook.\(title)").waitForExistence(timeout: 15))
        settle(2)
    }

    private func waitForStatus(_ fragment: String, timeout: TimeInterval = 10) {
        let end = Date().addingTimeInterval(timeout)
        while !status.contains(fragment), Date() < end {
            refresh()
            settle(0.5)
        }
        XCTAssertTrue(status.contains(fragment), "expected \(fragment), status is \(status)")
    }

    private func settle(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    private func refresh() {
        let r = app.element("debug.refresh")
        if r.exists { r.tap() }
    }

    private func command(_ text: String) -> String {
        let field = app.element("debug.cmd")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let answer = app.element("debug.answer")
        let before = (answer.value as? String) ?? ""
        field.tap()
        field.typeText(text + "\n")
        let end = Date().addingTimeInterval(2)
        while ((answer.value as? String) ?? "") == before, Date() < end { settle(0.1) }
        return (answer.value as? String) ?? ""
    }
}
