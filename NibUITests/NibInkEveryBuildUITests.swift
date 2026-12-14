import XCTest

/// Nib Ink is the engine in every build configuration, not only where the NIB_INK
/// compile condition is set (Debug and the field install). With no launch argument and no saved setting, every pen,
/// the highlighter and the pencil draw Nib Ink strokes, and the More menu has no engine or look switch.
///
/// The claim that matters is the build without NIB_INK (the App Store Release build). Run this test against a Debug
/// build with NIB_INK taken out, so its test hooks stay:
///
///     xcodebuild ... SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG -only-testing:NibUITests/NibInkEveryBuildUITests
///
/// (not `$(inherited) DEBUG`: the inherited list brings NIB_INK back).
///
/// A guard: an earlier change already made Nib Ink the engine in every build where the renderer exists, so this test keeps it so
/// without NIB_INK. Its failing run used a shim that restores the check from before that change (`InkEngine.ballPenEnabled`
/// false without NIB_INK): there `engine=nib` never showed and no stroke was a Nib Ink stroke. The "no engine row in
/// More" checks only mean something in a NIB_INK build; without NIB_INK, main had no Ink Engine section either.
@MainActor
final class NibInkEveryBuildUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication.freshLibrary()
        // No engine argument: the defaults of a fresh install. Finger drawing so the test can draw.
        app.launchArguments += ["-NibTestHooks", "-editorPreferences", "<7b7d>", "-NibNoPalmFilter", "-NibAnyInput",
                                "-NibOpenNotebook", "Every Build"]
    }

    private var status: String { (app.element("debug.status").value as? String) ?? "" }

    private func field(_ name: String) -> Int? {
        for part in status.split(separator: ";") where part.hasPrefix(name + "=") {
            return Int(part.dropFirst(name.count + 1))
        }
        return nil
    }

    private func waitForStatus(_ fragment: String, _ message: String = "", timeout: TimeInterval = 10) {
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: timeout))
        let deadline = Date().addingTimeInterval(timeout)
        while !status.contains(fragment), Date() < deadline {
            Thread.sleep(forTimeInterval: 0.5)
            let refresh = app.element("debug.refresh")
            if refresh.exists, refresh.isHittable { refresh.tap() }
        }
        XCTAssertTrue(status.contains(fragment), "\(message) expected \(fragment), status is \(status)")
    }

    private func waitForField(_ name: String, _ value: Int, _ message: String) {
        let deadline = Date().addingTimeInterval(10)
        while field(name) != value, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.5)
            app.element("debug.refresh").tap()
        }
        XCTAssertEqual(field(name), value, "\(message); status is \(status)")
    }

    private func command(_ text: String) {
        let f = app.element("debug.cmd")
        XCTAssertTrue(f.waitForExistence(timeout: 5))
        f.tap()
        f.typeText(text + "\n")
    }

    func testEveryToolDrawsWithNibInkWithoutSwitches() {
        app.launch()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 30))
        waitForStatus("pages=", timeout: 15)
        let canvas = app.element("canvas.0")
        XCTAssertTrue(canvas.waitForExistence(timeout: 10))
        let tools = ["ballpen", "fountainpen", "brushpen", "highlighter", "pencil"]
        for (k, tool) in tools.enumerated() {
            command(tool)
            waitForStatus("engine=nib;", "\(tool) does not draw with Nib Ink")
            let y = 0.25 + 0.1 * Double(k)
            canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: y))
                .press(forDuration: 0.05, thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: y + 0.02)),
                       withVelocity: 400, thenHoldForDuration: 0)
            // Every stroke on the page is a Nib Ink stroke: none went to PencilKit.
            waitForField("estrokes", k + 1, "\(tool) made no Nib Ink stroke")
            waitForField("strokes", k + 1, "\(tool) made a stroke that is not Nib Ink")
        }
        // No engine or look switch is left in the More menu (debug and field builds keep Mark Ink Problem there).
        app.element("editor.more").tap()
        XCTAssertTrue(app.element("more.goToPage").waitForExistence(timeout: 5))
        XCTAssertFalse(app.element("more.ink.engine").exists, "the Nib Ink switch is still in the More menu")
        XCTAssertFalse(app.element("more.ink.ballTuning").exists, "the ball pen look switch is still in the More menu")
    }
}
