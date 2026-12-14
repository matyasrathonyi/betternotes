import XCTest

/// The iPhone companion library, behind
/// `-NibPhoneLibraryCompanion YES`: search is the tab bar's trailing button with its field at the bottom, a round New
/// button and Scan at the bottom, and a list by default. Each check captures today's library (no argument) beside the
/// companion's, in light and dark; run once more with `TEST_RUNNER_NIB_PHONE_ORIENTATION=landscape` for landscape.
/// Shots go to `build/phone-shots/iphone-<orientation>/companion-*.png`.
/// On an iPad simulator the class skips (iPhone only).
@MainActor
final class PhoneCompanionLibraryUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        try XCTSkipUnless(PhoneRun.isPhone, "an iPhone simulator check")
        XCUIDevice.shared.orientation = PhoneRun.orientation
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    /// Before and after, light and dark: the library root, then (after) the reach of every bottom control.
    func testLibraryBeforeAndAfter() {
        for light in [true, false] {
            let scheme = light ? "light" : "dark"
            launch(companion: false, light: light)
            save("companion-library-before-\(scheme)")
            launch(companion: true, light: light)
            save("companion-library-after-\(scheme)")
            checkReach()
        }
    }

    /// Scrolled to the middle and to the end, light and dark: no control of the list rests under New, Scan or the
    /// tab pill (follow-up to #457: the floating buttons covered a row's menu arrow and star).
    func testNothingRestsUnderTheBottomControls() {
        for light in [true, false] {
            let scheme = light ? "light" : "dark"
            launch(companion: true, light: light)
            // Drags start over the rows (window coordinates; the first scroll view XCUI finds is not always the list).
            let list = app.windows.firstMatch
            // A short drag: the list rests part way, a row cut by the bottom row.
            let from = list.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.55))
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: PhoneRun.isLandscape ? -70 : -170)),
                       withVelocity: .slow, thenHoldForDuration: 0.3)
            settle(1.5)
            save("companion-library-middle-\(scheme)")
            checkNothingUnder("middle \(scheme)")
            for _ in 0..<8 {
                let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: PhoneRun.isLandscape ? 0.6 : 0.7))
                start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: PhoneRun.isLandscape ? -120 : -300)),
                            withVelocity: .fast, thenHoldForDuration: 0.1)
            }
            settle(2)
            // The list's last row (the seeded items share one date, so which one is last can change): it rests above
            // the bottom row.
            let rows = app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier BEGINSWITH 'notebook.' OR identifier BEGINSWITH 'folder.'"))
                .allElementsBoundByIndex.filter { !$0.identifier.contains(".menu") && $0.frame.height > 30 && $0.isHittable }
            let last = rows.max { $0.frame.maxY < $1.frame.maxY } ?? item("folder.Archive")
            XCTAssertTrue(last.isHittable, "\(scheme): the list did not scroll to its end")
            XCTAssertLessThanOrEqual(last.frame.maxY, item("library.scan").frame.minY,
                                     "\(scheme): the last row \(last.frame) ends under the bottom row")
            save("companion-library-end-\(scheme)")
            checkNothingUnder("end \(scheme)")
        }
    }

    /// Nothing of the list shows in the bottom row or around the tab pill: the row left of Scan and the strip beside
    /// the pill are plain page background in the screenshot (a row resting there would draw a cover, text or a
    /// separator). Controls above the row stay clear of New and Scan.
    private func checkNothingUnder(_ when: String) {
        let new = item("library.new").frame, scan = item("library.scan").frame, bar = app.tabBars.firstMatch.frame
        let window = app.windows.firstMatch.frame
        XCTAssertLessThanOrEqual(new.maxY, bar.minY + 0.5, "\(when): New \(new) reaches into the tab bar \(bar)")
        XCTAssertLessThanOrEqual(scan.maxY, bar.minY + 0.5, "\(when): Scan \(scan) reaches into the tab bar \(bar)")
        let shot = XCUIScreen.main.screenshot().image
        guard let image = shot.cgImage,
              let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return XCTFail("no pixels") }
        let scale = CGFloat(image.width) / min(window.width, window.height) * (image.width < image.height ? 1 : min(window.width, window.height) / max(window.width, window.height))
        let bpr = image.bytesPerRow, bpp = image.bitsPerPixel / 8
        // Landscape shots come turned; sample in screen points and map through the image's own orientation.
        func pixel(_ p: CGPoint) -> (Int, Int, Int) {
            var x = p.x, y = p.y
            if image.width < image.height && window.width > window.height { (x, y) = (window.height - p.y, p.x) }
            let i = Int(y * scale) * bpr + Int(x * scale) * bpp
            return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]))
        }
        let ref = pixel(CGPoint(x: window.minX + 6, y: new.midY))
        var stray: [String] = []
        let rowY = [new.minY + 2, new.midY, new.maxY - 2]
        let stripY = [bar.minY + 4, bar.midY]
        let pill = app.tabBars.buttons.allElementsBoundByIndex.map(\.frame).reduce(CGRect.null) { $0.union($1) }
        for y in rowY {
            for x in stride(from: window.minX + 6, to: scan.minX - 4, by: 7) where pixel(CGPoint(x: x, y: y)) != ref {
                stray.append("row \(Int(x)),\(Int(y))"); break
            }
        }
        for y in stripY {
            for x in stride(from: window.minX + 6, to: pill.minX - 16, by: 7) where pixel(CGPoint(x: x, y: y)) != ref {
                stray.append("strip \(Int(x)),\(Int(y))"); break
            }
        }
        XCTAssertTrue(stray.isEmpty, "\(when): list content shows in the bottom row or beside the pill at \(stray)")
    }

    /// The bottom controls: inside the safe area, at least 44 pt, and close to the bottom edge for one thumb.
    private func checkReach() {
        let window = app.windows.firstMatch.frame
        for id in ["library.new", "library.scan", "sidebar.search"] {
            let e = item(id)
            XCTAssertTrue(e.waitForExistence(timeout: 5), "no \(id)")
            let f = e.frame
            XCTAssertTrue(e.isHittable, "\(id) is not hittable")
            // The tab bar's Search button is the system's own: 36 pt tall in landscape, like Documents beside it.
            let minSide: CGFloat = id.hasPrefix("sidebar.") && PhoneRun.isLandscape ? 36 : 44
            XCTAssertGreaterThanOrEqual(min(f.width, f.height), minSide, "\(id) is \(f.size), under \(Int(minSide)) pt")
            let fromBottom = window.maxY - f.midY
            let fromTrailing = window.maxX - f.midX
            // The thumb's easy zone on a 6.3 inch phone held in one hand: the lower third, toward the trailing side.
            XCTAssertLessThan(fromBottom, window.height / 3, "\(id) centre is \(Int(fromBottom)) pt above the bottom")
            XCTAssertGreaterThan(fromBottom, 34, "\(id) sits in the home indicator's band (\(Int(fromBottom)) pt)")
            print("REACH \(PhoneRun.isLandscape ? "landscape" : "portrait") \(id) centre \(Int(fromBottom)) pt above the bottom, \(Int(fromTrailing)) pt from the trailing edge, \(Int(f.width))x\(Int(f.height))")
        }
    }

    /// Search: the field is at the bottom, and above the keyboard while typing.
    func testSearchFieldStaysAboveTheKeyboard() {
        launch(companion: true, light: true)
        item("sidebar.search").tap()
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "no search field")
        settle(1)
        if !app.keyboards.firstMatch.exists { field.tap() }
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), "no keyboard (the simulator may use a hardware keyboard)")
        settle(1)
        // A simulator that has seen a hardware keyboard reports an off-screen keyboard: that proves nothing.
        XCTAssertLessThan(keyboard.frame.minY, app.windows.firstMatch.frame.maxY - 100,
                          "the software keyboard is not on screen (turn the simulator's hardware keyboard off)")
        XCTAssertLessThanOrEqual(field.frame.maxY, keyboard.frame.minY + 0.5,
                                 "the field \(field.frame) is under the keyboard \(keyboard.frame)")
        print("REACH search field bottom \(Int(field.frame.maxY)), keyboard top \(Int(keyboard.frame.minY))")
        field.typeText("bio")
        settle(1.5)
        save("companion-search-typing")
    }

    /// New: a tap makes a Document and opens it; touch and hold opens the New sheet.
    func testNewTapAndHold() {
        launch(companion: true, light: true)
        item("library.new").press(forDuration: 0.8)
        XCTAssertTrue(item("library.new.markdownNote").waitForExistence(timeout: 5), "touch and hold opened no New sheet")
        settle(1)
        save("companion-new-sheet")
        launch(companion: true, light: true)
        item("library.new").tap()
        XCTAssertTrue(item("textdoc.text").waitForExistence(timeout: 20), "a tap on New opened no Document")
        XCTAssertFalse(item("mdnote.text").exists, "a tap on New opened a Markdown Note")
    }

    /// The largest Dynamic Type size: rows grow, nothing at the bottom is cut.
    func testLargestDynamicType() {
        launch(companion: true, light: true, size: "UICTContentSizeCategoryAccessibilityXXXL")
        save("companion-library-after-xxxl")
        checkReach()
    }

    // MARK: Helpers

    private func launch(companion: Bool, light: Bool, size: String = "UICTContentSizeCategoryL") {
        app?.terminate()
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "companion-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                               "-NibAppearance", light ? "light" : "dark",
                               "-librarySort", "modified", "-AppleLocale", "en_US", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", size, "-NibCoaches", "off",
                               "-NibPhoneLibraryCompanion", companion ? "YES" : "NO"]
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
        _ = PhoneRun.save(shot, name: name)
    }
}
