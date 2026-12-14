import XCTest

/// Pictures into a Document (TextDocAttachments.swift). Before, a picture pasted with Command-V went in as a plain text
/// attachment that the save dropped. Now a pasted picture and a scanned sheet (`-NibFakeScan 1`, the simulator has
/// no camera) are stored in the package's `assets/` with their own bytes, as `image` blocks in `text/document.json`,
/// and come back after the app is quit and opened again. Runs on the iPad (`test 11`) and the iPhone (`test phone`).
@MainActor
final class TextDocAttachUITests: XCTestCase {
    var app: XCUIApplication!
    var root: URL!

    override func setUp() async throws {
        continueAfterFailure = false
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        root = URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
            .appending(path: "docattach-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    override func tearDown() async throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    private func waitUntil(_ what: @autoclosure () -> String, timeout: TimeInterval = 10, _ check: @escaping () -> Bool) {
        let e = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in check() }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [e], timeout: timeout), .completed, what())
    }

    /// Whether `check` becomes true within `timeout`, without failing the test.
    private func settles(timeout: TimeInterval, _ check: @escaping () -> Bool) -> Bool {
        let e = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in check() }, object: nil)
        return XCTWaiter().wait(for: [e], timeout: timeout) == .completed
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

    /// The document's package in the test library.
    private var package: URL? {
        let docs = root.appending(path: "Documents", directoryHint: .isDirectory)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: docs.path)) ?? []
        return names.first { $0.hasSuffix(".nibnote") }.map { docs.appending(path: $0, directoryHint: .isDirectory) }
    }

    /// The `image` blocks' asset paths in the saved `text/document.json`.
    private func savedImages() -> [String] {
        guard let p = package, let data = try? Data(contentsOf: p.appending(path: "text/document.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let blocks = json["blocks"] as? [[String: Any]] else { return [] }
        return blocks.filter { $0["type"] as? String == "image" }.compactMap { $0["asset"] as? String }
    }

    private func launch(new: Bool) {
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", root.path, "-NibAnyInput", "-NibAppearance", "light", "-NibCoaches", "off",
                               "-NibFakeScan", "1", "-AppleLocale", "en_US", "-AppleLanguages", "(en)"]
            + (new ? ["-NibNewTextDoc", "Pictures", "-NibEmptyTextDoc"] : [])
        app.launch()
    }

    func testPastedAndScannedPicturesSurviveSaveAndReopen() throws {
        launch(new: true)
        let text = element("textdoc.text")
        XCTAssertTrue(text.waitForExistence(timeout: 20), "the document did not open")
        text.tap()
        text.typeText("Before the pictures")

        // Command-V with a picture on the clipboard.
        let png = UIGraphicsImageRenderer(size: CGSize(width: 160, height: 90), format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }())
            .pngData { ctx in UIColor.systemOrange.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 160, height: 90)) }
        UIPasteboard.general.setData(png, forPasteboardType: "public.png")
        text.typeKey("v", modifierFlags: .command)
        // After another test the simulator sometimes delivers no Command key at all (no press reached the text view):
        // then paste from the edit menu, as a person without a keyboard does.
        if !settles(timeout: 6, { self.savedImages().count == 1 }) {
            text.tap()
            let paste = app.menuItems["Paste"].firstMatch
            if paste.waitForExistence(timeout: 5) { paste.tap() }
        }
        waitUntil("the pasted picture was not saved as an image block", timeout: 20) { self.savedImages().count == 1 }
        let pasted = try XCTUnwrap(savedImages().first)
        XCTAssertTrue(pasted.hasPrefix("assets/") && pasted.hasSuffix(".png"), pasted)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(package).appending(path: pasted)), png, "the stored bytes were changed")

        // Undo takes the picture out as one step (the typing before it stays); Redo puts it back.
        text.typeKey("z", modifierFlags: .command)
        waitUntil("Undo did not take the picture out", timeout: 20) { self.savedImages().isEmpty }
        XCTAssertTrue((text.value as? String ?? "").contains("Before the pictures"), "Undo took the typing too")
        text.typeKey("z", modifierFlags: [.command, .shift])
        waitUntil("Redo did not put the picture back", timeout: 20) { self.savedImages() == [pasted] }

        // Image > Scan Document: one sheet.
        let image = element("nexus-image").exists ? element("nexus-image") : element("textdoc.phone.image")
        XCTAssertTrue(image.waitForExistence(timeout: 10), "no Image button")
        image.tap()
        let scan = app.buttons["Scan Document"]
        XCTAssertTrue(scan.waitForExistence(timeout: 5), "no Scan Document in the Image menu")
        scan.tap()
        waitUntil("the scanned sheet was not saved as an image block", timeout: 20) { self.savedImages().count == 2 }
        let saved = savedImages()
        XCTAssertTrue(saved[1].hasSuffix(".jpg"), "\(saved)")
        shot("doc-attach-01-pictures")

        // Quit and open again: the pictures are still there and drawn.
        app.terminate()
        launch(new: false)
        // The app opens the document it had open again (restored tabs); from the library otherwise.
        let tile = element("notebook.Pictures")
        waitUntil("neither the document nor the library came back", timeout: 30) { self.element("textdoc.text").exists || tile.exists }
        if !element("textdoc.text").exists { tile.tap() }
        XCTAssertTrue(element("textdoc.text").waitForExistence(timeout: 20), "the document did not open again")
        sleep(2)
        XCTAssertEqual(savedImages(), saved, "the reopened document lost or changed its pictures")
        shot("doc-attach-02-reopened")
    }
}
