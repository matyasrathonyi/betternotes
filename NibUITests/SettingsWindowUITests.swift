import XCTest

/// The one Settings window: a large sheet with a sidebar of pages, opened on
/// Editor by the editor's deep link (`EditorSettingsLinks.show`, scene step `present:settings-editor`), on its
/// default page from the library. Narrow (`-NibNarrowWindow 320`) it is one navigation stack. Sample library,
/// landscape, throwaway library.
@MainActor
final class SettingsWindowUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    private func launch(steps: String, notebook: Bool = false, extra: [String] = [], appearance: String = "light",
                        textSize: String = "UICTContentSizeCategoryL") {
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "settings-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                               "-NibAppearance", appearance, "-libraryViewMode", "grid", "-librarySort", "modified",
                               "-AppleLocale", "en_US", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", textSize,
                               "-editorPreferences", "<7b7d>", "-NibCoaches", "off"]
            + (notebook ? ["-NibTestHooks", "-NibOpenNotebook", "Biology"] : [])
            + extra + ["-NibSceneSteps", steps]
        app.launch()
    }

    /// The first element of a launch: the scene steps (a `wait:` and `present:`) run after the library or the
    /// notebook loads, which takes long on a loaded build Mac.
    private static let launchTimeout: TimeInterval = 45

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    /// A screenshot in the result bundle, and to `NIB_SHOT_DIR` when set.
    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"].map({ URL(filePath: $0, directoryHint: .isDirectory) })
        else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // The whole screen: an app screenshot of a 320 pt window comes out blank.
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appending(path: "\(name).png"))
    }

    private func text(_ label: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    private func anyText(containing s: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", s)).firstMatch
    }

    /// Scrolls the page holding `id` until it exists (lazy lists keep rows below the fold out of the tree).
    private func scroll(to e: XCUIElement, in list: XCUIElement) {
        for _ in 0..<6 where !(e.exists && e.isHittable) {
            list.swipeUp(velocity: .slow)
            settle(0.4)
        }
    }

    private var editorList: XCUIElement {
        app.collectionViews.containing(.switch, identifier: "settings.pullToAddPage").firstMatch
    }

    // MARK: Deep link

    /// The editor's Editor Settings link opens Settings on Editor with This Notebook's lock at the top, the sidebar
    /// showing Editor chosen. Old code: no `settings-editor` link, no Editor page, no lock row.
    func testDeepLinkOpensEditorWithThisNotebook() {
        launch(steps: "wait:3;present:settings-editor", notebook: true)
        XCTAssertTrue(app.navigationBars["Editor"].waitForExistence(timeout: Self.launchTimeout), "Settings did not open on Editor")
        let lock = app.buttons["settings.lockNotebook"]
        XCTAssertTrue(lock.waitForExistence(timeout: 5), "no This Notebook lock row")
        XCTAssertEqual(lock.label, "Lock This Notebook")
        XCTAssertTrue(text("Lock Notebook").exists)
        XCTAssertTrue(anyText(containing: "Only this notebook.").exists, "no This Notebook footer")
        // The first section's header sits above Pages and Scrolling.
        XCTAssertTrue(text("THIS NOTEBOOK").exists || text("This Notebook").exists)
        let editorRow = app.element("settings.documentEditing")
        XCTAssertTrue(editorRow.exists, "no sidebar")
        XCTAssertTrue(editorRow.isSelected, "Editor is not the chosen page")
        shot("settings-deeplink-editor")
        app.element("settings.done").tap()
        XCTAssertTrue(app.navigationBars["Editor"].waitForNonExistence(timeout: 5), "Done did not close Settings")
        XCTAssertTrue(app.element("canvas.0").exists, "the notebook is gone")
    }

    /// From the library Settings has no This Notebook section (Lock is the only per-notebook setting).
    func testLibrarySettingsHasNoNotebookSection() {
        launch(steps: "wait:1.5;present:settings")
        XCTAssertTrue(app.navigationBars["Editor"].waitForExistence(timeout: Self.launchTimeout), "Settings did not open on Editor")
        XCTAssertTrue(app.switches["settings.pullToAddPage"].exists)
        XCTAssertFalse(app.element("settings.lockNotebook").exists, "This Notebook shown outside a notebook")
    }

    // MARK: Sidebar

    /// The sidebar's five pages in order (ten tabs were too many and their titles wrapped).
    private static let pages: [(id: String, title: String)] = [
        ("settings.documentEditing", "Editor"), ("settings.handwriting", "Handwriting"),
        ("settings.documentPrivacy", "Privacy"), ("settings.backup", "Storage"), ("settings.troubleshooting", "Help"),
    ]

    /// Each sidebar row shows its page on the right; the sidebar stays put and marks the chosen row. Old code: the
    /// rows pushed the page over the list and went away.
    func testSidebarSelectsPages() {
        launch(steps: "wait:1.5;present:settings")
        let editor = app.element("settings.documentEditing")
        XCTAssertTrue(editor.waitForExistence(timeout: Self.launchTimeout))
        let sidebarFrame = editor.frame
        for (id, title) in Self.pages.dropFirst() + Self.pages.prefix(1) {
            let row = app.element(id)
            XCTAssertTrue(row.waitForExistence(timeout: 3), "no sidebar row \(id)")
            row.tap()
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5), "\(id) did not show \(title)")
            XCTAssertTrue(row.isSelected, "\(id) is not marked chosen")
            XCTAssertEqual(editor.frame, sidebarFrame, "the sidebar moved when \(id) was chosen")
        }
        // Keyboard: Down arrow moves the choice to the next page.
        app.element("settings.documentEditing").tap()
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(app.navigationBars["Handwriting"].waitForExistence(timeout: 5),
                      "the Down arrow did not choose the next page")
        shot("settings-sidebar-handwriting")
    }

    /// Five rows, in order, each its title on one line, all the same height, their icons on one column and the same
    /// gap between every two; the pages merged away and Writing Aids have no row. Old code: ten rows in four groups,
    /// titles such as the import's wrapped.
    func testSidebarHasFiveEvenRows() {
        launch(steps: "wait:1.5;present:settings")
        XCTAssertTrue(app.element("settings.documentEditing").waitForExistence(timeout: Self.launchTimeout))
        checkSidebarRows(height: 50)
        for old in ["settings.stylus", "settings.language", "settings.tips", "settings.writingAids"] {
            XCTAssertFalse(app.element(old).exists, "\(old) is still a page")
        }
        for old in ["Pencil and Touch", "Privacy and Lock", "Language", "Writing Aids", "Tips",
                    ImportTexts.importTitle, "Storage and Backup", "Troubleshooting"] {
            XCTAssertFalse(text(old).exists, "\(old) is still in the sidebar")
        }
        shot("settings-sidebar-light")
    }

    /// The rows' order, one left edge and one height. A title that does not fit beside its icon puts the icon above
    /// it, which makes that row taller, so even heights (50 pt at the default size) mean one line beside the icon.
    private func checkSidebarRows(height: CGFloat? = nil, file: StaticString = #filePath, line: UInt = #line) {
        let rows = Self.pages.map { app.element($0.id) }
        for (i, row) in rows.enumerated() {
            let id = Self.pages[i].id
            XCTAssertTrue(row.exists, "no sidebar row \(id)", file: file, line: line)
            XCTAssertTrue(row.label.contains(Self.pages[i].title), "\(id) is not \(Self.pages[i].title): \(row.label)",
                          file: file, line: line)
            XCTAssertEqual(row.frame.height, height ?? rows[0].frame.height, accuracy: 0.5,
                           "\(id) is not as tall as the other rows", file: file, line: line)
            XCTAssertEqual(row.frame.minX, rows[0].frame.minX, accuracy: 0.5, "\(id) is off the column",
                           file: file, line: line)
            if i > 0 {
                XCTAssertGreaterThan(row.frame.minY, rows[i - 1].frame.minY, "\(id) is out of order", file: file, line: line)
                // One gap everywhere: no wider break between groups.
                XCTAssertEqual(row.frame.minY - rows[i - 1].frame.maxY, rows[1].frame.minY - rows[0].frame.maxY,
                               accuracy: 0.5, "the gap above \(id) differs", file: file, line: line)
            }
        }
    }

    /// Every setting of the merged pages is on its new page: Smart Stylus and Language on Handwriting, Tips on Help,
    /// The notebook import on Storage. Old code: each was its own page.
    func testMergedPagesKeepTheirSettings() {
        launch(steps: "wait:1.5;present:settings")
        XCTAssertTrue(app.element("settings.documentEditing").waitForExistence(timeout: Self.launchTimeout))
        app.element("settings.handwriting").tap()
        XCTAssertTrue(app.navigationBars["Handwriting"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.element("settings.smartStylus").exists, "no Smart Stylus")
        XCTAssertTrue(app.element("settings.recognitionLanguage").exists, "no Handwriting Recognition Language")
        XCTAssertTrue(app.switches["settings.indexHandwriting"].exists, "no Index PDF and Handwritten Notes")
        shot("settings-handwriting")
        app.element("settings.recognitionLanguage").tap()
        XCTAssertTrue(app.navigationBars["Installed Languages"].waitForExistence(timeout: 10), "the language list did not open")

        app.element("settings.troubleshooting").tap()
        XCTAssertTrue(app.navigationBars["Help"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.switches["settings.tipsEnabled"].exists, "no Show Tips")
        for id in ["troubleshooting.restoreTemplates", "troubleshooting.thumbnails", "troubleshooting.restoreLessons",
                   "troubleshooting.debugMode"] {
            let row = app.element(id)
            for _ in 0..<4 where !row.exists { app.swipeUp(velocity: .slow) }
            XCTAssertTrue(row.exists, "Help has no \(id)")
        }

        app.element("settings.backup").tap()
        XCTAssertTrue(app.navigationBars["Storage"].waitForExistence(timeout: 5))
        for id in ["backup.storage", "backup.manual", "backup.automatic", "settings.libraryImport",
                   "backup.snapshots", "backup.recovered"] {
            XCTAssertTrue(app.element(id).exists, "Storage has no \(id)")
        }
        shot("settings-storage")
        app.element("settings.libraryImport").tap()
        XCTAssertTrue(app.navigationBars[ImportTexts.importTitle].waitForExistence(timeout: 5), "the importer did not open")
        XCTAssertTrue(app.element("libraryImport.chooseFile").waitForExistence(timeout: 5))

        app.element("settings.documentPrivacy").tap()
        XCTAssertTrue(app.navigationBars["Privacy"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.element("settings.setupPassword").exists, "no Set Up Password Protection")
    }

    /// Dark, and the largest text size that keeps the sidebar: still six even one-line rows. Shots for a visual check.
    func testSidebarDarkAndLargeText() {
        launch(steps: "wait:1.5;present:settings", appearance: "dark")
        XCTAssertTrue(app.element("settings.documentEditing").waitForExistence(timeout: Self.launchTimeout))
        checkSidebarRows(height: 50)
        shot("settings-sidebar-dark")
        app.terminate()

        launch(steps: "wait:1.5;present:settings", textSize: "UICTContentSizeCategoryXXXL")
        XCTAssertTrue(app.element("settings.documentEditing").waitForExistence(timeout: Self.launchTimeout))
        checkSidebarRows()
        shot("settings-sidebar-xxxl")
        app.terminate()

        // The largest accessibility size is one stack: every row there, no title broken mid-word.
        launch(steps: "wait:1.5;present:settings", textSize: "UICTContentSizeCategoryAccessibilityXXXL")
        XCTAssertTrue(app.element("settings.documentEditing").waitForExistence(timeout: Self.launchTimeout))
        XCTAssertTrue(app.navigationBars["Settings"].exists, "the largest size is not the one-stack root")
        shot("settings-ax5-root")
        for (id, title) in Self.pages {
            let row = app.element(id)
            for _ in 0..<4 where !(row.exists && row.isHittable) { app.swipeUp(velocity: .slow) }
            XCTAssertTrue(row.exists, "no row \(id) at the largest text size")
            XCTAssertTrue(row.label.contains(title), "\(id) is not \(title) at the largest text size: \(row.label)")
        }
    }

    // MARK: Narrow

    /// At 320 pt the sidebar is the root list; a row pushes its page with a back button, and the deep link opens on
    /// Editor with a back button to Settings. Old code: no Editor page.
    func testNarrowWindowIsOneStack() {
        launch(steps: "wait:1.5;present:settings", extra: ["-NibNarrowWindow", "320"])
        let editor = app.element("settings.documentEditing")
        XCTAssertTrue(editor.waitForExistence(timeout: Self.launchTimeout))
        XCTAssertTrue(app.navigationBars["Settings"].exists, "the narrow root is not the Settings list")
        XCTAssertFalse(app.navigationBars["Editor"].exists, "a page shows beside the list at 320 pt")
        for (id, _) in Self.pages { XCTAssertTrue(app.element(id).exists, "no row \(id) at 320 pt") }
        XCTAssertFalse(app.element("settings.writingAids").exists, "Writing Aids at 320 pt")
        shot("settings-narrow-root")
        editor.tap()
        XCTAssertTrue(app.navigationBars["Editor"].waitForExistence(timeout: 5), "Editor did not open")
        let window = app.windows.firstMatch.frame
        let control = app.segmentedControls["settings.scrollingDirection"]
        XCTAssertTrue(control.waitForExistence(timeout: 5))
        XCTAssertTrue(window.contains(control.frame), "the segmented control runs off a 320 pt window: \(control.frame)")
        // Stacked under its title: the control spans most of the row.
        XCTAssertGreaterThan(control.frame.width, window.width * 0.6, "the control did not move under its title")
        app.navigationBars["Editor"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5), "Back did not return to Settings")
        app.terminate()

        launch(steps: "wait:3;present:settings-editor", notebook: true, extra: ["-NibNarrowWindow", "320"])
        XCTAssertTrue(app.navigationBars["Editor"].waitForExistence(timeout: Self.launchTimeout), "the link did not open Editor")
        XCTAssertTrue(app.element("settings.lockNotebook").exists, "no This Notebook at 320 pt")
        shot("settings-narrow-editor")
        app.navigationBars["Editor"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5), "no Settings under Editor")
    }

    // MARK: Pencil, Editing

    /// From the editor's link, Editor's own settings and Pencil (was Pencil and Touch) are reachable. Old code: neither page
    /// came from the link (there was none).
    func testPencilAndTouchAndEditorReachableFromNotebook() {
        launch(steps: "wait:3;present:settings-editor", notebook: true)
        XCTAssertTrue(app.switches["settings.pullToAddPage"].waitForExistence(timeout: Self.launchTimeout), "Editor's settings missing")
        let row = app.element("settings.editor.pencilAndTouch")
        scroll(to: row, in: editorList)
        row.tap()
        XCTAssertTrue(app.navigationBars["Pencil"].waitForExistence(timeout: 5), "Pencil did not open")
        XCTAssertTrue(app.element("settings.smartStylus").exists)
        // And from the sidebar: Smart Stylus is on Handwriting.
        app.element("settings.documentEditing").tap()
        app.element("settings.handwriting").tap()
        XCTAssertTrue(app.element("settings.smartStylus").waitForExistence(timeout: 5))
    }

    /// Pencil Only in Settings is the editor's own switch: flipping it changes whether fingers draw.
    func testPencilOnlyDrivesTheEditor() {
        launch(steps: "wait:3;present:settings-editor", notebook: true)
        XCTAssertTrue(app.switches["settings.pullToAddPage"].waitForExistence(timeout: Self.launchTimeout))
        let pencilOnly = app.switches["settings.singleFingerPanning"]
        scroll(to: pencilOnly, in: editorList)
        XCTAssertTrue(pencilOnly.exists)
        let before = pencilOnly.value as? String
        pencilOnly.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertNotEqual(pencilOnly.value as? String, before, "the switch did not change")
        let on = pencilOnly.value as? String == "1"
        app.element("settings.done").tap()
        XCTAssertTrue(pencilOnly.waitForNonExistence(timeout: 5))
        let refresh = app.element("debug.refresh")
        if refresh.exists { refresh.tap() }
        let status = (app.element("debug.status").value as? String) ?? ""
        XCTAssertTrue(status.contains("finger=\(on ? 0 : 1)"), "Pencil Only \(on) but the editor says \(status)")
    }

    // MARK: One name each

    /// Pencil Only (was Single Finger Panning) and Alignment Guides (was Align Objects) have one name in Settings,
    /// and Pencil Only has one home. Old code: Single Finger Panning on Pencil and Touch, Align Objects on Editing.
    func testRenamedSettingsShowOneName() {
        launch(steps: "wait:1.5;present:settings")
        XCTAssertTrue(app.switches["settings.pullToAddPage"].waitForExistence(timeout: Self.launchTimeout))
        let pencilOnly = app.switches["settings.singleFingerPanning"]
        scroll(to: pencilOnly, in: editorList)
        XCTAssertTrue(text("Pencil Only").exists, "no Pencil Only on Editor")
        XCTAssertTrue(anyText(containing: "Pencil Only: fingers scroll and zoom").exists, "no Pencil Only footer")
        let align = app.switches["settings.alignObjects"]
        scroll(to: align, in: editorList)
        XCTAssertTrue(align.exists)
        XCTAssertTrue(text("Alignment Guides").exists, "no Alignment Guides on Editor")
        // Each old name, on every page of the window.
        func checkNoOldNames(_ page: String) {
            for old in ["Single Finger Panning", "Align Objects", "Object Selection"] {
                XCTAssertFalse(anyText(containing: old).exists, "\(old) still shown on \(page)")
            }
        }
        // Swipe the page under its bar (the list query above stops matching once its first row scrolls away).
        let bar = app.navigationBars["Editor"].frame
        let origin = app.coordinate(withNormalizedOffset: .zero)
        for _ in 0..<6 {
            checkNoOldNames("Editor")
            origin.withOffset(CGVector(dx: bar.midX, dy: bar.maxY + 400))
                .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: bar.midX, dy: bar.maxY + 60)))
            settle(0.4)
        }
        checkNoOldNames("Editor")
        // Smart Stylus (Handwriting) with Apple Pencil chosen (where Single Finger Panning was).
        app.element("settings.handwriting").tap()
        app.element("settings.smartStylus").tap()
        app.element("smartStylus.applePencil").tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.element("settings.disconnectStylus").waitForExistence(timeout: 5))
        XCTAssertFalse(app.switches["settings.singleFingerPanning"].exists, "Pencil Only has two homes")
        checkNoOldNames("Handwriting")
    }
}
