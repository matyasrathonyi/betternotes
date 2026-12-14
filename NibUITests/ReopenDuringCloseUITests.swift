import XCTest

/// Reopening a notebook while its close may still run. A stroke is drawn with Nib Ink,
/// the editor leaves (another tab, Home) with its save held 2 s (`-NibSlowClose 2`), and the same notebook is opened again
/// at once: from its own tab during the save, by a touch-down head start on its tab right after the switch, and from the
/// library right after Home. Afterwards the stroke is on screen, exactly one notebook session is alive at rest, and after
/// a relaunch the stroke is on disk. Autosave waits 30 s (`-NibAutosaveSeconds`), so only the close can have written it.
/// `closeWaits` (the `live` command) counts opens that had to wait for a close of their notebook (`ClosingPackages`).
@MainActor
final class ReopenDuringCloseUITests: XCTestCase {
    var app: XCUIApplication!
    private var root = ""

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    /// Sorted by name: Biology's cover is on screen in the library (by date edited it was below the fold after the save).
    private var base: [String] {
        ["-libraryViewMode", "grid", "-librarySort", "name", "-NibAppearance", "light", "-editorPreferences", "<7b7d>",
         "-NibCoaches", "off", "-NibTestHooks"]
    }

    /// Biology (index 4) is the active tab after Math, Literature, History and Journal (sample library).
    private func launchShowcase(steps: String = "objects:done") {
        root = "uitest-\(UUID().uuidString)"
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", root] + base + ["-NibSeedLibrary", "showcase",
                               "-NibOpenTabs", "Math,Literature,History,Journal", "-NibOpenNotebook", "Biology",
                               "-NibSceneSteps", steps, "-NibAnyInput", "-NibAutosaveSeconds", "30",
                               "-NibSlowClose", "2"]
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

    private func refreshedStatus() -> String {
        app.element("debug.refresh").tap()
        settle(0.3)
        return status
    }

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
        _ = command("tapeflash")
        for part in command("live").split(separator: ";") {
            let kv = part.split(separator: "=").map(String.init)
            if kv.count == 2, let n = Int(kv[1]) { counts[kv[0]] = n }
        }
        return counts
    }

    /// The live counts once the editors that left are gone.
    private func liveSettled(_ name: String) -> [String: Int] {
        var counts = live()
        let end = Date().addingTimeInterval(8)
        while (counts["sessions"] ?? 0) > 1 || (counts["editors"] ?? 0) > 1, Date() < end {
            settle(1)
            counts = live()
        }
        let text = counts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
        print("ReopenDuringClose \(name): \(text)")
        let a = XCTAttachment(string: text)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        return counts
    }

    private func pageEngineStrokes() -> Int {
        command("elength").split(separator: ";").first { $0.hasPrefix("estrokes=") }.flatMap { Int($0.dropFirst(9)) } ?? -1
    }

    private func tapTab(_ index: Int) {
        let title = app.element("editor.tabTitle.\(index)")
        guard title.waitForExistence(timeout: 5) else { return XCTFail("tab \(index) title not found") }
        title.tap()
    }

    private func activeIndex(count: Int) -> Int? {
        (0..<count).first { !app.element("editor.tabClose.\($0)").exists }
    }

    private func waitActive(_ index: Int, timeout: TimeInterval = 10) {
        let end = Date().addingTimeInterval(timeout)
        while activeIndex(count: 5) != index, Date() < end { settle(0.1) }
        XCTAssertEqual(activeIndex(count: 5), index, "tab \(index) did not become active")
    }

    /// Draws one stroke on Biology's current page. Returns the page, its stroke count and its Nib Ink stroke count before.
    private func drawStroke() throws -> (page: String, strokes: Int, engine: Int) {
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 10))
        app.typeKey("p", modifierFlags: [])
        settle(0.5)
        _ = refreshedStatus()
        let page = statusValue("page") ?? "?"
        let strokes = Int(statusValue("strokes") ?? "") ?? -1
        let engine = pageEngineStrokes()
        XCTAssertEqual(statusValue("engine"), "nib", "the pen does not draw with Nib Ink: \(status)")
        PathGesture.window = app.windows.firstMatch.frame
        let f = app.windows.firstMatch.frame
        let y = f.minY + f.height * 0.55
        try PathGesture.draw([CGPoint(x: f.minX + f.width * 0.25, y: y), CGPoint(x: f.minX + f.width * 0.5, y: y + 30),
                              CGPoint(x: f.minX + f.width * 0.7, y: y)], duration: 0.4, orientation: .portrait)
        return (page, strokes, engine)
    }

    /// Biology is open again on the same page with the stroke on screen, one session lives at rest, and after a
    /// relaunch the stroke is on disk.
    private func expectStroke(_ before: (page: String, strokes: Int, engine: Int), _ name: String) {
        settle(1)
        let shown = refreshedStatus()
        print("ReopenDuringClose \(name): reopened \(shown)")
        XCTAssertEqual(statusValue("page"), before.page, "\(name): Biology reopened on another page")
        XCTAssertEqual(Int(statusValue("strokes") ?? ""), before.strokes + 1, "\(name): the stroke is not on screen")
        XCTAssertEqual(pageEngineStrokes(), before.engine + 1, "\(name): no new Nib Ink stroke on screen")
        let counts = liveSettled(name)
        XCTAssertEqual(counts["sessions"], 1, "\(name): sessions alive at rest")
        XCTAssertEqual(counts["editors"], 1, "\(name): editors alive at rest")
        app.terminate()

        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", root] + base + ["-NibOpenNotebook", "Biology", "-NibSceneSteps", "objects:done"]
        app.launch()
        XCTAssertTrue(app.element("scene.done").waitForExistence(timeout: 60), "scene steps did not finish")
        settle(0.8)
        _ = refreshedStatus()
        print("ReopenDuringClose \(name): after relaunch \(status)")
        XCTAssertEqual(statusValue("page"), before.page, "\(name): Biology relaunched on another page")
        XCTAssertEqual(Int(statusValue("strokes") ?? ""), before.strokes + 1, "\(name): the stroke is not on disk")
    }

    /// Biology's own tab tapped while its save (on the way to Journal) runs: it opens again after the save.
    func testOwnTabDuringTheSave() throws {
        launchShowcase()
        let before = try drawStroke()
        tapTab(3)
        settle(0.3)
        tapTab(4)
        waitActive(4, timeout: 15)
        expectStroke(before, "own tab during the save")
    }

    /// Back to Biology by its tab as soon as the switch to Journal (which waited for Biology's save) is done: the touch-down
    /// head start opens Biology at once.
    func testHeadStartBackRightAfterTheSwitch() throws {
        launchShowcase()
        let before = try drawStroke()
        tapTab(3)
        waitActive(3, timeout: 15)
        tapTab(4)
        waitActive(4, timeout: 15)
        expectStroke(before, "head start back")
    }

    /// Home (the editor stays while Biology saves), then Biology from the library as soon as the library is back. The
    /// Home tap and the library open are the app's scripted steps (`tap:editor.close`, `libopen:Biology`, what a tap on
    /// the cover does), 12 s after launch, so the test draws the stroke first: a real cover tap after Home did not open
    /// the notebook in this launch setup, without this change too.
    func testLibraryRightAfterHome() throws {
        launchShowcase(steps: "objects:done;wait:12;tap:editor.close;wait:2.8;libopen:Biology")
        let before = try drawStroke()
        let home = app.element("editor.close")
        XCTAssertTrue(home.waitForNonExistence(timeout: 20), "the editor did not go Home")
        XCTAssertTrue(app.element("editor.close").waitForExistence(timeout: 20), "Biology did not open again")
        waitActive(4, timeout: 15)
        expectStroke(before, "library after Home")
    }
}
