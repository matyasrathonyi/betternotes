import XCTest

/// The `+ New` selector (intent columns).
/// Every row does what its earlier row did (Scan Document and Camera follow the device's camera),
/// opening and closing the popover moves no control of the library bar, and the popover hangs from `+ New`.
/// Each test launches on a new, empty storage root, landscape.
@MainActor
final class NewSelectorUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    private func launch(_ extra: [String] = []) {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibCoaches", "off", "-AppleLocale", "en_US", "-AppleLanguages", "(en)"] + extra
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 20))
    }

    /// Opens the panel and taps the row `id` (its `library.new.` suffix).
    private func choose(_ id: String) {
        app.element("library.new").tap()
        let row = app.element("library.new.\(id)")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "no row \(id)")
        XCTAssertTrue(row.isEnabled, "\(id) is disabled")
        row.tap()
    }

    /// On failure, the element tree goes into the result bundle.
    private func expect(_ element: XCUIElement, _ message: String, timeout: TimeInterval = 15) {
        if element.waitForExistence(timeout: timeout) { return }
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "tree"
        tree.lifetime = .keepAlways
        add(tree)
        XCTFail(message)
    }

    // MARK: (a) Every row does its job

    func testNotebookOpensNewNotebookSheet() {
        launch()
        choose("notebook")
        expect(app.element("newNotebook.name"), "Notebook did not open the New Notebook sheet")
    }

    func testWhiteboardOpensBoard() {
        launch()
        choose("whiteboard")
        expect(app.element("board.canvas"), "Whiteboard did not open a board", timeout: 20)
    }

    func testTextDocumentOpensDocument() {
        launch()
        choose("textDoc")
        expect(app.element("textdoc.text"), "Text Document did not open a document", timeout: 20)
    }

    func testQuickNoteOpensDraftInQuickNotes() {
        launch()
        choose("quickNote")
        let close = app.element("editor.close")
        expect(close, "Quick Note did not open a notebook")
        close.tap()
        let folder = app.element("folder.Quick Notes")
        expect(folder, "no Quick Notes folder")
        folder.tap()
        expect(app.element("notebook.Untitled (Draft)"), "no Untitled (Draft) in Quick Notes")
    }

    func testImportFromFilesOpensDocumentPicker() {
        launch()
        choose("import")
        let picker = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label IN {'Browse', 'Recents', 'On My iPad'}")).firstMatch
        expect(picker, "Import from Files did not open the document picker")
    }

    func testPhotoLibraryOpensPhotoPicker() {
        launch()
        choose("image")
        let picker = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label IN {'Photos', 'Collections', 'Albums'} OR identifier == 'PhotosPicker'"))
            .firstMatch
        expect(picker, "Photo Library did not open the photo picker")
    }

    /// Record Audio makes a `Quick Record ...` notebook, opens it and starts recording.
    func testRecordAudioOpensRecordingNotebook() {
        launch()
        choose("quickRecord")
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.alerts.buttons.matching(NSPredicate(format: "label IN {'Allow', 'OK'}")).firstMatch
        if allow.waitForExistence(timeout: 4) { allow.tap() }
        expect(app.element("editor.close"), "Record Audio did not open a notebook")
        expect(app.element("audio.pill"), "Record Audio did not start recording")
        app.element("editor.close").tap()
        let made = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'notebook.Quick Record '"))
            .firstMatch
        expect(made, "no Quick Record notebook in the library")
    }

    func testStudySetOpensNewSet() {
        launch()
        choose("studySet")
        expect(app.element("studyset.title"), "Study Set did not open a set")
        XCTAssertEqual(app.element("studyset.title").label, "Untitled Study Set")
    }

    func testFolderOpensNewFolderSheet() {
        launch()
        choose("folder")
        expect(app.element("newFolder.name"), "Folder did not open the New Folder sheet")
    }

    /// Scan Document and Camera keep today's rule: enabled only when the device reports a camera
    /// (`AddPageSources.canScan`, `canTakePhoto`), shown disabled otherwise, never removed. The iOS 27 simulator
    /// reports both as available, so here an enabled row must close the panel and bring up the camera.
    func testScanAndCameraFollowCameraAvailability() {
        for id in ["scan", "takePhoto"] {
            launch()
            app.element("library.new").tap()
            let row = app.element("library.new.\(id)")
            XCTAssertTrue(row.waitForExistence(timeout: 5), "no row \(id)")
            XCTContext.runActivity(named: "\(id) enabled: \(row.isEnabled)") { _ in }
            if row.isEnabled {
                row.tap()
                XCTAssertTrue(app.element("library.new.folder").waitForNonExistence(timeout: 5), "\(id): the popover stayed open")
                // A full-screen camera covers the library.
                let covered = expectation(for: NSPredicate { _, _ in !self.app.element("library.new").isHittable }, evaluatedWith: nil)
                if XCTWaiter().wait(for: [covered], timeout: 10) != .completed {
                    expect(app.buttons["Cancel"].firstMatch, "\(id) did not bring up the camera", timeout: 1)
                }
            }
            app.terminate()
        }
    }

    // MARK: (b) Nothing moves

    /// The library bar's controls keep their frames before, while and after the popover is open (0.5 pt).
    /// While the popover is up, accessibility hides what lies outside it (the popover is modal), so a control
    /// missing from the tree is checked by its pixels instead: what it draws keeps its box within 1 pt (one
    /// screenshot pixel is 0.5 to 0.7 pt here).
    func testOpeningMovesNoBarControl() {
        launch()
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let before = barFrames()
        for id in ["library.new", "library.viewOptions", "library.search", "library.menu", "library.filter", "ToggleSidebar"] {
            XCTAssertNotNil(before[id], "\(id) not found in the bar: \(before.keys.sorted())")
        }
        let shotBefore = windowPixels()
        app.element("library.new").tap()
        XCTAssertTrue(app.element("library.new.folder").waitForExistence(timeout: 5))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        compare(before, barFrames(), "open", pixels: (shotBefore, windowPixels()))
        // Close with a tap far from the popover (it only closes the popover).
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.92)).tap()
        XCTAssertTrue(app.element("library.new.folder").waitForNonExistence(timeout: 5), "the popover did not close")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        compare(before, barFrames(), "closed", pixels: nil)
    }

    /// Buttons of the bar (above the filter row's bottom), by identifier or label.
    private func barFrames() -> [String: CGRect] {
        guard let root = try? app.snapshot() else { XCTFail("no snapshot"); return [:] }
        let bottom = app.element("library.new").frame.maxY + 2
        var out: [String: CGRect] = [:]
        func go(_ s: XCUIElementSnapshot) {
            let key = s.identifier.isEmpty ? s.label : s.identifier
            if s.elementType == .button, !key.isEmpty, !key.hasPrefix("library.new."),
               !key.hasPrefix("debug."), s.frame.width > 0, s.frame.midY > 20, s.frame.midY < bottom, out[key] == nil {
                out[key] = s.frame
            }
            s.children.forEach(go)
        }
        go(root)
        return out
    }

    /// The window's screenshot as raw RGBA bytes, row 0 at the top.
    private struct Pixels {
        let bytes: [UInt8]
        let width: Int
        let height: Int
        let scaleX: CGFloat
        let scaleY: CGFloat

        func rgb(_ c: Int, _ r: Int) -> (Int, Int, Int)? {
            guard c >= 0, c < width, r >= 0, r < height else { return nil }
            let i = (r * width + c) * 4
            return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]))
        }
    }

    private func windowPixels() -> Pixels {
        let window = app.windows.firstMatch
        let size = window.frame.size
        // Drawn at the window's aspect: in landscape the simulator's image is the landscape picture squeezed into
        // the portrait buffer, and drawing it into the window's rect undoes that.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = window.screenshot().image
        let drawn = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let cg = drawn.cgImage else {
            XCTFail("no screenshot")
            return Pixels(bytes: [], width: 0, height: 0, scaleX: 1, scaleY: 1)
        }
        let w = cg.width, h = cg.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return Pixels(bytes: bytes, width: w, height: h, scaleX: CGFloat(w) / size.width, scaleY: CGFloat(h) / size.height)
    }

    /// The bounding box (window points) of the drawn content in `rect`: pixels that differ by more than 40 in
    /// any channel from the colour at the rect's top left corner (its background). A dimmed tint (UIKit dims
    /// the tint of what lies under a popover) keeps the box; a moved or resized control does not.
    private func inkBox(_ p: Pixels, in rect: CGRect) -> CGRect? {
        let x0 = Int(rect.minX * p.scaleX), x1 = Int(rect.maxX * p.scaleX)
        let y0 = Int(rect.minY * p.scaleY), y1 = Int(rect.maxY * p.scaleY)
        guard x1 > x0, y1 > y0, let bg = p.rgb(x0, y0) else { return nil }
        var minX = Int.max, minY = Int.max, maxX = Int.min, maxY = Int.min
        for y in y0..<y1 {
            for x in x0..<x1 {
                guard let q = p.rgb(x, y), abs(q.0 - bg.0) > 40 || abs(q.1 - bg.1) > 40 || abs(q.2 - bg.2) > 40 else { continue }
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard minX <= maxX else { return nil }
        return CGRect(x: CGFloat(minX) / p.scaleX, y: CGFloat(minY) / p.scaleY,
                      width: CGFloat(maxX - minX + 1) / p.scaleX, height: CGFloat(maxY - minY + 1) / p.scaleY)
    }

    private func compare(_ before: [String: CGRect], _ now: [String: CGRect], _ state: String, pixels: (Pixels, Pixels)?) {
        for (id, was) in before.sorted(by: { $0.key < $1.key }) {
            if let got = now[id] {
                let d = max(abs(got.minX - was.minX), abs(got.minY - was.minY),
                            abs(got.width - was.width), abs(got.height - was.height))
                XCTAssertLessThanOrEqual(d, 0.5, "\(state): \(id) moved or resized \(was) -> \(got)")
            } else if let (a, b) = pixels {
                // The popover's arrow and its soft shadow reach a few points above its frame: a control beside
                // + New is compared above that band (still its whole glyph).
                var rect = was
                let popover = app.popovers.firstMatch.frame
                if rect.intersects(popover.insetBy(dx: -24, dy: -12)) { rect.size.height = max(0, popover.minY - 12 - rect.minY) }
                let was = inkBox(a, in: rect), now = inkBox(b, in: rect)
                XCTContext.runActivity(named: "\(state): \(id) hidden from accessibility, drawn box \(String(describing: was)) -> \(String(describing: now))") { _ in }
                if let was, let now {
                    let d = max(abs(now.minX - was.minX), abs(now.minY - was.minY), abs(now.maxX - was.maxX), abs(now.maxY - was.maxY))
                    XCTAssertLessThanOrEqual(d, 1, "\(state): \(id) moved or resized on screen \(was) -> \(now)")
                } else {
                    XCTFail("\(state): \(id) draws nothing (\(String(describing: was)) -> \(String(describing: now)))")
                }
            } else {
                XCTFail("\(state): \(id) is gone")
            }
        }
    }

    // MARK: (c) The popover hangs from + New

    func testPopoverHangsFromNewButton() {
        launch()
        let new = app.element("library.new").frame
        app.element("library.new").tap()
        XCTAssertTrue(app.element("library.new.folder").waitForExistence(timeout: 5))
        let popover = app.popovers.firstMatch
        XCTAssertTrue(popover.waitForExistence(timeout: 3), "no popover")
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        let frame = popover.frame
        XCTContext.runActivity(named: "+ New \(new), popover \(frame)") { _ in }
        XCTAssertEqual(frame.minY, new.maxY, accuracy: 8, "the popover's top is not at the button's bottom")
        XCTAssertLessThan(frame.minX, new.maxX, "the popover is not under + New")
        XCTAssertGreaterThan(frame.maxX, new.minX, "the popover is not under + New")
        // Every row inside the popover.
        for id in ["notebook", "takePhoto", "folder", "studySet"] {
            XCTAssertTrue(frame.contains(app.element("library.new.\(id)").frame), "\(id) is outside the popover")
        }
    }

    // MARK: The Mac's own menu (pointer first)

    /// `-NibPointerFirst YES` gives the simulator the Mac's input style, so `+ New` opens the app's own menu
    /// (`PointerMenu`) instead of the panel: the three groups in order, pointer-sized rows (30 pt,
    /// not 44), a click outside closes it, and a row does what the panel's row does. (Scan Document and Camera follow
    /// the device's camera, as in the panel; the Mac has none.)
    func testPointerMenuRowsAndPick() {
        launch(["-NibPointerFirst", "YES"])
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        app.element("library.new").tap()
        let menu = app.element("library.new.menu")
        expect(menu, "+ New did not open the app's menu")
        let ids = ["notebook", "whiteboard", "textDoc", "markdownNote", "quickNote", "import", "image", "convertFile",
                   "openVault", "quickRecord", "studySet", "folder"]
        var lastY: CGFloat = -1
        for id in ids {
            let row = app.element("library.new.\(id)")
            XCTAssertTrue(row.waitForExistence(timeout: 3), "no row \(id)")
            XCTAssertEqual(row.frame.height, 30, accuracy: 0.5, "\(id) is not a pointer-sized row")
            XCTAssertGreaterThan(row.frame.minY, lastY, "\(id) out of order")
            XCTAssertTrue(menu.frame.contains(row.frame), "\(id) is outside the menu")
            lastY = row.frame.minY
        }
        // A click outside closes it and does nothing else.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.8)).tap()
        XCTAssertTrue(menu.waitForNonExistence(timeout: 3), "a click outside did not close the menu")
        XCTAssertFalse(app.element("board.canvas").exists)
        // A row picks.
        app.element("library.new").tap()
        XCTAssertTrue(app.element("library.new.whiteboard").waitForExistence(timeout: 3))
        app.element("library.new.whiteboard").tap()
        expect(app.element("board.canvas"), "Whiteboard from the menu did not open a board", timeout: 20)
    }

    /// Press on `+ New`, drag to a row, release: the row is picked in one gesture, as in a macOS menu.
    func testPointerMenuPressDragRelease() {
        launch(["-NibPointerFirst", "YES"])
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        let new = app.element("library.new")
        // The menu opens on the press; the row's place is known once it is up, so drag to where Text Document sits
        // (third row of Write: header 24 + 2.5 rows of 30 below the menu's 6 pt inset, 4 pt under the button).
        let start = new.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        let target = new.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0))
            .withOffset(CGVector(dx: 20, dy: new.frame.height + 4 + 6 + 24 + 2.5 * 30))
        start.press(forDuration: 0.3, thenDragTo: target)
        expect(app.element("textdoc.text"), "press, drag and release on Text Document did not open a document", timeout: 20)
    }

    // MARK: Captures

    /// Light and dark captures of the open panel (kept in the result bundle; also written to `$NIB_SHOT_DIR`
    /// when set, pass `TEST_RUNNER_NIB_SHOT_DIR=<folder>` to xcodebuild).
    func testCaptures() {
        for appearance in ["light", "dark"] {
            launch(["-NibAppearance", appearance])
            // The library fades in after launch; a tap during the fade can be lost.
            RunLoop.current.run(until: Date().addingTimeInterval(2))
            app.element("library.new").tap()
            if !app.element("library.new.folder").waitForExistence(timeout: 3) { app.element("library.new").tap() }
            XCTAssertTrue(app.element("library.new.folder").waitForExistence(timeout: 5))
            RunLoop.current.run(until: Date().addingTimeInterval(1.2))
            let screenshot = app.windows.firstMatch.screenshot()
            if let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"], !dir.isEmpty {
                try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/new-selector-\(appearance).png"))
            }
            let shot = XCTAttachment(screenshot: screenshot)
            shot.name = "new-selector-\(appearance)"
            shot.lifetime = .keepAlways
            add(shot)
            app.terminate()
        }
    }
}
