import XCTest

/// Erased tape flashed back in. A screen recording showed it: one Precision movement over tape strips laid on pen ink; each strip goes as the eraser reaches it, and at the
/// lift every strip of the movement is back on screen for 4 frames (0.13 s), then gone. The strips wait 0.12 s after
/// the lift to land with the ink erase of the same movement, and the lift showed them again meanwhile.
///
/// A ball-pen line (Nib Ink) with a tape strip over it, one eraser movement across both, each mode. The strip must
/// never be drawn while it waits to leave the model (`debug.cmd tapeflash`: times such a strip was drawn), and it must
/// be gone from the model and the screen after the movement, after Undo/Redo and after reopening.
/// Old logic in the same binary: `TEST_RUNNER_NIB_OLD_LOGIC=1` launches with `-tapeFlashOld YES`.
@MainActor
final class TapeFlashUITests: XCTestCase {
    var app: XCUIApplication!
    private let old = ProcessInfo.processInfo.environment["NIB_OLD_LOGIC"] == "1"

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testTapeOverInkStaysHiddenAfterTheLift() throws {
        var failures: [String] = []
        for mode in ["precision", "standard", "stroke"] {
            let title = "Flash \(mode)"
            launch(title)
            let w = app.windows.firstMatch.frame
            let row = w.midY - 70
            let x = w.midX + 40
            let line = [CGPoint(x: w.midX - 160, y: row), CGPoint(x: w.midX + 160, y: row)]
            key("p"); waitForStatus("tool=pen;")
            try PathGesture.draw(line, duration: 0.6)
            waitForStatus("estrokes=1;")
            settle(0.6)
            key("a"); waitForStatus("tool=tape;")
            try PathGesture.draw(line, duration: 0.6)
            waitForStatus("tape=1;")
            settle(0.6)
            eraser(mode)
            if mode != "stroke" { selectSize(1) }
            refreshStatus()
            let before = status
            let flashBefore = flashes()
            let inkBefore = command("elength")
            try PathGesture.draw([CGPoint(x: x, y: row - 60), CGPoint(x: x, y: row + 60)], duration: 0.6)
            settle(1.5)
            refreshStatus()
            let after = status
            let flashAfter = flashes()
            let inkAfter = command("elength")
            shot("\(mode) after the movement")
            if flashAfter != flashBefore { failures.append("\(mode) the erased strip was drawn again while it landed: \(flashAfter - flashBefore) times") }
            if count("tape", after) != 0 { failures.append("\(mode) model: tape \(count("tape", before)) -> \(count("tape", after))") }
            // Since #79 a Precision cut masks its stroke instead of splitting it: the stroke count stays, a mask is added.
            let erased = mode == "precision" ? count("emasked", inkAfter) > count("emasked", inkBefore)
                : count("estrokes", after) != count("estrokes", before)
            if !erased { failures.append("\(mode) the ink under the strip was not erased [\(after)] [\(inkBefore) -> \(inkAfter)]") }
            if tapeRed() > 0 { failures.append("\(mode) screen: tape pixels after the movement") }

            undo()
            if count("tape", status) != 1 || tapeRed() == 0 { failures.append("\(mode) Undo: strip not back [\(status)]") }
            redo()
            if count("tape", status) != 0 || tapeRed() > 0 { failures.append("\(mode) Redo: strip not gone [\(status)]") }
            reopen(title)
            if count("tape", status) != 0 || tapeRed() > 0 { failures.append("\(mode) reopened: strip back [\(status)]") }
            app.terminate()
        }
        print("[tape-flash] old=\(old ? 1 : 0): " + (failures.isEmpty ? "all pass" : failures.joined(separator: " | ")))
        XCTAssertEqual(failures, [])
    }

    private func flashes() -> Int {
        let a = command("tapeflash")
        return Int(a.split(separator: "=").last.map(String.init) ?? "") ?? -1
    }

    // MARK: App

    private func launch(_ title: String) {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibTestHooks", "-NibAnyInput", "-NibCoaches", "off", "-NibNoPalmFilter", "-NibStartPenType", "ball",
                                "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>"]
        if old { app.launchArguments += ["-tapeFlashOld", "YES"] }
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 20))
        app.element("library.new").tap()
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let name = app.element("newNotebook.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText(title)
        app.element("newNotebook.template.blank").tap()
        XCTAssertTrue(app.setSwitch("newNotebook.coverToggle", on: false))
        app.element("newNotebook.create").tap()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 20))
        waitForStatus("pages=1;")
        XCTAssertTrue(app.element("canvas.0").waitForExistence(timeout: 10))
        PathGesture.window = app.windows.firstMatch.frame
        settle(1)
        _ = command("scale")  // a debug command first (the first strokes after launch drew nothing at fit, #29)
    }

    private func reopen(_ title: String) {
        app.element("editor.close").tap()
        let item = app.element("notebook.\(title)")
        XCTAssertTrue(item.waitForExistence(timeout: 15), "the notebook did not close")
        item.tap()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 15))
        XCTAssertTrue(app.element("canvas.0").waitForExistence(timeout: 10))
        settle(1.5)
        refreshStatus()
    }

    private var status: String { (app.element("debug.status").value as? String) ?? "" }

    private func count(_ key: String, _ s: String) -> Int {
        guard let r = s.range(of: ";\(key)=") ?? (s.hasPrefix("\(key)=") ? s.range(of: "\(key)=") : nil) else { return -1 }
        return Int(s[r.upperBound...].prefix { $0.isNumber }) ?? -1
    }

    private func waitForStatus(_ fragment: String, timeout: TimeInterval = 10) {
        let predicate = NSPredicate(format: "value CONTAINS %@", fragment)
        let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: app.element("debug.status"))],
                                      timeout: timeout)
        XCTAssertEqual(result, .completed, "expected \(fragment), status is \(status)")
    }

    private func refreshStatus() {
        app.element("debug.refresh").tap()
        settle(0.3)
    }

    private func settle(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    private func key(_ k: String) {
        app.typeKey(k, modifierFlags: [])
        settle(0.4)
    }

    /// The toolbar buttons, not Cmd-Z (under load a Cmd-Z was lost once, and once delivered twice, #42), then the
    /// redo count shows the step happened.
    private func undo() { step("editor.undo", redo: 1) }

    private func redo() { step("editor.redo", redo: 0) }

    private func step(_ id: String, redo: Int) {
        let b = app.element(id)
        XCTAssertTrue(b.waitForExistence(timeout: 5), "no \(id)")
        b.tap()
        waitForStatus("redo=\(redo);")
        settle(0.8)
        refreshStatus()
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
        let corner = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.95))
        corner.tap()
        settle(0.5)
        if tile.exists, tile.isHittable { corner.tap(); settle(0.5) }
    }

    private func selectSize(_ slot: Int) {
        let b = app.element("options.eraserSize.\(slot)")
        XCTAssertTrue(b.waitForExistence(timeout: 5), "no eraser size slot \(slot)")
        b.tap()
        settle(0.5)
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

    // MARK: Pixels

    /// Tape-coloured pixels (#FE6067 family: red high, green and blue well below) on the page, one sample every 2 pt.
    /// The whole page, so a pan or zoom of the page during the movement cannot move the strip out of the check.
    private func tapeRed() -> Int {
        let image = app.windows.firstMatch.screenshot().image
        guard let cg = image.cgImage else { return -1 }
        let w = cg.width, h = cg.height
        var d = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &d, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let window = PathGesture.window
        let page = app.element("canvas.0").frame.intersection(window)
        let scale = Double(max(w, h)) / Double(max(window.width, window.height))
        let turned = window.width > window.height && w < h
        var n = 0
        for wy in stride(from: Double(page.minY), to: Double(page.maxY), by: 2) {
            for wx in stride(from: Double(page.minX), to: Double(page.maxX), by: 2) {
                let (px0, py0) = turned ? (Double(window.height) - wy, wx) : (wx, wy)
                let px = Int(px0 * scale), py = Int(py0 * scale)
                guard px >= 0, py >= 0, px < w, py < h else { continue }
                let i = (py * w + px) * 4
                if d[i] > 200, d[i + 1] < 140, d[i + 2] < 150 { n += 1 }
            }
        }
        return n
    }
}
