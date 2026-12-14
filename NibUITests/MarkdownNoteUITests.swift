import XCTest

/// Markdown notes: New > Markdown Note makes a
/// `.md` file; typing is saved to its bytes; a change written by another app without file coordination (as Obsidian
/// or a text editor writes) shows in the open note; typing after it keeps both. The library lives in a fresh folder
/// under the test runner's temporary directory, which the simulator app can read, so the test checks the file itself.
/// Runs on the iPad and the iPhone.
@MainActor
final class MarkdownNoteUITests: XCTestCase {
    var app: XCUIApplication!
    var root: URL!

    override func setUp() async throws {
        continueAfterFailure = false
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        root = URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
            .appending(path: "mdnote-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    override func tearDown() async throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private var documents: URL { root.appending(path: "Documents", directoryHint: .isDirectory) }

    private func launch(_ extra: [String] = [], appearance: String = "light", autoName: Bool = false) {
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", root.path, "-NibMarkdownAutoNameOff", autoName ? "NO" : "YES", "-libraryViewMode", "grid", "-librarySort", "modified",
                               "-NibAnyInput", "-NibAppearance", appearance, "-NibCoaches", "off",
                               "-AppleLocale", "en_US", "-AppleLanguages", "(en)"] + extra
        app.launch()
    }

    private func bytes(_ name: String) -> String? {
        (try? Data(contentsOf: documents.appending(path: name))).map { String(decoding: $0, as: UTF8.self) }
    }

    private func waitUntil(_ what: String, timeout: TimeInterval = 10, _ check: @escaping () -> Bool) {
        let e = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in check() }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [e], timeout: timeout), .completed, what)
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

    /// A new note takes its name from its first line once the caret leaves it; the bytes stay as typed.
    func testNewNoteTakesItsNameFromTheFirstLine() throws {
        launch(autoName: true)
        let new = app.element("library.new")
        XCTAssertTrue(new.waitForExistence(timeout: 30), "the library did not appear")
        if UIDevice.current.userInterfaceIdiom == .phone { new.press(forDuration: 0.8) } else { new.tap() }
        let row = app.element("library.new.markdownNote")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "New has no Markdown Note")
        row.tap()
        XCTAssertTrue(app.element("mdnote.text").waitForExistence(timeout: 20), "the note did not open")
        waitUntil("Untitled.md was not created") { self.bytes("Untitled.md") == "" }
        app.typeText("# Groceries")
        // Still on the first line: the name waits.
        waitUntil("the first line was not saved") { self.bytes("Untitled.md") == "# Groceries" }
        sleep(3)
        XCTAssertEqual(bytes("Untitled.md"), "# Groceries", "the note was renamed while the caret was on its title line")
        app.typeText("\nmilk")
        waitUntil("the note did not take its first line's name", timeout: 15) {
            self.bytes("Groceries.md") == "# Groceries\nmilk" && self.bytes("Untitled.md") == nil
        }
        // Typing goes on in the renamed note.
        app.typeText(" and eggs")
        waitUntil("typing after the rename was not saved", timeout: 15) { self.bytes("Groceries.md") == "# Groceries\nmilk and eggs" }
        // The name holds over later saves (it once flipped to `Groceries 2` and back).
        app.typeText("\nbread")
        waitUntil("typing was not saved", timeout: 15) { self.bytes("Groceries.md") == "# Groceries\nmilk and eggs\nbread" }
        sleep(3)
        XCTAssertNil(bytes("Groceries 2.md"), "the note was renamed again")
        XCTAssertNil(bytes("Untitled.md"), "the note went back to Untitled")
        XCTAssertEqual(bytes("Groceries.md"), "# Groceries\nmilk and eggs\nbread")
        shot("mdnote-autoname")
    }

    func testCreateTypeSaveAndReloadOutsideChange() throws {
        launch()
        let new = app.element("library.new")
        XCTAssertTrue(new.waitForExistence(timeout: 30), "the library did not appear")
        new.tap()
        let row = app.element("library.new.markdownNote")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "New has no Markdown Note")
        row.tap()
        let text = app.element("mdnote.text")
        XCTAssertTrue(text.waitForExistence(timeout: 20), "the note did not open")
        waitUntil("Untitled.md was not created empty") { self.bytes("Untitled.md") == "" }

        let typed = "# Plan\nFirst **line**\n"
        app.typeText(typed)
        waitUntil("the typing was not saved; file holds \(bytes("Untitled.md")?.debugDescription ?? "nothing")") {
            self.bytes("Untitled.md") == typed
        }

        // Another app appends a line in place, without coordination.
        let handle = try FileHandle(forWritingTo: documents.appending(path: "Untitled.md"))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("From outside\n".utf8))
        try handle.close()
        waitUntil("the outside change did not show") { (text.value as? String) == typed + "From outside\n" }

        // Typing after it keeps both: the caret followed to the end.
        app.typeText("More")
        waitUntil("the merged text was not saved; file holds \(bytes("Untitled.md")?.debugDescription ?? "nothing")") {
            self.bytes("Untitled.md") == typed + "From outside\nMore"
        }
        shot("md-01-saved-and-reloaded")
    }

    /// A long note (over `MarkdownTextView.plainAccessibilityLength`, 10,000 lines): what an assistive client and UI
    /// tests read as its value is the whole text, and it follows a key typed at the end (the
    /// value of a long note is its plain text instead of UIKit's conversion of every attribute on every key).
    func testLongNoteAccessibilityValue() throws {
        let body = (1...10_000).map { String(format: "Line %05d of the long note, with a few words.", $0) }
            .joined(separator: "\n") + "\n"
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try Data(body.utf8).write(to: documents.appending(path: "Long.md"))
        // The caret at the end from the launch: a tap and Command-Down Arrow left the Z where the tap put the caret
        // whenever the simulator dropped the Command key (iPad and iPhone runs).
        launch(["-NibMarkdownCaret", "\(body.utf16.count)"])
        let tile = app.element("notebook.Long")
        XCTAssertTrue(tile.waitForExistence(timeout: 30), "the library did not show Long")
        tile.tap()
        let text = app.element("mdnote.text")
        XCTAssertTrue(text.waitForExistence(timeout: 30), "the note did not open")
        waitUntil("the value is not the whole note", timeout: 30) { (text.value as? String) == body }
        text.typeText("Z")
        waitUntil("the key was not saved at the end; the file ends with \(bytes("Long.md")?.suffix(20).debugDescription ?? "nothing")") {
            self.bytes("Long.md") == body + "Z"
        }
        waitUntil("the value did not follow the key") { (text.value as? String) == body + "Z" }
    }

    /// Live Preview: a tap on a task's drawn box checks it (one byte in the file), and the mode button switches to
    /// Source and back without writing.
    func testTaskBoxTapAndSourceModeKey() {
        launch()
        let new = app.element("library.new")
        XCTAssertTrue(new.waitForExistence(timeout: 30), "the library did not appear")
        new.tap()
        app.element("library.new.markdownNote").tap()
        let text = app.element("mdnote.text")
        XCTAssertTrue(text.waitForExistence(timeout: 20), "the note did not open")
        // Return continues the task list and a second Return ends it. The full stop ends the
        // word: with a word still open, the keyboard's autocorrection takes the next tap for itself.
        app.typeText("- [ ] Water the moss\n\nNext.")
        waitUntil("the task was not saved") { self.bytes("Untitled.md") == "- [ ] Water the moss\nNext." }
        shot("md-02-live-preview-task")
        // The box sits at the start of the first line of the text column (720 pt wide, centred; 16 pt on a phone).
        let f = text.frame
        // The phone layout is the device's, not a width (an iPhone 18 Pro is 402 pt wide).
        let phone = UIDevice.current.userInterfaceIdiom == .phone
        let side = phone ? 16 : (f.width > 760 ? (f.width - 720) / 2 : 24)
        let top: CGFloat = phone ? 16 : 32
        let point = text.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: side + 5 + 9, dy: top + 12))
        point.tap()
        let checked = { self.bytes("Untitled.md") == "- [x] Water the moss\nNext." }
        let first = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in checked() }, object: nil)
        if XCTWaiter().wait(for: [first], timeout: 4) != .completed {
            // Known: on the iPad simulator a tap right after typing is at times not delivered to the box (about one run
            // in three, with the box tap's recognizer never asked to begin). A second tap must check it.
            XCTContext.runActivity(named: "first box tap after typing was not delivered; tapping again") { _ in }
            point.tap()
        }
        waitUntil("the box tap did not check the task; file holds \(bytes("Untitled.md")?.debugDescription ?? "nothing")", checked)
        shot("md-03-task-checked")
        let mode = app.element("mdnote.mode")
        XCTAssertEqual(mode.value as? String, "Off")
        // Command-E needs a hardware keyboard, which the test simulator does not attach (its typeKey arrives as the
        // software keyboard's): checked on the Mac with a real key. Here the mode button, the same toggle.
        mode.tap()
        waitUntil("the mode button did not switch to Source") { (mode.value as? String) == "On" }
        shot("md-04-source-mode")
        mode.tap()
        waitUntil("the mode button did not switch back") { (mode.value as? String) == "Off" }
        XCTAssertEqual(bytes("Untitled.md"), "- [x] Water the moss\nNext.", "switching modes changed the file")
    }

    /// A table is a grid in Live Preview, also with the
    /// caret in one of its cells (edited in place). Nothing is written by looking.
    func testTableGridAndSource() throws {
        let source = "# Table\n\n| Name | Count | Notes |\n|:--|--:|:--|\n| Alpha | 1 | first |\n| Beta | 22 | second |\n\nAfter the table.\n"
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try Data(source.utf8).write(to: documents.appending(path: "Table.md"))
        launch()
        let tile = app.element("notebook.Table")
        XCTAssertTrue(tile.waitForExistence(timeout: 30), "the library did not show Table")
        tile.tap()
        let text = app.element("mdnote.text")
        XCTAssertTrue(text.waitForExistence(timeout: 20), "the note did not open")
        waitUntil("Table did not load") { (text.value as? String) == source }
        shot("md-table-01-grid")
        // A tap on the second row puts the caret in a cell: the grid stays.
        let f = text.frame
        let phone = UIDevice.current.userInterfaceIdiom == .phone
        let side = phone ? 16 : (f.width > 760 ? (f.width - 720) / 2 : 24)
        let top: CGFloat = phone ? 16 : 32
        text.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: side + 30, dy: top + 125)).tap()
        sleepless(1.5)
        shot("md-table-02-caret-in-cell")
        // Below the text: the caret leaves the table and the grid comes back.
        tapBelowText(text)
        sleepless(1.5)
        shot("md-table-03-grid-again")
        XCTAssertEqual(bytes("Table.md"), source, "looking at the table changed the file")
    }

    /// Images are drawn in place of their syntax while the caret is elsewhere: an
    /// embed by name, a Markdown image at a given width, and a web image that, with Load Web Images off, shows a
    /// placeholder and is not fetched until a tap.
    /// The picture is a generated orange block; the test counts its pixels in the screenshot. Nothing is written.
    func testImagesDrawnInPlace() throws {
        let source = "# Images\n\n![[block.png]]\n\n![small|80](block.png)\n\n![web](https://example.invalid/x.png)\n\nAfter the images.\n"
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try Data(source.utf8).write(to: documents.appending(path: "Images.md"))
        try Self.orangePNG().write(to: documents.appending(path: "block.png"))
        launch(["-NibMarkdownWebImages", "NO"])
        let tile = app.element("notebook.Images")
        XCTAssertTrue(tile.waitForExistence(timeout: 30), "the library did not show Images")
        tile.tap()
        let text = app.element("mdnote.text")
        XCTAssertTrue(text.waitForExistence(timeout: 20), "the note did not open")
        waitUntil("Images did not load") { (text.value as? String) == source }
        // Both pictures: 240 x 120 and 80 x 40 points, in screen pixels.
        let scale = Double(UIScreen.main.scale)
        let expected = (240.0 * 120 + 80 * 40) * scale * scale
        waitUntil("the pictures were not drawn") {
            let n = Self.orangePixels(XCUIScreen.main.screenshot().image)
            return n > expected * 0.9 && n < expected * 1.1
        }
        shot("md-image-01-drawn")
        // On the phone (portrait: the screenshot is upright): the web image's placeholder sits below the two pictures,
        // as far below the small one as the small one is below the large one. Its blue "Load Image" goes when a tap
        // tries to load it (example.invalid never answers, so it says it could not be loaded).
        if UIDevice.current.userInterfaceIdiom == .phone {
            let bands = Self.orangeBands(XCUIScreen.main.screenshot().image)
            XCTAssertEqual(bands.count, 2, "expected two pictures, found bands \(bands)")
            if bands.count == 2 {
                let gap = bands[1].top - bands[0].bottom
                let placeholder = CGRect(x: bands[1].left, y: bands[1].bottom + gap, width: 200, height: 96)
                XCTAssertGreaterThan(Self.bluePixels(XCUIScreen.main.screenshot().image, in: placeholder), 50,
                                     "no Load Image placeholder below the pictures")
                app.coordinate(withNormalizedOffset: .zero)
                    .withOffset(CGVector(dx: placeholder.minX + 60, dy: placeholder.midY)).tap()
                waitUntil("the tap did not try to load the web image") {
                    Self.bluePixels(XCUIScreen.main.screenshot().image, in: placeholder) < 10
                }
                shot("md-image-02-web-tapped")
            }
        }
        XCTAssertEqual(bytes("Images.md"), source, "looking at the images changed the file")
    }

    /// A 240 x 120 orange block, the picture the image tests count.
    nonisolated static func orangePNG() -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 240, height: 120), format: format).pngData { ctx in
            UIColor(red: 1, green: 0.5, blue: 0, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 240, height: 120))
        }
    }

    /// A web image loads by itself when the note opens (Settings > Editor > Load Web Images, on by default),
    /// and with the setting off nothing is fetched. The picture comes from a server in the test runner on 127.0.0.1.
    func testWebImagesLoadWhenTheNoteOpens() throws {
        let server = try LocalImageServer(png: Self.orangePNG())
        defer { server.stop() }
        let source = "# Web\n\n![web](http://127.0.0.1:\(server.port)/block.png)\n\nAfter the image.\n"
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try Data(source.utf8).write(to: documents.appending(path: "Web.md"))
        let scale = Double(UIScreen.main.scale)
        let expected = 240.0 * 120 * scale * scale

        // Off: a placeholder, no request.
        launch(["-NibMarkdownWebImages", "NO"])
        let tile = app.element("notebook.Web")
        XCTAssertTrue(tile.waitForExistence(timeout: 30), "the library did not show Web")
        tile.tap()
        let text = app.element("mdnote.text")
        XCTAssertTrue(text.waitForExistence(timeout: 20), "the note did not open")
        waitUntil("Web did not load") { (text.value as? String) == source }
        sleep(3)
        XCTAssertEqual(server.requests, 0, "the web image was fetched with Load Web Images off")
        XCTAssertLessThan(Self.orangePixels(XCUIScreen.main.screenshot().image), expected * 0.1)
        app.terminate()

        // On (the default): the picture, with no tap.
        launch()
        // The app may reopen the note it showed last.
        if !app.element("mdnote.text").waitForExistence(timeout: 5) {
            let again = app.element("notebook.Web")
            XCTAssertTrue(again.waitForExistence(timeout: 30), "the library did not show Web")
            again.tap()
        }
        XCTAssertTrue(app.element("mdnote.text").waitForExistence(timeout: 20), "the note did not open")
        waitUntil("the web image did not load by itself", timeout: 20) {
            let n = Self.orangePixels(XCUIScreen.main.screenshot().image)
            return n > expected * 0.9 && n < expected * 1.1
        }
        XCTAssertGreaterThan(server.requests, 0)
        shot("md-image-03-web-loaded")
        XCTAssertEqual(bytes("Web.md"), source, "loading the web image changed the file")
    }

    /// The rows (in points) with the picture's orange, grouped into bands, with each band's left edge.
    nonisolated static func orangeBands(_ image: UIImage) -> [(top: CGFloat, bottom: CGFloat, left: CGFloat)] {
        guard let (px, w, h) = pixels(image) else { return [] }
        let scale = image.scale
        var bands: [(top: CGFloat, bottom: CGFloat, left: CGFloat)] = []
        var open: (top: Int, left: Int)?
        for y in 0..<h {
            var left = -1
            for x in 0..<w where isOrange(px, (y * w + x) * 4) { left = x; break }
            if left >= 0 {
                if open == nil { open = (y, left) }
            } else if let o = open {
                bands.append((CGFloat(o.top) / scale, CGFloat(y) / scale, CGFloat(o.left) / scale))
                open = nil
            }
        }
        return bands
    }

    /// Tint-blue pixels inside `rect` (points).
    nonisolated static func bluePixels(_ image: UIImage, in rect: CGRect) -> Int {
        guard let (px, w, h) = pixels(image) else { return 0 }
        let s = image.scale
        var n = 0
        for y in max(0, Int(rect.minY * s))..<min(h, Int(rect.maxY * s)) {
            for x in max(0, Int(rect.minX * s))..<min(w, Int(rect.maxX * s)) {
                let i = (y * w + x) * 4
                if px[i] < 60, px[i + 2] > 200, px[i + 1] > 70, px[i + 1] < 170 { n += 1 }
            }
        }
        return n
    }

    nonisolated static func isOrange(_ px: [UInt8], _ i: Int) -> Bool {
        px[i] > 225 && abs(Int(px[i + 1]) - 128) < 30 && px[i + 2] < 40
    }

    nonisolated static func pixels(_ image: UIImage) -> ([UInt8], Int, Int)? {
        guard let cg = image.cgImage else { return nil }
        let w = cg.width, h = cg.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return (px, w, h)
    }

    /// Pixels of the generated picture's orange.
    nonisolated static func orangePixels(_ image: UIImage) -> Double {
        guard let (px, _, _) = pixels(image) else { return 0 }
        return Double(stride(from: 0, to: px.count, by: 4).filter { isOrange(px, $0) }.count)
    }

    /// Table cells edited in place: the grid stays while the caret is in a cell, Tab
    /// (typed, as the iPad's on-screen Tab key types it) selects the next cell's text and adds a row after the last.
    /// Only the edited cells and the new row change in the file. The caret starts at
    /// "Alpha" (`-NibMarkdownCaret`: the test simulator's arrow keys do not reach the text view).
    func testTableCellsEditedInPlace() throws {
        let source = "# Table\n\n| Name | Count | Notes |\n|:--|--:|:--|\n| Alpha | 1 | first |\n| Beta | 22 | second |\n\nAfter the table.\n"
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try Data(source.utf8).write(to: documents.appending(path: "Table.md"))
        launch(["-NibMarkdownCaret", "50"])
        let tile = app.element("notebook.Table")
        XCTAssertTrue(tile.waitForExistence(timeout: 30), "the library did not show Table")
        tile.tap()
        let text = app.element("mdnote.text")
        XCTAssertTrue(text.waitForExistence(timeout: 20), "the note did not open")
        waitUntil("Table did not load") { (text.value as? String) == source }
        app.typeText("z")
        app.typeText("\t")
        app.typeText("7")
        for _ in 0..<5 { app.typeText("\t") }
        app.typeText("n")
        let expected = "# Table\n\n| Name | Count | Notes |\n|:--|--:|:--|\n| zAlpha | 7 | first |\n| Beta | 22 | second |\n| n |  |  |\n\nAfter the table.\n"
        waitUntil("the cells were not edited in place; file holds \(bytes("Table.md")?.debugDescription ?? "nothing")") {
            self.bytes("Table.md") == expected
        }
        shot("md-table-04-edited-in-place")
    }

    /// A grid table wider than the column wraps to fit it (chosen over scrolling sideways):
    /// every row fits the column, cells wrap so rows grow taller, and the text container stays simple. Cells are still
    /// edited in place: Tab reaches the last cell, and taps at the column's edges land in the first and last cells.
    /// Checked in the file's bytes, with the rows' layout read through the DEBUG speed harness (`tablerows`).
    func testWideTableWrapsToFit() throws { try wideTableWrapsToFit(throughSource: false) }

    /// The same after the table left Live Preview and came back (Source and back).
    func testWideTableWrapsToFitAfterSourceMode() throws { try wideTableWrapsToFit(throughSource: true) }

    /// The iPhone's wide tables as cards, light and dark, portrait and landscape: in portrait a 12-column
    /// table as cards (the header row's names in a flow, then a card per row); in landscape the same table wraps to
    /// fit, since every column has its six readable characters there; a 4-column table is never cards. Shots in
    /// NIB_SHOT_DIR: `md-cards-<portrait|landscape>-<light|dark>`. iPhone simulator only.
    func testPhoneTableCardsLook() throws {
        try XCTSkipUnless(PhoneRun.isPhone, "an iPhone simulator check")
        func row(_ p: String, _ n: Int) -> String { "| " + (1...n).map { p + String(format: "%02d", $0) + " cell" }.joined(separator: " | ") + " |\n" }
        let source = "# Cards\n\nTwelve columns:\n\n" + row("h", 12) + "|" + String(repeating: "---|", count: 12) + "\n"
            + row("a", 12) + row("b", 12) + "\nFour columns:\n\n" + row("k", 4) + "|---|---|---|---|\n" + row("c", 4) + row("d", 4)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try Data(source.utf8).write(to: documents.appending(path: "Cards.md"))
        let plan = root.appending(path: "plan.txt")
        try Data("open Cards.md\nwait 4\ntablerows\n".utf8).write(to: plan)
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            for appearance in ["light", "dark"] {
                XCUIDevice.shared.orientation = orientation
                try? FileManager.default.removeItem(at: root.appending(path: "plan.txt.out"))
                launch(["-NibPerfRun", plan.path], appearance: appearance)
                let text = app.element("mdnote.text")
                XCTAssertTrue(text.waitForExistence(timeout: 30), "the note did not open")
                waitUntil("Cards did not load") { (text.value as? String) == source }
                sleepless(2)
                shot("md-cards-\(orientation == .portrait ? "portrait" : "landscape")-\(appearance)")
                text.swipeUp(velocity: .slow)
                sleepless(1)
                shot("md-cards-\(orientation == .portrait ? "portrait" : "landscape")-\(appearance)-more")
                func report() -> [String: Any]? {
                    let out = (try? String(contentsOf: root.appending(path: "plan.txt.out"), encoding: .utf8)) ?? ""
                    return out.split(separator: "\n").compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
                        .first { $0["step"] as? String == "tablerows" }
                }
                waitUntil("no table report", timeout: 20) { report() != nil }
                let report = report()
                // Twelve columns: cards in portrait (header, delimiter, two rows), wrapped to fit in landscape; four
                // columns never cards.
                let stacked = report?["stacked"] as? [Bool] ?? []
                let portrait = orientation == .portrait
                XCTAssertEqual(Array(stacked.prefix(4)), portrait ? [true, false, true, true] : [false, false, false, false],
                               "the 12-column table \(portrait ? "is not cards" : "is cards") in \(portrait ? "portrait" : "landscape"): \(report ?? [:])")
                XCTAssertEqual(Array(stacked.dropFirst(4)), [false, false, false, false], "the 4-column table became cards: \(report ?? [:])")
                XCTAssertEqual(report?["simple"] as? Bool, true, "the text container is not simple")
                app.terminate()
            }
        }
        XCUIDevice.shared.orientation = .portrait
    }

    private func wideTableWrapsToFit(throughSource: Bool) throws {
        // The taps below are offsets in the text view as laid out upright.
        XCUIDevice.shared.orientation = .portrait
        func row(_ p: String) -> String { "| " + (1...12).map { p + String(format: "%02d", $0) + " wide cell" }.joined(separator: " | ") + " |\n" }
        let source = "# Wide\n\n" + row("h") + "|" + String(repeating: "---|", count: 12) + "\n" + row("a") + row("b")
            + "\nAfter the table.\n"
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try Data(source.utf8).write(to: documents.appending(path: "Wide.md"))
        let plan = root.appending(path: "plan.txt")
        // A second report after the edits below: typing in a cell keeps its row wrapped.
        try Data("open Wide.md\nwait 4\ntablerows\nwait 45\ntablerows\n".utf8).write(to: plan)
        let out = root.appending(path: "plan.txt.out")
        let caret = (source as NSString).range(of: "b01").location
        launch(["-NibMarkdownCaret", "\(caret)", "-NibPerfRun", plan.path])
        let text = app.element("mdnote.text")
        XCTAssertTrue(text.waitForExistence(timeout: 30), "the note did not open")
        waitUntil("Wide did not load") { (text.value as? String) == source }
        func reports() -> [[String: Any]] {
            ((try? String(contentsOf: out, encoding: .utf8)) ?? "").split(separator: "\n").compactMap {
                (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
            }.filter { $0["step"] as? String == "tablerows" }
        }
        waitUntil("no table report", timeout: 40) { !reports().isEmpty }
        let r = try XCTUnwrap(reports().first)
        let wrapped = r["wrapped"] as? [Bool] ?? [], lines = r["pipeLines"] as? [Int] ?? []
        let heights = r["heights"] as? [Double] ?? [], widths = r["wrappedWidths"] as? [Double] ?? []
        let tops = r["tops"] as? [Double] ?? [], column = r["column"] as? Double ?? 0, columnX = r["columnX"] as? Double ?? 0
        // Header, delimiter (hidden), two body rows.
        XCTAssertEqual(wrapped, [true, false, true, true], "rows not wrapped to fit: \(r)")
        XCTAssertEqual(lines, [1, 1, 1, 1], "a row is more than one line: \(r)")
        XCTAssertEqual(r["simple"] as? Bool, true, "the text container is not simple: \(r)")
        XCTAssertTrue(widths.allSatisfy { $0 <= column + 0.5 }, "a row is wider than the column \(column): \(widths)")
        XCTAssertGreaterThan(heights.max() ?? 0, 50, "no row grew taller with wrapped cells: \(heights)")
        if throughSource {
            let mode = app.element("mdnote.mode")
            XCTAssertTrue(mode.waitForExistence(timeout: 10), "no mode button")
            mode.tap()
            waitUntil("the mode button did not switch to Source") { (mode.value as? String) == "On" }
            mode.tap()
            waitUntil("the mode button did not switch back") { (mode.value as? String) == "Off" }
        }
        // The iPhone: twelve columns cannot each have six readable characters, so the table shows as
        // cards (`PhoneTables`); the iPad keeps wrapping to fit.
        let cards = PhoneRun.isPhone
        XCTAssertEqual(r["stacked"] as? [Bool], cards ? [true, false, true, true] : [false, false, false, false],
                       "cards \(cards ? "missing on the phone" : "on the iPad"): \(r)")
        shot("md-wide-01-wrapped")
        // The row edited below: a; on the phone b, the card the caret is in (the cards are tall, a is above the view).
        let edited = cards ? "b02" : "a02"
        func cells() -> [String] {
            let line = bytes("Wide.md")?.components(separatedBy: "\n").first { $0.contains(edited) } ?? ""
            return line.split(separator: "|", omittingEmptySubsequences: false).dropFirst().dropLast().map { String($0) }
        }
        // Taps inside row a (the third line starting with a pipe: above the iPhone's keyboard) at the column's left and
        // right edges, before any edit, where the report saw the note scrolled.
        let origin = text.coordinate(withNormalizedOffset: .zero)
        let y = tops[2] + 12 - (r["contentOffsetY"] as? Double ?? 0)
        var left = origin.withOffset(CGVector(dx: columnX + 12, dy: y))
        var right = origin.withOffset(CGVector(dx: columnX + column - 12, dy: y))
        if cards {
            // Card b: the first cell is its first line; a tap on the second line's header name (left) lands in its
            // value. "Right" here is the first line's value end, "left" the second line's name.
            let mids = (r["cellMids"] as? [[Double]] ?? []).dropFirst(3).first ?? []
            XCTAssertEqual(mids.count, 12, "card b has \(mids.count) cells: \(r)")
            let offset = r["contentOffsetY"] as? Double ?? 0
            right = origin.withOffset(CGVector(dx: columnX + column - 12, dy: tops[3] + (mids.first ?? 12) - offset))
            left = origin.withOffset(CGVector(dx: columnX + 14, dy: tops[3] + (mids.dropFirst().first ?? 40) - offset))
        }
        right.tap()
        app.typeText("Q")
        waitUntil("no Q typed; row \(cells())") { cells().contains { $0.contains("Q") } }
        XCTAssertTrue((cards ? cells().first : cells().last)?.contains("Q") ?? false,
                      "a tap at the right edge did not land in the \(cards ? "first" : "last") cell; row \(cells())")
        left.tap()
        app.typeText("T")
        waitUntil("no T typed; row \(cells())") { cells().contains { $0.contains("T") } }
        XCTAssertTrue((cards ? cells().dropFirst().first : cells().first)?.contains("T") ?? false,
                      "a tap at the left edge did not land in the \(cards ? "second" : "first") cell; row \(cells())")
        // From the first (cards: second) cell, Tab to the last (each Tab selects the next cell's text) and replace it.
        for _ in 0..<(cards ? 10 : 11) { app.typeText("\t") }
        app.typeText("R")
        waitUntil("Tab did not reach the last cell; row \(cells())") { cells().last == " R " }
        sleepless(1)
        shot("md-wide-02-edited")
        // Every other row and line as it was: only the typed cells changed.
        let all = bytes("Wide.md")?.components(separatedBy: "\n") ?? []
        XCTAssertEqual(all.filter { !$0.contains(edited) }, source.components(separatedBy: "\n").filter { !$0.contains(edited) })
        waitUntil("no table report after the edits", timeout: 70) { reports().count > 1 }
        XCTAssertEqual(reports().last?["wrapped"] as? [Bool], [true, false, true, true], "an edited row lost its wrap: \(reports().last ?? [:])")
        if cards { XCTAssertEqual(reports().last?["stacked"] as? [Bool], [true, false, true, true], "an edited card lost its layout") }
    }

    /// The Mac (pointer first): a letter typed in a wrapped table cell, then the spelling checker's step on its word (the
    /// same characters with a mark, `spellmark`), then one Undo as the Mac's Cmd-Z runs it (Edit > Undo, `menuundo`; the
    /// simulator's Cmd-Z goes to UIKit's own Undo) takes the letter back. The row's text is restyled to hidden after each
    /// key; the checker's step counted as a change of the user's, and the first Cmd-Z took back only that.
    func testOneUndoTakesBackALetterInAWrappedCellAfterASpellingMark() throws {
        XCUIDevice.shared.orientation = .portrait
        func row(_ p: String) -> String { "| " + (1...12).map { p + String(format: "%02d", $0) + " wide cell" }.joined(separator: " | ") + " |\n" }
        let source = "# Wide\n\n" + row("h") + "|" + String(repeating: "---|", count: 12) + "\n" + row("a") + row("b")
            + "\nAfter the table.\n"
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try Data(source.utf8).write(to: documents.appending(path: "Wide.md"))
        let plan = root.appending(path: "plan.txt")
        try Data("open Wide.md\nwait 4\ntablerows\nspellmark Q\nwait 1\nmenuundo\nmenuundo\n".utf8).write(to: plan)
        let out = root.appending(path: "plan.txt.out")
        launch(["-NibPointerFirst", "YES", "-NibPerfRun", plan.path])
        let text = app.element("mdnote.text")
        XCTAssertTrue(text.waitForExistence(timeout: 30), "the note did not open")
        waitUntil("Wide did not load") { (text.value as? String) == source }
        func reports(_ step: String) -> [[String: Any]] {
            ((try? String(contentsOf: out, encoding: .utf8)) ?? "").split(separator: "\n").compactMap {
                (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
            }.filter { $0["step"] as? String == step }
        }
        func report(_ step: String) -> [String: Any]? { reports(step).first }
        waitUntil("no table report", timeout: 40) { report("tablerows") != nil }
        let r = try XCTUnwrap(report("tablerows"))
        XCTAssertEqual(r["wrapped"] as? [Bool], [true, false, true, true], "rows not wrapped to fit: \(r)")
        let tops = r["tops"] as? [Double] ?? [], columnX = r["columnX"] as? Double ?? 0
        // Row a's first cell, at its left edge: the letter goes before "a01".
        let origin = text.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: columnX + 12, dy: tops[2] + 12 - (r["contentOffsetY"] as? Double ?? 0))).tap()
        sleepless(1)
        app.typeText("Q")
        // The plan's Undo follows the Q within two seconds: its report, not the text, shows the Q was typed.
        waitUntil("no spelling step (no Q typed?)", timeout: 40) { report("spellmark") != nil }
        let mark = try XCTUnwrap(report("spellmark"))
        XCTAssertTrue((mark["word"] as? String)?.contains("Qa01") ?? false, "the Q is not in row a's first cell: \(mark)")
        waitUntil("no Undo report", timeout: 20) { reports("menuundo").count == 2 }
        func rowA(_ text: String?) -> String {
            text?.components(separatedBy: "\n").first { $0.contains("a02") }.map { String($0.prefix(40)) } ?? ""
        }
        let undos = reports("menuundo").map { $0["text"] as? String }
        XCTAssertEqual(undos[0], source, "one Undo left row a as \(rowA(undos[0])); a second made it \(rowA(undos[1]))")
    }

    /// Footnotes and inline HTML away from the caret: a reference is a superscript, a definition's brackets hide, and
    /// HTML tags hide while the text between them takes the element's look. A screenshot for the look; nothing written.
    func testFootnotesAndInlineHTML() throws {
        let source = "# Notes\n\nA claim[^1] with <b>bold</b>, <i>italic</i>, <u>underlined</u>, <mark>marked</mark> and x<sup>2</sup> H<sub>2</sub>O.\n\n[^1]: The source of the claim.\n\nAfter.\n"
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try Data(source.utf8).write(to: documents.appending(path: "Notes.md"))
        launch(["-NibMarkdownCaret", "\(source.utf16.count)"])
        let tile = app.element("notebook.Notes")
        XCTAssertTrue(tile.waitForExistence(timeout: 30), "the library did not show Notes")
        tile.tap()
        let text = app.element("mdnote.text")
        XCTAssertTrue(text.waitForExistence(timeout: 20), "the note did not open")
        waitUntil("Notes did not load") { (text.value as? String) == source }
        sleepless(1)
        shot("md-footnote-html-01")
        XCTAssertEqual(bytes("Notes.md"), source, "looking at the note changed the file")
    }

    /// Callouts: with the caret on one of its lines a callout shows its source (as a quote); away from the caret it is
    /// a tinted box with the type's icon and the title (the type's name when the header has none). Checked by the box's
    /// blue tint in the screenshot, and nothing written.
    func testCalloutDrawnAsBox() throws {
        let source = "# Callouts\n\n> [!note] A titled note\n> Body text inside the box.\n\n> [!warning]\n> No title.\n\nAfter.\n"
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try Data(source.utf8).write(to: documents.appending(path: "Callouts.md"))
        let caret = (source as NSString).range(of: "Body").location
        launch(["-NibMarkdownCaret", "\(caret)"])
        let tile = app.element("notebook.Callouts")
        XCTAssertTrue(tile.waitForExistence(timeout: 30), "the library did not show Callouts")
        tile.tap()
        let text = app.element("mdnote.text")
        XCTAssertTrue(text.waitForExistence(timeout: 20), "the note did not open")
        waitUntil("Callouts did not load") { (text.value as? String) == source }
        sleepless(1)
        shot("md-callout-01-source-at-caret")
        let inside = Self.calloutTint(XCUIScreen.main.screenshot().image)
        // Below the text: the caret leaves both callouts and they become boxes.
        tapBelowText(text)
        sleepless(1.5)
        shot("md-callout-02-boxes")
        let away = Self.calloutTint(XCUIScreen.main.screenshot().image)
        XCTAssertGreaterThan(away, 4000, "no callout box drawn (tinted pixels \(away))")
        XCTAssertGreaterThan(away, inside * 1.5, "the box did not appear away from the caret (\(inside) at the caret, \(away) away)")
        XCTAssertEqual(bytes("Callouts.md"), source, "looking at the callouts changed the file")
    }

    /// Pixels of a note callout's light blue tint (the system blue at 10% over white).
    nonisolated static func calloutTint(_ image: UIImage) -> Double {
        guard let (px, _, _) = pixels(image) else { return 0 }
        return Double(stride(from: 0, to: px.count, by: 4).filter { i in
            (218...238).contains(Int(px[i])) && (234...249).contains(Int(px[i + 1])) && px[i + 2] >= 250
        }.count)
    }

    /// Code fence lines stay hidden with the caret on the line below; Backspace there deletes nothing and
    /// moves the caret onto the closing fence, which shows it (no line break nobody sees is deleted).
    func testBackspaceBelowAHiddenFenceShowsIt() throws {
        let source = "# Fence\n\n```\ncode\n```\nbelow\n"
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try Data(source.utf8).write(to: documents.appending(path: "Fence.md"))
        launch(["-NibMarkdownCaret", "22"])
        let tile = app.element("notebook.Fence")
        XCTAssertTrue(tile.waitForExistence(timeout: 30), "the library did not show Fence")
        tile.tap()
        let text = app.element("mdnote.text")
        XCTAssertTrue(text.waitForExistence(timeout: 20), "the note did not open")
        waitUntil("Fence did not load") { (text.value as? String) == source }
        shot("md-fence-01-caret-below")
        app.typeText(XCUIKeyboardKey.delete.rawValue)
        app.typeText("x")
        let expected = "# Fence\n\n```\ncode\n```x\nbelow\n"
        waitUntil("Backspace below the fence did not stop on it; file holds \(bytes("Fence.md")?.debugDescription ?? "nothing")") {
            self.bytes("Fence.md") == expected
        }
        shot("md-fence-02-backspace-showed-it")
    }

    /// Math typeset in Live Preview (SwiftMath): `$...$` inline and a `$$` block away from the caret are drawn as
    /// formulas; with the caret in the block its TeX shows. Screenshots for the look; nothing written.
    func testMathTypeset() throws {
        let source = "# Math\n\nInline $x^2 + y^2 = z^2$ in a sentence.\n\n$$\n\\int_0^1 x\\,dx = \\frac{1}{2}\n$$\n\nAfter.\n"
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try Data(source.utf8).write(to: documents.appending(path: "Math.md"))
        launch(["-NibMarkdownCaret", "\(source.utf16.count)"])
        let tile = app.element("notebook.Math")
        XCTAssertTrue(tile.waitForExistence(timeout: 30), "the library did not show Math")
        tile.tap()
        let text = app.element("mdnote.text")
        XCTAssertTrue(text.waitForExistence(timeout: 20), "the note did not open")
        waitUntil("Math did not load") { (text.value as? String) == source }
        sleepless(1)
        shot("md-math-01-typeset")
        XCTAssertEqual(bytes("Math.md"), source, "looking at the formulas changed the file")
    }

    /// A grid table that fits the column stays a grid of single-line rows; turned narrower than the table (a phone from
    /// landscape to portrait), it wraps to fit, and back in landscape it is single lines again. The text container
    /// stays simple throughout. Read through the DEBUG speed harness (`-NibPerfRun`, `tablerows`). iPhone only: on the
    /// iPad and the Mac the column stays 720 pt in either orientation.
    func testTableThatFitsStaysOneLinePerRowWhenTheColumnNarrows() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("the iPad's column does not narrow") }
        XCUIDevice.shared.orientation = .landscapeLeft
        func row(_ p: String) -> String { "| " + (1...6).map { "\(p) text \(String(format: "%02d", $0))" }.joined(separator: " | ") + " |\n" }
        let source = "# Narrow\n\n" + row("head") + "|" + String(repeating: "---|", count: 6) + "\n" + row("cell") + row("cell")
            + "\nAfter the table.\n"
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try Data(source.utf8).write(to: documents.appending(path: "Narrow.md"))
        let plan = root.appending(path: "plan.txt")
        try Data("open Narrow.md\nwait 3\ntablerows\nwait 12\ntablerows\nwait 12\ntablerows\n".utf8).write(to: plan)
        let out = root.appending(path: "plan.txt.out")
        launch(["-NibPerfRun", plan.path])
        func rows() -> [[String: Any]] {
            ((try? String(contentsOf: out, encoding: .utf8)) ?? "").split(separator: "\n").compactMap {
                (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
            }.filter { $0["step"] as? String == "tablerows" }
        }
        waitUntil("no first table report", timeout: 40) { rows().count >= 1 }
        XCUIDevice.shared.orientation = .portrait
        waitUntil("no second table report", timeout: 30) { rows().count >= 2 }
        XCUIDevice.shared.orientation = .landscapeLeft
        waitUntil("no third table report", timeout: 30) { rows().count >= 3 }
        let r = rows()
        for (i, report) in r.prefix(3).enumerated() {
            XCTAssertEqual(report["pipeLines"] as? [Int], [1, 1, 1, 1], "report \(i): a row is more than one line: \(report)")
            XCTAssertEqual(report["simple"] as? Bool, true, "report \(i): the text container is not simple: \(report)")
        }
        XCTAssertEqual(r[0]["wrapped"] as? [Bool], [false, false, false, false], "landscape: the table fits as it is: \(r[0])")
        XCTAssertEqual(r[1]["wrapped"] as? [Bool], [true, false, true, true], "portrait: the table wraps to fit: \(r[1])")
        XCTAssertEqual(r[2]["wrapped"] as? [Bool], [false, false, false, false], "landscape again: it fits as it is: \(r[2])")
    }

    /// A tap in the note below its text, which puts the caret at the end, out of the block it was in. With the
    /// on-screen keyboard up, the touch formatting row (`mdnote.phoneRow`) and the keyboard cover the note's
    /// lower part and often the end of its text: its Hide Keyboard goes first, as a user would, and the tap stays above
    /// whatever still covers the note (a tap at 85% of the text view's height landed on the row's Highlight button).
    private func tapBelowText(_ text: XCUIElement) {
        let row = app.element("mdnote.phoneRow")
        let hide = app.element("mdnote.phone.hideKeyboard")
        if row.exists, hide.exists, hide.isHittable {
            hide.tap()
            waitUntil("Hide Keyboard did not put the row away") { !row.exists || !row.isHittable }
            sleepless(0.8)
        }
        let f = text.frame
        var limit = f.maxY
        for cover in [row, app.keyboards.firstMatch] where cover.exists && cover.frame.height > 0 {
            limit = min(limit, cover.frame.minY)
        }
        let y = min(f.minY + f.height * 0.85, limit - 12)
        print("MDNOTE tapBelowText: text \(f), covered from \(limit), tap at y \(y)")
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: f.midX, dy: y)).tap()
    }

    /// Lets the screen settle without a sleep: an expectation nothing fulfils.
    private func sleepless(_ seconds: TimeInterval) {
        _ = XCTWaiter().wait(for: [XCTestExpectation(description: "settle")], timeout: seconds)
    }

    /// Markdown typing through the software keyboard, checked in the file's bytes.
    /// Return continues and ends lists, numbers, tasks and quotes; brackets pair and the closer is stepped over;
    /// Backspace takes an empty pair; three backticks add the closing fence. The keys (Tab, Cmd-B and so on) need a
    /// hardware keyboard and are checked on the Mac build.
    func testMarkdownTyping() {
        launch()
        let new = app.element("library.new")
        XCTAssertTrue(new.waitForExistence(timeout: 30), "the library did not appear")
        new.tap()
        app.element("library.new.markdownNote").tap()
        let text = app.element("mdnote.text")
        XCTAssertTrue(text.waitForExistence(timeout: 20), "the note did not open")
        waitUntil("Untitled.md was not created empty") { self.bytes("Untitled.md") == "" }
        app.typeText("- one\ntwo\n\n1. a\nb\n\n- [ ] buy\nsell\n\n> q1\nq2\n\nout (x) [y]")
        let expected = "- one\n- two\n1. a\n2. b\n- [ ] buy\n- [ ] sell\n> q1\n> q2\n\nout (x) [y]"
        waitUntil("the lists were not typed as expected; file holds \(bytes("Untitled.md")?.debugDescription ?? "nothing")") {
            self.bytes("Untitled.md") == expected
        }
        shot("md-typing-01-lists")
        // An empty pair goes with one Backspace; three backticks close the fence below.
        app.typeText(" [" + XCUIKeyboardKey.delete.rawValue + "\n```")
        waitUntil("Backspace or the fence went wrong; file holds \(bytes("Untitled.md")?.debugDescription ?? "nothing")") {
            self.bytes("Untitled.md") == expected + " \n```\n```"
        }
        shot("md-typing-02-fence")
    }
}
