import XCTest

/// The large Precision eraser shows ONE ring and cuts the slot's size.
/// Before, PencilKit's own eraser (at most 80.4 pt) cut PencilKit ink and drew its own ring inside Nib's 100 pt
/// circle. One pass across two Nib Ink lines (ball pen and fountain pen): both gaps are the slot's size on screen, at
/// fit and at 2.44x, small and large slot. The ring: PencilKit holds no eraser tool (`debug.cmd canvastool`), so it
/// draws none. Since PencilKit was removed no tool draws PencilKit strokes and notebook pages store Nib Ink only, so
/// the second line, a PencilKit fountain pen line before, is Nib Ink now, and the old-logic switch is gone.
@MainActor
final class EraserOneRingUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    /// At fit: the large slot (100 pt) cuts 100 pt from both lines in one pass; undo brings both back in one step.
    func testLargeSlotCutsBothInksTheSameAtFit() throws {
        launch()
        _ = scale()  // a debug command first, as the zoomed test (the first strokes after launch drew nothing at fit)
        let w = app.windows.firstMatch.frame
        let rows = drawRows(w)
        eraser("precision")
        let tool = command("canvastool")
        print("[one-ring] fit, eraser selected: \(tool)")
        XCTAssertTrue(tool.contains("canvastool=none;pkgesture=0;nibErases=1"),
                      "PencilKit still holds its own eraser (a second ring): \(tool)")
        selectSize(2)
        let x = w.midX + 60
        try erase(from: CGPoint(x: x, y: rows.nib - 90), to: CGPoint(x: x, y: rows.pk + 90))
        let nibGap = inkGap(row: rows.nib, around: x), pkGap = inkGap(row: rows.pk, around: x)
        print("[one-ring] fit after the pass: \(command("canvastool"))")
        print(String(format: "[one-ring] fit large slot: ball pen gap %.1f pt, fountain pen gap %.1f pt", nibGap, pkGap))
        shot("one-ring-fit-large")
        XCTAssertEqual(nibGap, 100, accuracy: 1.5, "ball pen gap")
        XCTAssertEqual(pkGap, 100, accuracy: 1.5, "fountain pen gap")
        XCTAssertEqual(count("estrokes"), 2, "the lines are still one (masked) stroke each: \(status)")

        // One undo step brings both lines back whole; redo cuts both again.
        undo()
        XCTAssertEqual(inkGap(row: rows.nib, around: x), 0, "undo did not restore the ball pen line: \(status)")
        XCTAssertEqual(inkGap(row: rows.pk, around: x), 0, "undo did not restore the fountain pen line in the same step: \(status)")
        app.typeKey("z", modifierFlags: [.command, .shift])
        settle(1)
        XCTAssertEqual(inkGap(row: rows.pk, around: x), 100, accuracy: 1.5, "redo")
        XCTAssertEqual(inkGap(row: rows.nib, around: x), 100, accuracy: 1.5, "redo")

    }

    /// The Stroke eraser is Nib's on every stroke. PencilKit holds no
    /// eraser (so it casts no tool shadow of its own), one pass removes both lines whole, and one undo step brings both
    /// back.
    func testStrokeEraserIsNibsOnBothInks() throws {
        launch()
        _ = scale()
        let w = app.windows.firstMatch.frame
        let rows = drawRows(w)
        eraser("stroke")
        let tool = command("canvastool")
        print("[one-ring] stroke eraser selected: \(tool)")
        XCTAssertTrue(tool.contains("canvastool=none;pkgesture=0;nibErases=1"),
                      "PencilKit still holds its own Stroke eraser: \(tool)")
        let x = w.midX + 60
        try erase(from: CGPoint(x: x, y: rows.nib - 90), to: CGPoint(x: x, y: rows.pk + 90))
        shot("stroke-eraser-both-inks")
        XCTAssertEqual(count("estrokes"), 0, "a line is still there: \(status)")
        undo()
        XCTAssertEqual(count("estrokes"), 2, "undo did not restore both lines in one step: \(status)")
        XCTAssertEqual(inkGap(row: rows.pk, around: x), 0, "the restored fountain pen line has a gap")
    }

    /// Zoomed to 2.44x (the field session was 2.66x): the small slot cuts 25 pt and the large 100 pt on screen from both inks.
    func testSmallAndLargeSlotCutBothInksTheSameZoomed() throws {
        launch()
        let fit = scale()
        for _ in 0..<4 { app.typeKey("=", modifierFlags: .command); settle(0.4) }
        settle(1)
        XCTAssertGreaterThan(scale(), 2 * fit, "did not zoom in")
        let w = app.windows.firstMatch.frame
        let rows = drawRows(w)
        eraser("precision")
        var results: [String] = []
        for (slot, size, dx) in [(0, 25.0, -120.0), (2, 100.0, 90.0)] {
            selectSize(slot)
            let x = w.midX + dx
            try erase(from: CGPoint(x: x, y: rows.nib - 90), to: CGPoint(x: x, y: rows.pk + 90))
            let nibGap = inkGap(row: rows.nib, around: x), pkGap = inkGap(row: rows.pk, around: x)
            results.append(String(format: "slot %d: ball pen %.1f, fountain pen %.1f", slot, nibGap, pkGap))
            print("[one-ring] zoomed slot \(slot) after the pass: \(command("canvastool"))")
            shot("one-ring-zoomed-slot\(slot)")
            XCTAssertEqual(nibGap, size, accuracy: 1.5, "ball pen, slot \(slot): \(results)")
            XCTAssertEqual(pkGap, size, accuracy: 1.5, "fountain pen, slot \(slot): \(results)")
        }
        print("[one-ring] zoom \(scale() / fit)x: " + results.joined(separator: "; "))
    }

    /// Auto-Deselect with the Standard eraser. PencilKit's tool-use callback, the one place that
    /// went back to the pen, never fires now that its drawing gesture is off for this eraser: Nib's lift does it.
    func testAutoDeselectWorksWithTheStandardEraser() throws {
        launch()
        _ = scale()
        let w = app.windows.firstMatch.frame
        let rows = drawRows(w)
        eraser("standard")
        let options = app.element("options.eraserOptions")
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        options.tap()
        let auto = app.element("eraser.autoDeselect")
        XCTAssertTrue(auto.waitForExistence(timeout: 5))
        if (auto.value as? String) != "1" { auto.tap(); settle(0.3) }
        XCTAssertEqual(auto.value as? String, "1", "Auto-Deselect did not turn on")
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.95)).tap()
        settle(0.6)
        waitForStatus("tool=eraser;")
        let x = w.midX + 60
        try erase(from: CGPoint(x: x, y: rows.nib - 90), to: CGPoint(x: x, y: rows.pk + 90))
        shot("one-ring-auto-deselect-standard")
        waitForStatus("tool=pen;", timeout: 5)
        XCTAssertGreaterThan(inkGap(row: rows.pk, around: x), 0, "the Standard eraser cut nothing of the fountain pen line")
    }

    /// Erasing a tape strip reloads the canvas tool (`TapeController.redrawInk`), and PencilKit turns
    /// its drawing gesture back on when its tool is set. The page must stay Nib's: inert tool, gesture off, and the next
    /// eraser pass saves no invisible PencilKit stroke.
    func testErasingTapeKeepsPencilKitOff() throws {
        launch()
        _ = scale()
        let w = app.windows.firstMatch.frame
        key("a")
        waitForStatus("tool=tape;")
        let y = w.midY - 40
        try PathGesture.draw([CGPoint(x: w.midX - 180, y: y), CGPoint(x: w.midX + 180, y: y)], duration: 0.8)
        settle(1)
        waitForStatus("tape=1;")
        eraser("standard")
        let before = command("canvastool")
        XCTAssertTrue(before.contains("canvastool=none;pkgesture=0"), "before the tape erase: \(before)")
        try erase(from: CGPoint(x: w.midX, y: y - 80), to: CGPoint(x: w.midX, y: y + 80))
        waitForStatus("tape=0;")
        let after = command("canvastool")
        print("[one-ring] after the tape erase: \(after)")
        XCTAssertTrue(after.contains("canvastool=none;pkgesture=0"), "erasing tape turned PencilKit's drawing back on: \(after)")
        let strokes = count("cstrokes")
        try erase(from: CGPoint(x: w.midX - 100, y: w.midY + 60), to: CGPoint(x: w.midX + 100, y: w.midY + 60))
        XCTAssertEqual(count("cstrokes"), strokes, "the eraser pass after the tape erase saved a PencilKit stroke: \(status)")
    }

    // MARK: Helpers

    /// Two Nib Ink lines across the middle, ball pen (`nib`) and fountain pen (`pk`); their rows (window y).
    private func drawRows(_ w: CGRect) -> (nib: CGFloat, pk: CGFloat) {
        // Inside the page at fit too (a 491 pt wide page from x 360 in the landscape window).
        let nib = w.midY - 70, pk = w.midY + 50
        pen("ball")
        waitForStatus("engine=nib;")
        try? draw([CGPoint(x: w.midX - 200, y: nib), CGPoint(x: w.midX + 200, y: nib)])
        pen("fountain")
        waitForStatus("engine=nib;")
        try? draw([CGPoint(x: w.midX - 200, y: pk), CGPoint(x: w.midX + 200, y: pk)])
        settle(0.5)
        app.element("debug.refresh").tap()
        settle(0.3)
        XCTAssertEqual(count("estrokes"), 2, "two Nib Ink lines: \(status)")
        XCTAssertEqual(count("cstrokes"), 0, "a PencilKit line: \(status)")
        shot("one-ring-lines-drawn")
        return (nib, pk)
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
        name.typeText("One Ring")
        app.element("newNotebook.template.blank").tap()
        XCTAssertTrue(app.setSwitch("newNotebook.coverToggle", on: false))
        app.element("newNotebook.create").tap()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 20))
        waitForStatus("pages=1;")
        XCTAssertTrue(app.element("canvas.0").waitForExistence(timeout: 10))
        PathGesture.window = app.windows.firstMatch.frame
        settle(1)
    }

    private var status: String { (app.element("debug.status").value as? String) ?? "" }

    private func value(_ key: String) -> String {
        guard let r = status.range(of: ";\(key)=") ?? status.range(of: "\(key)=") else { return "" }
        return String(status[r.upperBound...].prefix { $0 != ";" })
    }

    private func count(_ key: String) -> Int { Int(value(key).prefix { $0.isNumber }) ?? -1 }

    private func waitForStatus(_ fragment: String, timeout: TimeInterval = 10) {
        let predicate = NSPredicate(format: "value CONTAINS %@", fragment)
        let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: app.element("debug.status"))],
                                      timeout: timeout)
        XCTAssertEqual(result, .completed, "expected \(fragment), status is \(status)")
    }

    private func settle(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    private func key(_ k: String) {
        app.typeKey(k, modifierFlags: [])
        settle(0.4)
    }

    private func undo() {
        app.typeKey("z", modifierFlags: .command)
        settle(1)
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

    private func eraser(_ mode: String) {
        key("e")
        waitForStatus("tool=eraser;")
        let style = app.element("options.eraserMode")
        XCTAssertTrue(style.waitForExistence(timeout: 5))
        style.tap()
        let tile = app.element("eraserType.\(mode)")
        XCTAssertTrue(tile.waitForExistence(timeout: 5))
        tile.tap()
        // C2: one tap outside, then wait until the popover is gone (no second tap on the page).
        app.closePopover(tile, tapAt: app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.95)))
        settle(0.5)
    }

    private func selectSize(_ slot: Int) {
        let b = app.element("options.eraserSize.\(slot)")
        XCTAssertTrue(b.waitForExistence(timeout: 5), "no eraser size slot \(slot)")
        b.tap()
        settle(0.5)
    }

    private func draw(_ points: [CGPoint]) throws {
        let before = status
        try PathGesture.draw(points, duration: 0.5)
        let deadline = Date().addingTimeInterval(5)
        while status == before, Date() < deadline { settle(0.1) }
        settle(0.5)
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

    private func scale() -> Double {
        let a = command("scale")
        guard let r = a.range(of: "scale=") else { XCTFail("scale: \(a)"); return 1 }
        return Double(a[r.upperBound...].prefix { $0 != ";" }) ?? 1
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    // MARK: Pixels (window screenshot; dark = ink, the page is light). As in PrecisionEraserZoomUITests.

    @MainActor private struct Pixels {
        let w: Int, h: Int, data: [UInt8], scale: Double
        let turnedHeight: Double?
        init(_ image: UIImage) {
            let cg = image.cgImage!
            w = cg.width; h = cg.height
            var d = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = CGContext(data: &d, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            ctx?.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            data = d
            let window = PathGesture.window
            scale = Double(max(cg.width, cg.height)) / Double(max(window.width, window.height))
            turnedHeight = window.width > window.height && cg.width < cg.height ? Double(window.height) : nil
        }
        func dark(_ wx: Double, _ wy: Double) -> Int {
            let (x, y) = turnedHeight.map { ($0 - wy, wx) } ?? (wx, wy)
            let px = Int(x * scale), py = Int(y * scale)
            guard px >= 0, py >= 0, px < w, py < h else { return 0 }
            let i = (py * w + px) * 4
            return 255 - (Int(data[i]) + Int(data[i + 1]) + Int(data[i + 2])) / 3
        }
    }

    /// The gap the eraser left in a level line at `y` around `x`, screen points: the run of columns with no dark
    /// pixel within 10 pt of the line (0 when the line is whole at `x`).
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
