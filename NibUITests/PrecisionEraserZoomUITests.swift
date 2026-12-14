import XCTest

/// The Precision eraser erased a bigger area than it showed. Now the
/// Precision eraser cuts its circle on screen at any zoom. Real finger paths; widths in screen pixels.
@MainActor
final class PrecisionEraserZoomUITests: XCTestCase {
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
        app.launchArguments += ["-NibTestHooks", "-NibAnyInput", "-NibCoaches", "off", "-NibNoPalmFilter",
                                "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>"]
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 20))
        app.element("library.new").tap()
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let name = app.element("newNotebook.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("S4")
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

    // MARK: Precision eraser width

    /// Zoomed in (2.66x), a straight Precision pass across a ball pen line leaves a gap
    /// as wide as the eraser's size on screen (25 and 100 pt for small and large), for the
    /// smallest and the largest slot; zoomed out again the same slot cuts the same width on screen. Before
    /// the fix the cut was the size at fit zoom, so it grew with the zoom (2.44 times at this zoom), and the
    /// slots were 18, 32, 56 pt. The circle shows while the finger rests and goes at the lift.
    func testPrecisionCutIsTheEraserSizeOnScreenWhenZoomed() throws {
        launch()
        pen("ball")
        waitForStatus("engine=nib;")
        let fitScale = scale()
        // Cmd = four times: 1.25^4 = 2.44 times fit.
        for _ in 0..<4 { app.typeKey("=", modifierFlags: .command); settle(0.4) }
        settle(1)
        let zoomed = scale()
        XCTAssertGreaterThan(zoomed, 2 * fitScale, "did not zoom in: \(fitScale) -> \(zoomed)")
        let w = app.windows.firstMatch.frame
        let rows: [CGFloat] = [w.midY - 120, w.midY + 40]
        for y in rows { try draw([CGPoint(x: w.midX - 260, y: y), CGPoint(x: w.midX + 260, y: y)]) }
        XCTAssertEqual(count("estrokes"), 2, status)
        key("e")
        waitForStatus("tool=eraser;")
        selectEraserMode("precision")
        var results: [String] = []
        for (slot, size, row, dx) in [(0, 25.0, 0, -120.0), (2, 100.0, 1, 120.0)] {
            selectSize(slot)
            let x = w.midX + dx, y = rows[row]
            let before = inkLength()
            try erase(from: CGPoint(x: x, y: y - 90), to: CGPoint(x: x, y: y + 90))
            let removed = (before - inkLength()) * zoomed
            let gap = inkGap(row: y, around: x)
            results.append(String(format: "slot %d: gap %.1f pt, removed centre line %.1f pt on screen", slot, gap, removed))
            shot("s4-precision-zoomed-slot\(slot)")
            XCTAssertEqual(gap, size, accuracy: 1.5, "slot \(slot) at \(zoomed / fitScale)x: \(results)")
        }
        print("[s4] zoom \(zoomed / fitScale)x " + results.joined(separator: "; "))
        // Undo and redo of the last cut: one step each, the line comes back whole and goes again. Since #79 a
        // Precision cut masks its stroke instead of splitting it, so the stroke count stays; the masks tell
        // (`emasked`: masked strokes, `evis`: the centre line left visible).
        let cut = inkMasks()
        undo()
        let undone = inkMasks()
        XCTAssertEqual(undone.masked, cut.masked - 1, "undo: \(command("elength")) \(status)")
        XCTAssertGreaterThan(undone.visible, cut.visible + 20, "undo did not bring the line back: \(command("elength"))")
        app.typeKey("z", modifierFlags: [.command, .shift])
        settle(0.8)
        app.element("debug.refresh").tap()
        settle(0.3)
        let redone = inkMasks()
        XCTAssertEqual(redone.masked, cut.masked, "redo: \(command("elength")) \(status)")
        XCTAssertEqual(redone.visible, cut.visible, accuracy: 0.5, "redo did not cut again: \(command("elength"))")

        // Back to fit: the 25 pt slot cuts 25 pt on screen there too.
        app.typeKey("9", modifierFlags: .command)
        settle(1)
        XCTAssertEqual(scale(), fitScale, accuracy: 0.01)
        key("p")
        waitForStatus("tool=pen;")
        let y = w.midY + 200
        try draw([CGPoint(x: w.midX - 200, y: y), CGPoint(x: w.midX + 200, y: y)])
        key("e")
        waitForStatus("tool=eraser;")
        selectSize(0)
        try erase(from: CGPoint(x: w.midX, y: y - 60), to: CGPoint(x: w.midX, y: y + 60))
        let gap = inkGap(row: y, around: w.midX)
        print(String(format: "[s4] fit gap %.1f pt", gap))
        shot("s4-precision-fit")
        XCTAssertEqual(gap, 25, accuracy: 1.5, "slot 0 at fit")
        try circleWhileTouching(row: y, x: w.midX + 150)
    }

    /// The circle during a pass and after it (XCUITest's synthesizer returns only after the lift, so the app
    /// reports it: `debug.cmd eraserring`): it showed at every move, the slot's size (medium, 50 pt), and is
    /// gone after the lift. A screenshot right after the call is kept as a look check.
    private func circleWhileTouching(row y: CGFloat, x: CGFloat) throws {
        selectSize(1)
        let before = ring()
        try PathGesture.draw([CGPoint(x: x, y: y - 60), CGPoint(x: x, y: y + 60)], duration: 0.4, hold: 1)
        let a = XCTAttachment(image: app.windows.firstMatch.screenshot().image)
        a.name = "s4-circle-after-pass"
        a.lifetime = .keepAlways
        add(a)
        settle(1)
        let after = ring()
        print("[s4] circle \(before) -> \(after)")
        XCTAssertGreaterThan(after["shows"] ?? 0, (before["shows"] ?? 0) + 5, "the circle did not follow the pass")
        XCTAssertEqual(after["d"] ?? 0, 50, accuracy: 0.5, "the circle is not the 50 pt slot")
        XCTAssertEqual(after["showing"], 0, "the circle stays after the lift")
    }

    private func ring() -> [String: Double] {
        var out: [String: Double] = [:]
        for part in command("eraserring").split(separator: ";") {
            let kv = part.split(separator: "=")
            if kv.count == 2, let v = Double(kv[1]) { out[String(kv[0])] = v }
        }
        return out
    }

    /// Outer diameter of a grey ring (rim 156, fill 247) centred near `center`, along a horizontal line:
    /// 0 when there is none.
    private func rimDiameter(_ image: UIImage, center c: CGPoint) -> Double {
        let p = Pixels(image)
        let step = 1 / p.scale
        func rim(_ x: Double) -> Bool {
            let v = 255 - p.dark(x, Double(c.y))
            return abs(v - 156) <= 30
        }
        var left: Double?, right: Double?
        var x = Double(c.x)
        while x > Double(c.x) - 70 { if rim(x) { left = x }; x -= step }
        x = Double(c.x)
        while x < Double(c.x) + 70 { if rim(x) { right = x }; x += step }
        guard let l = left, let r = right else { return 0 }
        return r - l + step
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

    /// The page's masked engine strokes and the centre line the masks leave visible (`debug.cmd elength`).
    private func inkMasks() -> (masked: Int, visible: Double) {
        var f: [String: String] = [:]
        for part in command("elength").split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1)
            if kv.count == 2 { f[String(kv[0])] = String(kv[1]) }
        }
        return (Int(f["emasked"] ?? "") ?? -1, Double(f["evis"] ?? "") ?? -1)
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
        /// Darkness 0 (white) to 255 (black) at a point (window points).
        func dark(_ wx: Double, _ wy: Double) -> Int {
            let (x, y) = turnedHeight.map { ($0 - wy, wx) } ?? (wx, wy)
            let px = Int(x * scale), py = Int(y * scale)
            guard px >= 0, py >= 0, px < w, py < h else { return 0 }
            let i = (py * w + px) * 4
            return 255 - (Int(data[i]) + Int(data[i + 1]) + Int(data[i + 2])) / 3
        }
    }

    /// The gap the eraser left in the ink of a level line at `y`, around `x`, in screen points: the run of
    /// columns with no dark pixel within 10 pt of the line.
    private func inkGap(row y: CGFloat, around x: CGFloat) -> Double {
        let p = Pixels(app.windows.firstMatch.screenshot().image)
        let step = 1 / p.scale
        func inked(_ cx: Double) -> Bool {
            var yy = Double(y) - 10
            while yy <= Double(y) + 10 { if p.dark(cx, yy) > 128 { return true }; yy += step }
            return false
        }
        guard !inked(Double(x)) else { return 0 }
        var l = Double(x), r = Double(x)
        while !inked(l - step), l > Double(x) - 200 { l -= step }
        while !inked(r + step), r < Double(x) + 200 { r += step }
        return r - l + step
    }
}
