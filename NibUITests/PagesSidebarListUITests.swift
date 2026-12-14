import XCTest

/// The editor's Pages sidebar as a list.
/// One column of rows (thumbnail, title, "Page n", bookmark toggle,
/// `...`), a header with the title leading, a filter and `...` in a glass capsule and a violet Done, text
/// segments, and an Add Page capsule in a bottom bar on the Record button's anchor. Every function the grid
/// had still works: go to a page, drag to reorder, filter, bookmark, page menu, Select Pages, the tabs.
/// Landscape, seed "showcase", "Biology" (4 pages; outline Cells, Organelles, Genetics; pages 1 and 3
/// bookmarked). Screenshots go to `$NIB_SHOTS_DIR` when set.
@MainActor
final class PagesSidebarListUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    private func launch(_ appearance: String = "light") {
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "pageslist-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                               "-NibAppearance", appearance, "-libraryViewMode", "grid", "-librarySort", "modified",
                               "-AppleLocale", "en_US", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
                               "-editorPreferences", "<7b7d>", "-NibCoaches", "off", "-NibTestHooks", "-NibPencilOnly",
                               "-NibOpenNotebook", "Biology", "-NibSceneSteps", "tap:tool.writing;key:pen"]
        app.launch()
        XCTAssertTrue(app.buttons["tool.writing"].waitForExistence(timeout: 30), "editor did not open")
        settle(1.5)
    }

    private func openSidebar() {
        app.element("editor.sidebar").tap()
        XCTAssertTrue(app.element("sidebar.page.0").waitForExistence(timeout: 8), "the sidebar shows no rows")
        settle(0.8)
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func shot(_ name: String) {
        let s = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: s)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOTS_DIR"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? s.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }

    private var status: String {
        let refresh = app.element("debug.refresh")
        if refresh.exists { refresh.tap() }
        return app.element("debug.status").value as? String ?? ""
    }

    private func waitForStatus(_ fragment: String, _ message: String = "", timeout: TimeInterval = 8) {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if status.contains(fragment) { return }
            settle(0.25)
        }
        XCTFail("\(message) expected \(fragment), status is \(status)")
    }

    private func waitUntil(_ timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            settle(0.2)
        }
        return condition()
    }

    private func tapMenu(_ label: String) {
        let item = app.menuItems[label].exists ? app.menuItems[label] : app.buttons[label].firstMatch
        if item.waitForExistence(timeout: 4) { item.tap() } else { XCTFail("no menu item \(label)") }
        settle(0.6)
    }

    private func text(_ id: String, _ label: String) -> XCUIElement {
        app.element(id).staticTexts[label]
    }

    // MARK: Layout, header, segments, Add Page

    /// Rows in one column with title and "Page n"; the header's title, filter, `...` and Done; text segments;
    /// Add Page on the Record anchor; the last row scrolls fully above the bar. Fails on main: the grid puts
    /// page 2 beside page 1, the close button is an X labelled "Close Sidebar" and there is no title element.
    func testListHeaderSegmentsAndAddBar() {
        launch()
        openSidebar()
        let window = app.windows.firstMatch.frame
        let rows = (0..<4).map { app.element("sidebar.page.\($0)") }
        let r0 = rows[0].frame, r1 = rows[1].frame
        XCTAssertEqual(r1.minX, r0.minX, accuracy: 0.5, "rows are not in one column")
        XCTAssertGreaterThanOrEqual(r1.minY, r0.maxY - 0.5, "row 2 is not under row 1")
        XCTAssertEqual(r0.width, 375, accuracy: 1, "a row is not as wide as the panel")
        XCTAssertTrue(text("sidebar.page.0", "Cells").exists, "row 1 has no outline title")
        XCTAssertTrue(text("sidebar.page.0", "Page 1").exists, "row 1 has no Page 1")
        XCTAssertTrue(text("sidebar.page.1", "Organelles").exists)
        XCTAssertTrue(text("sidebar.page.3", "Untitled").exists, "a page without an outline title is not Untitled")
        XCTAssertTrue(text("sidebar.page.3", "Page 4").exists)
        // The trailing bookmark and `...` sit inside the row, the bookmark before the menu.
        let mark = app.element("sidebar.bookmark.0").frame, menu = app.element("sidebar.pageMenu.0").frame
        XCTAssertLessThan(mark.maxX, menu.minX + 0.5)
        XCTAssertLessThanOrEqual(menu.maxX, r0.maxX)

        let title = app.element("sidebar.title")
        XCTAssertTrue(title.exists, "the header has no title")
        XCTAssertEqual(title.label, "Pages")
        let done = app.element("sidebar.close"), more = app.element("sidebar.more"), filter = app.element("sidebar.filter")
        XCTAssertEqual(done.label, "Done", "the header's close is not Done")
        XCTAssertLessThan(title.frame.maxX, filter.frame.minX, "the title does not lead")
        XCTAssertLessThan(filter.frame.maxX, more.frame.minX + 0.5, "filter is not before ...")
        XCTAssertLessThan(more.frame.maxX, done.frame.minX, "... is not before Done")
        XCTAssertEqual(done.frame.midY, more.frame.midY, accuracy: 1)
        XCTAssertLessThanOrEqual(done.frame.maxX, r0.maxX - 8, "Done touches the panel edge")

        let tabs = app.element("sidebar.tabs")
        for name in ["Pages", "Outline", "Audio"] {
            XCTAssertTrue(tabs.buttons[name].exists, "no \(name) segment")
        }
        XCTAssertFalse(app.buttons["All Pages"].exists, "the All Pages chip is back")

        let add = app.element("sidebar.newPage")
        XCTAssertTrue(add.exists, "no Add Page")
        XCTAssertEqual(add.label, "Add Page")
        XCTAssertEqual(window.maxY - add.frame.maxY, 41.5, accuracy: 1, "Add Page is off the Record anchor")
        XCTAssertEqual(add.frame.midX, r0.midX, accuracy: 1, "Add Page is not centred in the panel")
        shot("pageslist-light")

        // The last row scrolls fully above the bar (16 pt over the capsule is the bar's top).
        app.element("sidebar.pages").swipeUp()
        app.element("sidebar.pages").swipeUp()
        settle(1)
        let last = rows[3].frame
        XCTAssertLessThanOrEqual(last.maxY, add.frame.minY - 16 + 0.5, "the last row hides under the Add Page bar")
        shot("pageslist-light-scrolled")
    }

    func testDarkLooksAndCurrentRing() {
        launch("dark")
        openSidebar()
        let current = app.element("sidebar.page.0")
        XCTAssertEqual(current.value as? String, "current")
        shot("pageslist-dark")
    }

    // MARK: Functions

    /// A tap on a row shows that page; the ring moves to it.
    func testRowSelectsPage() {
        launch()
        openSidebar()
        waitForStatus("page=0;")
        app.element("sidebar.page.2").tap()
        waitForStatus("page=2;", "the row did not show its page")
        XCTAssertTrue(waitUntil { (app.element("sidebar.page.2").value as? String) == "current" }, "the ring did not move")
        XCTAssertNotEqual(app.element("sidebar.page.0").value as? String, "current")
    }

    /// Drag row 1 down past row 3: Cells leaves the top, the other pages keep their order before it.
    func testDragReordersRows() {
        launch()
        openSidebar()
        let first = app.element("sidebar.page.0")
        XCTAssertTrue(first.label.contains("Cells"))
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let from = first.frame, to = app.element("sidebar.page.2").frame
        let labels = { (0..<4).map { self.app.element("sidebar.page.\($0)").label } }
        // A synthesized long press does not always lift the row in time; one more try if the first did not.
        for _ in 0..<2 where labels()[0].contains("Cells") {
            origin.withOffset(CGVector(dx: from.minX + 70, dy: from.midY))
                .press(forDuration: 1.0, thenDragTo: origin.withOffset(CGVector(dx: to.minX + 70, dy: to.maxY - 20)),
                       withVelocity: .slow, thenHoldForDuration: 0.6)
            settle(1.5)
        }
        XCTAssertTrue(waitUntil { !labels()[0].contains("Cells") }, "the drag did not move Cells: \(labels())")
        let l = labels()
        XCTAssertTrue(l[0].contains("Organelles"), "order after the drag: \(l)")
        XCTAssertTrue(l[1].contains("Genetics"), "order after the drag: \(l)")
        XCTAssertTrue(l[2].contains("Cells") || l[3].contains("Cells"), "order after the drag: \(l)")
        shot("pageslist-after-drag")
    }

    /// The row's bookmark toggles in one tap and shows its state; Bookmarks Only lists only bookmarked rows,
    /// All Pages all of them; with no bookmarks the filtered list shows a short line.
    func testBookmarkToggleAndFilter() {
        launch()
        openSidebar()
        let b1 = app.element("sidebar.bookmark.1")
        XCTAssertEqual(b1.value as? String, "not bookmarked")
        XCTAssertFalse(b1.isSelected)
        XCTAssertEqual(app.element("sidebar.bookmark.0").value as? String, "bookmarked")
        XCTAssertTrue(app.element("sidebar.bookmark.0").isSelected)
        b1.tap()
        XCTAssertTrue(waitUntil { (b1.value as? String) == "bookmarked" }, "the bookmark did not turn on")
        XCTAssertTrue(b1.isSelected)
        XCTAssertTrue(app.element("sidebar.page.1").label.hasSuffix("Bookmarked"))
        b1.tap()
        XCTAssertTrue(waitUntil { (b1.value as? String) == "not bookmarked" }, "the bookmark did not turn off")

        let filter = app.element("sidebar.filter")
        filter.tap()
        tapMenu("Bookmarks Only")
        XCTAssertEqual(filter.value as? String, "Bookmarks Only")
        XCTAssertTrue(app.element("sidebar.page.0").exists)
        XCTAssertTrue(app.element("sidebar.page.2").exists)
        XCTAssertFalse(app.element("sidebar.page.1").exists, "an unbookmarked page shows under Bookmarks Only")
        XCTAssertFalse(app.element("sidebar.page.3").exists, "an unbookmarked page shows under Bookmarks Only")
        XCTAssertFalse(app.element("sidebar.newPage").isHittable, "Add Page shows in the filtered list")
        shot("pageslist-bookmarks-only")

        // Unbookmark both from their rows: the list empties and says so.
        app.element("sidebar.bookmark.2").tap()
        settle(0.6)
        app.element("sidebar.bookmark.0").tap()
        let placeholder = app.element("sidebar.placeholder")
        XCTAssertTrue(waitUntil { placeholder.exists && placeholder.label == "No bookmarked pages" }, "no empty line")
        shot("pageslist-bookmarks-empty")

        filter.tap()
        tapMenu("All Pages")
        XCTAssertEqual(filter.value as? String, "All Pages")
        for i in 0..<4 { XCTAssertTrue(app.element("sidebar.page.\(i)").exists, "row \(i + 1) is missing in All Pages") }
        XCTAssertTrue(app.element("sidebar.newPage").isHittable)
    }

    /// `...` opens the page options with their items.
    func testRowMenuOpensPageOptions() {
        launch()
        openSidebar()
        app.element("sidebar.pageMenu.1").tap()
        for id in ["addBefore", "addAfter", "copy", "duplicate", "rotate", "moveTo", "export", "clear", "trash"] {
            XCTAssertTrue(app.element("pageMenu.\(id)").waitForExistence(timeout: 4), "the page menu has no \(id)")
        }
        shot("pageslist-page-menu")
        app.element("pageMenu.duplicate").tap()
        waitForStatus("pages=5;", "Duplicate from the row menu did not add a page")
    }

    /// Done closes the sidebar, as the X did.
    func testDoneCloses() {
        launch()
        openSidebar()
        app.element("sidebar.close").tap()
        settle(1)
        XCTAssertFalse(app.element("sidebar.page.0").isHittable, "Done did not close the sidebar")
        XCTAssertFalse(app.element("editor.sidebar").isSelected)
    }

    /// The text segments switch tabs; the header follows (filter only on Pages) and Add Page gives way to
    /// Record, on the same anchor.
    func testSegmentsSwitchTabs() {
        launch()
        openSidebar()
        let tabs = app.element("sidebar.tabs")
        let add = app.element("sidebar.newPage").frame
        let more = app.element("sidebar.more").frame, done = app.element("sidebar.close").frame
        tabs.buttons["Outline"].tap()
        settle(0.8)
        XCTAssertTrue(app.element("outline.row.0").waitForExistence(timeout: 4), "Outline shows no rows")
        XCTAssertEqual(app.element("sidebar.title").label, "Outline")
        XCTAssertFalse(app.element("sidebar.filter").isHittable, "the filter shows on Outline")
        XCTAssertFalse(app.element("sidebar.newPage").isHittable, "Add Page shows on Outline")
        XCTAssertEqual(app.element("sidebar.more").frame, more, "... moved on Outline")
        XCTAssertEqual(app.element("sidebar.close").frame, done, "Done moved on Outline")
        shot("pageslist-outline")
        tabs.buttons["Audio"].tap()
        settle(0.8)
        let record = app.element("sidebar.audio.record")
        XCTAssertTrue(record.waitForExistence(timeout: 4), "Audio has no Record")
        XCTAssertEqual(app.element("sidebar.title").label, "Audio")
        XCTAssertEqual(record.frame.maxY, add.maxY, accuracy: 0.5, "Record and Add Page are not on one anchor")
        XCTAssertEqual(record.frame.height, add.height, accuracy: 0.5)
        XCTAssertFalse(app.element("sidebar.newPage").isHittable, "Add Page shows on Audio")
        shot("pageslist-audio")
        tabs.buttons["Pages"].tap()
        settle(0.8)
        XCTAssertEqual(app.element("sidebar.title").label, "Pages")
        XCTAssertTrue(app.element("sidebar.page.0").isHittable)
        XCTAssertTrue(app.element("sidebar.filter").isHittable)
    }

    /// Add Page adds a page at the end.
    func testAddPageAddsAtEnd() {
        launch()
        openSidebar()
        waitForStatus("pages=4;")
        app.element("sidebar.newPage").tap()
        waitForStatus("pages=5;", "Add Page did not add a page")
        waitForStatus("page=4;", "the new page is not the last one")
        XCTAssertTrue(app.element("sidebar.page.4").waitForExistence(timeout: 4), "no row for the new page")
    }

    /// Select Pages from `...`: two rows chosen, the count in the header, an action enabled, Done back.
    func testSelectPagesMultiSelect() {
        launch()
        openSidebar()
        app.element("sidebar.more").tap()
        tapMenu("Select Pages")
        XCTAssertTrue(app.element("sidebar.selectAll").waitForExistence(timeout: 4), "Select Pages did not start")
        XCTAssertFalse(app.element("sidebar.newPage").isHittable, "Add Page shows while selecting")
        XCTAssertFalse(app.element("sidebar.bookmark.0").isHittable, "the bookmark shows while selecting")
        XCTAssertFalse(app.element("sidebar.select.copy").isEnabled)
        app.element("sidebar.page.0").tap()
        app.element("sidebar.page.2").tap()
        settle(0.5)
        XCTAssertTrue(app.staticTexts["2 Selected"].exists, "the header does not count two pages")
        XCTAssertEqual(app.element("sidebar.page.2").value as? String, "selected")
        XCTAssertTrue(app.element("sidebar.select.copy").isEnabled)
        XCTAssertTrue(app.element("sidebar.select.rotate").isEnabled)
        shot("pageslist-select")
        app.element("sidebar.selectDone").tap()
        settle(0.6)
        XCTAssertTrue(app.element("sidebar.newPage").isHittable, "Add Page did not come back")
        XCTAssertTrue(app.element("sidebar.close").isHittable)
        XCTAssertEqual(app.element("sidebar.title").label, "Pages")
    }

    // MARK: Stable bar

    /// Opening the sidebar moves or resizes no control in the tab row and the tool row.
    func testBarStaysWhenSidebarOpens() {
        launch()
        let before = chromeFrames()
        openSidebar()
        let after = chromeFrames()
        XCTAssertFalse(before.isEmpty)
        for (id, a) in before.sorted(by: { $0.key < $1.key }) {
            guard let b = after[id] else { XCTFail("\(id) is gone with the sidebar open"); continue }
            let d = max(abs(a.minX - b.minX), abs(a.minY - b.minY), abs(a.width - b.width), abs(a.height - b.height))
            XCTAssertLessThanOrEqual(d, 0.5, "\(id) moved when the sidebar opened: \(a) -> \(b)")
        }
    }

    /// Identified elements whose centre lies above the tool row's bottom edge (status bar excluded).
    private func chromeFrames() -> [String: CGRect] {
        guard let root = try? app.snapshot() else { XCTFail("no snapshot"); return [:] }
        let bottom = app.buttons["tool.writing"].frame.maxY + 6
        var out: [String: CGRect] = [:]
        func go(_ s: XCUIElementSnapshot) {
            let id = s.identifier
            if !id.isEmpty, !id.hasPrefix("debug."), !id.hasPrefix("sidebar"), s.frame.width > 0, s.frame.height > 0,
               s.frame.midY < bottom, s.frame.midY > 20, out[id] == nil {
                out[id] = s.frame
            }
            s.children.forEach(go)
        }
        go(root)
        return out
    }
}
