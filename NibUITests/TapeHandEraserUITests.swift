import XCTest

/// The eraser rightly acts as a stroke eraser on tape, but with a resting hand the erased tape came back.
///
/// A hand that lands on the screen while the Pencil erases tape. The eraser goes down above a strip, crosses it (the
/// strip hides), and stays down; a second touch lands below and rests; the eraser lifts, then the hand. The strip must
/// stay gone: in the model, on screen, after Undo and Redo and after reopening the notebook. Each eraser mode.
///
/// XCTest has no Pencil touches: `-NibTestTrackedIsPencil` makes the touch observers count the eraser's finger as the
/// Pencil, so the second finger is a resting hand to them (Nib Ink ignores such a hand on a real Pencil movement; here
/// it sees two fingers, which is why the page has tape only). Old logic in the same binary: `TEST_RUNNER_NIB_OLD_LOGIC=1`
/// launches with `-touchHandCancels YES` (any second touch ends the eraser movement, as before the fix).
@MainActor
final class TapeHandEraserUITests: XCTestCase {
    var app: XCUIApplication!
    private let old = ProcessInfo.processInfo.environment["NIB_OLD_LOGIC"] == "1"

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testHandLandsWhileErasingTape() throws {
        var failures: [String] = []
        for mode in ["precision", "standard", "stroke"] {
            let title = "Hand \(mode)"
            launch(title)
            let w = app.windows.firstMatch.frame
            let row = w.midY - 70
            let x = w.midX + 40
            key("a"); waitForStatus("tool=tape;")
            try PathGesture.draw([CGPoint(x: w.midX - 160, y: row), CGPoint(x: w.midX + 160, y: row)], duration: 0.6)
            waitForStatus("tape=1;")
            settle(0.6)
            let drawnRed = tapeRed()
            XCTAssertGreaterThan(drawnRed, 20, "\(mode): the strip was not drawn")
            eraser(mode)
            if mode != "stroke" { selectSize(1) }
            refreshStatus()
            let before = status

            // The eraser: down 60 pt above the strip, across it to 80 pt below in 0.5 s, then it rests until 1.3 s.
            // The hand: down at 0.8 s, 200 pt left and 220 pt below, rests until 1.6 s. Nothing moves while both are
            // down (no pan or pinch of the page).
            let settleDown = 0.05
            var pen: [PathGesture.Step] = []
            let n = 30
            for k in 0...n {
                let t = Double(k) / Double(n)
                pen.append(.init(point: CGPoint(x: x, y: row - 60 + 140 * t), time: settleDown + 0.5 * t))
            }
            let hand = [PathGesture.Step(point: CGPoint(x: x - 200, y: row + 220), time: 0.8)]
            try PathGesture.perform(touches: [(pen, 1.3), (hand, 1.6)])
            settle(2)
            refreshStatus()
            let after = status
            let afterRed = tapeRed()
            shot("\(mode) after the movement")
            if count("tape", after) != 0 { failures.append("\(mode) model after the movement: tape \(count("tape", before)) -> \(count("tape", after))") }
            if afterRed > 0 { failures.append("\(mode) screen after the movement: \(afterRed) tape pixels (drawn \(drawnRed))") }

            undo()
            if count("tape", status) != 1 || tapeRed() == 0 { failures.append("\(mode) Undo: strip not back [\(status)]") }
            redo()
            if count("tape", status) != 0 || tapeRed() > 0 { failures.append("\(mode) Redo: strip not gone [\(status)]") }

            reopen(title)
            shot("\(mode) reopened")
            if count("tape", status) != 0 || tapeRed() > 0 { failures.append("\(mode) reopened: strip back [\(status)]") }
            app.terminate()
        }
        print("[tape-hand] old=\(old ? 1 : 0): " + (failures.isEmpty ? "all pass" : failures.joined(separator: " | ")))
        XCTAssertEqual(failures, [])
    }

    // MARK: App

    private func launch(_ title: String) {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibTestHooks", "-NibAnyInput", "-NibCoaches", "off", "-NibNoPalmFilter",
                                "-NibTestTrackedIsPencil",
                                "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>"]
        if old { app.launchArguments += ["-touchHandCancels", "YES"] }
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
