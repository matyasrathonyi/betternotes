import XCTest

/// Motion pass: animations must not jump, must match between similar motions and must be interruptible.
/// - The pages sidebar tapped again half way through its slide turns back from where it shows (no jump): toggled from
///   the app at a set time (`debug.cmd sidebarflip`), and with a real quick double tap on its button.
/// - The time keeper and zoom window options open and close on Nib's popover motion, not UIKit's 0.53 s.
/// - A page pushed inside a panel slides on Nib's timing (`PanelSlide`, about 180 ms).
@MainActor
final class PanelMotionUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    private func launch() {
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "motion-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                               "-NibAppearance", "dark", "-NibOpenNotebook", "Biology", "-NibCoaches", "off",
                               "-NibTestHooks", "-NibAnyInput", "-editorPreferences", "<7b7d>"]
        // Recordings and paired timings add launch arguments (`TEST_RUNNER_NIB_EXTRA_ARGS`, space separated).
        if let extra = ProcessInfo.processInfo.environment["NIB_EXTRA_ARGS"] {
            app.launchArguments += extra.split(separator: " ").map(String.init)
        }
        app.launch()
        XCTAssertTrue(app.element("canvas.0").waitForExistence(timeout: 60), "the notebook did not open")
        settle(1)
    }

    func testSidebarTurnsBackMidToggle() {
        launch()
        // One plain toggle each way: the largest step from one frame to the next.
        XCTAssertEqual(command("sidebarflip 0"), "started")
        let open = read("sidebarflip?")
        XCTAssertEqual(command("sidebarflip 0"), "started")
        let close = read("sidebarflip?")
        // Open, and 90 ms in (about half way) tapped again.
        XCTAssertEqual(command("sidebarflip 90"), "started")
        let flip = read("sidebarflip?")
        print("SIDEBARFLIP open \(open) | close \(close) | flip \(flip)")
        let plain = max(step(open, 0), step(close, 0)), plainPage = max(step(open, 1), step(close, 1))
        XCTAssertTrue(flip.contains("toggles=2,"), "the second toggle did not run: \(flip)")
        XCTAssertTrue(flip.contains("end=0,0.0,0.0"), "the flip did not settle closed and in place: \(flip)")
        // A turn back adds no step larger than a plain toggle's (a jump would be a large part of the 373 pt width).
        XCTAssertLessThanOrEqual(step(flip, 0), plain + 4, "the sidebar jumped when turned back: \(flip) vs \(open), \(close)")
        XCTAssertLessThanOrEqual(step(flip, 1), plainPage + 4, "the page jumped when turned back: \(flip) vs \(open), \(close)")
    }

    /// A real finger: the sidebar button tapped twice quickly (one gesture, so XCUITest does not wait for the slide to
    /// end between the taps). The second tap lands while the sidebar slides; it turns back without a jump.
    func testSidebarDoubleTapMidSlide() {
        launch()
        XCTAssertEqual(command("sidebarflip 0"), "started")
        let open = read("sidebarflip?")
        XCTAssertEqual(command("sidebarflip 0"), "started")
        let close = read("sidebarflip?")
        XCTAssertEqual(command("sidebarwatch"), "started")
        app.element("editor.sidebar").tap(withNumberOfTaps: 2, numberOfTouches: 1)
        let watched = read("sidebarflip?")
        print("SIDEBARTAP open \(open) | close \(close) | double tap \(watched)")
        XCTAssertTrue(watched.contains("toggles=2,"), "the second tap did not toggle: \(watched)")
        XCTAssertTrue(watched.contains("end=0,0.0,0.0"), "not closed and in place after two taps: \(watched)")
        XCTAssertLessThanOrEqual(step(watched, 0), max(step(open, 0), step(close, 0)) + 4, "the sidebar jumped: \(watched)")
        XCTAssertLessThanOrEqual(step(watched, 1), max(step(open, 1), step(close, 1)) + 4, "the page jumped: \(watched)")
    }

    func testAccessoryPopoversUseNibMotion() {
        launch()
        app.typeKey("p", modifierFlags: [])
        // Time keeper: K, then its tile opens the panel.
        app.typeKey("k", modifierFlags: [])
        let tile = app.element("timeKeeper.tile")
        XCTAssertTrue(tile.waitForExistence(timeout: 5), "K did not open the time keeper")
        tile.tap()
        XCTAssertTrue(app.element("timeKeeper.mode").waitForExistence(timeout: 5), "no time keeper panel")
        settle(0.5)
        app.element("canvas.0").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)).tap()
        XCTAssertTrue(app.element("timeKeeper.mode").waitForNonExistence(timeout: 3), "the time keeper panel stayed")
        let keeper = command("popmotion")
        print("POPMOTION timeKeeper \(keeper)")
        XCTAssertTrue(keeper.contains("open=timeKeeper.panel") && keeper.contains(",nib,"), keeper)
        XCTAssertTrue(keeper.contains("close=timeKeeper.panel") && keeper.hasSuffix(",nib"), keeper)

        // Zoom window: its options from `...`, closed with Close.
        app.element("tool.accessories").tap()
        let row = app.buttons["Zoom Window"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "Accessories menu has no Zoom Window")
        row.tap()
        XCTAssertTrue(app.element("zoomtool_dots").waitForExistence(timeout: 5), "no zoom window")
        app.element("zoomtool_dots").tap()
        XCTAssertTrue(app.switches["zoomWindow.returnHeight.enabled"].waitForExistence(timeout: 5), "no options")
        settle(0.5)
        // Its Close (a tap on the debug field would close it from outside first).
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(app.switches["zoomWindow.returnHeight.enabled"].waitForNonExistence(timeout: 3), "options stayed")
        let zoom = command("popmotion")
        print("POPMOTION zoomOptions \(zoom)")
        XCTAssertTrue(zoom.contains("open=zoomWindow.options") && zoom.contains(",nib,"), zoom)
        XCTAssertTrue(zoom.contains("close=zoomWindow.options") && zoom.hasSuffix(",nib"), zoom)
    }

    func testPanelPushSlidesOnNibTiming() {
        launch()
        app.element("editor.more").tap()
        let erase = app.element("more.eraseByType")
        XCTAssertTrue(erase.waitForExistence(timeout: 5), "no More panel")
        erase.tap()
        XCTAssertTrue(app.element("more.erase.pen").waitForExistence(timeout: 3), "no inner page")
        settle(0.5)
        app.element("panel.back").tap()
        XCTAssertTrue(erase.waitForExistence(timeout: 3), "back did not return")
        settle(0.5)
        // Closed first: the debug field takes no focus while the panel is up.
        app.element("canvas.0").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)).tap()
        XCTAssertTrue(erase.waitForNonExistence(timeout: 3), "the panel stayed")
        let slides = command("panelslide?")
        print("PANELSLIDE \(slides)")
        // Panel jumps: the card changes height with the slide, a little each frame, and keeps its top edge
        // (it grew to full height in one frame coming back, and jumped after the push).
        let card = command("panelcard?")
        print("PANELCARD \(card)")
        for part in card.split(separator: ";").map(String.init) {
            let change = number(after: "change ", in: part)
            XCTAssertGreaterThan(change, 50, "Erase by Type and More differ in height: \(part)")
            XCTAssertLessThanOrEqual(number(after: "top ", in: part), 1, "the card's top edge moved: \(part)")
            XCTAssertLessThan(number(after: "step ", in: part), change * 0.6, "the card changed height in one frame: \(part)")
        }
        let push = number(after: "push ", in: slides), pop = number(after: "pop ", in: slides)
        // 180 ms on the curve; a loaded simulator adds frames, UIKit's push was about 500 ms.
        XCTAssertLessThan(push, 330, slides)
        XCTAssertLessThan(pop, 330, slides)
    }

    /// For a screen recording (`xcrun simctl io <sim> recordVideo`), run with `TEST_RUNNER_NIB_RECORD=1`: each motion
    /// once, a second apart, with the wall clock printed (`MOTIONMARK <epoch> <what>`) to find it in the video.
    func testRecordingPass() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["NIB_RECORD"] == "1", "only for recordings")
        launch()
        func mark(_ what: String) { print(String(format: "MOTIONMARK %.3f %@", Date().timeIntervalSince1970, what)) }
        let sidebar = app.element("editor.sidebar")
        mark("sidebar open"); sidebar.tap(); settle(1.2)
        mark("sidebar close"); sidebar.tap(); settle(1.2)
        mark("more open"); app.element("editor.more").tap(); settle(1.2)
        mark("more push"); app.element("more.eraseByType").tap(); settle(1.2)
        mark("more pop"); app.element("panel.back").tap(); settle(1.2)
        mark("more close"); app.element("canvas.0").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)).tap(); settle(1.2)
        app.typeKey("p", modifierFlags: [])
        app.typeKey("k", modifierFlags: [])
        settle(1)
        mark("keeper open"); app.element("timeKeeper.tile").tap(); settle(1.2)
        mark("keeper close"); app.element("canvas.0").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)).tap(); settle(1.2)
        mark("end")
    }

    /// Paired menu timings (`TEST_RUNNER_NIB_MENUTIMES=1`): More opened and closed ten times, a second apart; the
    /// `menu` field events (`[NibField] perf`) go to the simulator's log.
    func testMoreOpenTimes() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["NIB_MENUTIMES"] == "1", "only for timings")
        launch()
        settle(2)
        let more = app.element("editor.more"), erase = app.element("more.eraseByType")
        for _ in 0..<10 {
            more.tap()
            XCTAssertTrue(erase.waitForExistence(timeout: 5), "no More panel")
            settle(0.6)
            app.element("canvas.0").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)).tap()
            XCTAssertTrue(erase.waitForNonExistence(timeout: 3), "the panel stayed")
            settle(1)
        }
    }

    // MARK: Helpers

    /// Waits for a probe that answers `running` until it is done.
    private func read(_ verb: String) -> String {
        var r = ""
        let end = Date().addingTimeInterval(8)
        repeat {
            settle(0.4)
            r = command(verb)
        } while (r == "running" || r.isEmpty) && Date() < end
        return r
    }

    /// The `i`th number after `steps=`.
    private func step(_ s: String, _ i: Int) -> Double {
        guard let r = s.range(of: "steps=") else { return .infinity }
        let parts = s[r.upperBound...].prefix { $0 != ";" }.split(separator: ",")
        return parts.count > i ? Double(parts[i]) ?? .infinity : .infinity
    }

    private func number(after key: String, in s: String) -> Double {
        guard let r = s.range(of: key) else { return .infinity }
        return Double(s[r.upperBound...].prefix { "0123456789.".contains($0) }) ?? .infinity
    }

    private func command(_ text: String) -> String {
        let field = app.element("debug.cmd")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let answer = app.element("debug.answer")
        let before = (answer.value as? String) ?? ""
        field.tap()
        if (field.value(forKey: "hasKeyboardFocus") as? Bool) != true { settle(0.5); field.tap() }
        field.typeText(text + "\n")
        let end = Date().addingTimeInterval(2)
        while ((answer.value as? String) ?? "") == before, Date() < end { Thread.sleep(forTimeInterval: 0.1) }
        if app.keyboards.count > 0, app.element("debug.refresh").exists { app.element("debug.refresh").tap() }
        settle(0.3)
        return (answer.value as? String) ?? ""
    }

    private func settle(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
}
