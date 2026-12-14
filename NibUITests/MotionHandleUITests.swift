import XCTest

/// Motion pass: animations must be interruptible. `NibMotion.animate` lets moving views take
/// touches and starts from what shows; `MotionHandle` turns a running motion around without a jump. The app runs the
/// rules itself (`debug.cmd motionhandle`, `MotionHandleProbe`): XCUITest waits for animations to end before it taps,
/// so a tap in the middle of a 0.15 s motion cannot come from here.
@MainActor
final class MotionHandleUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testMotionHandleRules() {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-editorPreferences", "<7b7d>", "-NibCoaches", "off", "-NibSeedLibrary", "showcase",
                                "-NibOpenNotebook", "Biology", "-NibTestHooks"]
        app.launch()
        XCTAssertTrue(app.element("debug.cmd").waitForExistence(timeout: 90), "the editor did not open")
        settle(0.8)
        XCTAssertEqual(command("motionhandle"), "started")
        var result = ""
        let end = Date().addingTimeInterval(8)
        repeat {
            settle(0.5)
            result = command("motionhandle?")
        } while result == "running" && Date() < end
        print("MOTIONHANDLE \(result)")
        XCTAssertTrue(result.hasPrefix("ok"), result)
    }

    /// Types a `debug.cmd` command and returns the editor's answer.
    private func command(_ text: String) -> String {
        let field = app.element("debug.cmd")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let answer = app.element("debug.answer")
        let before = (answer.value as? String) ?? ""
        field.tap()
        if (field.value(forKey: "hasKeyboardFocus") as? Bool) != true { settle(0.5); field.tap() }
        field.typeText(text + "\n")
        let end = Date().addingTimeInterval(2)
        while ((answer.value as? String) ?? "") == before, Date() < end { Thread.sleep(forTimeInterval: 0.1) }
        if app.keyboards.count > 0, app.element("debug.refresh").exists { app.element("debug.refresh").tap() }
        settle(0.3)
        return (answer.value as? String) ?? ""
    }

    private func settle(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
}
