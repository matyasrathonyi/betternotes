import XCTest

/// The text document editor at iPhone width, checked on the iPad simulator like the phone library and
/// viewer (`PhoneViewerUITests`): `-NibPhoneLayout` takes the iPhone's layout and `-NibNarrowWindow <w>` pins the
/// window to an iPhone's width (375 and 430 pt; landscape, so the window is 834 pt tall). `-NibSimulatedKeyboard`
/// stands in for a phone keyboard. Checks: the tool row fits, the row over the keyboard and the format sheet (Text and
/// Paragraph tabs) work and stay inside the window, columns stack, a wide table scrolls sideways in its block, More,
/// Word Count and the find bar fit, page view stays off, and a narrow iPad window keeps the iPad editor. Screenshots go
/// to `build/phone-shots/text/` in the checkout, turned upright and cropped to the window.
@MainActor
final class PhoneTextUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = PhoneRun.orientation
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testPhoneTextAt375() { walk(width: 375) }
    func testPhoneTextAt430() { walk(width: 430) }
    func testPhoneTablesAt375() { tables(width: 375) }

    /// The sidebar (Outline) on a phone: the window's width over the text, and a heading pick closes it.
    func testPhoneTextSidebarAt375() {
        launch(width: 375, sample: "mixed")
        let window = app.windows.firstMatch.frame
        item("nexus-content").tap()
        settle(1)
        save("375-sidebar")
        let sidebar = item("textdoc.sidebar")
        XCTAssertTrue(sidebar.exists, "the sidebar did not open")
        XCTAssertEqual(sidebar.frame.width, window.width, accuracy: 1, "the sidebar is not the window's width")
        XCTAssertEqual(sidebar.frame.minX, window.minX, accuracy: 1, "the sidebar does not start at the window's edge")
        let row = item("textdoc.outline.0")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "no outline heading")
        row.tap()
        settle(1.2)
        save("375-sidebar-picked")
        XCTAssertFalse(item("textdoc.sidebar").isHittable, "a heading pick left the sidebar over the text")
    }
    func testPhoneTablesAt430() { tables(width: 430) }

    /// Page view stays off at phone width (an A4 sheet is wider than the phone): the pageless column, no sheets.
    func testPageViewOffOnPhoneAt375() {
        launch(width: 375, sample: "mixed", extra: ["-NibTextPageView", "YES"])
        save("375-pageview-off")
        XCTAssertFalse(item("textdoc.sheets").exists, "page view sheets at phone width")
        checkInside("textdoc.text")
    }

    /// A narrow iPad window (Split View) keeps the iPad editor: no row over the keyboard, Aa opens its popover.
    func testNarrowIPadTextUnchangedAt375() throws {
        // An iPad window check: on an iPhone there is no iPad editor to keep (and no narrow window to pin).
        try XCTSkipIf(PhoneRun.isPhone, "checks the iPad editor in a narrow iPad window")
        // Pageless: a 375 pt iPad window is narrower than an A4 sheet (page view there clips the sheet).
        launch(width: 375, sample: "mixed", extra: ["-NibTextPageView", "NO"], phone: false)
        tapText(line: 0.6)
        save("ipad-narrow-375-editing")
        XCTAssertFalse(item("textdoc.phoneRow").exists && item("textdoc.phoneRow").isHittable, "the phone row shows on iPad")
        item("nexus-text").tap()
        settle(1)
        XCTAssertTrue(item("format.style.paragraph").waitForExistence(timeout: 5), "Aa did not open its popover on iPad")
        XCTAssertFalse(item("textdoc.formatSheet.tabs").exists, "the phone format sheet opened on iPad")
    }

    // MARK: The walk

    private func walk(width: Int) {
        let tag = "\(width)"
        launch(width: width, sample: "mixed")
        let window = app.windows.firstMatch.frame
        if !PhoneRun.isPhone { XCTAssertEqual(window.width, CGFloat(width), accuracy: 1, "the window is not \(width) pt wide") }
        save("\(tag)-1-open")

        // The tool row: every button inside the window, none overlapping.
        let tools = ["nexus-content", "nexus-text", "nexus-table", "nexus-image", "nexus-audio", "share", "more"]
        tools.forEach(checkInside)
        checkApart(tools)

        // Editing: the row sits on the keyboard, every button reachable and apart.
        tapText(line: 0.6)
        XCTAssertTrue(item("textdoc.phoneRow").waitForExistence(timeout: 5), "no row over the keyboard")
        let row = item("textdoc.phoneRow").frame
        // On an iPhone the system keyboard shows at its own height.
        let keyboardTop = PhoneRun.isPhone && app.keyboards.firstMatch.exists
            ? app.keyboards.firstMatch.frame.minY : window.maxY - keyboard
        // A simulator with a hardware keyboard connected shows no system keyboard (its element may still exist, off
        // the screen or as a bar under 100 pt): the row then sits at the window's bottom, over the home indicator's
        // strip (up to 50 pt), as on an iPhone with a keyboard attached.
        let shown = PhoneRun.isPhone && app.keyboards.firstMatch.exists && keyboardTop < window.maxY - 100
        if PhoneRun.isPhone && !shown {
            XCTAssertTrue(row.maxY <= window.maxY + 1 && row.maxY >= window.maxY - 50,
                          "the row is not at the bottom (row \(row.maxY), window \(window.maxY), keyboard \(keyboardTop))")
        } else if PhoneRun.isPhone {
            // The system keyboard's suggestion bar (up to 50 pt) is not part of its element's frame.
            XCTAssertTrue(row.maxY <= keyboardTop + 1 && row.maxY >= keyboardTop - 50,
                          "the row is not on the keyboard (row \(row.maxY), keyboard \(keyboardTop))")
        } else {
            XCTAssertEqual(row.maxY, keyboardTop, accuracy: 1, "the row is not on the keyboard")
        }
        XCTAssertEqual(row.width, window.width, accuracy: 1, "the row is not the window's width")
        let rowButtons = ["format", "bold", "italic", "underline", "list", "outdent", "indent", "hideKeyboard"].map { "textdoc.phone.\($0)" }
        rowButtons.forEach(checkReachable)
        checkApart(rowButtons)
        app.typeText(" typed on a phone")
        // Bold flips at the caret (off in a heading, on in body text) and holds for what is typed next.
        let wasBold = item("textdoc.phone.bold").isSelected
        item("textdoc.phone.bold").tap()
        settle(0.5)
        XCTAssertNotEqual(item("textdoc.phone.bold").isSelected, wasBold, "Bold did not change at the caret")
        app.typeText(" bold")
        settle(0.8)
        save("\(tag)-2-row")

        // The format sheet: Text tab, size up by one.
        item("textdoc.phone.format").tap()
        XCTAssertTrue(item("textdoc.formatSheet.tabs").waitForExistence(timeout: 5), "the format sheet did not open")
        settle(1)
        save("\(tag)-3-sheet-text")
        if PhoneRun.isPhone && PhoneRun.isLandscape {
            // Held landscape, the rows go two to a row: Size shows without scrolling the sheet.
            let screen = app.windows.firstMatch.frame
            XCTAssertTrue(screen.contains(item("textdoc.size.up").frame),
                          "Size is below the fold at \(item("textdoc.size.up").frame) in \(screen)")
        }
        for id in ["textdoc.style", "textdoc.bold", "textdoc.italic", "textdoc.underline", "textdoc.strikethrough", "textdoc.color",
                   "textdoc.font", "textdoc.size.down", "textdoc.size", "textdoc.size.up"] { checkReachable(id) }
        XCTAssertNotEqual(item("textdoc.bold").isSelected, wasBold, "the typed text did not keep the Bold change")
        let size = Int(item("textdoc.size").value as? String ?? "") ?? 0
        item("textdoc.size.up").tap()
        settle(0.6)
        XCTAssertEqual(Int(item("textdoc.size").value as? String ?? "") ?? 0, size + 1, "Size up did not take")

        // Paragraph tab: centre, then a numbered list.
        app.buttons["Paragraph"].firstMatch.tap()
        settle(0.6)
        for id in ["textdoc.align.left", "textdoc.align.center", "textdoc.align.right", "textdoc.align.justified", "textdoc.spacing",
                   "textdoc.indent.decrease", "textdoc.indent.increase", "textdoc.list.bullet", "textdoc.list.number",
                   "textdoc.columns"] { checkReachable(id) }
        item("textdoc.align.center").tap()
        settle(0.6)
        XCTAssertTrue(item("textdoc.align.center").isSelected, "Centre did not take")
        save("\(tag)-4-sheet-paragraph")
        item("textdoc.formatSheet.close").tap()
        settle(1.2)
        XCTAssertFalse(item("textdoc.formatSheet.tabs").exists, "the sheet did not close")
        XCTAssertTrue(item("textdoc.phoneRow").exists && item("textdoc.phoneRow").isHittable, "the keyboard row did not come back")
        save("\(tag)-5-after-sheet")

        // The tool row's Aa opens the same sheet; it stays put once open (its top at 0.6 s and 1.2 s).
        item("nexus-text").tap()
        XCTAssertTrue(item("textdoc.formatSheet.tabs").waitForExistence(timeout: 5), "Aa did not open the format sheet")
        settle(0.6)
        let early = item("textdoc.formatSheet.tabs").frame.minY
        settle(0.6)
        XCTAssertEqual(item("textdoc.formatSheet.tabs").frame.minY, early, accuracy: 1, "the sheet still moved after 0.6 s")
        item("textdoc.formatSheet.close").tap()
        settle(1.2)

        // Columns stack: each box the column's width, one under the other.
        scroll(to: "textdoc.column.1")
        save("\(tag)-6-columns")
        let c0 = item("textdoc.column.0").frame, c1 = item("textdoc.column.1").frame
        XCTAssertGreaterThan(c1.minY, c0.maxY - 1, "the columns are side by side")
        // The window's width: on an iPhone `width` names the run, the phone's own width is the window (402 pt on an
        // iPhone 18 Pro, where a 430 run expected a column over 350 pt).
        XCTAssertGreaterThan(c0.width, window.width - 80, "a stacked column is not the text's width")
        checkInside("textdoc.column.0")
        checkInside("textdoc.column.1")

        // Word Count from More.
        item("textdoc.phone.hideKeyboard").tap()
        settle(0.8)
        item("more").tap()
        XCTAssertTrue(item("textdoc.more.wordCount").waitForExistence(timeout: 5), "More did not open")
        settle(0.6)
        save("\(tag)-7-more")
        checkInside("textdoc.more.find")
        item("textdoc.more.wordCount").tap()
        settle(1)
        save("\(tag)-8-wordcount")
        checkInside("textdoc.wordCount")

        // Find from More: the find bar inside the window.
        item("more").tap()
        settle(1)
        if !item("textdoc.more.find").exists { item("more").tap(); settle(1) }
        XCTAssertTrue(item("textdoc.more.find").waitForExistence(timeout: 5), "More did not open again")
        item("textdoc.more.find").tap()
        settle(1.5)
        app.typeText("bullet")
        settle(1)
        save("\(tag)-9-find")
        // The system find bar: open with the search typed, the row over the keyboard gone. Its width is the keyboard
        // window's, which `-NibNarrowWindow` does not narrow (the iPad's full width here; an iPhone's own find bar on a
        // phone), so its frame is not checked.
        let field = app.descendants(matching: .any).matching(NSPredicate(format: "value == 'bullet'")).firstMatch
        XCTAssertTrue(field.exists, "no find field with the search")
        XCTAssertFalse(item("textdoc.phoneRow").exists && item("textdoc.phoneRow").isHittable, "the row stayed over the find bar")
    }

    /// The tables sample: cells wrap; a table with more columns than fit scrolls sideways inside its block.
    private func tables(width: Int) {
        launch(width: width, sample: "tables")
        let window = app.windows.firstMatch.frame
        save("\(width)-tables-1")
        // The four-column table: its fourth column.
        scroll(to: "textdoc.table.cell.0.3")
        save("\(width)-tables-2-wide")
        let fourth = item("textdoc.table.cell.0.3")
        XCTAssertTrue(fourth.exists, "no four-column table")
        let first = item("textdoc.table.cell.0.0").frame
        XCTAssertGreaterThanOrEqual(first.width, 89, "a column is narrower than 90 pt")
        // The table: the column (24 pt sides) less 4; on an iPhone the window is the phone's own width.
        let needs = 4 * 90.0 > (PhoneRun.isPhone ? Double(window.width) : Double(width)) - 52
        if needs {
            // A phone a little narrower than the table: past the column's 24 pt margin is enough.
            XCTAssertGreaterThan(fourth.frame.maxX, window.maxX - (PhoneRun.isPhone ? 24 : 0),
                                 "the wide table was squeezed into the column")
            let probe = fourth.frame
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let y = probe.midY
            origin.withOffset(CGVector(dx: window.maxX - 40, dy: y))
                .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: window.minX + 60, dy: y)),
                       withVelocity: 400, thenHoldForDuration: 0.2)
            settle(1)
            save("\(width)-tables-3-scrolled")
            XCTAssertLessThanOrEqual(item("textdoc.table.cell.0.3").frame.maxX, window.maxX + 0.5, "the table did not scroll sideways")
        } else {
            checkInside("textdoc.table.cell.0.3")
        }
        let fit = app.descendants(matching: .any).matching(identifier: "textdoc.table.fit")
        for i in 0..<fit.count where fit.element(boundBy: i).exists {
            XCTAssertEqual(fit.element(boundBy: i).label, "fits", "a cell is taller than its row")
        }
    }

    // MARK: Helpers

    private func launch(width: Int, sample: String, extra: [String] = [], phone: Bool = true) {
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "phonetext-\(UUID().uuidString)",
                               "-NibAppearance", "light", "-libraryViewMode", "grid",
                               "-librarySort", "modified", "-AppleLocale", "en_US", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
                               "-NibCoaches", "off", "-NibNarrowWindow", "\(width)", "-NibNoInkInput", "YES",
                               "-NibAnyInput", "-NibNewTextDoc", "Phone text", "-NibTextSample", sample,
                               "-NibSimulatedKeyboard", "\(Int(keyboard))"]
            // The format row before the typing row (`-NibPhoneTypingRow NO`, the way back since the typing row became the
            // default); PhoneTypingRowUITests checks the default.
            + (phone ? ["-NibPhoneLayout", "-NibPhoneTypingRow", "NO"] : []) + extra
        app.launchArguments = PhoneRun.arguments(app.launchArguments)
        app.launch()
        XCTAssertTrue(item("textdoc.text").waitForExistence(timeout: 30), "the text document did not open")
        settle(2)
    }

    private let keyboard: CGFloat = 291

    private func item(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    /// Scrolls the text up until `id` is in the upper half of the window (short drags, no momentum).
    private func scroll(to id: String) {
        let window = app.windows.firstMatch.frame
        let origin = app.coordinate(withNormalizedOffset: .zero)
        for _ in 0..<60 {
            let e = item(id)
            if e.exists, e.frame.minY > window.minY + 90, e.frame.minY < window.minY + 420 { break }
            let up = !(e.exists && e.frame.minY <= window.minY + 90)
            let a = CGVector(dx: window.minX + 14, dy: window.minY + (up ? 480 : 200))
            let b = CGVector(dx: window.minX + 14, dy: window.minY + (up ? 200 : 480))
            origin.withOffset(a).press(forDuration: 0.05, thenDragTo: origin.withOffset(b), withVelocity: 250, thenHoldForDuration: 0.3)
        }
        settle(1)
    }

    /// A tap in the text at `line` of the visible text's height (from the top of the text area).
    private func tapText(line: CGFloat) {
        let text = item("textdoc.text").frame
        let window = app.windows.firstMatch.frame
        let y = text.minY + (window.maxY - keyboard - text.minY) * line
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: text.midX, dy: y)).tap()
        settle(1)
    }

    /// Inside the window.
    private func checkInside(_ id: String) {
        let e = item(id)
        let window = app.windows.firstMatch.frame
        XCTAssertTrue(e.exists, "\(id) is missing")
        guard e.exists else { return }
        let f = e.frame
        XCTAssertTrue(f.minX >= window.minX - 0.5 && f.maxX <= window.maxX + 0.5 && f.minY >= window.minY - 0.5
                      && f.maxY <= window.maxY + 0.5, "\(id) at \(f) is outside the \(window) window")
    }

    /// Inside the window and hittable.
    private func checkReachable(_ id: String) {
        checkInside(id)
        let e = item(id)
        if e.exists { XCTAssertTrue(e.isHittable, "\(id) is not hittable") }
    }

    /// No two of these overlap.
    private func checkApart(_ ids: [String]) {
        let frames = ids.map { (id: $0, frame: item($0).frame) }
        for i in frames.indices {
            for j in frames.indices where j > i {
                let overlap = frames[i].frame.intersection(frames[j].frame)
                XCTAssertTrue(overlap.isNull || overlap.width < 0.5 || overlap.height < 0.5,
                              "\(frames[i].id) and \(frames[j].id) overlap")
            }
        }
    }

    /// A tap on the tab row's blank right end: closes a popover without touching the text.
    private func tapTop() {
        let window = app.windows.firstMatch.frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: window.maxX - 30, dy: window.minY + 10)).tap()
        settle(0.8)
    }

    /// The screen turned upright and cropped to the narrow window (the simulator stores landscape shots turned).
    private func save(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: shot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        if PhoneRun.save(shot, name: "text-\(name)") { return }
        let dir = NibRepo.root.appending(path: "build/phone-shots/text", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = Self.upright(shot.image, window: app.windows.firstMatch.frame) ?? shot.pngRepresentation
        try? data.write(to: dir.appending(path: "\(name).png"))
    }

    private static func upright(_ image: UIImage, window: CGRect) -> Data? {
        guard let cg = image.cgImage else { return nil }
        let scale = CGFloat(cg.width) / 834
        let crop = CGRect(x: 0, y: 0, width: CGFloat(cg.width), height: window.width * scale)
        guard cg.width < cg.height, let part = cg.cropping(to: crop) else { return image.pngData() }
        let size = CGSize(width: part.height, height: part.width)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).pngData { ctx in
            let c = ctx.cgContext
            c.translateBy(x: 0, y: size.height)
            c.scaleBy(x: 1, y: -1)
            c.translateBy(x: size.width, y: 0)
            c.rotate(by: .pi / 2)
            c.draw(part, in: CGRect(x: 0, y: 0, width: part.width, height: part.height))
        }
    }
}
