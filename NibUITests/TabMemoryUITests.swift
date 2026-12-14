import XCTest

/// Tab memory leak: every tab switch left the old editor's notebook session,
/// page stack, page slots and package in memory (simulator heap after 16 editor builds: 1 editor, 16 page stacks, 16
/// sessions). An editor that goes away (tab switch, closing the active tab, Home, a notebook opened from the library
/// over it) must take its session, page stack and slots with it. The app's `live` debug command counts the instances
/// still alive (LiveObjects.swift). Freeing them must not lose ink: a stroke drawn just before a switch is on disk.
@MainActor
final class TabMemoryUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    private var base: [String] {
        ["-libraryViewMode", "grid", "-librarySort", "modified", "-NibAppearance", "light", "-editorPreferences", "<7b7d>",
         "-NibCoaches", "off", "-NibTestHooks"]
    }

    /// Biology is the last, active tab after Math, Literature, History and Journal (sample library).
    private func launchShowcase(root: String, extra: [String] = [], steps: String = "objects:done") {
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", root] + base + ["-NibSeedLibrary", "showcase",
                               "-NibOpenTabs", "Math,Literature,History,Journal", "-NibOpenNotebook", "Biology",
                               "-NibSceneSteps", steps] + extra
        app.launch()
        XCTAssertTrue(app.element("scene.done").waitForExistence(timeout: 60), "scene steps did not finish")
        settle(0.8)
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private var status: String { (app.element("debug.status").value as? String) ?? "" }

    private func statusValue(_ key: String) -> String? {
        status.split(separator: ";").first { $0.hasPrefix(key + "=") }.map { String($0.dropFirst(key.count + 1)) }
    }

    /// Types a `debug.cmd` command and returns the editor's answer.
    private func command(_ text: String) -> String {
        let field = app.element("debug.cmd")
        XCTAssertTrue(field.waitForExistence(timeout: 10), "no debug.cmd field")
        let answer = app.element("debug.answer")
        let before = (answer.value as? String) ?? ""
        field.tap()
        field.typeText(text + "\n")
        let end = Date().addingTimeInterval(3)
        while ((answer.value as? String) ?? "") == before, Date() < end { settle(0.1) }
        return (answer.value as? String) ?? ""
    }

    private func live() -> [String: Int] {
        var counts: [String: Int] = [:]
        // The answer is the same text when nothing changed: a different command in between makes each read land.
        _ = command("tapeflash")
        for part in command("live").split(separator: ";") {
            let kv = part.split(separator: "=").map(String.init)
            if kv.count == 2, let n = Int(kv[1]) { counts[kv[0]] = n }
        }
        return counts
    }

    /// The live counts once the editors that left are gone (their sessions close in the background first).
    private func liveSettled(_ name: String) -> [String: Int] {
        var counts = live()
        let end = Date().addingTimeInterval(8)
        while (counts["sessions"] ?? 0) > 1 || (counts["stacks"] ?? 0) > 1 || (counts["editors"] ?? 0) > 1, Date() < end {
            settle(1)
            counts = live()
        }
        let text = counts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
        print("TabMemory \(name): \(text)")
        let a = XCTAttachment(string: text)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        return counts
    }

    /// Nib Ink strokes on the current page (`elength`).
    private func pageEngineStrokes() -> Int {
        let answer = command("elength")
        return answer.split(separator: ";").first { $0.hasPrefix("estrokes=") }.flatMap { Int($0.dropFirst(9)) } ?? -1
    }

    private func tapTab(_ index: Int) {
        let title = app.element("editor.tabTitle.\(index)")
        guard title.waitForExistence(timeout: 5) else { return XCTFail("tab \(index) title not found") }
        title.tap()
    }

    private func activeIndex(count: Int) -> Int? {
        (0..<count).first { !app.element("editor.tabClose.\($0)").exists }
    }

    private func assertOneEditor(_ c: [String: Int], slotsAtOpen: Int, _ name: String) {
        XCTAssertEqual(c["editors"], 1, "\(name): editors still alive")
        XCTAssertEqual(c["sessions"], 1, "\(name): notebook sessions still alive")
        XCTAssertEqual(c["stacks"], 1, "\(name): page stacks still alive")
        XCTAssertLessThanOrEqual(c["slots"] ?? 99, slotsAtOpen + 2, "\(name): page slots of earlier editors still alive")
    }

    /// Two rounds over the five tabs: after nine switches only the open editor's session, page stack and slots live.
    func testTabSwitchesFreeTheEditorsLeft() {
        launchShowcase(root: "uitest-\(UUID().uuidString)")
        let atOpen = liveSettled("open")
        XCTAssertEqual(atOpen["sessions"], 1)
        XCTAssertEqual(atOpen["stacks"], 1)
        let slotsAtOpen = atOpen["slots"] ?? 0
        for target in [0, 1, 2, 3, 4, 0, 1, 2, 3] {
            tapTab(target)
            settle(1.5)
            XCTAssertEqual(activeIndex(count: 5), target, "tab \(target) did not become active")
        }
        assertOneEditor(liveSettled("after 9 switches"), slotsAtOpen: slotsAtOpen, "after 9 switches")
    }

    /// The other ways an editor goes away: a notebook opened from the library over it, closing the active tab, Home
    /// (then a notebook opened from the library).
    func testOtherExitsFreeTheEditor() {
        launchShowcase(root: "uitest-\(UUID().uuidString)",
                      steps: "wait:1;libopen:Math;wait:3;tap:editor.tabClose;wait:3;tap:editor.close;wait:3;libopen:History;wait:3;objects:done")
        assertOneEditor(liveSettled("library open, tab close, home, open"), slotsAtOpen: 3, "other exits")
    }

    /// A stroke drawn with Nib Ink right before a tab switch is in the notebook on disk afterwards: the app is killed
    /// as soon as the other tab is active and relaunched, and the page has the stroke. Autosave waits 30 s
    /// (`-NibAutosaveSeconds`), so only the switch's close can have written it.
    func testInkDrawnRightBeforeSwitchIsOnDisk() throws {
        let root = "uitest-\(UUID().uuidString)"
        launchShowcase(root: root, extra: ["-NibAnyInput", "-NibAutosaveSeconds", "30"])
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 10))
        app.typeKey("p", modifierFlags: [])
        settle(0.5)
        app.element("debug.refresh").tap()
        settle(0.3)
        let page = statusValue("page") ?? "?"
        let before = Int(statusValue("strokes") ?? "") ?? -1
        let engineBefore = pageEngineStrokes()
        print("TabMemory ink: before \(status)")
        XCTAssertEqual(statusValue("engine"), "nib", "the pen does not draw with Nib Ink: \(status)")
        // The page fills the middle of the window (the canvases are not separate accessibility elements).
        PathGesture.window = app.windows.firstMatch.frame
        let f = app.windows.firstMatch.frame
        let y = f.minY + f.height * 0.55
        try PathGesture.draw([CGPoint(x: f.minX + f.width * 0.25, y: y), CGPoint(x: f.minX + f.width * 0.5, y: y + 30),
                              CGPoint(x: f.minX + f.width * 0.7, y: y)], duration: 0.4, orientation: .portrait)
        // Straight to Journal: no wait for the autosave (1.5 s after the last change).
        tapTab(3)
        let end = Date().addingTimeInterval(5)
        while activeIndex(count: 5) != 3, Date() < end { settle(0.1) }
        XCTAssertEqual(activeIndex(count: 5), 3, "Journal did not become active")
        app.terminate()

        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", root] + base + ["-NibOpenNotebook", "Biology", "-NibSceneSteps", "objects:done"]
        app.launch()
        XCTAssertTrue(app.element("scene.done").waitForExistence(timeout: 60), "scene steps did not finish")
        settle(0.8)
        app.element("debug.refresh").tap()
        settle(0.3)
        print("TabMemory ink: after relaunch \(status)")
        XCTAssertEqual(statusValue("page"), page, "Biology reopened on another page")
        XCTAssertEqual(Int(statusValue("strokes") ?? ""), before + 1, "the stroke drawn before the switch is not on disk")
        XCTAssertEqual(pageEngineStrokes(), engineBefore + 1, "the page has no new Nib Ink stroke after the relaunch")
    }
}
