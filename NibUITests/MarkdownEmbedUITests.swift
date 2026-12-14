import Vision
import XCTest

/// Note embeds in Live Preview: `![[Second note#Details]]` draws that heading and its text in
/// place, read only; the drawing follows the target when its file changes; a missing note says so. The text drawn is
/// read back from the screenshot with Vision's text recognition. Nothing in the host note is written.
/// Runs on the iPad (`test 11`) and the iPhone (`test phone`).
@MainActor
final class MarkdownEmbedUITests: XCTestCase {
    var app: XCUIApplication!
    var root: URL!

    override func setUp() async throws {
        continueAfterFailure = false
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        root = URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
            .appending(path: "mdembed-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    override func tearDown() async throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private var documents: URL { root.appending(path: "Documents", directoryHint: .isDirectory) }

    private func launch() {
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", root.path, "-libraryViewMode", "grid", "-librarySort", "modified",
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

    private func screenShows(_ s: String) -> Bool { Self.screenText(upright(XCUIScreen.main.screenshot().image)).contains(s) }

    /// In landscape the screenshot stays portrait, turned: drawn upright (the turn that makes the note's title readable).
    func upright(_ image: UIImage) -> UIImage {
        guard app.frame.width > app.frame.height, image.size.width < image.size.height, let cg = image.cgImage else { return image }
        for o in [UIImage.Orientation.left, .right] {
            let turned = UIImage(cgImage: cg, scale: 1, orientation: o)
            let drawn = UIGraphicsImageRenderer(size: turned.size, format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }())
                .image { _ in turned.draw(in: CGRect(origin: .zero, size: turned.size)) }
            if Self.screenText(drawn).contains("Host") { return drawn }
        }
        return image
    }

    /// The note in Live Preview: the window scene keeps the last mode chosen across launches, and a run that ends in
    /// Source mode (or is killed there) leaves it for the next.
    private func livePreview() {
        let mode = app.element("mdnote.mode")
        XCTAssertTrue(mode.waitForExistence(timeout: 10), "no mode button")
        if (mode.value as? String) == "On" { mode.tap() }
        waitUntil("the note did not go to Live Preview") { (mode.value as? String) == "Off" }
    }

    func testNoteEmbedDrawnAndFollowsItsTarget() throws {
        let host = "# Host\n\n![[Second note#Details]]\n\n![[Nowhere]]\n\nAfter the embeds.\n"
        let second = "# Second\n\nIntro, not embedded.\n\n# Details\nA detail paragraph that the first note embeds.\n\n# Other\nNot embedded either.\n"
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try Data(host.utf8).write(to: documents.appending(path: "Host.md"))
        try Data(second.utf8).write(to: documents.appending(path: "Second note.md"))
        launch()
        let tile = app.element("notebook.Host")
        XCTAssertTrue(tile.waitForExistence(timeout: 30), "the library did not show Host")
        tile.tap()
        let text = app.element("mdnote.text")
        XCTAssertTrue(text.waitForExistence(timeout: 20), "the note did not open")
        waitUntil("Host did not load") { (text.value as? String) == host }
        livePreview()
        waitUntil("the embedded section was not drawn", timeout: 15) { self.screenShows("A detail paragraph") }
        let seen = Self.screenText(upright(XCUIScreen.main.screenshot().image))
        XCTAssertFalse(seen.contains("Intro, not embedded"), "text above the heading was drawn")
        XCTAssertFalse(seen.contains("Not embedded either"), "text under the next heading was drawn")
        XCTAssertFalse(seen.contains("![["), "embed syntax shows with the caret away")
        XCTAssertTrue(seen.contains("is not created yet"), "the missing note's embed says nothing")
        shot("md-embed-01-drawn")

        // The target changes on disk (as another app writes it): the drawing follows.
        let changed = second.replacingOccurrences(of: "A detail paragraph", with: "A changed paragraph")
        try Data(changed.utf8).write(to: documents.appending(path: "Second note.md"))
        waitUntil("the embed did not follow its changed target", timeout: 20) { self.screenShows("A changed paragraph") }
        shot("md-embed-02-followed")
        XCTAssertEqual(bytes("Host.md"), host, "looking at embeds changed the host note")

        // The open icon at the embed's top right opens the target (at its heading). Phone only: in landscape the
        // screenshot is turned and Vision's positions were not reliable enough to aim a tap with.
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        let image = upright(XCUIScreen.main.screenshot().image)
        var heading = try XCTUnwrap(Self.box(of: "Details", in: image), "no embedded heading on the screen")
        let f = text.frame
        // The screenshot is in pixels: back to points.
        let px = max(1, max(image.size.width, image.size.height) / max(app.frame.width, app.frame.height))
        heading = CGRect(x: heading.minX / px, y: heading.minY / px, width: heading.width / px, height: heading.height / px)
        let side: CGFloat = UIDevice.current.userInterfaceIdiom == .phone ? 16 : (f.width > 760 ? (f.width - 720) / 2 : 24)
        // The icon sits 30 pt in from the column's right edge, level with the embed's first line.
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: f.maxX - side - 20, dy: heading.minY - 2)).tap()
        XCTContext.runActivity(named: "icon tap at \(f.maxX - side - 20), \(heading.minY - 2); heading \(heading); text frame \(f)") { _ in }
        shot("md-embed-03-after-icon-tap")
        waitUntil("the open icon did not open the embedded note", timeout: 10) {
            (text.value as? String)?.hasPrefix("# Second") == true
        }
        shot("md-embed-03-opened")
    }

    /// Where `word` is drawn, in screen points (top-left origin).
    nonisolated static func box(of word: String, in image: UIImage) -> CGRect? {
        guard let cg = image.cgImage else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: cg).perform([request])
        guard let hit = (request.results ?? []).first(where: { $0.topCandidates(1).first?.string == word }) else { return nil }
        let b = hit.boundingBox
        let w = image.size.width, h = image.size.height
        return CGRect(x: b.minX * w, y: (1 - b.maxY) * h, width: b.width * w, height: b.height * h)
    }
}
