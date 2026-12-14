import XCTest

/// Images made from ink outside the live page (the lasso selection image behind Take
/// Screenshot, Copy as Image, Create Card, Image Playground and Elements; study card images; audio replay) draw Nib Ink
/// strokes as Nib draws them. Before, they went through `PKDrawing.image`, which draws a Nib Ink stroke as a plain
/// PencilKit monoline (no fountain nib, no brush taper, no graphite). The test draws a fountain pen zigzag with Nib Ink,
/// lassos it and compares the selection image with a plain-line render of the same strokes (`debug.cmd selimage`; it was
/// PencilKit's monoline render until stage 5g): they must differ, and only where the nib shapes the line.
@MainActor
final class EngineRendersUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testSelectionImageDrawsNibInk() throws {
        launch()
        let w = app.windows.firstMatch.frame
        pen("fountain")
        waitForStatus("engine=nib;")
        let y = w.midY
        let zig = (0...8).map { i in CGPoint(x: w.midX - 160 + CGFloat(i) * 40, y: y + (i % 2 == 0 ? -50 : 50)) }
        try PathGesture.draw(zig, duration: 1.0)
        settle(1)
        app.element("debug.refresh").tap()
        settle(0.3)
        XCTAssertEqual(count("estrokes"), 1, "one Nib Ink stroke: \(status)")

        let lasso = app.element("tool.lasso")
        XCTAssertTrue(lasso.waitForExistence(timeout: 5))
        lasso.tap()
        settle(0.6)
        let loop = [CGPoint(x: w.midX - 230, y: y - 110), CGPoint(x: w.midX + 230, y: y - 110),
                    CGPoint(x: w.midX + 230, y: y + 110), CGPoint(x: w.midX - 230, y: y + 110),
                    CGPoint(x: w.midX - 230, y: y - 100)]
        try PathGesture.draw(loop, duration: 1.0)
        XCTAssertTrue(app.element("selection.actions").waitForExistence(timeout: 5), "the lasso selected nothing: \(status)")
        settle(0.5)

        let answer = command("selimage")
        print("[engine-renders] \(answer)")
        attachScreenshot("engine-renders-selection")
        let f = fields(answer)
        let nib = Int(f["nib"] ?? "") ?? -1, mono = Int(f["mono"] ?? "") ?? -1, diff = Int(f["diff"] ?? "") ?? -1
        XCTAssertEqual(f["strokes"], "1", answer)
        XCTAssertGreaterThan(nib, 500, "the selection image has no ink: \(answer)")
        XCTAssertGreaterThan(mono, 500, "the plain-line reference has no ink: \(answer)")
        // The fountain nib is flat: its zigzag is thinner on one diagonal than the even plain line.
        XCTAssertGreaterThan(Double(diff), 0.1 * Double(max(nib, mono)),
                             "the selection image is a plain line, not the fountain pen's ink: \(answer)")
        // The same zigzag in the same place: a flipped or shifted image would differ almost everywhere.
        XCTAssertLessThan(Double(diff), 0.6 * Double(max(nib, mono)), "the selection image ink is misplaced: \(answer)")
    }

    // MARK: Helpers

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
        name.typeText("Renders")
        app.element("newNotebook.template.blank").tap()
        XCTAssertTrue(app.setSwitch("newNotebook.coverToggle", on: false))
        app.element("newNotebook.create").tap()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 20))
        waitForStatus("pages=1;")
        XCTAssertTrue(app.element("canvas.0").waitForExistence(timeout: 10))
        PathGesture.window = app.windows.firstMatch.frame
        settle(1)
    }

    private func attachScreenshot(_ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private var status: String { (app.element("debug.status").value as? String) ?? "" }

    private func fields(_ s: String) -> [String: String] {
        var out: [String: String] = [:]
        for part in s.split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2 { out[kv[0]] = kv[1] }
        }
        return out
    }

    private func count(_ key: String) -> Int {
        guard let r = status.range(of: ";\(key)=") ?? status.range(of: "\(key)=") else { return -1 }
        return Int(status[r.upperBound...].prefix { $0.isNumber }) ?? -1
    }

    private func waitForStatus(_ fragment: String, timeout: TimeInterval = 10) {
        let predicate = NSPredicate(format: "value CONTAINS %@", fragment)
        let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: app.element("debug.status"))],
                                      timeout: timeout)
        XCTAssertEqual(result, .completed, "expected \(fragment), status is \(status)")
    }

    private func settle(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    private func pen(_ type: String) {
        app.typeKey("p", modifierFlags: [])
        settle(0.4)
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

    private func command(_ text: String) -> String {
        let field = app.element("debug.cmd")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let answer = app.element("debug.answer")
        let before = (answer.value as? String) ?? ""
        field.tap()
        field.typeText(text + "\n")
        let end = Date().addingTimeInterval(3)
        while ((answer.value as? String) ?? "") == before, Date() < end { settle(0.1) }
        return (answer.value as? String) ?? ""
    }
}
