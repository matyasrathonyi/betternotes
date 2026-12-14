import XCTest

/// Nib's own wording on its screens. Checks a few renamed strings on the Add Page panel,
/// Settings, the export sheet and the library menus, and that the
/// old ones are gone. Attaches a launch screenshot of the library (sidebar selection colour) per appearance.
@MainActor
final class NibWordingUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    private func launch(_ appearance: String = "light", _ extra: [String] = []) {
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "wording-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                               "-NibAppearance", appearance, "-libraryViewMode", "grid", "-librarySort", "modified",
                               "-AppleLocale", "en_US", "-AppleLanguages", "(en)",
                               "-editorPreferences", "<7b7d>", "-NibCoaches", "off"] + extra
        app.launch()
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    func testAddPageSentenceIsNibs() {
        launch("light", ["-NibOpenNotebook", "Biology"])
        let add = app.element("editor.addPage")
        XCTAssertTrue(add.waitForExistence(timeout: 30), "editor did not open")
        add.tap()
        XCTAssertTrue(app.element("addPage.card.Current Template").waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["New pages here keep the size and colors of this page where they can."].exists)
        XCTAssertFalse(app.staticTexts["Templates shown here inherit current page attributes whenever possible."].exists)
        shot("add-page-panel")
    }

    func testSettingsPageNames() {
        launch()
        let menu = app.element("library.menu")
        XCTAssertTrue(menu.waitForExistence(timeout: 30))
        menu.tap()
        app.menuItem("menu.settings", label: "Settings").tap()
        let stylus = app.element("settings.handwriting")
        XCTAssertTrue(stylus.waitForExistence(timeout: 5))
        for name in ["Editor", "Handwriting", "Privacy", "Storage", "Help"] {
            XCTAssertTrue(app.staticTexts[name].exists, "\(name) missing")
        }
        for old in ["Stylus & Palm Rejection", "Document Editing", "Editing", "Document Privacy", "Handwriting Recognition",
                    "Pencil and Touch", "Privacy and Lock", "Storage and Backup", "Troubleshooting"] {
            XCTAssertFalse(app.staticTexts[old].exists, "\(old) still shown")
        }
        shot("settings-root")
    }

    func testExportOptionLabelsAndItemMenu() {
        launch()
        let item = app.element("notebook.Biology.menu")
        XCTAssertTrue(item.waitForExistence(timeout: 30))
        item.tap()
        let send = app.element("docmenu.export")
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        XCTAssertEqual(send.label, "Send a Copy")
        XCTAssertEqual(app.element("docmenu.move").label, "Move to Folder")
        XCTAssertEqual(app.element("docmenu.lock").label, "Lock")
        send.tap()
        XCTAssertTrue(app.element("export.sheet").waitForExistence(timeout: 5))
        app.element("export.toggleOptions").tap()
        XCTAssertTrue(app.switches["export.annotation"].waitForExistence(timeout: 5))
        for label in ["Page Background", "Writing and Drawings", "Sticky Notes", "Searchable Handwriting", "Name"] {
            XCTAssertTrue(app.staticTexts[label].exists, "\(label) missing")
        }
        XCTAssertFalse(app.staticTexts["Include Annotation"].exists)
        XCTAssertEqual(app.element("export.dataFormat").label, "Ink, Merged")
        XCTAssertTrue(app.element("export.format.Nib").label.hasPrefix("Betternotes File"), app.element("export.format.Nib").label)
        shot("export-options")
    }

    /// The library's Move sheet in Nib's words (title, Show and Sort menu, move button).
    func testMoveSheetWording() {
        launch()
        let item = app.element("notebook.Biology.menu")
        XCTAssertTrue(item.waitForExistence(timeout: 30))
        item.tap()
        app.menuItem("docmenu.move", label: "Move to Folder").tap()
        XCTAssertTrue(app.navigationBars["Choose a Folder"].waitForExistence(timeout: 5), "Move sheet title")
        XCTAssertFalse(app.navigationBars["Select a Location"].exists)
        XCTAssertEqual(app.element("move.confirm").label, "Already in Documents")
        shot("move-sheet")
        app.element("move.filter").tap()
        for label in ["All Items", "Folders", "Date Edited", "Name", "Kind"] {
            XCTAssertTrue(app.buttons[label].firstMatch.waitForExistence(timeout: 3), "\(label) missing")
        }
        for old in ["Documents and Folders", "Folders Only", "Date", "Type"] {
            XCTAssertFalse(app.buttons[old].firstMatch.exists, "\(old) still shown")
        }
        shot("move-sheet-menu")
        app.buttons["Name"].firstMatch.tap()
        let school = app.element("move.destination.School")
        XCTAssertTrue(school.waitForExistence(timeout: 5))
        school.tap()
        XCTAssertTrue(app.navigationBars["School"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.element("move.confirm").label, "Move into School")
    }

    /// The pages' Move sheet in Nib's words (title and the new notebook button and prompt).
    func testPageMoveSheetWording() {
        launch("light", ["-NibOpenNotebook", "Biology"])
        let sidebar = app.element("editor.sidebar")
        XCTAssertTrue(sidebar.waitForExistence(timeout: 30), "editor did not open")
        sidebar.tap()
        let pageMenu = app.element("sidebar.pageMenu.0")
        XCTAssertTrue(pageMenu.waitForExistence(timeout: 5))
        pageMenu.tap()
        app.element("pageMenu.moveTo").tap()
        let create = app.element("moveTo.createNew")
        XCTAssertTrue(create.waitForExistence(timeout: 5), "page Move sheet did not open")
        XCTAssertTrue(app.staticTexts["Choose a Notebook"].exists, "page Move sheet title")
        XCTAssertFalse(app.staticTexts["Select a Location"].exists)
        XCTAssertEqual(create.label, "Start a New Notebook")
        XCTAssertTrue(app.staticTexts["1 page of Biology"].exists, "page Move sheet header")
        XCTAssertFalse(app.staticTexts["1 page from \u{2018}Biology\u{2019}"].exists)
        shot("page-move-sheet")
        create.tap()
        XCTAssertTrue(app.alerts["Start a New Notebook"].waitForExistence(timeout: 5), "new notebook prompt title")
        XCTAssertFalse(app.alerts["Create New Document"].exists)
        app.alerts.buttons["Cancel"].tap()
    }

    func testLibraryAtLaunchLight() { launchShot("light") }
    func testLibraryAtLaunchDark() { launchShot("dark") }

    /// The average colour of `image` as 0...255 components.
    static func meanColor(_ image: UIImage) -> (Int, Int, Int)? {
        guard let cg = image.cgImage else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return (Int(px[0]), Int(px[1]), Int(px[2]))
    }

    private func launchShot(_ appearance: String) {
        launch(appearance)
        XCTAssertTrue(app.element("notebook.Biology").waitForExistence(timeout: 30))
        Thread.sleep(forTimeInterval: 1.5)
        shot("library-launch-\(appearance)")
        // The selected Documents row is not a system-blue capsule right after launch (it was on main).
        let row = app.descendants(matching: .any)["sidebar.documents"].firstMatch
        if row.exists, let (r, g, b) = Self.meanColor(row.screenshot().image) {
            XCTAssertFalse(b > r + 60 && b > g + 20, "\(appearance): selected sidebar row is blue (\(r), \(g), \(b))")
        } else {
            XCTFail("\(appearance): no sidebar.documents row to check")
        }
        app.element("library.viewOptions").tap()
        XCTAssertTrue(app.buttons["Date Edited"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Kind"].exists)
        XCTAssertTrue(app.buttons["Select"].exists)
        shot("library-view-menu-\(appearance)")
    }
}
