import XCTest

/// Plan C1: a page changed on another device shows in the open notebook without a reopen. `-NibFakeICloud` runs the
/// iCloud code paths on a plain folder; `remote write` (DEBUG `debug.cmd`) appends a stroke to the page's file with a
/// coordinated write by someone else and no coordinated read, which is what iCloud's download of another device's
/// save looks like to this one (a coordinated read would make this notebook save first).
@MainActor
final class RemoteChangeUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    private func launch(_ extra: [String] = []) {
        app = XCUIApplication()
        // The first-run stage is done: a stage left by an earlier `-NibOnboarding on` test would cover the library.
        app.launchArguments = ["-NibFakeICloud", "remote-\(UUID().uuidString)", "-nib.onboarding.stage", "done",
                               "-libraryViewMode", "grid",
                               "-librarySort", "modified", "-NibTestHooks", "-NibCoaches", "off",
                               "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>",
                               // The import welcome sheet is skipped only for `-NibStorageRoot` libraries; this
                               // library comes from `-NibFakeICloud`, so the offer counts as answered.
                               "-nib.onboarding.goodnotesOffered", "YES"] + extra
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 20))
        app.element("library.new").tap()
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let name = app.element("newNotebook.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Remote")
        XCTAssertTrue(app.setSwitch("newNotebook.coverToggle", on: false))
        app.element("newNotebook.create").tap()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 20))
        waitForStatus("pages=1;")
        waitForStatus("strokes=0;")
    }

    /// Another device adds a stroke to the page on screen: it appears within seconds, the page's undo steps go
    /// (their base is gone), the notebook stays on its page.
    func testStrokeWrittenElsewhereAppearsWithoutReopening() {
        launch()
        app.element("debug.inject").tap()
        waitForStatus("strokes=1;")
        waitForStatus("undo=1;")
        settle(3)  // autosave (1.5 s after the stroke): nothing is unsaved when the other device writes
        XCTAssertEqual(command("remote write"), "started")
        waitForAnswer("remote state", "remote=wrote=2")
        waitForStatus("strokes=2;", "the other device's stroke did not appear", timeout: 10)
        waitForStatus("undo=0;", "the page's undo steps were not dropped")
        XCTAssertTrue(status.contains("pages=1;"), status)
        shot("remote-change-appeared")
        // A later stroke here saves on top of theirs: no conflict page.
        app.element("debug.inject").tap()
        waitForStatus("strokes=3;")
        settle(3)
        XCTAssertTrue(status.contains("pages=1;"), "a stroke after the reload made a conflict page: \(status)")
    }

    /// The page has an unsaved stroke here when the other device writes: nothing is reloaded over it, and the save
    /// keeps both versions (their page, and ours as a conflict page next to it). No stroke is lost.
    func testUnsavedStrokeIsKeptAsAConflictPage() {
        launch(["-NibAutosaveSeconds", "60"])
        app.element("debug.inject").tap()
        waitForStatus("strokes=1;")
        XCTAssertEqual(command("remote write"), "started")
        waitForAnswer("remote state", "remote=wrote=1")
        settle(2.5)
        XCTAssertTrue(status.contains("strokes=1;"), "reloaded over an unsaved stroke: \(status)")
        XCTAssertEqual(command("remote save"), "saving")
        waitForStatus("pages=2;", "the save did not keep both versions", timeout: 10)
        waitForStatus("strokes=2;", "a stroke was lost", timeout: 10)
        shot("remote-change-conflict-page")
    }

    /// `-NibRemoteReload NO`: as before C1, the open notebook does not follow changes made elsewhere.
    func testSwitchedOffIgnoresRemoteChanges() {
        launch(["-NibRemoteReload", "NO"])
        app.element("debug.inject").tap()
        waitForStatus("strokes=1;")
        settle(3)
        XCTAssertEqual(command("remote write"), "started")
        waitForAnswer("remote state", "remote=wrote=2")
        settle(3)
        XCTAssertTrue(status.contains("strokes=1;"), status)
    }

    // MARK: Helpers

    private var status: String { (app.element("debug.status").value as? String) ?? "" }

    private func waitForStatus(_ fragment: String, _ message: String = "", timeout: TimeInterval = 10) {
        let predicate = NSPredicate(format: "value CONTAINS %@", fragment)
        let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: app.element("debug.status"))],
                                      timeout: timeout)
        XCTAssertEqual(result, .completed, "\(message) expected \(fragment), status is \(status)")
    }

    private func waitForAnswer(_ text: String, _ prefix: String, timeout: TimeInterval = 15) {
        let end = Date().addingTimeInterval(timeout)
        var last = ""
        while Date() < end {
            last = command(text)
            if last.hasPrefix(prefix) { return }
            settle(0.5)
        }
        XCTFail("expected \(prefix), got \(last)")
    }

    private func settle(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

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

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
