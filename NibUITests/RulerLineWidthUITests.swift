import XCTest

/// The ruler thinned lines. Now a line drawn along the ruler stays as
/// wide as it was while drawing. Real finger paths; widths in screen pixels.
@MainActor
final class RulerLineWidthUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    private func launch() {
        app = XCUIApplication.freshLibrary()
        // A ruler turned to an odd angle, centred (no saved centre): the synthetic two-finger rotate misses the
        // band when a saved centre puts it elsewhere.
        app.launchArguments += ["-ruler.angle", "23", "-ruler.center", "none"]
        app.launchArguments += ["-NibTestHooks", "-NibAnyInput", "-NibCoaches", "off", "-NibNoPalmFilter",
                                "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>"]
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 20))
        app.element("library.new").tap()
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let name = app.element("newNotebook.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("S5")
        // A plain page: no grid lines in the pixel measurements.
        app.element("newNotebook.template.blank").tap()
        XCTAssertTrue(app.setSwitch("newNotebook.coverToggle", on: false))
        app.element("newNotebook.create").tap()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 20))
        waitForStatus("pages=1;")
        XCTAssertTrue(canvas.waitForExistence(timeout: 10))
        PathGesture.window = app.windows.firstMatch.frame
        settle(1)
    }

    // MARK: Line along the ruler

    /// A line along the turned ruler with the brush pen (Nib Ink): one Nib Ink stroke, as thick after the
    /// lift as the line's width and even along its length. Before the fix it was a PencilKit fountain pen
    /// stroke with its nib along the line: a hairline after the lift.
    func testRulerLineKeepsItsWidthOnNibInk() throws {
        launch()
        try rulerLine()
    }

    private func rulerLine() throws {
        pen("brush")
        waitForStatus("engine=nib;")
        key("r")
        let ruler = app.element("ruler")
        XCTAssertTrue(ruler.waitForExistence(timeout: 5), "no ruler")
        // The angle readout shows only while turning and a moment after: none at rest.
        settle(2)
        let angleText = (ruler.value as? String) ?? ""
        let deg = Double(angleText.split(separator: " ").first ?? "0") ?? 0
        XCTAssertEqual(deg, 23, accuracy: 0.5, "the ruler did not start at 23 degrees")
        let stack = app.element("editor.pageStack").frame
        let mid = CGPoint(x: stack.midX, y: stack.midY)
        // The dial (alpha 0 still "exists" for XCUITest): its red direction marks near the ruler's centre.
        XCTAssertEqual(redPixels(near: mid), 0, "an angle readout on the ruler at rest")
        let a = deg * .pi / 180
        let dir = CGVector(dx: cos(a), dy: -sin(a)), normal = CGVector(dx: sin(a), dy: cos(a))
        let off: CGFloat = 64 + 14
        let s0 = CGPoint(x: mid.x - 220 * dir.dx + off * normal.dx, y: mid.y - 220 * dir.dy + off * normal.dy)
        let s1 = CGPoint(x: mid.x + 160 * dir.dx + (off - 8) * normal.dx, y: mid.y + 160 * dir.dy + (off - 8) * normal.dy)
        let engineBefore = count("estrokes"), allBefore = count("strokes")
        try PathGesture.draw([s0, s1], duration: 0.6)
        settle(1)
        app.element("debug.refresh").tap()
        settle(0.3)
        XCTAssertEqual(count("strokes"), allBefore + 1, "the ruler line was not added: \(status)")
        XCTAssertEqual(count("estrokes"), engineBefore + 1, "Nib Ink line: \(status)")
        // One undo step takes the line away, redo brings it back.
        undo()
        XCTAssertEqual(count("strokes"), allBefore, "undo: \(status)")
        XCTAssertEqual(count("estrokes"), engineBefore, "undo: \(status)")
        app.typeKey("z", modifierFlags: [.command, .shift])
        settle(0.8)
        app.element("debug.refresh").tap()
        settle(0.3)
        XCTAssertEqual(count("strokes"), allBefore + 1, "redo: \(status)")
        XCTAssertEqual(count("estrokes"), engineBefore + 1, "redo: \(status)")
        key("r")
        settle(0.5)
        shot("s5-ruler-line-nib")
        // Thickness across the line at five places along it, in screen points (ruler hidden).
        let image = app.windows.firstMatch.screenshot().image
        var widths: [Double] = []
        for f in [0.15, 0.3, 0.5, 0.7, 0.85] {
            // The line lies on the ruler's edge; find it along the normal near the drawn path.
            let c = CGPoint(x: s0.x + (s1.x - s0.x) * f, y: s0.y + (s1.y - s0.y) * f)
            widths.append(thickness(image, at: c, normal: normal))
        }
        print("[s5] nib angle \(deg) widths \(widths)")
        let thin = widths.min() ?? 0, thick = widths.max() ?? 0
        // Nib Ink lines measure 3.25 to 3.9 pt at this zoom.
        XCTAssertGreaterThan(thin, 2.5, "a hairline after the lift: \(widths)")
        XCTAssertLessThan(thick / max(thin, 0.01), 1.35, "uneven along the line: \(widths)")
    }

    // MARK: Helpers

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

    private func key(_ k: String) {
        app.typeKey(k, modifierFlags: [])
        settle(0.4)
    }

    private func undo() {
        app.typeKey("z", modifierFlags: .command)
        settle(0.8)
        app.element("debug.refresh").tap()
        settle(0.3)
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
        settle(0.4)
    }

    /// One straight eraser drag; waits for the model (the erase lands 0.12 s after the lift).
    private func erase(from a: CGPoint, to b: CGPoint) throws {
        let before = status
        try PathGesture.draw([a, b], duration: 0.6)
        let deadline = Date().addingTimeInterval(5)
        while status == before, Date() < deadline { settle(0.1) }
        settle(0.8)
        app.element("debug.refresh").tap()
        settle(0.3)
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

    /// Screen points per page point (the stack's baked scale; zoom shortcuts bake at once).
    private func scale() -> Double {
        let a = command("scale")
        guard let r = a.range(of: "scale=") else { XCTFail("scale: \(a)"); return 1 }
        return Double(a[r.upperBound...].prefix { $0 != ";" }) ?? 1
    }

    private func inkLength() -> Double {
        let answer = command("elength")
        guard let r = answer.range(of: "elen=") else { XCTFail("elength: \(answer)"); return -1 }
        return Double(answer[r.upperBound...].prefix { $0 != ";" }) ?? -1
    }

    private func selectEraserMode(_ mode: String) {
        let style = app.element("options.eraserMode")
        XCTAssertTrue(style.waitForExistence(timeout: 5))
        style.tap()
        let tile = app.element("eraserType.\(mode)")
        XCTAssertTrue(tile.waitForExistence(timeout: 5))
        tile.tap()
        closePopover(tile)
    }

    private func selectSize(_ slot: Int) {
        let b = app.element("options.eraserSize.\(slot)")
        XCTAssertTrue(b.waitForExistence(timeout: 5), "no eraser size slot \(slot)")
        b.tap()
        settle(0.5)
    }

    private func closePopover(_ inside: XCUIElement) {
        // C2: one tap, then wait until the popover is gone (a second tap would land on the page while it closes).
        app.closePopover(inside, tapAt: app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.95)))
        settle(0.5)
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    // MARK: Pixels (window screenshot; dark = ink, the page is light)

    @MainActor private struct Pixels {
        let w: Int, h: Int, data: [UInt8], scale: Double
        /// The window's height when the image is the portrait screen and the window landscape (XCUITest
        /// screenshots of a landscape window come back in portrait, as PathGesture's synthesizer space).
        let turnedHeight: Double?
        init(_ image: UIImage) {
            let cg = image.cgImage!
            w = cg.width; h = cg.height
            var d = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = CGContext(data: &d, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            ctx?.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            data = d
            // The pixel buffer is the portrait screen even when `image.size` (which applies the image's
            // orientation) reads landscape.
            let window = PathGesture.window
            scale = Double(max(cg.width, cg.height)) / Double(max(window.width, window.height))
            turnedHeight = window.width > window.height && cg.width < cg.height ? Double(window.height) : nil
        }
        /// The dial's red (227, 51, 61) at a point (window points).
        func isRed(_ wx: Double, _ wy: Double) -> Bool {
            let (x, y) = turnedHeight.map { ($0 - wy, wx) } ?? (wx, wy)
            let px = Int(x * scale), py = Int(y * scale)
            guard px >= 0, py >= 0, px < w, py < h else { return false }
            let i = (py * w + px) * 4
            return data[i] > 180 && data[i + 1] < 120 && data[i + 2] < 120
        }
        /// Darkness 0 (white) to 255 (black) at a point (window points).
        func dark(_ wx: Double, _ wy: Double) -> Int {
            let (x, y) = turnedHeight.map { ($0 - wy, wx) } ?? (wx, wy)
            let px = Int(x * scale), py = Int(y * scale)
            guard px >= 0, py >= 0, px < w, py < h else { return 0 }
            let i = (py * w + px) * 4
            return 255 - (Int(data[i]) + Int(data[i + 1]) + Int(data[i + 2])) / 3
        }
    }

    /// Pixels of the dial's red direction marks within 40 pt of `c` (window points), at 1 pt steps.
    private func redPixels(near c: CGPoint) -> Int {
        let p = Pixels(app.windows.firstMatch.screenshot().image)
        var n = 0
        for dy in stride(from: -40.0, through: 40, by: 0.5) {
            for dx in stride(from: -40.0, through: 40, by: 0.5) {
                if p.isRed(Double(c.x) + dx, Double(c.y) + dy) { n += 1 }
            }
        }
        return n
    }

    /// Ink thickness across a line at `c` along `normal`, screen points: the dark run (above half dark)
    /// nearest `c` within 30 pt.
    private func thickness(_ image: UIImage, at c: CGPoint, normal: CGVector) -> Double {
        let p = Pixels(image)
        let step = 0.25 / p.scale
        var runs: [(start: Double, end: Double)] = []
        var t = -30.0, inRun = false, start = 0.0
        while t <= 30 {
            let d = p.dark(Double(c.x) + t * Double(normal.dx), Double(c.y) + t * Double(normal.dy)) > 128
            if d, !inRun { inRun = true; start = t }
            if !d, inRun { inRun = false; runs.append((start, t)) }
            t += step
        }
        if inRun { runs.append((start, t)) }
        guard let best = runs.min(by: { min(abs($0.start), abs($0.end)) < min(abs($1.start), abs($1.end)) }) else { return 0 }
        return best.end - best.start
    }
}
