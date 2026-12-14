import XCTest

/// Betternotes Help: Settings > Help > Betternotes Help opens the guide, with
/// Keyboard Shortcuts (iPad), What's New and Contact; on the iPad Command-? (Help > Betternotes Help) opens the same
/// guide; the empty library names what to make first. Screenshots in light and dark and at the largest text size go
/// to `NIB_SHOT_DIR` when set. Runs on the iPad (`test 11`) and the iPhone (`test phone`).
@MainActor
final class HelpGuideUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = PhoneRun.orientation
    }

    private var look: String { PhoneRun.isPhone ? "iphone" : "ipad" }

    private func launch(appearance: String, steps: String? = nil, extra: [String] = []) {
        app = XCUIApplication()
        var args = ["-NibStorageRoot", "help-\(UUID().uuidString)", "-NibAppearance", appearance, "-NibCoaches", "off",
                    "-NibOnboarding", "off", "-AppleLocale", "en_US", "-AppleLanguages", "(en)"]
        if let steps { args += ["-NibSceneSteps", steps] }
        app.launchArguments = PhoneRun.arguments(args + extra)
        app.launch()
    }

    /// Scrolls `list` up until `target` can be tapped.
    private func reveal(_ target: XCUIElement, in list: XCUIElement) {
        for _ in 0..<10 where !(target.exists && target.isHittable) {
            list.swipeUp(velocity: .slow)
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        }
        XCTAssertTrue(target.exists && target.isHittable, "\(target) not reachable")
    }

    /// Settings > Help > Betternotes Help.
    private func openGuide(appearance: String, extra: [String] = []) -> XCUIElement {
        launch(appearance: appearance, steps: "wait:1.5;present:settings", extra: extra)
        let help = app.element("settings.troubleshooting")
        XCTAssertTrue(help.waitForExistence(timeout: 30), "no Help row in Settings")
        if !help.isHittable { reveal(help, in: app.collectionViews.firstMatch) }
        help.tap()
        let row = app.element("settings.helpGuide")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "no Betternotes Help row in Settings > Help")
        shot("\(look)-settings-help-\(appearance)")
        row.tap()
        let start = app.staticTexts["Getting Started"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 5), "the guide did not open")
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        // The guide's own list (on the iPad the Settings sidebar is a list too).
        return app.collectionViews["help.guide"].firstMatch
    }

    private func guideTour(appearance: String) {
        let list = openGuide(appearance: appearance)
        shot("\(look)-guide-\(appearance)-top")
        let kinds = app.staticTexts["Markdown Note"].firstMatch
        reveal(kinds, in: list)
        shot("\(look)-guide-\(appearance)-kinds")
        let contact = app.element("help.contact")
        reveal(contact, in: list)
        XCTAssertEqual(contact.label.contains("hello@trybetternotes.com"), true, "contact row: \(contact.label)")
        shot("\(look)-guide-\(appearance)-bottom")
        let shortcuts = app.element("help.shortcuts")
        XCTAssertEqual(shortcuts.exists, !PhoneRun.isPhone, "Keyboard Shortcuts only on the iPad")
        if shortcuts.exists {
            shortcuts.tap()
            XCTAssertTrue(app.staticTexts["Betternotes Help"].firstMatch.waitForExistence(timeout: 5) ||
                          app.staticTexts["Settings\u{2026}"].firstMatch.waitForExistence(timeout: 2), "no shortcut list")
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
            shot("\(look)-shortcuts-\(appearance)")
            app.navigationBars.buttons.element(boundBy: 0).tap()
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        }
        let whatsNew = app.element("help.whatsNew")
        reveal(whatsNew, in: list)
        whatsNew.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Version '")).firstMatch
            .waitForExistence(timeout: 5), "What's New did not open")
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        shot("\(look)-whats-new-\(appearance)")
    }

    func testGuideLight() { guideTour(appearance: "light") }
    func testGuideDark() { guideTour(appearance: "dark") }

    func testGuideLargestText() {
        _ = openGuide(appearance: "light",
                      extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        shot("\(look)-guide-light-largest-text")
    }

    /// Help > Betternotes Help is the app's own item in the iPad's built menu bar (`-NibMenuDump`), not the system's
    /// help book item.
    func testHelpMenuItemIsTheApps() throws {
        try XCTSkipIf(PhoneRun.isPhone, "the iPhone has no menu bar")
        let dump = URL(filePath: NSTemporaryDirectory()).appending(path: "help-menubar-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: dump) }
        launch(appearance: "light", extra: ["-NibMenuDump", dump.path])
        XCTAssertTrue(app.element("library.empty").waitForExistence(timeout: 30), "no empty library")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let leaves = (try? JSONSerialization.jsonObject(with: Data(contentsOf: dump))) as? [[String: Any]] ?? []
        let help = leaves.filter { ($0["path"] as? [String])?.first == "Help" }
        XCTAssertTrue(help.contains { $0["title"] as? String == "Betternotes Help" && $0["action"] as? String != "showHelp:" },
                      "Help menu: \(help)")
        // Command-? itself is not pressed here: the simulator's synthesized Shift-Command-/ never reached the item
        // (three runs); on the Mac a real click on the item opened the guide.
        shot("\(look)-help-menu")
    }

    func testEmptyLibraryNamesWhatToMakeFirst() {
        launch(appearance: "light")
        let empty = app.element("library.empty")
        XCTAssertTrue(empty.waitForExistence(timeout: 30), "no empty library")
        let line = PhoneRun.isPhone ? "Tap New and start with a Document" : "Tap New and start with a Notebook"
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", line)).firstMatch.exists,
                      "empty library line")
        XCTAssertTrue(app.element("library.empty.import").exists, "the import button is still there")
        shot("\(look)-empty-library")
    }

    private func shot(_ name: String) {
        let s = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: s)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"].map({ URL(filePath: $0, directoryHint: .isDirectory) })
        else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? s.pngRepresentation.write(to: dir.appending(path: "\(name).png"))
    }
}
