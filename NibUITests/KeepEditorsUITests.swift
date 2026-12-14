import XCTest

/// Keep editors (`-NibKeepEditors YES`): a tab left or Home keeps its editor, hidden, and a switch back shows the same
/// editor again. The app's `debug.keptEditors` element (`-NibKeepProbe`, KeptEditorProbe in KeptEditors.swift) counts
/// what the window's pool kept, took back and evicted; `debug.tabSwitch` (`-NibTabSwitchProbe`) counts bare page frames.
/// Showcase library: Math and Literature are tabs, Biology is the active third tab at launch.
@MainActor
final class KeepEditorsUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
    }

    private func launch(keep: Bool = true, extra: [String] = []) {
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAppearance", "light", "-editorPreferences", "<7b7d>", "-NibCoaches", "off",
                                "-NibSeedLibrary", "showcase", "-NibOpenTabs", "Math,Literature",
                                "-NibOpenNotebook", "Biology", "-NibTestHooks", "-NibTabSwitchProbe", "-NibKeepProbe",
                                "-NibKeepEditors", keep ? "YES" : "NO", "-NibSceneSteps", "objects:done"]
        app.launchArguments += extra
        app.launch()
        XCTAssertTrue(app.element("scene.done").waitForExistence(timeout: 40), "scene steps did not finish")
        settle(0.8)
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private struct Probe {
        var kept = 0, took = 0, evicted = 0
        var reasons = ""
    }

    private func probe() -> Probe {
        let value = (app.element("debug.keptEditors").value as? String) ?? ""
        var p = Probe()
        for part in value.split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
            switch kv.first {
            case "kept": p.kept = Int(kv.last ?? "") ?? 0
            case "took": p.took = Int(kv.last ?? "") ?? 0
            case "evicted": p.evicted = Int(kv.last ?? "") ?? 0
            case "reasons": p.reasons = kv.count > 1 ? kv[1] : ""
            default: break
            }
        }
        return p
    }

    private func bareFrames() -> Int {
        let value = (app.element("debug.tabSwitch").value as? String) ?? ""
        for part in value.split(separator: ";") where part.hasPrefix("blank=") { return Int(part.dropFirst(6)) ?? -1 }
        return -1
    }

    private func tapTab(_ index: Int) {
        let title = app.element("editor.tabTitle.\(index)")
        XCTAssertTrue(title.waitForExistence(timeout: 5), "tab \(index) title not found")
        title.tap()
        settle(1.5)
    }

    private func activeIndex(count: Int) -> Int? {
        (0..<count).first { !app.element("editor.tabClose.\($0)").exists }
    }

    /// Biology to Math (built, Biology kept), back to Biology (the kept editor), back to Math (kept too). No bare frame.
    func testSwitchBackShowsKeptEditor() {
        launch()
        for target in [0, 2, 0, 2] {
            tapTab(target)
            XCTAssertEqual(activeIndex(count: 3), target, "tab \(target) did not become active")
        }
        let p = probe()
        XCTAssertGreaterThanOrEqual(p.kept, 4, "every switch keeps the editor left: \(p)")
        XCTAssertGreaterThanOrEqual(p.took, 3, "switches back show the kept editors: \(p)")
        XCTAssertEqual(p.evicted, 0, "nothing was evicted: \(p)")
        XCTAssertEqual(bareFrames(), 0, "a switch showed a bare page")
    }

    /// Off by default: the same switches keep nothing.
    func testOffKeepsNothing() {
        launch(keep: false)
        for target in [0, 2] {
            tapTab(target)
            XCTAssertEqual(activeIndex(count: 3), target)
        }
        let p = probe()
        XCTAssertEqual(p.kept, 0, "\(p)")
        XCTAssertEqual(p.took, 0, "\(p)")
    }

    /// Home keeps the editor; the library's Open Tabs menu brings the same editor back. (The probe lives in the editor's
    /// window container, so it is read once the editor is back.)
    func testHomeAndBackKeepsEditor() {
        launch()
        let home = app.element("editor.close")
        XCTAssertTrue(home.waitForExistence(timeout: 5))
        home.tap()
        settle(1.5)
        let openTabs = app.element("library.openTabs")
        XCTAssertTrue(openTabs.waitForExistence(timeout: 10), "library Open Tabs button")
        openTabs.tap()
        let item = app.buttons["Biology"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "Open Tabs menu item")
        item.tap()
        settle(2.0)
        XCTAssertTrue(app.element("editor.close").waitForExistence(timeout: 10), "back in the editor")
        XCTAssertGreaterThanOrEqual(probe().kept, 1, "Home kept the editor: \(probe())")
        XCTAssertGreaterThanOrEqual(probe().took, 1, "the kept editor came back: \(probe())")
    }

    /// A kept tab closed from the tab row: its editor is evicted (and closes through its teardown).
    func testClosingAKeptTabEvicts() {
        launch()
        tapTab(0) // Biology kept
        let close = app.element("editor.tabClose.2")
        XCTAssertTrue(close.waitForExistence(timeout: 5), "Biology's close button")
        close.tap()
        settle(1.5)
        let p = probe()
        XCTAssertGreaterThanOrEqual(p.evicted, 1, "\(p)")
        XCTAssertTrue(p.reasons.contains("tab changed"), "\(p)")
        XCTAssertEqual(activeIndex(count: 2), 0, "Math stays active")
    }

    /// A kind switch about to move the item of a kept tab (`EditorSeam.releaseItem`, here run by the probe, `-NibKeepProbeRelease`):
    /// its kept editor is evicted at once; going back to the tab builds a new editor.
    func testReleaseItemEvictsKeptEditor() {
        launch(extra: ["-NibKeepProbeRelease"])
        tapTab(0) // Biology (the last tab) kept; the probe releases the last tab's item 0.5 s later
        settle(1.0)
        var p = probe()
        XCTAssertEqual(p.evicted, 1, "\(p)")
        XCTAssertTrue(p.reasons.contains("kind switch"), "\(p)")
        let took = p.took
        tapTab(2)
        XCTAssertEqual(activeIndex(count: 3), 2, "Biology opens again")
        p = probe()
        XCTAssertEqual(p.took, took, "a new editor, not the evicted one: \(p)")
    }
}
