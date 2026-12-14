import XCTest

/// The readers of a page's ink (export, search, the nib.ink round trip, audio replay and
/// accessibility) read Nib's own page model. One notebook page with every tool, an eraser cut and a written word:
/// - the page is one accessibility element, "Page 1", with no stroke elements (fails before 5d: the canvas had no label);
/// - in-notebook search finds the written word (Vision on Nib's raster);
/// - PDF (merged and editable), image and Nib Ink exports are written; with `TEST_RUNNER_NIB_READERS_OUT` set they are
///   copied there, so a run on the old build and one on the new can be compared file by file;
/// - the Nib Ink round trip puts back the same strokes with no differing pixels;
/// - after a relaunch with a seeded recording, Note Replay draws the page's ink.
@MainActor
final class InkReadersUITests: XCTestCase {
    var app: XCUIApplication!
    private var exportDir: URL!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testReadersOfThePageInk() throws {
        exportDir = URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
            .appending(path: "nib-readers-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: exportDir, withIntermediateDirectories: true)
        addTeardownBlock { [exportDir] in try? FileManager.default.removeItem(at: exportDir!) }
        launch()

        // Every tool, one row each, top to bottom.
        let rows: [(String, () -> Void)] = [
            ("ball", { self.pen("ball") }), ("fountain", { self.pen("fountain") }), ("brush", { self.pen("brush") }),
            ("pencil", { self.tapTool("tool.pencil") }), ("highlighter", { self.key("h") }),
        ]
        for (i, row) in rows.enumerated() {
            row.1()
            waitForStatus("engine=nib;", "\(row.0) does not draw with Nib Ink")
            let y = 0.08 + Double(i) * 0.06
            try draw([point(0.12, y), point(0.3, y + 0.03), point(0.5, y - 0.02), point(0.7, y + 0.01)])
            XCTAssertEqual(count("estrokes"), i + 1, "\(row.0) did not make a stroke: \(status)")
        }
        // A word in block capitals with the ball pen, under the rows.
        pen("ball")
        let word = Self.word("FILE", origin: (0.15, 0.45), height: 0.16, width: 0.07, gap: 0.035)
        for stroke in word { try draw(stroke.map { point($0.0, $0.1) }) }
        let written = rows.count + word.count
        XCTAssertEqual(count("estrokes"), written, "the word: \(status)")
        // An eraser cut through the first three rows (masks).
        key("e")
        waitForStatus("tool=eraser;")
        selectEraserMode("precision")
        let before = status
        try PathGesture.draw([point(0.4, 0.04), point(0.405, 0.12), point(0.4, 0.22)], duration: 0.6)
        let deadline = Date().addingTimeInterval(5)
        while status == before, Date() < deadline { settle(0.1) }
        settle(0.8)
        let elength = command("elength")
        print("[readers] \(elength)")
        XCTAssertFalse(elength.contains("emasked=0;") || !elength.contains("emasked="), "no masked stroke: \(elength)")
        key("p")
        shot("readers-page")

        // Accessibility: the page is one element.
        let snap = try canvas.snapshot()
        print("[readers] canvas label=\(snap.label) children=\(snap.children.count) "
              + snap.children.map { "\($0.elementType.rawValue):\($0.identifier):\($0.label):\($0.frame)" }.joined(separator: ","))
        XCTAssertEqual(snap.label, "Page 1", "the page is not one accessibility element")
        XCTAssertEqual(snap.children.count, 0, "the page lists elements inside it")

        // What search reads on this page (Vision on Nib's raster).
        _ = command("ocr")
        var ocr = ""
        let ocrEnd = Date().addingTimeInterval(30)
        repeat { settle(1); ocr = command("ocr?") } while (ocr == "ocr=pending" || ocr.isEmpty) && Date() < ocrEnd
        print("[readers] \(ocr)")
        if let out = ProcessInfo.processInfo.environment["NIB_READERS_OUT"] {
            try? FileManager.default.removeItem(atPath: out + "/ocr-raster.png")
            try? FileManager.default.copyItem(at: exportDir.appending(path: "ocr-raster.png"), to: URL(filePath: out + "/ocr-raster.png"))
        }

        // Search finds the written word.
        app.element("editor.search").tap()
        let field = app.element("search.field")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("file")
        let hit = app.element("search.result.1")
        let found = hit.waitForExistence(timeout: 60)
        print("[readers] search found=\(found)")
        shot("readers-search")
        XCTAssertTrue(found, "search did not find the handwritten word")
        app.element("search.close").tap()
        settle(1)

        // Exports: merged PDF, editable PDF, image, Nib Ink.
        try export(format: "PDF", editable: false, keepAs: "merged.pdf", ext: "pdf")
        try export(format: "PDF", editable: true, keepAs: "editable.pdf", ext: "pdf")
        try export(format: "Image", editable: nil, keepAs: "page.png", ext: "png")
        try export(format: "Nib Ink", editable: nil, keepAs: "page.json", ext: "json")

        // The Nib Ink round trip: the same strokes, no differing pixels.
        open("editor.share", first: "share.importNibInk")
        app.element("share.importNibInk").firstMatch.tap()
        let rt = NSPredicate(format: "value CONTAINS %@", "inkrt=\(written)>\(written),diff=0;")
        let ok = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: rt, object: app.element("debug.status"))], timeout: 10)
        XCTAssertEqual(ok, .completed, "nib.ink round trip: \(status)")
        settle(1.5)

        // Note Replay after a relaunch with a recording linked to the page's ink.
        let args = app.launchArguments
        app.terminate()
        app = XCUIApplication()
        app.launchArguments = args + ["-NibOpenNotebook", "Readers", "-NibAudioSeed", "-NibAudioSelect", "1", "-NibAudioAt", "0.95"]
        app.launch()
        let overlay = app.element("audio.replay.overlay")
        XCTAssertTrue(overlay.waitForExistence(timeout: 30), "Note Replay drew nothing")
        settle(2)
        let dark = PenAndShapeToolsUITests.darkPixels(overlay.screenshot().image)
        print("[readers] replay dark pixels \(dark)")
        shot("readers-replay")
        XCTAssertGreaterThan(dark, 2000, "Note Replay shows no ink")
    }

    /// The same seeded page (the showcase library's first notebook page, deterministic Nib Ink) exported in every
    /// format, for a byte and pixel comparison of the old build's files with the new build's.
    func testSeededPageExports() throws {
        exportDir = URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
            .appending(path: "nib-readers-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: exportDir, withIntermediateDirectories: true)
        addTeardownBlock { [exportDir] in try? FileManager.default.removeItem(at: exportDir!) }
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibTestHooks", "-NibCoaches", "off", "-NibSeedLibrary", "showcase", "-NibOpenNotebook", "Biology",
                                "-NibExportDirectory", exportDir.path(percentEncoded: false)]
        app.launch()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 60))
        XCTAssertTrue(canvas.waitForExistence(timeout: 20))
        settle(2)
        XCTAssertGreaterThan(count("strokes"), 0, "the seeded page has no ink: \(status)")
        try export(format: "PDF", editable: false, keepAs: "seeded-merged.pdf", ext: "pdf")
        try export(format: "PDF", editable: true, keepAs: "seeded-editable.pdf", ext: "pdf")
        try export(format: "Image", editable: nil, keepAs: "seeded-page.png", ext: "png")
        try export(format: "Nib Ink", editable: nil, keepAs: "seeded-page.json", ext: "json")
    }

    // MARK: Exports

    private func export(format: String, editable: Bool?, keepAs name: String, ext: String) throws {
        open("editor.share", first: "share.thisPage")
        app.element("share.thisPage").firstMatch.tap()
        XCTAssertTrue(app.element("export.sheet").waitForExistence(timeout: 5))
        app.element("export.format.\(format)").tap()
        settle(0.4)
        if let editable {
            let data = app.element("export.dataFormat")
            // The PDF data format row is under Show Options.
            if !data.waitForExistence(timeout: 2) { app.element("export.toggleOptions").tap(); settle(0.5) }
            XCTAssertTrue(data.waitForExistence(timeout: 5))
            data.tap()
            let row = app.element("export.dataFormat.\(editable ? "Editable" : "Flattened")")
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            row.tap()
            settle(0.4)
            let back = app.element("export.dataFormatBack")
            if back.exists { back.tap(); settle(0.4) }
        }
        app.element("export.confirm").tap()
        XCTAssertTrue(app.element("export.sheet").waitForNonExistence(timeout: 60), "the \(format) export did not finish")
        settle(0.5)
        let files = try FileManager.default.contentsOfDirectory(atPath: exportDir.path(percentEncoded: false))
        guard let file = files.first(where: { $0.hasSuffix("." + ext) }) else {
            return XCTFail("no .\(ext) file exported: \(files)")
        }
        let url = exportDir.appending(path: file)
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.size] as? Int) ?? 0
        print("[readers] exported \(name): \(size) bytes")
        XCTAssertGreaterThan(size, 500, "\(name) is empty")
        if let out = ProcessInfo.processInfo.environment["NIB_READERS_OUT"] {
            let dir = URL(filePath: out, directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: dir.appending(path: name))
            try FileManager.default.copyItem(at: url, to: dir.appending(path: name))
        }
        // The file stays: the Share menu's debug import reads the last Nib Ink export back.
    }

    // MARK: Helpers

    /// Block capitals as straight strokes, in fractions of the canvas: F, I, L, E, T, H.
    static func word(_ text: String, origin: (Double, Double), height h: Double, width w: Double, gap: Double)
        -> [[(Double, Double)]] {
        var out: [[(Double, Double)]] = []
        var x = origin.0
        let top = origin.1, bottom = origin.1 + h, mid = origin.1 + h / 2
        for c in text {
            switch c {
            case "F": out += [[(x, top), (x, bottom)], [(x, top), (x + w, top)], [(x, mid), (x + w * 0.8, mid)]]
            case "I": out += [[(x + w / 2, top), (x + w / 2, bottom)], [(x, top), (x + w, top)], [(x, bottom), (x + w, bottom)]]
            case "L": out += [[(x, top), (x, bottom)], [(x, bottom), (x + w, bottom)]]
            case "E": out += [[(x, top), (x, bottom)], [(x, top), (x + w, top)], [(x, mid), (x + w * 0.8, mid)],
                              [(x, bottom), (x + w, bottom)]]
            default: break
            }
            x += w + gap
        }
        // Each straight stroke gets a middle point, so the drag is a path, not a jump.
        return out.map { s in [s[0], ((s[0].0 + s[1].0) / 2, (s[0].1 + s[1].1) / 2), s[1]] }
    }

    private func launch() {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibTestHooks", "-NibAnyInput", "-NibCoaches", "off", "-NibNoPalmFilter",
                                "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>",
                                "-NibExportDirectory", exportDir.path(percentEncoded: false)]
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 20))
        app.element("library.new").tap()
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let name = app.element("newNotebook.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Readers")
        app.element("newNotebook.template.blank").tap()
        XCTAssertTrue(app.setSwitch("newNotebook.coverToggle", on: false))
        app.element("newNotebook.create").tap()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 20))
        waitForStatus("pages=1;")
        XCTAssertTrue(canvas.waitForExistence(timeout: 10))
        PathGesture.window = app.windows.firstMatch.frame
        settle(1)
    }

    private var canvas: XCUIElement { app.element("canvas.0") }
    private var status: String { (app.element("debug.status").value as? String) ?? "" }

    private func value(_ key: String) -> String {
        guard let r = status.range(of: "\(key)=") else { return "" }
        return String(status[r.upperBound...].prefix { $0 != ";" })
    }

    private func count(_ key: String) -> Int { Int(value(key).prefix { $0.isNumber }) ?? -1 }

    private func waitForStatus(_ fragment: String, _ message: String = "", timeout: TimeInterval = 10) {
        let predicate = NSPredicate(format: "value CONTAINS %@", fragment)
        let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: app.element("debug.status"))],
                                      timeout: timeout)
        XCTAssertEqual(result, .completed, "\(message) expected \(fragment), status is \(status)")
    }

    private func settle(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    private func point(_ x: Double, _ y: Double) -> CGPoint {
        let f = canvas.frame.intersection(app.windows.firstMatch.frame)
        return CGPoint(x: f.minX + f.width * x, y: f.minY + f.height * y)
    }

    private func key(_ k: String) {
        app.typeKey(k, modifierFlags: [])
        settle(0.4)
    }

    private func tapTool(_ id: String) {
        let b = app.element(id)
        if !b.waitForExistence(timeout: 2) || !b.isHittable { key("w") }
        XCTAssertTrue(b.waitForExistence(timeout: 5))
        b.tap()
        settle(0.5)
    }

    private func pen(_ type: String) {
        key("p")
        waitForStatus("tool=pen;")
        let pen = app.element("tool.pen")
        XCTAssertTrue(pen.waitForExistence(timeout: 5))
        pen.tap()
        let tile = app.element("penType.\(type)")
        if !tile.waitForExistence(timeout: 2) { pen.tap() }
        XCTAssertTrue(tile.waitForExistence(timeout: 5), "pen popover did not open")
        tile.tap()
        settle(0.4)
        app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
        settle(0.5)
        if tile.exists, tile.isHittable { pen.tap(); settle(0.5) }
    }

    private func draw(_ points: [CGPoint]) throws {
        let before = count("estrokes")
        try PathGesture.draw(points, duration: 0.5)
        let deadline = Date().addingTimeInterval(5)
        while count("estrokes") == before, Date() < deadline { settle(0.1) }
        settle(0.3)
    }

    private func selectEraserMode(_ mode: String) {
        let style = app.element("options.eraserMode")
        XCTAssertTrue(style.waitForExistence(timeout: 5))
        style.tap()
        let tile = app.element("eraserType.\(mode)")
        XCTAssertTrue(tile.waitForExistence(timeout: 5))
        tile.tap()
        app.closePopover(tile, tapAt: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.95)))
        settle(0.5)
    }

    /// Opens a system menu from `button` until `first` shows.
    private func open(_ button: String, first: String) {
        let b = app.element(button)
        XCTAssertTrue(b.waitForExistence(timeout: 5))
        b.tap()
        XCTAssertTrue(app.element(first).waitForExistence(timeout: 5), "the \(button) menu did not open")
        settle(0.4)
    }

    private func command(_ text: String) -> String {
        let field = app.element("debug.cmd")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let answer = app.element("debug.answer")
        let before = (answer.value as? String) ?? ""
        field.tap()
        field.typeText(text + "\n")
        let end = Date().addingTimeInterval(2)
        while ((answer.value as? String) ?? "") == before, Date() < end { settle(0.1) }
        return (answer.value as? String) ?? ""
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
