import XCTest

/// The iPhone notebook viewer, checked on the iPad simulator like the phone library
/// (`PhoneLibraryUITests`): `-NibPhoneLayout` takes the iPhone's layout, `-NibNarrowWindow <w>` pins the window to an
/// iPhone's width (375 and 430 pt; landscape, so the window is 834 pt tall) and `-NibNoInkInput YES` turns ink input
/// off as on an iPhone. The page runs the window's full width, every function the phone keeps is on screen or one tap
/// away (`PhoneChrome`), one finger scrolls, the pages list covers the window and closes on a pick, and the tab
/// switcher lists the open notebooks. A narrow iPad window without `-NibPhoneLayout` keeps the iPad layout.
/// Screenshots go to `build/phone-shots/` in the checkout (`TEST_RUNNER_NIB_REPO`), turned upright and cropped to the
/// window.
@MainActor
final class PhoneViewerUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = PhoneRun.orientation
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testPhoneViewerAt375() throws { try walk(width: 375) }
    func testPhoneViewerAt430() throws { try walk(width: 430) }

    /// A narrow iPad window (Split View) keeps the iPad editor: tools at the top, Editing Mode in the bar, no tab
    /// switcher, the pages column pushing the pages.
    func testNarrowIPadEditorUnchangedAt375() throws {
        try XCTSkipIf(PhoneRun.isPhone, "an iPad check (an iPhone always has the phone layout)")
        launch(width: 375, phone: false)
        openNotebook("Biology")
        save("viewer-ipad-narrow-375")
        XCTAssertTrue(item("editor.editingMode").exists && item("editor.editingMode").isHittable,
                      "Editing Mode left the narrow iPad bar")
        XCTAssertFalse(item("editor.tabSwitcher").exists && item("editor.tabSwitcher").isHittable,
                       "the phone tab switcher shows on iPad")
        let window = app.windows.firstMatch.frame
        XCTAssertLessThan(item("tool.lasso").frame.midY, window.midY, "the narrow iPad tool row left the top")
        XCTAssertLessThan(item("canvas.0").frame.width, window.width - 40, "the iPad page lost its side margins")
    }

    // MARK: The walk

    private func walk(width: Int) throws {
        launch(width: width)
        let tag = "viewer-\(width)"
        let window = app.windows.firstMatch.frame
        if !PhoneRun.isPhone { XCTAssertEqual(window.width, CGFloat(width), accuracy: 1, "the window is not \(width) pt wide") }
        openNotebook("Biology")
        save("\(tag)-1-page")

        // The page runs the window's width (the phone's side margin is 0).
        let page = item("canvas.0").frame
        XCTAssertEqual(page.width, window.width, accuracy: 1, "page \(Int(page.width)) pt in a \(Int(window.width)) pt window")
        XCTAssertGreaterThanOrEqual(page.minX, window.minX - 0.5)
        XCTAssertLessThanOrEqual(page.maxX, window.maxX + 0.5)

        // Every function the phone keeps is on screen, inside the window; the bar sits at the bottom.
        for id in ["editor.sidebar", "editor.search", "tool.lasso", "tool.text", "tool.image", "tool.moreTools",
                   "editor.share", "editor.more", "editor.undo", "editor.redo", "editor.close"] {
            checkReachable(id)
        }
        XCTAssertGreaterThan(item("tool.lasso").frame.midY, window.midY, "the tool row is not at the bottom")
        XCTAssertFalse(item("tool.writing").exists, "Writing shows without ink input")
        XCTAssertFalse(item("editor.editingMode").isHittable, "Editing Mode is in the phone bar")

        // One finger scrolls the pages (no lasso until the Lasso is tapped).
        XCTAssertEqual(item("tool.lasso").value as? String, "0", "the lasso is armed at open")
        let before = item("canvas.0").frame.minY
        // A phone held landscape is 402 pt tall: the drag stays inside it.
        let (from, to): (CGFloat, CGFloat) = window.height < 600 ? (window.height - 90, 90) : (600, 250)
        drag(from: CGPoint(x: window.midX, y: window.minY + from), to: CGPoint(x: window.midX, y: window.minY + to))
        settle(1)
        XCTAssertLessThan(item("canvas.0").frame.minY, before - 100, "a one-finger drag did not scroll")

        // The pages list: a cover over the whole window, thumbnails; a pick closes it on that page.
        item("editor.sidebar").tap()
        XCTAssertTrue(item("sidebar.page.0").waitForExistence(timeout: 5), "the pages list did not open")
        settle(1)
        save("\(tag)-2-pages")
        let list = item("sidebar").frame
        XCTAssertEqual(list.minX, window.minX, accuracy: 1)
        XCTAssertEqual(list.width, window.width, accuracy: 1, "the pages list is not the window's width")
        checkReachable("sidebar.tabs")
        checkReachable("sidebar.bookmark.0")
        // Outline: a segment of the list (bookmarks: the filter and each row's bookmark).
        app.buttons["Outline"].firstMatch.tap()
        settle(0.8)
        save("\(tag)-3-outline")
        app.buttons["Pages"].firstMatch.tap()
        settle(0.6)
        item("sidebar.page.0").tap()
        settle(1.2)
        XCTAssertFalse(item("sidebar.page.0").isHittable, "picking a page left the list open")
        XCTAssertGreaterThan(item("canvas.0").frame.minY, window.minY + 60, "the pick did not go back to page 1")

        // More Tools: the tools the row does not show, Record and Lasso Options.
        item("tool.moreTools").tap()
        settle(1)
        save("\(tag)-4-more-tools")
        XCTAssertTrue(app.staticTexts["Lasso Options"].firstMatch.exists || app.buttons["Lasso Options"].firstMatch.exists,
                      "no Lasso Options in More Tools")
        XCTAssertTrue(app.staticTexts["Shapes"].firstMatch.exists || app.buttons["Shapes"].firstMatch.exists,
                      "no Shapes in More Tools")
        item("tool.moreTools").tap()
        settle(0.8)

        // More: Add Page, the page operations, bookmark and Read Only.
        item("editor.more").tap()
        XCTAssertTrue(item("more.panel").waitForExistence(timeout: 5), "More did not open")
        settle(0.8)
        save("\(tag)-5-more")
        for id in ["more.addPage", "more.bookmark", "more.copyPage", "more.rotatePage", "more.goToPage", "more.readOnly"] {
            XCTAssertTrue(item(id).exists, "\(id) is not in More")
        }
        XCTAssertFalse(item("more.settings.pencilOnly").exists, "Pencil Only is in More without ink input")
        item("editor.more").tap()
        settle(0.8)

        // Share: export.
        item("editor.share").tap()
        XCTAssertTrue(item("share.wholeNotebook").waitForExistence(timeout: 5) || app.buttons["Whole Notebook"].exists,
                      "Share did not offer the notebook")
        settle(0.6)
        save("\(tag)-6-share")
        tapEmptyChrome()

        // The lasso on existing ink: armed by a tap, it selects the first page's writing.
        item("tool.lasso").tap()
        settle(0.6)
        XCTAssertEqual(item("tool.lasso").value as? String, "1", "the Lasso did not arm")
        let c = item("canvas.0").frame
        let loop = [CGPoint(x: c.minX + c.width * 0.08, y: c.minY + c.height * 0.15),
                    CGPoint(x: c.minX + c.width * 0.92, y: c.minY + c.height * 0.15),
                    CGPoint(x: c.minX + c.width * 0.92, y: c.minY + c.height * 0.50),
                    CGPoint(x: c.minX + c.width * 0.08, y: c.minY + c.height * 0.50),
                    CGPoint(x: c.minX + c.width * 0.08, y: c.minY + c.height * 0.15 + 10)]
        try PathGesture.draw(loop, duration: 1.0)
        XCTAssertTrue(item("selection.actions").waitForExistence(timeout: 5), "the lasso selected nothing")
        settle(0.6)
        save("\(tag)-7-lasso")
        item("tool.lasso").tap()
        settle(0.8)
        XCTAssertEqual(item("tool.lasso").value as? String, "0", "a second tap did not put the lasso away")

        // A text box, typed into with the keyboard up.
        item("tool.text").tap()
        settle(0.6)
        let blank = CGPoint(x: c.midX, y: c.minY + c.height * 0.88)
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: blank.x, dy: blank.y)).tap()
        settle(1.2)
        app.typeText("Typed on a phone")
        settle(1)
        save("\(tag)-8-text-keyboard")
        tapEmptyChrome() // ends typing
        if PhoneRun.isPhone { save("\(tag)-8b-typing-ended") }

        // Search: the results cover the window; a pick shows the page with the find bar.
        item("editor.search").tap()
        XCTAssertTrue(item("search.field").waitForExistence(timeout: 5), "search did not open")
        item("search.field").tap()
        item("search.field").typeText("Mitochondria")
        let result = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'search.result.'")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 10), "no search result")
        settle(0.6)
        save("\(tag)-9-search")
        result.tap()
        settle(1.2)
        XCTAssertFalse(item("search.panel").isHittable, "the results stayed over the page")
        XCTAssertTrue(item("find.close").exists && item("find.close").isHittable, "no find bar after the pick")
        save("\(tag)-10-search-pick")
        if item("find.close").exists { item("find.close").tap() }
        settle(0.6)

        // The tab switcher: a second notebook, then back to the first from the switcher.
        item("editor.close").tap()
        XCTAssertTrue(item("library.new").waitForExistence(timeout: 10))
        settle(1)
        openNotebook("Math")
        let switcher = item("editor.tabSwitcher")
        XCTAssertTrue(switcher.waitForExistence(timeout: 5) && switcher.isHittable, "no tab switcher with two tabs")
        checkReachable("editor.tabSwitcher")
        switcher.tap()
        settle(0.8)
        save("\(tag)-11-tabs")
        let biology = app.buttons["Biology"].firstMatch
        XCTAssertTrue(biology.waitForExistence(timeout: 3), "Biology is not in the switcher")
        biology.tap()
        settle(2)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Biology'")).firstMatch.exists,
                      "the switcher did not open Biology")
        save("\(tag)-12-back")
    }

    // MARK: Helpers

    private func launch(width: Int, phone: Bool = true) {
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "phoneview-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                               "-NibAppearance", "light", "-libraryViewMode", "grid",
                               "-librarySort", "modified", "-AppleLocale", "en_US", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
                               "-NibCoaches", "off", "-NibNarrowWindow", "\(width)", "-NibNoInkInput", "YES",
                               "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>", "-editorLassoOptions", "<7b7d>"]
            // The phone layout before the companion (each companion switch NO, the way back since they became the
            // default): the editor with its tools at open and the tab switcher. The companion's reader,
            // title menu and library have their own tests (PhoneCompanion*UITests).
            + (phone ? ["-NibPhoneLayout", "-NibPhoneLibraryCompanion", "NO", "-NibPhoneTitleMenu", "NO",
                          "-NibPhoneNotebookReader", "NO", "-NibPhoneTypingRow", "NO"] : [])
        app.launchArguments = PhoneRun.arguments(app.launchArguments)
        app.launch()
        XCTAssertTrue(item("library.new").waitForExistence(timeout: 30), "the library did not appear")
        // The synthesizer's screen is the landscape iPad; the narrow window sits at its origin.
        PathGesture.window = PhoneRun.isPhone ? app.windows.firstMatch.frame : CGRect(x: 0, y: 0, width: 1210, height: 834)
        settle(1.5)
    }

    private func item(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func openNotebook(_ title: String) {
        let cell = item("notebook.\(title)")
        XCTAssertTrue(cell.waitForExistence(timeout: 10), "no \(title) notebook")
        cell.tap()
        XCTAssertTrue(item("canvas.0").waitForExistence(timeout: 20), "\(title) did not open")
        settle(2)
    }

    /// On screen, hittable and inside the window.
    private func checkReachable(_ id: String) {
        let e = item(id)
        let window = app.windows.firstMatch.frame
        XCTAssertTrue(e.exists, "\(id) is missing")
        guard e.exists else { return }
        XCTAssertTrue(e.isHittable, "\(id) is not hittable")
        let f = e.frame
        XCTAssertTrue(f.minX >= window.minX - 0.5 && f.maxX <= window.maxX + 0.5 && f.minY >= window.minY - 0.5
                      && f.maxY <= window.maxY + 0.5, "\(id) at \(f) is outside the \(window) window")
    }

    private func drag(from a: CGPoint, to b: CGPoint) {
        let origin = app.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: a.x, dy: a.y))
            .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: b.x, dy: b.y)),
                   withVelocity: 600, thenHoldForDuration: 0.1)
    }

    /// A tap on the page's blank left margin, high up: closes a menu (the menu takes the tap) without touching a
    /// menu item, which a bottom-row menu puts over the lower half.
    private func tapEmptyChrome() {
        let window = app.windows.firstMatch.frame
        // On an iPhone 330 pt down is the text box's formatting bar (its colour button); the page's margin higher up.
        let y: CGFloat = PhoneRun.isPhone ? 230 : 330
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: window.minX + 20, dy: window.minY + y)).tap()
        settle(0.8)
    }

    /// The screen turned upright and cropped to the narrow window (the simulator stores landscape shots turned).
    private func save(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: shot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        if PhoneRun.save(shot, name: "viewer-\(name)") { return }
        let dir = NibRepo.root.appending(path: "build/phone-shots", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = Self.upright(shot.image, window: app.windows.firstMatch.frame) ?? shot.pngRepresentation
        try? data.write(to: dir.appending(path: "\(name).png"))
    }

    private static func upright(_ image: UIImage, window: CGRect) -> Data? {
        guard let cg = image.cgImage else { return nil }
        // Stored portrait with the landscape interface turned clockwise: the window's top edge is the image's right.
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
            // Counterclockwise quarter turn in the flipped space.
            c.translateBy(x: size.width, y: 0)
            c.rotate(by: .pi / 2)
            c.draw(part, in: CGRect(x: 0, y: 0, width: part.width, height: part.height))
        }
    }
}
