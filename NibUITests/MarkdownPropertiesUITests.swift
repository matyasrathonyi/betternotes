import Vision
import XCTest

/// Frontmatter as the Properties block: typed rows in Live Preview, each edit written to the file as a change of its
/// own value only (checked in the bytes), the raw YAML in Source mode, and `---` typed on a new note's first line
/// opening a new property (fixture `fm.type.open`). Runs on the iPad (`test 11`) and the iPhone (`test phone`).
@MainActor
final class MarkdownPropertiesUITests: XCTestCase {
    var app: XCUIApplication!
    var root: URL!

    override func setUp() async throws {
        continueAfterFailure = false
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        root = URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
            .appending(path: "mdprops-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    override func tearDown() async throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private var documents: URL { root.appending(path: "Documents", directoryHint: .isDirectory) }

    private func launch() {
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", root.path, "-NibMarkdownAutoNameOff", "YES", "-libraryViewMode", "grid", "-librarySort", "modified",
                               "-NibAnyInput", "-NibAppearance", "light", "-NibCoaches", "off",
                               "-AppleLocale", "en_US", "-AppleLanguages", "(en)"]
        app.launch()
    }

    private func bytes(_ name: String) -> String? {
        (try? Data(contentsOf: documents.appending(path: name))).map { String(decoding: $0, as: UTF8.self) }
    }

    private func waitUntil(_ what: @autoclosure () -> String, timeout: TimeInterval = 10, _ check: @escaping () -> Bool) {
        let e = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in check() }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [e], timeout: timeout), .completed, what())
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] else { return }
        let url = URL(filePath: dir, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: url.appending(path: "\(name).png"))
    }

    /// The words on the screen (Vision, accurate).
    nonisolated static func screenText(_ image: UIImage) -> String {
        guard let cg = image.cgImage else { return "" }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: cg).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    /// The words on the screen. In landscape the screenshot stays portrait, turned; it is read both ways round.
    func seen() -> String {
        let image = XCUIScreen.main.screenshot().image
        guard image.size.width < image.size.height, app.frame.width > app.frame.height, let cg = image.cgImage else {
            return Self.screenText(image)
        }
        return [UIImage.Orientation.left, .right].map {
            Self.screenText(UIImage(cgImage: cg, scale: image.scale, orientation: $0).normalized())
        }.joined(separator: "\n")
    }

    /// The note in Live Preview: the window scene keeps the last mode chosen across launches, and a run that ends in
    /// Source mode (or is killed there) leaves it for the next.
    private func livePreview() {
        let mode = app.element("mdnote.mode")
        XCTAssertTrue(mode.waitForExistence(timeout: 10), "no mode button")
        if (mode.value as? String) == "On" { mode.tap() }
        waitUntil("the note did not go to Live Preview") { (mode.value as? String) == "Off" }
    }

    func testPropertiesEditOnlyTheirValue() throws {
        let source = "---\ntitle: Old title # kept\ntags:\n  - sample\ndone: false\n---\nBody text.\n"
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try Data(source.utf8).write(to: documents.appending(path: "Props.md"))
        launch()
        let tile = app.element("notebook.Props")
        XCTAssertTrue(tile.waitForExistence(timeout: 30), "the library did not show Props")
        tile.tap()
        let text = app.element("mdnote.text")
        XCTAssertTrue(text.waitForExistence(timeout: 20), "the note did not open")
        waitUntil("Props did not load") { (text.value as? String) == source }
        livePreview()
        let block = app.element("mdnote.properties")
        XCTAssertTrue(block.waitForExistence(timeout: 5), "no Properties block in Live Preview")
        let title = app.element("mdnote.property.title.value")
        XCTAssertTrue(title.waitForExistence(timeout: 20), "no title row")
        XCTAssertEqual(title.value as? String, "Old title")
        shot("md-props-01-block")

        // The box: one word changes.
        app.element("mdnote.property.done.value").tap()
        var want = source.replacingOccurrences(of: "done: false", with: "done: true")
        waitUntil("the box was not written; file holds \(bytes("Props.md")?.debugDescription ?? "nothing")") { self.bytes("Props.md") == want }

        // The title: only the value changes; its comment stays.
        title.tap()
        let old = (title.value as? String) ?? ""
        title.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count + 2) + "New title\n")
        want = want.replacingOccurrences(of: "title: Old title", with: "title: New title")
        waitUntil("the title was not written; file holds \(bytes("Props.md")?.debugDescription ?? "nothing")") { self.bytes("Props.md") == want }

        // A tag: a new item line like the one above it.
        // Return took the caret to the body. With the on-screen keyboard the formatting row covers the text's
        // bottom, so the caret's scroll can put the block's first rows under the tool row: scrolled back, as a person would.
        let tags = app.element("mdnote.property.tags.value")
        let inView = { tags.isHittable && tags.frame.minY >= text.frame.minY }
        for _ in 0..<4 where !inView() { text.swipeDown(velocity: .slow) }
        XCTAssertTrue(inView(), "the tags row is out of view: \(tags.frame), text \(text.frame)")
        tags.tap()
        tags.typeText("demo\n")
        want = want.replacingOccurrences(of: "  - sample\n", with: "  - sample\n  - demo\n")
        waitUntil("the tag was not written; file holds \(bytes("Props.md")?.debugDescription ?? "nothing")") { self.bytes("Props.md") == want }

        // A new property, named by typing: `status:` before the closing line.
        app.element("mdnote.properties.add").tap()
        let key = app.element("mdnote.properties.newkey")
        XCTAssertTrue(key.waitForExistence(timeout: 5), "Add property shows no name field")
        key.typeText("status\n")
        want = want.replacingOccurrences(of: "done: true\n", with: "done: true\nstatus:\n")
        waitUntil("the new property was not written; file holds \(bytes("Props.md")?.debugDescription ?? "nothing")") { self.bytes("Props.md") == want }
        shot("md-props-02-edited")

        // Source mode: the raw YAML, no block.
        let mode = app.element("mdnote.mode")
        mode.tap()
        waitUntil("the mode button did not switch to Source") { (mode.value as? String) == "On" }
        // What the screen shows: the YAML as written, no block.
        waitUntil("Source mode does not show the raw YAML", timeout: 10) {
            let seen = self.seen()
            return seen.contains("status:") && !seen.contains("Add property")
        }
        shot("md-props-03-source")
        mode.tap()
        waitUntil("the block did not come back", timeout: 10) {
            self.seen().contains("Add property")
        }
        XCTAssertEqual(bytes("Props.md"), want, "switching modes changed the file")
    }

    /// Below the block, the hidden YAML is out of reach: Backspace at the text's start changes nothing, and text typed
    /// after a closing `---` that ends the file goes on a new line (the re-check review's crash case).
    func testTypingBelowTheBlock() throws {
        let source = "---\na: b\n---"
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try Data(source.utf8).write(to: documents.appending(path: "Edge.md"))
        launch()
        let tile = app.element("notebook.Edge")
        XCTAssertTrue(tile.waitForExistence(timeout: 30), "the library did not show Edge")
        tile.tap()
        let text = app.element("mdnote.text")
        XCTAssertTrue(text.waitForExistence(timeout: 20), "the note did not open")
        waitUntil("Edge did not load") { (text.value as? String) == source }
        livePreview()
        let row = app.element("mdnote.property.a.value").waitForExistence(timeout: 20)
        shot("md-props-06-edge")
        XCTAssertTrue(row, "no row for a")
        // Below the block: the text's start, which is the file's end.
        text.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)).tap()
        text.typeText(XCUIKeyboardKey.delete.rawValue)
        text.typeText("x")
        waitUntil("typing below the block wrote \(bytes("Edge.md")?.debugDescription ?? "nothing")") { self.bytes("Edge.md") == "---\na: b\n---\nx" }
        text.typeText(XCUIKeyboardKey.delete.rawValue + XCUIKeyboardKey.delete.rawValue)
        waitUntil("Backspace reached the YAML: \(bytes("Edge.md")?.debugDescription ?? "nothing")") { self.bytes("Edge.md") == "---\na: b\n---\n" }
        XCTAssertTrue(app.element("mdnote.property.a.value").exists, "the block went")
    }

    /// `---` on a new note's first line completes the frontmatter and opens a new property's name; Return takes the
    /// first suggestion. The expected bytes are the fixture's (`fm.type.open`, Live Preview).
    func testDashesOpenProperties() {
        launch()
        let new = app.element("library.new")
        XCTAssertTrue(new.waitForExistence(timeout: 30), "the library did not appear")
        new.tap()
        app.element("library.new.markdownNote").tap()
        let text = app.element("mdnote.text")
        XCTAssertTrue(text.waitForExistence(timeout: 20), "the note did not open")
        livePreview()
        text.tap()
        app.typeText("---")
        let key = app.element("mdnote.properties.newkey")
        XCTAssertTrue(key.waitForExistence(timeout: 5), "typing --- did not open a new property")
        shot("md-props-04-dashes")
        key.typeText("\n")
        waitUntil("Return did not take the first suggestion; file holds \(bytes("Untitled.md")?.debugDescription ?? "nothing")") {
            self.bytes("Untitled.md") == "---\naliases:\n---\n"
        }
        XCTAssertTrue(app.element("mdnote.property.aliases.value").waitForExistence(timeout: 5), "no aliases row")
        shot("md-props-05-aliases")
    }
}

private extension UIImage {
    /// Drawn upright, so Vision reads it.
    func normalized() -> UIImage {
        UIGraphicsImageRenderer(size: size, format: { let f = UIGraphicsImageRendererFormat(); f.scale = scale; return f }()).image { _ in
            draw(in: CGRect(origin: .zero, size: size))
        }
    }
}
