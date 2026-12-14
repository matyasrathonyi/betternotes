import XCTest

/// Pictures into a Markdown note by touch (MarkdownAttachments.swift): the note's Insert button scans two sheets
/// (`-NibFakeScan 2`, the simulator has no camera), which land in the vault as `Scan <time>.jpg` and `Scan <time> 1.jpg`
/// with Obsidian's embeds, a blank line between them; then a picture pasted with Command-V lands as
/// `Pasted image <time>.png`. The pictures are drawn once the caret leaves them; the files are never changed after.
/// Runs on the iPad (`test 11`) and the iPhone (`test phone`).
@MainActor
final class MarkdownAttachUITests: XCTestCase {
    var app: XCUIApplication!
    var root: URL!

    override func setUp() async throws {
        continueAfterFailure = false
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        root = URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
            .appending(path: "mdattach-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    override func tearDown() async throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private var documents: URL { root.appending(path: "Documents", directoryHint: .isDirectory) }

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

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

    private func files(_ prefix: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: documents.path)) ?? []).filter { $0.hasPrefix(prefix) }.sorted()
    }

    func testScanAndPastePicturesIntoANote() throws {
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try Data("# Pictures\n\n".utf8).write(to: documents.appending(path: "Pictures.md"))
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", root.path, "-libraryViewMode", "grid", "-librarySort", "modified",
                               "-NibAnyInput", "-NibAppearance", "light", "-NibCoaches", "off", "-NibFakeScan", "2",
                               "-AppleLocale", "en_US", "-AppleLanguages", "(en)"]
        app.launch()
        let tile = element("notebook.Pictures")
        XCTAssertTrue(tile.waitForExistence(timeout: 30), "the library did not show the note")
        tile.tap()
        let text = element("mdnote.text")
        XCTAssertTrue(text.waitForExistence(timeout: 20), "the note did not open")
        waitUntil("the note did not load") { (text.value as? String) == "# Pictures\n\n" }
        // The caret at the end: a tap below the text.
        text.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)).tap()

        // Insert > Scan Document: two sheets.
        let insert = element("mdnote.insert")
        XCTAssertTrue(insert.waitForExistence(timeout: 10), "no Insert button")
        insert.tap()
        let scan = app.buttons["Scan Document"]
        XCTAssertTrue(scan.waitForExistence(timeout: 5), "no Scan Document in the Insert menu")
        scan.tap()
        waitUntil("the scanned sheets did not land in the vault", timeout: 15) { self.files("Scan ").count == 2 }
        // `Scan <time>.jpg` first, then `Scan <time> 1.jpg` (a plain sort puts " 1" before ".").
        let scans = files("Scan ").sorted { $0.count < $1.count }
        XCTAssertTrue(scans[0].hasSuffix(".jpg") && scans[1].hasSuffix(" 1.jpg"), "\(scans)")
        let expected = "# Pictures\n\n![[\(scans[0])]]\n\n![[\(scans[1])]]"
        waitUntil("the embeds were not written: \(String(describing: text.value))", timeout: 10) {
            (text.value as? String) == expected
        }
        let scanBytes = try scans.map { try Data(contentsOf: documents.appending(path: $0)) }

        // Command-V with a picture on the clipboard (no text): `Pasted image <time>.png` after the scans.
        let png = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 80), format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }())
            .pngData { ctx in UIColor.systemTeal.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 120, height: 80)) }
        UIPasteboard.general.setData(png, forPasteboardType: "public.png")
        text.typeKey("v", modifierFlags: .command)
        waitUntil("the pasted picture did not land in the vault", timeout: 15) { self.files("Pasted image ").count == 1 }
        let pasted = files("Pasted image ")[0]
        XCTAssertTrue(pasted.hasSuffix(".png"), pasted)
        XCTAssertEqual(try Data(contentsOf: documents.appending(path: pasted)), png, "the pasted bytes were changed")
        waitUntil("the paste's embed was not written: \(String(describing: text.value))", timeout: 10) {
            (text.value as? String) == expected + "![[\(pasted)]]"
        }

        // The caret away (on the heading): the pictures are drawn, and the files are as stored.
        text.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.02)).tap()
        sleep(2)
        shot("md-attach-01-drawn")
        XCTAssertEqual(try scans.map { try Data(contentsOf: documents.appending(path: $0)) }, scanBytes)
        // Saved: the file on disk holds the embeds.
        waitUntil("the note was not saved", timeout: 15) {
            (try? String(contentsOf: self.documents.appending(path: "Pictures.md"), encoding: .utf8)) == expected + "![[\(pasted)]]"
        }
    }
}
