import XCTest

/// Chrome, tabs and icon states, each tried with the real gesture: switching tabs moves no tab and no
/// close X, a dragged tab lifts without a box shadow, the tab menu and Share panel cards sit as far
/// from the popover's bottom as from its sides, one tool shows selected after the Image card closes,
/// and the selected tool icons. Shots go
/// to `NIB_SHOT_DIR` when set.
@MainActor
final class TabChromeAndToolIconsUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    /// Biology is the last, active tab after Math, Literature, History and Journal (sample library).
    private func launch(_ steps: String = "", extra: [String] = []) {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAppearance", "dark", "-editorPreferences", NibToolbarPrefs.full, "-NibCoaches", "off",
                                "-NibSeedLibrary", "showcase", "-NibOpenTabs", "Math,Literature,History,Journal",
                                "-NibOpenNotebook", "Biology", "-NibTestHooks",
                                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryS",
                                "-NibSceneSteps", "tap:tool.writing;key:pen;wait:0.6;" + steps + "objects:done"] + extra
        app.launch()
        XCTAssertTrue(app.element("scene.done").waitForExistence(timeout: 40), "scene steps did not finish")
        settle(0.8)
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: screenshot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] else { return }
        let url = URL(filePath: dir, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try? screenshot.pngRepresentation.write(to: url.appending(path: "\(name).png"))
    }

    private func note(_ name: String, _ text: String) {
        let a = XCTAttachment(string: text)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        print("TabChrome \(name): \(text)")
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] else { return }
        try? text.write(to: URL(filePath: dir, directoryHint: .isDirectory).appending(path: "\(name).txt"),
                        atomically: true, encoding: .utf8)
    }

    private func fmt(_ r: CGRect) -> String {
        String(format: "(%.1f, %.1f, %.1f x %.1f)", r.minX, r.minY, r.width, r.height)
    }

    // MARK: The tab itself does not move

    /// Frames of each tab's close X and title, by tab index (the active tab's ids have no index).
    private func tabFrames(count: Int) -> [String: CGRect] {
        var out: [String: CGRect] = [:]
        for i in 0..<count {
            let close = app.element("editor.tabClose.\(i)")
            let x = close.exists ? close : app.element("editor.tabClose")
            if x.exists { out["close.\(i)"] = x.frame }
            let cell = app.element("editor.tab.\(i)")
            if cell.exists { out["tab.\(i)"] = cell.frame }
        }
        return out
    }

    private func activeIndex(count: Int) -> Int? {
        (0..<count).first { !app.element("editor.tabClose.\($0)").exists }
    }

    /// Tapping another tab (and back) leaves every tab and every close X where it was, within 1 pt, from
    /// the first frames of the new tab on (the stable controls rule).
    func testTabSwitchKeepsEveryTabAndCloseInPlace() {
        launch()
        let count = 5
        XCTAssertEqual(activeIndex(count: count), 4, "Biology should be the active, last tab")
        let before = tabFrames(count: count)
        XCTAssertEqual(before.keys.filter { $0.hasPrefix("close.") }.count, count, "close buttons: \(before.keys.sorted())")
        shot("d1-tabs-before")
        var report: [String] = []
        for target in [2, 0, 4, 3] {
            let title = app.element("editor.tabTitle.\(target)")
            guard title.waitForExistence(timeout: 5) else {
                XCTFail("tab \(target) title not found")
                continue
            }
            title.tap()
            // Sample while the new tab opens: the first frames are where a jump shows.
            var samples: [[String: CGRect]] = []
            let start = Date()
            while Date().timeIntervalSince(start) < 1.6 {
                if activeIndex(count: count) == target { samples.append(tabFrames(count: count)) }
                if samples.count == 1 { shot("d1-tabs-to-\(target)-first") }
            }
            XCTAssertFalse(samples.isEmpty, "tab \(target) did not become active")
            settle(0.6)
            samples.append(tabFrames(count: count))
            shot("d1-tabs-to-\(target)")
            for (n, s) in samples.enumerated() {
                for (key, r) in before {
                    guard let now = s[key] else {
                        report.append("to \(target) sample \(n): \(key) missing")
                        continue
                    }
                    let dx = abs(now.minX - r.minX), dw = abs(now.width - r.width), dy = abs(now.minY - r.minY)
                    if dx > 1 || dw > 1 || dy > 1 {
                        report.append("to \(target) sample \(n): \(key) \(fmt(r)) -> \(fmt(now))")
                    }
                }
            }
        }
        let text = report.joined(separator: "\n")
        let a = XCTAttachment(string: text.isEmpty ? "no jumps" : text)
        a.name = "tab-switch-jumps"
        a.lifetime = .keepAlways
        add(a)
        XCTAssertTrue(report.isEmpty, "tabs moved on switch:\n" + text)
    }

    // MARK: Dragging a tab

    /// Hold a tab and drag it one place to the right: the order changes and the row settles back with
    /// every close X on the 226 pt pitch.
    func testTabDragReordersAndSettles() {
        launch()
        let title = app.element("editor.tabTitle.1")
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        let label = title.label
        let from = title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let to = from.withOffset(CGVector(dx: 240, dy: 0))
        from.press(forDuration: 0.6, thenDragTo: to, withVelocity: 300, thenHoldForDuration: 0.5)
        settle(0.8)
        shot("d1-tab-drag-after")
        XCTAssertEqual(app.element("editor.tabTitle.2").label, label, "the dragged tab should be third now")
        let closes = (0..<4).compactMap { i -> CGFloat? in
            let e = app.element("editor.tabClose.\(i)")
            return e.exists ? e.frame.midX : nil
        }
        for (a, b) in zip(closes, closes.dropFirst()) {
            XCTAssertEqual(b - a, 226, accuracy: 1, "close X pitch after the drag: \(closes)")
        }
    }

    // MARK: Concentric cards

    func testTabMenuAndSharePanelShots() {
        launch()
        app.element("editor.tabMenu").tap()
        XCTAssertTrue(app.element("tabMenu.title").waitForExistence(timeout: 5))
        settle(1.0)
        shot("d1-tab-menu")
        // The popover's fill equals the dark canvas on the simulator, so its edge is read
        // from the accessibility frames: the last card's bottom row to the popover's bottom.
        let popover = app.popovers.firstMatch
        let last = app.element("tabMenu.closeOthers")
        let gap = popover.frame.maxY - last.frame.maxY
        note("d1-tab-menu-frames", "popover \(fmt(popover.frame)) closeOthers \(fmt(last.frame)) "
             + "page \(fmt(app.element("tabMenu").frame)) gap \(gap)")
        XCTAssertEqual(gap, 18, accuracy: 1.5, "the tab menu's last card should end 18 pt above the popover's bottom")
        app.element("editor.tabMenu").tap()
        settle(0.8)
        app.element("editor.share").tap()
        settle(1.2)
        shot("d1-share-panel")
    }

    // MARK: One tool selected

    private var selectedTools: [String] {
        ["tool.lasso", "tool.writing", "tool.eraser", "tool.text", "tool.element", "tool.image", "tool.shapes",
         "tool.stickyNote", "tool.laser"].filter { id in
            let e = app.element(id)
            return e.exists && (e.value as? String) == "1"
        }
    }

    /// Shapes, then Image, then a tap outside the Image card: one tool shows selected, and the sub-bar
    /// under the row is that tool's.
    func testImageCardCloseLeavesOneToolSelected() {
        launch()
        for first in ["tool.shapes", "tool.stickyNote", "tool.writing", "tool.eraser"] {
            app.element(first).tap()
            settle(0.6)
            app.element("tool.image").tap()
            settle(0.9)
            shot("d1-image-over-\(first)")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.7)).tap()
            settle(0.9)
            shot("d1-image-closed-\(first)")
            let on = selectedTools
            XCTAssertEqual(on.count, 1, "after \(first), Image, outside: selected \(on)")
            let shapesBar = app.element("shape.subbar").exists, stickyBar = app.element("sticky.subbar").exists
            if shapesBar { XCTAssertEqual(on, ["tool.shapes"], "the Shapes sub-bar shows with \(on) selected") }
            if stickyBar { XCTAssertEqual(on, ["tool.stickyNote"], "the Sticky sub-bar shows with \(on) selected") }
        }
    }

    // MARK: Icon states

    func testSelectedToolIconShots() {
        launch()
        for tool in ["tool.lasso", "tool.writing", "tool.eraser", "tool.text", "tool.shapes", "tool.stickyNote", "tool.laser"] {
            app.element(tool).tap()
            settle(0.7)
            shot("d1-icons-\(tool)")
        }
        app.element("tool.writing").tap()
        settle(0.6)
        for sub in ["tool.pencil", "tool.highlighter", "tool.tape", "tool.drawShape", "tool.pen"] {
            let e = app.element(sub)
            guard e.exists else { continue }
            e.tap()
            settle(0.5)
            shot("d1-subtool-\(sub)")
        }
        app.element("tool.eraser").tap()
        settle(0.6)
        shot("d1-subtool-eraser")
    }
}
