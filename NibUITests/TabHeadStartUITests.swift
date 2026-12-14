import XCTest

/// Tab switch head start (measured on the iPad, the switch to the heavy text PDF). A tab's tap fires
/// at the lift, about 80 ms after the touch-down, and the switch then waited
/// about 45 ms for the next notebook to open and read its page. That now starts at the touch-down
/// (`EditorTabsController.editorMayLeave`).
///
/// Paired in one launch: the switch to the text PDF alternates between the new rule and the old one (`probe tabhead
/// old|new`; on by default, `-NibTabSwitchHeadStart NO` turns it off), each with a tap held
/// 80 ms. Read from the always-on
/// `tabSwitch` field event (test hook `tabperf?`, times from the touch-down). New switches must carry `n.headStart` and
/// have their notebook open (`prefetched`) before the lift (`tap`); old ones never. Then a touch that slides off the tab
/// (no tap) must not switch, and the next tap must still switch.
///
/// `testEarlyOpenClosesAgainWithoutASwitch`: a touch-down that does not end in a switch (a scroll of the tab row, a
/// reorder drag, a slide off the tab) closes the early-opened notebook again, a touch on the active tab or on another
/// tab's close X opens nothing, and the open notebooks settle to one session (`probe tabhead?` counts, `live`).
///
/// Generated PDFs (no private content): `TEST_RUNNER_TABPICS_DIR=<dir>` with "Bench text.pdf"
/// (300 pages) and "Bench images.pdf", default `/tmp/nib-tabpdf`. Simulator timings are relative only.
@MainActor
final class TabHeadStartUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testHeadStartPairedWithOldRule() throws {
        let env = ProcessInfo.processInfo.environment
        let dir = env["TABPICS_DIR"] ?? "/tmp/nib-tabpdf"
        let text = dir + "/Bench text.pdf", images = dir + "/Bench images.pdf"
        try XCTSkipUnless(FileManager.default.fileExists(atPath: text) && FileManager.default.fileExists(atPath: images),
                          "no bench PDFs in \(dir) (tools/bench/makepdf.swift)")
        let pairs = Int(env["TABHEAD_PAIRS"] ?? "") ?? 6
        app = XCUIApplication()
        app.launchArguments += ["-NibTestHooks", "-NibCoaches", "off", "-NibNoPalmFilter", "-editorPreferences", "<7b7d>",
                                "-editorToolState", "<7b7d>", "-NibPencilOnly",
                                "-NibStorageRoot", "tabhead-\(UUID().uuidString.prefix(8))", "-NibImportPDF", text + "," + images]
        app.launch()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 90))
        XCTAssertTrue(app.element("canvas.0").waitForExistence(timeout: 30))
        settle(2)
        // The text PDF is tab 0, the image PDF tab 1 (active). First visit to the text PDF (nothing kept yet) unpaired.
        try heldTap(0)
        try heldTap(1)
        var modes: [Bool] = []
        var toText: [[String: Any]] = []
        for i in 0..<(2 * pairs) {
            // Alternate which rule goes first in each pair, so a drift in machine load hits both alike.
            let old = (i % 2 == 1) != ((i / 2) % 2 == 1)
            XCTAssertEqual(command("probe tabhead \(old ? "old" : "new")"), "tabhead old=\(old ? 1 : 0)")
            let last = tabEvents().last
            try heldTap(0)
            // The hook keeps only the last few events: each switch is read right after it.
            let e = tabEvents().last
            XCTAssertFalse(same(e, last), "switch \(i) to the text PDF has no event")
            if let e { toText.append(e) }
            try heldTap(1)
            modes.append(old)
        }
        XCTAssertEqual(toText.count, 2 * pairs)
        var rows: [String] = []
        var totals: [Bool: [Double]] = [true: [], false: []]
        var tapToCut: [Bool: [Double]] = [true: [], false: []]
        var finals: [Bool: [Double]] = [true: [], false: []]
        for (e, old) in zip(toText, modes) {
            let ms = e["ms"] as? [String: Any] ?? [:], n = e["n"] as? [String: Any] ?? [:]
            func num(_ k: String) -> Double? { (ms[k] as? NSNumber)?.doubleValue }
            let head = (n["headStart"] as? NSNumber)?.intValue ?? 0
            if old {
                XCTAssertEqual(head, 0, "old rule: no head start: \(e)")
            } else {
                XCTAssertEqual(head, 1, "new rule: head start: \(e)")
                // Started at the touch-down, a held tap's 80 ms before the lift (the row's scroll view hands a quick tap's
                // touch-down to the tab button only at the lift; the head start must not wait for that).
                if let tap = num("tap"), let pre = num("prefetch") {
                    XCTAssertLessThan(pre, tap - 40, "prefetch at the touch-down, well before the lift: \(e)")
                } else {
                    XCTFail("no tap or prefetch mark: \(e)")
                }
            }
            if let t = (e["total"] as? NSNumber)?.doubleValue { totals[old, default: []].append(t) }
            if let tap = num("tap"), let reveal = num("reveal") { tapToCut[old, default: []].append(reveal - tap) }
            if let f = num("faded") { finals[old, default: []].append(f) }
            let marks = ["tap", "prefetch", "prefetched", "closed", "swap", "loaded", "pages", "appeared", "reveal", "cutNext", "faded", "committed",
                         "drawable", "paperSharp", "ink", "firstTile", "paper"]
                .compactMap { k in num(k).map { "\(k)=\(Int($0.rounded()))" } }.joined(separator: " ")
            rows.append("\(old ? "old" : "new") total=\(Int(((e["total"] as? NSNumber)?.doubleValue ?? -1).rounded())) \(marks)"
                        + " cut=\(n["cut"] ?? "-") head=\(head) tabPicture=\(n["tabPicture"] ?? "-")")
        }
        func median(_ a: [Double]) -> Int { a.isEmpty ? -1 : Int(a.sorted()[a.count / 2].rounded()) }
        print("[tabhead] " + rows.joined(separator: " || "))
        print("[tabhead] median total new=\(median(totals[false] ?? [])) old=\(median(totals[true] ?? []))"
              + " tap-to-reveal new=\(median(tapToCut[false] ?? [])) old=\(median(tapToCut[true] ?? []))"
              + " final picture (faded) new=\(median(finals[false] ?? [])) old=\(median(finals[true] ?? []))")

        // A touch that slides off the tab (lifted outside: no tap) must not switch; the next tap still switches.
        _ = command("probe tabhead new")
        let before = tabEvents().last
        try slideOff(0)
        settle(2)
        XCTAssertTrue(same(tabEvents().last, before), "a touch that left the tab must not switch")
        XCTAssertTrue(app.buttons["editor.tabTitle.0"].exists, "tab 0 must still be inactive")
        try heldTap(0)
        let after = tabEvents().last
        XCTAssertFalse(same(after, before), "the tap after the slide must switch")
        if let e = after { print("[tabhead] after slide-off: \(PaperPictureSummary.lines([e]))") }
    }

    private func same(_ a: [String: Any]?, _ b: [String: Any]?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (a?, b?): return NSDictionary(dictionary: a).isEqual(to: b)
        default: return false
        }
    }

    /// Default on: every touch-down that does not become a switch closes its early-opened notebook again, with no
    /// session left behind; a touch on the active tab or a close X opens nothing; a slide-off followed at once by a tap
    /// on the same tab switches (the reopen waits for the close: one session per notebook).
    func testEarlyOpenClosesAgainWithoutASwitch() throws {
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "tabhead2-\(UUID().uuidString.prefix(8))", "-libraryViewMode", "grid",
                               "-librarySort", "modified", "-NibAppearance", "light", "-editorPreferences", "<7b7d>",
                               "-NibCoaches", "off", "-NibTestHooks", "-NibSeedLibrary", "showcase",
                               "-NibOpenTabs", "Math,Literature,History,Journal", "-NibOpenNotebook", "Biology",
                               "-NibSceneSteps", "objects:done"]
        app.launch()
        XCTAssertTrue(app.element("scene.done").waitForExistence(timeout: 60), "scene steps did not finish")
        settle(1.5)
        var before = headCounts()
        XCTAssertEqual(before["off"], 0, "head start must be on by default: \(before)")
        XCTAssertEqual(sessionsSettled("open"), 1)
        let active = activeTitle()

        func expect(_ name: String, starts: Int, drops: Int, taken: Int, switched: Bool = false) {
            settle(1.2)
            let now = headCounts()
            print("[tabhead2] \(name): \(now)")
            XCTAssertEqual((now["starts"] ?? -1) - (before["starts"] ?? 0), starts, "\(name): early opens")
            XCTAssertEqual((now["drops"] ?? -1) - (before["drops"] ?? 0), drops, "\(name): early opens closed again")
            XCTAssertEqual((now["taken"] ?? -1) - (before["taken"] ?? 0), taken, "\(name): early opens taken by a switch")
            if !switched { XCTAssertEqual(activeTitle(), active, "\(name): the active tab must not change") }
            let live = liveSettled(name)
            XCTAssertEqual(live["sessions"], 1, "\(name): one notebook session")
            XCTAssertEqual(live["editors"], 1, "\(name): one editor")
            before = now
        }

        // 1. Down on a tab, then a scroll of the tab row.
        var t = try inactiveTab()
        try drag(from: t.point, by: CGVector(dx: -260, dy: 0), holdFor: 0.05, over: 0.35)
        expect("row scroll", starts: 1, drops: 1, taken: 0)

        // 2. Held into the reorder, dragged to another place.
        t = try inactiveTab()
        try drag(from: t.point, by: CGVector(dx: -150, dy: 0), holdFor: 0.5, over: 0.4)
        expect("reorder drag", starts: 1, drops: 1, taken: 0)

        // 3. Down on a tab, slid off it downwards (no tap).
        t = try inactiveTab()
        try drag(from: t.point, by: CGVector(dx: 0, dy: 220), holdFor: 0.05, over: 0.3)
        expect("slide off", starts: 1, drops: 1, taken: 0)

        // 4. The active tab: its menu, nothing opened.
        let menu = app.buttons["editor.tabMenu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.tap()
        settle(1)
        menu.tap()
        expect("active tab", starts: 0, drops: 0, taken: 0)

        // 5. Another tab's close X: the tab goes, nothing opened.
        t = try inactiveTab()
        let tabsBefore = tabCount()
        let close = app.buttons["editor.tabClose.\(t.index)"]
        XCTAssertTrue(close.waitForExistence(timeout: 5), "close X of tab \(t.index)")
        close.tap()
        expect("close X", starts: 0, drops: 0, taken: 0)
        XCTAssertEqual(tabCount(), tabsBefore - 1, "the tab closed")

        // 6. Slide off a tab, then at once a tap on it: it switches, one session.
        t = try inactiveTab()
        try drag(from: t.point, by: CGVector(dx: 0, dy: 220), holdFor: 0.05, over: 0.2)
        try drag(from: t.point, by: CGVector(dx: 0, dy: 0), holdFor: 0.08, over: 0)
        settle(2.5)
        // The tap may come inside the slide-off's 0.3 s grace (the open notebook is reused: 1 start, 0 drops) or after
        // it (closed and opened again: 2 starts, 1 drop); either way one is taken and none is left open.
        let now = headCounts()
        let starts = (now["starts"] ?? -1) - (before["starts"] ?? 0), drops = (now["drops"] ?? -1) - (before["drops"] ?? 0)
        print("[tabhead2] slide off then tap: \(now)")
        XCTAssertEqual((now["taken"] ?? -1) - (before["taken"] ?? 0), 1, "the tap's switch took the early open")
        XCTAssertEqual(starts - drops, 1, "every early open but the taken one closed again: starts \(starts) drops \(drops)")
        XCTAssertEqual(activeTitle(), t.title, "the tapped tab is active")
        let live = liveSettled("slide off then tap")
        XCTAssertEqual(live["sessions"], 1, "one notebook session")
        XCTAssertEqual(live["editors"], 1, "one editor")
    }

    // MARK: Helpers

    /// An inactive tab whose title is on screen: its index, centre and title.
    private func inactiveTab() throws -> (index: Int, point: CGPoint, title: String) {
        let w = app.windows.firstMatch.frame
        for i in (0..<8).reversed() {
            let b = app.buttons["editor.tabTitle.\(i)"]
            guard b.exists, b.isHittable else { continue }
            let f = b.frame
            guard f.midX > w.minX + 80, f.midX < w.maxX - 40 else { continue }
            let title = b.label.hasPrefix("Tab ") ? String(b.label.dropFirst(4)) : b.label
            return (i, CGPoint(x: f.midX, y: f.midY), title)
        }
        throw XCTSkip("no inactive tab on screen")
    }

    private func activeTitle() -> String {
        let label = app.buttons["editor.tabMenu"].label
        return label.hasSuffix(", tab menu") ? String(label.dropLast(10)) : label
    }

    private func tabCount() -> Int {
        (0..<12).filter { app.buttons["editor.tabTitle.\($0)"].exists }.count + 1
    }

    /// One finger: down at `p`, still for `holdFor`, then moved by `d` over `over` seconds and lifted.
    private func drag(from p: CGPoint, by d: CGVector, holdFor: Double, over: Double) throws {
        PathGesture.window = app.windows.firstMatch.frame
        var steps: [MultiTouch.Step] = [.init(point: p, time: 0), .init(point: p, time: holdFor)]
        if over > 0 {
            for i in 1...10 {
                let k = Double(i) / 10
                steps.append(.init(point: CGPoint(x: p.x + d.dx * k, y: p.y + d.dy * k), time: holdFor + over * k))
            }
        }
        let orientation: UIInterfaceOrientation = PathGesture.window.width > PathGesture.window.height ? .landscapeRight : .portrait
        try MultiTouch.perform([.init(steps: steps, liftAt: holdFor + over + 0.02)], orientation: orientation)
    }

    private func headCounts() -> [String: Int] {
        _ = command("live")
        var counts: [String: Int] = [:]
        for part in command("probe tabhead?").split(separator: ";") {
            let kv = part.split(separator: "=").map(String.init)
            if kv.count == 2, let n = Int(kv[1]) { counts[kv[0]] = n }
        }
        return counts
    }

    private func live() -> [String: Int] {
        _ = command("probe tabhead?")
        var counts: [String: Int] = [:]
        for part in command("live").split(separator: ";") {
            let kv = part.split(separator: "=").map(String.init)
            if kv.count == 2, let n = Int(kv[1]) { counts[kv[0]] = n }
        }
        return counts
    }

    /// The live counts once closing notebooks are gone (they close in the background).
    private func liveSettled(_ name: String) -> [String: Int] {
        var counts = live()
        let end = Date().addingTimeInterval(8)
        while (counts["sessions"] ?? 0) > 1 || (counts["editors"] ?? 0) > 1, Date() < end {
            settle(1)
            counts = live()
        }
        print("[tabhead2] live \(name): \(counts.sorted { $0.key < $1.key })")
        return counts
    }

    private func sessionsSettled(_ name: String) -> Int { liveSettled(name)["sessions"] ?? -1 }

    /// A tap on tab `index` held 80 ms, as the iPad bench's WebDriverAgent taps are.
    private func heldTap(_ index: Int) throws {
        let tab = app.buttons["editor.tabTitle.\(index)"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "tab \(index) missing")
        let f = tab.frame
        PathGesture.window = app.windows.firstMatch.frame
        let c = CGPoint(x: f.midX, y: f.midY)
        try MultiTouch.perform([.init(steps: [.init(point: c, time: 0), .init(point: c, time: 0.04)], liftAt: 0.08)])
        settle(2.5)
    }

    /// Down on tab `index`, then down out of the tab row and lifted there (the button sends touch-up-outside).
    private func slideOff(_ index: Int) throws {
        let tab = app.buttons["editor.tabTitle.\(index)"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "tab \(index) missing")
        let f = tab.frame
        PathGesture.window = app.windows.firstMatch.frame
        let c = CGPoint(x: f.midX, y: f.midY)
        var steps: [MultiTouch.Step] = [.init(point: c, time: 0)]
        for i in 1...8 { steps.append(.init(point: CGPoint(x: c.x, y: c.y + CGFloat(i) * 25), time: 0.1 + Double(i) * 0.03)) }
        try MultiTouch.perform([.init(steps: steps, liftAt: 0.4)])
    }

    private func tabEvents() -> [[String: Any]] {
        command("tabperf?").components(separatedBy: " | ").compactMap { line -> [String: Any]? in
            guard let d = line.data(using: .utf8) else { return nil }
            return try? JSONSerialization.jsonObject(with: d) as? [String: Any]
        }.filter { ($0["action"] as? String) == "tabSwitch" }
    }

    private func settle(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    private func command(_ text: String) -> String {
        let field = app.element("debug.cmd")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let answer = app.element("debug.answer")
        let before = (answer.value as? String) ?? ""
        field.tap()
        field.typeText(text + "\n")
        let end = Date().addingTimeInterval(5)
        while ((answer.value as? String) ?? "") == before, Date() < end { settle(0.1) }
        return (answer.value as? String) ?? ""
    }
}
