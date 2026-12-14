import XCTest

/// More redesign: the editor's "..." opens
/// Nib's own panel instead of a system menu. Each test here fails on the old menu (DEBUG `-NibSystemMoreMenu`, or the
/// code before this change): run with `TEST_RUNNER_NIB_MORE_OLD=1` for the failing run from the same build.
/// Sample library, "Biology", landscape, throwaway library.
@MainActor
final class MorePanelUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "morepanel-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                               "-NibAppearance", "light", "-libraryViewMode", "grid", "-librarySort", "modified",
                               "-AppleLocale", "en_US", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
                               "-editorPreferences", "<7b7d>", "-NibCoaches", "off", "-NibTestHooks",
                               "-NibOpenNotebook", "Biology", "-NibSceneSteps", "tap:tool.writing;key:pen"]
        if ProcessInfo.processInfo.environment["NIB_MORE_OLD"] == "1" { app.launchArguments.append("-NibSystemMoreMenu") }
        app.launchArguments.append("-NibPanelLog")  // `[NibPanel]` lines: the panel's fitted heights and top edge
    }

    override func tearDown() async throws {
        app?.terminate()
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    private func launch(_ extra: [String] = []) {
        app.launchArguments += extra
        app.launch()
        XCTAssertTrue(app.element("canvas.0").waitForExistence(timeout: 30), "Biology did not open")
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 15))
        settle(2)
    }

    // MARK: Helpers

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func value(_ key: String) -> String {
        let refresh = app.element("debug.refresh")
        if refresh.exists { refresh.tap() }
        let s = ";" + ((app.element("debug.status").value as? String) ?? "")
        guard let r = s.range(of: ";\(key)=") else { return "" }
        return String(s[r.upperBound...].prefix { $0 != ";" })
    }

    private func waitFor(_ key: String, _ test: (String) -> Bool, _ message: String, timeout: TimeInterval = 8) {
        let end = Date().addingTimeInterval(timeout)
        var last = ""
        while Date() < end {
            last = value(key)
            if test(last) { return }
            settle(0.3)
        }
        XCTFail("\(message) (\(key)=\(last))")
    }

    private func item(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private var panel: XCUIElement { item("more.panel") }

    private func openPanel() {
        app.element("editor.more").tap()
        XCTAssertTrue(panel.waitForExistence(timeout: 5), "More did not open its panel")
        settle(0.5)
    }

    /// Frames of every `more.*` element on screen.
    private func rowFrames() -> [String: CGRect] {
        var out: [String: CGRect] = [:]
        for e in app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'more.'")).allElementsBoundByIndex
        where e.exists && !e.frame.isEmpty {
            if out[e.identifier] == nil { out[e.identifier] = e.frame }
        }
        return out
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }

    @discardableResult
    private func command(_ text: String) -> String {
        let field = app.element("debug.cmd")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let answer = app.element("debug.answer")
        let before = (answer.value as? String) ?? ""
        field.tap()
        field.typeText(text + "\n")
        let end = Date().addingTimeInterval(3)
        while ((answer.value as? String) ?? "") == before, Date() < end { settle(0.1) }
        return (answer.value as? String) ?? ""
    }

    // MARK: Hangs from its button, a second tap closes it

    func testPanelHangsFromItsButtonAndClosesOnSecondTap() {
        launch(["-NibAnyInput"])  // a finger inks, so a tap that reached the page would leave a stroke
        let more = app.element("editor.more")
        let button = more.frame
        let window = app.windows.firstMatch.frame
        openPanel()
        shot("more-panel-open")
        let f = panel.frame
        XCTAssertGreaterThanOrEqual(f.minY, button.maxY - 0.5, "the panel covers its button")
        XCTAssertLessThanOrEqual(f.minY - button.maxY, 16, "the panel floats \(f.minY - button.maxY) pt under its button")
        XCTAssertLessThanOrEqual(abs(f.maxX - button.maxX), 24, "the panel is not right-aligned to its button")
        XCTAssertLessThanOrEqual(f.maxX, window.maxX, "the panel runs off the window")
        XCTAssertEqual(f.width, 340, accuracy: 1, "the panel is not 340 pt wide")
        XCTAssertEqual(more.frame, button, "opening moved the More button")
        // Sections in order, each with its label.
        for label in ["Page 1 of", "Page", "Clean Up", "Quick Settings"] {
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch.exists,
                          "no \(label) section")
        }
        var lastY: CGFloat = -1
        for id in ["more.bookmark", "more.rotatePage", "more.changeTemplate", "more.goToPage", "more.eraseByType",
                   "more.clearPage", "more.trashPage", "more.settings.pencilOnly", "more.alignGuides", "more.settings"] {
            let e = item(id)
            XCTAssertTrue(e.exists, "the panel has no \(id)")
            XCTAssertGreaterThan(e.frame.minY, lastY, "\(id) is out of order")
            XCTAssertTrue(f.insetBy(dx: -1, dy: -1).contains(e.frame), "\(id) at \(e.frame) is outside the panel \(f)")
            lastY = e.frame.minY
        }
        // A second tap on "..." closes it, and it stays closed.
        more.tap()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 3), "a second tap did not close the panel")
        settle(1)
        XCTAssertFalse(panel.exists, "the panel opened again after the second tap")
        // Open again, then a tap on the page closes it without inking it.
        let strokes = value("strokes")
        openPanel()
        app.element("canvas.0").coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.6)).tap()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 3), "a tap on the page did not close the panel")
        settle(0.8)
        XCTAssertEqual(value("strokes"), strokes, "the tap that closed the panel inked the page")
    }

    // MARK: Tools at the bottom (this once crashed)

    /// With the tools at the bottom the room under "..." is negative. The panel's fit and its shrink to that room set
    /// two different heights inside one layout until the stack ran out (LibraryDocumentMenuUITests' lock test, which inherited the
    /// setting from an earlier test). Now both use one rule (`PanelFit`): the panel opens and Nib keeps running.
    /// It opens above "..." at its fitted height (under it, it had 120 pt), in both orientations.
    func testOpensWithToolsAtTheBottom() {
        if let i = app.launchArguments.firstIndex(of: "-editorPreferences") {
            app.launchArguments[i + 1] = "<7b22746f6f6c506f736974696f6e223a22626f74746f6d227d>"  // {"toolPosition":"bottom"}
        }
        launch()
        for (orientation, name) in [(UIDeviceOrientation.landscapeLeft, "landscape"), (.portrait, "portrait")] {
            if XCUIDevice.shared.orientation != orientation {
                XCUIDevice.shared.orientation = orientation
                settle(2)
            }
            let button = app.element("editor.more").frame
            let window = app.windows.firstMatch.frame
            XCTAssertGreaterThan(button.minY, window.midY, "\(name): the tools are not at the bottom")
            openPanel()
            settle(1.5)
            XCTAssertEqual(app.state, .runningForeground, "\(name): Nib quit with the panel open")
            XCTAssertTrue(panel.exists, "\(name): the panel went")
            let f = panel.frame
            XCTAssertTrue(window.insetBy(dx: -1, dy: -1).contains(f), "\(name): the panel at \(f) runs off the window")
            XCTAssertLessThanOrEqual(f.maxY, button.minY, "\(name): the panel at \(f) is not above \(button)")
            XCTAssertGreaterThan(f.height, 300, "\(name): the panel is \(f.height) pt tall")
            shot("more-tools-bottom-\(name)")
            app.element("editor.more").tap()
            XCTAssertTrue(panel.waitForNonExistence(timeout: 3), "\(name): a second tap did not close the panel")
            settle(0.8)
        }
    }

    /// The current look with the tools at the top: screenshots in both orientations, to compare
    /// with main's when the panel code changes.
    func testShotsWithToolsAtTheTop() {
        launch()
        for (orientation, name) in [(UIDeviceOrientation.landscapeLeft, "landscape"), (.portrait, "portrait")] {
            if XCUIDevice.shared.orientation != orientation {
                XCUIDevice.shared.orientation = orientation
                settle(2)
            }
            let button = app.element("editor.more").frame
            XCTAssertLessThan(button.maxY, app.windows.firstMatch.frame.midY, "\(name): the tools are not at the top")
            openPanel()
            settle(1.5)
            XCTAssertGreaterThanOrEqual(panel.frame.minY, button.maxY, "\(name): the panel is not under its button")
            shot("more-tools-top-\(name)")
            app.element("editor.more").tap()
            XCTAssertTrue(panel.waitForNonExistence(timeout: 3), "\(name): a second tap did not close the panel")
            settle(0.8)
        }
    }

    // MARK: Nothing moves when Paste Page becomes available

    /// The first second after an open: the panel's top edge stays within 1 pt from 0.2 s to 1.2 s after each open
    /// (DEBUG `-NibPanelDrift`, the library menu's probe).
    func testPanelTopStaysStillWhileOpening() {
        launch(["-NibPanelDrift"])
        for i in 0..<3 {
            openPanel()
            settle(1.2)
            let value = (panel.value as? String) ?? ""
            XCTAssertTrue(value.hasPrefix("drift="), "open \(i + 1): no drift reading (\(value))")
            let drift = Double(value.replacingOccurrences(of: "drift=", with: "")) ?? .infinity
            XCTAssertLessThan(drift, 1, "open \(i + 1): the panel's top moved \(value) while it opened")
            app.element("editor.more").tap()
            XCTAssertTrue(panel.waitForNonExistence(timeout: 3), "open \(i + 1): a second tap did not close the panel")
            settle(1)
        }
    }

    func testNoRowMovesWhenPastePageBecomesAvailable() {
        launch()
        openPanel()
        let paste = item("more.pastePage")
        XCTAssertTrue(paste.exists, "Paste Page is missing while the page clipboard is empty")
        XCTAssertFalse(paste.isEnabled, "Paste Page is not dimmed with an empty page clipboard")
        XCTAssertTrue(item("more.settings").exists, "no Editor Settings row")
        let before = rowFrames()
        shot("more-panel-paste-dimmed")
        item("more.copyPage").tap()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 3), "Copy Page did not close the panel")
        settle(1)
        openPanel()
        XCTAssertTrue(item("more.pastePage").isEnabled, "Paste Page is not available after Copy Page")
        let after = rowFrames()
        XCTAssertGreaterThan(before.count, 12)
        for (id, want) in before.sorted(by: { $0.key < $1.key }) {
            guard let got = after[id] else { XCTFail("\(id) is gone after Copy Page"); continue }
            let d = max(abs(got.minX - want.minX), abs(got.minY - want.minY), abs(got.width - want.width), abs(got.height - want.height))
            XCTAssertLessThanOrEqual(d, 0.5, "\(id) moved when Paste Page became available: \(want) -> \(got)")
        }
        XCTAssertEqual(Set(after.keys), Set(before.keys), "rows came or went")
    }

    // MARK: Rotate: three buttons in one row

    func testRotateButtonsTurnThePageInOneTap() {
        launch()
        openPanel()
        let row = item("more.rotatePage")
        let turns = ["more.rotate.3", "more.rotate.2", "more.rotate.1"].map { item($0) }
        for (i, b) in turns.enumerated() {
            XCTAssertTrue(b.exists, "no rotate button \(i) without a submenu")
            XCTAssertEqual(b.frame.midY, row.frame.midY, accuracy: 2, "rotate button \(i) is not in the Rotate row")
            if i > 0 { XCTAssertGreaterThan(b.frame.minX, turns[i - 1].frame.maxX, "rotate buttons out of order") }
        }
        XCTAssertEqual(turns[0].label, "Rotate counterclockwise")
        XCTAssertEqual(turns[1].label, "Rotate 180 degrees")
        XCTAssertEqual(turns[2].label, "Rotate clockwise")
        let canvas = app.element("canvas.0")
        let start = canvas.frame.size
        item("more.rotate.1").tap()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 3), "the panel stayed open after a turn")
        waitFor("undo", { $0 == "1" }, "Rotate clockwise did not change the page")
        settle(1)
        let s = canvas.frame.size
        XCTAssertNotEqual(s.width > s.height, start.width > start.height, "the page did not turn: \(start) -> \(s)")
        openPanel()
        item("more.rotate.3").tap()
        settle(1)
        XCTAssertEqual(canvas.frame.size.width > canvas.frame.size.height, start.width > start.height, "counterclockwise did not turn back")
    }

    // MARK: Go to Page: a number field in the row

    func testGoToPageFieldGoesWithoutAnAlert() {
        launch()
        let pages = Int(value("pages")) ?? 0
        XCTAssertGreaterThan(pages, 1)
        openPanel()
        let field = item("more.goToPage.field")
        XCTAssertTrue(field.exists, "Go to Page has no number field")
        XCTAssertEqual(field.placeholderValue, "1 to \(pages)")
        field.tap()
        field.typeText("2\n")
        XCTAssertTrue(panel.waitForNonExistence(timeout: 3), "Return did not close the panel")
        XCTAssertFalse(app.alerts["Go to Page"].exists, "Go to Page still asks in an alert")
        waitFor("page", { $0 == "1" }, "Go to Page did not show page 2")
        openPanel()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label == %@", "Page 2 of \(pages)")).firstMatch.exists,
                      "the panel does not follow the page")
        item("more.goToPage.field").tap()
        item("more.goToPage.field").typeText("1\n")
        waitFor("page", { $0 == "0" }, "Go to Page did not show page 1")
    }

    // MARK: Erase by Type: an inner page

    func testEraseByTypeInnerPage() {
        launch()
        let strokes = Int(value("strokes")) ?? 0
        XCTAssertGreaterThan(strokes, 0)
        openPanel()
        let top = panel.frame.minY
        let atOpen = (panel.value as? String) ?? ""
        item("more.eraseByType").tap()
        let header = app.staticTexts["Erase from page 1, one undo step"]
        XCTAssertTrue(header.waitForExistence(timeout: 3), "Erase by Type has no inner page")
        settle(0.6)
        shot("more-panel-erase")
        let inner = (panel.value as? String) ?? ""
        XCTAssertEqual(panel.frame.minY, top, accuracy: 1, "the panel moved its top edge for the inner page")
        let kinds = ["pen", "pencil", "highlighter", "tape", "text", "elements", "images", "stickyNotes"]
        var lastY: CGFloat = -1
        for kind in kinds {
            let e = item("more.erase.\(kind)")
            XCTAssertTrue(e.exists, "the inner page has no \(kind)")
            XCTAssertGreaterThan(e.frame.minY, lastY)
            lastY = e.frame.minY
        }
        // Back to the root and in again.
        let back = item("panel.back")
        XCTAssertTrue(back.exists, "the inner page has no back button to More")
        XCTAssertEqual(back.label, "More")
        back.tap()
        XCTAssertTrue(item("more.bookmark").waitForExistence(timeout: 3), "back did not return to the panel")
        XCTAssertTrue(header.waitForNonExistence(timeout: 3))
        settle(0.5)
        shot("more-panel-back")
        let afterBack = (panel.value as? String) ?? ""
        print("[more panel] open \(atOpen) | inner \(inner) | back \(afterBack)")
        XCTAssertEqual(panel.frame.minY, top, accuracy: 1, "the panel moved its top edge coming back: \(atOpen) | \(afterBack)")
        item("more.eraseByType").tap()
        XCTAssertTrue(item("more.erase.highlighter").waitForExistence(timeout: 3))
        item("more.erase.highlighter").tap()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 3), "the panel stayed open after the erase")
        waitFor("strokes", { (Int($0) ?? strokes) < strokes }, "Highlighter removed nothing")
        waitFor("undo", { $0 == "1" }, "the erase is not one undo step")
        app.element("editor.undo").tap()
        waitFor("strokes", { $0 == "\(strokes)" }, "Undo did not bring the highlighter back")
    }

    // MARK: Bookmark tile

    func testBookmarkTileTogglesInPlace() {
        launch()
        openPanel()
        let tile = item("more.bookmark")
        let ribbon = app.element("page.bookmark.0")
        let wasOn = (ribbon.value as? String) == "bookmarked"
        XCTAssertEqual(tile.value as? String, wasOn ? "on" : "off")
        let frame = tile.frame
        tile.tap()
        settle(0.5)
        XCTAssertTrue(panel.exists, "Bookmark closed the panel")
        XCTAssertEqual((ribbon.value as? String) == "bookmarked", !wasOn, "Bookmark did not toggle the page")
        XCTAssertEqual(item("more.bookmark").value as? String, wasOn ? "off" : "on", "the tile did not follow")
        XCTAssertEqual(item("more.bookmark").frame, frame, "the tile moved")
        item("more.bookmark").tap()
        settle(0.5)
        XCTAssertEqual((ribbon.value as? String) == "bookmarked", wasOn, "Bookmark did not toggle back")
    }

    // MARK: Layout at a narrow window and the largest text

    private func auditLayout(_ name: String) {
        openPanel()
        let window = app.windows.firstMatch.frame
        let f = panel.frame
        shot("more-panel-\(name)")
        XCTAssertTrue(window.insetBy(dx: -0.5, dy: -0.5).contains(f), "\(name): the panel \(f) runs out of the window \(window)")
        XCTAssertGreaterThanOrEqual(f.minY, app.element("editor.more").frame.maxY - 0.5, "\(name): the panel covers its button")
        let rows = rowFrames().filter { $0.key != "more.panel" && $0.key != "more.tiles" && !$0.key.hasSuffix(".field")
            && !$0.key.hasPrefix("more.rotate.") }
        XCTAssertGreaterThan(rows.count, 10, "\(name): rows missing")
        for (id, r) in rows {
            XCTAssertGreaterThanOrEqual(r.minX, f.minX - 0.5, "\(name): \(id) starts left of the panel")
            XCTAssertLessThanOrEqual(r.maxX, f.maxX + 0.5, "\(name): \(id) ends right of the panel")
            XCTAssertGreaterThanOrEqual(r.height, 43.5, "\(name): \(id) is \(r.height) pt tall, under a 44 pt target")
        }
        // No two rows overlap (tiles sit side by side, rows one under the other).
        let list = rows.sorted { $0.key < $1.key }
        for (i, a) in list.enumerated() {
            for b in list[(i + 1)...] {
                let o = a.value.intersection(b.value)
                XCTAssertTrue(o.isNull || o.width < 1 || o.height < 1, "\(name): \(a.key) \(a.value) overlaps \(b.key) \(b.value)")
            }
        }
        // The rotate buttons stay inside the panel's width (rows under the fold are reached by scrolling).
        for id in ["more.rotate.1", "more.rotate.2", "more.rotate.3"] where item(id).exists {
            let b = item(id).frame
            XCTAssertTrue(b.minX >= f.minX - 0.5 && b.maxX <= f.maxX + 0.5, "\(name): \(id) \(b) is outside the panel \(f)")
        }
        // Every row can be reached: the last ones by scrolling when the panel is short.
        let last = item("more.ink.markProblem").exists ? item("more.ink.markProblem") : item("more.settings")
        for _ in 0..<8 where !last.isHittable { panel.swipeUp() }
        XCTAssertTrue(last.waitForExistence(timeout: 2) && last.isHittable, "\(name): the last row (\(last.identifier)) cannot be reached")
        shot("more-panel-\(name)-end")
    }

    func testLayoutNarrowWindow() {
        launch(["-NibNarrowWindow", "320"])
        auditLayout("narrow")
        let window = app.windows.firstMatch.frame
        XCTAssertEqual(panel.frame.width, min(340, window.width - 20), accuracy: 1, "narrow: the panel is not the window less its 10 pt margins")
    }

    func testLayoutLargestText() {
        app.launchArguments = app.launchArguments.map { $0 == "UICTContentSizeCategoryL" ? "UICTContentSizeCategoryAccessibilityXXXL" : $0 }
        launch()
        auditLayout("axxxl")
        // The tiles turn into rows: each one as wide as the card.
        let bookmark = item("more.bookmark")
        XCTAssertGreaterThan(bookmark.frame.width, 250, "largest text: the tiles did not turn into rows")
    }

    func testDarkAndInnerPageShots() {
        app.launchArguments = app.launchArguments.map { $0 == "light" ? "dark" : $0 }
        launch()
        openPanel()
        shot("more-panel-dark")
        item("more.eraseByType").tap()
        settle(0.8)
        shot("more-panel-dark-erase")
    }

    // MARK: Spacing shots: the same screens before and after, with every element's frame

    /// The frames (points) of every `more.*` and `panel.*` element, written next to the shot as `<name>.json` in
    /// `$NIB_SHOT_DIR`, so a spacing change is measured, not judged by eye.
    private func spacingShot(_ name: String) {
        shot(name)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] else { return }
        var out: [String: [Double]] = [:]
        let match = NSPredicate(format: "identifier BEGINSWITH 'more.' OR identifier BEGINSWITH 'panel.' OR identifier == 'editor.more'")
        for e in app.descendants(matching: .any).matching(match).allElementsBoundByIndex where e.exists && !e.frame.isEmpty {
            let f = e.frame
            if out[e.identifier] == nil { out[e.identifier] = [f.minX, f.minY, f.width, f.height].map(Double.init) }
        }
        let w = app.windows.firstMatch.frame
        out["window"] = [w.minX, w.minY, w.width, w.height].map(Double.init)
        if let data = try? JSONSerialization.data(withJSONObject: out, options: [.sortedKeys, .prettyPrinted]) {
            try? data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).json"))
        }
    }

    /// The spacing scale: cards and tiles 12 pt in from the panel on both sides, tiles
    /// 8 apart, card to card 33 across a label, labels 18 pt in, trailing controls on one edge 12 pt in from the card,
    /// rotate buttons 36 wide and 6 apart, 12 under the last card, an inner page's card where the root's would be.
    /// Fails on the code before: labels sat 29 pt in, the first rotate button was 53 pt wide.
    func testSpacingScale() {
        launch()
        openPanel()
        let f = panel.frame
        func frame(_ id: String) -> CGRect {
            let e = item(id)
            XCTAssertTrue(e.exists, "\(id) is missing")
            return e.frame
        }
        let rows = ["more.rotatePage", "more.changeTemplate", "more.goToPage", "more.eraseByType", "more.clearPage", "more.trashPage",
                    "more.settings.pencilOnly", "more.alignGuides", "more.settings"]
        for id in rows {
            let r = frame(id)
            XCTAssertEqual(r.minX - f.minX, 12, accuracy: 0.6, "\(id) is not 12 pt in from the panel's left edge")
            XCTAssertEqual(f.maxX - r.maxX, 12, accuracy: 0.6, "\(id) is not 12 pt in from the panel's right edge")
            XCTAssertEqual(r.height, 44, accuracy: 0.6, "\(id) is not 44 pt tall")
        }
        let tiles = ["more.bookmark", "more.addToOutline", "more.copyPage", "more.pastePage"].map(frame)
        XCTAssertEqual(tiles[0].minX - f.minX, 12, accuracy: 0.6, "the tiles do not start 12 pt in")
        XCTAssertEqual(f.maxX - tiles[3].maxX, 12, accuracy: 0.6, "the tiles do not end 12 pt in")
        for i in 1..<tiles.count {
            XCTAssertEqual(tiles[i].minX - tiles[i - 1].maxX, 8, accuracy: 0.6, "tiles \(i - 1) and \(i) are not 8 pt apart")
            XCTAssertEqual(tiles[i].height, 62, accuracy: 0.6, "tile \(i) is not 62 pt tall")
        }
        // Card to card across a label: 33 everywhere, the first card 35 under the panel's top.
        XCTAssertEqual(tiles[0].minY - f.minY, 35, accuracy: 0.6, "the tiles are not 35 pt under the panel's top")
        XCTAssertEqual(frame("more.rotatePage").minY - tiles[0].maxY, 33, accuracy: 0.6, "tiles to PAGE card is not 33 pt")
        XCTAssertEqual(frame("more.eraseByType").minY - frame("more.goToPage").maxY, 33, accuracy: 0.6, "PAGE to CLEAN UP is not 33 pt")
        XCTAssertEqual(frame("more.settings.pencilOnly").minY - frame("more.trashPage").maxY, 33, accuracy: 0.6,
                       "CLEAN UP to QUICK SETTINGS is not 33 pt")
        let last = item("more.ink.markProblem").exists ? frame("more.ink.markProblem") : frame("more.settings")
        XCTAssertEqual(f.maxY - last.maxY, 12, accuracy: 0.6, "the last card does not end 12 pt over the panel's bottom")
        // Labels on one line, 18 pt in from the panel's edge (6 in from the cards).
        for text in ["Page", "Clean Up", "Quick Settings"] {
            let label = frame("panel.header.\(text)")
            XCTAssertEqual(label.minX - f.minX, 18, accuracy: 1, "the \(text) label is not 18 pt in")
        }
        // Trailing controls on one edge.
        let rotate = frame("more.rotatePage")
        let turns = ["more.rotate.3", "more.rotate.2", "more.rotate.1"].map(frame)
        for (i, b) in turns.enumerated() {
            XCTAssertEqual(b.width, 36, accuracy: 0.6, "rotate button \(i) is \(b.width) pt wide, not 36")
            if i > 0 { XCTAssertEqual(b.minX - turns[i - 1].maxX, 6, accuracy: 0.6, "rotate buttons \(i - 1) and \(i) are not 6 pt apart") }
        }
        XCTAssertEqual(rotate.maxX - turns[2].maxX, 12, accuracy: 0.6, "the last rotate button does not end 12 pt in")
        XCTAssertEqual(frame("more.goToPage").maxX - frame("more.goToPage.field").maxX, 12, accuracy: 0.6, "the field does not end 12 pt in")
        // An inner page: its card under the header and the same label block as the root (49 + 35, mockup A's 84).
        item("more.eraseByType").tap()
        settle(0.8)
        let pen = frame("more.erase.pen")
        XCTAssertEqual(pen.minY - panel.frame.minY, 84, accuracy: 0.6, "Erase by Type's card is not 84 pt under the panel's top")
        XCTAssertEqual(frame("panel.header.Erase from page 1, one undo step").minX - panel.frame.minX, 18, accuracy: 1,
                       "the inner page's label is not 18 pt in")
    }

    /// Last row of the panel: Mark Ink Problem in test builds, else Editor Settings.
    private var lastRow: XCUIElement { item("more.ink.markProblem").exists ? item("more.ink.markProblem") : item("more.settings") }

    /// Scrolls the panel to its end: the last row in view, then two more swipes so it rests at the end.
    private func scrollPanelToEnd() {
        for _ in 0..<14 where !lastRow.isHittable { panel.swipeUp() }
        panel.swipeUp()
        panel.swipeUp()
        settle(1)
    }

    /// A 320 pt window, where the panel scrolls: at the end its last card ends 12 pt over the panel's bottom (it was 20), and
    /// Share slides in at the panel's width (it was 26 pt narrower).
    func testSpacingScaleNarrowEnd() {
        launch(["-NibNarrowWindow", "320"])
        openPanel()
        let width = panel.frame.width
        scrollPanelToEnd()
        XCTAssertEqual(panel.frame.maxY - lastRow.frame.maxY, 12, accuracy: 1, "at the end the last card is not 12 pt over the bottom")
        for _ in 0..<14 where !item("more.share").isHittable { panel.swipeDown() }
        item("more.share").tap()
        settle(0.8)
        XCTAssertEqual(panel.frame.width, width, accuracy: 0.6, "Share did not keep the panel's width")
    }

    func testSpacingShotsLight() {
        launch()
        openPanel()
        spacingShot("root-light")
        item("more.eraseByType").tap()
        settle(0.8)
        spacingShot("erase-light")
    }

    func testSpacingShotsDark() {
        app.launchArguments = app.launchArguments.map { $0 == "light" ? "dark" : $0 }
        launch()
        openPanel()
        spacingShot("root-dark")
        item("more.eraseByType").tap()
        settle(0.8)
        spacingShot("erase-dark")
    }

    func testSpacingShotsNarrow() {
        launch(["-NibNarrowWindow", "320"])
        openPanel()
        spacingShot("narrow-light")
        scrollPanelToEnd()
        spacingShot("narrow-light-end")
        if item("more.share").exists {
            for _ in 0..<8 where !item("more.share").isHittable { panel.swipeDown() }
            item("more.share").tap()
            settle(0.8)
            spacingShot("share-narrow-light")
        }
    }

    func testSpacingShotsLargestText() {
        app.launchArguments = app.launchArguments.map { $0 == "UICTContentSizeCategoryL" ? "UICTContentSizeCategoryAccessibilityXXXL" : $0 }
        launch()
        openPanel()
        spacingShot("axxxl-light")
        scrollPanelToEnd()
        spacingShot("axxxl-light-end")
    }

    // MARK: Open time (paired: run both tests in one job)

    /// Five opens of the panel, timed from the touch down on "..." to the first changed frame and the settled
    /// frame (window pictures, `MoreOpenProbe`). Printed as `[more open] panel first/settled,...`.
    func testOpenTimePanel() { openTimes(old: false) }

    /// The same five opens of the old system menu (`-NibSystemMoreMenu`).
    func testOpenTimeSystemMenu() { openTimes(old: true) }

    /// A tap on the grey surround left of the page (not on the canvas), above a software keyboard when one is up:
    /// the system menu can raise one on simulators (see `ShareAndMoreMenusUITests.dismissMenu`).
    private func closeOutside() {
        let window = app.windows.firstMatch
        var dy: CGFloat = 0.7
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists, window.frame.height > 0 {
            dy = min(dy, (keyboard.frame.minY - 60) / window.frame.height)
        }
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: dy)).tap()
    }

    private func openTimes(old: Bool) {
        launch(["-NibOpenProbe"] + (old ? ["-NibSystemMoreMenu"] : []))
        let marker = old ? "more.bookmark" : "more.panel"
        for _ in 0..<5 {
            app.element("editor.more").tap()
            XCTAssertTrue(item(marker).waitForExistence(timeout: 5))
            settle(2)  // the probe runs 1.5 s
            closeOutside()
            XCTAssertTrue(item(marker).waitForNonExistence(timeout: 4))
            settle(1)
        }
        let times = command("openprobe more")
        print("[more open] \(old ? "systemMenu" : "panel") \(times)")
        XCTAssertEqual(times.split(separator: ",").count, 5, "the probe did not time every open: \(times)")
    }
}
