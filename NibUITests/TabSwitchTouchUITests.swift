import XCTest

/// Sharp tab switch: the field `tabSwitch` event starts at the tap's touch-down (`TabRowTouchWitness`),
/// and its `tap` step is when the tab's action fired. Real taps on the tab titles: every switch must have a
/// `touchDown` start and fire its action soon after (a tap held back by another recognizer shows here). The timeline is
/// in the DEBUG log (`[NibField] perf`, `[NibTabSwitch]`); the test reads the switch count from `debug.tabSwitch`.
@MainActor
final class TabSwitchTouchUITests: XCTestCase {
    func testRealTapsSwitchTabs() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAppearance", "light", "-editorPreferences", "<7b7d>", "-NibCoaches", "off",
                                "-NibSeedLibrary", "showcase", "-NibOpenTabs", "Math,Literature,History,Journal",
                                "-NibOpenNotebook", "Biology", "-NibTestHooks", "-NibTabSwitchProbe", "-NibOpenProbe",
                                "-NibSceneSteps", "objects:done"]
        app.launch()
        XCTAssertTrue(app.element("scene.done").waitForExistence(timeout: 40), "scene steps did not finish")
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        // Biology (index 4) is active; Math, Journal, Literature, then Math again.
        for index in [0, 3, 1, 0] {
            let tab = app.buttons["editor.tabTitle.\(index)"]
            XCTAssertTrue(tab.waitForExistence(timeout: 10), "tab \(index) missing")
            tab.tap()
            RunLoop.current.run(until: Date().addingTimeInterval(2.5))
        }
        let value = (app.element("debug.tabSwitch").value as? String) ?? ""
        print("TabSwitchTouch probe: \(value)")
        XCTAssertTrue(value.contains("switches=4"), "expected 4 switches, probe: \(value)")
        app.terminate()
    }
}
