import XCTest

/// Tab switch cut when the page's ink is read after the pages are placed (measured on the iPad:
/// the switch to the PDF tab ended at 277 ms instead of 221; its page's ink came 31 to 38 ms after the pages, and a page
/// placed without its ink faded for 80 ms at once). `-NibSlowPageLoad` delays every page read so the simulator places
/// the pages first too. Every switch must still cut (`n.cut` 1) once paper and ink are in, inside `maxContentHold`.
/// `TEST_RUNNER_TABCUT_OLD=1` runs the old rule (`-NibTabSwitchFadeUnloaded YES`) and fails.
///
/// Generated PDFs (no private content): `TEST_RUNNER_TABPICS_DIR=<dir>` with "Bench text.pdf"
/// and "Bench images.pdf", default `/tmp/nib-tabpdf`. `TEST_RUNNER_TABCUT_SLOW=<seconds>` sets the delay (default 0.14: the read lands just after the pages, inside the 60 ms the cut waits).
@MainActor
final class TabSwitchCutUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testSwitchWaitsForLateInkAndCuts() throws {
        let env = ProcessInfo.processInfo.environment
        let old = env["TABCUT_OLD"] == "1"
        let slow = env["TABCUT_SLOW"] ?? "0.14"
        let dir = env["TABPICS_DIR"] ?? "/tmp/nib-tabpdf"
        let text = dir + "/Bench text.pdf", images = dir + "/Bench images.pdf"
        try XCTSkipUnless(FileManager.default.fileExists(atPath: text) && FileManager.default.fileExists(atPath: images),
                          "no bench PDFs in \(dir) (tools/bench/makepdf.swift)")
        app = XCUIApplication()
        app.launchArguments += ["-NibTestHooks", "-NibCoaches", "off", "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>",
                                "-NibStorageRoot", "tabcut-\(UUID().uuidString.prefix(8))", "-NibImportPDF", text + "," + images,
                                "-NibSlowPageLoad", slow]
        if old { app.launchArguments += ["-NibTabSwitchFadeUnloaded", "YES"] }
        app.launch()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 90))
        XCTAssertTrue(app.element("canvas.0").waitForExistence(timeout: 30))
        settle(2)
        for _ in 0..<4 {
            tapTab(0)
            tapTab(1)
        }
        let events = tabEvents()
        print("[tabcut] old=\(old ? 1 : 0) slow=\(slow) " + events.enumerated().map { i, e in
            let ms = e["ms"] as? [String: Any] ?? [:], n = e["n"] as? [String: Any] ?? [:]
            let marks = ["tap", "pages", "paperSharp", "ink", "reveal", "faded"].compactMap { k in
                (ms[k] as? NSNumber).map { "\(k)=\(Int($0.doubleValue.rounded()))" }
            }.joined(separator: " ")
            return "#\(i) total=\((e["total"] as? NSNumber)?.intValue ?? -1) \(marks) cut=\(n["cut"] ?? "-") inkLoading=\(n["inkLoading"] ?? "-")"
        }.joined(separator: " || "))
        XCTAssertEqual(events.count, 8, "8 switches: \(events)")
        // The first visit to each tab builds its first picture: the rest must cut.
        let later = Array(events.dropFirst(2))
        let late = later.filter { (($0["n"] as? [String: Any])?["inkLoading"] as? NSNumber)?.intValue == 1 }
        XCTAssertFalse(late.isEmpty, "no switch placed its pages before the ink: raise TABCUT_SLOW")
        for (i, e) in later.enumerated() {
            let n = e["n"] as? [String: Any] ?? [:]
            XCTAssertEqual((n["cut"] as? NSNumber)?.intValue, 1, "switch \(i + 2) must cut: \(e)")
        }
    }

    private func tapTab(_ index: Int) {
        let tab = app.buttons["editor.tabTitle.\(index)"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "tab \(index) missing")
        tab.tap()
        settle(2.5)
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
