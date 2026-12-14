import XCTest

/// The editor's Share button opens a system pull-down menu; More opens Nib's own
/// panel (More redesign). Every item is tapped at least once and shows what its old row did;
/// opening them moves no control in the tab row or tool row. Sample library, "Biology", landscape, throwaway
/// library.
@MainActor
final class ShareAndMoreMenusUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "menus-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                               "-NibAppearance", "light", "-libraryViewMode", "grid", "-librarySort", "modified",
                               "-AppleLocale", "en_US", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
                               "-editorPreferences", "<7b7d>", "-NibCoaches", "off", "-NibTestHooks",
                               "-NibOpenNotebook", "Biology", "-NibSceneSteps", "tap:tool.writing;key:pen"]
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

    private var status: String {
        let refresh = app.element("debug.refresh")
        if refresh.exists { refresh.tap() }
        return (app.element("debug.status").value as? String) ?? ""
    }

    private func value(_ key: String) -> String {
        let s = ";" + status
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

    /// A menu item by its stable identifier.
    private func item(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func open(_ button: String, first: String) {
        app.element(button).tap()
        XCTAssertTrue(item(first).waitForExistence(timeout: 5), "\(button) did not open its menu (\(first))")
        settle(0.4)
    }

    /// Taps a menu item; a submenu row opens its submenu.
    private func tap(_ id: String) {
        let e = item(id)
        XCTAssertTrue(e.waitForExistence(timeout: 5), "no menu item \(id)")
        e.tap()
        settle(0.5)
    }

    /// Closes an open menu with a tap on the grey surround left of the page (not on the canvas). On some
    /// simulators a software keyboard comes up while the Share menu is open (seen on two Macs,
    /// with the editor as first responder and a hardware keyboard connected); the tap then goes above the
    /// keyboard, still in the surround, instead of onto a key.
    private func dismissMenu(_ marker: String) {
        let window = app.windows.firstMatch
        var dy: CGFloat = 0.7
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists, window.frame.height > 0 {
            dy = min(dy, (keyboard.frame.minY - 60) / window.frame.height)
        }
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: dy)).tap()
        XCTAssertTrue(item(marker).waitForNonExistence(timeout: 4), "the menu did not close")
        settle(0.3)
    }

    /// Some element shows `text` (menu subtitles are part of their item's label, not static texts).
    private func shows(_ text: String) -> Bool {
        app.staticTexts[text].exists
            || app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch.exists
    }

    private func isChecked(_ id: String) -> Bool {
        item(id).isSelected
    }

    /// A More panel switch row: its value is "1" when on.
    private func isOn(_ id: String) -> Bool {
        (item(id).value as? String) == "1"
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["NIB_SHOTS_DIR"] {
            try? XCUIScreen.main.screenshot().pngRepresentation
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }

    // MARK: Share

    /// Send a Copy: This Page and Whole Notebook open the Export sheet with their titles; Print > This
    /// Page and Whole Notebook bring up the system print UI.
    func testShareSendACopyAndPrint() {
        launch()
        open("editor.share", first: "share.thisPage")
        XCTAssertTrue(app.staticTexts["Send a Copy"].exists, "no Send a Copy section title")
        XCTAssertFalse(app.element("panel.exportPage").exists, "the old Share panel opened")
        shot("reskin2-share-menu")
        tap("share.thisPage")
        XCTAssertTrue(app.element("export.sheet").waitForExistence(timeout: 5), "This Page did not open the Export sheet")
        XCTAssertTrue(app.staticTexts["Send This Page"].exists, "the Export sheet is not titled Send This Page")
        app.element("export.close").tap()
        XCTAssertTrue(app.element("export.sheet").waitForNonExistence(timeout: 5))

        open("editor.share", first: "share.wholeNotebook")
        tap("share.wholeNotebook")
        XCTAssertTrue(app.element("export.sheet").waitForExistence(timeout: 5), "Whole Notebook did not open the Export sheet")
        XCTAssertTrue(app.staticTexts["Send Whole Notebook"].exists, "the Export sheet is not titled Send Whole Notebook")
        app.element("export.close").tap()
        XCTAssertTrue(app.element("export.sheet").waitForNonExistence(timeout: 5))

        for id in ["share.print.page", "share.print.all"] {
            open("editor.share", first: "share.print")
            tap("share.print")
            tap(id)
            XCTAssertTrue(printUIShows(), "\(id) did not bring up the print UI")
            shot("reskin2-\(id)")
            closePrintUI()
        }
    }

    /// The system print options (a popover from Share on iPad).
    private func printUIShows() -> Bool {
        let end = Date().addingTimeInterval(10)
        while Date() < end {
            if app.navigationBars["Print Options"].exists || app.staticTexts["Print Options"].exists
                || app.staticTexts["Printer"].exists || app.buttons["Printer"].exists { return true }
            settle(0.3)
        }
        return false
    }

    private func closePrintUI() {
        let cancel = app.navigationBars.buttons["Cancel"].firstMatch
        if cancel.exists { cancel.tap() } else {
            app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.7)).tap()
        }
        settle(1)
        if app.staticTexts["Printer"].exists {
            app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.7)).tap()
            settle(1)
        }
    }

    /// Present on a Display: three modes with subtitles, one checked; a pick moves the checkmark and the
    /// row's subtitle, and survives reopening.
    func testPresentOnADisplayModes() {
        launch()
        let modes = ["present.mirrorEntireScreen", "present.mirrorPresenterPage", "present.mirrorFullPage"]
        open("editor.share", first: "share.present")
        tap("share.present")
        XCTAssertTrue(item(modes[0]).waitForExistence(timeout: 5), "the Present submenu did not open")
        for subtitle in ["Everything, tools too", "Your page and zoom, no tools", "The whole page, no tools or zoom"] {
            XCTAssertTrue(shows(subtitle), "no subtitle \(subtitle)")
        }
        XCTAssertEqual(modes.filter(isChecked).count, 1, "not exactly one mode checked")
        shot("reskin2-present-submenu")
        // Every mode once, the checkmark following; then back to Your View (the default).
        for (id, title) in zip(modes + [modes[1]], ["Whole Screen", "Your View", "Full Page", "Your View"]) {
            if !item(id).exists {
                open("editor.share", first: "share.present")
                tap("share.present")
            }
            tap(id)
            XCTAssertTrue(item(id).waitForNonExistence(timeout: 4), "the menu stayed open after \(id)")
            open("editor.share", first: "share.present")
            XCTAssertTrue(shows(title), "the Present row does not show \(title)")
            tap("share.present")
            XCTAssertTrue(item(id).waitForExistence(timeout: 5))
            XCTAssertTrue(isChecked(id), "\(id) is not checked after it was picked")
            XCTAssertEqual(modes.filter(isChecked).count, 1, "more than one mode checked")
            dismissMenu(id)
        }
    }

    /// The DEBUG round trip item appears after a Nib Ink export and puts the ink back on the page.
    func testShareImportLastNibInkDebugItem() {
        let dir = NSTemporaryDirectory() + "menus-export-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        launch(["-NibExportDirectory", dir])
        open("editor.share", first: "share.thisPage")
        XCTAssertFalse(item("share.importNibInk").exists, "the debug item shows before any Nib Ink export")
        tap("share.thisPage")
        XCTAssertTrue(app.element("export.sheet").waitForExistence(timeout: 5))
        app.element("export.format.Nib Ink").tap()
        app.element("export.confirm").tap()
        XCTAssertTrue(app.element("export.sheet").waitForNonExistence(timeout: 20), "the Nib Ink export did not finish")
        open("editor.share", first: "share.thisPage")
        tap("share.importNibInk")
        waitFor("inkrt", { $0 != "-" && !$0.isEmpty }, "the round trip did not run")
    }

    // MARK: More: page

    /// Bookmark (a toggle tile, on/off, no checkmark), Copy Page then Paste Page, Rotate (all three),
    /// Change Template, Go to Page, Add to Outline.
    func testMorePageSection() {
        launch()
        let pages = Int(value("pages")) ?? 0
        XCTAssertGreaterThan(pages, 1)
        open("editor.more", first: "more.bookmark")
        XCTAssertTrue(app.staticTexts["Page 1 of \(pages)"].exists, "no Page n of m section title")
        XCTAssertFalse(app.element("panel.goToPage").exists, "the old More panel opened")
        XCTAssertTrue(item("more.pastePage").exists, "Paste Page is missing (it must stay in place, dimmed)")
        XCTAssertFalse(item("more.pastePage").isEnabled, "Paste Page is available with an empty page clipboard")
        shot("reskin2-more-menu")

        // Bookmark: the page ribbon and the tile follow, with the panel open; never a checkmark.
        let ribbon = app.element("page.bookmark.0")
        let wasOn = (ribbon.value as? String) == "bookmarked"
        XCTAssertEqual(item("more.bookmark").value as? String, wasOn ? "on" : "off")
        XCTAssertFalse(isChecked("more.bookmark"), "Bookmark shows a checkmark")
        tap("more.bookmark")
        settle(0.5)
        XCTAssertEqual((ribbon.value as? String) == "bookmarked", !wasOn, "Bookmark did not toggle the page")
        XCTAssertEqual(item("more.bookmark").value as? String, wasOn ? "off" : "on", "the tile did not follow")
        XCTAssertFalse(isChecked("more.bookmark"), "Bookmark shows a checkmark")
        XCTAssertTrue(item("more.bookmark").label.hasPrefix("Bookmark"), "the tile's name is not Bookmark in both states")
        tap("more.bookmark")
        settle(0.5)
        XCTAssertEqual((ribbon.value as? String) == "bookmarked", wasOn, "Bookmark did not toggle back")
        dismissMenu("more.bookmark")

        // Copy Page, then Paste Page turns available and adds a page after this one.
        open("editor.more", first: "more.copyPage")
        tap("more.copyPage")
        settle(1)
        open("editor.more", first: "more.pastePage")
        XCTAssertTrue(item("more.pastePage").isEnabled, "Paste Page is not available after Copy Page")
        tap("more.pastePage")
        waitFor("pages", { $0 == "\(pages + 1)" }, "Paste Page did not add a page")
        app.element("editor.undo").tap()
        waitFor("pages", { $0 == "\(pages)" }, "Undo did not remove the pasted page")
        // Pasting moved to the new page; back to page 1.
        goToPage(1)

        // Rotate Page: each turn changes the page; 90 + 270 + 180 is a full turn, so the canvas ends as it began.
        let canvas = app.element("canvas.0")
        let start = canvas.frame.size
        for (turn, sideways) in [("more.rotate.1", true), ("more.rotate.3", false), ("more.rotate.2", false)] {
            open("editor.more", first: "more.rotatePage")
            tap(turn)
            waitFor("undo", { $0 == "1" }, "\(turn) did not change the page")
            settle(1)
            let s = canvas.frame.size
            XCTAssertEqual(s.width > s.height, sideways ? start.width <= start.height : start.width > start.height,
                           "\(turn): page is \(s), started \(start)")
        }

        // Change Template opens its sheet.
        open("editor.more", first: "more.changeTemplate")
        tap("more.changeTemplate")
        let apply = app.element("templateSheet.apply")
        XCTAssertTrue(apply.waitForExistence(timeout: 5), "Change Template did not open its sheet")
        app.element("templateSheet.cancel").tap()
        XCTAssertTrue(apply.waitForNonExistence(timeout: 5))

        // Go to Page takes a number in its field.
        goToPage(2)
        waitFor("page", { $0 == "1" }, "Go to Page did not show page 2")

        // Add to Outline prompts for a title; Add puts it in the outline (one entry more in the sidebar).
        open("editor.more", first: "more.addToOutline")
        tap("more.addToOutline")
        let alert = app.alerts["Add Page to Outline"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "Add to Outline did not prompt")
        alert.textFields.firstMatch.typeText("Menus test")
        alert.buttons["Add"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
        app.element("editor.sidebar").tap()
        app.buttons["Outline"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Menus test"].waitForExistence(timeout: 5), "the outline entry is missing")
        app.element("editor.sidebar").tap()
    }

    private func goToPage(_ n: Int) {
        open("editor.more", first: "more.goToPage.field")
        tap("more.goToPage.field")
        item("more.goToPage.field").typeText("\(n)\n")
        XCTAssertTrue(item("more.goToPage.field").waitForNonExistence(timeout: 5), "Return did not close the panel")
        waitFor("page", { $0 == "\(n - 1)" }, "Go to Page did not show page \(n)")
    }

    // MARK: More: erase and trash

    /// Erase by Type: each kind once (one undo step each when it removed something); Highlighter takes
    /// the yellow line off. Clear Page empties the page; Move to Trash asks first, then removes it.
    func testMoreEraseClearAndTrash() {
        launch()
        let pages = Int(value("pages")) ?? 0
        let strokes = Int(value("strokes")) ?? 0
        XCTAssertGreaterThan(strokes, 0)
        open("editor.more", first: "more.eraseByType")
        XCTAssertFalse(app.element("panel.deleteItems").exists, "the old panel opened")
        tap("more.eraseByType")
        XCTAssertTrue(item("more.erase.highlighter").waitForExistence(timeout: 5), "Erase by Type has no kinds")
        shot("reskin2-erase-by-type")
        tap("more.erase.highlighter")
        waitFor("strokes", { (Int($0) ?? strokes) < strokes }, "Erase by Type > Highlighter removed nothing")
        waitFor("undo", { $0 == "1" }, "the erase is not undoable")
        app.element("editor.undo").tap()
        waitFor("strokes", { $0 == "\(strokes)" }, "Undo did not bring the highlighter back")
        for kind in ["pen", "pencil", "tape", "text", "elements", "images", "stickyNotes"] {
            open("editor.more", first: "more.eraseByType")
            tap("more.eraseByType")
            tap("more.erase.\(kind)")
            XCTAssertTrue(item("more.erase.\(kind)").waitForNonExistence(timeout: 4), "the menu stayed open (\(kind))")
        }
        waitFor("strokes", { (Int($0) ?? strokes) < strokes }, "Erase by Type > Pen removed nothing")

        open("editor.more", first: "more.clearPage")
        tap("more.clearPage")
        waitFor("cstrokes", { $0 == "0" }, "Clear Page left ink on the page")
        waitFor("shapes", { $0 == "0" }, "Clear Page left shapes on the page")

        open("editor.more", first: "more.trashPage")
        tap("more.trashPage")
        let confirm = app.alerts["Move Page 1 to Trash?"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Move to Trash did not ask first")
        confirm.buttons["Cancel"].tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
        XCTAssertEqual(value("pages"), "\(pages)")
        open("editor.more", first: "more.trashPage")
        tap("more.trashPage")
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.buttons["Move to Trash"].tap()
        waitFor("pages", { $0 == "\(pages - 1)" }, "Move to Trash did not remove the page")
    }

    // MARK: More: settings

    /// Quick Settings: Alignment Guides and Pencil Only are switches that flip with the panel open and keep their
    /// state. Editor Settings opens Settings on Editor (one path), which holds what the old submenu had:
    /// This Notebook's Lock (opens the lock sheet), Show Resolved Comments (flips and keeps its state), Scrolling
    /// Direction, Sidebar, and the Pencil and Touch page.
    func testMoreAlignmentGuidesAndEditorSettings() {
        launch()
        // Alignment Guides: twice, so the saved setting ends as it began.
        let id = "more.alignGuides"
        for _ in 0..<2 {
            open("editor.more", first: id)
            let was = isOn(id)
            tap(id)
            XCTAssertEqual(isOn(id), !was, "\(id) did not flip")
            dismissMenu(id)
            open("editor.more", first: id)
            XCTAssertEqual(isOn(id), !was, "\(id) did not keep its state")
            dismissMenu(id)
        }

        // Pencil Only: fingers draw or scroll.
        let finger = value("finger")
        open("editor.more", first: "more.settings.pencilOnly")
        XCTAssertEqual(isOn("more.settings.pencilOnly"), finger == "0")
        tap("more.settings.pencilOnly")
        dismissMenu("more.settings.pencilOnly")
        waitFor("finger", { $0 != finger }, "Pencil Only did not change")
        open("editor.more", first: "more.settings.pencilOnly")
        tap("more.settings.pencilOnly")
        dismissMenu("more.settings.pencilOnly")
        waitFor("finger", { $0 == finger }, "Pencil Only did not change back")

        // Editor Settings: Settings on Editor, the sidebar on Editor, This Notebook's lock at the top.
        openEditorSettings()
        shot("reskin2-settings-from-more")
        XCTAssertTrue(item("settings.documentEditing").isSelected, "Settings did not open on Editor")
        XCTAssertTrue(item("settings.scrollingDirection").exists, "Editor has no Scrolling Direction")

        // Lock closes Settings and opens the lock sheet over the editor (Cancel leaves the notebook as it was).
        let lock = app.buttons["settings.lockNotebook"]
        XCTAssertTrue(lock.exists, "no This Notebook lock row")
        XCTAssertEqual(lock.label, "Lock This Notebook")
        lock.tap()
        XCTAssertTrue(app.element("lock.setup").waitForExistence(timeout: 5), "Lock did not open the lock sheet")
        XCTAssertFalse(app.navigationBars["Editor"].exists, "the lock sheet is stacked on Settings")
        app.element("lock.close").tap()
        XCTAssertTrue(app.element("lock.setup").waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.element("canvas.0").exists, "the notebook is gone after Cancel")
        openEditorSettings()

        // Show Resolved Comments: twice, each time closing Settings and coming back through More.
        for _ in 0..<2 {
            let was = resolvedComments().value as? String
            resolvedComments().coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
            settle(0.4)
            let now = resolvedComments().value as? String
            XCTAssertNotEqual(now, was, "Show Resolved Comments did not flip")
            closeSettings()
            openEditorSettings()
            XCTAssertEqual(resolvedComments().value as? String, now, "Show Resolved Comments did not keep its state")
        }

        // Sidebar further down Editor; Smart Stylus on Handwriting from the sidebar.
        scroll(to: item("settings.sidebarPosition"))
        XCTAssertTrue(item("settings.sidebarPosition").exists, "Editor has no Sidebar")
        tap("settings.handwriting")
        XCTAssertTrue(app.navigationBars["Handwriting"].waitForExistence(timeout: 5), "Handwriting did not open")
        XCTAssertTrue(item("settings.smartStylus").exists, "no Smart Stylus on Handwriting")
        closeSettings()
    }

    /// More > Editor Settings, waiting for Settings on Editor.
    private func openEditorSettings() {
        open("editor.more", first: "more.settings")
        tap("more.settings")
        XCTAssertTrue(app.navigationBars["Editor"].waitForExistence(timeout: 5), "Editor Settings did not open Settings on Editor")
        XCTAssertTrue(item("more.panel").waitForNonExistence(timeout: 5), "the More panel stayed open under Settings")
    }

    private func closeSettings() {
        tap("settings.done")
        XCTAssertTrue(item("settings.documentEditing").waitForNonExistence(timeout: 5), "Settings did not close")
    }

    /// Settings > Editor > Show Resolved Comments, scrolled into view (lazy lists keep lower rows out of the tree).
    private func resolvedComments() -> XCUIElement {
        let row = app.switches["settings.resolvedComments"]
        scroll(to: row)
        XCTAssertTrue(row.exists, "Editor has no Show Resolved Comments")
        return row
    }

    private func scroll(to e: XCUIElement) {
        let list = app.collectionViews.containing(.switch, identifier: "settings.pullToAddPage").firstMatch
        for _ in 0..<6 where !(e.exists && e.isHittable) {
            list.swipeUp(velocity: .slow)
            settle(0.4)
        }
    }

    /// Without NIB_INK the Ink Engine section is absent; with it, it holds Mark Ink Problem only (its Nib Ink and ball
    /// pen look switches are gone), and the pen draws with Nib Ink either way.
    func testMoreInkEngineSection() {
        launch(["-NibAnyInput"])
        waitFor("engine", { $0 == "nib" }, "the pen does not draw with Nib Ink")
        open("editor.more", first: "more.bookmark")
        XCTAssertFalse(item("more.ink.engine").exists, "the Nib Ink switch is still in the More menu")
        XCTAssertFalse(item("more.ink.ballTuning").exists, "the ball pen look switch is still in the More menu")
        guard item("more.ink.markProblem").exists else {
            XCTAssertFalse(app.staticTexts["Test Builds"].exists)
            return
        }
        tap("more.ink.markProblem")
    }

    // MARK: Bar geometry

    /// Opening Share, its Present submenu and the More panel moves or resizes no control in the tab and tool rows.
    /// While a system menu is open the rest of the window leaves the accessibility tree, so the check
    /// with a menu open compares pixels: each control's frame (measured before) must look the same in a
    /// screenshot with the menu open. The pressed button and controls under the menu itself (it grows
    /// out of its button over the bar, as Nib's popovers do) are left out. After the menus close the
    /// frames are compared again, within 0.5 pt.
    func testMenusMoveNoBarControl() {
        launch()
        let window = app.windows.firstMatch.frame.size
        let before = chromeFrames()
        XCTAssertGreaterThan(before.count, 10)
        let reference = Screen(window: window)
        // The area the open menus cover. A submenu opens beside its parent, which stays on screen but
        // leaves the accessibility tree, so the parent's area is kept until the menus close.
        var covered = CGRect.null
        func compare(_ what: String, openItem: String) {
            let now = Screen(window: window)
            XCTAssertEqual(now.bytes.count, reference.bytes.count, "\(what): screenshot size changed")
            // Every item on screen counts (a submenu shows over its parent, which stays behind it).
            let ids = NSPredicate(format: "identifier BEGINSWITH 'share.' OR identifier BEGINSWITH 'present.' OR identifier BEGINSWITH 'more.'")
            let menu = app.descendants(matching: .any).matching(ids)
                .allElementsBoundByIndex.map(\.frame).reduce(CGRect.null) { $0.union($1) }.insetBy(dx: -24, dy: -24)
            XCTAssertTrue(item(openItem).exists && !menu.isNull, "\(what): the menu is not open")
            covered = covered.union(menu)
            var compared = 0
            for (id, rect) in before.sorted(by: { $0.key < $1.key })
            where id != "editor.share" && id != "editor.more" && !rect.intersects(covered) {
                compared += 1
                let changed = reference.changedFraction(in: rect, against: now)
                XCTAssertLessThan(changed, 0.02, "\(what): \(id) at \(rect) looks different (\(Int(changed * 100))% of pixels)")
            }
            XCTAssertGreaterThan(compared, 10, "\(what): almost every control is under the menus \(covered)")
        }
        open("editor.share", first: "share.thisPage")
        settle(0.6)
        compare("Share menu", openItem: "share.thisPage")
        tap("share.present")
        XCTAssertTrue(item("present.mirrorFullPage").waitForExistence(timeout: 5))
        settle(0.6)
        compare("Present submenu", openItem: "present.mirrorFullPage")
        shot("reskin2-present-open")
        dismissMenu("present.mirrorFullPage")
        covered = .null
        open("editor.more", first: "more.bookmark")
        settle(0.6)
        compare("More menu", openItem: "more.bookmark")
        dismissMenu("more.bookmark")
        settle(0.6)
        let after = chromeFrames()
        for (id, want) in before.sorted(by: { $0.key < $1.key }) {
            guard let got = after[id] else { XCTFail("after the menus: \(id) is gone"); continue }
            let d = max(abs(got.minX - want.minX), abs(got.minY - want.minY),
                        abs(got.width - want.width), abs(got.height - want.height))
            XCTAssertLessThanOrEqual(d, 0.5, "after the menus: \(id) moved or resized \(want) -> \(got)")
        }
    }

    /// The screen's pixels as the screenshot stores them (RGBA, rows from the top). A landscape window
    /// comes back as a portrait image (seen on the iPad Pro 11 simulator): window point (x, y) is image
    /// point (width - y, x) then.
    private struct Screen {
        let bytes: [UInt8]
        let width: Int
        let height: Int
        let scale: CGFloat
        let rotated: Bool

        @MainActor init(window: CGSize) {
            let image = XCUIScreen.main.screenshot().image
            guard let cg = image.cgImage else { bytes = []; width = 0; height = 0; scale = 1; rotated = false; return }
            width = cg.width
            height = cg.height
            rotated = (width < height) != (window.width < window.height)
            scale = CGFloat(rotated ? height : width) / window.width
            var out = [UInt8](repeating: 0, count: width * height * 4)
            if let ctx = CGContext(data: &out, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                   space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            bytes = out
        }

        /// The share of pixels in `rect` (window points) whose colour differs clearly between two screens.
        func changedFraction(in rect: CGRect, against other: Screen) -> Double {
            let r = rotated
                ? CGRect(x: CGFloat(width) / scale - rect.maxY, y: rect.minX, width: rect.height, height: rect.width)
                : rect
            let x0 = max(0, Int(r.minX * scale)), x1 = min(width, Int(r.maxX * scale))
            let y0 = max(0, Int(r.minY * scale)), y1 = min(height, Int(r.maxY * scale))
            guard x1 > x0, y1 > y0, other.bytes.count == bytes.count else { return 1 }
            var changed = 0
            for y in y0..<y1 {
                for x in x0..<x1 {
                    let i = (y * width + x) * 4
                    let d = max(abs(Int(bytes[i]) - Int(other.bytes[i])), abs(Int(bytes[i + 1]) - Int(other.bytes[i + 1])),
                                abs(Int(bytes[i + 2]) - Int(other.bytes[i + 2])))
                    if d > 40 { changed += 1 }
                }
            }
            return Double(changed) / Double((x1 - x0) * (y1 - y0))
        }
    }

    /// Identified elements whose centre lies above the tool row's bottom edge (ChromeGeometryUITests).
    private func chromeFrames() -> [String: CGRect] {
        guard let root = try? app.snapshot() else { XCTFail("no snapshot"); return [:] }
        let bottom = app.buttons["tool.writing"].frame.maxY + 6
        var out: [String: CGRect] = [:]
        func go(_ s: XCUIElementSnapshot) {
            let id = s.identifier
            if !id.isEmpty, !id.hasPrefix("debug."), !id.hasPrefix("share."), !id.hasPrefix("more."),
               !id.hasPrefix("present."), s.frame.width > 0, s.frame.height > 0,
               s.frame.midY < bottom, s.frame.midY > 20, out[id] == nil {
                out[id] = s.frame
            }
            s.children.forEach(go)
        }
        go(root)
        return out
    }
}
