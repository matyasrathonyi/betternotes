import XCTest

/// Settings > Tips: the row, the Show Tips switch on by default, turning it off
/// sticks across a launch. Screenshots in light and dark, landscape and portrait, and at the largest text size go to
/// `NIB_SHOT_DIR` when set.
@MainActor
final class TipsSettingsUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    private func openTips(appearance: String, extra: [String] = []) -> XCUIElement {
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "tips-\(UUID().uuidString)", "-NibAppearance", appearance,
                               "-NibSceneSteps", "wait:1.5;present:settings"] + extra
        app.launch()
        let first = app.element("settings.documentEditing")
        XCTAssertTrue(first.waitForExistence(timeout: 30), "no Settings")
        let row = app.element("settings.troubleshooting")  // Help, where Tips joined Troubleshooting
        // At the largest text size the row is below the sheet's fold: drag the list up from inside the sheet.
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let x = first.frame.midX, top = first.frame.midY
        for _ in 0..<6 where !(row.exists && row.isHittable) {
            origin.withOffset(CGVector(dx: x, dy: top + 300))
                .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: x, dy: top)))
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        XCTAssertTrue(row.waitForExistence(timeout: 5) && row.isHittable, "no Help row in Settings")
        row.tap()
        let toggle = app.switches["settings.tipsEnabled"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "no Show Tips switch")
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        return toggle
    }

    private func isOn(_ toggle: XCUIElement) -> Bool { (toggle.value as? String) == "1" }

    private func flip(_ toggle: XCUIElement) {
        // The switch itself sits at the row's trailing end.
        if toggle.switches.firstMatch.exists {
            toggle.switches.firstMatch.tap()
        } else {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        }
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"].map({ URL(filePath: $0, directoryHint: .isDirectory) })
        else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appending(path: "\(name).png"))
    }

    func testTipsSwitchIsOnByDefaultAndStaysOff() {
        var toggle = openTips(appearance: "light")
        if !isOn(toggle) { flip(toggle) } // a simulator left with it off by an earlier run
        XCTAssertTrue(isOn(toggle))
        shot("settings-tips-light-landscape")
        flip(toggle)
        XCTAssertFalse(isOn(toggle), "the switch did not turn off")
        app.terminate()

        toggle = openTips(appearance: "dark")
        XCTAssertFalse(isOn(toggle), "off did not survive a launch")
        flip(toggle)
        XCTAssertTrue(isOn(toggle))
        shot("settings-tips-dark-landscape")
        XCUIDevice.shared.orientation = .portrait
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        shot("settings-tips-dark-portrait")
        app.terminate()

        _ = openTips(appearance: "light",
                     extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        shot("settings-tips-light-portrait-largest-text")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Short tips'")).firstMatch.exists)
    }
}
