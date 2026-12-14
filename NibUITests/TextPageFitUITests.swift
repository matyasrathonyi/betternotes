import XCTest

/// Page view in windows narrower than the paper: the sheets scale down to fit the width and stay
/// editable; lines still break where the paginator breaks them (`textdoc.pagecheck` at 0
/// mismatches). Below `TextPageView.minimumScale` the document shows pageless and Page Setup says why.
/// `textdoc.fitprobe` (`-NibTextProbeWord`) gives the word's, the caret's and the first sheet's place in window points.
/// With `TEST_RUNNER_NIB_SHOT_DIR=<folder>` the screenshots and reports are written there.
@MainActor
final class TextPageFitUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() async throws {
        XCUIDevice.shared.orientation = .portrait
        app?.terminate()
    }

    private var shotDirectory: URL? {
        ProcessInfo.processInfo.environment["NIB_SHOT_DIR"].map { URL(filePath: $0, directoryHint: .isDirectory) }
    }

    private func save(_ name: String, text: String? = nil) {
        let shot = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: shot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = shotDirectory else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: dir.appending(path: "\(name).png"))
        if let text { try? Data((text + "\n").utf8).write(to: dir.appending(path: "\(name).txt")) }
    }

    private func settle(_ s: TimeInterval = 0.8) { Thread.sleep(forTimeInterval: s) }

    /// Opens `sample` in page view with the extra launch arguments; returns the page check once the pages are applied.
    @discardableResult
    private func open(_ sample: String, word: String, args: [String] = [], waitForPages: Bool = true) -> String {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "light", "-NibNewTextDoc", "Fit \(sample)",
                                "-NibTextSample", sample, "-NibTextPageView", "YES", "-NibTextProbeWord", word] + args
        app.launch()
        XCTAssertTrue(app.element("textdoc.text").waitForExistence(timeout: 30), "text document did not open")
        guard waitForPages else { return "" }
        let check = app.element("textdoc.pagecheck")
        XCTAssertTrue(check.waitForExistence(timeout: 60), "the page view never applied its pages")
        settle(1.5)
        return check.label
    }

    /// Empty on a build without the probe (the "before" shots on main).
    private var probe: String {
        let e = app.element("textdoc.fitprobe")
        return e.exists ? e.label : ""
    }

    /// The page check once a pass ran at a scale under 1 (opening a column scales the sheets and runs a pass).
    private func scaledReport() -> String {
        let check = app.element("textdoc.pagecheck")
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline, check.label.contains("scale 1.000") { RunLoop.current.run(until: Date().addingTimeInterval(0.3)) }
        settle(1)
        return check.label
    }

    /// A field of the probe: `word`, `sel` (two integers), `rect`, `caret`, `sheet` (x,y,w,h), `scale`.
    private func field(_ name: String, count: Int = 1) -> [String] {
        let parts = probe.split(separator: " ").map(String.init)
        guard let i = parts.firstIndex(of: name), i + count < parts.count else { return [] }
        return Array(parts[(i + 1)...(i + count)])
    }

    private func rect(_ name: String) -> CGRect {
        let v = (field(name).first ?? "").split(separator: ",").compactMap { Double($0) }
        guard v.count == 4 else { return .null }
        return CGRect(x: v[0], y: v[1], width: v[2], height: v[3])
    }

    private var scale: Double { Double(field("scale").first ?? "") ?? -1 }

    private func assertNoMismatch(_ report: String, _ name: String) {
        XCTAssertTrue(report.contains("pageMismatch 0 offsetMismatch 0"), "\(name): editor and paginator differ: \(report)")
    }

    private func tap(atWindow p: CGPoint) {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: p.x, dy: p.y)).tap()
    }

    /// Nothing keeps laying out or paginating once the window is still (a loop between the scale, a column and the
    /// page passes would burn the CPU and keep the app from idling).
    private func assertSettles(_ name: String) {
        settle(2)
        let a = (field("layouts").first.flatMap { Int($0) } ?? -1, field("applied").first.flatMap { Int($0) } ?? -1)
        settle(3)
        let b = (field("layouts").first.flatMap { Int($0) } ?? -1, field("applied").first.flatMap { Int($0) } ?? -1)
        print("NIB-PAGEFIT \(name) settles: layouts \(a.0) -> \(b.0), applied \(a.1) -> \(b.1)")
        XCTAssertLessThanOrEqual(b.0 - a.0, 2, "\(name): the view keeps laying out: \(probe)")
        XCTAssertEqual(b.1, a.1, "\(name): page passes keep running: \(probe)")
    }

    /// Taps the middle of the probe word, checks the caret landed inside it on the word's line, types, and checks the
    /// text went in there; then a double tap selects the word.
    private func editAtScale(_ name: String) {
        // The probe word's place, once two reads a second apart agree (a column or the keyboard may still be moving).
        var word = rect("rect")
        for _ in 0..<10 {
            settle(1)
            let again = rect("rect")
            if again == word { break }
            word = again
        }
        XCTAssertFalse(word.isNull, "\(name): no probe word on screen: \(probe)")
        let range = field("word", count: 2).compactMap { Int($0) }
        XCTAssertEqual(range.count, 2)
        let beforeTap = probe
        tap(atWindow: CGPoint(x: word.midX, y: word.midY))
        settle(1.2)
        print("NIB-PAGEFIT \(name) before tap: \(beforeTap) | after: \(probe)")
        let sel = field("sel", count: 2).compactMap { Int($0) }
        XCTAssertEqual(sel.count, 2, probe)
        XCTAssertTrue(sel[0] >= range[0] && sel[0] <= range[0] + range[1], "\(name): the caret went to \(sel[0]), not into the word at \(range): \(probe)")
        // The keyboard may have scrolled the text since: compare with where the word is now.
        let caret = rect("caret"), wordNow = rect("rect")
        XCTAssertLessThan(abs(caret.midY - wordNow.midY), max(4, word.height / 2), "\(name): the caret is off the word's line: \(probe)")
        save("\(name)-caret", text: probe)
        let before = sel[0]
        app.typeText("Q")
        settle(1)
        XCTAssertEqual(field("sel", count: 2).first.flatMap { Int($0) }, before + 1, "\(name): typing did not go in at the caret: \(probe)")
        save("\(name)-typed", text: probe)
        // Undo the letter so the word is whole again, then select it with a double tap.
        app.typeKey("z", modifierFlags: .command)
        settle(1)
        if field("sel", count: 2).first.flatMap({ Int($0) }) != before {
            // The simulator drops the first Command press while the on-screen keyboard is up.
            app.typeKey("z", modifierFlags: .command)
            settle(1)
        }
        let again = rect("rect")
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: again.midX, dy: again.midY)).doubleTap()
        settle(1.2)
        let selected = field("sel", count: 2).compactMap { Int($0) }
        // UIKit may take the space after the word into a double tap's selection.
        XCTAssertTrue(selected.count == 2 && selected[0] == range[0] && (selected[1] == range[1] || selected[1] == range[1] + 1),
                      "\(name): a double tap did not select the word: \(probe)")
        save("\(name)-selected", text: probe)
    }

    /// 11 inch iPad in portrait with the outline sidebar open: the text area is about 459 pt, the sheet scales to fit.
    func testPortraitSidebar() {
        open("mixed", word: "underlined", args: ["-NibTextPanel", "sidebar", "-NibTextPageOverlay", "YES"])
        let report = scaledReport()
        print("NIB-PAGEFIT sidebar: \(report) | \(probe)")
        save("portrait-sidebar", text: report + "\n" + probe)
        assertNoMismatch(report, "portrait sidebar")
        XCTAssertTrue(scale > 0.6 && scale < 0.99, "sidebar: scale \(scale)")
        let sheet = rect("sheet")
        let text = app.element("textdoc.text").frame
        XCTAssertGreaterThanOrEqual(sheet.minX, text.minX - 0.5, "the sheet runs past the left edge")
        XCTAssertLessThanOrEqual(sheet.maxX, text.maxX + 0.5, "the sheet runs past the right edge: \(sheet) in \(text)")
        assertSettles("sidebar open")
        editAtScale("portrait-sidebar")
        assertSettles("sidebar edited")
    }

    /// Control: the same taps at full width (scale 1), so a failure at the scale is told apart from one without it.
    func testFullWidthControl() {
        open("mixed", word: "underlined")
        XCTAssertEqual(scale, 1, probe)
        editAtScale("full-width")
    }

    /// The 60 page sample with the sidebar open: every page start where the paginator put it, at the scale.
    func testSixtyAtScale() {
        open("sixty", word: "Lorem", args: ["-NibTextPanel", "sidebar"])
        let report = scaledReport()
        print("NIB-PAGEFIT sixty: \(report)")
        save("sixty-sidebar", text: report + "\n" + probe)
        assertNoMismatch(report, "sixty sidebar")
        XCTAssertTrue(scale > 0.6 && scale < 0.99, "sixty: scale \(scale)")
    }

    /// The comments column beside the text in portrait.
    func testPortraitCommentsColumn() {
        open("mixed", word: "underlined", args: ["-NibTextPageOverlay", "YES"])
        app.element("textdoc.commentsButton").tap()
        XCTAssertTrue(app.element("textdoc.comments.add").waitForExistence(timeout: 5), "the comments panel did not open")
        settle(2)
        let report = scaledReport()
        print("NIB-PAGEFIT comments: \(report) | \(probe)")
        save("portrait-comments", text: report + "\n" + probe)
        assertNoMismatch(report, "portrait comments")
        XCTAssertTrue(scale > 0.6 && scale < 0.99, "comments: scale \(scale)")
        let sheet = rect("sheet")
        let panel = app.element("textdoc.comments.add").frame
        XCTAssertLessThanOrEqual(sheet.maxX, panel.minX, "the sheet runs under the comments column")
        assertSettles("comments open")
        editAtScale("portrait-comments")
        assertSettles("comments edited")
    }

    /// Split View, half of an 11 inch iPad in landscape (`-NibNarrowWindow`), on the tables sample: typing in a cell
    /// and the find bar at the scale.
    func testSplitViewHalfTablesAndFind() {
        XCUIDevice.shared.orientation = .landscapeLeft
        let report = open("tables", word: "Notes", args: ["-NibNarrowWindow", "590", "-NibTextPageOverlay", "YES"])
        print("NIB-PAGEFIT split: \(report) | \(probe)")
        save("split-half", text: report + "\n" + probe)
        assertNoMismatch(report, "split half")
        XCTAssertTrue(scale > 0.6 && scale < 0.99, "split: scale \(scale)")
        let cell = app.element("textdoc.table.cell.1.1")
        XCTAssertTrue(cell.waitForExistence(timeout: 10))
        cell.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        settle(1)
        app.typeText(" fit")
        settle(1)
        XCTAssertTrue((cell.value as? String ?? cell.label).contains(" fit"), "typing in the cell did not go into it: \(cell.value ?? "")")
        save("split-half-cell")
        app.typeKey("f", modifierFlags: .command)
        let search = app.searchFields.firstMatch
        if !search.waitForExistence(timeout: 3) {
            // The simulator drops a Command press while the on-screen keyboard is up: More > Find and Replace.
            app.buttons.matching(identifier: "more").firstMatch.tap()
            let row = app.element("textdoc.more.find")
            XCTAssertTrue(row.waitForExistence(timeout: 5), "no Find and Replace in More")
            row.tap()
        }
        XCTAssertTrue(search.waitForExistence(timeout: 5), "no find bar")
        search.tap()
        search.typeText("row")
        settle(1)
        save("split-half-find")
    }

    /// Below the smallest scale (Slide Over and the narrowest Split View, 320 pt): pageless, the stored choice kept,
    /// and Page Setup says page view needs a wider window.
    func testNarrowestShowsPagelessWithNote() {
        XCUIDevice.shared.orientation = .landscapeLeft
        open("mixed", word: "underlined", args: ["-NibNarrowWindow", "320"], waitForPages: false)
        let mode = app.element("textdoc.pagemode")
        XCTAssertTrue(mode.waitForExistence(timeout: 30))
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline, mode.label != "pageless narrow" { RunLoop.current.run(until: Date().addingTimeInterval(0.3)) }
        XCTAssertEqual(mode.label, "pageless narrow")
        save("narrowest-pageless")
        app.buttons.matching(identifier: "more").firstMatch.tap()
        let row = app.element("textdoc.more.pageSetup")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "no Page Setup in More")
        row.tap()
        let note = app.element("textdoc.pageSetup.modeNote")
        XCTAssertTrue(note.waitForExistence(timeout: 5), "no note in Page Setup")
        settle()
        save("narrowest-page-setup")
        let why = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Page view needs a wider window'")).firstMatch
        XCTAssertTrue(why.exists, "the note does not say why")
        let seg = app.element("textdoc.pageSetup.mode")
        XCTAssertTrue(seg.buttons["Pages"].isSelected, "the document's choice changed")
        save("narrowest-page-setup")
    }

    /// Landscape paper in the same window: too narrow, so pageless with the note; portrait again
    /// fits, so pages again, without a resize in between.
    func testLandscapePaperWhileNarrow() {
        open("mixed", word: "underlined", args: ["-NibTextPanel", "sidebar"])
        let mode = app.element("textdoc.pagemode")
        func waitMode(_ want: String) {
            let deadline = Date().addingTimeInterval(20)
            while Date() < deadline, mode.label != want { RunLoop.current.run(until: Date().addingTimeInterval(0.3)) }
            XCTAssertEqual(mode.label, want)
        }
        app.buttons.matching(identifier: "more").firstMatch.tap()
        let row = app.element("textdoc.more.pageSetup")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "no Page Setup in More")
        row.tap()
        let orientation = app.element("textdoc.pageSetup.orientation")
        XCTAssertTrue(orientation.waitForExistence(timeout: 5))
        orientation.buttons["Landscape"].tap()
        waitMode("pageless narrow")
        settle()
        let why = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Page view needs a wider window'")).firstMatch
        XCTAssertTrue(why.exists, "the note does not show while the panel is open")
        save("landscape-paper-narrow")
        orientation.buttons["Portrait"].tap()
        waitMode("pages")
        settle(1.5)
        XCTAssertFalse(why.exists, "the note stays after portrait fits again")
        save("portrait-paper-again")
    }

    /// On the Mac, a new document whose window changed width after the first page pass kept
    /// the sheet and the body hint where the wider window had put them; the title sat outside the sheet, beside it.
    /// Here the width changes without a new pass (a rotation, the sidebar), and after each change: the sheet is centred
    /// in the text area, the title's caret and the hint are inside the sheet.
    func testNewDocumentSheetFollowsWidth() {
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "dark", "-NibNewTextDoc", "Fit new", "-NibEmptyTextDoc",
                                "-NibTextPageView", "YES", "-NibTextProbeWord", "\u{1}"]
        app.launch()
        XCTAssertTrue(app.element("textdoc.text").waitForExistence(timeout: 30), "text document did not open")
        XCTAssertTrue(app.element("textdoc.pagecheck").waitForExistence(timeout: 60), "the page view never applied its pages")
        settle(1.5)
        assertSheetHoldsTitle("new-landscape")
        XCUIDevice.shared.orientation = .portrait
        settle(2.5)
        assertSheetHoldsTitle("new-portrait")
        app.buttons["nexus-content"].tap()
        settle(2.5)
        assertSheetHoldsTitle("new-portrait-sidebar")
        XCUIDevice.shared.orientation = .landscapeLeft
        settle(2.5)
        assertSheetHoldsTitle("new-landscape-sidebar")
    }

    private func assertSheetHoldsTitle(_ name: String) {
        // Read twice a second apart: the probe refreshes every half second.
        settle(1)
        let sheet = rect("sheet"), title = rect("title"), hint = rect("hint"), area = rect("area")
        save(name, text: probe)
        print("NIB-PAGEFIT \(name): \(probe)")
        XCTAssertFalse(sheet.isNull || title.isNull || area.isNull, "\(name): probe incomplete: \(probe)")
        // Centred in the text area when the paper fits (at a smaller width the sheet fills it from the desk margin).
        XCTAssertLessThan(abs(sheet.midX - area.midX), 1.5, "\(name): the sheet is not centred in the text area: \(probe)")
        XCTAssertTrue(sheet.minX <= title.minX && title.maxX <= sheet.maxX && sheet.minY <= title.minY,
                      "\(name): the title is outside the sheet: \(probe)")
        if !hint.isNull {
            XCTAssertTrue(sheet.minX <= hint.minX && hint.maxX <= sheet.maxX, "\(name): the body hint is outside the sheet: \(probe)")
        }
    }

    /// Header and footer bands at the scale: a tap in the first sheet's bottom margin opens the footer editor over it.
    func testFooterAtScale() {
        open("mixed", word: "underlined", args: ["-NibTextPanel", "sidebar"])
        let sheet = rect("sheet")
        XCTAssertFalse(sheet.isNull, probe)
        let s = scale
        // 1 inch bottom margin on A4: tap 30 pt (unscaled) above the sheet's bottom.
        tap(atWindow: CGPoint(x: sheet.midX, y: sheet.maxY - 30 * s))
        let done = app.element("textdoc.band.done")
        XCTAssertTrue(done.waitForExistence(timeout: 5), "the footer editor did not open: \(probe)")
        settle(1)
        app.typeText("Fit footer")
        settle(1)
        save("footer-at-scale", text: app.element("textdoc.debug").label)
        done.tap()
        settle(1)
        save("footer-at-scale-done")
    }
}
