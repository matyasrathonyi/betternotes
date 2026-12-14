import XCTest

/// Tabs moved around when switching between open notebooks. Every
/// tab keeps its order, width and place on screen while the user taps from tab to tab, also when a
/// title is long and when the row is wider than the screen and scrolled. Shots and notes go to
/// `NIB_SHOT_DIR` when set.
@MainActor
final class TabSwitchKeepsPlaceUITests: XCTestCase {
    var app: XCUIApplication!
    /// One storage root per test, so a relaunch finds the same library and tabs.
    private var root = "uitest-s8-\(UUID().uuidString)"

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    /// A 27 character title: wider than an inactive tab's title area once its chevron is added.
    static let midTitle = "Organic Chemistry Lecture 7"

    private func launch(tabs: String?, open: String?, seed: Bool = true) {
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", root, "-libraryViewMode", "grid", "-librarySort", "modified",
                               "-NibAppearance", "dark", "-editorPreferences", "<7b7d>", "-NibCoaches", "off",
                               "-NibTestHooks", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryS"]
        if seed { app.launchArguments += ["-NibSeedLibrary", "showcase"] }
        if let tabs { app.launchArguments += ["-NibOpenTabs", tabs] }
        if let open { app.launchArguments += ["-NibOpenNotebook", open] }
        app.launch()
        XCTAssertTrue(app.element("editor.tabMenu").waitForExistence(timeout: 40), "editor did not open")
        settle(1.2)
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
        print("S8 \(name): \(text)")
    }

    private func fmt(_ r: CGRect) -> String {
        String(format: "(%.1f, %.1f, %.1f x %.1f)", r.minX, r.minY, r.width, r.height)
    }

    /// Tab frames by index, and each tab's title (the order check).
    private func tabFrames(count: Int) -> [Int: CGRect] {
        var out: [Int: CGRect] = [:]
        for i in 0..<count {
            let cell = app.element("editor.tab.\(i)")
            if cell.exists { out[i] = cell.frame }
        }
        return out
    }

    private func titles(count: Int) -> [String] {
        (0..<count).map { i in
            let t = app.element("editor.tabTitle.\(i)")
            if t.exists { return t.label.replacingOccurrences(of: "Tab ", with: "") }
            let m = app.element("editor.tabMenu")
            return m.label.replacingOccurrences(of: ", tab menu", with: "")
        }
    }

    private func activeIndex(count: Int) -> Int? {
        (0..<count).first { !app.element("editor.tabClose.\($0)").exists && app.element("editor.tab.\($0)").exists }
    }

    /// Taps tab `target` and samples every tab's frame from the first frame it is active until the
    /// row settles; returns one line per tab that moved or resized by more than 1 pt.
    private func switchAndCompare(to target: Int, count: Int, against before: [Int: CGRect]) -> [String] {
        let title = app.element("editor.tabTitle.\(target)")
        guard title.waitForExistence(timeout: 5) else { return ["tab \(target) title not found"] }
        title.tap()
        var samples: [[Int: CGRect]] = []
        let start = Date()
        while Date().timeIntervalSince(start) < 1.6 {
            if activeIndex(count: count) == target { samples.append(tabFrames(count: count)) }
        }
        settle(0.6)
        samples.append(tabFrames(count: count))
        var report: [String] = []
        if activeIndex(count: count) != target { report.append("tab \(target) did not become active") }
        for (n, s) in samples.enumerated() {
            for (i, r) in before {
                guard let now = s[i] else {
                    report.append("to \(target) sample \(n): tab \(i) missing")
                    continue
                }
                if abs(now.minX - r.minX) > 1 || abs(now.width - r.width) > 1 || abs(now.minY - r.minY) > 1 {
                    report.append("to \(target) sample \(n): tab \(i) \(fmt(r)) -> \(fmt(now))")
                }
            }
        }
        // One line per tab and target is enough to read.
        var seen = Set<String>()
        return report.filter { line in
            let key = line.replacingOccurrences(of: #"sample \d+: "#, with: "", options: .regularExpression)
            return seen.insert(key).inserted
        }
    }

    // MARK: Long titles

    /// Three notebooks, one with a 27 character title: tapping from tab to tab moves no tab and no tab
    /// changes width (tabs are 226 pt in a landscape iPad window whatever their title).
    func testSwitchKeepsTabsInPlaceWithLongTitle() {
        launch(tabs: "Math,Quarterly Plan", open: Self.midTitle)
        let count = 3
        XCTAssertEqual(activeIndex(count: count), 2, "the new notebook should be the last, active tab")
        let order = titles(count: count)
        XCTAssertEqual(order, ["Math", "Quarterly Plan", Self.midTitle])
        let before = tabFrames(count: count)
        note("long-before", before.sorted { $0.key < $1.key }.map { "\($0.key) \(fmt($0.value))" }.joined(separator: "; "))
        shot("s8-long-before")
        for (i, r) in before { XCTAssertEqual(r.width, 226, accuracy: 1, "tab \(i) width \(r.width)") }
        var report: [String] = []
        for target in [0, 2, 1, 2, 0] { report += switchAndCompare(to: target, count: count, against: before) }
        shot("s8-long-after")
        XCTAssertEqual(titles(count: count), order, "tab order changed")
        note("long-jumps", report.isEmpty ? "no jumps" : report.joined(separator: "\n"))
        XCTAssertTrue(report.isEmpty, "tabs moved on switch:\n" + report.joined(separator: "\n"))
    }

    // MARK: A row wider than the screen

    static let manyTabs = "Math,Literature,History,Journal,Quarterly Plan,Sketchbook,Cornell Notes,Meeting Notes"

    /// Nine tabs (the row scrolls; the active last tab is revealed at the end). Tapping a tab that is
    /// already fully in view leaves the row where it is: no tab moves.
    func testSwitchInScrolledRowKeepsTabsInPlace() {
        launch(tabs: Self.manyTabs, open: "Biology")
        let count = 9
        XCTAssertEqual(activeIndex(count: count), 8, "Biology should be the last, active tab")
        let order = titles(count: count)
        var before = tabFrames(count: count)
        note("scrolled-before", before.sorted { $0.key < $1.key }.map { "\($0.key) \(fmt($0.value))" }.joined(separator: "; "))
        shot("s8-scrolled-before")
        let screenWidth = app.windows.firstMatch.frame.width
        // Tabs fully in view, clear of the edge fades (24 pt) with room to spare.
        let inView = before.filter { $0.value.minX >= 100 && $0.value.maxX <= screenWidth - 40 }.map(\.key).sorted()
        XCTAssertGreaterThanOrEqual(inView.count, 2, "tabs in view: \(inView)")
        var report: [String] = []
        for target in inView.reversed() + [8] {
            report += switchAndCompare(to: target, count: count, against: before)
        }
        shot("s8-scrolled-after")
        XCTAssertEqual(titles(count: count), order, "tab order changed")
        note("scrolled-jumps", report.isEmpty ? "no jumps" : report.joined(separator: "\n"))
        XCTAssertTrue(report.isEmpty, "tabs moved on switch:\n" + report.joined(separator: "\n"))
    }

    // MARK: Stress pass

    /// Close a tab, open its notebook again from the library, relaunch, rotate: the order is kept
    /// (a reopened notebook's tab goes at the end) and switching still moves nothing.
    func testCloseReopenRelaunchRotateKeepOrder() {
        launch(tabs: "Math,Literature,History", open: "Biology")
        var count = 4
        XCTAssertEqual(titles(count: count), ["Math", "Literature", "History", "Biology"])
        // Close Literature (inactive): the others keep their order.
        app.element("editor.tabClose.1").tap()
        settle(0.8)
        count = 3
        XCTAssertEqual(titles(count: count), ["Math", "History", "Biology"])
        // Home, then open Literature again from the library.
        app.element("editor.close").tap()
        let card = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Literature'")).firstMatch
        if !card.waitForExistence(timeout: 8) {
            // Literature lives in the School folder.
            let school = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'School'")).firstMatch
            XCTAssertTrue(school.waitForExistence(timeout: 5), "School folder not found")
            school.tap()
        }
        XCTAssertTrue(card.waitForExistence(timeout: 8), "Literature not found in the library")
        card.tap()
        XCTAssertTrue(app.element("editor.tabMenu").waitForExistence(timeout: 20))
        settle(1.2)
        count = 4
        let reopened = titles(count: count)
        note("reopened-order", reopened.joined(separator: ", "))
        XCTAssertEqual(reopened, ["Math", "History", "Biology", "Literature"])
        var before = tabFrames(count: count)
        var report: [String] = []
        for target in [0, 2, 3] { report += switchAndCompare(to: target, count: count, against: before) }
        // Relaunch: the same tabs, in the same order and places, with the same active tab.
        app.terminate()
        launch(tabs: nil, open: nil, seed: false)
        XCTAssertEqual(titles(count: count), reopened, "order after relaunch")
        let relaunched = tabFrames(count: count)
        for (i, r) in before {
            if let now = relaunched[i], abs(now.minX - r.minX) > 1 || abs(now.width - r.width) > 1 {
                report.append("relaunch: tab \(i) \(fmt(r)) -> \(fmt(now))")
            }
        }
        // Portrait and back: same order; switching in portrait moves nothing either.
        XCUIDevice.shared.orientation = .portrait
        settle(1.5)
        XCTAssertEqual(titles(count: count), reopened, "order in portrait")
        before = tabFrames(count: count)
        shot("s8-portrait")
        for target in [1, 3] { report += switchAndCompare(to: target, count: count, against: before) }
        XCUIDevice.shared.orientation = .landscapeLeft
        settle(1.5)
        XCTAssertEqual(titles(count: count), reopened, "order back in landscape")
        note("hostile-jumps", report.isEmpty ? "no jumps" : report.joined(separator: "\n"))
        XCTAssertTrue(report.isEmpty, "tabs moved:\n" + report.joined(separator: "\n"))
    }
}
