import XCTest

/// Known issues: the study set title clear of the undo capsule in every orientation
/// and after turning, a folder's title kept in the bar's one row with the library
/// sidebar hidden, and the double tap zoom on Nib's own zoom path.
@MainActor
final class TitleLayoutZoomStickyUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    private func launch(_ extra: [String]) {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAppearance", "dark", "-editorPreferences", "<7b7d>", "-NibCoaches", "off",
                                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryS"] + extra
        app.launch()
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: screenshot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] else { return }
        let url = URL(filePath: dir, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try? screenshot.pngRepresentation.write(to: url.appending(path: "\(name).png"))
    }

    // MARK: Study set title clear of the undo capsule

    private func assertTitleClear(_ phase: String, file: StaticString = #filePath, line: UInt = #line) {
        settle(2)
        let title = app.element("studyset.title"), undo = app.element("editor.undo")
        XCTAssertTrue(title.exists && undo.exists, phase, file: file, line: line)
        XCTAssertFalse(title.frame.intersects(undo.frame.insetBy(dx: -4, dy: -4)),
                       "\(phase): title \(title.frame) under undo \(undo.frame)", file: file, line: line)
        XCTAssertGreaterThanOrEqual(title.frame.minX, 20, "\(phase): title cut at the left", file: file, line: line)
    }

    /// The title stays clear of the capsule when the set opens in landscape and turns to portrait and
    /// back, for a set with cards and an empty one (the iPad case: "...ed Study Set").
    func testStudySetTitleClearAcrossTurns() {
        for (name, extra) in [("cards", ["-NibStudySet", "Spanish Verbs"]),
                              ("empty", ["-NibStudySet", "Untitled Study Set", "-NibStudySetEmpty"])] {
            XCUIDevice.shared.orientation = .landscapeLeft
            launch(extra)
            XCTAssertTrue(app.element("studyset.title").waitForExistence(timeout: 25))
            assertTitleClear("\(name) landscape")
            shot("w13b-studyset-\(name)-landscape")
            XCUIDevice.shared.orientation = .portrait
            assertTitleClear("\(name) portrait after landscape")
            shot("w13b-studyset-\(name)-portrait")
            XCUIDevice.shared.orientation = .landscapeLeft
            assertTitleClear("\(name) landscape again")
            XCUIDevice.shared.orientation = .portrait
            assertTitleClear("\(name) portrait again")
            app.terminate()
        }
        // Opened in portrait from the start.
        XCUIDevice.shared.orientation = .portrait
        launch(["-NibStudySet", "Untitled Study Set", "-NibStudySetEmpty"])
        XCTAssertTrue(app.element("studyset.title").waitForExistence(timeout: 25))
        assertTitleClear("empty opened in portrait")
    }

    // MARK: Folder title with the sidebar hidden

    /// The folder's name sits in the bar's one row, after the back button, not on a second row under
    /// the tab bar; the folder's content starts as high as with the sidebar shown.
    func testFolderTitleInOneRowWithSidebarHidden() {
        launch(["-NibSeedLibrary", "showcase"])
        let filter = app.element("library.filter")
        XCTAssertTrue(app.element("folder.School").waitForExistence(timeout: 15))
        app.element("folder.School").tap()
        XCTAssertTrue(app.element("notebook.History").waitForExistence(timeout: 10))
        settle(1)
        let shownFilterY = filter.frame.minY
        shot("w13b-folder-sidebar-shown")
        app.terminate()

        launch(["-NibSeedLibrary", "showcase", "-NibSidebarHidden", "YES"])
        let favorites = app.buttons["Favorites"].firstMatch
        XCTAssertTrue(favorites.waitForExistence(timeout: 15))
        let inTopBar = expectation(for: NSPredicate { _, _ in favorites.frame.minY < 60 }, evaluatedWith: nil)
        wait(for: [inTopBar], timeout: 5)
        app.element("folder.School").tap()
        XCTAssertTrue(app.element("notebook.History").waitForExistence(timeout: 10))
        settle(1)
        let title = app.element("library.inlineTitle")
        XCTAssertTrue(title.waitForExistence(timeout: 5), "no title in the bar's row")
        XCTAssertEqual(title.frame.midY, favorites.frame.midY, accuracy: 8, "title \(title.frame) not in the tab bar's row \(favorites.frame)")
        XCTAssertEqual(title.label, "School")
        XCTAssertGreaterThan(title.frame.width, 40, "the title is cut short: \(title.frame)")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label == 'School' AND identifier != 'library.inlineTitle'"))
            .allElementsBoundByIndex.contains { $0.frame.minY > favorites.frame.maxY && $0.frame.minY < filter.frame.minY },
                       "a second-row title is still there")
        XCTAssertEqual(filter.frame.minY, shownFilterY, accuracy: 2, "the folder's content sits lower with the sidebar hidden")
        shot("w13b-folder-sidebar-hidden")
        // Back to Documents: the large title as before.
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.element("folder.School").waitForExistence(timeout: 5))
        XCTAssertFalse(app.element("library.inlineTitle").exists, "the root keeps its large title")
    }

    // MARK: Double tap zoom

    private var status: String {
        app.element("debug.refresh").tap()
        return (app.element("debug.status").value as? String) ?? ""
    }

    private func zoom() -> Double {
        let s = status
        guard let r = s.range(of: "zoom=") else { return 0 }
        return Double(s[r.upperBound...].prefix { $0 != ";" }) ?? 0
    }

    private func fitWidth() -> Double {
        let s = status
        guard let r = s.range(of: "fitw=") else { return 0 }
        return Double(s[r.upperBound...].prefix { $0 != ";" }) ?? 0
    }

    /// A one-finger double tap zooms to the screen width and a second one back to the whole
    /// page, on Nib's 0.20 s path. Both orientations (in portrait the width may already be the whole page).
    func testDoubleTapZoomsInAndOut() {
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            XCUIDevice.shared.orientation = orientation
            let tag = orientation == .portrait ? "portrait" : "landscape"
            launch(["-NibSeedLibrary", "showcase", "-NibOpenNotebook", "Biology", "-NibTestHooks", "-NibPencilOnly"])
            let canvas = app.element("canvas.0")
            XCTAssertTrue(canvas.waitForExistence(timeout: 25))
            XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 10))
            settle(1)
            // A double tap zooms with a writing tool (in Lasso and Text it belongs to the selection).
            app.typeKey("p", modifierFlags: [])
            settle(0.5)
            XCTAssertEqual(zoom(), 1, accuracy: 0.02)
            let width = fitWidth()
            canvas.doubleTap()
            settle(0.6)
            let expected = width > 1.01 ? width : 1
            XCTAssertEqual(zoom(), expected, accuracy: 0.03, "\(tag): a double tap did not zoom to the width \(width): \(status)")
            shot("w13b-double-tap-width-\(tag)")
            // At the width the page may report no hit point: double tap the middle of the window.
            app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)).doubleTap()
            settle(0.6)
            XCTAssertEqual(zoom(), 1, accuracy: 0.03, "\(tag): a second double tap did not go back to the whole page")
            shot("w13b-double-tap-whole-\(tag)")
            app.terminate()
        }
        XCUIDevice.shared.orientation = .portrait
    }

    // MARK: Sticky layering

    /// The page's pixels in `rect` (points) as RGBA bytes.
    private func pixels(_ shot: UIImage, _ rect: CGRect) -> [UInt8] {
        // A landscape screenshot's bitmap is the device's portrait buffer with an orientation flag: draw
        // it upright first, so its pixels line up with element frames.
        let format = UIGraphicsImageRendererFormat()
        format.scale = shot.scale
        let image = UIGraphicsImageRenderer(size: shot.size, format: format).image { _ in shot.draw(at: .zero) }
        guard let cg = image.cgImage else { return [] }
        let scale = CGFloat(cg.width) / image.size.width
        let r = CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale).integral
        guard let crop = cg.cropping(to: r) else { return [] }
        var out = [UInt8](repeating: 0, count: crop.width * crop.height * 4)
        let ctx = CGContext(data: &out, width: crop.width, height: crop.height, bitsPerComponent: 8, bytesPerRow: crop.width * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        return out
    }

    /// A sticky note placed over a rectangle keeps covering it when Handwriting in Note puts the note
    /// under the ink: the note's area looks the same before and after (the rectangle's
    /// outline was once drawn over the note).
    func testStickyKeepsCoveringAShapeInHandwritingMode() {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAppearance", "dark", "-editorPreferences", "<7b7d>", "-NibCoaches", "off",
                                "-NibSeedLibrary", "showcase", "-NibOpenNotebook", "Biology",
                                "-NibSceneSteps", "tap:tool.writing;key:pen;wait:0.6;page:3;wait:0.8;"
                                    + "tap:tool.shapes;wait:0.5;tap:shapeTool.rectangle;drag:130,300,320,420;wait:0.8;objects:deselect;"
                                    + "tap:tool.stickyNote;wait:0.8;objtap:260,360;wait:1;objects:deselect;"
                                    + "tap:tool.eraser;wait:6;"
                                    + "tap:tool.lasso;wait:0.6;objtap:260,360;wait:1;objects:handwriting=on;wait:1;objects:done"]
        app.launch()
        // The eraser marks the moment between placing the note and turning its handwriting on.
        let eraser = app.element("tool.eraser")
        let marked = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isSelected == true"), object: eraser)
        XCTAssertEqual(XCTWaiter().wait(for: [marked], timeout: 40), .completed, "the scene did not reach the note")
        settle(1)
        let canvas = app.element("canvas.3")
        XCTAssertTrue(canvas.exists, "page 4 is not on screen")
        // Letter paper, 612 pt wide; the note is 150 pt square centred on (260, 360); the rectangle (130 to 320, 300 to 420) runs out of its left edge.
        let page = canvas.frame
        let k = page.width / 612
        let area = CGRect(x: page.minX + 193 * k, y: page.minY + 293 * k, width: 134 * k, height: 134 * k)
        let before = XCUIScreen.main.screenshot()
        shot("w13b-sticky-before-handwriting")
        XCTAssertTrue(app.element("scene.done").waitForExistence(timeout: 20), "scene steps did not finish")
        settle(1)
        XCTAssertEqual(canvas.frame, page, "the page moved")
        XCTAssertTrue(app.element("tool.writing").isSelected, "handwriting in the note did not hand over to the pen")
        let after = XCUIScreen.main.screenshot()
        shot("w13b-sticky-after-handwriting")
        XCTAssertEqual(before.image.size.width, app.windows.firstMatch.frame.width, accuracy: 1,
                       "the shot's size \(before.image.size) is not the window's \(app.windows.firstMatch.frame.size)")
        let a = pixels(before.image, area), b = pixels(after.image, area)
        XCTAssertEqual(a.count, b.count)
        XCTAssertGreaterThan(a.count, 0)
        // Pixels that differ by more than 40 in a channel: the rectangle's outline over the note would be
        // a few percent of the area.
        var changed = 0
        for p in stride(from: 0, to: min(a.count, b.count), by: 4) {
            let d = max(abs(Int(a[p]) - Int(b[p])), abs(Int(a[p + 1]) - Int(b[p + 1])), abs(Int(a[p + 2]) - Int(b[p + 2])))
            if d > 40 { changed += 1 }
        }
        let fraction = Double(changed) / Double(max(1, a.count / 4))
        XCTAssertLessThan(fraction, 0.002, "the note's area changed in handwriting mode (\(changed) pixels): the shape shows through")
    }
}
