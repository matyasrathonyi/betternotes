import XCTest

/// The library's Recents (a sidebar row on the iPad, a tab on the iPhone companion): the sample library's
/// opened list (DebugSeed: Biology newest, then Math, Meeting Notes, Research Paper, Cornell Notes), then items only
/// edited (the rest of the seed, made at launch).
/// Opening an item puts it first. Shots go to `build/recents-shots/<ipad|iphone>/` in the checkout.
/// Runs on the iPad and the iPhone simulators.
@MainActor
final class LibraryRecentsUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = PhoneRun.orientation
        app = XCUIApplication()
        var args = ["-NibStorageRoot", "recents-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                    "-NibAppearance", "light", "-librarySort", "name", "-editorPreferences", "<7b7d>"]
        if !PhoneRun.isPhone { args += ["-libraryViewMode", "grid"] }
        app.launchArguments = PhoneRun.arguments(args)
        app.launch()
        XCTAssertTrue(app.element("notebook.Biology").waitForExistence(timeout: 20))
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testRecentsListsOpenedFirstAndFollowsAnOpen() {
        app.element("sidebar.recents").tap()
        XCTAssertTrue(waitForTitle(), "no Recents page")
        let biology = app.element("notebook.Biology"), math = app.element("notebook.Math"),
            cornell = app.element("notebook.Cornell Notes")
        XCTAssertTrue(biology.waitForExistence(timeout: 10))
        XCTAssertTrue(math.waitForExistence(timeout: 5))
        XCTAssertTrue(cornell.waitForExistence(timeout: 5))
        // Recency, not the library's Name sort (Biology, Cornell Notes, Math): Biology, Math, then Cornell Notes.
        XCTAssertTrue(before(biology, math), "Biology \(biology.frame) not before Math \(math.frame)")
        XCTAssertTrue(before(math, cornell), "Math \(math.frame) not before Cornell Notes \(cornell.frame)")
        // No New and no filter here; the item menu is the library's own.
        XCTAssertFalse(app.element("library.filter").exists)
        XCTAssertTrue(app.element("notebook.Cornell Notes.menu").exists)
        save("recents-before")

        cornell.tap()
        let close = app.element("editor.close")
        XCTAssertTrue(close.waitForExistence(timeout: 15))
        close.tap()
        XCTAssertTrue(cornell.waitForExistence(timeout: 10))
        let moved = NSPredicate { _, _ in self.before(cornell, biology) }
        let wait = XCTNSPredicateExpectation(predicate: moved, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [wait], timeout: 10), .completed,
                       "Cornell Notes \(cornell.frame) not first after opening it (Biology \(biology.frame))")
        save("recents-after-open")
    }

    /// The phone's tab bar: each tab selected in turn. Its icon and label are drawn in the accent (#8E51F2), and no
    /// pixel of the selected tab is system blue (it used to be). Shots `tab-<name>-<light|dark>`.
    func testPhoneTabsSelectedInTheAccent() throws {
        try XCTSkipUnless(PhoneRun.isPhone, "the phone's tab bar")
        let scheme = (ProcessInfo.processInfo.environment["NIB_EXTRA_ARGS"] ?? "").contains("dark") ? "dark" : "light"
        for (id, title) in [("documents", "Documents"), ("favorites", "Favorites"), ("recents", "Recents"), ("search", "Search")] {
            app.element("sidebar.\(id)").tap()
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            save("tab-\(id)-\(scheme)")
            let shot = XCUIScreen.main.screenshot()
            if id == "search" {
                // Selected, Search becomes the bar's search field (no tab label): nothing at the bottom is system blue.
                let window = app.windows.firstMatch.frame
                let bottom = CGRect(x: 0, y: window.maxY - 140, width: window.width, height: 140)
                let (accent, blue) = Self.count(in: shot.image, rect: bottom)
                XCTAssertEqual(blue, 0, "Search: \(blue) system blue pixels at the bottom")
                print("tab \(title) \(scheme): bottom accent \(accent) blue \(blue)")
                continue
            }
            let button = app.tabBars.buttons[title].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 5), "no \(title) tab")
            XCTAssertTrue(button.isSelected, "\(title) not selected")
            let (accent, blue) = Self.count(in: shot.image, rect: button.frame)
            XCTAssertGreaterThan(accent, 20, "\(title): \(accent) accent pixels")
            XCTAssertEqual(blue, 0, "\(title): \(blue) system blue pixels")
            print("tab \(title) \(scheme): accent \(accent) blue \(blue)")
        }
    }

    /// Pixels in `rect` (points) near the accent (#8E51F2, or its dark text #A67AFF) and near system blue (#007AFF,
    /// dark #0A84FF).
    private static func count(in image: UIImage, rect: CGRect) -> (accent: Int, blue: Int) {
        guard let cg = image.cgImage else { return (0, 0) }
        let scale = CGFloat(cg.width) / image.size.width
        let r = CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale)
            .integral.intersection(CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        guard let crop = cg.cropping(to: r) else { return (0, 0) }
        let w = crop.width, h = crop.height
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let space = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return (0, 0) }
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: h))
        func near(_ i: Int, _ c: (Int, Int, Int), _ tol: Int) -> Bool {
            abs(Int(data[i]) - c.0) <= tol && abs(Int(data[i + 1]) - c.1) <= tol && abs(Int(data[i + 2]) - c.2) <= tol
        }
        var accent = 0, blue = 0
        for i in stride(from: 0, to: data.count, by: 4) {
            if near(i, (0x8E, 0x51, 0xF2), 28) || near(i, (0xA6, 0x7A, 0xFF), 28) { accent += 1 }
            if near(i, (0x00, 0x7A, 0xFF), 40) || near(i, (0x0A, 0x84, 0xFF), 40) { blue += 1 }
        }
        return (accent, blue)
    }

    /// The page's title: the large or inline navigation title, or on the Mac tree its breadcrumb.
    private func waitForTitle() -> Bool {
        app.navigationBars["Recents"].waitForExistence(timeout: 5) || app.staticTexts["Recents"].firstMatch.exists
    }

    /// Reading order of grid tiles or list rows: a higher row first, then the left one.
    private func before(_ a: XCUIElement, _ b: XCUIElement) -> Bool {
        let fa = a.frame, fb = b.frame
        if abs(fa.minY - fb.minY) > 8 { return fa.minY < fb.minY }
        return fa.minX < fb.minX
    }

    private func save(_ name: String) {
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let shot = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: shot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        let dir = NibRepo.root.appending(path: "build/recents-shots/\(PhoneRun.isPhone ? "iphone" : "ipad")",
                                         directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: dir.appending(path: "\(name).png"))
    }
}
