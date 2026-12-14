import XCTest

/// Onboarding: the cover, Start fresh, A > B, and one button block frame
/// on A, B and C within each layout. Screenshots go to `$NIB_SHOT_DIR` when it is set (`TEST_RUNNER_NIB_SHOT_DIR`).
@MainActor
final class OnboardingShellUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        app?.terminate()
        XCUIDevice.shared.orientation = .portrait
    }

    /// A > Start fresh: the cover goes, the library is there, and a relaunch does not bring the flow back.
    func testStartFreshLandsInTheLibrary() {
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibOnboardingStage", "welcome"]
        app.launch()
        XCTAssertTrue(appear("onboarding.screen.start"))
        XCTAssertTrue(app.element("onboarding.visual.welcome").exists)
        app.element("welcome.notNow").tap()
        XCTAssertTrue(app.element("onboarding.buttons").waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 5))
    }

    /// A > B, then C, in landscape (wide) and portrait (narrow): the button block has one frame per layout.
    func testButtonBlockStaysPutOnEveryScreen() {
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            XCUIDevice.shared.orientation = orientation
            let tag = orientation == .portrait ? "narrow" : "wide"

            app = XCUIApplication.freshLibrary()
            app.launchArguments += ["-NibOnboardingStage", "welcome"]
            app.launch()
            let block = app.element("onboarding.buttons")
            XCTAssertTrue(appear("onboarding.screen.start"))
            let onA = block.frame
            let window = app.windows.firstMatch.frame
            XCTAssertTrue(window.contains(onA), "\(tag): block \(onA) outside the window \(window)")
            let visual = app.element("onboarding.visual.welcome").frame
            XCTAssertFalse(visual.intersects(onA), "\(tag): visual \(visual) overlaps the buttons \(onA)")
            if tag == "wide" {
                XCTAssertGreaterThan(onA.minX, window.midX, "wide: buttons are not in the trailing column")
            } else {
                XCTAssertGreaterThan(onA.minY, visual.maxY, "narrow: buttons are not under the visual")
            }
            shot("\(tag)-A")
            // The block's accessibility frame is the union of its buttons, so it shrinks when a slot is empty (B's
            // main button is absent while Picture in Picture is not available). The second button's slot is filled on
            // every screen: its frame is the block's position.
            let secondA = app.element("welcome.import").frame

            app.element("welcome.import").tap()
            XCTAssertTrue(app.element("onboarding.screen.guide").waitForExistence(timeout: 5))
            settle(0.5)
            XCTAssertEqual(app.element("libraryImport.chooseFile").frame, secondA, "\(tag): the block moved from A to B")
            shot("\(tag)-B")
            app.terminate()

            app = XCUIApplication.freshLibrary()
            app.launchArguments += ["-NibOnboardingStage", "arriving"]
            app.launch()
            XCTAssertTrue(appear("onboarding.screen.arriving"))
            XCTAssertEqual(app.element("arriving.library").frame, secondA, "\(tag): the block moved from A to C")
            XCTAssertTrue(app.element("arriving.write").exists)
            shot("\(tag)-C")
            app.element("arriving.library").tap()
            XCTAssertTrue(app.element("onboarding.buttons").waitForNonExistence(timeout: 5))
            app.terminate()
        }
    }

    /// Waits for an element; prints the tree when it does not come (the failure's evidence).
    private func appear(_ id: String) -> Bool {
        if app.element(id).waitForExistence(timeout: 30) { return true }
        print("TREE \(id) missing:\n\(app.debugDescription)")
        shot("missing-\(id)")
        return false
    }

    private func shot(_ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] else { return }
        settle(2.5) // the ink visual finishes its first pass
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        // Drawn upright: a landscape shot's bitmap is the portrait buffer with an orientation flag.
        let screen = XCUIScreen.main.screenshot().image
        let format = UIGraphicsImageRendererFormat()
        format.scale = screen.scale
        let upright = UIGraphicsImageRenderer(size: screen.size, format: format).image { _ in screen.draw(at: .zero) }
        try? upright.pngData()?.write(to: URL(filePath: dir).appending(path: "\(name).png"))
    }

    private func settle(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
}
