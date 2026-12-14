import XCTest

/// Text document on an iPhone held landscape, typing: the tab and tool rows slide
/// off the top while the keyboard is up and come back when it goes (the default with the typing row,
/// and with `-NibPhoneTypingHidesRows YES`); with `-NibPhoneTypingHidesRows NO` the rows stay, as before. Landscape on the iPhone simulator only:
/// `TEST_RUNNER_NIB_PHONE_ORIENTATION=landscape`.
@MainActor
final class PhoneTypingRowsUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = PhoneRun.orientation
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testRowsLeaveWhileTypingWithTheOption() throws {
        try XCTSkipUnless(PhoneRun.isPhone && PhoneRun.isLandscape, "an iPhone held landscape")
        launch(hides: true)
        let tool = item("share")
        XCTAssertTrue(tool.isHittable, "the tool row is not there before typing")
        startTyping()
        save("rows-hidden-1-typing")
        XCTAssertFalse(tool.exists && tool.isHittable, "the tool row stayed while typing")
        XCTAssertTrue(item("textdoc.phone.hideKeyboard").isHittable, "the row over the keyboard is gone")
        item("textdoc.phone.hideKeyboard").tap()
        settle(1.2)
        save("rows-hidden-2-keyboard-gone")
        XCTAssertTrue(tool.isHittable, "the tool row did not come back with the keyboard gone")
    }

    func testRowsStayWhileTypingWithTheOptionOff() throws {
        try XCTSkipUnless(PhoneRun.isPhone && PhoneRun.isLandscape, "an iPhone held landscape")
        launch(hides: false)
        startTyping()
        save("rows-default-1-typing")
        XCTAssertTrue(item("share").isHittable, "the top row left while typing with the option off")
    }

    /// The default (no option): the rows leave while typing, as with the option on.
    func testRowsLeaveWhileTypingByDefault() throws {
        try XCTSkipUnless(PhoneRun.isPhone && PhoneRun.isLandscape, "an iPhone held landscape")
        launch(hides: nil)
        startTyping()
        save("rows-default-2-typing")
        XCTAssertFalse(item("share").exists && item("share").isHittable, "the top row stayed while typing")
        XCTAssertTrue(item("textdoc.phone.hideKeyboard").isHittable, "no Hide Keyboard over the keyboard")
    }

    // MARK: Helpers

    private func launch(hides: Bool?) {
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "phonerows-\(UUID().uuidString)",
                               "-NibAppearance", "light", "-libraryViewMode", "grid",
                               "-librarySort", "modified", "-AppleLocale", "en_US", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
                               "-NibCoaches", "off", "-NibNoInkInput", "YES",
                               "-NibAnyInput", "-NibNewTextDoc", "Phone text", "-NibTextSample", "mixed",
                               "-NibPhoneLayout"]
            + (hides.map { ["-NibPhoneTypingHidesRows", $0 ? "YES" : "NO"] } ?? [])
        app.launch()
        XCTAssertTrue(item("textdoc.text").waitForExistence(timeout: 30), "the text document did not open")
        settle(2)
    }

    /// A tap in the upper text: the keyboard and the row over it come up.
    private func startTyping() {
        let text = item("textdoc.text").frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: text.midX, dy: text.minY + 40)).tap()
        XCTAssertTrue(item("textdoc.phoneRow").waitForExistence(timeout: 5), "no row over the keyboard")
        settle(1.5)
    }

    private func item(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func save(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: shot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        _ = PhoneRun.save(shot, name: name)
    }
}
