import XCTest

/// The library's first-sync bar: DEBUG `-NibSimulateFirstSync 120` feeds a first sync of 120 items
/// through the real progress model (`FirstSyncProgress`) on a test library. `testBarRunsAndHidesByItself` watches one
/// live run: finding with no percentage, a determinate download, done, then gone, with the library usable throughout.
/// `testCaptures` holds the timeline (`-NibSimulateFirstSyncAt`) at finding, 0 percent, mid and done for screenshots,
/// light and dark; they go to the attachments and to `TEST_RUNNER_NIB_SHOT_DIR` when set. On an iPhone simulator
/// the device is held portrait.
@MainActor
final class FirstSyncProgressUITests: XCTestCase {
    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = PhoneRun.orientation
    }

    private func launch(_ extra: [String], appearance: String = "light") -> XCUIApplication {
        let app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibSeedLibrary", "showcase", "-NibAppearance", appearance,
                                "-nib.onboarding.goodnotesOffered", "YES", "-nib.onboarding.stage", "done",
                                "-NibSimulateFirstSync", "120"] + extra
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 30), "no library")
        return app
    }

    private func value(_ e: XCUIElement) -> String { e.value as? String ?? "" }

    private func waitForValue(_ e: XCUIElement, timeout: TimeInterval, _ test: @escaping (String) -> Bool) -> Bool {
        let p = NSPredicate { _, _ in e.exists && test(e.value as? String ?? "") }
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: p, object: nil)], timeout: timeout) == .completed
    }

    func testBarRunsAndHidesByItself() {
        let app = launch(["-NibSimulateFirstSyncPace", "4"])
        let bar = app.element("library.firstSync")
        XCTAssertTrue(bar.waitForExistence(timeout: 10), "no first-sync bar")
        XCTAssertTrue(waitForValue(bar, timeout: 10) { $0.hasPrefix("finding") }, value(bar))
        XCTAssertTrue(bar.label.hasPrefix("Syncing your library from iCloud"), bar.label)
        // The library below works while the bar shows.
        XCTAssertTrue(app.element("library.new").isHittable, "the bar covers the library")
        XCTAssertTrue(waitForValue(bar, timeout: 20) { $0.hasPrefix("downloading") }, value(bar))
        XCTAssertTrue(bar.label.hasPrefix("Downloading your library,"), bar.label)
        // Items arrive: the count goes up (the finished line shows 2.5 s, too short to catch reliably on a loaded
        // simulator; `testCaptures` and the package tests hold it).
        XCTAssertTrue(waitForValue(bar, timeout: 45) { v in
            v.hasPrefix("downloading") && (Int(v.split(separator: " ").last?.split(separator: "/").first ?? "") ?? 0) > 0
        }, "no items arrived")
        XCTAssertTrue(bar.waitForNonExistence(timeout: 60), "the bar did not hide by itself")
        XCTAssertTrue(app.element("library.new").isHittable)
    }

    func testCaptures() {
        // Simulation seconds (pace 1): 1 finding, 2.5 downloading 0 of 120, 6 downloading 60 of 120, 11.5 done.
        let holds: [(name: String, at: String, value: String)] = [
            ("finding", "1", "finding 60"),
            ("start", "2.5", "downloading 0/120"),
            ("mid", "6", "downloading 60/120"),
            ("done", "11.5", "finished 120"),
        ]
        let device = PhoneRun.isPhone ? "iphone" : "ipad"
        for appearance in ["light", "dark"] {
            for hold in holds {
                let app = launch(["-NibSimulateFirstSyncAt", hold.at], appearance: appearance)
                let bar = app.element("library.firstSync")
                XCTAssertTrue(bar.waitForExistence(timeout: 10), hold.name)
                XCTAssertEqual(value(bar), hold.value, hold.name)
                if hold.name == "finding", appearance == "light" {
                    // The indeterminate bar sweeps: two pictures of it a moment apart differ.
                    let a = bar.screenshot().pngRepresentation
                    RunLoop.current.run(until: Date().addingTimeInterval(0.5))
                    XCTAssertNotEqual(a, bar.screenshot().pngRepresentation, "the indeterminate bar does not move")
                }
                shot("\(device)-\(appearance)-\(hold.name)")
                app.terminate()
            }
        }
    }

    /// Largest accessibility text: the line wraps and the bar grows instead of cutting it.
    func testLargestText() {
        let app = launch(["-NibSimulateFirstSyncAt", "6", "-UIPreferredContentSizeCategoryName",
                          "UICTContentSizeCategoryAccessibilityXXXL"])
        let bar = app.element("library.firstSync")
        XCTAssertTrue(bar.waitForExistence(timeout: 10))
        XCTAssertEqual(value(bar), "downloading 60/120")
        shot("\(PhoneRun.isPhone ? "iphone" : "ipad")-largest-text-mid")
    }

    private func shot(_ name: String) {
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? screenshot.pngRepresentation.write(to: URL(filePath: dir).appending(path: "\(name).png"))
        }
    }
}
