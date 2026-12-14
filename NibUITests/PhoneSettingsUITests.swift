import XCTest

/// Settings, the first run and the board row menu at iPhone width, checked on the iPad simulator like the
/// other phone slices (`PhoneBoardUITests`): `-NibPhoneLayout` takes the iPhone's layout, `-NibNarrowWindow <w>` pins
/// the window to 375 or 430 pt (landscape, so 834 pt tall) and `-NibNoInkInput YES` turns ink input off, as on a phone.
/// Every settings page and onboarding step stays inside the window with each control reachable; the settings that only
/// serve drawing are gone; the board row menu is a compact popover. The iPad's Settings, a narrow iPad window
/// included, keep every row. Screenshots go to `build/phone-shots/` in the checkout (`TEST_RUNNER_NIB_REPO`), turned
/// upright and cropped to the window.
@MainActor
final class PhoneSettingsUITests: XCTestCase {
    var app: XCUIApplication!
    /// The narrow window as launched: the app's window reads as zero while the onboarding cover is up.
    private var launchedWidth: CGFloat?

    /// The app's window, or the narrow window it was launched into when the query reads zero.
    private var windowFrame: CGRect {
        let f = app.windows.firstMatch.frame
        if f.width > 0 { return f }
        return CGRect(x: 0, y: 0, width: launchedWidth ?? 1210, height: 834)
    }

    /// The least top edge of the onboarding corner controls: 16 pt under the status bar (24 pt on the iPad the narrow
    /// window stands in), under the iPhone 18 Pro's 62 pt top safe area in portrait, 16 pt from the top in landscape
    /// (no status bar there).
    private static var cornerTop: CGFloat {
        guard PhoneRun.isPhone else { return 24 + 16 }
        return PhoneRun.isLandscape ? 16 : 62 + 16
    }

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = PhoneRun.orientation
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testPhoneSettingsAt375() { settingsWalk(width: 375) }
    func testPhoneSettingsAt430() { settingsWalk(width: 430) }
    func testPhoneOnboardingAt375() { onboardingWalk(width: 375) }
    func testPhoneOnboardingAt430() { onboardingWalk(width: 430) }
    func testPhoneBoardMenuAt375() { boardMenu(width: 375) }
    func testPhoneBoardMenuAt430() { boardMenu(width: 430) }

    /// The editor's Editor Settings link (`EditorSettingsLinks.show`) opens the same full-width sheet, with This
    /// Notebook's lock and without the ink rows.
    func testPhoneSettingsFromTheEditorAt375() {
        launch(width: 375, extra: ["-NibTestHooks", "-NibOpenNotebook", "Biology", "-NibSceneSteps", "wait:4;present:settings-editor"],
               library: false)
        XCTAssertTrue(app.navigationBars["Editor"].waitForExistence(timeout: 45), "Settings did not open on Editor")
        settle(1.5)
        save("settings-375-20-from-editor")
        let window = windowFrame
        let list = item("settings.editor.list")
        if !(PhoneRun.isPhone && PhoneRun.isLandscape) {
            XCTAssertEqual(list.frame.width, window.width, accuracy: 1, "the editor's Settings is not the window's width")
        }
        checkReachable("settings.lockNotebook")
        checkReachable("settings.done")
        checkAllInside("Settings from the editor")
        for id in Self.inkOnly + Self.phoneNoOps {
            scroll(to: item(id), in: list)
            XCTAssertFalse(item(id).exists, "\(id) shows on the phone")
        }
    }

    /// The largest text size: the root list and Editor keep every title whole inside the window.
    func testPhoneSettingsLargestTextAt375() {
        launch(width: 375, textSize: "UICTContentSizeCategoryAccessibilityXXXL")
        openSettings()
        save("settings-375-21-largest-root")
        checkAllInside("the root list at the largest text")
        open("settings.documentEditing", title: "Editor")
        save("settings-375-22-largest-editor")
        let editor = item("settings.editor.list")
        for id in ["settings.scrollingDirection", "settings.undoRedoPosition", "settings.openAsTabs"] {
            // Text Size and the two font rows put Undo and Redo past ten moves at this size.
            scroll(to: item(id), in: editor, swipes: 30)
            // A row several lines tall may run past the window's bottom until scrolled; its width must fit.
            XCTAssertTrue(item(id).exists && item(id).isHittable, "\(id) is not reachable at the largest text")
            let f = item(id).frame
            let w = PhoneRun.isPhone ? app.windows.firstMatch.frame.width : 375
            XCTAssertTrue(f.minX >= -0.5 && f.maxX <= w + 0.5, "\(id) at \(f) runs past the window at the largest text")
            checkAllInside("Editor at \(id), largest text")
        }
        save("settings-375-23-largest-editor-end")
    }

    /// The settings the phone hides without ink input.
    static let inkOnly = ["settings.singleFingerPanning", "settings.hoverShadow", "settings.editor.pencilAndTouch",
                          "settings.zoomAutoAdvance"]
    /// Choices that do nothing in the phone's layout (one bottom row, the list always covering from the leading edge).
    static let phoneNoOps = ["settings.toolPosition", "settings.sidebarPosition"]

    // MARK: Settings

    private func settingsWalk(width: Int) {
        launch(width: width)
        let tag = "settings-\(width)"
        openSettings()
        save("\(tag)-01-root")
        let window = windowFrame
        if !PhoneRun.isPhone { XCTAssertEqual(window.width, CGFloat(width), accuracy: 1, "the window is not \(width) pt wide") }
        // A phone held landscape shows Settings as a sidebar beside the page; this walk is written for one column.
        if PhoneRun.isPhone && PhoneRun.isLandscape { return }
        // The sheet is the window's width (a form sheet sized to the window less 80 pt left 295 pt at 375).
        let root = app.collectionViews.firstMatch
        XCTAssertEqual(root.frame.width, window.width, accuracy: 1, "Settings is \(Int(root.frame.width)) pt in a \(width) pt window")
        for id in ["settings.documentEditing", "settings.handwriting", "settings.documentPrivacy", "settings.backup",
                   "settings.troubleshooting", "settings.done"] {
            checkReachable(id)
        }
        checkAllInside("the root list")

        // Editor: every row reachable, nothing past the window, the ink and phone no-op rows gone.
        open("settings.documentEditing", title: "Editor")
        save("\(tag)-02-editor")
        let editor = item("settings.editor.list")
        for id in ["settings.scrollingDirection", "settings.pullToAddPage", "settings.showPageNumber", "settings.alignObjects",
                   "settings.objectSelection", "settings.resolvedComments", "settings.toolbarCustomization",
                   "settings.undoRedoPosition", "settings.automaticScreenLock", "settings.statusBar",
                   "settings.openImported", "settings.openAsTabs", "settings.convertBookmarks"] {
            scroll(to: item(id), in: editor)
            checkReachable(id)
            checkAllInside("Editor at \(id)")
        }
        save("\(tag)-03-editor-end")
        for id in Self.inkOnly + Self.phoneNoOps {
            XCTAssertFalse(item(id).exists, "\(id) shows on the phone")
        }
        XCTAssertFalse(app.staticTexts["Pencil and Fingers"].exists, "the Pencil and Fingers header shows on the phone")
        XCTAssertFalse(app.staticTexts["Zoom Window"].exists, "the Zoom Window header shows on the phone")

        // Customize Toolbar: the Tools / Accessories picker inside the card; no Writing, Eraser, Zoom Window or Ruler.
        scroll(to: item("settings.toolbarCustomization"), in: editor, up: true)
        open("settings.toolbarCustomization", title: "Toolbar Customization")
        save("\(tag)-04-toolbar-tools")
        checkReachable("toolbarCustomization.tab")
        let picker = item("toolbarCustomization.tab").frame
        XCTAssertLessThanOrEqual(picker.width, window.width - 32 + 0.5, "the picker runs past the card")
        checkAllInside("Toolbar Customization > Tools")
        for id in ["toolbarCustomization.tool.writing", "toolbarCustomization.tool.eraser", "toolbarCustomization.writingTools",
                   "toolbarCustomization.add.writing", "toolbarCustomization.add.eraser"] {
            XCTAssertFalse(item(id).exists, "\(id) shows without ink input")
        }
        XCTAssertTrue(item("toolbarCustomization.tool.text").exists, "Text left Toolbar Customization")
        app.segmentedControls["toolbarCustomization.tab"].buttons["Accessories"].tap()
        settle(0.8)
        save("\(tag)-05-toolbar-accessories")
        checkAllInside("Toolbar Customization > Accessories")
        for id in ["toolbarCustomization.accessory.zoomWindow", "toolbarCustomization.accessory.ruler",
                   "toolbarCustomization.add.zoomWindow", "toolbarCustomization.add.ruler"] {
            XCTAssertFalse(item(id).exists, "\(id) shows without ink input")
        }
        checkReachable("toolbarCustomization.add.timeKeeper")
        scroll(to: item("toolbarCustomization.resetAccessories"), in: app.collectionViews.firstMatch)
        checkReachable("toolbarCustomization.resetAccessories")
        back()
        back()

        // Handwriting: no Stylus section; the language page and its rows fit.
        open("settings.handwriting", title: "Handwriting")
        save("\(tag)-06-handwriting")
        XCTAssertFalse(item("settings.smartStylus").exists, "Smart Stylus shows on the phone")
        XCTAssertFalse(item("settings.disconnectStylus").exists, "Disconnect Apple Pencil shows on the phone")
        for id in ["settings.recognitionLanguage", "settings.indexHandwriting"] { checkReachable(id) }
        checkAllInside("Handwriting")
        open("settings.recognitionLanguage", title: "Installed Languages")
        settle(1.5)
        save("\(tag)-07-languages")
        checkReachable("settings.addLanguage")
        // The menu row's label is one element without its own hit point; reachable means a tap on it opens the menu.
        let language = item("settings.defaultLanguage")
        XCTAssertTrue(language.exists, "Default Language for New Documents is missing")
        checkInside(language, "settings.defaultLanguage")
        language.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        settle(1)
        let english = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "English (US)"))
        XCTAssertGreaterThanOrEqual(english.count, 2, "the Default Language menu did not open")
        save("\(tag)-07b-language-menu")
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 30, dy: window.maxY - 60)).tap()
        settle(1)
        checkAllInside("Installed Languages")
        open("settings.addLanguage", title: "Add Language")
        save("\(tag)-08-add-language")
        checkAllInside("Add Language")
        back()
        back()
        back()

        // Privacy.
        open("settings.documentPrivacy", title: "Privacy")
        save("\(tag)-09-privacy")
        checkReachable("settings.setupPassword")
        checkReachable("settings.passwordLearnMore")
        checkAllInside("Privacy")
        item("settings.passwordLearnMore").tap()
        XCTAssertTrue(app.navigationBars["Password Protection"].waitForExistence(timeout: 5), "Learn more did not open")
        settle(0.8)
        save("\(tag)-10-password-info")
        checkAllInside("Password Protection")
        back()
        back()

        // Storage and the pages it pushes.
        open("settings.backup", title: "Storage")
        save("\(tag)-11-storage")
        let storage = app.collectionViews.firstMatch
        for id in ["backup.storage", "backup.manual", "backup.automatic", "settings.libraryImport", "backup.snapshots",
                   "backup.recovered"] {
            scroll(to: item(id), in: storage)
            checkReachable(id)
        }
        checkAllInside("Storage")
        for (id, title, n) in [("backup.manual", "Manual Backup", 12), ("backup.automatic", "Automatic Backup", 13),
                               ("backup.snapshots", "Snapshots", 14), ("backup.recovered", "Recovered Pages", 15),
                               ("settings.libraryImport", ImportTexts.importTitle, 16),
                               ("backup.storage", "Storage", 17)] {
            scroll(to: item(id), in: app.collectionViews.firstMatch)
            item(id).tap()
            settle(1.2)
            if id != "backup.storage" {
                XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5), "\(title) did not open")
            }
            save("\(tag)-\(n)-\(id.replacingOccurrences(of: ".", with: "-"))")
            checkAllInside(title)
            back()
        }
        back()

        // Help and Debug Mode.
        open("settings.troubleshooting", title: "Help")
        save("\(tag)-18-help")
        let help = app.collectionViews.firstMatch
        for id in ["settings.tipsEnabled", "troubleshooting.restoreTemplates", "troubleshooting.thumbnails",
                   "troubleshooting.restoreLessons", "troubleshooting.debugMode", "settings.privacyPolicy"] {
            scroll(to: item(id), in: help)
            checkReachable(id)
        }
        checkAllInside("Help")
        open("troubleshooting.debugMode", title: "Debug Mode")
        save("\(tag)-19-debug-mode")
        checkReachable("debugMode.toggle")
        checkAllInside("Debug Mode")
        back()
        back()

        // Done closes the sheet.
        item("settings.done").tap()
        XCTAssertTrue(item("settings.documentEditing").waitForNonExistence(timeout: 5), "Done did not close Settings")
    }

    /// The iPad keeps every row, full screen and in a narrow window (no `-NibPhoneLayout`, ink input on): the ink
    /// settings, Tool Position, Sidebar, the 348 pt Tools / Accessories picker and the Writing and Eraser rows.
    func testIPadSettingsUnchanged() throws {
        try XCTSkipIf(PhoneRun.isPhone, "an iPad check (an iPhone always has the phone layout)")
        for width in [nil, 375] as [Int?] {
            launch(width: width, phone: false, ink: true)
            openSettings()
            let tag = "settings-ipad-\(width.map(String.init) ?? "full")"
            if width == nil {
                // The wide sheet: sidebar and page, not the window's width.
                XCTAssertTrue(item("settings.sidebar").waitForExistence(timeout: 5), "the iPad sheet lost its sidebar")
                XCTAssertTrue(app.navigationBars["Editor"].waitForExistence(timeout: 5), "the iPad sheet did not open on Editor")
            } else {
                open("settings.documentEditing", title: "Editor")
            }
            save("\(tag)-editor")
            let editor = item("settings.editor.list")
            // In the page's order, so each scroll goes down; Toolbar Customization is checked on the way.
            for id in ["settings.singleFingerPanning", "settings.hoverShadow", "settings.editor.pencilAndTouch"] {
                scroll(to: item(id), in: editor)
                XCTAssertTrue(item(id).exists, "\(id) left the iPad's Settings (\(tag))")
            }
            scroll(to: item("settings.toolbarCustomization"), in: editor)
            open("settings.toolbarCustomization", title: "Toolbar Customization")
            XCTAssertEqual(item("toolbarCustomization.tab").frame.width, 348, accuracy: 1, "the iPad picker changed (\(tag))")
            XCTAssertTrue(item("toolbarCustomization.tool.writing").exists, "Writing Tools left the iPad list (\(tag))")
            XCTAssertTrue(item("toolbarCustomization.tool.eraser").exists, "the Eraser left the iPad list (\(tag))")
            app.segmentedControls["toolbarCustomization.tab"].buttons["Accessories"].tap()
            settle(0.8)
            XCTAssertTrue(item("toolbarCustomization.add.zoomWindow").exists, "Zoom Window left the iPad list (\(tag))")
            XCTAssertTrue(item("toolbarCustomization.add.ruler").exists, "the Ruler left the iPad list (\(tag))")
            back()
            for id in ["settings.toolPosition", "settings.undoRedoPosition", "settings.sidebarPosition",
                       "settings.zoomAutoAdvance"] {
                scroll(to: item(id), in: editor)
                XCTAssertTrue(item(id).exists, "\(id) left the iPad's Settings (\(tag))")
            }
            if width != nil { back() }
            if width == nil {
                item("settings.handwriting").tap()
            } else {
                open("settings.handwriting", title: "Handwriting")
            }
            XCTAssertTrue(item("settings.smartStylus").waitForExistence(timeout: 5), "Smart Stylus left the iPad (\(tag))")
            app.terminate()
        }
    }

    // MARK: Onboarding

    private func onboardingWalk(width: Int) {
        launch(width: width, extra: ["-NibOnboarding", "on"], library: false)
        let tag = "onboarding-\(width)"
        // Write like on paper is skipped without ink input: the first page is Notes, PDFs, boards and cards, of two.
        XCTAssertTrue(item("onboarding.screen.intro2").waitForExistence(timeout: 30), "the first run did not open on page 2")
        XCTAssertFalse(item("onboarding.screen.intro1").exists, "Write like on paper shows without ink input")
        XCTAssertEqual(item("intro.dots").label, "Page 1 of 2")
        XCTAssertTrue(item("onboarding.message").label.hasPrefix("Read your notebooks"), "page 2 still teaches marking up")
        settle(1.5)
        save("\(tag)-1-kinds")
        checkScreen(["intro.continue", "intro.skip", "intro.import", "onboarding.title", "onboarding.message"])
        // The capsule sits at least 16 pt under the status bar (24 pt on the iPad the window stands in).
        XCTAssertGreaterThanOrEqual(item("intro.import").frame.minY, Self.cornerTop - 0.5, "the capsule is under the status bar")
        item("intro.continue").tap()
        XCTAssertTrue(item("onboarding.screen.intro3").waitForExistence(timeout: 5))
        settle(1.5)
        save("\(tag)-2-find")
        XCTAssertEqual(item("intro.dots").label, "Page 2 of 2")
        checkScreen(["intro.continue", "intro.skip", "intro.import", "onboarding.title", "onboarding.message"])
        // Back from page 2 of 2 stops at the first shown page.
        item("onboarding.title").swipeRight()
        XCTAssertTrue(item("onboarding.screen.intro2").waitForExistence(timeout: 5), "the swipe back did not reach page 1 of 2")
        item("onboarding.title").swipeRight()
        settle(1)
        XCTAssertFalse(item("onboarding.screen.intro1").exists, "the swipe back reached Write like on paper")
        item("intro.continue").tap()
        XCTAssertTrue(item("onboarding.screen.intro3").waitForExistence(timeout: 5))
        item("intro.continue").tap()

        // The start page: the library first, no New notebook.
        XCTAssertTrue(item("onboarding.screen.start").waitForExistence(timeout: 5))
        settle(1.5)
        save("\(tag)-3-start")
        XCTAssertEqual(item("onboarding.title").label, "Your library is ready")
        XCTAssertFalse(item("start.newNotebook").exists, "New notebook shows without ink input")
        checkScreen(["welcome.notNow", "welcome.import", "onboarding.title", "onboarding.message", "onboarding.note"])

        // The import guide and back.
        item("welcome.import").tap()
        XCTAssertTrue(item("onboarding.screen.guide").waitForExistence(timeout: 5), "the guide did not open")
        settle(2)
        save("\(tag)-4-guide")
        // Watch needs Picture in Picture, which the iPhone simulator does not offer (the guide shows the drawn steps).
        checkScreen(["guide.back"] + (PhoneRun.isPhone ? [] : ["guide.watch"]) + ["libraryImport.chooseFile", "guide.notNow"])
        XCTAssertGreaterThanOrEqual(item("guide.back").frame.minY, Self.cornerTop - 0.5, "the back chevron is under the status bar")
        item("guide.back").tap()
        XCTAssertTrue(item("onboarding.screen.start").waitForExistence(timeout: 5), "the guide's back did not return")
        item("welcome.notNow").tap()
        XCTAssertTrue(item("onboarding.buttons").waitForNonExistence(timeout: 5), "the cover stayed")
        XCTAssertTrue(item("library.new").waitForExistence(timeout: 5), "the library did not appear")
        app.terminate()

        // Screen C, on its way: no Write something now; the library is the way on.
        launch(width: width, extra: ["-NibOnboardingStage", "arriving"], library: false)
        XCTAssertTrue(item("onboarding.screen.arriving").waitForExistence(timeout: 30), "screen C did not open")
        settle(1.5)
        save("\(tag)-5-arriving")
        XCTAssertFalse(item("arriving.write").exists, "Write something now shows without ink input")
        XCTAssertFalse(item("onboarding.message").label.contains("start writing"), "C still offers writing")
        checkScreen(["arriving.library", "onboarding.title", "onboarding.message"])
    }

    // MARK: Board row menu

    private func boardMenu(width: Int) {
        launch(width: width, extra: ["-NibNewWhiteboard", "Phone Board", "-NibBoardSample", "-whiteboardTemplatesTipShown", "YES"],
               library: false)
        XCTAssertTrue(item("board.canvas").waitForExistence(timeout: 30), "the board did not open")
        settle(2)
        item("editor.sidebar").tap()
        XCTAssertTrue(item("board.menu.0").waitForExistence(timeout: 5), "the boards list did not open")
        settle(1)
        item("board.menu.0").tap()
        XCTAssertTrue(item("board.menu.rename").waitForExistence(timeout: 3), "the board menu did not open")
        settle(0.2)
        let early = item("board.menu.rename").frame
        settle(1)
        // The menu stays put once open (its top within 1 pt from 0.2 s to 1.2 s).
        XCTAssertEqual(item("board.menu.rename").frame.minY, early.minY, accuracy: 1, "the menu moved after opening")
        save("board-menu-\(width)")
        let window = windowFrame
        // A phone held landscape (402 pt tall) has no room for all five rows: the menu opens where it fits and scrolls.
        let short = PhoneRun.isPhone && PhoneRun.isLandscape
        for id in ["board.menu.rename", "board.menu.duplicate", "board.menu.move", "board.menu.export", "board.menu.delete"]
            where !short || id == "board.menu.rename" {
            checkReachable(id)
        }
        XCTAssertFalse(item("board.menu.newWindow").exists, "Open in New Window shows on a phone")
        // A popover under the chevron sized to its rows, not a sheet over the window.
        let top = item("board.menu.rename").frame, bottom = item("board.menu.delete").frame
        XCTAssertLessThan(top.width, window.width - 60, "the menu's rows run the window's width (a sheet)")
        if !short {
            XCTAssertGreaterThan(top.minY, item("board.menu.0").frame.minY, "the menu does not hang under its chevron")
            XCTAssertLessThan(bottom.maxY - top.minY, 5 * 56 + 1, "the menu is taller than its rows")
        }
        // An outside tap closes it, then Rename still works from it.
        // The list's empty part under its rows (the window's bottom left is the bottom tool row's sidebar button on a
        // phone, which closes the list).
        let below = min(item("board.menu.0").frame.maxY + 120, window.maxY - 120)
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: window.minX + 20, dy: below)).tap()
        settle(1)
        XCTAssertFalse(item("board.menu.rename").exists, "an outside tap left the menu open")
        item("board.menu.0").tap()
        XCTAssertTrue(item("board.menu.rename").waitForExistence(timeout: 3))
        settle(0.8)
        item("board.menu.rename").tap()
        XCTAssertTrue(app.alerts["Rename Board"].waitForExistence(timeout: 5), "Rename did not ask for a name")
        save("board-menu-\(width)-rename")
        app.alerts["Rename Board"].buttons["Cancel"].tap()
        settle(1)

        // The board's More > Editor page (Settings inside the panel) has no ink rows either.
        if item("board.row.0").isHittable { item("board.row.0").tap(); settle(1.2) }
        item("editor.more").tap()
        XCTAssertTrue(item("panel.documentEditing").waitForExistence(timeout: 5), "More has no Editor row")
        settle(0.8)
        item("panel.documentEditing").tap()
        XCTAssertTrue(item("settings.pullToAddPage").waitForExistence(timeout: 5), "More > Editor did not open")
        settle(1)
        save("board-more-editor-\(width)")
        for id in Self.inkOnly + Self.phoneNoOps {
            XCTAssertFalse(item(id).exists, "\(id) shows in the board's More > Editor")
        }
        checkAllInside("the board's More > Editor")
    }

    // MARK: Helpers

    private func launch(width: Int?, phone: Bool = true, ink: Bool = false, extra: [String] = [], library: Bool = true,
                        textSize: String = "UICTContentSizeCategoryL") {
        launchedWidth = width.map { CGFloat($0) }
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "phonesettings-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                               "-NibAppearance", "light", "-libraryViewMode", "grid",
                               "-librarySort", "modified", "-AppleLocale", "en_US", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", textSize,
                               "-NibCoaches", "off", "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>"]
            + (width.map { ["-NibNarrowWindow", "\($0)"] } ?? [])
            + (ink ? [] : ["-NibNoInkInput", "YES"])
            + (phone ? ["-NibPhoneLayout"] : [])
            + extra
        app.launchArguments = PhoneRun.arguments(app.launchArguments)
        app.launch()
        if library {
            XCTAssertTrue(item("library.new").waitForExistence(timeout: 30), "the library did not appear")
            settle(1.5)
        }
    }

    /// The library menu's Settings row, as a person opens it.
    private func openSettings() {
        item("library.menu").tap()
        XCTAssertTrue(item("menu.settings").waitForExistence(timeout: 5), "the library menu did not open")
        settle(0.6)
        item("menu.settings").tap()
        XCTAssertTrue(item("settings.documentEditing").waitForExistence(timeout: 8), "Settings did not open")
        settle(1.2)
    }

    private func open(_ id: String, title: String) {
        item(id).tap()
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5), "\(title) did not open from \(id)")
        settle(1)
    }

    private func back() {
        let bar = app.navigationBars.firstMatch
        let button = bar.buttons.element(boundBy: 0)
        if button.exists, button.identifier != "settings.done" { button.tap() }
        settle(1)
    }

    private func item(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    /// Scrolls `list` until `e` is on screen, hittable and wholly inside the window (lazy lists keep rows past the fold
    /// out of the tree). A two-line row is hittable while its bottom is still under the window's edge: the walk used
    /// to stop there and then fail its inside check (`settings.openAsTabs` on the iPhone 18 Pro).
    private func scroll(to e: XCUIElement, in list: XCUIElement, up: Bool = false, swipes: Int = 10) {
        func shown() -> Bool {
            guard e.exists, e.isHittable else { return false }
            let f = e.frame, w = windowFrame
            return f.height > w.height || (f.minY >= w.minY - 0.5 && f.maxY <= w.maxY + 0.5)
        }
        for _ in 0..<swipes where !shown() {
            // A row in the tree (near the fold) is dragged by its own distance from the list's top, held so nothing
            // coasts: a slow swipe moves the list further than a tall row's slack at the largest text, and passed
            // `settings.openAsTabs` at 375 on the iPad stand-in. Starts in the list's leading margin,
            // off every control.
            let l = list.frame, f = e.exists ? e.frame : nil
            if let f, l.height > 200, f.maxY > l.minY - l.height, f.minY < l.maxY + l.height {
                let limit = l.height / 2 - 40
                let dy = min(limit, max(-limit, l.minY + 60 - f.minY))
                let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.5))
                start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: dy)),
                            withVelocity: .slow, thenHoldForDuration: 0.3)
            } else if let f, f.maxY <= l.minY {
                list.swipeDown(velocity: .slow)
            } else if let f, f.minY >= l.maxY {
                list.swipeUp(velocity: .slow)
            } else if up { list.swipeDown(velocity: .slow) } else { list.swipeUp(velocity: .slow) }
            settle(0.4)
        }
    }

    /// On screen, hittable and inside the window.
    private func checkReachable(_ id: String) {
        let e = item(id)
        XCTAssertTrue(e.exists, "\(id) is missing")
        guard e.exists else { return }
        XCTAssertTrue(e.isHittable, "\(id) is not hittable")
        checkInside(e, id)
    }

    /// Each of `ids` reachable, and every text and control on the screen inside the window.
    private func checkScreen(_ ids: [String]) {
        for id in ids { checkReachable(id) }
        checkAllInside(ids.first ?? "the screen")
    }

    private func checkInside(_ e: XCUIElement, _ name: String) {
        let window = windowFrame
        let f = e.frame
        XCTAssertTrue(f.minX >= window.minX - 0.5 && f.maxX <= window.maxX + 0.5 && f.minY >= window.minY - 0.5
                      && f.maxY <= window.maxY + 0.5, "\(name) at \(f) is outside the \(window) window")
    }

    /// Every text, button, switch and segmented control on screen stays within the window's width (rows below the
    /// fold may run past its bottom; they scroll).
    private func checkAllInside(_ name: String) {
        let window = windowFrame
        for type in [XCUIElement.ElementType.staticText, .button, .switch, .segmentedControl, .textField] {
            let all = app.descendants(matching: type).allElementsBoundByIndex
            for e in all.prefix(80) where e.exists {
                let f = e.frame
                guard f.width > 0, f.height > 0, f.maxY > window.minY, f.minY < window.maxY,
                      f.minX < window.maxX + 200 else { continue }
                XCTAssertTrue(f.minX >= window.minX - 0.5 && f.maxX <= window.maxX + 0.5,
                              "\(name): \(type) '\(e.label)' at \(f) runs past the \(Int(window.width)) pt window")
            }
        }
    }

    /// The screen turned upright and cropped to the window (the simulator stores landscape shots turned); the full
    /// screen when no narrow window is set.
    private func save(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: shot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        if PhoneRun.save(shot, name: "settings-\(name)") { return }
        let dir = NibRepo.root.appending(path: "build/phone-shots", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = Self.upright(shot.image, window: windowFrame) ?? shot.pngRepresentation
        try? data.write(to: dir.appending(path: "\(name).png"))
    }

    private static func upright(_ image: UIImage, window: CGRect) -> Data? {
        guard let cg = image.cgImage else { return nil }
        // Stored portrait with the landscape interface turned clockwise: the window's top edge is the image's right.
        let scale = CGFloat(cg.width) / 834
        let crop = CGRect(x: 0, y: 0, width: CGFloat(cg.width), height: min(window.width * scale, CGFloat(cg.height)))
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
