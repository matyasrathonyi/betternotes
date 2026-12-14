import XCTest

/// The iPhone whiteboard viewer, checked on the iPad simulator like the phone notebook viewer
/// (`PhoneViewerUITests`): `-NibPhoneLayout` takes the iPhone's layout, `-NibNarrowWindow <w>` pins the window to an
/// iPhone's width (375 and 430 pt, landscape, so 834 pt tall) and `-NibNoInkInput YES` turns ink input off. The board
/// runs the window's width down to its bottom edge, every function the phone keeps is on screen or one tap away
/// (`PhoneChrome`), one finger pans, the Lasso selects existing ink, the boards list and search results cover the window
/// and close on a pick, and `+ New` offers Whiteboard. Also the two notebook viewer leftovers: the export sheet's format
/// cards and the text formatting bar stay inside the window. A narrow iPad window keeps the iPad board.
/// Screenshots go to `build/phone-shots/` in the checkout (`TEST_RUNNER_NIB_REPO`), turned upright and cropped to the
/// window.
@MainActor
final class PhoneBoardUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = PhoneRun.orientation
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testPhoneBoardAt375() throws { try walk(width: 375) }
    func testPhoneBoardAt430() throws { try walk(width: 430) }

    func testPhoneExportAndFormatBarAt375() { exportAndFormatBar(width: 375) }
    func testPhoneExportAndFormatBarAt430() { exportAndFormatBar(width: 430) }

    /// A narrow iPad window (Split View) keeps the iPad board: tools at the top, Editing Mode in the bar, the boards
    /// list pushing the board instead of covering it.
    func testNarrowIPadBoardUnchangedAt375() throws {
        try XCTSkipIf(PhoneRun.isPhone, "an iPad check (an iPhone always has the phone layout)")
        launch(width: 375, phone: false, board: true)
        save("board-ipad-narrow-375")
        let window = app.windows.firstMatch.frame
        XCTAssertLessThan(item("tool.lasso").frame.midY, window.midY, "the narrow iPad tool row left the top")
        XCTAssertTrue(item("editor.editingMode").exists && item("editor.editingMode").isHittable,
                      "Editing Mode left the narrow iPad bar")
        item("editor.sidebar").tap()
        XCTAssertTrue(item("board.row.0").waitForExistence(timeout: 5), "the boards list did not open")
        settle(1)
        XCTAssertGreaterThan(item("board.canvas").frame.minX, window.minX + 150, "the iPad boards list covers the board")
        save("board-ipad-narrow-375-boards")
    }

    // MARK: The board

    private func walk(width: Int) throws {
        launch(width: width, board: true)
        let tag = "board-\(width)"
        let window = app.windows.firstMatch.frame
        if !PhoneRun.isPhone { XCTAssertEqual(window.width, CGFloat(width), accuracy: 1, "the window is not \(width) pt wide") }
        save("\(tag)-1-board")

        // The board runs the window's width, from under the tab row down to the window's bottom edge (under the
        // bottom tool row).
        let board = item("board.canvas").frame
        XCTAssertEqual(board.minX, window.minX, accuracy: 1, "the board does not start at the window's edge")
        XCTAssertEqual(board.width, window.width, accuracy: 1, "board \(Int(board.width)) pt in a \(Int(window.width)) pt window")
        XCTAssertEqual(board.maxY, window.maxY, accuracy: 1, "the board stops short of the window's bottom")
        // An iPhone's tab row sits under the Dynamic Island, 36 pt lower than the iPad's.
        XCTAssertLessThan(board.minY, window.minY + (PhoneRun.isPhone ? 136 : 100), "the board starts below the tab row")

        // Every function the phone keeps is on screen, inside the window; the bar sits at the bottom.
        for id in ["editor.sidebar", "editor.search", "tool.lasso", "tool.text", "tool.image", "tool.moreTools",
                   "editor.share", "editor.more", "editor.undo", "editor.redo", "editor.close",
                   "zoom_level_button", "minimap_button"] {
            checkReachable(id)
        }
        XCTAssertGreaterThan(item("tool.lasso").frame.midY, window.midY, "the tool row is not at the bottom")
        XCTAssertGreaterThan(item("zoom_level_button").frame.maxY, window.midY, "the zoom capsule left the bottom")
        XCTAssertLessThan(item("zoom_level_button").frame.maxY, item("tool.lasso").frame.minY, "the zoom capsule is under the row")
        XCTAssertFalse(item("tool.writing").exists, "Writing shows without ink input")
        XCTAssertFalse(item("tool.eraser").exists, "the Eraser shows without ink input")
        XCTAssertFalse(item("editor.editingMode").isHittable, "Editing Mode is in the phone bar")

        // The lasso on existing ink: armed by a tap, it selects the handwriting at the right of the fitted board.
        XCTAssertEqual(item("tool.lasso").value as? String, "0", "the lasso is armed at open")
        item("tool.lasso").tap()
        settle(0.6)
        XCTAssertEqual(item("tool.lasso").value as? String, "1", "the Lasso did not arm")
        let b = item("board.canvas").frame
        let loop = [CGPoint(x: b.minX + b.width * 0.68, y: b.midY - 170),
                    CGPoint(x: b.maxX - 4, y: b.midY - 170),
                    CGPoint(x: b.maxX - 4, y: b.midY + 120),
                    CGPoint(x: b.minX + b.width * 0.68, y: b.midY + 120),
                    CGPoint(x: b.minX + b.width * 0.68, y: b.midY - 160)]
        try PathGesture.draw(loop, duration: 1.0)
        XCTAssertTrue(item("selection.actions").waitForExistence(timeout: 5), "the lasso selected nothing")
        settle(0.6)
        save("\(tag)-2-lasso")
        if item("selection.actions").exists { checkInside(item("selection.actions"), "the selection's bar") }
        item("tool.lasso").tap()
        settle(0.8)
        XCTAssertEqual(item("tool.lasso").value as? String, "0", "a second tap did not put the lasso away")
        XCTAssertFalse(item("selection.actions").exists && item("selection.actions").isHittable, "the selection stayed")

        // One finger pans the board (the picture moves; nothing is selected or drawn).
        let before = screenPixels(window)
        drag(from: CGPoint(x: window.midX, y: window.minY + 170), to: CGPoint(x: window.midX - 60, y: window.minY + 430))
        settle(1)
        XCTAssertGreaterThan(changedFraction(before, screenPixels(window)), 0.04, "a one-finger drag did not pan the board")
        XCTAssertFalse(item("selection.actions").exists && item("selection.actions").isHittable, "the drag selected")

        // A text box, typed into: the formatting bar stays inside the window.
        item("tool.text").tap()
        settle(0.6)
        // On an iPhone 150 pt down is the undo capsule (the rows sit lower, under the Dynamic Island).
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: window.minX + 40, dy: window.minY + (PhoneRun.isPhone ? 230 : 150))).tap()
        settle(1.2)
        app.typeText("Typed on a phone")
        settle(1)
        save("\(tag)-3-text")
        if item("text.format").exists { checkInside(item("text.format"), "the text formatting bar") }
        tapEmptyBoard()

        // More Tools: the tools the row does not show (objects, not ink), Record and Lasso Options.
        item("tool.moreTools").tap()
        settle(1)
        save("\(tag)-4-more-tools")
        for title in ["Lasso Options", "Shapes", "Sticky Notes"] {
            XCTAssertTrue(app.staticTexts[title].firstMatch.exists || app.buttons[title].firstMatch.exists,
                          "no \(title) in More Tools")
        }
        item("tool.moreTools").tap()
        settle(0.8)

        // More: Add (templates, scan, import), the board's background, Read Only.
        item("editor.more").tap()
        XCTAssertTrue(item("board.backgroundColor").waitForExistence(timeout: 5), "More did not open")
        settle(0.8)
        save("\(tag)-5-more")
        for id in ["more.addPage", "more.readOnly", "board.backgroundColor"] {
            XCTAssertTrue(item(id).exists, "\(id) is not in More")
        }
        item("more.addPage").tap()
        XCTAssertTrue(item("import-menu-viewMore").waitForExistence(timeout: 5), "Add did not open")
        settle(0.8)
        save("\(tag)-6-add")
        checkReachable("import-menu-viewMore")
        let template = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'import-menu-suggestedBlueprint.'")).firstMatch
        XCTAssertTrue(template.exists, "no template in Add")
        template.tap()
        settle(1.5)
        save("\(tag)-7-template")
        XCTAssertTrue(item("editor.undo").isEnabled, "adding a template left nothing to undo")
        // Put the template's selection down (the Lasso arms, then puts away and drops the selection).
        item("tool.lasso").tap()
        settle(0.5)
        item("tool.lasso").tap()
        settle(0.8)

        // The boards list: a cover over the window; Add Board and a pick both close it.
        item("editor.sidebar").tap()
        XCTAssertTrue(item("board.row.0").waitForExistence(timeout: 5), "the boards list did not open")
        settle(1)
        save("\(tag)-8-boards")
        let list = item("board.sidebar").frame
        XCTAssertEqual(list.minX, window.minX, accuracy: 1)
        XCTAssertEqual(list.width, window.width, accuracy: 1, "the boards list is not the window's width")
        checkReachable("board.menu.0")
        checkReachable("Add Board")
        item("board.menu.0").tap()
        XCTAssertTrue(item("board.menu.rename").waitForExistence(timeout: 3), "the board menu did not open")
        settle(0.8)
        save("\(tag)-9-board-menu")
        for id in ["board.menu.rename", "board.menu.duplicate", "board.menu.export", "board.menu.delete"] {
            checkReachable(id)
        }
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: window.midX, dy: window.minY + 120)).tap()
        settle(0.8)
        item("Add Board").tap()
        settle(1.5)
        XCTAssertFalse(item("board.row.0").isHittable, "Add Board left the list open")
        item("editor.sidebar").tap()
        XCTAssertTrue(item("board.row.1").waitForExistence(timeout: 5), "no second board")
        settle(0.8)
        item("board.row.0").tap()
        settle(1.5)
        XCTAssertFalse(item("board.row.0").isHittable, "picking a board left the list open")

        // Share: Export, in a sheet that fits the window.
        item("editor.share").tap()
        let export = app.buttons["Export"].firstMatch
        XCTAssertTrue(export.waitForExistence(timeout: 3), "Share did not offer Export")
        export.tap()
        XCTAssertTrue(item("export.boards").waitForExistence(timeout: 5), "the export sheet did not open")
        settle(1)
        save("\(tag)-10-export")
        checkReachable("export.confirm")
        checkReachable("export.boards")
        app.buttons["Cancel"].firstMatch.tap()
        settle(1)

        // Search: the results cover the window; a pick shows the board with the find bar in the row's place.
        item("editor.search").tap()
        XCTAssertTrue(item("search.field").waitForExistence(timeout: 5), "search did not open")
        settle(0.8)
        XCTAssertEqual(item("board.search.panel").frame.width, window.width, accuracy: 1, "the results are not the window's width")
        item("search.field").tap()
        item("search.field").typeText("Doing")
        let result = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'board.search.result.'")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 10), "no search result")
        settle(0.6)
        save("\(tag)-11-search")
        result.tap()
        settle(1.5)
        XCTAssertFalse(item("board.search.panel").isHittable, "the results stayed over the board")
        XCTAssertFalse(item("board.row.0").isHittable, "the boards list stayed over the board")
        checkReachable("find.close")
        XCTAssertFalse(item("tool.lasso").isHittable, "the tool row shows under the find bar")
        save("\(tag)-12-search-pick")
        item("find.close").tap()
        settle(0.8)
        checkReachable("tool.lasso")

        // An existing whiteboard opens from the library, and + New offers Whiteboard, which opens a new board.
        item("editor.close").tap()
        XCTAssertTrue(item("library.new").waitForExistence(timeout: 10), "Home did not go to the library")
        settle(1)
        let cell = item("notebook.Phone Board")
        XCTAssertTrue(cell.waitForExistence(timeout: 5), "the board is not in the library")
        cell.tap()
        XCTAssertTrue(item("board.canvas").waitForExistence(timeout: 20), "the existing board did not open")
        settle(1.5)
        item("editor.close").tap()
        XCTAssertTrue(item("library.new").waitForExistence(timeout: 10))
        settle(1)
        PhoneRun.openNew(item("library.new"))
        XCTAssertTrue(item("library.new.whiteboard").waitForExistence(timeout: 3), "New does not offer Whiteboard")
        settle(0.8)
        save("\(tag)-13-new")
        checkReachable("library.new.whiteboard")
        item("library.new.whiteboard").tap()
        XCTAssertTrue(item("board.canvas").waitForExistence(timeout: 20), "the new whiteboard did not open")
        settle(1.5)
        checkReachable("tool.text")
        save("\(tag)-14-new-board")
    }

    // MARK: Export sheet and formatting bar (notebook viewer leftovers)

    private func exportAndFormatBar(width: Int) {
        launch(width: width, board: false)
        let tag = "viewer-\(width)"
        let window = app.windows.firstMatch.frame
        let cell = item("notebook.Biology")
        XCTAssertTrue(cell.waitForExistence(timeout: 10), "no Biology notebook")
        cell.tap()
        XCTAssertTrue(item("canvas.0").waitForExistence(timeout: 20), "Biology did not open")
        settle(2)

        // The export sheet: every format card whole, inside the window, wide enough for its title.
        item("editor.share").tap()
        let whole = item("share.wholeNotebook").exists ? item("share.wholeNotebook") : app.buttons["Whole Notebook"].firstMatch
        XCTAssertTrue(whole.waitForExistence(timeout: 5), "Share did not offer the notebook")
        whole.tap()
        XCTAssertTrue(item("export.sheet").waitForExistence(timeout: 5), "the export sheet did not open")
        settle(1.2)
        save("\(tag)-13-export-sheet")
        let cards = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'export.format.'"))
            .allElementsBoundByIndex
        XCTAssertGreaterThanOrEqual(cards.count, 3, "the export sheet lost a format")
        for c in cards {
            checkInside(c, c.identifier)
            XCTAssertGreaterThanOrEqual(c.frame.width, 99, "\(c.identifier) is \(Int(c.frame.width)) pt wide")
        }
        item("export.close").tap()
        settle(1)

        // A text box being typed in: its formatting bar 12 pt clear of each window edge (it scrolls where it is wider).
        item("tool.text").tap()
        settle(0.6)
        let c = item("canvas.0").frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: c.midX, dy: c.minY + c.height * 0.88)).tap()
        settle(1.2)
        app.typeText("Typed on a phone")
        settle(1)
        save("\(tag)-14-format-bar")
        let bar = item("text.format")
        XCTAssertTrue(bar.exists, "no formatting bar while typing")
        if bar.exists {
            XCTAssertGreaterThanOrEqual(bar.frame.minX, window.minX + 11, "the formatting bar touches the left edge")
            XCTAssertLessThanOrEqual(bar.frame.maxX, window.maxX - 11, "the formatting bar touches the right edge")
        }
        // Its last button (More) is reachable by dragging the bar (a drag that starts on a button scrolls it).
        let more = item("text.more")
        if more.exists, more.frame.maxX > window.maxX - 11 {
            let f = bar.frame
            drag(from: CGPoint(x: f.maxX - 30, y: f.midY), to: CGPoint(x: f.minX + 40, y: f.midY))
            settle(0.8)
        }
        XCTAssertTrue(more.exists && more.isHittable && more.frame.maxX <= window.maxX - 11, "More is out of reach in the bar")
        save("\(tag)-15-format-bar-scrolled")
    }

    // MARK: Helpers

    private func launch(width: Int, phone: Bool = true, board: Bool) {
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "phoneboard-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                               "-NibAppearance", "light", "-libraryViewMode", "grid",
                               "-librarySort", "modified", "-AppleLocale", "en_US", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
                               "-NibCoaches", "off", "-NibNarrowWindow", "\(width)", "-NibNoInkInput", "YES",
                               "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>", "-editorLassoOptions", "<7b7d>",
                               "-whiteboardTemplatesTipShown", "YES"]
            // The phone layout before the companion (each companion switch NO, the way back since they became the
            // default): the editor with its tools at open and the tab switcher. The companion's reader,
            // title menu and library have their own tests (PhoneCompanion*UITests).
            + (phone ? ["-NibPhoneLayout", "-NibPhoneLibraryCompanion", "NO", "-NibPhoneTitleMenu", "NO",
                          "-NibPhoneNotebookReader", "NO", "-NibPhoneTypingRow", "NO"] : [])
            + (board ? ["-NibNewWhiteboard", "Phone Board", "-NibBoardSample"] : [])
        app.launchArguments = PhoneRun.arguments(app.launchArguments)
        app.launch()
        if board {
            XCTAssertTrue(item("board.canvas").waitForExistence(timeout: 30), "the board did not open")
        } else {
            XCTAssertTrue(item("library.new").waitForExistence(timeout: 30), "the library did not appear")
        }
        // The synthesizer's screen is the landscape iPad; the narrow window sits at its origin.
        PathGesture.window = PhoneRun.isPhone ? app.windows.firstMatch.frame : CGRect(x: 0, y: 0, width: 1210, height: 834)
        settle(2)
    }

    private func item(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    /// On screen, hittable and inside the window.
    private func checkReachable(_ id: String) {
        let e = item(id)
        XCTAssertTrue(e.exists, "\(id) is missing")
        guard e.exists else { return }
        XCTAssertTrue(e.isHittable, "\(id) is not hittable")
        checkInside(e, id)
    }

    private func checkInside(_ e: XCUIElement, _ name: String) {
        let window = app.windows.firstMatch.frame
        let f = e.frame
        XCTAssertTrue(f.minX >= window.minX - 0.5 && f.maxX <= window.maxX + 0.5 && f.minY >= window.minY - 0.5
                      && f.maxY <= window.maxY + 0.5, "\(name) at \(f) is outside the \(window) window")
    }

    private func drag(from a: CGPoint, to b: CGPoint) {
        let origin = app.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: a.x, dy: a.y))
            .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: b.x, dy: b.y)),
                   withVelocity: 600, thenHoldForDuration: 0.1)
    }

    /// A tap high on the board's left edge, away from the content and the bars: ends typing, closes a menu.
    private func tapEmptyBoard() {
        let window = app.windows.firstMatch.frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: window.minX + 12, dy: window.minY + 300)).tap()
        settle(0.8)
    }

    /// The narrow window's part of the screen at 96 x 96 RGBA, to tell whether the board moved.
    private func screenPixels(_ window: CGRect) -> [UInt8] {
        guard let full = XCUIScreen.main.screenshot().image.cgImage else { return [] }
        // Stored portrait with the landscape interface turned (see `upright`): the window is the image's top band.
        let scale = CGFloat(full.width) / 834
        // A phone's window is the whole screen.
        guard let cg = PhoneRun.isPhone ? full
                : full.cropping(to: CGRect(x: 0, y: 0, width: CGFloat(full.width), height: window.width * scale))
        else { return [] }
        let side = 96
        var data = [UInt8](repeating: 0, count: side * side * 4)
        data.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        return data
    }

    /// The share of pixels whose colour changed by more than 24 levels in any channel.
    private func changedFraction(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var changed = 0
        for i in stride(from: 0, to: a.count, by: 4) {
            if (0..<3).contains(where: { abs(Int(a[i + $0]) - Int(b[i + $0])) > 24 }) { changed += 1 }
        }
        return Double(changed) / Double(a.count / 4)
    }

    /// The screen turned upright and cropped to the narrow window (the simulator stores landscape shots turned).
    private func save(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: shot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        if PhoneRun.save(shot, name: "board-\(name)") { return }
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
            c.translateBy(x: size.width, y: 0)
            c.rotate(by: .pi / 2)
            c.draw(part, in: CGRect(x: 0, y: 0, width: part.width, height: part.height))
        }
    }
}
