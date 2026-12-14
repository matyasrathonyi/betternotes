import Vision
import XCTest

/// Text size in Documents: pageless text follows the system text size and a
/// level on top, set from the tool row's Text Size button (the iPad) or More > Text Size (the iPhone). Display only:
/// the line heights are read from the screenshot with Vision, so the text is laid out larger, not scaled as a picture.
/// Captures go to `NIB_SHOT_DIR` when set. Runs on the iPad (`test 11`) and the iPhone (`test phone`).
@MainActor
final class DocumentTextSizeUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = PhoneRun.orientation
    }

    private func open(category: String) {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "light", "-NibCoaches", "off",
                                "-NibNewTextDoc", "Formatting sample", "-NibTextSample", "formatting",
                                "-NibTextPageView", "NO", "-UIPreferredContentSizeCategoryName", category,
                                "-AppleLocale", "en_US", "-AppleLanguages", "(en)"]
        app.launchArguments = PhoneRun.arguments(app.launchArguments)
        app.launch()
        XCTAssertTrue(app.element("textdoc.text").waitForExistence(timeout: 30), "the document did not open")
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
    }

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
        try? image.pngRepresentation.write(to: url.appending(path: "\(PhoneRun.isPhone ? "iphone" : "ipad")-\(name).png"))
    }

    /// The screenshot upright (landscape screenshots come portrait, turned): the turn in which Vision reads the title.
    private func upright() -> CGImage? {
        guard let cg = XCUIScreen.main.screenshot().image.cgImage else { return nil }
        guard app.frame.width > app.frame.height, cg.width < cg.height else { return cg }
        for o in [UIImage.Orientation.left, .right] {
            let turned = UIImage(cgImage: cg, scale: 1, orientation: o)
            let f = UIGraphicsImageRendererFormat()
            f.scale = 1
            let drawn = UIGraphicsImageRenderer(size: turned.size, format: f).image { _ in turned.draw(in: CGRect(origin: .zero, size: turned.size)) }
            if let c = drawn.cgImage, lineHeight(of: "Alignment", in: c) != nil { return c }
        }
        return cg
    }

    private func lineHeight(of words: String, in image: CGImage) -> CGFloat? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: image).perform([request])
        // A word's width grows with the font size; a line's box height is too coarse to measure by.
        for o in request.results ?? [] {
            guard let c = o.topCandidates(1).first, let r = c.string.range(of: words),
                  let box = try? c.boundingBox(for: r) else { continue }
            return box.boundingBox.width * CGFloat(image.width)
        }
        return nil
    }

    private func headingHeight() -> CGFloat? { upright().flatMap { lineHeight(of: "Alignment", in: $0) } }

    /// Opens the Text Size menu: the tool row's button on the iPad, More > Text Size on the iPhone.
    private func openMenu() {
        if PhoneRun.isPhone {
            if !app.element("textdoc.more.textSize").exists {
                app.element("more").tap()
            }
            let row = app.element("textdoc.more.textSize")
            XCTAssertTrue(row.waitForExistence(timeout: 5), "More has no Text Size")
            row.tap()
        } else {
            let button = app.element("textdoc.textSize")
            XCTAssertTrue(button.waitForExistence(timeout: 5), "no Text Size button")
            button.tap()
        }
        XCTAssertTrue(app.element("textdoc.textSize.larger").waitForExistence(timeout: 5), "the Text Size menu did not open")
    }

    private func closeMenus() {
        func isOpen() -> Bool { app.element("textdoc.textSize.larger").exists || app.element("textdoc.more.textSize").exists }
        // One layer at a time: the menu with a tap outside it, then the iPhone's More panel with its own button. A tap
        // outside a popover closes it and still reaches the text under it (UIKit, see PopoverToggle), which brings the
        // keyboard up over the heading.
        for _ in 0..<3 where isOpen() {
            if app.element("textdoc.textSize.larger").exists {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)).tap()
            } else {
                app.element("more").tap()
            }
            let gone = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !isOpen() }, object: nil)
            _ = XCTWaiter().wait(for: [gone], timeout: 2)
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
    }

    /// The tool row keeps every button tappable and apart.
    private func assertBarsWhole(_ size: String) {
        var ids = ["share", "more", "nexus-text", "nexus-table"]
        if !PhoneRun.isPhone { ids.insert("textdoc.textSize", at: 0) }
        var frames: [CGRect] = []
        for id in ids {
            let b = app.element(id)
            XCTAssertTrue(b.waitForExistence(timeout: 5), "\(id) missing at \(size)")
            XCTAssertTrue(b.isHittable, "\(id) not tappable at \(size)")
            for f in frames { XCTAssertFalse(f.insetBy(dx: 1, dy: 1).intersects(b.frame), "\(id) overlaps a button at \(size)") }
            frames.append(b.frame)
        }
    }

    func testTextSizeStepsPagelessText() {
        open(category: "UICTContentSizeCategoryL")
        assertBarsWhole("default")
        guard let base = headingHeight() else { return XCTFail("the heading is not readable at the default size") }
        shot("doc-size-default")
        openMenu()
        XCTAssertTrue(app.element("textdoc.textSize.actual").label.contains("100"), "the menu does not say 100%")
        shot("doc-size-menu")
        app.element("textdoc.textSize.larger").tap()
        waitUntil("no 110% after one step") { self.app.element("textdoc.textSize.actual").label.contains("110") }
        app.element("textdoc.textSize.larger").tap()
        waitUntil("no 120% after two steps") { self.app.element("textdoc.textSize.actual").label.contains("120") }
        closeMenus()
        guard let big = headingHeight() else { return XCTFail("the heading is not readable at 120%") }
        shot("doc-size-120")
        XCTAssertTrue((1.1...1.3).contains(big / base), "the heading grew \(big / base)x, not about 1.2x (\(base) to \(big) px)")
        openMenu()
        shot("doc-size-menu-120")
        app.element("textdoc.textSize.actual").tap()
        waitUntil("Actual Size did not go back to 100%") { self.app.element("textdoc.textSize.actual").label.contains("100") }
        closeMenus()
        if let back = headingHeight() { XCTAssertEqual(back, base, accuracy: base * 0.1, "the text did not go back") }
    }

    func testFollowsSystemTextSize() {
        var heights: [String: CGFloat] = [:]
        for (name, category) in [("default", "UICTContentSizeCategoryL"), ("xxxLarge", "UICTContentSizeCategoryXXXL"),
                                 ("ax5", "UICTContentSizeCategoryAccessibilityXXXL")] {
            open(category: category)
            assertBarsWhole(name)
            // A body word: titles and headings shrink to fit their widest word at the largest sizes.
            heights[name] = upright().flatMap { lineHeight(of: "Left:", in: $0) }
            shot("doc-system-\(name)")
            app.terminate()
        }
        guard let d = heights["default"], let x = heights["xxxLarge"] else { return XCTFail("body word not readable: \(heights)") }
        XCTAssertTrue((1.2...1.5).contains(x / d), "xxxLarge grew \(x / d)x, not about 1.35x")
        if let a = heights["ax5"] { XCTAssertGreaterThan(a / d, 2.4, "AX5 grew only \(a / d)x") }
    }

    /// At the largest system text size the title ("Formatting sample") and the heading under it ("Alignment") wrap
    /// between their words: each shrinks until its widest word fits the column, the way iOS shrinks a title (the old
    /// fault: "Forma" / "tting" and "Alignm" / "ent" on the iPhone).
    /// Read with Vision from the capture.
    func testTitleWrapsBetweenWordsAtLargestSize() {
        open(category: "UICTContentSizeCategoryAccessibilityXXXL")
        shot("doc-title-ax5")
        guard let image = upright() else { return XCTFail("no screenshot") }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: image).perform([request])
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        XCTAssertTrue(lines.contains { $0.contains("Formatting") }, "the title's first word is not whole on a line: \(lines)")
        XCTAssertTrue(lines.contains { $0.contains("Alignment") }, "the heading's word is not whole on a line: \(lines)")
        XCTAssertFalse(lines.contains { ["Forma", "Alignm", "sampl"].contains($0.trimmingCharacters(in: .whitespaces)) || $0.hasPrefix("tting") },
                       "a title or heading breaks inside a word: \(lines)")
    }
}
