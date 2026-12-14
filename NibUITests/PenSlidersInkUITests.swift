import XCTest

/// Every slider the pen popover shows changes what Nib Ink draws, and the popover's preview
/// shows it. The fountain and brush pens show four sliders; the ball pen shows Stroke Stabilization only.
@MainActor
final class PenSlidersInkUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibTestHooks", "-NibAnyInput", "-NibAppearance", "dark", "-NibCoaches", "off",
                                "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>"]
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 20))
        app.element("library.new").tap()
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let name = app.element("newNotebook.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Pen sliders")
        app.element("newNotebook.template.grid").tap()
        XCTAssertTrue(app.setSwitch("newNotebook.coverToggle", on: false))
        app.element("newNotebook.create").tap()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 20))
        app.typeKey("p", modifierFlags: [])
        settle(1)
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    /// Fountain and brush: each of the four sliders, dragged from its default, changes the preview's ink.
    func testFountainAndBrushSlidersChangeTheInk() {
        for type in ["fountain", "brush"] {
            pick(type)
            let preview = app.element("popover.preview")
            XCTAssertTrue(preview.waitForExistence(timeout: 5))
            for (id, from, to) in [("pen.tipSharpness", 0.5, 1.0), ("pen.pressure", 0.5, 0.0), ("pen.tipFlatness", type == "brush" ? 0 : 1.0 / 3, 1.0),
                                   ("pen.stabilization", 0.0, 1.0)] {
                XCTAssertTrue(app.sliders[id].exists, "\(type): no \(id)")
                let before = Self.rgba(preview.screenshot().image)
                drag(id, from: from, to: to)
                let after = Self.rgba(preview.screenshot().image)
                let changed = Self.difference(before, after)
                print("PEN-SLIDER \(type) \(id) changed \(changed) px")
                XCTAssertGreaterThan(changed, 40, "\(type): \(id) did not change the ink")
            }
            shot("\(type)-after")
            close()
        }
    }

    /// The ball pen shows Stroke Stabilization only.
    func testBallPenShowsStabilizationOnly() {
        pick("ball")
        XCTAssertTrue(app.sliders["pen.stabilization"].waitForExistence(timeout: 5))
        for id in ["pen.tipSharpness", "pen.pressure", "pen.tipFlatness"] {
            XCTAssertFalse(app.sliders[id].exists, "the ball pen shows \(id)")
        }
        shot("ball")
        close()
    }

    /// Picking a pen type may make the popover shorter (the ball pen shows one slider),
    /// but the type tiles and the popover's top edge, under its arrow, stay where they are.
    func testPenTypeTilesAndPopoverTopStayPut() {
        let pen = app.element("tool.pen")
        XCTAssertTrue(pen.waitForExistence(timeout: 5))
        pen.tap()
        if !app.element("penType.ball").waitForExistence(timeout: 2) { pen.tap() }
        XCTAssertTrue(app.element("penType.ball").waitForExistence(timeout: 5))
        let ids = ["penType.ball", "penType.fountain", "penType.brush"]
        func tiles() -> [CGRect] { ids.map { app.element($0).frame } }
        func top() -> CGFloat { app.element("popover.penType").frame.minY }
        let tiles0 = tiles(), top0 = top()
        for id in ["penType.fountain", "penType.ball", "penType.brush", "penType.ball", "penType.fountain"] {
            app.element(id).tap()
            settle(0.8)
            let now = tiles(), t = top()
            print("PEN-TYPE \(id) top \(t) (was \(top0)) height \(app.element("popover.penType").frame.height)")
            for (a, b) in zip(tiles0, now) {
                let moved = max(abs(a.minX - b.minX), abs(a.minY - b.minY), abs(a.width - b.width), abs(a.height - b.height))
                XCTAssertLessThanOrEqual(moved, 0.5, "\(id): a type tile moved, \(a) to \(b)")
            }
            XCTAssertLessThanOrEqual(abs(t - top0), 0.5, "\(id): the popover's top moved, \(top0) to \(t)")
        }
        shot("pen-types")
        close()
    }

    // MARK: Helpers

    private func pick(_ type: String) {
        let pen = app.element("tool.pen")
        XCTAssertTrue(pen.waitForExistence(timeout: 5))
        pen.tap()
        if !app.element("penType.\(type)").waitForExistence(timeout: 2) { pen.tap() }
        app.element("penType.\(type)").tap()
        settle(0.8)
    }

    private func drag(_ id: String, from: Double, to: Double) {
        let slider = app.sliders[id]
        func x(_ v: Double) -> Double { 0.045 + 0.91 * v }
        let a = slider.coordinate(withNormalizedOffset: CGVector(dx: x(from), dy: 0.5))
        let b = slider.coordinate(withNormalizedOffset: CGVector(dx: min(0.99, x(to) + (to >= 1 ? 0.05 : 0)), dy: 0.5))
        a.press(forDuration: 0.3, thenDragTo: b, withVelocity: 120, thenHoldForDuration: 0.4)
        settle(0.7)
    }

    private func close() {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.85)).tap()
        settle(1)
        if app.element("popover.penType").exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.85)).tap()
            settle(1)
        }
    }

    private func settle(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    static func rgba(_ image: UIImage) -> [UInt8] {
        guard let cg = image.cgImage else { return [] }
        let w = cg.width, h = cg.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return px
    }

    /// Pixels whose green channel differs by more than 60 levels (white ink on the dark popover).
    static func difference(_ a: [UInt8], _ b: [UInt8]) -> Int {
        guard a.count == b.count else { return Int.max }
        var n = 0
        for i in stride(from: 0, to: a.count, by: 4) where abs(Int(a[i + 1]) - Int(b[i + 1])) > 60 { n += 1 }
        return n
    }
}
