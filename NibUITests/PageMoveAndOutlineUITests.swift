import XCTest

/// Move to... with Undo, page menu order, outline item menu and Select Outlines.
extension EditorTests {
    func testMovePageToNewDocumentAndUndo() {
        openNewNotebook("Move S4")
        app.element("editor.addPage").tap()
        app.element("addPage.card.Current Template").tap()
        waitForStatus("pages=2;")
        app.element("editor.sidebar").tap()
        let chevron = app.element("sidebar.pageMenu.1")
        XCTAssertTrue(chevron.waitForExistence(timeout: 5))
        chevron.tap()
        // The rows of the page options card, in order.
        let order = ["addBefore", "addAfter", "copy", "duplicate", "rotate", "moveTo",
                     "addToOutline", "export", "newWindow", "clear", "trash"]
        var lastY: CGFloat = -1
        for title in order {
            let row = app.element("pageMenu.\(title)")
            XCTAssertTrue(row.waitForExistence(timeout: 3), "page menu has no \(title)")
            XCTAssertGreaterThan(row.frame.minY, lastY, "\(title) is out of order")
            lastY = row.frame.minY
        }
        attachScreenshot("s4w3-page-menu")
        app.element("pageMenu.moveTo").tap()
        let create = app.element("moveTo.createNew")
        XCTAssertTrue(create.waitForExistence(timeout: 5), "Select a Location did not open")
        attachScreenshot("s4w3-move-sheet")
        create.tap()
        let confirm = app.alerts.buttons["Create"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        waitForStatus("pages=1;", "the moved page should leave this notebook")
        app.element("editor.undo").tap()
        waitForStatus("pages=2;", "Undo should bring the moved page back")
    }

    func testOutlineItemMenuAndSelectOutlinesDelete() {
        openNewNotebook("Outline S4")
        app.element("editor.sidebar").tap()
        app.element("sidebar.pageMenu.0").tap()
        app.element("pageMenu.addToOutline").tap()
        let add = app.alerts.buttons["Add"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        app.element("sidebar.tabs").buttons.element(boundBy: 1).tap()
        let row = app.element("outline.row.0")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "outline row missing")
        XCTAssertFalse(app.element("outline.addCurrent").exists, "the Add Current Page pill is gone")
        row.press(forDuration: 1.0)
        XCTAssertTrue(app.buttons["Rename..."].firstMatch.waitForExistence(timeout: 5), "outline item menu")
        XCTAssertTrue(app.buttons["Delete"].firstMatch.exists)
        attachScreenshot("s4w3-outline-item-menu")
        app.buttons["Rename..."].firstMatch.tap()
        let field = app.textFields["outline.titleField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        app.alerts.buttons["Rename"].tap()

        app.element("sidebar.more").tap()
        app.buttons["Select Outlines"].firstMatch.tap()
        XCTAssertTrue(app.element("sidebar.select.delete").waitForExistence(timeout: 5), "Select Outlines mode")
        XCTAssertFalse(app.element("sidebar.select.delete").isEnabled)
        // Tap the thumbnail end of the row: in Select mode the Rename button follows the title, and
        // with the 8 pt select inset it sits on the row's centre (where `row.tap()` lands).
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5)).tap()
        XCTAssertTrue(app.element("sidebar.select.delete").isEnabled)
        attachScreenshot("s4w3-outline-select")
        app.element("sidebar.select.delete").tap()
        app.element("sidebar.selectDone").tap()
        XCTAssertTrue(app.element("outline.empty").waitForExistence(timeout: 5), "the selected item was deleted")
    }
}

/// Scenes from a scenes file, shot through XCUITest when the simulator's device session is in use
/// elsewhere. `TEST_RUNNER_NIB_SCENES_FILE=<path to scenes.txt>`,
/// `TEST_RUNNER_NIB_SHOTS=<comma separated ids>`, `TEST_RUNNER_NIB_SHOTS_DIR=<dir>`. `+press:<id>`
/// and `+press:label=<text>` are real taps; `+wait:<s>` adds settle time.
@MainActor
final class PagesSceneShots: XCTestCase {
    struct Scene { var args: [String]; var presses: [String]; var wait: Double }

    static func parse(_ text: String) -> [String: Scene] {
        var out: [String: Scene] = [:]
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let parts = line.split(separator: "|", maxSplits: 2).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 3 else { continue }
            let tokens = shellSplit(parts[2])
            out[parts[0]] = Scene(args: tokens.filter { !$0.hasPrefix("+") },
                                  presses: tokens.filter { $0.hasPrefix("+press:") }.map { String($0.dropFirst(7)) },
                                  wait: tokens.filter { $0.hasPrefix("+wait:") }.compactMap { Double($0.dropFirst(6)) }.reduce(0, +))
        }
        return out
    }

    /// Enough of shlex.split for scenes.txt: double quotes, backslash escapes.
    static func shellSplit(_ s: String) -> [String] {
        var out: [String] = [], cur = "", inQuote = false, escape = false, has = false
        for c in s {
            if escape { cur.append(c); escape = false; has = true; continue }
            if c == "\\" { escape = true; continue }
            if c == "\"" { inQuote.toggle(); has = true; continue }
            if c == " " && !inQuote {
                if has { out.append(cur); cur = ""; has = false }
                continue
            }
            cur.append(c); has = true
        }
        if has { out.append(cur) }
        return out
    }

    func testShootScenes() throws {
        continueAfterFailure = true
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["NIB_SHOTS_DIR"], let list = env["NIB_SHOTS"], let file = env["NIB_SCENES_FILE"] else {
            throw XCTSkip("no NIB_SHOTS")
        }
        let scenes = Self.parse(try String(contentsOfFile: file, encoding: .utf8))
        XCUIDevice.shared.orientation = .landscapeLeft
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        for id in list.split(separator: ",").map(String.init) {
            guard let scene = scenes[id] else { XCTFail("unknown scene \(id)"); continue }
            let app = XCUIApplication()
            var args = ChromeSceneShots.defaults
            // A scene argument replaces the default of the same name (as capture.py does).
            for (i, a) in scene.args.enumerated() where a.hasPrefix("-") && i + 1 < scene.args.count {
                if let j = args.firstIndex(of: a), j + 1 < args.count { args.removeSubrange(j...(j + 1)) }
            }
            app.launchArguments = args + scene.args
            app.launch()
            let editor = scene.args.contains("-NibOpenNotebook") || scene.args.contains("-NibNewWhiteboard")
            Thread.sleep(forTimeInterval: (editor ? 7 : 3) + scene.wait)
            for target in scene.presses {
                let element = target.hasPrefix("label=")
                    ? app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", String(target.dropFirst(6)))).firstMatch
                    : app.descendants(matching: .any)[target].firstMatch
                // Rows below a panel's fold are not loaded: scroll the panel's table until the target is there.
                var tries = 0
                while !(element.waitForExistence(timeout: 2) && element.isHittable) && tries < 4 {
                    let table = app.tables.firstMatch
                    if table.exists { table.swipeUp() } else { break }
                    tries += 1
                }
                if element.exists && element.isHittable { element.tap() } else { print("[shots] \(id): no \(target)") }
                Thread.sleep(forTimeInterval: 1.2)
            }
            let shot = XCUIScreen.main.screenshot()
            try shot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(id).png"))
            app.terminate()
        }
    }
}
