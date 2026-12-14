import XCTest

/// Line and wash drawings: the welcome drawing in its real screen, light and dark, wide (landscape) and narrow
/// (portrait), mid-draw and finished, the Reduce Motion still, the idle motion, and the player's and still view's cost.
/// Pictures and numbers go to `$NIB_SHOT_DIR` (`TEST_RUNNER_NIB_SHOT_DIR`); without it the test only checks.
@MainActor
final class LineWashDrawingsUITests: XCTestCase {
    private var app: XCUIApplication!
    private var dir: String? { ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] }

    override func setUp() { continueAfterFailure = true }

    override func tearDown() async throws {
        app?.terminate()
        XCUIDevice.shared.orientation = .portrait
    }

    /// Screen A's drawing as it draws in (a burst of frames timed from the visual's appearance) and when finished,
    /// then 3.5 s later (the idle has moved the washes, nothing else).
    func testWelcomeDrawingOnScreen() throws {
        for (orientation, tag) in [(UIDeviceOrientation.landscapeLeft, "wide"), (.portrait, "narrow")] {
            for appearance in ["light", "dark"] {
                XCUIDevice.shared.orientation = orientation
                app = launch(["-NibOnboardingStage", "welcome", "-NibAppearance", appearance])
                let visual = app.element("onboarding.visual.welcome")
                XCTAssertTrue(visual.waitForExistence(timeout: 15))
                let window = app.windows.firstMatch.frame
                XCTAssertTrue(window.insetBy(dx: 16, dy: 16).contains(visual.frame), "\(tag): visual \(visual.frame)")
                let start = Date()
                // A burst through the draw-in: each frame named by its time since the visual appeared (ms).
                while Date().timeIntervalSince(start) < 6.2 {
                    let ms = Int(Date().timeIntervalSince(start) * 1000)
                    save(XCUIScreen.main.screenshot(), "welcome-\(tag)-\(appearance)-t\(String(format: "%05d", ms))")
                }
                settle(1)
                let done = XCUIScreen.main.screenshot()
                save(done, "welcome-\(tag)-\(appearance)-done")
                settle(3.5)
                let later = XCUIScreen.main.screenshot()
                save(later, "welcome-\(tag)-\(appearance)-idle")
                app.terminate()
            }
        }
    }

    /// Reduce Motion: the finished drawing at once, no idle.
    func testWelcomeReduceMotion() {
        XCUIDevice.shared.orientation = .landscapeLeft
        for appearance in ["light", "dark"] {
            app = launch(["-NibOnboardingStage", "welcome", "-NibAppearance", appearance, "-NibReduceMotion", "on"])
            XCTAssertTrue(app.element("onboarding.visual.welcome").waitForExistence(timeout: 15))
            settle(0.6)
            save(XCUIScreen.main.screenshot(), "welcome-wide-\(appearance)-reduced")
            settle(3)
            save(XCUIScreen.main.screenshot(), "welcome-wide-\(appearance)-reduced-later")
            app.terminate()
        }
    }

    /// The player's frame meter and the still view's render time for the welcome drawing (debug scene), full width
    /// and in a narrow column.
    func testWelcomeCost() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        var lines: [String] = []
        for run in 0..<3 {
            app = XCUIApplication()
            app.launchArguments = ["-NibInkAnimationDebug", "onboarding-welcome", "-NibInkAnimationStill",
                                   "-NibAppearance", "light"]
            app.launch()
            let meter = app.element("inkAnimation.meter")
            XCTAssertTrue(meter.waitForExistence(timeout: 15))
            let deadline = Date().addingTimeInterval(12)
            while Date() < deadline, !meter.label.contains("frames") { settle(0.5) }
            lines.append("run \(run) animation: \(meter.label)")
            lines.append("run \(run) \(app.element("inkAnimation.stillMeter").label)")
            if run == 0 { save(XCUIScreen.main.screenshot(), "welcome-debug-scene") }
            app.terminate()
        }
        if let dir {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try lines.joined(separator: "\n").write(toFile: dir + "/welcome-cost.txt", atomically: true, encoding: .utf8)
        }
        XCTAssertTrue(lines.contains { $0.contains("frames") }, lines.joined(separator: "\n"))
    }

    /// Every other onboarding drawing in its real screen (or, where no launch argument reaches the state, the debug
    /// scene), finished, light and dark, wide and narrow. Wide and narrow are two tests: together they took 369 s, over
    /// the 300 s per-test limit (`NIB_TEST_TIMEOUT`, which also caps `executionTimeAllowance`).
    func testOtherDrawingsOnScreenWide() { otherDrawings(.landscapeLeft, "wide") }
    func testOtherDrawingsOnScreenNarrow() { otherDrawings(.portrait, "narrow") }

    private func otherDrawings(_ orientation: UIDeviceOrientation, _ tag: String) {
        for appearance in ["light", "dark"] {
            XCUIDevice.shared.orientation = orientation
            let name = { (screen: String) in "\(screen)-\(tag)-\(appearance)" }
            // B after Picture in Picture starts.
            app = launch(["-NibOnboardingStage", "guide", "-NibAppearance", appearance])
            let watch = app.element("guide.watch")
            if watch.waitForExistence(timeout: 30) {
                _ = XCTWaiter().wait(for: [expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: watch)],
                                     timeout: 15)
                watch.tap()
                XCTAssertTrue(app.element("onboarding.visual.guideAway").waitForExistence(timeout: 15))
                shotSettle(4)
                save(XCUIScreen.main.screenshot(), name("B2-guide-away"))
            }
            app.terminate()
            // B's drawn fallback cards (no video).
            app = launch(["-NibOnboardingStage", "guide", "-NibGuideNoVideo", "-NibAppearance", appearance])
            XCTAssertTrue(app.element("guide.fallback").waitForExistence(timeout: 30))
            shotSettle(3)
            save(XCUIScreen.main.screenshot(), name("B-fallback"))
            app.terminate()
            // F: Start fresh lands in the empty library.
            app = launch(["-NibOnboardingStage", "welcome", "-NibAppearance", appearance])
            let fresh = app.element("welcome.notNow")
            XCTAssertTrue(fresh.waitForExistence(timeout: 30))
            fresh.tap()
            XCTAssertTrue(app.element("onboarding.visual.emptyLibrary").waitForExistence(timeout: 15))
            shotSettle(3.5)
            save(XCUIScreen.main.screenshot(), name("F-empty-library"))
            app.terminate()
            // C: the screen as it opens (no import: the shelf), then the drawing at half and full progress.
            app = launch(["-NibOnboardingStage", "arriving", "-NibAppearance", appearance])
            if app.element("onboarding.visual.arriving").waitForExistence(timeout: 30) {
                shotSettle(2.5)
                save(XCUIScreen.main.screenshot(), name("C-arriving-screen"))
            }
            app.terminate()
            for p in ["0.5", "1"] {
                debugScene("onboarding-arriving", ["-NibInkAnimationProgress", p, "-NibAppearance", appearance])
                save(XCUIScreen.main.screenshot(), name("C-arriving-progress-\(p)"))
                app.terminate()
            }
            // The library banner's scribble (repeating).
            debugScene("onboarding-banner-scribble", ["-NibInkAnimationRepeats", "-NibAppearance", appearance])
            save(XCUIScreen.main.screenshot(), name("L-banner-scribble"))
            app.terminate()
        }
    }

    /// D: the summary sheet's tally, from a made-up report (no onboarding cover over it).
    func testSummaryTallyOnScreen() {
        for (orientation, tag) in [(UIDeviceOrientation.landscapeLeft, "wide"), (.portrait, "narrow")] {
            for appearance in ["light", "dark"] {
                XCUIDevice.shared.orientation = orientation
                app = XCUIApplication.freshLibrary()
                app.launchArguments += ["-NibImportSummary", "sample", "-NibAppearance", appearance]
                app.launch()
                XCTAssertTrue(app.element("summary.sheet").waitForExistence(timeout: 30))
                settle(4.5)
                save(XCUIScreen.main.screenshot(), "D-summary-\(tag)-\(appearance)")
                app.terminate()
            }
        }
    }

    private func debugScene(_ asset: String, _ args: [String]) {
        app = XCUIApplication()
        app.launchArguments = ["-NibInkAnimationDebug", asset] + args
        app.launch()
        XCTAssertTrue(app.element("inkAnimation.meter").waitForExistence(timeout: 20))
        shotSettle(5)
    }

    private func launch(_ args: [String]) -> XCUIApplication {
        let a = XCUIApplication.freshLibrary()
        a.launchArguments += ["-NibOnboarding", "on"] + args
        a.launch()
        return a
    }

    private func save(_ shot: XCUIScreenshot, _ name: String) {
        guard let dir else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        // Drawn upright: a landscape shot's bitmap is the portrait buffer with an orientation flag.
        let screen = shot.image
        let format = UIGraphicsImageRendererFormat()
        format.scale = screen.scale
        let upright = UIGraphicsImageRenderer(size: screen.size, format: format).image { _ in screen.draw(at: .zero) }
        try? upright.pngData()?.write(to: URL(filePath: dir).appending(path: "\(name).png"))
    }

    private func settle(_ s: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    /// A pause that only lets a drawing finish before its picture: skipped when no picture is saved.
    private func shotSettle(_ s: TimeInterval) { if dir != nil { settle(s) } }
}
