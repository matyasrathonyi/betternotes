import Vision
import XCTest

/// Text size in Markdown notes on the iPad and the iPhone: the note follows the
/// system text size (Dynamic Type), the Text Size button in the tool row steps a level on top, and the bars keep their
/// buttons at the largest sizes. Line heights are read from the screenshot with Vision's text recognition, so the text
/// is laid out larger, not scaled as a picture. Captures go to `NIB_SHOT_DIR` when set.
/// Runs on the iPad and the iPhone.
@MainActor
final class MarkdownTextSizeUITests: XCTestCase {
    var app: XCUIApplication!
    var root: URL!

    static let note = """
    # Size check

    A body line to measure.

    - First item in a list
    - Second item

    | Column | Other |
    | --- | --- |
    | Cell | Value |

    > [!note] Callout title
    > Callout body text.

    """

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = PhoneRun.orientation
        root = URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
            .appending(path: "mdsize-\(UUID().uuidString)", directoryHint: .isDirectory)
        let documents = root.appending(path: "Documents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try Data(Self.note.utf8).write(to: documents.appending(path: "Size.md"))
    }

    override func tearDown() async throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private func launch(category: String, _ extra: [String] = []) {
        app = XCUIApplication()
        app.launchArguments = PhoneRun.arguments([
            "-NibStorageRoot", root.path, "-libraryViewMode", "grid", "-librarySort", "modified",
            "-NibAnyInput", "-NibAppearance", "light", "-NibCoaches", "off",
            "-UIPreferredContentSizeCategoryName", category,
            "-AppleLocale", "en_US", "-AppleLanguages", "(en)"] + extra)
        app.launch()
    }

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    private func waitUntil(_ what: @autoclosure () -> String, timeout: TimeInterval = 10, _ check: @escaping () -> Bool) {
        let e = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in check() }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [e], timeout: timeout), .completed, what())
    }

    private func shot(_ name: String) {
        let image = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: image)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] else { return }
        let url = URL(filePath: dir, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let device = PhoneRun.isPhone ? "iphone" : "ipad"
        try? image.pngRepresentation.write(to: url.appending(path: "\(device)-\(name).png"))
    }

    /// The screenshot drawn upright (landscape screenshots come portrait, turned).
    private func upright(_ image: UIImage) -> CGImage? {
        guard let cg = image.cgImage else { return nil }
        guard app.frame.width > app.frame.height, cg.width < cg.height else { return cg }
        for o in [UIImage.Orientation.left, .right] {
            let turned = UIImage(cgImage: cg, scale: 1, orientation: o)
            let f = UIGraphicsImageRendererFormat()
            f.scale = 1
            let drawn = UIGraphicsImageRenderer(size: turned.size, format: f).image { _ in
                turned.draw(in: CGRect(origin: .zero, size: turned.size))
            }
            if let c = drawn.cgImage, lineHeight(of: "check", in: c) != nil { return c }
        }
        return cg
    }

    /// The width in pixels of `word` in the recognised line that contains it, nil when it is not on screen. A word's
    /// width grows with the font size; a line's box height is too coarse to measure by (Vision pads it).
    private func lineHeight(of word: String, in image: CGImage) -> CGFloat? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: image).perform([request])
        for o in request.results ?? [] {
            guard let c = o.topCandidates(1).first, let r = c.string.range(of: word),
                  let box = try? c.boundingBox(for: r) else { continue }
            return box.boundingBox.width * CGFloat(image.width)
        }
        return nil
    }

    private func bodyLineHeight() -> CGFloat? {
        upright(XCUIScreen.main.screenshot().image).flatMap { lineHeight(of: "measure", in: $0) }
    }

    /// Opens Size.md in Live Preview.
    private func openNote() {
        // A later launch reopens the note it closed with.
        let text = element("mdnote.text")
        if !text.waitForExistence(timeout: 8) {
            let tile = element("notebook.Size")
            XCTAssertTrue(PhoneRun.reveal(tile, in: app), "no Size tile in the library")
            tile.tap()
        }
        XCTAssertTrue(text.waitForExistence(timeout: 20), "the note did not open")
        let mode = element("mdnote.mode")
        XCTAssertTrue(mode.waitForExistence(timeout: 10), "no mode button")
        if (mode.value as? String) == "On" { mode.tap() }
        waitUntil("the note did not go to Live Preview") { (mode.value as? String) == "Off" }
        RunLoop.current.run(until: Date().addingTimeInterval(1))
    }

    /// Every tool row button is on screen and tappable, and none overlaps another.
    private func assertBarsWhole(_ size: String) {
        let ids = ["mdnote.textSize", "mdnote.panelButton", "mdnote.mode", "mdnote.share"]
        var frames: [CGRect] = []
        for id in ids {
            let b = element(id)
            XCTAssertTrue(b.waitForExistence(timeout: 5), "\(id) missing at \(size)")
            XCTAssertTrue(b.isHittable, "\(id) not tappable at \(size)")
            XCTAssertTrue(app.frame.contains(b.frame), "\(id) off screen at \(size): \(b.frame)")
            for f in frames { XCTAssertFalse(f.insetBy(dx: 1, dy: 1).intersects(b.frame), "\(id) overlaps a button at \(size)") }
            frames.append(b.frame)
        }
    }

    /// The system's default size: the Text Size button steps the text up and back, laid out (Vision reads a taller
    /// line), the menu says the size.
    func testTextSizeButtonStepsTheNote() {
        launch(category: "UICTContentSizeCategoryL")
        openNote()
        assertBarsWhole("default")
        guard let base = bodyLineHeight() else { return XCTFail("the body line is not readable at the default size") }
        shot("md-size-default")

        let button = element("mdnote.textSize")
        button.tap()
        let larger = element("mdnote.textSize.larger")
        XCTAssertTrue(larger.waitForExistence(timeout: 5), "the Text Size menu did not open")
        XCTAssertTrue(element("mdnote.textSize.actual").label.contains("100"), "the menu does not say 100%")
        shot("md-size-menu")
        larger.tap()
        // The menu stays open; the second step from the same menu.
        waitUntil("the menu did not show 110% after one step") { self.element("mdnote.textSize.actual").label.contains("110") }
        element("mdnote.textSize.larger").tap()
        waitUntil("the menu did not show 120% after two steps") { self.element("mdnote.textSize.actual").label.contains("120") }
        // Close the menu with a tap on the note's empty lower part.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.92)).tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        if element("mdnote.textSize.larger").exists { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.92)).tap() }
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        guard let big = bodyLineHeight() else { return XCTFail("the body line is not readable at 120%") }
        shot("md-size-120")
        let ratio = big / base
        XCTAssertTrue((1.1...1.3).contains(ratio), "the body line grew \(ratio)x, not about 1.2x (\(base) to \(big) px)")

        // Back to the default from the menu's middle item.
        button.tap()
        let actual = element("mdnote.textSize.actual")
        XCTAssertTrue(actual.waitForExistence(timeout: 5))
        actual.tap()
        waitUntil("Actual Size did not go back to 100%") { self.element("mdnote.textSize.actual").label.contains("100") }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.92)).tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        if let back = bodyLineHeight() {
            XCTAssertEqual(back, base, accuracy: base * 0.1, "the text did not go back to its default size")
        }
    }

    /// The system text size alone (no level): at xxxLarge and AX5 the note's text is larger than at the default, and
    /// the bars keep every button.
    func testFollowsSystemTextSize() {
        var heights: [String: CGFloat] = [:]
        for (name, category) in [("default", "UICTContentSizeCategoryL"), ("xxxLarge", "UICTContentSizeCategoryXXXL"),
                                 ("ax5", "UICTContentSizeCategoryAccessibilityXXXL")] {
            launch(category: category)
            openNote()
            assertBarsWhole(name)
            heights[name] = bodyLineHeight()
            shot("md-system-\(name)")
            // The keyboard up: the phone's typing row and the tab row keep their buttons.
            element("mdnote.text").tap()
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))
            shot("md-system-\(name)-typing")
            app.terminate()
        }
        guard let d = heights["default"], let x = heights["xxxLarge"] else {
            return XCTFail("the body line was not readable: \(heights)")
        }
        // Dynamic Type body: 17 pt, 23 pt at xxxLarge (1.35x), 53 pt at AX5 (3.1x).
        XCTAssertTrue((1.2...1.5).contains(x / d), "xxxLarge grew \(x / d)x, not about 1.35x")
        if let a = heights["ax5"] { XCTAssertGreaterThan(a / d, 2.4, "AX5 grew only \(a / d)x") }
    }

    /// Settings > Editor > Text Size: the stepper shows the level and a step changes it.
    func testSettingsRow() {
        launch(category: "UICTContentSizeCategoryL", ["-NibSceneSteps", "wait:4;present:settings-editor"])
        let list = app.collectionViews["settings.editor.list"]
        XCTAssertTrue(list.waitForExistence(timeout: 15), "Settings > Editor did not open")
        let row = element("settings.textSize.markdown")
        // A phone's swipe can carry the list past the row: back up in short drags until it shows.
        for _ in 0 ..< 8 where !(row.exists && list.frame.contains(CGPoint(x: row.frame.midX, y: row.frame.midY))) { list.swipeUp(velocity: .slow) }
        for _ in 0 ..< 12 where !(row.exists && list.frame.contains(CGPoint(x: row.frame.midX, y: row.frame.midY))) {
            let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 120)), withVelocity: .slow,
                        thenHoldForDuration: 0.2)
        }
        shot("md-settings")
        XCTAssertTrue(row.exists && list.frame.contains(CGPoint(x: row.frame.midX, y: row.frame.midY)), "no Markdown Notes text size row")
        XCTAssertTrue((row.value as? String ?? "").contains("100"), "the row does not say 100%: \(String(describing: row.value))")
        let increment = row.buttons.element(boundBy: 1)
        XCTAssertTrue(increment.exists, "no stepper")
        increment.tap()
        waitUntil("the stepper did not go to 110%") { (row.value as? String ?? "").contains("110") }
        shot("md-settings-110")
        // The largest text: a capture of the row for the title-wrap check.
        app.terminate()
        launch(category: "UICTContentSizeCategoryAccessibilityXXXL", ["-NibSceneSteps", "wait:4;present:settings-editor"])
        let list5 = app.collectionViews["settings.editor.list"], row5 = element("settings.textSize.markdown")
        XCTAssertTrue(list5.waitForExistence(timeout: 15), "Settings > Editor did not open at AX5")
        for _ in 0 ..< 16 where !(row5.exists && list5.frame.contains(CGPoint(x: row5.frame.midX, y: row5.frame.midY))) {
            list5.swipeUp(velocity: .slow)
        }
        shot("md-settings-ax5")
    }
}
