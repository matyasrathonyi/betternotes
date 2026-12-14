import XCTest

/// Library menu redesign: the library's "..." (`library.menu`) opens Nib's own panel instead of a system menu. Each test here
/// fails on the old menu (DEBUG `-NibSystemLibraryMenu`, or the code before this change): run with
/// `TEST_RUNNER_NIB_LIBRARY_MENU_OLD=1` for the failing run from the same build.
/// Sample library, landscape, throwaway storage. Screenshots go to `$NIB_SHOT_DIR` when set.
@MainActor
final class LibraryMenuPanelUITests: XCTestCase {
    var app: XCUIApplication!

    /// The rows in order with the seeded library: id, VoiceOver label. The import row is there only for an empty
    /// library (`testImportOnlyInAnEmptyLibrary`).
    private static let rows = [("menu.settings", "Settings"), ("menu.trash", "Trash Bin"), ("menu.about", "About Betternotes")]

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "librarymenu-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                               "-NibAppearance", "light", "-libraryViewMode", "grid", "-librarySort", "modified",
                               "-AppleLocale", "en_US", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
                               "-NibCoaches", "off", "-NibSidebarHidden", "NO"]
        if ProcessInfo.processInfo.environment["NIB_LIBRARY_MENU_OLD"] == "1" { app.launchArguments.append("-NibSystemLibraryMenu") }
        if ProcessInfo.processInfo.environment["NIB_LIBRARY_MENU_NO_BACKDROP"] == "1" { app.launchArguments.append("-NibLibraryMenuNoBackdrop") }
    }

    override func tearDown() async throws {
        app?.terminate()
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    private func launch(_ extra: [String] = []) {
        app.launchArguments += extra
        app.launch()
        XCTAssertTrue(button.waitForExistence(timeout: 30), "the library did not show its menu button")
        settle(2)
    }

    // MARK: Helpers

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func item(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private var button: XCUIElement { item("library.menu") }
    private var panel: XCUIElement { item("library.menu.panel") }

    private func openPanel() {
        button.tap()
        XCTAssertTrue(panel.waitForExistence(timeout: 5), "the library menu did not open its panel")
        settle(0.5)
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? Self.upright(XCUIScreen.main.screenshot().image).pngData()?
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }

    /// The screenshot drawn upright: the raw picture of a landscape iPad is in the screen's portrait pixel order.
    private static func upright(_ image: UIImage) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in image.draw(at: .zero) }
    }

    /// The panel's rows hang under the button, inside the panel, in order, each 44 pt or taller, none over another.
    private func checkPanel(_ name: String, width: CGFloat) {
        let window = app.windows.firstMatch.frame
        let b = button.frame
        let f = panel.frame
        XCTAssertGreaterThanOrEqual(f.minY, b.maxY - 0.5, "\(name): the panel \(f) covers its button \(b)")
        XCTAssertLessThanOrEqual(f.minY - b.maxY, 16, "\(name): the panel floats \(f.minY - b.maxY) pt under its button")
        XCTAssertLessThanOrEqual(abs(f.maxX - b.maxX), 24, "\(name): the panel is not right-aligned to its button")
        XCTAssertTrue(window.insetBy(dx: -0.5, dy: -0.5).contains(f), "\(name): the panel \(f) runs out of the window \(window)")
        XCTAssertEqual(f.width, width, accuracy: 1, "\(name): the panel is \(f.width) pt wide")
        var last = CGRect.zero
        for (id, label) in Self.rows {
            let row = item(id)
            for _ in 0..<6 where !row.isHittable { panel.swipeUp() }
            XCTAssertTrue(row.exists && row.isHittable, "\(name): \(id) cannot be reached")
            let r = row.frame
            XCTAssertEqual(row.label, label, "\(name): \(id) reads \(row.label)")
            XCTAssertTrue(f.insetBy(dx: -0.5, dy: -0.5).contains(r), "\(name): \(id) at \(r) is outside the panel \(f)")
            XCTAssertGreaterThanOrEqual(r.height, 43.5, "\(name): \(id) is \(r.height) pt tall, under a 44 pt target")
            if !last.isEmpty, last.minY < r.minY {
                XCTAssertGreaterThanOrEqual(r.minY, last.maxY - 0.5, "\(name): \(id) overlaps the row above it")
            }
            last = r
        }
    }

    // MARK: Hangs from its button, rows in order, a second tap closes it

    func testMenuHangsFromItsButtonAndClosesOnSecondTap() {
        launch()
        let before = button.frame
        openPanel()
        shot("library-menu-light")
        XCTAssertEqual(panel.label, "Menu", "VoiceOver does not name the panel")
        checkPanel("light", width: 270)
        // Settings and Trash in one card, About in its own card under them.
        let settings = item("menu.settings").frame, trash = item("menu.trash").frame, about = item("menu.about").frame
        XCTAssertGreaterThan(about.minY - trash.maxY, trash.minY - settings.maxY + 6, "About Betternotes is not in its own card")
        XCTAssertEqual(button.frame, before, "opening moved the menu button")
        // A second tap on the button closes it, and it stays closed.
        button.tap()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 3), "a second tap did not close the panel")
        settle(1)
        XCTAssertFalse(panel.exists, "the panel opened again after the second tap")
        XCTAssertEqual(button.frame, before, "closing moved the menu button")
        // A tap outside closes it without opening anything.
        openPanel()
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 3), "a tap outside did not close the panel")
        XCTAssertFalse(item("canvas.0").waitForExistence(timeout: 1), "the tap that closed the panel opened a notebook")
    }

    // MARK: The panel holds still while it opens

    /// The panel's top edge moves under 1 pt from 0.2 s to 1.2 s after the open (`-NibPanelDrift`). Hung from the glass
    /// button itself it followed the button's tap animation, about 9 pt up and back (`-NibLibraryMenuButtonAnchor`, or
    /// the code before this change): run with `TEST_RUNNER_NIB_LIBRARY_MENU_BUTTON_ANCHOR=1` for the failing run from the same build.
    func testPanelTopStaysStillWhileOpening() {
        var extra = ["-NibPanelDrift"]
        if ProcessInfo.processInfo.environment["NIB_LIBRARY_MENU_BUTTON_ANCHOR"] == "1" { extra.append("-NibLibraryMenuButtonAnchor") }
        launch(extra)
        for i in 0..<3 {
            openPanel()
            settle(1.2)
            let value = (panel.value as? String) ?? ""
            let drift = Double(value.replacingOccurrences(of: "drift=", with: "")) ?? .infinity
            XCTAssertLessThan(drift, 1, "open \(i + 1): the panel's top moved \(value) while it opened")
            button.tap()
            XCTAssertTrue(panel.waitForNonExistence(timeout: 3), "open \(i + 1): a second tap did not close the panel")
            settle(1)
        }
    }

    // MARK: Keyboard: Cmd-period closes the panel

    /// Cmd-period closes the panel (the component's key command). Escape is not tested: on Xcode 27 XCUITest's
    /// `typeKey(XCUIKeyboardKey.escape)` sends no key event at all.
    func testCommandPeriodClosesThePanel() {
        launch()
        openPanel()
        app.typeKey(".", modifierFlags: .command)
        XCTAssertTrue(panel.waitForNonExistence(timeout: 3), "Cmd-period did not close the library menu")
    }

    // MARK: Every row has a Nib icon

    /// The row's leading 44 pt (where the icon sits) has drawn pixels unlike the row's own fill, for every row.
    func testEveryRowHasAnIcon() throws {
        launch()
        openPanel()
        let image = try XCTUnwrap(Self.upright(XCUIScreen.main.screenshot().image).cgImage)
        let window = app.windows.firstMatch.frame
        let scale = CGFloat(image.width) / window.width
        let pixels = try XCTUnwrap(Pixels(image))
        for (id, _) in Self.rows {
            let r = item(id).frame
            // The fill: a spot in the row's middle, past the title (the cards are plain).
            let fill = pixels.color(x: Int((r.maxX - 30) * scale), y: Int(r.midY * scale))
            var drawn = 0
            for y in stride(from: Int((r.minY + 8) * scale), to: Int((r.maxY - 8) * scale), by: 1) {
                for x in stride(from: Int(r.minX * scale), to: Int((r.minX + 44) * scale), by: 1)
                where Pixels.distance(pixels.color(x: x, y: y), fill) > 60 {
                    drawn += 1
                }
            }
            XCTAssertGreaterThan(drawn, 40, "\(id) has no icon (\(drawn) drawn pixels in its leading 44 pt)")
        }
    }

    // MARK: Each row does what the old item did

    func testEachRowOpensItsPage() {
        launch()
        // Settings: the Settings sheet at its root.
        openPanel()
        item("menu.settings").tap()
        XCTAssertTrue(item("settings.backup").waitForExistence(timeout: 5), "Settings did not open at its root")
        XCTAssertFalse(panel.exists, "the panel stayed open under Settings")
        item("settings.done").tap()
        XCTAssertTrue(item("settings.backup").waitForNonExistence(timeout: 5))
        settle(1)
        // Trash Bin.
        openPanel()
        item("menu.trash").tap()
        XCTAssertTrue(item("trash.title").waitForExistence(timeout: 5), "Trash Bin did not open")
        item("trash.done").tap()
        XCTAssertTrue(item("trash.title").waitForNonExistence(timeout: 5))
        settle(1)
        // About Nib.
        openPanel()
        item("menu.about").tap()
        XCTAssertTrue(item("about.version").waitForExistence(timeout: 5), "About did not open")
        item("about.close").tap()
        XCTAssertTrue(item("about.version").waitForNonExistence(timeout: 5))
    }

    // MARK: The import row only in an empty library

    /// The row is in the menu only while the library has no documents. With the seeded library it is
    /// not there; with an empty one (fresh storage, no seed) it sits between Settings and Trash and opens the importer.
    func testImportOnlyInAnEmptyLibrary() {
        launch()
        openPanel()
        shot("library-menu-with-items")
        XCTAssertTrue(item("menu.trash").exists, "the seeded menu has no Trash Bin")
        XCTAssertFalse(item("menu.import").exists, "the import row is in the menu of a library with documents")
        button.tap()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 3))
        app.terminate()

        // Empty: the same launch without the seed, onboarding done.
        var args = app.launchArguments
        if let i = args.firstIndex(of: "-NibSeedLibrary") { args.removeSubrange(i...(i + 1)) }
        if let i = args.firstIndex(of: "-NibStorageRoot") { args[i + 1] = "librarymenu-empty-\(UUID().uuidString)" }
        app.launchArguments = args + ["-NibOnboardingStage", "done"]
        launch()
        XCTAssertTrue(item("library.empty").waitForExistence(timeout: 20), "the unseeded library is not empty")
        openPanel()
        shot("library-menu-empty")
        let settings = item("menu.settings"), importRow = item("menu.import"), trash = item("menu.trash")
        XCTAssertTrue(importRow.exists, "an empty library's menu has no import row")
        XCTAssertEqual(importRow.label, ImportTexts.importTitle)
        XCTAssertLessThan(settings.frame.minY, importRow.frame.minY, "Import is not under Settings")
        XCTAssertLessThan(importRow.frame.minY, trash.frame.minY, "Import is not over Trash Bin")
        // It opens the importer's sheet, with its file and folder choices.
        importRow.tap()
        XCTAssertTrue(item("libraryImport.sheet").waitForExistence(timeout: 5), "the import row did not open the importer")
        XCTAssertTrue(item("libraryImport.chooseFile").waitForExistence(timeout: 5), "the importer has no Choose File")
        XCTAssertFalse(panel.exists, "the panel stayed open under the importer")
    }

    // MARK: The header controls: clear of the panel, or behind it under the backdrop

    /// The library's "..." panel must not look as if it sits on top of the buttons below it.
    /// The header row under the bar (filter, + New, view options) is either clear of the panel, or the panel covers it
    /// with the dimmed backdrop over the whole of each control it touches. Portrait and landscape, light and dark, and
    /// the 320 pt window. Fails on the panel without the backdrop (`-NibLibraryMenuNoBackdrop`, or the code before
    /// this change): run with `TEST_RUNNER_NIB_LIBRARY_MENU_NO_BACKDROP=1` for the failing run (and the before shots)
    /// from the same build.
    func testHeaderControlsClearOrUnderBackdrop() {
        // Each layout reports on its own (the failing run shows every layout, with its shot).
        continueAfterFailure = true
        let base = app.launchArguments
        let cases: [(name: String, orientation: UIDeviceOrientation, look: String, extra: [String])] = [
            ("landscape-light", .landscapeLeft, "light", []), ("landscape-dark", .landscapeLeft, "dark", []),
            ("portrait-light", .portrait, "light", []), ("portrait-dark", .portrait, "dark", []),
            ("narrow-light", .landscapeLeft, "light", ["-NibNarrowWindow", "320"]),
            ("narrow-dark", .landscapeLeft, "dark", ["-NibNarrowWindow", "320"]),
        ]
        for c in cases {
            XCUIDevice.shared.orientation = c.orientation
            app.launchArguments = base.map { $0 == "light" ? c.look : $0 }
            if let i = app.launchArguments.firstIndex(of: "-NibStorageRoot") {
                app.launchArguments[i + 1] = "librarymenu-header-\(UUID().uuidString)"
            }
            launch(c.extra)
            // On the simulator the first tap after a portrait launch can be lost (the button's action never runs; a
            // second tap opens it, seen in a diagnostic run). Not what this test checks: tap once more, and say so.
            button.tap()
            if !panel.waitForExistence(timeout: 3) {
                print("[library menu header] \(c.name): first tap lost, tapping again")
                settle(1)
                button.tap()
            }
            guard panel.waitForExistence(timeout: 5) else {
                XCTFail("\(c.name): the library menu did not open its panel")
                app.terminate()
                continue
            }
            settle(0.5)
            shot("library-menu-header-\(c.name)")
            let f = panel.frame
            let backdrop = item("library.menu.backdrop")
            var touched = 0
            for id in ["library.filter", "library.new", "library.viewOptions"] {
                let control = item(id)
                guard control.exists else { continue }
                let r = control.frame
                guard !r.isEmpty, r.intersects(f) else { continue }
                touched += 1
                XCTAssertTrue(backdrop.exists, "\(c.name): the panel \(f) covers \(id) \(r) with no backdrop behind it")
                if backdrop.exists {
                    XCTAssertTrue(backdrop.frame.insetBy(dx: -0.5, dy: -0.5).contains(r),
                                  "\(c.name): the backdrop \(backdrop.frame) does not cover all of \(id) \(r)")
                }
            }
            print("[library menu header] \(c.name) panel \(f) touches \(touched) controls, backdrop \(backdrop.exists)")
            // The panel stays usable over the backdrop: its rows answer and an outside tap closes both.
            XCTAssertTrue(item("menu.trash").isHittable, "\(c.name): the backdrop covers the panel's rows")
            app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap()
            XCTAssertTrue(panel.waitForNonExistence(timeout: 3), "\(c.name): a tap outside did not close the panel")
            XCTAssertTrue(backdrop.waitForNonExistence(timeout: 2), "\(c.name): the backdrop stayed after the panel closed")
            app.terminate()
        }
    }

    /// Every place the menu opens from has the backdrop: a pushed folder (its own bar) and Favorites.
    func testBackdropFromEveryEntry() {
        launch()
        for (entry, name) in [("folder.Work", "folder"), ("sidebar.favorites", "favorites")] {
            let target = item(entry)
            XCTAssertTrue(target.waitForExistence(timeout: 10), "no \(entry) to open")
            target.tap()
            settle(1.5)
            XCTAssertTrue(button.waitForExistence(timeout: 5), "\(name): no menu button")
            openPanel()
            shot("library-menu-entry-\(name)")
            let backdrop = item("library.menu.backdrop")
            XCTAssertTrue(backdrop.exists, "\(name): the menu opened with no backdrop")
            XCTAssertTrue(item("menu.trash").isHittable, "\(name): the backdrop covers the panel's rows")
            button.tap()
            XCTAssertTrue(panel.waitForNonExistence(timeout: 3), "\(name): a second tap did not close the panel")
            XCTAssertTrue(backdrop.waitForNonExistence(timeout: 2), "\(name): the backdrop stayed after the panel closed")
            settle(1)
        }
    }

    // MARK: Layout: dark, narrow window, largest text

    func testDarkShot() {
        app.launchArguments = app.launchArguments.map { $0 == "light" ? "dark" : $0 }
        launch()
        openPanel()
        shot("library-menu-dark")
        checkPanel("dark", width: 270)
    }

    func testLayoutNarrowWindow() {
        launch(["-NibNarrowWindow", "320"])
        openPanel()
        shot("library-menu-narrow")
        checkPanel("narrow", width: min(270, app.windows.firstMatch.frame.width - 20))
    }

    func testLayoutLargestText() {
        app.launchArguments = app.launchArguments.map { $0 == "UICTContentSizeCategoryL" ? "UICTContentSizeCategoryAccessibilityXXXL" : $0 }
        launch()
        openPanel()
        shot("library-menu-axxxl")
        // The editor panel's 340 at the accessibility sizes.
        checkPanel("axxxl", width: 340)
        shot("library-menu-axxxl-end")
    }

    // MARK: Open time (paired: run both tests in one job)

    /// Five opens of the panel, timed from the touch down on the button to the first changed frame and the settled
    /// frame (window pictures, `OpenFrameProbe`). Printed as `[library menu open] panel first/settled,...`.
    func testOpenTimePanel() { openTimes(old: false) }

    /// The same five opens of the old system menu (`-NibSystemLibraryMenu`).
    func testOpenTimeSystemMenu() { openTimes(old: true) }

    private func openTimes(old: Bool) {
        launch(["-NibOpenProbe"] + (old ? ["-NibSystemLibraryMenu"] : []))
        // The system menu's rows carry no identifiers in the tree; its Trash Bin is found by its label.
        let marker = old ? app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'menu.trash' OR label == 'Trash Bin'")).firstMatch
            : panel
        for _ in 0..<5 {
            button.tap()
            XCTAssertTrue(marker.waitForExistence(timeout: 5), "the menu did not open")
            settle(2)  // the probe runs 1.5 s
            app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap()
            XCTAssertTrue(marker.waitForNonExistence(timeout: 4), "the menu did not close")
            settle(1)
        }
        let times = (item("debug.libraryMenuProbe").value as? String) ?? ""
        print("[library menu open] \(old ? "systemMenu" : "panel") \(times)")
        XCTAssertEqual(times.split(separator: ",").count, 5, "the probe did not time every open: \(times)")
    }
}

/// RGBA pixels of a screenshot.
private struct Pixels {
    let data: [UInt8]
    let width: Int
    let height: Int

    init?(_ image: CGImage) {
        width = image.width
        height = image.height
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        let ok = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        guard ok else { return nil }
        data = buffer
    }

    func color(x: Int, y: Int) -> (Int, Int, Int) {
        let cx = min(max(x, 0), width - 1), cy = min(max(y, 0), height - 1)
        let i = (cy * width + cx) * 4
        return (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]))
    }

    static func distance(_ a: (Int, Int, Int), _ b: (Int, Int, Int)) -> Int {
        abs(a.0 - b.0) + abs(a.1 - b.1) + abs(a.2 - b.2)
    }
}
