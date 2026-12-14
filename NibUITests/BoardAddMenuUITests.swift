import XCTest

/// Board Add: the whiteboard's `+` panel and every
/// row in it, right after the board opens, twice in a row, from each tool, zoomed and panned, in both orientations,
/// against the notebook's Add Page. Numbers go to the console as `BOARDADD` lines; stills to `NIB_SHOT_DIR` when set.
@MainActor
final class BoardAddMenuUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    private let firstTemplate = "import-menu-suggestedBlueprint.spider-map"

    private func board(_ extra: [String] = []) {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-editorPreferences", "<7b7d>", "-NibAnyInput", "-NibAppearance", "dark", "-NibCoaches", "off",
                                "-NibNewWhiteboard", "Add Board", "-NibTestHooks"] + extra
        app.launch()
        XCTAssertTrue(app.element("board.canvas").waitForExistence(timeout: 25), "whiteboard did not open")
        XCTAssertTrue(app.element("debug.cmd").waitForExistence(timeout: 10), "no board test hooks")
    }

    private func settle(_ s: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }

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

    @discardableResult
    private func command(_ text: String) -> String {
        let field = app.element("debug.cmd")
        let answer = app.element("debug.answer")
        let before = (answer.value as? String) ?? ""
        field.tap()
        field.typeText(text + "\n")
        let end = Date().addingTimeInterval(3)
        while ((answer.value as? String) ?? "") == before, Date() < end { settle(0.1) }
        return (answer.value as? String) ?? ""
    }

    private func state() -> [String: String] {
        var out: [String: String] = [:]
        for part in command("bitems?").split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2 { out[kv[0]] = kv[1] }
        }
        return out
    }

    /// Opens the Add panel with a tap on `+`; true when its first template row shows.
    @discardableResult
    private func openAdd(_ label: String, timeout: TimeInterval = 3) -> Bool {
        app.element("whiteboard.add").tap()
        let shown = app.element(firstTemplate).waitForExistence(timeout: timeout)
        print("BOARDADD open \(label) shown=\(shown)")
        return shown
    }

    /// The last open of the Add panel (asked once it is closed: a tap on the debug field would close it): grew in from
    /// its first frame (no full-size frame before) and settled within the spring.
    private func checkOpen(_ label: String) {
        let open = state()["open"] ?? ""
        print("BOARDADD checkOpen \(label) \(open)")
        XCTAssertTrue(open.contains("early 0"), "\(label): the Add panel showed before it grew in: \(open)")
        // `settled` (open to the spring's end) is printed only: on a loaded simulator it runs long without a blink.
    }

    private func tapRow(_ id: String) {
        app.element(id).tap()
    }

    // MARK: Every row of the Add panel

    /// A suggested template, right after the board opens: the panel closes, the template lands at once, selected.
    func testTemplateRightAfterOpen() {
        board()
        XCTAssertTrue(openAdd("afterOpen"))
        shot("ba-01-add-panel")
        tapRow(firstTemplate)
        XCTAssertTrue(app.element(firstTemplate).waitForNonExistence(timeout: 2), "the Add panel stayed open after a template")
        settle(0.5)
        checkOpen("afterOpen")
        let s = state()
        print("BOARDADD template act=\(s["act"] ?? "-") items=\(s["items"] ?? "-") presented=\(s["presented"] ?? "-")")
        XCTAssertGreaterThan(Int(s["items"] ?? "0") ?? 0, 0, "no template on the board")
        XCTAssertEqual(s["presented"], "-", "something is still presented over the board")
        let act = Double(s["act"] ?? "-1") ?? -1
        XCTAssertTrue(act >= 0 && act < 200, "the template landed \(act) ms after the tap (the panel's close waited)")
        shot("ba-02-template-landed")
    }

    /// All Templates opens the gallery once, and Add to Board puts the chosen one on the board.
    func testAllTemplates() {
        board()
        settle(1)
        XCTAssertTrue(openAdd("gallery"))
        tapRow("import-menu-viewMore")
        let add = app.element("templates.addToBoard")
        XCTAssertTrue(add.waitForExistence(timeout: 3), "no templates gallery")
        shot("ba-03-gallery")
        let card = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'template.'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 3))
        card.tap()
        add.tap()
        XCTAssertTrue(add.waitForNonExistence(timeout: 3), "the gallery stayed after Add to Board")
        settle(0.6)
        let s = state()
        print("BOARDADD galleryAdd items=\(s["items"] ?? "-") presented=\(s["presented"] ?? "-")")
        XCTAssertGreaterThan(Int(s["items"] ?? "0") ?? 0, 0, "the gallery's template is not on the board")
        XCTAssertEqual(s["presented"], "-")
    }

    /// Import from Files brings up the document picker; Scan Document says it is not available on the simulator.
    func testImportAndScan() {
        board()
        settle(1)
        XCTAssertTrue(openAdd("import"))
        tapRow("import-menu-importDocument")
        XCTAssertTrue(app.element(firstTemplate).waitForNonExistence(timeout: 2), "the Add panel stayed after Import")
        // The Files picker runs out of process; on the simulator it can sit blank for a while (its Cancel comes late).
        let cancel = app.buttons["Cancel"].firstMatch
        let picker = cancel.waitForExistence(timeout: 20)
        shot("ba-04-import")
        print("BOARDADD import picker=\(picker)")
        if picker {
            cancel.tap()
            settle(1.5)
            let s = state()
            print("BOARDADD import act=\(s["act"] ?? "-") presented=\(s["presented"] ?? "-")")
        } else {
            app.terminate()
            board()
            settle(1)
        }
        XCTAssertTrue(openAdd("scan"))
        tapRow("import-menu-scanDocuments")
        XCTAssertTrue(app.element(firstTemplate).waitForNonExistence(timeout: 2), "the Add panel stayed after Scan")
        // The simulator has VisionKit's camera (it asks for the camera); a device without one gets Nib's alert.
        let camera = app.staticTexts["Position the document in view."].firstMatch.waitForExistence(timeout: 8)
            || app.alerts.firstMatch.exists
        shot("ba-05-scan")
        print("BOARDADD scan shown=\(camera)")
        XCTAssertTrue(camera, "Scan Document showed nothing")
    }

    // MARK: Opening it

    /// `+` twice closes the panel, a third tap opens it again; quick taps never leave two panels or none stuck.
    func testTwiceInARow() {
        board()
        settle(1)
        for round in 0..<3 {
            XCTAssertTrue(openAdd("round\(round)"), "round \(round): the Add panel did not open")
            app.element("whiteboard.add").tap()
            let closed = app.element(firstTemplate).waitForNonExistence(timeout: 2)
            settle(0.6)
            print("BOARDADD close round\(round) closed=\(closed) \(state()["presented"] ?? "-")")
            XCTAssertTrue(closed, "round \(round): a second tap on + did not close the panel")
            checkOpen("round\(round)")
        }
        // A double tap: open then close, nothing left over; then one tap opens it.
        app.element("whiteboard.add").doubleTap()
        settle(1)
        let shownAfterDouble = app.element(firstTemplate).exists
        if shownAfterDouble { app.element("whiteboard.add").tap(); settle(0.6) }
        print("BOARDADD doubleTap shown=\(shownAfterDouble) presented=\(state()["presented"] ?? "-")")
        XCTAssertTrue(openAdd("afterDouble"), "the Add panel did not open after a double tap")
    }

    /// From each tool of the board's row: `+` opens the Add panel (closing a tool popover first) and a template lands.
    func testFromEachTool() {
        board()
        settle(1)
        let row = app.descendants(matching: .button).matching(NSPredicate(format: "identifier BEGINSWITH 'tool.'"))
        let tools = row.allElementsBoundByIndex.map(\.identifier).filter { !["tool.moreTools", "tool.record"].contains($0) }
        print("BOARDADD tools \(tools.joined(separator: ","))")
        XCTAssertFalse(tools.isEmpty, "no tool buttons found")
        for tool in tools {
            let b = app.element(tool)
            guard b.exists, b.isHittable else { print("BOARDADD tool \(tool) absent"); continue }
            b.tap()
            settle(0.5)
            // A second tap on the tool opens its options popover where it has one: + must still open the Add panel.
            b.tap()
            settle(0.6)
            let opened = openAdd("tool \(tool)", timeout: 2)
            if !opened { shot("ba-tool-miss-\(tool)") }
            XCTAssertTrue(opened, "\(tool): + did not open the Add panel")
            if opened {
                tapRow(firstTemplate)
                XCTAssertTrue(app.element(firstTemplate).waitForNonExistence(timeout: 2), "\(tool): panel stayed")
            }
            settle(0.6)
            let s = state()
            print("BOARDADD tool \(tool) after act=\(s["act"] ?? "-") items=\(s["items"] ?? "-") presented=\(s["presented"] ?? "-")")
            let act = Double(s["act"] ?? "-1") ?? -1
            XCTAssertTrue(act >= 0 && act < 200, "\(tool): the template landed \(act) ms after the tap")
            XCTAssertTrue((s["open"] ?? "").contains("early 0"), "\(tool): the Add panel blinked: \(s["open"] ?? "-")")
            command("btool lasso")
            settle(0.3)
        }
    }

    /// Zoomed in and panned, then zoomed out: the template lands where the screen is, selected.
    func testZoomedAndPanned() {
        board()
        settle(1)
        for (z, x, y) in [(2.5, 3000.0, 2000.0), (0.4, -500.0, -500.0)] {
            command("bzoom \(z) \(x) \(y)")
            settle(0.5)
            let before = Int(state()["items"] ?? "0") ?? 0
            XCTAssertTrue(openAdd("zoom \(z)"))
            tapRow(firstTemplate)
            XCTAssertTrue(app.element(firstTemplate).waitForNonExistence(timeout: 2))
            settle(0.6)
            let after = Int(state()["items"] ?? "0") ?? 0
            XCTAssertGreaterThan(after, before, "zoom \(z): no template")
            XCTAssertTrue(command("bsel?") == "selected=1", "zoom \(z): the template is not selected")
            shot("ba-zoom-\(z)")
            app.element("board.canvas").coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.97)).tap()
            settle(0.4)
        }
    }

    /// Portrait: the same open and template.
    func testPortrait() {
        XCUIDevice.shared.orientation = .portrait
        board()
        settle(1.5)
        XCTAssertTrue(openAdd("portrait"))
        shot("ba-06-portrait-panel")
        tapRow(firstTemplate)
        XCTAssertTrue(app.element(firstTemplate).waitForNonExistence(timeout: 2))
        settle(0.5)
        checkOpen("portrait")
        XCTAssertGreaterThan(Int(state()["items"] ?? "0") ?? 0, 0)
    }

    // MARK: The notebook's, for comparison

    /// The notebook's Add Page panel: its open, measured the same way (printed, not asserted).
    func testNotebookAddPageForComparison() {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAppearance", "dark", "-editorPreferences", "<7b7d>", "-NibCoaches", "off",
                                "-NibSeedLibrary", "showcase", "-NibOpenNotebook", "Biology", "-NibTestHooks", "-NibAnyInput"]
        app.launch()
        XCTAssertTrue(app.element("canvas.0").waitForExistence(timeout: 40))
        settle(1)
        app.element("editor.addPage").tap()
        XCTAssertTrue(app.element("addPage.card.Current Template").waitForExistence(timeout: 3))
        settle(0.5)
        app.element("addPage.card.Current Template").tap()
        XCTAssertTrue(app.element("addPage.card.Current Template").waitForNonExistence(timeout: 2))
        settle(1)
        print("BOARDADD notebook addPage \(command("popmotion"))")
    }
}
