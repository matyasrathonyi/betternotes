import XCTest

/// Tab switch to a heavy PDF (measured on the iPad).
/// The switch itself had landed in about 220 ms, but the incoming PDF page showed bare paper colour until its picture or
/// tiles were drawn again. Now the page pictures a tab showed are kept when it is left (`PaperPicture.pin`), so the
/// switch back cuts straight to the final page.
///
/// Read from the always-on `tabSwitch` field event (test hook `tabperf?`): every switch back to the PDF tab after its
/// first visit must find its kept picture (`n.tabPicture`) and cut (`n.cut` 1: the old page goes in one frame once the
/// new page's paper is final and its ink presented, so the first new frame is the settled one). The same binary with `TEST_RUNNER_TABPICS_OLD=1` runs the old
/// logic (`-NibTabPicturesOff YES`) and fails. Then the page turned and the zoom changed in that tab: the switch back
/// must show the new page or zoom sharp (a kept picture is found only by its exact key), and `tabpics check` runs the
/// stale-content and budget rules on the real store.
///
/// Generated PDFs (no private content): `TEST_RUNNER_TABPICS_DIR=<dir>` with "Bench text.pdf"
/// (300 pages) and "Bench images.pdf", default `/tmp/nib-tabpdf`. Simulator timings are relative only.
@MainActor
final class TabPicturesUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testPDFTabSwitchBackIsSharpAtTheCut() throws {
        let env = ProcessInfo.processInfo.environment
        let old = env["TABPICS_OLD"] == "1"
        let dir = env["TABPICS_DIR"] ?? "/tmp/nib-tabpdf"
        let text = dir + "/Bench text.pdf", images = dir + "/Bench images.pdf"
        try XCTSkipUnless(FileManager.default.fileExists(atPath: text) && FileManager.default.fileExists(atPath: images),
                          "no bench PDFs in \(dir) (tools/bench/makepdf.swift)")
        app = XCUIApplication()
        app.launchArguments += ["-NibTestHooks", "-NibCoaches", "off", "-NibNoPalmFilter", "-editorPreferences", "<7b7d>",
                                "-editorToolState", "<7b7d>", "-NibPencilOnly",
                                "-NibStorageRoot", "tabpics-\(UUID().uuidString.prefix(8))", "-NibImportPDF", text + "," + images]
        if old { app.launchArguments += ["-NibTabPicturesOff", "YES"] }
        app.launch()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 90))
        XCTAssertTrue(app.element("canvas.0").waitForExistence(timeout: 30))
        settle(2)

        // The text PDF is tab 0, the image PDF tab 1 (active). Six round trips: the first visit to the text PDF has
        // nothing kept, the five after it must find their picture.
        for _ in 0..<6 {
            tapTab(0)
            tapTab(1)
        }
        var events = tabEvents()
        print("[tabpics] old=\(old ? 1 : 0) \(PaperPictureSummary.lines(events))")
        XCTAssertEqual(events.count, 12, "12 switches: \(events)")
        let backs = stride(from: 2, to: events.count, by: 2).map { events[$0] }
        XCTAssertEqual(backs.count, 5)
        for (i, e) in backs.enumerated() { assertSharpAtCut(e, "switch back \(i + 1)") }

        // The page turned in the PDF tab: the switch back shows the new page sharp at the cut.
        tapTab(0)
        _ = command("scroll place 3 0.1")
        settle(2.5)
        tapTab(1)
        tapTab(0)
        events = tabEvents()
        print("[tabpics] after page turn: \(PaperPictureSummary.lines(Array(events.suffix(1))))")
        if let e = events.last { assertSharpAtCut(e, "after the page turned") }

        // The zoom changed: the switch back shows the new zoom sharp at the cut.
        let w = app.windows.firstMatch.frame
        try pinch(at: CGPoint(x: w.midX, y: w.midY + 40), from: 140, to: 300, over: 0.6)
        settle(3)
        tapTab(1)
        tapTab(0)
        events = tabEvents()
        print("[tabpics] after zoom: \(PaperPictureSummary.lines(Array(events.suffix(1))))")
        if let e = events.last { assertSharpAtCut(e, "after the zoom changed") }

        print("[tabpics] store: \(command("tabpics?"))")
        let check = command("tabpics check")
        XCTAssertEqual(check, "ok", "stale-content and budget rules: \(check)")
    }

    /// The benchmark flow: a two-finger scroll in the text PDF, Home, the image PDF
    /// opened from the library (its tab already open), then the tap on the text PDF's tab. On the iPad this
    /// switch faded for 80 ms from the moment the pages were placed instead of cutting. Every switch must cut.
    func testBenchFlowSwitchToPDFCuts() throws {
        let env = ProcessInfo.processInfo.environment
        let dir = env["TABPICS_DIR"] ?? "/tmp/nib-tabpdf"
        let text = dir + "/Bench text.pdf", images = dir + "/Bench images.pdf"
        try XCTSkipUnless(FileManager.default.fileExists(atPath: text) && FileManager.default.fileExists(atPath: images),
                          "no bench PDFs in \(dir) (tools/bench/makepdf.swift)")
        app = XCUIApplication()
        app.launchArguments += ["-NibTestHooks", "-NibCoaches", "off", "-NibNoPalmFilter", "-editorPreferences", "<7b7d>",
                                "-editorToolState", "<7b7d>", "-NibPencilOnly",
                                "-NibStorageRoot", "tabflow-\(UUID().uuidString.prefix(8))", "-NibImportPDF", text + "," + images]
        app.launch()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 90))
        XCTAssertTrue(app.element("canvas.0").waitForExistence(timeout: 30))
        settle(2)
        tapTab(0)
        for round in 0..<3 {
            let w = app.windows.firstMatch.frame
            try twoFingerScroll(x: w.midX, from: w.midY + 200, to: w.midY - 200)
            settle(1)
            let close = app.element("editor.close")
            XCTAssertTrue(close.waitForExistence(timeout: 10), "round \(round): no Home")
            close.tap()
            settle(1.5)
            let cell = app.element("notebook.Bench images")
            XCTAssertTrue(cell.waitForExistence(timeout: 10), "round \(round): no image PDF in the library")
            cell.tap()
            settle(3)
            tapTab(0)
        }
        let events = tabEvents()
        print("[tabflow] \(PaperPictureSummary.lines(events))")
        let toText = events.suffix(3)
        XCTAssertEqual(toText.count, 3, "three switches to the text PDF: \(events)")
        for (i, e) in toText.enumerated() {
            let n = e["n"] as? [String: Any] ?? [:]
            XCTAssertEqual((n["cut"] as? NSNumber)?.intValue, 1, "round \(i): the switch to the PDF must cut: \(e)")
        }
    }

    /// PDF opens from the library (on the iPad the PDF paper's last mark once came 25 to 35 ms later than in an
    /// earlier build). Measures only: `TEST_RUNNER_OPEN_ARGS` adds launch arguments (`-NibPDFLiveOff YES`,
    /// `-NibOpenMotion slide`) for paired runs; prints each open's marks.
    func testPDFLibraryOpenMarks() throws {
        let env = ProcessInfo.processInfo.environment
        let dir = env["TABPICS_DIR"] ?? "/tmp/nib-tabpdf"
        let text = dir + "/Bench text.pdf"
        try XCTSkipUnless(FileManager.default.fileExists(atPath: text), "no bench PDF in \(dir)")
        app = XCUIApplication()
        app.launchArguments += ["-NibTestHooks", "-NibCoaches", "off", "-NibNoPalmFilter", "-editorPreferences", "<7b7d>",
                                "-editorToolState", "<7b7d>", "-NibPencilOnly",
                                "-NibStorageRoot", "pdfopen-\(UUID().uuidString.prefix(8))", "-NibImportPDF", text]
        let extra = (env["OPEN_ARGS"] ?? "").split(separator: " ").map(String.init)
        app.launchArguments += extra
        app.launch()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 90))
        XCTAssertTrue(app.element("canvas.0").waitForExistence(timeout: 30))
        settle(2)
        // `TEST_RUNNER_OPEN_ALTERNATE=1`: the live redraw off for every other open (`probe pdflive old|new`), paired
        // in one launch so machine load hits both alike.
        let alternate = env["OPEN_ALTERNATE"] == "1"
        let count = alternate ? 12 : 5
        var modes: [String] = []
        for i in 0..<count {
            if alternate {
                let off = i % 2 == 1
                _ = command("probe pdflive \(off ? "old" : "new")")
                modes.append(off ? "off" : "on")
            }
            let close = app.element("editor.close")
            XCTAssertTrue(close.waitForExistence(timeout: 10))
            close.tap()
            settle(1.5)
            let cell = app.element("notebook.Bench text")
            XCTAssertTrue(cell.waitForExistence(timeout: 10))
            cell.tap()
            settle(3)
        }
        _ = count
        let opens = Array(tabEvents("open").suffix(min(count, 12)))
        print("[pdfopen] args=\(extra.joined(separator: " ")) " + opens.enumerated().map { i, e in
            let ms = e["ms"] as? [String: Any] ?? [:]
            let marks = ["load", "pages", "firstTile", "paperShown", "paperSharp", "ink", "paper", "drawable"].compactMap { k in
                (ms[k] as? NSNumber).map { "\(k)=\(Int($0.doubleValue.rounded()))" }
            }.joined(separator: " ")
            let n = e["n"] as? [String: Any] ?? [:]
            let mode = alternate && modes.count == opens.count ? " live=\(modes[i])" : ""
            return "#\(i)\(mode) kind=\(e["kind"] ?? "-") total=\((e["total"] as? NSNumber)?.intValue ?? -1) \(marks) liveAsked=\(n["liveAsked"] ?? "-")"
        }.joined(separator: " || "))
        XCTAssertEqual(opens.count, count)
    }

    // MARK: Helpers

    private func twoFingerScroll(x: CGFloat, from y1: CGFloat, to y2: CGFloat) throws {
        func path(_ dx: CGFloat) -> MultiTouch.Path {
            var steps: [MultiTouch.Step] = [.init(point: CGPoint(x: x + dx, y: y1), time: 0)]
            for i in 1...20 {
                let t = Double(i) / 20
                steps.append(.init(point: CGPoint(x: x + dx, y: y1 + (y2 - y1) * t), time: 0.04 + 0.8 * t))
            }
            return .init(steps: steps, liftAt: 0.9)
        }
        PathGesture.window = app.windows.firstMatch.frame
        try MultiTouch.perform([path(-60), path(60)])
    }

    private func assertSharpAtCut(_ e: [String: Any], _ name: String) {
        let ms = e["ms"] as? [String: Any] ?? [:], n = e["n"] as? [String: Any] ?? [:]
        func num(_ d: [String: Any], _ k: String) -> Double? { (d[k] as? NSNumber)?.doubleValue }
        XCTAssertGreaterThanOrEqual(num(n, "tabPicture") ?? 0, 1, "\(name): kept picture found: \(e)")
        XCTAssertEqual(num(n, "cut"), 1, "\(name): cut to the final page: \(e)")
        // `n.cut` 1 means the old page went in one frame once the new page's paper was final (`newPageReady`: the
        // kept picture at the screen's pixel scale, or covering tiles) and its ink presented. The `paperSharp` mark is
        // read by another display link that skips frames under load, so it is printed, not compared.
        XCTAssertNotNil(num(ms, "reveal"), "\(name): no reveal mark: \(e)")
    }

    private func tapTab(_ index: Int) {
        let tab = app.buttons["editor.tabTitle.\(index)"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "tab \(index) missing")
        tab.tap()
        settle(2.5)
    }

    private func tabEvents(_ action: String = "tabSwitch") -> [[String: Any]] {
        command("tabperf?").components(separatedBy: " | ").compactMap { line -> [String: Any]? in
            guard let d = line.data(using: .utf8) else { return nil }
            return try? JSONSerialization.jsonObject(with: d) as? [String: Any]
        }.filter { ($0["action"] as? String) == action }
    }

    /// Two fingers on the diagonal around `c`, `from` to `to` points apart, over `d` seconds.
    private func pinch(at c: CGPoint, from: Double, to: Double, over d: Double) throws {
        func path(_ s: Double) -> MultiTouch.Path {
            let k = 0.7071 / 2
            var steps: [MultiTouch.Step] = [.init(point: CGPoint(x: c.x + s * from * k, y: c.y + s * from * k), time: 0)]
            for i in 1...30 {
                let t = Double(i) / 30
                let r = (from + (to - from) * t) * k
                steps.append(.init(point: CGPoint(x: c.x + s * r, y: c.y + s * r), time: 0.05 + d * t))
            }
            return .init(steps: steps, liftAt: d + 0.06)
        }
        PathGesture.window = app.windows.firstMatch.frame
        try MultiTouch.perform([path(-1), path(1)])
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

/// One line per `tabSwitch` event: total, the marks that matter here, cut and kept-picture hits.
enum PaperPictureSummary {
    static func lines(_ events: [[String: Any]]) -> String {
        events.enumerated().map { i, e in
            let ms = e["ms"] as? [String: Any] ?? [:], n = e["n"] as? [String: Any] ?? [:]
            let marks = ["tap", "pages", "paperShown", "paperSharp", "ink", "reveal", "faded", "paper"].compactMap { k in
                (ms[k] as? NSNumber).map { "\(k)=\(Int($0.doubleValue.rounded()))" }
            }.joined(separator: " ")
            let total = (e["total"] as? NSNumber)?.doubleValue ?? -1
            return "#\(i) total=\(Int(total.rounded())) \(marks) cut=\(n["cut"] ?? "-") tabPicture=\(n["tabPicture"] ?? "-")"
                + " inkLoading=\(n["inkLoading"] ?? "-") pk=\(n["pencilKit"] ?? "-")"
        }.joined(separator: " || ")
    }
}
