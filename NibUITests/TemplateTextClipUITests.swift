import XCTest

/// Template text cut-off (the "y" in the Meet the Team template was cut off): no text box loses
/// ink to its own box. `bclip?` draws every text item of every whiteboard template and a user's own "gypsy jqy" boxes
/// (auto height and fixed) at 100, 200 and 537 percent with the board's renderer and compares them with the same text
/// unclipped. `NIB_TEXT_OLD=1` launches with `-NibTextRectOld` (the old draw rect): the check then fails. Stills of the
/// Meet the Team subtitle at 537 percent go to `NIB_SHOT_DIR`.
@MainActor
final class TemplateTextClipUITests: XCTestCase {
    var app: XCUIApplication!
    private var old: Bool { ProcessInfo.processInfo.environment["NIB_TEXT_OLD"] == "1" }

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    private func board(_ appearance: String) {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-editorPreferences", "<7b7d>", "-NibAnyInput", "-NibAppearance", appearance, "-NibCoaches", "off",
                                "-NibNewWhiteboard", "Clip Board", "-NibTestHooks"] + (old ? ["-NibTextRectOld"] : [])
        app.launch()
        XCTAssertTrue(app.element("board.canvas").waitForExistence(timeout: 25), "whiteboard did not open")
        XCTAssertTrue(app.element("debug.cmd").waitForExistence(timeout: 10), "no board test hooks")
    }

    private func settle(_ s: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }

    @discardableResult
    private func command(_ text: String, timeout: TimeInterval = 3) -> String {
        let field = app.element("debug.cmd")
        let answer = app.element("debug.answer")
        let before = (answer.value as? String) ?? ""
        field.tap()
        field.typeText(text + "\n")
        let end = Date().addingTimeInterval(timeout)
        while ((answer.value as? String) ?? "") == before, Date() < end { settle(0.1) }
        return (answer.value as? String) ?? ""
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] else { return }
        let url = URL(filePath: dir, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: url.appending(path: "\(name).png"))
    }

    private func fields(_ s: String) -> [String: String] {
        var out: [String: String] = [:]
        for part in s.split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2 { out[kv[0]] = kv[1] }
        }
        return out
    }

    /// Every template's text and a user's own boxes, at three zooms: nothing clipped, nothing overflowing its box.
    func testNoTextClipped() {
        board("light")
        let r = command("bclip?", timeout: 60)
        print("TEXTCLIP \(old ? "old" : "new") \(r)")
        let f = fields(r)
        XCTAssertGreaterThan(Int(f["checked"] ?? "0") ?? 0, 100, "the check ran on too few boxes: \(r)")
        XCTAssertEqual(f["clipped"], "0", "text boxes lose ink to their box: \(f["clippedList"] ?? "-")")
        XCTAssertEqual(f["overflow"], "0", "text runs past its box: \(f["overflowList"] ?? "-")")
    }

    /// Meet the Team at 537 percent on its subtitle, light and dark (where the cut-off showed), and the labels row.
    func testMeetTheTeamStills() {
        for appearance in ["light", "dark"] {
            board(appearance)
            app.element("whiteboard.add").tap()
            let row = app.element("import-menu-suggestedBlueprint.icebreaker")
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            row.tap()
            settle(1)
            app.element("board.canvas").coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.97)).tap()
            settle(0.5)
            let tag = old ? "before" : "after"
            shot("meet-\(tag)-\(appearance)-fit")
            XCTAssertFalse(command("bfocus 5.37 sticky note").hasPrefix("no text"))
            settle(1.5)
            shot("meet-\(tag)-\(appearance)-537-subtitle")
            command("bfocus 2 Favourite")
            settle(1.2)
            shot("meet-\(tag)-\(appearance)-200-labels")
            app.terminate()
        }
    }
}
