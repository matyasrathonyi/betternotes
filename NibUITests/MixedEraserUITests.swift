import XCTest

/// Erasing tape and a pencil stroke in the same movement left the pencil stroke: it came back instead of being
/// erased, which pointed at the eraser logic in general.
///
/// One eraser movement across two kinds of marks, for each eraser mode (Precision, Standard, Stroke): tape and pencil,
/// tape and pen, pen and pencil, highlighter and pencil, a Draw Shape line and a pencil stroke. (The PencilKit pairs,
/// a fountain pen kept on PencilKit, are gone: no tool draws PencilKit strokes and notebook
/// pages store Nib Ink only.) After the pass both marks must be gone where it
/// crossed them, on screen and in the model; Undo brings both back in one step, Redo takes both again; after closing
/// and reopening the notebook the page shows the erase.
/// Old logic in the same binary: `TEST_RUNNER_NIB_OLD_LOGIC=1` launches with `-mixedEraseJoinOff YES`.
@MainActor
final class MixedEraserUITests: XCTestCase {
    var app: XCUIApplication!
    private let old = ProcessInfo.processInfo.environment["NIB_OLD_LOGIC"] == "1"

    enum Kind: String { case tape, pencil, pen, highlighter, shape }

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testTapeAndPencil() throws { try pair(.tape, .pencil) }
    func testTapeAndPen() throws { try pair(.tape, .pen) }
    func testPenAndPencil() throws { try pair(.pen, .pencil) }
    func testHighlighterAndPencil() throws { try pair(.highlighter, .pencil) }
    func testShapeAndStroke() throws { try pair(.shape, .pencil) }

    /// One movement across `a` (upper row) and `b` (lower row) in each eraser mode, each on a new notebook.
    private func pair(_ a: Kind, _ b: Kind) throws {
        var failures: [String] = []
        for mode in ["precision", "standard", "stroke"] {
            let tag = "\(a.rawValue)+\(b.rawValue) \(mode)"
            launch("Mixed \(mode)")
            let w = app.windows.firstMatch.frame
            let rows = (a: w.midY - 70, b: w.midY + 50)
            let x = w.midX + 40
            draw(a, row: rows.a, w)
            draw(b, row: rows.b, w)
            refreshStatus()
            XCTAssertTrue(marked(rows.a, x) && marked(rows.b, x), "\(tag): the marks were not drawn: \(status)")
            // Precision masks instead of cutting: read the mask count too (only there; `elength` flushes the pending
            // commit, which other modes' Undo checks must not see).
            let precise = mode == "precision"
            let drawn = precise ? model : status
            eraser(mode)
            if mode != "stroke" { selectSize(1) }
            try erase(from: CGPoint(x: x, y: rows.a - 60), to: CGPoint(x: x, y: rows.b + 60))
            // The failure: the mark looks erased, then comes back. Read the screen well after the erase landed.
            settle(1.5)
            refreshStatus()
            let erased = precise ? model : status
            shot("\(tag) after the pass")
            check(&failures, tag, "after the pass", !marked(rows.a, x), !marked(rows.b, x), a, b, erased)
            check(&failures, tag, "model after the pass", modelChanged(a, drawn, erased), modelChanged(b, drawn, erased),
                  a, b, "\(drawn) -> \(erased)")

            undo()
            check(&failures, tag, "after Undo (both back)", marked(rows.a, x), marked(rows.b, x), a, b, status)
            redo()
            check(&failures, tag, "after Redo (both gone)", !marked(rows.a, x), !marked(rows.b, x), a, b, status)
            let redone = precise ? model : status
            check(&failures, tag, "model after Redo", modelChanged(a, drawn, redone), modelChanged(b, drawn, redone),
                  a, b, "\(drawn) -> \(redone)")

            reopen("Mixed \(mode)")
            shot("\(tag) reopened")
            check(&failures, tag, "after reopening (saved)", !marked(rows.a, x), !marked(rows.b, x), a, b, status)
            app.terminate()
        }
        print("[mixed-eraser] \(a.rawValue)+\(b.rawValue) old=\(old ? 1 : 0): " + (failures.isEmpty ? "all pass" : failures.joined(separator: " | ")))
        XCTAssertEqual(failures, [], "\(a.rawValue)+\(b.rawValue)")
    }

    private func check(_ failures: inout [String], _ tag: String, _ step: String, _ okA: Bool, _ okB: Bool,
                       _ a: Kind, _ b: Kind, _ detail: String) {
        guard !(okA && okB) else { return }
        let which = [okA ? nil : a.rawValue, okB ? nil : b.rawValue].compactMap { $0 }.joined(separator: ",")
        failures.append("\(tag) \(step): \(which) wrong [\(detail)]")
    }

    /// The model took the erase of this kind: tape strips went; a stroke was split or removed (stroke counts changed)
    /// or, in Precision, masked (since #79 Precision leaves a masked stroke, so the count stays). The mask count is the
    /// page's, not the kind's; the screen checks tell the two rows apart.
    private func modelChanged(_ k: Kind, _ before: String, _ after: String) -> Bool {
        switch k {
        case .tape: return count("tape", after) < count("tape", before)
        default: return count("estrokes", after) != count("estrokes", before) || count("emasked", after) > count("emasked", before)
        }
    }

    /// The status line plus the page's engine ink (`elength`: stroke and masked stroke counts).
    private var model: String { status + ";" + command("elength") }

    // MARK: Drawing

    private func draw(_ k: Kind, row y: CGFloat, _ w: CGRect) {
        let line = [CGPoint(x: w.midX - 160, y: y), CGPoint(x: w.midX + 160, y: y)]
        switch k {
        case .tape:
            key("a"); waitForStatus("tool=tape;")
            let strips = count("tape", status)
            try? stroke(line)
            waitForStatus("tape=\(strips + 1);")
        case .pencil:
            key("2"); waitForStatus("tool=pencil;")
            try? stroke(line)
        case .pen:
            pen("ball"); waitForStatus("engine=nib;")
            try? stroke(line)
        case .highlighter:
            key("h"); waitForStatus("tool=highlighter;")
            try? stroke(line)
        case .shape:
            key("d"); waitForStatus("tool=drawShape;")
            try? stroke(line)
        }
        settle(0.6)
    }

    private func stroke(_ points: [CGPoint]) throws {
        let before = status
        try PathGesture.draw(points, duration: 0.6)
        let deadline = Date().addingTimeInterval(5)
        while status == before, Date() < deadline { settle(0.1) }
        settle(0.5)
    }

    /// One straight eraser drag; waits for the model (a Nib Ink erase lands 0.12 s after the lift).
    private func erase(from a: CGPoint, to b: CGPoint) throws {
        let before = status
        try PathGesture.draw([a, b], duration: 0.6)
        let deadline = Date().addingTimeInterval(5)
        while status == before, Date() < deadline { settle(0.1) }
        settle(0.8)
    }

    // MARK: App

    private func launch(_ title: String) {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibTestHooks", "-NibAnyInput", "-NibCoaches", "off", "-NibNoPalmFilter",
                                "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>"]
        if old { app.launchArguments += ["-mixedEraseJoinOff", "YES"] }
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

    private func undo() {
        app.typeKey("z", modifierFlags: .command)
        settle(1)
        refreshStatus()
    }

    private func redo() {
        app.typeKey("z", modifierFlags: [.command, .shift])
        settle(1)
        refreshStatus()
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

    /// Any mark (ink, pencil grain, highlighter, tape) within 10 pt of the row at `x`: a pixel that differs from the
    /// page's paper, read 120 pt left of the movement between the two rows.
    private func marked(_ y: CGFloat, _ x: CGFloat) -> Bool {
        let image = app.windows.firstMatch.screenshot().image
        guard let cg = image.cgImage else { return false }
        let w = cg.width, h = cg.height
        var d = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &d, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let window = PathGesture.window
        let scale = Double(max(w, h)) / Double(max(window.width, window.height))
        let turned = window.width > window.height && w < h
        func rgb(_ wx: Double, _ wy: Double) -> (Int, Int, Int)? {
            let (px0, py0) = turned ? (Double(window.height) - wy, wx) : (wx, wy)
            let px = Int(px0 * scale), py = Int(py0 * scale)
            guard px >= 0, py >= 0, px < w, py < h else { return nil }
            let i = (py * w + px) * 4
            return (Int(d[i]), Int(d[i + 1]), Int(d[i + 2]))
        }
        // The paper: the middle of the page between the rows, away from the movement.
        guard let paper = rgb(Double(x) - 120, Double(window.midY) - 10) else { return false }
        var yy = Double(y) - 10
        while yy <= Double(y) + 10 {
            for dx in stride(from: -2.0, through: 2.0, by: 1.0) {
                if let p = rgb(Double(x) + dx, yy), abs(p.0 - paper.0) + abs(p.1 - paper.1) + abs(p.2 - paper.2) > 45 { return true }
            }
            yy += 1 / scale
        }
        return false
    }
}
