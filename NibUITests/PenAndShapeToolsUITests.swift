import XCTest

/// Pen tools and shapes, exercised like a user with real touch paths
/// (`PathGesture`): Draw Shape and Draw and Hold make clean shapes from hand-like strokes (slow, fast,
/// held), the eraser takes a shape's fill with its outline, the pen popover shows a sample stroke, the
/// Shapes Stroke Settings panel, the eraser's Advanced Settings and tape.
///
/// `NIB_SHOT_DIR` (environment) also writes each screenshot there as PNG.
@MainActor
class PenAndShapeToolsUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func launch(_ extra: [String] = []) {
        app = XCUIApplication.freshLibrary()
        // A fresh tool state: earlier runs leave tools and settings behind in UserDefaults.
        app.launchArguments += ["-NibTestHooks", "-NibAnyInput", "-NibAppearance", "dark", "-NibCoaches", "off",
                                "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>",
                                "-editorShapeTool", "<7b7d>"] + extra
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 20))
        app.element("library.new").tap()
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let name = app.element("newNotebook.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Shapes")
        app.element("newNotebook.template.grid").tap()
        // The cover is a real page 1; these tests draw on a single grid page.
        XCTAssertTrue(app.setSwitch("newNotebook.coverToggle", on: false))
        app.element("newNotebook.create").tap()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 20))
        waitForStatus("pages=1;")
        XCTAssertTrue(canvas.waitForExistence(timeout: 10))
        PathGesture.window = app.windows.firstMatch.frame
        settle(1)
    }

    var canvas: XCUIElement { app.element("canvas.0") }
    var status: String { (app.element("debug.status").value as? String) ?? "" }

    func value(_ key: String) -> String {
        guard let r = status.range(of: "\(key)=") else { return "" }
        return String(status[r.upperBound...].prefix { $0 != ";" })
    }

    func count(_ key: String) -> Int { Int(value(key).prefix { $0.isNumber }) ?? -1 }

    func waitForStatus(_ fragment: String, _ message: String = "", timeout: TimeInterval = 10) {
        let predicate = NSPredicate(format: "value CONTAINS %@", fragment)
        let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: app.element("debug.status"))],
                                      timeout: timeout)
        XCTAssertEqual(result, .completed, "\(message) expected \(fragment), status is \(status)")
    }

    func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    func shot(_ name: String) {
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

    /// A box on the page in window points: `x`, `y` and size as fractions of the canvas on screen.
    /// Dark pixels of the canvas inside `r` (screen points) and 12 pt around it: the shape's ink only, not the
    /// Draw Shape hint toast or other chrome over the canvas (the toast's text was counted as outline).
    func shapePixels(_ r: CGRect) -> Int {
        let shot = app.windows.firstMatch.screenshot().image
        guard let cg = shot.cgImage else { return 0 }
        let k = CGFloat(cg.width) / app.windows.firstMatch.frame.width
        let area = r.insetBy(dx: -12, dy: -12).intersection(canvas.frame)
        let px = CGRect(x: area.minX * k, y: area.minY * k, width: area.width * k, height: area.height * k).integral
        return cg.cropping(to: px).map { Self.darkPixels(UIImage(cgImage: $0)) } ?? 0
    }

    func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> CGRect {
        let f = canvas.frame.intersection(app.windows.firstMatch.frame)
        return CGRect(x: f.minX + f.width * x, y: f.minY + f.height * y, width: f.width * w, height: f.height * h)
    }

    /// A square box: `size` is a fraction of the canvas width.
    func square(_ x: Double, _ y: Double, _ size: Double) -> CGRect {
        let r = box(x, y, size, 0)
        return CGRect(x: r.minX, y: r.minY, width: r.width, height: r.width)
    }

    func key(_ k: String) {
        app.typeKey(k, modifierFlags: [])
        settle(0.4)
    }

    func undo() {
        app.typeKey("z", modifierFlags: .command)
        settle(0.5)
    }

    /// Draws `points` and waits until the stroke count moved; returns the snap the editor reported.
    @discardableResult
    func draw(_ points: [CGPoint], duration: Double, hold: Double = 0) throws -> String {
        let before = count("strokes")
        try PathGesture.draw(points, duration: duration, hold: hold)
        let deadline = Date().addingTimeInterval(5)
        while count("strokes") == before, Date() < deadline { settle(0.1) }
        settle(0.3)
        return value("snap")
    }

    // MARK: Draw Shape

    func testDrawShapeSnapsEveryShape() throws {
        launch()
        key("d")
        waitForStatus("tool=drawShape;")
        let cases: [(String, [CGPoint], String)] = [
            ("line", Outlines.line(box(0.1, 0.1, 0, 0).origin, box(0.4, 0.14, 0, 0).origin), "line"),
            ("rectangle", Outlines.rectangle(box(0.1, 0.2, 0.25, 0.12)), "rectangle"),
            ("circle", Outlines.ellipse(square(0.5, 0.2, 0.25)), "circle"),
            ("triangle", Outlines.triangle(box(0.1, 0.42, 0.25, 0.14)), "triangle"),
            ("ellipse", Outlines.ellipse(box(0.5, 0.5, 0.35, 0.12)), "ellipse"),
            ("arrow", Outlines.arrow(from: box(0.1, 0.7, 0, 0).origin, to: box(0.45, 0.66, 0, 0).origin), "arrow"),
        ]
        for (name, points, expected) in cases {
            for (speed, duration) in [("slow", 1.6), ("fast", 0.35)] {
                let snap = try draw(points, duration: duration)
                XCTAssertTrue(snap.hasPrefix(expected), "Draw Shape \(name) \(speed): snap=\(snap)")
                shot("w15a-drawshape-\(name)-\(speed)")
                undo()
            }
        }
        // All of them at once for the report.
        for (_, points, _) in cases { try draw(points, duration: 0.8) }
        shot("w15a-drawshape-all")
    }

    func testDrawShapeDashedAndDotted() throws {
        launch()
        key("d")
        waitForStatus("tool=drawShape;")
        // Draw Shape's Stroke Settings: tap the selected thickness again.
        let width = app.element("options.width.1")
        XCTAssertTrue(width.waitForExistence(timeout: 5))
        width.tap()
        if !app.element("stroke.dashed").waitForExistence(timeout: 2) { width.tap() }
        XCTAssertTrue(app.element("stroke.dashed").waitForExistence(timeout: 5))
        app.element("stroke.dashed").tap()
        settle(0.3)
        XCTAssertEqual(app.element("stroke.dashed").value as? String, "1")
        shot("w15a-drawshape-stroke-settings-dashed")
        app.element("canvas.0").coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.9)).tap()
        settle(0.5)
        let before = count("strokes")
        try draw(Outlines.rectangle(box(0.1, 0.2, 0.3, 0.15)), duration: 1)
        XCTAssertTrue(value("snap").hasPrefix("rectangle"), "snap=\(value("snap"))")
        XCTAssertGreaterThan(count("strokes") - before, 20, "a dashed rectangle is many short strokes")
        // One undo step takes every dash.
        undo()
        XCTAssertEqual(count("strokes"), before)
        app.typeKey("z", modifierFlags: [.command, .shift])
        settle(0.5)
        width.tap()
        if !app.element("stroke.dotted").waitForExistence(timeout: 2) { width.tap() }
        app.element("stroke.dotted").tap()
        app.element("canvas.0").coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.9)).tap()
        settle(0.5)
        try draw(Outlines.ellipse(square(0.5, 0.2, 0.25)), duration: 1)
        XCTAssertTrue(value("snap").hasPrefix("circle"), "snap=\(value("snap"))")
        shot("w15a-drawshape-dashed-dotted")
    }

    // MARK: Draw and Hold

    func testDrawAndHoldSnapsHeldShapesOnly() throws {
        launch()
        key("p")
        waitForStatus("tool=pen;")
        let cases: [(String, [CGPoint], String)] = [
            ("line", Outlines.line(box(0.1, 0.1, 0, 0).origin, box(0.45, 0.16, 0, 0).origin), "line"),
            ("rectangle", Outlines.rectangle(box(0.1, 0.22, 0.25, 0.12)), "rectangle"),
            ("circle", Outlines.ellipse(square(0.5, 0.2, 0.25)), "circle"),
            ("triangle", Outlines.triangle(box(0.1, 0.42, 0.25, 0.14)), "triangle"),
            ("arrow", Outlines.arrow(from: box(0.1, 0.7, 0, 0).origin, to: box(0.45, 0.66, 0, 0).origin), "arrow"),
        ]
        for (name, points, expected) in cases {
            // Not held: stays as drawn.
            let free = try draw(points, duration: 0.8)
            XCTAssertTrue(free.hasPrefix("none"), "\(name) without a hold snapped: \(free)")
            undo()
            for (speed, duration, hold) in [("slow", 1.6, 1.0), ("fast", 0.35, 0.95), ("long-hold", 0.8, 1.5)] {
                let snap = try draw(points, duration: duration, hold: hold)
                XCTAssertTrue(snap.hasPrefix(expected), "Draw and Hold \(name) \(speed): snap=\(snap)")
                shot("w15a-hold-\(name)-\(speed)")
                undo()
            }
        }
        for (_, points, _) in cases { try draw(points, duration: 0.8, hold: 1.0) }
        shot("w15a-hold-all")
    }

    // MARK: Erasing a shape's fill

    func testEraserTakesFillWithOutline() throws {
        launch()
        key("d")
        waitForStatus("tool=drawShape;")
        let r = box(0.15, 0.2, 0.3, 0.18)
        try draw(Outlines.rectangle(r), duration: 1)
        waitForStatus("fills=1;")
        shot("w15a-fill-before-erase")
        let outline = shapePixels(r)
        XCTAssertGreaterThan(outline, 200, "the outline is not drawn")
        // Stroke eraser across the outline's left side.
        key("e")
        waitForStatus("tool=eraser;")
        selectEraserMode("stroke")
        let before = count("strokes")
        try PathGesture.draw([CGPoint(x: r.minX - 20, y: r.midY), CGPoint(x: r.minX + 20, y: r.midY + 4)], duration: 0.4)
        settle(1)
        XCTAssertEqual(count("strokes"), before - 1, status)
        waitForStatus("fills=0;", "the fill stayed after its outline was erased")
        shot("w15a-fill-erased-with-outline")
        undo()
        waitForStatus("fills=1;", "undo did not bring the fill back")
        XCTAssertEqual(count("strokes"), before, "undo did not bring the outline back in the same step")
        settle(0.5)
        shot("w15a-fill-undo-1")
        XCTAssertGreaterThan(shapePixels(r), outline / 2, "undo: the outline is in the model but not drawn: \(status)")
        // Stroke eraser over the fill alone (inside the shape): the shape goes, outline included.
        try PathGesture.draw([CGPoint(x: r.midX - 10, y: r.midY), CGPoint(x: r.midX + 10, y: r.midY + 3)], duration: 0.3)
        settle(1)
        waitForStatus("fills=0;", "the eraser passing over the fill left it")
        XCTAssertEqual(count("strokes"), before - 1, "the outline should go with its fill: \(status)")
        undo()
        waitForStatus("fills=1;")
        XCTAssertEqual(count("strokes"), before)
        settle(0.5)
        XCTAssertGreaterThan(shapePixels(r), outline / 2, "undo: the outline is in the model but not drawn")
        shot("w15a-fill-undo-2")
        // Standard (pixel) eraser over the fill: the fill goes, the outline it did not cross stays.
        selectEraserMode("standard")
        shot("w15a-fill-standard-selected")
        try PathGesture.draw([CGPoint(x: r.midX - 10, y: r.midY), CGPoint(x: r.midX + 10, y: r.midY + 3)], duration: 0.3)
        settle(1)
        waitForStatus("fills=0;", "the pixel eraser over the fill left it")
        XCTAssertEqual(count("strokes"), before)
        settle(0.5)
        XCTAssertGreaterThan(shapePixels(r), outline / 2, "the pixel eraser took the outline it did not cross")
        shot("w15a-fill-pixel-erased")
    }

    func selectEraserMode(_ mode: String) {
        let style = app.element("options.eraserMode")
        XCTAssertTrue(style.waitForExistence(timeout: 5))
        style.tap()
        let tile = app.element("eraserType.\(mode)")
        XCTAssertTrue(tile.waitForExistence(timeout: 5))
        tile.tap()
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.95)).tap()
        settle(0.5)
        if app.element("eraserType.\(mode)").exists {
            app.element("canvas.0").coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.95)).tap()
            settle(0.5)
        }
    }

    // MARK: Pen preview

    func testPenPreviewShowsEveryPenType() throws {
        launch()
        key("p")
        waitForStatus("tool=pen;")
        let pen = app.element("tool.pen")
        XCTAssertTrue(pen.waitForExistence(timeout: 5))
        pen.tap()
        if !app.element("popover.preview").waitForExistence(timeout: 2) { pen.tap() }
        let preview = app.element("popover.preview")
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        for type in ["fountain", "ball", "brush"] {
            app.element("penType.\(type)").tap()
            settle(0.6)
            let image = app.element("popover.preview").screenshot().image
            XCTAssertGreaterThan(Self.brightPixels(image), 150, "\(type) preview is empty")
            shot("w15a-pen-preview-\(type)")
        }
    }

    // MARK: The tool row's Writing button follows the pen

    /// The Writing button kept the fountain pen after the ball pen was selected. The tool row's Writing
    /// button shows the selected pen type (fountain, ball, brush), the pencil and the highlighter, once the pen
    /// popover has closed; after the eraser, Writing goes back to the highlighter and shows it again.
    func testWritingButtonFollowsThePen() throws {
        launch()
        key("p")
        waitForStatus("tool=pen;")
        let writing = app.element("tool.writing")
        let pen = app.element("tool.pen")
        XCTAssertTrue(writing.waitForExistence(timeout: 5))
        func glyph() -> [UInt8] { Self.rgba(writing.screenshot().image) }
        var glyphs: [String: [UInt8]] = [:]
        for type in ["fountain", "ball", "brush"] {
            let tile = app.element("penType.\(type)")
            if !tile.exists {
                pen.tap()
                if !tile.waitForExistence(timeout: 2) { pen.tap() }
            }
            XCTAssertTrue(tile.waitForExistence(timeout: 5), "the pen popover did not open for \(type)")
            tile.tap()
            settle(0.4)
            // Close the popover with a tap on the toolbar's empty left end (nothing draws).
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.97)).tap()
            settle(0.6)
            XCTAssertFalse(app.element("popover.penType").exists, "the pen popover stayed open after \(type)")
            glyphs[type] = glyph()
        }
        for tool in ["pencil", "highlighter"] {
            app.element("tool.\(tool)").tap()
            settle(0.6)
            glyphs[tool] = glyph()
        }
        let names = glyphs.keys.sorted()
        for (i, a) in names.enumerated() {
            for b in names[(i + 1)...] {
                XCTAssertGreaterThan(Self.differentPixels(glyphs[a]!, glyphs[b]!), 20,
                                     "the Writing button looks the same for \(a) and \(b)")
            }
        }
        key("e")
        waitForStatus("tool=eraser;")
        writing.tap()
        waitForStatus("tool=highlighter;")
        settle(0.6)
        XCTAssertLessThan(Self.differentPixels(glyph(), glyphs["highlighter"]!), 20,
                          "back from the eraser, the Writing button does not show the highlighter")
        shot("p2-writing-button")
    }

    /// The image's RGBA bytes.
    static func rgba(_ image: UIImage) -> [UInt8] {
        guard let cg = image.cgImage else { return [] }
        let w = cg.width, h = cg.height
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return data
    }

    /// Pixels whose colour differs by more than 40 in a channel (all of them when the sizes differ).
    static func differentPixels(_ a: [UInt8], _ b: [UInt8]) -> Int {
        guard a.count == b.count else { return max(a.count, b.count) / 4 }
        var n = 0
        for i in stride(from: 0, to: a.count, by: 4)
        where abs(Int(a[i]) - Int(b[i])) > 40 || abs(Int(a[i + 1]) - Int(b[i + 1])) > 40 || abs(Int(a[i + 2]) - Int(b[i + 2])) > 40 {
            n += 1
        }
        return n
    }

    /// Near-black pixels (ink on the light page; the grid is light).
    static func darkPixels(_ image: UIImage) -> Int {
        guard let cg = image.cgImage else { return 0 }
        let w = cg.width, h = cg.height
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var n = 0
        for i in stride(from: 0, to: data.count, by: 4) where data[i] < 80 && data[i + 1] < 80 && data[i + 2] < 80 { n += 1 }
        return n
    }

    /// Pixels clearly lighter than the dark popover (the white sample stroke).
    static func brightPixels(_ image: UIImage) -> Int {
        guard let cg = image.cgImage else { return 0 }
        let w = cg.width, h = cg.height
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var n = 0
        for i in stride(from: 0, to: data.count, by: 4) where data[i] > 150 && data[i + 1] > 150 && data[i + 2] > 150 { n += 1 }
        return n
    }

    // MARK: Shapes Stroke Settings

    func testShapesStrokeSettingsPanel() throws {
        launch()
        key("s")
        let button = app.element("shapeTool.thickness")
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        button.tap()
        let panel = app.element("popover.shapeStroke")
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        settle(0.6)
        // Fits on one screen: every row visible, the last arrowhead above the screen's bottom.
        let last = app.element("shapeStroke.end.filled")
        XCTAssertTrue(last.isHittable, "the arrowheads do not fit")
        XCTAssertLessThan(last.frame.maxY, app.windows.firstMatch.frame.maxY)
        // Attached: the panel's top is right under the button.
        XCTAssertLessThan(abs(panel.frame.minY - button.frame.maxY), 30, "panel \(panel.frame) button \(button.frame)")
        shot("w15a-shapes-stroke-settings")
        app.element("shapeStroke.dashed").tap()
        app.element("shapeStroke.end.open").tap()
        app.element("shapeStroke.rounded").tap()
        let slider = app.element("shapeStroke.width")
        slider.adjust(toNormalizedSliderPosition: 0.4)
        settle(0.4)
        XCTAssertEqual(app.element("shapeStroke.dashed").value as? String, "1")
        XCTAssertEqual(app.element("shapeStroke.end.open").value as? String, "1")
        shot("w15a-shapes-stroke-settings-changed")
        // Close and draw a dashed AutoShape rectangle and a line with an open end head.
        // Close it with a tap beside the page (the panel covers the page's right side).
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.85)).tap()
        settle(0.6)
        XCTAssertFalse(app.element("popover.shapeStroke").exists, "the panel did not close")
        try PathGesture.draw(Outlines.rectangle(box(0.1, 0.25, 0.3, 0.15)), duration: 1)
        settle(1)
        waitForStatus("shapes=1;")
        try PathGesture.draw(Outlines.line(box(0.5, 0.3, 0, 0).origin, box(0.85, 0.36, 0, 0).origin), duration: 0.8)
        settle(1)
        waitForStatus("shapes=2;")
        shot("w15a-shapes-dashed-and-arrow")
    }

    // MARK: Eraser Advanced Settings

    func testEraserAdvancedSettingsWork() throws {
        launch()
        // Pen and highlighter strokes.
        key("p")
        try draw([box(0.1, 0.15, 0, 0).origin, box(0.5, 0.17, 0, 0).origin], duration: 0.5)
        key("h")
        try draw([box(0.1, 0.25, 0, 0).origin, box(0.5, 0.27, 0, 0).origin], duration: 0.5)
        let strokes = count("strokes")
        XCTAssertEqual(strokes, 2)
        key("e")
        selectEraserMode("stroke")
        let options = app.element("options.eraserOptions")
        options.tap()
        XCTAssertTrue(app.element("eraser.filter.highlighter").waitForExistence(timeout: 5))
        shot("w15a-eraser-advanced")
        // Highlighter off: the eraser leaves highlighter ink.
        app.element("eraser.filter.highlighter").tap()
        settle(0.3)
        XCTAssertTrue(app.element("eraser.filter.selectAll").isEnabled)
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.95)).tap()
        settle(0.5)
        try PathGesture.draw([box(0.3, 0.1, 0, 0).origin, box(0.31, 0.32, 0, 0).origin], duration: 0.5)
        settle(1)
        XCTAssertEqual(count("strokes"), 1, "the filter should keep the highlighter stroke: \(status)")
        // Select all turns every tool back on.
        options.tap()
        app.element("eraser.filter.selectAll").tap()
        settle(0.3)
        XCTAssertEqual(app.element("eraser.filter.highlighter").value as? String, "1")
        // Auto-Deselect: after erasing, back to the tool used before.
        app.element("eraser.autoDeselect").tap()
        settle(0.3)
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.95)).tap()
        settle(0.5)
        try PathGesture.draw([box(0.3, 0.1, 0, 0).origin, box(0.31, 0.32, 0, 0).origin], duration: 0.5)
        settle(1)
        XCTAssertEqual(count("strokes"), 0)
        waitForStatus("tool=highlighter;", "Auto-Deselect did not go back to the highlighter")
        // Clear Page: one undo step.
        key("p")
        try draw([box(0.1, 0.5, 0, 0).origin, box(0.5, 0.52, 0, 0).origin], duration: 0.5)
        key("e")
        options.tap()
        XCTAssertTrue(app.element("eraser.clearPage").waitForExistence(timeout: 5))
        app.element("eraser.clearPage").tap()
        settle(1)
        XCTAssertEqual(count("strokes"), 0)
        undo()
        XCTAssertEqual(count("strokes"), 1)
    }

    // MARK: Tape

    func testTapeFollowsThePathAndStraightIsAnOption() throws {
        launch()
        key("a")
        waitForStatus("tool=tape;")
        let r = box(0.1, 0.2, 0.4, 0.2)
        let wave = (0...40).map { i -> CGPoint in
            let t = Double(i) / 40
            return CGPoint(x: r.minX + r.width * t, y: r.midY + sin(t * .pi * 2) * r.height / 2)
        }
        try PathGesture.draw(wave, duration: 1.2)
        settle(1)
        waitForStatus("tape=1;")
        shot("w15a-tape-curved-default")
        // Straight Tape is an option in the tape popover (off by default).
        let tool = app.element("tool.tape")
        XCTAssertTrue(tool.waitForExistence(timeout: 5))
        tool.tap()
        if !app.element("tape.straight").waitForExistence(timeout: 2) { tool.tap() }
        let straight = app.element("tape.straight")
        XCTAssertTrue(straight.waitForExistence(timeout: 5))
        XCTAssertEqual(straight.value as? String, "0", "Straight Tape should be off by default")
        straight.tap()
        settle(0.3)
        XCTAssertEqual(straight.value as? String, "1")
        shot("w15a-tape-popover-straight-on")
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.85)).tap()
        settle(0.6)
        // A slow wave: the host takes a screenshot mid-stroke (marker file) to show the live preview.
        let r2 = box(0.1, 0.55, 0.6, 0.2)
        let wave2 = (0...40).map { i -> CGPoint in
            let t = Double(i) / 40
            return CGPoint(x: r2.minX + r2.width * t, y: r2.midY + sin(t * .pi * 2) * r2.height / 2)
        }
        if let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] {
            try? Data().write(to: URL(filePath: dir).appending(path: "w15a-tape-marker"))
        }
        try PathGesture.draw(wave2, duration: 4, hold: 1)
        settle(1)
        waitForStatus("tape=2;")
        shot("w15a-tape-straight-option")
    }
}
