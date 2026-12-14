import XCTest

/// Library flows. Every test launches with its own empty storage root.
@MainActor
final class LibraryUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication.freshLibrary()
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 15))
    }

    func testCreateNotebookWithTemplateAppearsInGrid() {
        createNotebook("Physics", template: "grid")
        XCTAssertTrue(app.element("notebook.Physics.date").exists)
    }

    /// Rename is in place: the name field at the top of the document menu.
    func testRenameNotebook() {
        createNotebook("Draft", template: "ruled-wide")
        app.element("notebook.Draft.menu").tap()
        let field = app.element("docmenu.name")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 12) + "Final\n")
        XCTAssertTrue(app.element("notebook.Final").waitForExistence(timeout: 10))
        XCTAssertTrue(app.element("notebook.Draft").waitForNonExistence(timeout: 5))
    }

    func testCreateFolderAndMoveNotebookIntoIt() {
        createFolder("Biology")
        createNotebook("Cells", template: "dotted")
        app.element("notebook.Cells.menu").tap()
        app.menuItem("docmenu.move", label: "Move to Folder").tap()
        let destination = app.element("move.destination.Biology")
        XCTAssertTrue(destination.waitForExistence(timeout: 5))
        destination.tap()
        // The row opens the folder; the Move button confirms.
        let confirm = app.element("move.confirm")
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(app.element("notebook.Cells").waitForNonExistence(timeout: 10))
        app.element("folder.Biology").tap()
        XCTAssertTrue(app.navigationBars["Biology"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.element("notebook.Cells").waitForExistence(timeout: 10))
    }

    func testTrashAndRestore() {
        createNotebook("Old Notes", template: "blank")
        app.element("notebook.Old Notes.menu").tap()
        app.menuItem("docmenu.trash", label: "Move to Trash").tap()
        // The alert: Move to Trash / Cancel / Trash.
        let confirm = app.alerts.buttons["Trash"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(app.element("notebook.Old Notes").waitForNonExistence(timeout: 10))

        // The Trash Bin lives in the app menu.
        app.element("library.menu").tap()
        app.menuItem("menu.trash", label: "Trash Bin").tap()
        XCTAssertTrue(app.element("trash.title").waitForExistence(timeout: 5))
        let trashed = app.element("trash.item.Old Notes.menu")
        XCTAssertTrue(trashed.waitForExistence(timeout: 10))
        trashed.tap()
        app.menuItem("trash.restore", label: "Recover").tap()
        XCTAssertTrue(app.element("trash.empty").waitForExistence(timeout: 10))

        app.element("trash.done").tap()
        XCTAssertTrue(app.element("notebook.Old Notes").waitForExistence(timeout: 10))
    }

    func testFavoriteShowsInFavorites() {
        createNotebook("Starred", template: "cornell")
        app.element("notebook.Starred.favorite").tap()
        app.element("sidebar.favorites").tap()
        XCTAssertTrue(app.navigationBars["Favorites"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.element("notebook.Starred").waitForExistence(timeout: 10))
    }

    /// Favourites are kept in the synced favourites file (FORMAT.md "Favorites"): a starred notebook (kept by id) moved
    /// into a starred folder, then the folder (kept by path) renamed, both still starred, also after a relaunch.
    func testFavoritesFollowMoveRenameAndRelaunch() {
        createFolder("Shelf")
        createNotebook("Starred", template: "blank")
        app.element("folder.Shelf.favorite").tap()
        app.element("notebook.Starred.favorite").tap()
        XCTAssertEqual(app.element("folder.Shelf.favorite").label, "Remove Shelf from Favorites")
        XCTAssertEqual(app.element("notebook.Starred.favorite").label, "Remove Starred from Favorites")

        // Move the notebook into the folder.
        app.element("notebook.Starred.menu").tap()
        app.menuItem("docmenu.move", label: "Move to Folder").tap()
        let destination = app.element("move.destination.Shelf")
        XCTAssertTrue(destination.waitForExistence(timeout: 5))
        destination.tap()
        let confirm = app.element("move.confirm")
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(app.element("notebook.Starred").waitForNonExistence(timeout: 10))

        // Rename the folder.
        app.element("folder.Shelf.menu").tap()
        let field = app.element("docmenu.name")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 8) + "Box\n")
        XCTAssertTrue(app.element("folder.Box").waitForExistence(timeout: 10))
        XCTAssertEqual(app.element("folder.Box.favorite").label, "Remove Box from Favorites")

        // Relaunch on the same library (after a moment for the favourites write, which runs after the rename).
        sleep(1)
        let root = app.launchArguments[app.launchArguments.firstIndex(of: "-NibStorageRoot")! + 1]
        app.terminate()
        app.launchArguments = ["-NibStorageRoot", root, "-libraryViewMode", "grid", "-librarySort", "modified",
                               "-libraryTileSize", "2"]
        app.launch()
        let box = app.element("folder.Box.favorite")
        XCTAssertTrue(box.waitForExistence(timeout: 15))
        XCTAssertEqual(box.label, "Remove Box from Favorites")
        app.element("folder.Box").tap()
        let star = app.element("notebook.Starred.favorite")
        XCTAssertTrue(star.waitForExistence(timeout: 10))
        XCTAssertEqual(star.label, "Remove Starred from Favorites")
        capture("favorites-after-relaunch-folder")
        app.element("sidebar.favorites").tap()
        XCTAssertTrue(app.navigationBars["Favorites"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.element("notebook.Starred").waitForExistence(timeout: 10))
        XCTAssertTrue(app.element("folder.Box").exists)
        capture("favorites-after-relaunch")
    }

    /// Tags: Tags... in a notebook's menu adds a tag; the sidebar lists it with its count; its row shows the
    /// tag's page with the notebook; `#tag` in search finds it.
    func testTagsFromItemMenuSidebarAndSearch() {
        createNotebook("Tagged", template: "blank")
        createNotebook("Other", template: "blank")
        app.element("notebook.Tagged.menu").tap()
        app.menuItem("docmenu.tags", label: "Tags\u{2026}").tap()
        let field = app.element("tags.field")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("Field Trip\n")
        XCTAssertTrue(app.element("tags.tag.Field-Trip").waitForExistence(timeout: 5))
        capture("tags-sheet")
        app.element("tags.done").tap()
        let row = app.element("sidebar.tag.Field-Trip")
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        capture("tags-sidebar")
        row.tap()
        XCTAssertTrue(app.element("notebook.Tagged").waitForExistence(timeout: 10))
        XCTAssertFalse(app.element("notebook.Other").exists)
        capture("tags-page")
        app.element("sidebar.documents").tap()
        XCTAssertTrue(app.element("notebook.Other").waitForExistence(timeout: 10))
    }

    /// The phone: Tags... in a notebook's menu, then the Search tab lists the tag with its count and a tap
    /// finds the notebook. Runs on the iPhone simulator; skipped elsewhere.
    func testPhoneTagsInSearchTab() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone only")
        // The seeded test library (the phone's New makes a Document, not the notebook `createNotebook` expects).
        app.terminate()
        app.launchArguments = ["-NibStorageRoot", "uitest-tags-\(UUID().uuidString)", "-NibSeedLibrary", "showcase"]
        app.launch()
        let menu = app.element("notebook.Biology.menu")
        XCTAssertTrue(menu.waitForExistence(timeout: 15))
        menu.tap()
        app.menuItem("docmenu.tags", label: "Tags\u{2026}").tap()
        let field = app.element("tags.field")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("trip\n")
        XCTAssertTrue(app.element("tags.tag.trip").waitForExistence(timeout: 5))
        capture("phone-tags-sheet")
        app.element("tags.done").tap()
        app.element("sidebar.search").tap()
        let row = app.element("search.tag.trip")
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        capture("phone-search-tags")
        row.tap()
        XCTAssertTrue(app.element("notebook.Biology").waitForExistence(timeout: 10))
        XCTAssertFalse(app.element("notebook.Math").exists)
        capture("phone-search-tag-results")
    }

    /// Search is a pushed page: Search, type, the title result shows.
    func testSearchPageFindsTitle() {
        createNotebook("Physics", template: "grid")
        app.element("library.search").tap()
        let field = app.element("search.field")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("Phy")
        XCTAssertTrue(app.element("notebook.Physics").waitForExistence(timeout: 5))
        XCTAssertTrue(app.element("search.titles").exists)
    }

    /// The + New panel lists every item with its new label, on two intent
    /// columns: Write | Bring In, then Record and Organize (Record Audio | Study Set, Folder on the left).
    /// No NEW badges. Quick Note makes `Untitled (Draft)` in a Quick Notes folder.
    func testNewPanelItemsAndQuickNote() {
        app.element("library.new").tap()
        let labels = ["notebook": "Notebook", "whiteboard": "Whiteboard", "textDoc": "Document", "hybridDoc": "Hybrid Document",
                      "quickNote": "Quick Note", "import": "Import from Files", "image": "Photo Library",
                      "scan": "Scan Document", "takePhoto": "Camera", "convertFile": "Convert a File\u{2026}",
                      "openVault": "Open Vault Folder\u{2026}", "markdownNote": "Markdown Note", "quickRecord": "Record Audio",
                      "studySet": "Study Set", "folder": "Folder"]
        for (id, label) in labels {
            let row = app.element("library.new.\(id)")
            XCTAssertTrue(row.waitForExistence(timeout: 5), "missing \(id)")
            XCTAssertEqual(row.label, label, "\(id) label")
        }
        // Record Audio and Study Set are live.
        XCTAssertTrue(app.element("library.new.quickRecord").isEnabled)
        XCTAssertTrue(app.element("library.new.studySet").isEnabled)
        XCTAssertFalse(app.staticTexts["NEW"].exists, "a NEW badge is still there")
        for header in ["Write", "Bring In", "Record and Organize"] {
            XCTAssertTrue(app.staticTexts[header].exists, "missing header \(header)")
        }
        // Two columns, each top to bottom (the iPad; the iPhone's panel is one column).
        func frame(_ id: String) -> CGRect { app.element("library.new.\(id)").frame }
        let left = ["notebook", "whiteboard", "textDoc", "hybridDoc", "markdownNote", "quickNote", "quickRecord", "folder"]
        let right = ["import", "image", "scan", "takePhoto", "convertFile", "openVault", "studySet"]
        for column in [left, right] where UIDevice.current.userInterfaceIdiom == .pad {
            let ys = column.map { frame($0).minY }
            XCTAssertEqual(ys, ys.sorted(), "column order \(column)")
            XCTAssertEqual(Set(ys).count, ys.count, "two rows share a line in \(column)")
            for id in column { XCTAssertEqual(frame(id).minX, frame(column[0]).minX, accuracy: 0.5, "\(id) is off its column") }
        }
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCTAssertGreaterThan(frame("import").minX, frame("notebook").maxX - 1, "Bring In is not right of Write")
            // Rows face each other across the columns.
            for (l, r) in zip(["notebook", "whiteboard", "textDoc", "hybridDoc", "markdownNote", "quickNote", "quickRecord"],
                              ["import", "image", "scan", "takePhoto", "convertFile", "openVault", "studySet"]) {
                XCTAssertEqual(frame(l).minY, frame(r).minY, accuracy: 0.5, "\(l) and \(r) are not on one line")
            }
        }
        app.element("library.new.quickNote").tap()
        let close = app.element("editor.close")
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        close.tap()
        let folder = app.element("folder.Quick Notes")
        XCTAssertTrue(folder.waitForExistence(timeout: 10))
        folder.tap()
        XCTAssertTrue(app.element("notebook.Untitled (Draft)").waitForExistence(timeout: 10))
    }

    /// A screenshot into `$NIB_SHOT_DIR` (when set) and onto the test result.
    private func capture(_ name: String) {
        sleep(1)
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"].map({ URL(filePath: $0, directoryHint: .isDirectory) })
        else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: dir.appending(path: "\(name).png"))
    }

    // MARK: Steps

    func createNotebook(_ title: String, template: String) {
        app.element("library.new").tap()
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let name = app.element("newNotebook.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText(title)
        app.element("newNotebook.template.\(template)").tap()
        app.element("newNotebook.create").tap()
        // A new notebook opens in the editor.
        let close = app.element("editor.close")
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        close.tap()
        XCTAssertTrue(app.element("notebook.\(title)").waitForExistence(timeout: 10))
    }

    func createFolder(_ name: String) {
        app.element("library.new").tap()
        app.menuItem("library.new.folder", label: "Folder").tap()
        let field = app.element("newFolder.name")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(name)
        app.element("newFolder.create").tap()
        XCTAssertTrue(app.element("folder.\(name)").waitForExistence(timeout: 10))
    }
}

extension XCUIApplication {
    /// The app pointed at a new, empty storage root, grid view, newest first.
    static func freshLibrary() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "uitest-\(UUID().uuidString)",
                               "-libraryViewMode", "grid", "-librarySort", "modified", "-libraryTileSize", "2"]
        return app
    }

    func element(_ identifier: String) -> XCUIElement {
        descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// The New Notebook sheet's Cover switch. A cover is page 1 now, so page flow tests make
    /// notebooks without one (one page, as before); the sheet remembers the last choice, so the switch
    /// is read before it is tapped.
    func setNewNotebookCover(_ on: Bool) {
        setSwitch("newNotebook.coverToggle", on: on)
    }

    /// Sets a SwiftUI Toggle by identifier: taps its inner switch (a tap on the row's label or padding
    /// does nothing), then the trailing end, until the value is right.
    @discardableResult
    func setSwitch(_ identifier: String, on: Bool) -> Bool {
        let toggle = switches[identifier].firstMatch
        guard toggle.waitForExistence(timeout: 3) else { return false }
        func isOn() -> Bool { (toggle.value as? String) == "1" }
        if isOn() == on { return true }
        let inner = toggle.switches.firstMatch
        if inner.exists { inner.tap() } else { toggle.tap() }
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        if isOn() == on { return true }
        for inset in [40.0, 60.0, 30.0] where isOn() != on {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: -inset, dy: 0)).tap()
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        }
        return isOn() == on
    }

    /// A menu item by identifier, falling back to its label (menus do not always carry identifiers).
    func menuItem(_ identifier: String, label: String) -> XCUIElement {
        let byID = element(identifier)
        if byID.waitForExistence(timeout: 2) { return byID }
        let byLabel = buttons[label].firstMatch
        XCTAssertTrue(byLabel.waitForExistence(timeout: 3), "Menu item \(label) not found")
        return byLabel
    }
}

/// Library rows on the sample library (dark, landscape). Saves a screenshot per state
/// to `$NIB_SHOT_DIR` when set (pass `TEST_RUNNER_NIB_SHOT_DIR=<folder>` to xcodebuild).
@MainActor
final class LibraryDocumentMenuUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "s1w2-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                               "-NibLockMemoryStore", "-NibAppearance", "dark", "-libraryViewMode", "grid", "-librarySort", "modified",
                               // Default editor settings: an earlier test's toolbar position stayed in the simulator's
                               // defaults and moved More to the bottom.
                               "-editorPreferences", "<7b7d>"]
        if let dir = exportDirectory { app.launchArguments += ["-NibExportDirectory", dir.path] }
        app.launch()
        XCTAssertTrue(app.element("notebook.Biology.menu").waitForExistence(timeout: 20))
    }

    private var shotDirectory: URL? {
        ProcessInfo.processInfo.environment["NIB_SHOT_DIR"].map { URL(filePath: $0, directoryHint: .isDirectory) }
    }

    /// Where the app exports and the runner reads. Without `$NIB_SHOT_DIR`, a folder in the
    /// runner's temporary directory on the simulator (app and runner share the Mac's file system), so a
    /// plain run works; on a device it needs a shared folder (nil: the export test is skipped).
    private lazy var exportDirectory: URL? = {
        if let dir = self.shotDirectory { return dir.appending(path: "export-out", directoryHint: .isDirectory) }
        #if targetEnvironment(simulator)
        return URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
            .appending(path: "nib-export-out-\(UUID().uuidString)", directoryHint: .isDirectory)
        #else
        return nil
        #endif
    }()

    private func shot(_ name: String) {
        sleep(1)
        guard let dir = shotDirectory else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appending(path: "\(name).png"))
    }

    /// The document menu's rows in order; no sidebar footer.
    func testDocumentMenuRowsInOrder() {
        XCTAssertFalse(app.staticTexts["On This iPad"].exists)
        shot("01-library-grid")
        app.element("notebook.Biology.menu").tap()
        let ids = ["docmenu.duplicate", "docmenu.move", "docmenu.newWindow", "docmenu.export", "docmenu.lock", "docmenu.trash"]
        var lastY: CGFloat = -1
        for id in ids {
            let row = app.element(id)
            XCTAssertTrue(row.waitForExistence(timeout: 5), "\(id) missing")
            XCTAssertTrue(row.isEnabled, "\(id) disabled")
            XCTAssertGreaterThan(row.frame.minY, lastY, "\(id) out of order")
            lastY = row.frame.minY
        }
        shot("02-document-menu")
    }

    // MARK: Document lock. Test passwords are obvious test values.

    private static let testPassword = "test-pass-123"

    /// Add Lock with no master password: intro, Create Password, recovery key, then the notebook is
    /// locked and shows the lock cover.
    private func setUpPasswordAndLockBiology() {
        app.element("notebook.Biology.menu").tap()
        app.element("docmenu.lock").tap()
        XCTAssertTrue(app.staticTexts["Lock your documents"].waitForExistence(timeout: 5))
        shot("11-lock-intro")
        app.element("lock.setup").tap()
        let confirm = app.element("lock.confirm")
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        XCTAssertFalse(confirm.isEnabled)
        app.secureTextFields["lock.password"].tap()
        app.secureTextFields["lock.password"].typeText(Self.testPassword)
        app.secureTextFields["lock.verify"].tap()
        app.secureTextFields["lock.verify"].typeText(Self.testPassword)
        app.textFields["lock.hint"].tap()
        app.textFields["lock.hint"].typeText("ui test hint")
        XCTAssertTrue(confirm.isEnabled)
        shot("12-lock-password")
        confirm.tap()
        let key = app.element("lock.recoveryKey")
        XCTAssertTrue(key.waitForExistence(timeout: 15))
        shot("13-recovery-key")
        app.element("lock.recoveryKey.done").tap()
        XCTAssertTrue(app.element("lock.sheet").waitForNonExistence(timeout: 30))
        XCTAssertTrue(waitForLocked(true))
        shot("14-locked-cover")
    }

    /// The Biology cell says "Locked Notebook" in its accessibility value while it is locked.
    private func waitForLocked(_ locked: Bool, timeout: TimeInterval = 15) -> Bool {
        let cell = app.element("notebook.Biology")
        let predicate = NSPredicate { _, _ in
            ((cell.value as? String)?.hasPrefix("Locked Notebook") ?? false) == locked
        }
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: nil)], timeout: timeout) == .completed
    }

    private func typeUnlockPassword(_ password: String) {
        let field = app.secureTextFields["unlock.password"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText(password)
        app.element("unlock.confirm").tap()
    }

    /// Lock with the notebook open, from More > Editor Settings > This Notebook.
    /// The editor saves and closes, the package is locked, and the notebook opens again in its tab without asking
    /// for the password; This Notebook's row then offers Remove Lock.
    func testAddLockFromOpenNotebookReopensIt() {
        app.element("notebook.Biology").tap()
        XCTAssertTrue(app.element("editor.more").waitForExistence(timeout: 20))
        let row = openThisNotebookLock()
        XCTAssertEqual(row.label, "Lock This Notebook")
        shot("w5-01-more-add-lock")
        row.tap()
        XCTAssertTrue(app.staticTexts["Lock your documents"].waitForExistence(timeout: 5))
        app.element("lock.setup").tap()
        XCTAssertTrue(app.secureTextFields["lock.password"].waitForExistence(timeout: 5))
        app.secureTextFields["lock.password"].tap()
        app.secureTextFields["lock.password"].typeText(Self.testPassword)
        app.secureTextFields["lock.verify"].tap()
        app.secureTextFields["lock.verify"].typeText(Self.testPassword)
        app.element("lock.confirm").tap()
        XCTAssertTrue(app.element("lock.recoveryKey").waitForExistence(timeout: 15))
        app.element("lock.recoveryKey.done").tap()
        // Closed, locked, opened again: the editor is back with no unlock prompt.
        XCTAssertTrue(app.element("lock.sheet").waitForNonExistence(timeout: 30))
        XCTAssertTrue(app.element("editor.more").waitForExistence(timeout: 30))
        XCTAssertFalse(app.element("unlock.sheet").exists)
        shot("w5-02-reopened-locked")
        let remove = openThisNotebookLock()
        XCTAssertEqual(remove.label, "Remove Lock from This Notebook")
        shot("w5-03-more-remove-lock")
    }

    /// More > Editor Settings: Settings on Editor, with the open notebook's lock row in This Notebook.
    private func openThisNotebookLock() -> XCUIElement {
        app.element("editor.more").tap()
        let settings = app.element("more.settings")
        XCTAssertTrue(settings.waitForExistence(timeout: 5), "no Editor Settings row")
        settings.tap()
        let row = app.buttons["settings.lockNotebook"]
        if !row.waitForExistence(timeout: 8) { print(app.debugDescription) }
        XCTAssertTrue(row.exists, "no This Notebook lock row")
        XCTAssertTrue(row.isEnabled)
        return row
    }

    /// With the keyboard up for the name, the name field stays whole
    /// below the status bar instead of sliding under the popover's top edge.
    func testRenameFieldStaysOnScreenWithKeyboard() {
        app.element("notebook.Biology.menu").tap()
        let name = app.textFields["docmenu.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        sleep(1)
        XCTAssertGreaterThanOrEqual(name.frame.minY, 40, "name field under the status bar: \(name.frame)")
        XCTAssertTrue(name.isHittable)
        shot("w5-04-rename-keyboard")
    }

    /// Lock, then opening asks for the password (wrong one refused, hint shown), opens the editor
    /// with the right one, and after a relaunch the notebook is locked again.
    func testLockOpenWithPasswordAndRelockAfterRestart() {
        setUpPasswordAndLockBiology()
        app.element("notebook.Biology").tap()
        XCTAssertTrue(app.element("unlock.sheet").waitForExistence(timeout: 10))
        app.element("unlock.hint").tap()
        XCTAssertTrue(app.element("unlock.hint.text").waitForExistence(timeout: 5))
        typeUnlockPassword("test-wrong-1")
        XCTAssertTrue(app.element("unlock.error").waitForExistence(timeout: 15))
        shot("15-unlock-wrong")
        app.secureTextFields["unlock.password"].tap()
        app.secureTextFields["unlock.password"].typeText(Self.testPassword)
        app.element("unlock.confirm").tap()
        XCTAssertTrue(app.element("editor.close").waitForExistence(timeout: 20))
        shot("16-unlocked-editor")

        // Restart: same library, no reseed. The tab is dropped and the notebook locked again.
        let root = app.launchArguments[app.launchArguments.firstIndex(of: "-NibStorageRoot")! + 1]
        app.terminate()
        app.launchArguments = ["-NibStorageRoot", root, "-NibLockMemoryStore", "-NibAppearance", "dark",
                               "-libraryViewMode", "grid", "-librarySort", "modified"]
        app.launch()
        XCTAssertTrue(waitForLocked(true, timeout: 20))
        XCTAssertFalse(app.element("editor.close").exists)
        app.element("notebook.Biology").tap()
        // The notebook's own lock.json opens with the password even without this device's master record.
        typeUnlockPassword(Self.testPassword)
        XCTAssertTrue(app.element("editor.close").waitForExistence(timeout: 20))
        shot("17-reopened-after-restart")
    }

    /// Remove Lock asks for the password and decrypts the notebook; Settings > Setup Password
    /// Protection then opens the password management page.
    func testRemoveLockAndManageFromSettings() {
        setUpPasswordAndLockBiology()
        app.element("notebook.Biology.menu").tap()
        let row = app.element("docmenu.lock")
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertEqual(row.label, "Remove Lock")
        row.tap()
        typeUnlockPassword(Self.testPassword)
        XCTAssertTrue(waitForLocked(false, timeout: 30))
        shot("18-lock-removed")

        app.element("library.menu").tap()
        app.menuItem("menu.settings", label: "Settings").tap()
        app.element("settings.documentPrivacy").tap()
        app.element("settings.setupPassword").tap()
        XCTAssertTrue(app.element("lock.manage.change").waitForExistence(timeout: 5))
        XCTAssertTrue(app.element("lock.manage.turnOff").isEnabled)
        shot("19-manage-password")
    }

    /// Export from the library: the Export sheet, then a PDF of the whole notebook.
    func testExportFromDocumentMenuWritesPDF() throws {
        guard let dir = exportDirectory else {
            throw XCTSkip("on a device the app cannot write where the runner reads; set TEST_RUNNER_NIB_SHOT_DIR to a shared folder")
        }
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if shotDirectory == nil { addTeardownBlock { try? FileManager.default.removeItem(at: dir) } }
        app.element("notebook.Biology.menu").tap()
        app.element("docmenu.export").tap()
        XCTAssertTrue(app.element("export.sheet").waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Send a Copy"].exists)
        shot("05-export-sheet")
        app.element("export.confirm").tap()
        XCTAssertTrue(app.element("export.sheet").waitForNonExistence(timeout: 30))
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertTrue(files.contains("Biology.pdf"), "exported: \(files)")
    }

    func testFilterAndViewMenus() {
        app.element("library.filter").tap()
        XCTAssertTrue(app.buttons["Folders"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Documents"].exists)
        shot("06-filter-menu")
        app.buttons["Folders"].tap()
        XCTAssertTrue(app.element("notebook.Biology").waitForNonExistence(timeout: 5))
        app.element("library.filter").tap()
        app.buttons["All"].firstMatch.tap()
        XCTAssertTrue(app.element("notebook.Biology").waitForExistence(timeout: 5))
        app.element("library.viewOptions").tap()
        for label in ["Select", "Grid", "List", "Date Created", "Date Edited", "Name", "Kind"] {
            XCTAssertTrue(app.buttons[label].waitForExistence(timeout: 3), "\(label) missing")
        }
        shot("07-view-menu")
    }

    /// A compact card with a relative date.
    func testSearchResultIsCompactWithRelativeDate() {
        app.element("library.search").tap()
        let field = app.element("search.field")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("Bio")
        let card = app.element("notebook.Biology")
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertLessThan(card.frame.width, 120)
        shot("08-search-results")
    }

    func testFavoritesPageLabel() {
        app.element("sidebar.favorites").tap()
        XCTAssertTrue(app.element("favorites.page.Biology.1.label").waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Biology - P.1"].exists)
        shot("09-favorites")
    }

    /// A new window opens with the notebook as its tab.
    func testOpenInNewWindowOpensNotebook() {
        app.element("notebook.Biology.menu").tap()
        app.element("docmenu.newWindow").tap()
        XCTAssertTrue(app.element("editor.close").waitForExistence(timeout: 20))
        shot("10-new-window")
    }
}
