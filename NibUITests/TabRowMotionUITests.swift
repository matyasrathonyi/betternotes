import XCTest

/// Tab row motion (animations must not jump or flicker and must be interruptible). A dropped tab slides
/// into its place from where the finger left it, and opening and closing tabs slide the others instead of rebuilding
/// the row. `testTabRowMotionSequence` runs open, close, close of the open tab and a drop for a screen recording
/// (`xcrun simctl io <udid> recordVideo`, read frame by frame); `testDroppedTabLandsFromFinger` reads
/// the drop's landing from the `editor.tabLanding` probe (`-NibTestHooks`, DEBUG).
@MainActor
final class TabRowMotionUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    /// Math, Literature, then Biology open and active (three tabs, all on screen).
    private func launch(steps: String) {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAppearance", "dark", "-editorPreferences", NibToolbarPrefs.full, "-NibCoaches", "off",
                                "-NibSeedLibrary", "showcase", "-NibOpenTabs", "Math,Literature",
                                "-NibOpenNotebook", "Biology", "-NibTestHooks",
                                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryS",
                                "-NibSceneSteps", steps + "objects:done"]
        app.launch()
        XCTAssertTrue(app.element("scene.done").waitForExistence(timeout: 60), "scene steps did not finish")
        settle(0.8)
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func titles(count: Int) -> [String] {
        (0..<count).map { i in
            let t = app.element("editor.tabTitle.\(i)")
            if t.exists { return t.label.replacingOccurrences(of: "Tab ", with: "") }
            return app.element("editor.tabMenu").label.replacingOccurrences(of: ", tab menu", with: "")
        }
    }

    /// Holds tab `index` and drops it `dx` points to the right.
    private func drag(tab index: Int, by dx: CGFloat) {
        let title = app.element("editor.tabTitle.\(index)")
        XCTAssertTrue(title.waitForExistence(timeout: 5), "tab \(index) title not found")
        let from = title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        from.press(forDuration: 0.6, thenDragTo: from.withOffset(CGVector(dx: dx, dy: 0)), withVelocity: 300,
                   thenHoldForDuration: 0.3)
    }

    /// For a recording: History opens as a fourth tab (the row of the editor that takes over), Math (inactive)
    /// closes, the open tab (History) closes, then the first tab is dropped past the second one.
    func testTabRowMotionSequence() {
        launch(steps: "wait:1.5;libopen:History;wait:2;tap:editor.tabClose.0;wait:1.5;tap:editor.tabClose;wait:2.5;")
        XCTAssertEqual(titles(count: 2), ["Literature", "Biology"], "tabs after open and two closes")
        settle(1)
        drag(tab: 0, by: 330)
        settle(1.5)
        XCTAssertEqual(titles(count: 2), ["Biology", "Literature"], "the dropped tab should be second")
    }

    /// The first tab, dropped 330 pt to the right (past the second tab's middle, short of the third's), takes the
    /// second place (226 pt on) and slides back there from where the finger left it: about 104 pt past its place when
    /// the row takes the drop, still well past it on the first frame, closer on every frame after, and in its place at
    /// the end.
    func testDroppedTabLandsFromFinger() {
        launch(steps: "")
        let before = titles(count: 3)
        drag(tab: 0, by: 330)
        settle(1)
        XCTAssertEqual(titles(count: 3), [before[1], before[0], before[2]], "the dropped tab should be second")
        let probe = app.element("editor.tabLanding")
        XCTAssertTrue(probe.waitForExistence(timeout: 2), "no landing probe (DEBUG build with -NibTestHooks?)")
        let value = probe.value as? String ?? ""
        let add = XCTAttachment(string: value)
        add.name = "tab-landing"
        add.lifetime = .keepAlways
        self.add(add)
        print("TabRowMotion landing: \(value)")
        let parts = Dictionary(value.split(separator: ";").compactMap { p -> (String, String)? in
            let kv = p.split(separator: "=", maxSplits: 1).map(String.init)
            return kv.count == 2 ? (kv[0], kv[1]) : nil
        }, uniquingKeysWith: { a, _ in a })
        guard let start = parts["start"].flatMap(Double.init),
              let trace = parts["trace"]?.split(separator: ",").compactMap({ Double($0) }), !trace.isEmpty else {
            return XCTFail("landing probe: \(value)")
        }
        // 226 pt tabs: the tab's middle is 330 pt right of where it was, its new place 226 pt right.
        XCTAssertGreaterThan(start, 60, "the dropped tab should start where the finger left it, past its place")
        XCTAssertLessThan(start, 140, "the dropped tab should start where the finger left it")
        XCTAssertGreaterThan(trace[0], 0.15 * start, "first frame: the tab jumped to its place (\(value))")
        for (a, b) in zip(trace, trace.dropFirst()) {
            XCTAssertLessThanOrEqual(abs(b), abs(a) + 0.5, "the tab moved away from its place (\(value))")
        }
        XCTAssertEqual(trace.last ?? 99, 0, accuracy: 0.5, "the tab did not reach its place (\(value))")
    }
}
