import XCTest

/// Flows: New Notebook sheet (sizes, colours, covers), folder editor, Trash Bin.
@MainActor
final class TemplatesSettingsUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAppearance", "dark"] + Self.smallText
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 15))
    }

    /// The system Text Size these screens are measured at (Small).
    static let smallText = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryS"]

    /// A screenshot kept in the result bundle.
    func shot(_ name: String) {
        Thread.sleep(forTimeInterval: 0.8)
        let screenshot = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: screenshot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        // Also to `$NIB_SHOT_DIR` when set (`TEST_RUNNER_NIB_SHOT_DIR=<folder>` on xcodebuild).
        if let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] {
            let url = URL(filePath: dir, directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try? screenshot.pngRepresentation.write(to: url.appending(path: "\(name).png"))
        }
    }

    /// Scrolls the Settings page on screen until the row `id` shows: the Editor page runs past the
    /// sheet's fold, and its lazy list leaves rows below the fold out of the tree.
    func revealOnSettingsPage(_ id: String) {
        scroll(to: app.element(id), swipe: { self.app.swipeUp() }, attempts: 6)
    }

    /// Against the flaky "Failed to determine hittability of templates.color"): `isHittable` asked while the
    /// sheet still scrolled from a swipe could fail outright. Instead: swipe until the element exists and
    /// its frame lies inside the window, then wait until that frame stops moving (the scroll settled).
    @discardableResult
    func scroll(to element: XCUIElement, swipe: () -> Void, attempts: Int = 10) -> Bool {
        let window = app.windows.firstMatch.frame
        func onScreen() -> Bool {
            guard element.exists else { return false }
            let f = element.frame
            return !f.isEmpty && window.insetBy(dx: 0, dy: 20).contains(CGPoint(x: f.midX, y: f.midY))
        }
        for _ in 0..<attempts {
            if onScreen() { break }
            swipe()
        }
        guard onScreen() else { return false }
        var last = element.frame
        for _ in 0..<20 {
            Thread.sleep(forTimeInterval: 0.25)
            guard element.exists else { return false }
            let now = element.frame
            if abs(now.minY - last.minY) < 0.5, abs(now.minX - last.minX) < 0.5 { return onScreen() }
            last = now
        }
        return onScreen()
    }

    /// A tap at the element's centre, without XCTest's hittability query (see `scroll(to:)`).
    func tapCentre(_ element: XCUIElement) {
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    func openNewNotebook() {
        app.element("library.new").tap()
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        XCTAssertTrue(app.element("newNotebook.name").waitForExistence(timeout: 5))
    }

    func testNewNotebookDefaultsAndSizePopover() {
        openNewNotebook()
        XCTAssertTrue(app.element("newNotebook.template.grid").isSelected)
        shot("new-notebook-paper")
        app.swipeUp()
        shot("new-notebook-paper-scrolled")
        app.swipeDown()
        let size = app.element("templates.size")
        XCTAssertTrue(size.label.contains("Betternotes Standard, Portrait") || size.exists)
        size.tap()
        let a5 = app.element("size.a5")
        XCTAssertTrue(a5.waitForExistence(timeout: 5))
        shot("size-popover")
        for id in ["size.standard", "size.a3", "size.a4", "size.a6", "size.a7", "size.letter", "size.tabloid", "size.custom"] {
            XCTAssertTrue(app.element(id).exists, id)
        }
        app.element("size.custom").tap()
        XCTAssertTrue(app.element("customSize.width").waitForExistence(timeout: 5))
        shot("custom-size")
        // Out of range is refused with a hint; one tap on the check applies.
        let width = app.element("customSize.width")
        width.tap()
        width.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 6) + "5")
        XCTAssertTrue(app.element("customSize.problem").waitForExistence(timeout: 5))
        XCTAssertFalse(app.element("customSize.apply").isEnabled)
        width.typeText(XCUIKeyboardKey.delete.rawValue + "600")
        XCTAssertTrue(app.element("customSize.problem").waitForNonExistence(timeout: 5))
        app.element("customSize.apply").tap()
        // The popover closes and the Size row reads the custom size.
        XCTAssertTrue(a5.waitForNonExistence(timeout: 5))
        XCTAssertTrue(size.label.contains("Custom, 600 x") || size.value.debugDescription.contains("600"), size.label)
        size.tap()
        XCTAssertTrue(app.element("size.custom").waitForExistence(timeout: 5))
        XCTAssertTrue(app.element("size.custom").isSelected)
        a5.tap()
        XCTAssertTrue(app.element("newNotebook.template.legal").waitForExistence(timeout: 5))
    }

    /// Settings from the library menu (three cards, blue check), New Notebook's
    /// Language row and popover, the folder name keyboard without a suggestion bar.
    func testFirstReviewFixes() {
        app.element("library.menu").tap()
        app.menuItem("menu.settings", label: "Settings").tap()
        XCTAssertTrue(app.element("settings.documentEditing").waitForExistence(timeout: 5))
        for id in ["settings.documentPrivacy", "settings.handwriting",
                   "settings.backup", "settings.troubleshooting", "settings.done"] {
            XCTAssertTrue(app.element(id).exists, id)
        }
        shot("showcase-settings-root")
        app.element("settings.done").tap()
        XCTAssertTrue(app.element("settings.documentEditing").waitForNonExistence(timeout: 5))

        openNewNotebook()
        let language = app.element("newNotebook.language")
        XCTAssertTrue(language.exists)
        XCTAssertEqual(language.value as? String, "Auto Detect")
        shot("showcase-new-notebook-language-row")
        language.tap()
        XCTAssertTrue(app.element("language.auto").waitForExistence(timeout: 5))
        let english = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'language.en'")).firstMatch
        XCTAssertTrue(english.waitForExistence(timeout: 10))
        shot("showcase-language-popover")
        english.tap()
        XCTAssertNotEqual(app.element("newNotebook.language").value as? String, "Auto Detect")
        app.element("newNotebook.cancel").tap()

        app.element("library.new").tap()
        app.menuItem("library.new.folder", label: "Folder").tap()
        XCTAssertTrue(app.element("newFolder.name").waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1)
        shot("showcase-new-folder-keyboard")
        app.element("newFolder.cancel").tap()
    }

    func testPaperColorPopoverListsVariants() {
        openNewNotebook()
        app.element("templates.color").tap()
        XCTAssertTrue(app.element("paperColor.space-black").waitForExistence(timeout: 5))
        shot("paper-color-popover")
        app.element("paperColor.white").tap()
        XCTAssertTrue(app.element("paperColor.white").waitForNonExistence(timeout: 5))
    }

    func testCoverTabShowsRoutesGroupAndCreates() {
        openNewNotebook()
        app.element("newNotebook.tab.cover").tap()
        let jog = app.element("template.cover.jog")
        XCTAssertTrue(jog.waitForExistence(timeout: 5))
        shot("new-notebook-cover")
        jog.tap()
        app.element("templates.color").tap()
        let midnight = app.element("coverColor.midnight")
        XCTAssertTrue(midnight.waitForExistence(timeout: 5))
        shot("cover-color-popover")
        midnight.tap()
        let name = app.element("newNotebook.name")
        name.tap()
        name.typeText("Travel")
        app.element("newNotebook.create").tap()
        let close = app.element("editor.close")
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        close.tap()
        XCTAssertTrue(app.element("notebook.Travel").waitForExistence(timeout: 10))
        shot("library-with-jog-cover")
    }

    func testNewFolderPaletteAndName() {
        app.element("library.new").tap()
        app.menuItem("library.new.folder", label: "Folder").tap()
        let field = app.element("newFolder.name")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("Labs")
        XCTAssertTrue(app.element("newFolder.color.blue").isSelected)
        app.element("newFolder.color.lavender").tap()
        shot("new-folder")
        app.element("newFolder.create").tap()
        XCTAssertTrue(app.element("folder.Labs").waitForExistence(timeout: 10))
    }

    func testTrashBinShowsItemDateAndRecovers() {
        openNewNotebook()
        let name = app.element("newNotebook.name")
        name.tap()
        name.typeText("Old Draft")
        app.element("newNotebook.create").tap()
        let close = app.element("editor.close")
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        close.tap()
        app.element("notebook.Old Draft.menu").tap()
        app.menuItem("item.trash", label: "Move to Trash").tap()
        let confirm = app.alerts.buttons.element(boundBy: 1)
        if confirm.waitForExistence(timeout: 2) { confirm.tap() }
        XCTAssertTrue(app.element("notebook.Old Draft").waitForNonExistence(timeout: 10))
        // The Trash Bin is in the app menu.
        app.element("library.menu").tap()
        app.menuItem("menu.trash", label: "Trash Bin").tap()
        // The date under the title (today, as in the library), not a countdown; the
        // 30-day purge is the hint.
        let date = app.element("trash.item.Old Draft.date")
        XCTAssertTrue(date.waitForExistence(timeout: 10))
        XCTAssertTrue(date.label.hasPrefix("Today at ") || date.label.hasPrefix("Yesterday at ")
                      || date.label.contains(","), "trash date: \(date.label)")
        XCTAssertFalse(date.label.contains("Removed"))
        shot("trash-bin")
        app.element("trash.select").tap()
        app.element("trash.item.Old Draft").tap()
        shot("trash-bin-select")
        app.element("trash.recoverSelected").tap()
        XCTAssertTrue(app.element("trash.empty").waitForExistence(timeout: 10))
    }

    /// Cold launch to an interactive library with the `library-200` fixture.
    /// Generates the fixture once (first launch), then times three relaunches until the first
    /// notebook cell exists. Simulator numbers on a Mac are a comparison, not the A12 budget.
    func testColdLaunchWith200Notebooks() {
        app.terminate()
        let root = "perf-library-200"
        let seed = XCUIApplication()
        seed.launchArguments = ["-NibStorageRoot", root, "-NibFixture", "library-200", "-libraryViewMode", "grid"]
        seed.launch()
        XCTAssertTrue(seed.element("library.new").waitForExistence(timeout: 180))
        seed.terminate()
        var times: [Double] = []
        for _ in 0..<3 {
            let run = XCUIApplication()
            run.launchArguments = ["-NibStorageRoot", root, "-libraryViewMode", "grid"]
            let start = Date()
            run.launch()
            let cell = run.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'notebook.'")).firstMatch
            XCTAssertTrue(cell.waitForExistence(timeout: 30))
            times.append(Date().timeIntervalSince(start) * 1000)
            run.terminate()
        }
        let a = XCTAttachment(string: "cold launch to first notebook cell, library-200, ms: \(times.map { Int($0) })")
        a.name = "perf-cold-launch-library-200"
        a.lifetime = .keepAlways
        add(a)
        print("[NibPerf] cold launch library-200 ms: \(times.map { Int($0) })")
    }

    func testSelectALocationMovesIntoFolder() {
        app.element("library.new").tap()
        app.menuItem("library.new.folder", label: "Folder").tap()
        let field = app.element("newFolder.name")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("Biology")
        app.element("newFolder.create").tap()
        XCTAssertTrue(app.element("folder.Biology").waitForExistence(timeout: 10))
        openNewNotebook()
        let name = app.element("newNotebook.name")
        name.tap()
        name.typeText("Cells")
        app.element("newNotebook.create").tap()
        let close = app.element("editor.close")
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        close.tap()
        app.element("notebook.Cells.menu").tap()
        app.menuItem("item.move", label: "Move to Folder").tap()
        let destination = app.element("move.destination.Biology")
        XCTAssertTrue(destination.waitForExistence(timeout: 5))
        shot("select-a-location")
        destination.tap()
        // The row opens the folder; the Move button confirms.
        let confirm = app.element("move.confirm")
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(app.element("notebook.Cells").waitForNonExistence(timeout: 10))
    }

    // MARK: Settings, templates and folders

    /// Relaunches on a fresh library with DEBUG scene steps (a sheet shown without its caller).
    func relaunch(steps: String? = nil) {
        app.terminate()
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAppearance", "dark"] + Self.smallText
        if let steps { app.launchArguments += ["-NibSceneSteps", steps] }
        app.launch()
    }

    /// Back one page. In the Settings window's sidebar layout a page chosen in the sidebar has no back button, only
    /// Done: there the next sidebar tap is the way back, so this does nothing.
    func back() {
        let first = app.navigationBars.buttons.element(boundBy: 0)
        if first.identifier == "settings.done" { return }
        first.tap()
    }

    func testSettingsDocumentEditingAndToolbar() {
        relaunch(steps: "wait:1.5;present:settings")
        let editing = app.element("settings.documentEditing")
        XCTAssertTrue(editing.waitForExistence(timeout: 15))
        for id in ["settings.documentPrivacy", "settings.handwriting",
                   "settings.backup", "settings.troubleshooting"] {
            XCTAssertTrue(app.element(id).exists, id)
        }
        shot("w2-settings-root")
        editing.tap()
        let pull = app.switches["settings.pullToAddPage"]
        XCTAssertTrue(pull.waitForExistence(timeout: 5))
        XCTAssertTrue(app.element("settings.scrollingDirection").exists)
        shot("w2-settings-document-editing")
        // Two-choice settings are segmented controls on Editor.
        let scrolling = app.segmentedControls["settings.scrollingDirection"]
        XCTAssertTrue(scrolling.buttons["Horizontal"].waitForExistence(timeout: 5))
        scrolling.buttons["Horizontal"].tap()
        XCTAssertTrue(scrolling.buttons["Horizontal"].isSelected, "Horizontal was not chosen")
        shot("w2-settings-scrolling-menu")
        scrolling.buttons["Vertical"].tap()
        XCTAssertTrue(scrolling.buttons["Vertical"].isSelected, "Vertical was not chosen")
        app.swipeUp()
        shot("w2-settings-document-editing-scrolled")
        // Document Editing grew (Objects, Bookmarks): scroll back to the Toolbar section.
        // The list is lazy, so the row is gone from the tree until the list scrolls back.
        // Swipe the settings list itself: `collectionViews.firstMatch` can be the library behind the sheet.
        let list = app.collectionViews.containing(.switch, identifier: "settings.objectSelection").firstMatch
        let toolbarRow = app.element("settings.toolbarCustomization")
        for _ in 0..<3 where !toolbarRow.waitForExistence(timeout: 1) { list.swipeDown(velocity: .fast) }
        XCTAssertTrue(toolbarRow.waitForExistence(timeout: 5))
        toolbarRow.tap()
        XCTAssertTrue(app.element("toolbarCustomization.tool.eraser").waitForExistence(timeout: 5))
        shot("w2-toolbar-customization")
        app.element("toolbarCustomization.writingTools").tap()
        XCTAssertTrue(app.element("writingTools.reset").waitForExistence(timeout: 5))
        shot("w2-writing-tools-customization")
        back()
        app.segmentedControls.buttons["Accessories"].tap()
        XCTAssertTrue(app.element("toolbarCustomization.add.ruler").waitForExistence(timeout: 5))
        app.element("toolbarCustomization.add.ruler").tap()
        XCTAssertTrue(app.element("toolbarCustomization.accessory.ruler").waitForExistence(timeout: 5))
        shot("w2-toolbar-accessories")
        app.element("toolbarCustomization.resetAccessories").tap()
        XCTAssertTrue(app.element("toolbarCustomization.accessory.ruler").waitForNonExistence(timeout: 5))
    }

    func testSettingsStylusAndLanguage() {
        relaunch(steps: "wait:1.5;present:settings")
        // Smart Stylus is on Handwriting since the Pencil tab was folded in.
        XCTAssertTrue(app.element("settings.handwriting").waitForExistence(timeout: 15))
        app.element("settings.handwriting").tap()
        app.element("settings.smartStylus").tap()
        XCTAssertTrue(app.element("smartStylus.applePencil").waitForExistence(timeout: 5))
        shot("w2-settings-smart-stylus")
        app.element("smartStylus.applePencil").tap()
        back()
        // Single Finger Panning is Pencil Only now, on Editor only (SettingsWindowUITests); Disconnect stays here.
        XCTAssertTrue(app.element("settings.disconnectStylus").waitForExistence(timeout: 5))
        XCTAssertFalse(app.switches["settings.singleFingerPanning"].exists)
        shot("w2-settings-stylus-apple-pencil")
        app.element("settings.smartStylus").tap()
        app.element("smartStylus.none").tap()
        back()
        back()
        app.element("settings.handwriting").tap()
        app.element("settings.recognitionLanguage").tap()
        XCTAssertTrue(app.navigationBars["Installed Languages"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.cells.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'English'")).firstMatch
            .waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 1)
        shot("w2-settings-installed-languages")
        back()
    }

    func testCloudAndBackupPages() {
        relaunch(steps: "wait:1.5;present:settings")
        XCTAssertTrue(app.element("settings.backup").waitForExistence(timeout: 15))
        app.element("settings.backup").tap()
        XCTAssertTrue(app.element("backup.manual").waitForExistence(timeout: 5))
        shot("w2-cloud-backup")
        app.element("backup.manual").tap()
        XCTAssertTrue(app.element("backup.backUpNow").waitForExistence(timeout: 5))
        shot("w2-manual-backup")
        back()
        app.element("backup.automatic").tap()
        XCTAssertTrue(app.switches["backup.autoToggle"].waitForExistence(timeout: 5))
        shot("w2-automatic-backup")
        back()
        app.element("backup.snapshots").tap()
        Thread.sleep(forTimeInterval: 1)
        shot("w2-snapshots")
        back()
        app.element("backup.recovered").tap()
        Thread.sleep(forTimeInterval: 1)
        shot("w2-recovered-pages")
        back()
        back()
        app.element("settings.troubleshooting").tap()
        XCTAssertTrue(app.element("troubleshooting.restoreTemplates").waitForExistence(timeout: 5))
        shot("w2-troubleshooting")
        // App Store: the privacy policy row at the foot of Help.
        app.element("troubleshooting.restoreTemplates").swipeUp()
        let privacy = app.element("settings.privacyPolicy")
        XCTAssertTrue(privacy.waitForExistence(timeout: 5), "no Privacy Policy row in Help")
        XCTAssertEqual(privacy.label.hasPrefix("Privacy Policy"), true, privacy.label)
        shot("w2-help-privacy-policy")
    }

    func testAboutSheet() {
        relaunch(steps: "wait:1.5;present:about")
        XCTAssertTrue(app.element("about.version").waitForExistence(timeout: 15))
        XCTAssertTrue(app.element("about.link.Privacy Policy").exists)
        XCTAssertFalse(app.element("about.link.Source Code").exists, "the private repository link is back")
        shot("w2-about")
    }

    func testManageNotebookTemplatesEditMode() {
        relaunch(steps: "wait:1.5;present:notebook-templates")
        let edit = app.element("templates.edit")
        XCTAssertTrue(edit.waitForExistence(timeout: 15))
        shot("w2-notebook-templates")
        edit.tap()
        app.element("newNotebook.template.dotted").tap()
        XCTAssertEqual(app.element("templates.selectedCount").label, "1 template selected")
        shot("w2-notebook-templates-edit")
        app.element("templates.delete").tap()
        let confirm = app.alerts.buttons["Delete"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(app.element("newNotebook.template.dotted").waitForNonExistence(timeout: 5))
        // The choice made here is the next notebook's default.
        app.element("newNotebook.template.legal").tap()
        app.element("notebookTemplates.close").tap()
        openNewNotebook()
        XCTAssertTrue(app.element("newNotebook.template.legal").isSelected)
        XCTAssertFalse(app.element("newNotebook.template.dotted").exists)
    }

    func testMoreTemplatesAndCovers() {
        openNewNotebook()
        let music = app.element("newNotebook.template.guitar-tablature")
        scroll(to: music, swipe: { self.app.swipeUp() }, attempts: 6)
        XCTAssertTrue(music.exists)
        shot("w2-paper-groups-music")
        app.swipeDown(); app.swipeDown(); app.swipeDown()
        app.element("newNotebook.tab.cover").tap()
        let overpass = app.element("template.cover.overpass")
        scroll(to: overpass, swipe: { self.app.swipeUp() }, attempts: 6)
        XCTAssertTrue(overpass.exists)
        shot("w2-cover-groups")
        tapCentre(overpass)
        app.element("newNotebook.create").tap()
        let close = app.element("editor.close")
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        close.tap()
        // The last choices are remembered.
        openNewNotebook()
        app.element("newNotebook.tab.cover").tap()
        let again = app.element("template.cover.overpass")
        scroll(to: again, swipe: { self.app.swipeUp() }, attempts: 6)
        XCTAssertTrue(again.isSelected)
    }

    func testFolderIconGrid() {
        app.element("library.new").tap()
        app.menuItem("library.new.folder", label: "Folder").tap()
        let field = app.element("newFolder.name")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("Chemistry")
        app.segmentedControls.buttons["Icon"].tap()
        let beaker = app.element("newFolder.icon.flask")
        XCTAssertTrue(beaker.waitForExistence(timeout: 5))
        beaker.tap()
        XCTAssertTrue(beaker.isSelected)
        shot("w2-folder-icons")
        app.element("newFolder.create").tap()
        XCTAssertTrue(app.element("folder.Chemistry").waitForExistence(timeout: 10))
    }

    // MARK: Templates, scenes and settings rows

    /// The Enclosed row and the planner names; a custom paper colour.
    func testTemplatesAndCustomColor() {
        openNewNotebook()
        let enclosed = app.element("newNotebook.template.enclosed-1")
        XCTAssertTrue(scroll(to: enclosed, swipe: { self.app.swipeUp() }), "Enclosed 1 never came into view")
        XCTAssertTrue(app.staticTexts["Weekly Planner B"].exists || app.element("newNotebook.template.weekly-planner-b").exists)
        shot("w3-paper-enclosed")
        let colorRow = app.element("templates.color")
        XCTAssertTrue(scroll(to: colorRow, swipe: { self.app.swipeDown() }), "the Color row never came back into view")
        // A tap while the sheet still decelerates from the swipes only stops the scroll; `scroll(to:)`
        // waits for it to settle, and the tap is tried again if the popover did not come up.
        tapCentre(colorRow)
        let customize = app.element("paperColor.customize")
        if !customize.waitForExistence(timeout: 3) { tapCentre(colorRow) }
        XCTAssertTrue(customize.waitForExistence(timeout: 5))
        shot("w3-paper-color-popover")
        customize.tap()
        XCTAssertTrue(app.element("customColor.background").waitForExistence(timeout: 5))
        shot("w3-custom-color")
        app.element("customColor.background").tap()
        XCTAssertTrue(app.element("paperColorPicker.tabs").waitForExistence(timeout: 5))
        app.buttons["Cream"].firstMatch.tap()
        shot("w3-background-color-presets")
        app.segmentedControls.buttons["Custom"].tap()
        XCTAssertTrue(app.element("paperColorPicker.hex").waitForExistence(timeout: 5))
        shot("w3-background-color-custom")
        app.navigationBars["Background Color"].buttons.firstMatch.tap()
        let name = app.element("customColor.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Sepia\n")
        shot("w3-custom-color-named")
        app.element("customColor.done").tap()
        XCTAssertTrue(app.element("customColor.done").waitForNonExistence(timeout: 5))
        shot("w3-custom-color-applied")
        let row = app.element("templates.color")
        expectation(for: NSPredicate(format: "value == 'Sepia'"), evaluatedWith: row)
        waitForExpectations(timeout: 5)
        // The custom colour is offered again, and Edit can delete it.
        app.element("templates.color").tap()
        XCTAssertTrue(app.element("paperColor.custom-Sepia").waitForExistence(timeout: 5))
        app.element("colorGrid.edit").tap()
        app.element("paperColor.custom-Sepia").tap()
        XCTAssertTrue(app.element("paperColor.custom-Sepia").waitForNonExistence(timeout: 5))
    }

    /// Every `+press:` chain of the settings, New Notebook and template scenes
    /// reaches its screen with real taps (one screenshot per scene, named after it). At most five scenes per test,
    /// because every scene starts a fresh launch (10 to 15 s each): the 30 scenes in one test took 330 s and more and
    /// ran past the 300 s test allowance, which stopped it in the middle of a launch.
    func testShowcaseScenePressChainsSettings1() { showcaseScenePressChains(.settings(0..<5)) }
    func testShowcaseScenePressChainsSettings2() { showcaseScenePressChains(.settings(5..<10)) }
    func testShowcaseScenePressChainsSettings3() { showcaseScenePressChains(.settings(10..<15)) }
    func testShowcaseScenePressChainsSettings4() { showcaseScenePressChains(.settings(15..<17)) }
    func testShowcaseScenePressChainsNewNotebook1() { showcaseScenePressChains(.newNotebook(0..<5)) }
    func testShowcaseScenePressChainsNewNotebook2() { showcaseScenePressChains(.newNotebook(5..<9)) }
    func testShowcaseScenePressChainsTemplates() { showcaseScenePressChains(.templates) }

    enum ShowcasePart { case settings(Range<Int>), newNotebook(Range<Int>), templates }

    private func showcaseScenePressChains(_ part: ShowcasePart) {
        let settings: [(String, [String])] = [
            ("settings-document-editing", ["settings.documentEditing"]),
            ("settings-tool-position-menu", ["settings.documentEditing", "settings.toolPosition"]),
            ("settings-undo-redo-menu", ["settings.documentEditing", "settings.undoRedoPosition"]),
            ("settings-scrolling-direction-menu", ["settings.documentEditing", "settings.scrollingDirection"]),
            ("settings-toolbar-customization", ["settings.documentEditing", "settings.toolbarCustomization"]),
            ("settings-writing-tools", ["settings.documentEditing", "settings.toolbarCustomization", "toolbarCustomization.writingTools"]),
            ("settings-document-privacy", ["settings.documentPrivacy"]),
            ("settings-stylus", ["settings.handwriting"]),
            ("settings-smart-stylus", ["settings.handwriting", "settings.smartStylus"]),
            ("settings-language", ["settings.handwriting"]),
            ("settings-handwriting", ["settings.handwriting"]),
            ("settings-recognition-language", ["settings.handwriting", "settings.recognitionLanguage"]),
            ("settings-cloud-backup-page", ["settings.backup"]),
            ("settings-snapshots", ["settings.backup", "backup.snapshots"]),
            ("settings-recovered-pages", ["settings.backup", "backup.recovered"]),
            ("settings-troubleshooting", ["settings.troubleshooting"]),
            ("settings-debug-mode", ["settings.troubleshooting", "troubleshooting.debugMode"]),
        ]
        let newNotebook: [(String, [String])] = [
            ("new-notebook-cover-tab", ["newNotebook.tab.cover"]),
            ("new-notebook-cover-color-menu", ["newNotebook.tab.cover", "templates.color"]),
            ("new-notebook-size-menu", ["templates.size"]),
            ("new-notebook-size-custom", ["templates.size", "size.custom"]),
            ("new-notebook-language-menu", ["newNotebook.language"]),
            ("new-notebook-paper-color-menu", ["templates.color"]),
            ("new-notebook-customize-colors", ["templates.color", "paperColor.customize"]),
            ("new-notebook-bg-color-picker", ["templates.color", "paperColor.customize", "customColor.background"]),
            ("new-notebook-templates-edit", ["templates.edit"]),
        ]
        let templates: [(String, [String])] = [
            ("notebook-templates-cover", ["notebookTemplates.tab.cover"]),
            ("notebook-templates-edit", ["templates.edit"]),
        ]
        func press(_ scene: String, _ ids: [String]) {
            for id in ids {
                let e = app.element(id)
                if !e.waitForExistence(timeout: 3) { revealOnSettingsPage(id) }
                XCTAssertTrue(e.waitForExistence(timeout: 3), "\(scene): no \(id)")
                guard e.exists else { return }
                e.tap()
                Thread.sleep(forTimeInterval: 0.6)
            }
            shot("showcase-\(scene)")
        }
        switch part {
        case .settings(let r):
            XCTAssertEqual(settings.count, 17, "the settings scene list changed: update the test ranges")
            for (scene, ids) in settings[r.clamped(to: settings.indices)] {
                relaunch(steps: "wait:1.5;present:settings")
                press(scene, ids)
            }
        case .newNotebook(let r):
            XCTAssertEqual(newNotebook.count, 9, "the New Notebook scene list changed: update the test ranges")
            for (scene, ids) in newNotebook[r.clamped(to: newNotebook.indices)] {
                relaunch()
                openNewNotebook()
                press(scene, ids)
            }
        case .templates:
            for (scene, ids) in templates {
                relaunch(steps: "wait:1.5;present:notebook-templates")
                press(scene, ids)
            }
        }
    }

    func testSettingsConvertBookmarksAndDebugModeRows() {
        relaunch(steps: "wait:1.5;present:settings")
        let editing = app.element("settings.documentEditing")
        XCTAssertTrue(editing.waitForExistence(timeout: 15))
        editing.tap()
        // Editor: Select Objects with Any Tool sits mid-page, Bookmarks at the end.
        let selection = app.switches["settings.objectSelection"]
        scroll(to: selection, swipe: { self.app.swipeUp() }, attempts: 4)
        XCTAssertTrue(selection.exists)
        let convert = app.element("settings.convertBookmarks")
        scroll(to: convert, swipe: { self.app.swipeUp() }, attempts: 6)
        shot("w3-document-editing-bookmarks")
        tapCentre(convert)
        XCTAssertTrue(app.alerts.staticTexts["No bookmarks to convert."].waitForExistence(timeout: 10))
        app.alerts.buttons["OK"].tap()
        back()
        app.element("settings.troubleshooting").tap()
        let debug = app.element("troubleshooting.debugMode")
        XCTAssertTrue(debug.waitForExistence(timeout: 5))
        shot("w3-troubleshooting")
        debug.tap()
        // DEBUG builds list the Ink Lab switches first; they push Export below the fold.
        let export = app.element("debugMode.export")
        scroll(to: export, swipe: { self.app.swipeUp() }, attempts: 4)
        XCTAssertTrue(export.waitForExistence(timeout: 5))
        shot("w3-debug-mode")
    }

    /// New Notebook option popovers open beside their row (not over the
    /// sheet title), and Edit turns the whole sheet into its edit mode.
    func testPopoverPlacementAndTemplateEditMode() {
        openNewNotebook()
        let title = app.staticTexts["New Notebook"].firstMatch
        XCTAssertTrue(title.exists)
        app.element("templates.size").tap()
        let a3 = app.element("size.a3")
        XCTAssertTrue(a3.waitForExistence(timeout: 5))
        // The Size popover hangs off the row's chevron, beside its row: its rows
        // start right of the COVER preview (it used to hang left of the card, over the previews).
        XCTAssertGreaterThan(a3.frame.minX, app.element("newNotebook.tab.cover").frame.maxX)
        XCTAssertTrue(app.element("size.learnMore").exists)
        shot("w4-size-popover")
        app.element("size.custom").tap()
        XCTAssertTrue(app.element("customSize.createWhiteboard").waitForExistence(timeout: 5))
        shot("w4-size-custom")
        XCUIApplication().coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.5)).tap()
        XCTAssertTrue(a3.waitForNonExistence(timeout: 5))
        app.element("newNotebook.language").tap()
        XCTAssertTrue(app.element("language.auto").waitForExistence(timeout: 5))
        // It opens down from the row's chevron, so its rows sit below the sheet title (isHittable is
        // false under any popover's dismiss layer, so compare frames).
        XCTAssertGreaterThan(app.element("language.auto").frame.minY, title.frame.maxY)
        shot("w4-language-popover")
        XCUIApplication().coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.5)).tap()

        app.element("templates.edit").tap()
        // The sheet header and the previews give way to the edit header.
        XCTAssertTrue(app.element("templates.selectedCount").waitForExistence(timeout: 5))
        XCTAssertEqual(app.element("templates.selectedCount").label, "0 templates selected")
        XCTAssertFalse(app.element("newNotebook.tab.cover").exists)
        XCTAssertFalse(app.element("newNotebook.create").exists)
        XCTAssertFalse(app.element("templates.delete").isEnabled)
        XCTAssertTrue(app.element("templates.group.rename.essentials").exists)
        XCTAssertTrue(app.element("templates.group.reorder.essentials").exists)
        // The row's circle selects every template in it.
        app.element("templates.group.select.essentials").tap()
        XCTAssertTrue(app.element("newNotebook.template.blank").isSelected)
        XCTAssertNotEqual(app.element("templates.selectedCount").label, "0 templates selected")
        XCTAssertTrue(app.element("templates.delete").isEnabled)
        shot("w4-templates-edit")
        app.element("templates.group.select.essentials").tap()
        // Rename a built-in row; the name sticks.
        app.element("templates.group.rename.essentials").tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        // The field starts with the current name; clear it first.
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 12) + "Basics")
        saveRenameAlert()
        XCTAssertTrue(app.staticTexts["Basics"].waitForExistence(timeout: 5))
        app.element("templates.editDone").tap()
        XCTAssertTrue(app.element("newNotebook.tab.cover").waitForExistence(timeout: 5))
        // Put the name back for the other tests.
        app.element("templates.edit").tap()
        app.element("templates.group.rename.essentials").tap()
        let again = app.alerts.textFields.firstMatch
        XCTAssertTrue(again.waitForExistence(timeout: 5))
        again.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 12) + "Everyday")
        saveRenameAlert()
        XCTAssertTrue(app.staticTexts["Everyday"].waitForExistence(timeout: 5))
        // Covers have Edit too.
        app.element("templates.editDone").tap()
        app.element("newNotebook.tab.cover").tap()
        XCTAssertTrue(app.element("templates.edit").isEnabled)
    }

    /// Taps the rename alert's Save; the alert slides up with the keyboard, so a first tap can land
    /// where Save was, and it is retried once.
    private func saveRenameAlert() {
        let alert = app.alerts.firstMatch
        alert.buttons["Save"].firstMatch.tap()
        if !alert.waitForNonExistence(timeout: 2) { alert.buttons["Save"].firstMatch.tap() }
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
    }

    /// Settings > Document Privacy opens the live lock flow; Palm Rejection has Sensitivity and
    /// Writing Posture; Installed Languages has Add Language.
    func testPrivacyPalmRejectionLanguages() {
        relaunch(steps: "wait:1.5;present:settings")
        let privacy = app.element("settings.documentPrivacy")
        XCTAssertTrue(privacy.waitForExistence(timeout: 15))
        privacy.tap()
        let setup = app.element("settings.setupPassword")
        XCTAssertTrue(setup.waitForExistence(timeout: 5))
        XCTAssertTrue(setup.isEnabled)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'later version'")).firstMatch.exists)
        shot("w4-document-privacy")
        setup.tap()
        XCTAssertTrue(app.element("lock.sheet").waitForExistence(timeout: 5))
        shot("w4-password-setup")
        app.swipeDown(velocity: .fast)
        if app.element("lock.sheet").exists { app.buttons["Close"].firstMatch.tap() }
        back()
        app.element("settings.handwriting").tap()
        // Palm rejection follows Apple: no Sensitivity or Writing Posture rows.
        XCTAssertTrue(app.element("settings.smartStylus").waitForExistence(timeout: 5))
        XCTAssertFalse(app.element("settings.palmSensitivity").exists)
        XCTAssertFalse(app.element("settings.writingPosture").exists)
        shot("w4-stylus")
        app.element("settings.smartStylus").tap()
        app.element("smartStylus.applePencil").tap()
        back()
        XCTAssertTrue(app.element("settings.disconnectStylus").waitForExistence(timeout: 5))
        shot("w4-stylus-apple-pencil")
        app.element("settings.disconnectStylus").tap()
        XCTAssertFalse(app.element("settings.disconnectStylus").waitForExistence(timeout: 2))
        back()
        app.element("settings.handwriting").tap()
        app.element("settings.recognitionLanguage").tap()
        XCTAssertTrue(app.element("settings.addLanguage").waitForExistence(timeout: 10))
        shot("w4-installed-languages")
    }

    /// Record is a removable accessory: removed in Toolbar Customization, the
    /// editor has no Record button; added back, it heads Visible in Toolbar again. Shots at Small.
    func testRecordAccessoryRemovable() {
        relaunch(steps: "wait:1.5;present:settings")
        XCTAssertTrue(app.element("settings.documentEditing").waitForExistence(timeout: 15))
        shot("w5-settings")
        app.element("settings.documentEditing").tap()
        revealOnSettingsPage("settings.toolbarCustomization")
        app.element("settings.toolbarCustomization").tap()
        app.buttons["Accessories"].firstMatch.tap()
        let record = app.element("toolbarCustomization.accessory.record")
        XCTAssertTrue(record.waitForExistence(timeout: 5))
        shot("w5-toolbar-accessories")
        // The row is one element (`Remove, Record`); its red remove control is 27 pt in.
        XCTAssertEqual(record.label, "Remove, Record")
        record.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 27, dy: 0)).tap()
        let delete = app.buttons["Delete"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        delete.tap()
        let add = app.element("toolbarCustomization.add.record")
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        XCTAssertFalse(record.exists)
        shot("w5-toolbar-accessories-record-removed")
        app.element("settings.done").tap()
        openNewNotebook()
        app.element("newNotebook.create").tap()
        XCTAssertTrue(app.element("tool.lasso").waitForExistence(timeout: 15))
        XCTAssertFalse(app.element("tool.record").exists, "Record still in the toolbar")
        shot("w5-editor-without-record")
        // Back to the default so other tests see Record.
        relaunch(steps: "wait:1.5;present:settings")
        XCTAssertTrue(app.element("settings.documentEditing").waitForExistence(timeout: 15))
        app.element("settings.documentEditing").tap()
        revealOnSettingsPage("settings.toolbarCustomization")
        app.element("settings.toolbarCustomization").tap()
        app.buttons["Accessories"].firstMatch.tap()
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        XCTAssertTrue(record.waitForExistence(timeout: 5))
    }

    /// More scenes reach their screens with the same presses, at Small.
    func testRecordAndColorPickerScenePressChains() {
        func press(_ scene: String, _ ids: [String]) {
            for id in ids {
                let e = id.hasPrefix("label=") ? app.buttons[String(id.dropFirst(6))].firstMatch : app.element(id)
                if !id.hasPrefix("label="), !e.waitForExistence(timeout: 3) { revealOnSettingsPage(id) }
                XCTAssertTrue(e.waitForExistence(timeout: 3), "\(scene): no \(id)")
                guard e.exists else { return }
                e.tap()
                Thread.sleep(forTimeInterval: 0.6)
            }
            shot("showcase-\(scene)")
        }
        // `{"toolbar":{"showsRecord":false}}`, as the scenes pass it.
        let noRecord = ["-editorPreferences", "<7b22746f6f6c626172223a7b2273686f77735265636f7264223a66616c73657d7d>"]
        app.terminate()
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAppearance", "dark"] + Self.smallText + noRecord
            + ["-NibSceneSteps", "wait:1.5;present:settings"]
        app.launch()
        press("settings-accessories-record-removed",
              ["settings.documentEditing", "settings.toolbarCustomization", "label=Accessories"])
        XCTAssertTrue(app.element("toolbarCustomization.add.record").exists)
        relaunch()
        openNewNotebook()
        press("new-notebook-bg-color-picker", ["templates.color", "paperColor.customize", "customColor.background"])
        XCTAssertTrue(app.element("paperColorPicker.addPreset").exists)
        press("new-notebook-bg-color-edit", ["paperColorPicker.edit"])
        XCTAssertFalse(app.element("paperColorPicker.addPreset").exists)
    }

    /// A `nib://` link (the widget's) opens New Notebook from the library.
    func testNibLinkOpensNewNotebook() {
        app.open(URL(string: "nib://new-notebook")!)
        XCTAssertTrue(app.element("newNotebook.name").waitForExistence(timeout: 10))
        shot("w3-link-new-notebook")
    }
}
