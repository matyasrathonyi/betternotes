import XCTest

/// The iPhone library, checked on the iPad simulator: `-NibPhoneLayout` takes the iPhone's layout and
/// `-NibNarrowWindow <w>` pins the window to an iPhone's width (375 and 430 pt), landscape, so the window is 834 pt
/// tall (an iPhone in portrait is 812 to 932). Every control of the library root, a folder, search, select mode, the
/// New sheet and the Trash Bin lies inside the window, and a text document made from New opens. Screenshots go to
/// `build/phone-shots/` in the checkout (`TEST_RUNNER_NIB_REPO`), and `-NibPhoneLayout` off at 375 pt is the
/// before picture (the iPad narrow-window layout).
@MainActor
final class PhoneLibraryUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = PhoneRun.orientation
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    private func launch(width: Int, phone: Bool = true, light: Bool = true) {
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "phonelib-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                               "-NibAppearance", light ? "light" : "dark", "-libraryViewMode", "grid",
                               "-librarySort", "modified", "-AppleLocale", "en_US", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
                               "-NibCoaches", "off", "-NibNarrowWindow", "\(width)"]
            // The phone library before the companion (`-NibPhoneLibraryCompanion NO`, the way back since the companion
            // became the default); PhoneCompanionLibraryUITests checks the default.
            + (phone ? ["-NibPhoneLayout", "-NibPhoneLibraryCompanion", "NO"] : [])
        app.launchArguments = PhoneRun.arguments(app.launchArguments)
        app.launch()
        XCTAssertTrue(item("library.new").waitForExistence(timeout: 30), "the library did not appear")
        settle(1.5)
    }

    private func item(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func save(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: shot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        if PhoneRun.save(shot, name: "library-\(name)") { return }
        let dir = NibRepo.root.appending(path: "build/phone-shots", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: dir.appending(path: "\(name).png"))
    }

    /// Every hittable button and text with an identifier lies inside the window (no control cut off at the edge).
    /// The software keyboard is not the app's: the system lays it out across the whole screen (1194 pt here), not the
    /// narrow window, so its keys ("Return" at the right end) are left out. Whether it shows at all depends on the
    /// simulator's keyboard state that earlier suites leave (hardware keyboard, minimization), which is why the check
    /// failed only in long combined runs.
    private func checkInside(_ screen: String) {
        let window = app.windows.firstMatch.frame
        guard let root = try? app.snapshot() else { return XCTFail("no snapshot") }
        var outside: [String] = []
        func go(_ s: XCUIElementSnapshot) {
            if s.elementType == .keyboard { return }
            let f = s.frame
            if !s.identifier.isEmpty, [.button, .staticText, .textField].contains(s.elementType), f.width > 1, f.height > 1,
               f.minY < window.maxY, f.maxY > window.minY,
               f.minX < window.minX - 0.5 || f.maxX > window.maxX + 0.5 {
                outside.append("\(s.identifier) \(Int(f.minX))...\(Int(f.maxX))")
            }
            s.children.forEach(go)
        }
        go(root)
        XCTAssertTrue(outside.isEmpty, "\(screen): outside the \(Int(window.width)) pt window: \(outside.joined(separator: ", "))")
    }

    func testPhoneLibraryAt375() { walk(width: 375) }
    func testPhoneLibraryAt430() { walk(width: 430) }

    /// Before: the iPad's narrow-window library at 375 pt, the layout an iPhone got without the phone changes.
    func testNarrowIPadLibraryAt375() {
        launch(width: 375, phone: false)
        save("before-375-library")
    }

    private func walk(width: Int) {
        launch(width: width)
        let tag = "phone-\(width)"
        let window = app.windows.firstMatch.frame
        if !PhoneRun.isPhone { XCTAssertLessThanOrEqual(window.width, CGFloat(width) + 1, "the window is not \(width) pt wide") }
        save("\(tag)-1-library")
        checkInside("library")

        // Two grid columns: the folder School and the notebook beside it share a row.
        let cells = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'notebook.' OR identifier BEGINSWITH 'folder.'"))
            .allElementsBoundByIndex.filter { !$0.identifier.contains(".menu") && !$0.identifier.contains(".date") && $0.frame.width > 40 }
        let firstRow = cells.filter { abs($0.frame.minY - (cells.first?.frame.minY ?? 0)) < 30 }
        XCTAssertGreaterThanOrEqual(firstRow.count, 2, "the grid has one column at \(width) pt")

        // A folder (below the first row on a phone held landscape).
        if PhoneRun.isPhone, !item("folder.School").exists { app.swipeUp(velocity: .slow); settle(1) }
        if item("folder.School").waitForExistence(timeout: 5) {
            item("folder.School").tap()
            settle(1)
            save("\(tag)-2-folder")
            checkInside("folder")
            app.navigationBars.buttons.firstMatch.tap()
            settle(1)
        } else {
            XCTFail("no School folder")
        }

        // Search, with text typed.
        item("library.search").tap()
        settle(1)
        app.typeText("bio")
        settle(1.5)
        save("\(tag)-3-search")
        checkInside("search")
        app.navigationBars.buttons.firstMatch.tap()
        settle(1)

        // Select mode: the four actions in the bottom bar, the tab bar hidden.
        item("library.viewOptions").tap()
        let select = item("library.select")
        if select.waitForExistence(timeout: 3) { select.tap() } else { app.buttons["Select"].firstMatch.tap() }
        XCTAssertTrue(item("selection.done").waitForExistence(timeout: 3), "select mode did not start")
        settle(0.6)
        if let first = cells.first(where: { $0.identifier.hasPrefix("notebook.") }) { first.tap() }
        settle(0.5)
        save("\(tag)-4-select")
        checkInside("select mode")
        for id in ["selection.export", "selection.duplicate", "selection.move", "selection.trash"] {
            XCTAssertTrue(item(id).exists && item(id).isHittable, "\(id) is not on screen in select mode")
        }
        item("selection.done").tap()
        settle(0.6)

        // The New sheet: every row on screen and hittable (the sheet scrolls where it is short).
        PhoneRun.openNew(item("library.new"))
        XCTAssertTrue(item("library.new.textDoc").waitForExistence(timeout: 3), "New opened nothing")
        settle(0.8)
        save("\(tag)-5-new")
        checkInside("New sheet")
        // Text Document: made in this folder and opened in the text editor.
        item("library.new.textDoc").tap()
        XCTAssertTrue(item("textdoc.text").waitForExistence(timeout: 20), "the text document did not open")
        settle(1.5)
        save("\(tag)-6-textdoc")
    }

    /// The Trash Bin from the app menu: the grid fits the phone's width.
    func testPhoneTrashAt375() {
        launch(width: 375)
        item("library.menu").tap()
        XCTAssertTrue(item("menu.trash").waitForExistence(timeout: 3), "the app menu did not open")
        settle(0.5)
        save("phone-375-7-menu")
        checkInside("app menu")
        item("menu.trash").tap()
        settle(1.5)
        save("phone-375-8-trash")
        checkInside("trash")
    }
}
