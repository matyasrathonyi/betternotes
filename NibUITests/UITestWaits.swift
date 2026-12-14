import XCTest

/// Test harness reliability: waits on what the app shows instead of fixed sleeps and blind second taps.
///
/// Popovers: a tool popover sometimes looked like it stayed up after the first tap outside. On a
/// loaded build Mac the tap did land, and the popover went 4.5 to 6.4 s later (in a stress run: tap at
/// 61.74 s, still found at 66.20 s, gone at 68.11 s); 0 of 54 taps were lost. A second tap then lands on the page
/// while the popover closes (a dot of ink, an erase, a selection). So: one tap, then wait until the popover is gone.
/// A tap the app really loses (seen once, docked colour picker) is an expected failure, then one more tap.
extension XCUIApplication {
    /// How long a popover may take to go after the tap outside. The longest close seen under load was 6.4 s.
    static let popoverCloseTimeout: TimeInterval = 15

    /// Closes the popover that holds `inside` (any element in it) with one tap at `outside`, and waits until it is
    /// gone. Returns false (and attaches a screenshot through `XCTContext`) when it is still up.
    @discardableResult
    func closePopover(_ inside: XCUIElement, tapAt outside: XCUICoordinate, timeout: TimeInterval = popoverCloseTimeout,
                      file: StaticString = #filePath, line: UInt = #line) -> Bool {
        guard inside.exists else { return true }
        outside.tap()
        if inside.waitForNonExistence(timeout: timeout) { return true }
        // The docked colour picker was still up 18 s after the tap, and the tap had drawn
        // nothing: the app lost it (1 of 3 runs). An app bug, not a slow close (the slowest close seen is 6.4 s).
        // Recorded as an expected failure with a screenshot, then a second tap: only now, never during a slow close.
        XCTContext.runActivity(named: "popover still up") { activity in
            let a = XCTAttachment(screenshot: screenshot())
            a.lifetime = .keepAlways
            activity.add(a)
        }
        XCTExpectFailure("App bug (POPOVER-RETAP): a tap outside did not close the popover", options: .nonStrict()) {
            XCTFail("the popover did not close within \(Int(timeout)) s of one tap outside", file: file, line: line)
        }
        print("[popover-retap] still up \(Int(timeout)) s after one tap outside: tapping again")
        outside.tap()
        let gone = inside.waitForNonExistence(timeout: timeout)
        XCTAssertTrue(gone, "the popover did not close after a second tap outside", file: file, line: line)
        return gone
    }

    /// Opens a popover with `button` and waits for `inside` to exist. A second tap only when nothing appeared (the
    /// first tap did not reach the button). (Not `isHittable`: SwiftUI toggles in the popovers never report it.)
    func openPopover(_ button: XCUIElement, until inside: XCUIElement, timeout: TimeInterval = 10,
                     file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(button.waitForExistence(timeout: 5), "no \(button)", file: file, line: line)
        button.tap()
        if !inside.waitForExistence(timeout: timeout / 2) { button.tap() }
        XCTAssertTrue(inside.waitForExistence(timeout: timeout / 2), "the popover of \(button) did not open", file: file, line: line)
    }
}

extension XCUIApplication {
    /// DEBUG scene steps (`-NibSceneSteps`) show `scene.done` when they have run. They take longer the busier the
    /// build machine is: ObjectsUITests.testShapeTextLockAndConnector's four launches needed 16 to 24 s of a fixed 40 s
    /// wait at load 150 to 200, and a busier run passed 40 s at the fourth,
    /// longest one ("scene steps did not finish"). The wait is sized from the steps: 30 s, plus each `wait:`, plus
    /// 2.5 s a step, and prints how long they took, so the slack shows in every log.
    func waitForSceneSteps(_ steps: String, file: StaticString = #filePath, line: UInt = #line) {
        let parts = steps.split(separator: ";")
        let waits = parts.compactMap { $0.hasPrefix("wait:") ? Double($0.dropFirst(5)) : nil }.reduce(0, +)
        let budget = 30 + waits + Double(parts.count) * 2.5
        let start = Date()
        let done = element("scene.done").waitForExistence(timeout: budget)
        print(String(format: "[scene] %d steps: %@ in %.1f s (budget %.0f s)", parts.count, done ? "done" : "NOT done",
                     Date().timeIntervalSince(start), budget))
        XCTAssertTrue(done, "scene steps did not finish in \(Int(budget)) s", file: file, line: line)
    }
}

extension XCUIElement {
    /// Waits until the element can take a tap (on screen, not covered, not animating in).
    func waitUntilHittable(timeout: TimeInterval) -> Bool {
        let p = NSPredicate(format: "exists == true AND hittable == true")
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: p, object: self)], timeout: timeout) == .completed
    }

    /// Waits until the element (a text view or field) holds the keyboard focus: `typeText` needs it.
    func waitForKeyboardFocus(timeout: TimeInterval) -> Bool {
        let p = NSPredicate(format: "hasKeyboardFocus == true")
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: p, object: self)], timeout: timeout) == .completed
    }

    /// Waits until the element's value is no longer `old` (a switch or slider took a tap). Returns the new value.
    @discardableResult
    func waitForValueChange(from old: String?, timeout: TimeInterval = 5) -> String? {
        let p = NSPredicate { object, _ in ((object as? XCUIElement)?.value as? String) != old }
        _ = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: p, object: self)], timeout: timeout)
        return value as? String
    }
}

/// Files in the Nib checkout, for UI tests that read repo fixtures. Cached builds map `#filePath` (`/^co/...`,
/// `/^src/...`), so the checkout comes from `TEST_RUNNER_NIB_REPO` (seen here as `NIB_REPO`)
/// first, and from `#filePath` only in an uncached build.
enum NibRepo {
    static var root: URL {
        if let repo = ProcessInfo.processInfo.environment["NIB_REPO"], !repo.isEmpty {
            return URL(filePath: repo, directoryHint: .isDirectory)
        }
        return URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    }

    /// The path of `relative` in the checkout. A missing file is an error, so the test fails instead of skipping.
    static func path(_ relative: String) throws -> String {
        let path = root.appending(path: relative).path
        guard FileManager.default.fileExists(atPath: path) else { throw Missing(relative: relative, path: path) }
        return path
    }

    struct Missing: LocalizedError, CustomStringConvertible {
        let relative: String, path: String
        var description: String {
            "\(relative) is not at \(path): set TEST_RUNNER_NIB_REPO to the checkout"
        }
        var errorDescription: String? { description }
    }
}

/// `-editorPreferences` values for the toolbar.
enum NibToolbarPrefs {
    /// Every tool and writing tool in the bar: Elements, Laser Pointer and Draw Shape added to the default
    /// (the default leaves them out). For tests that tap those tools or walk the whole row.
    /// `{"toolbar":{"tools":[writing ... laser],"writingTools":[pen ... drawShape]}}` as hex data.
    static let full = "<7b22746f6f6c626172223a7b22746f6f6c73223a5b2277726974696e67222c22657261736572222c2274657874222c22656c656d656e74222c22696d616765222c22736861706573222c22737469636b794e6f7465222c226c61736572225d2c2277726974696e67546f6f6c73223a5b2270656e222c2270656e63696c222c22686967686c696768746572222c2274617065222c22647261775368617065225d7d7d>"
}

/// Text documents open in page view on iPad and Mac unless the document is pageless. A test names the
/// mode it means: `-NibTextPageView YES` or `NO` for one that depends on it, `TextMode.args` for one that does not.
/// `TextMode.args` is page view unless the runner sets `TEST_RUNNER_NIB_TEXT_MODE=pageless` (seen here as
/// `NIB_TEXT_MODE`), so the mode-independent tests run once in each mode.
enum TextMode {
    static var pageless: Bool { ProcessInfo.processInfo.environment["NIB_TEXT_MODE"] == "pageless" }
    static var args: [String] { ["-NibTextPageView", pageless ? "NO" : "YES"] }
}
