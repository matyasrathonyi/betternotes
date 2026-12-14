import XCTest

/// iPhone onboarding is portrait only (its buttons sit below the fold in landscape); the rest of the phone app keeps
/// rotating. The phone is held landscape before launch: the cover comes up portrait with its buttons on screen, and
/// once the library is reached the app turns to landscape again.
/// Runs on the iPhone. On an iPad the cover follows the device as before.
@MainActor
final class PhoneOnboardingOrientationUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        app?.terminate()
        XCUIDevice.shared.orientation = .portrait
    }

    func testOnboardingHoldsPortraitThenTheLibraryRotates() {
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication.freshLibrary()
        app.launchArguments = PhoneRun.arguments(app.launchArguments + ["-NibCoaches", "off", "-NibOnboarding", "on"])
        app.launch()
        // The first intro page this device shows (a phone skips the writing page, intro1).
        XCTAssertTrue(app.element("intro.continue").waitForExistence(timeout: 15), "no onboarding")
        let window = app.windows.firstMatch
        if PhoneRun.isPhone {
            XCTAssertTrue(waitFor { window.frame.height > window.frame.width }, "the cover is not portrait: \(window.frame)")
        } else {
            XCTAssertTrue(waitFor { window.frame.width > window.frame.height }, "the iPad cover did not follow the device")
        }
        let next = app.element("intro.continue")
        XCTAssertTrue(next.isHittable, "Continue is not on screen")
        XCTAssertTrue(window.frame.contains(next.frame), "Continue at \(next.frame) is outside \(window.frame)")
        save("onboarding-landscape-held-portrait")
        app.element("intro.skip").tap()
        XCTAssertTrue(app.element("onboarding.screen.start").waitForExistence(timeout: 5))
        XCTAssertTrue(app.element("welcome.notNow").isHittable, "Not Now is not on screen")
        save("onboarding-start-portrait")
        app.element("welcome.notNow").tap()
        XCTAssertTrue(app.element("onboarding.buttons").waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 5))
        // The library rotates again: the device is still held landscape.
        XCTAssertTrue(waitFor { window.frame.width > window.frame.height }, "the library stayed portrait: \(window.frame)")
        save("library-landscape-after-onboarding")
    }

    private func waitFor(_ timeout: TimeInterval = 6, _ condition: @escaping () -> Bool) -> Bool {
        let done = expectation(for: NSPredicate { _, _ in condition() }, evaluatedWith: nil)
        return XCTWaiter().wait(for: [done], timeout: timeout) == .completed
    }

    private func save(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        if !PhoneRun.save(shot, name: name) {
            let attachment = XCTAttachment(screenshot: shot)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
}
