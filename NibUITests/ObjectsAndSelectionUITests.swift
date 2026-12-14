import XCTest

/// Objects and selection, each fix tried with the real gesture: the sticky note placed at once, a
/// Basics sticker that stays sharp when zoomed, the fill Opacity slider live while dragging with one
/// undo step, a shape's corner resizing freely, one sub-bar at a time with the pen on, and Elements
/// hanging from its button with the Text bar gone.
/// Shots go to `NIB_SHOT_DIR` when set.
@MainActor
final class ObjectsAndSelectionUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    /// Biology, page 4 on screen, the pen as the last writing tool; `steps` run after that. Fingers do
    /// not draw (Pencil only) unless `extra` has `-NibAnyInput`, which lets a finger drag the Lasso's
    /// handles as the Pencil does.
    private func launch(_ steps: String = "", extra: [String] = []) {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAppearance", "dark", "-editorPreferences", NibToolbarPrefs.full, "-NibCoaches", "off",
                                "-NibSeedLibrary", "showcase", "-NibOpenNotebook", "Biology", "-NibPerfLog",
                                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryS",
                                "-NibSceneSteps", "tap:tool.writing;key:pen;wait:0.6;page:3;wait:1;" + steps + "objects:done"]
            + (extra.contains("-NibAnyInput") ? extra : ["-NibPencilOnly"] + extra)
        app.launch()
        XCTAssertTrue(app.element("scene.done").waitForExistence(timeout: 40), "scene steps did not finish")
        settle(0.8)
    }

    /// Draws a rectangle (130 to 320, 300 to 420 page points) with the Shapes tool; it is left selected
    /// under the Lasso.
    private let rectangle = "tap:tool.shapes;wait:0.5;tap:shapeTool.rectangle;drag:130,300,320,420;wait:0.8;"

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func shot(_ name: String) {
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

    /// Page 4's canvas and its points-to-screen factor (Letter paper, 612 pt wide).
    private var page: (frame: CGRect, k: CGFloat) {
        let f = app.element("canvas.3").frame
        return (f, f.width / 612)
    }

    /// The screen point of page point (x, y) on page 4.
    private func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
        let p = page
        return app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: p.frame.minX + x * p.k, dy: p.frame.minY + y * p.k))
    }

    /// The selection's page bounds (DEBUG label on the selection bar).
    private var selectionBounds: CGRect {
        NSCoder.cgRect(for: app.element("selection.actions").label.replacingOccurrences(of: "bounds=", with: ""))
    }

    // MARK: Sticky note at once

    func testStickyNoteAppearsOnTheTap() {
        launch()
        app.element("tool.stickyNote").tap()
        XCTAssertTrue(app.element("sticky.subbar").waitForExistence(timeout: 5))
        let start = Date()
        at(300, 330).tap()
        let bar = app.element("selection.actions")
        XCTAssertTrue(bar.waitForExistence(timeout: 2), "no note was placed")
        let seconds = Date().timeIntervalSince(start)
        XCTAssertEqual(bar.value as? String, "sticky")
        XCTAssertTrue(app.element("tool.lasso").isSelected, "the tool did not go back to the Lasso")
        add(XCTAttachment(string: String(format: "tap to note bar seen by the test: %.0f ms", seconds * 1000)))
        shot("w15c-09-sticky-placed")
    }

    // MARK: Vector sticker

    func testStickerStaysSharpWhenZoomed() {
        launch()
        app.element("tool.element").tap()
        let study = app.element("elements.category.study")
        XCTAssertTrue(study.waitForExistence(timeout: 5), "no Study pack in the strip")
        study.tap()
        let sticker = app.element("elements.basic.note")
        XCTAssertTrue(sticker.waitForExistence(timeout: 5), "no NOTE sticker in Elements")
        sticker.tap()
        let bar = app.element("selection.actions")
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "the sticker was not placed")
        XCTAssertEqual(bar.value as? String, "image")
        let b = selectionBounds
        XCTAssertEqual(b.width, 120, accuracy: 1)
        settle(0.5)
        shot("w15c-11-sticker-placed")
        // Zoom in on it with two fingers, as on the iPad.
        app.element("canvas.3").pinch(withScale: 4, velocity: 3)
        settle(2)
        shot("w15c-11-sticker-zoomed")
    }

    // MARK: Live opacity

    func testFillOpacityFollowsTheSliderWithOneUndo() {
        launch(rectangle)
        let style = app.element("shape.style")
        XCTAssertTrue(style.waitForExistence(timeout: 5), "no shape bar")
        style.tap()
        let slider = app.sliders["shape.fillOpacity"]
        XCTAssertTrue(slider.waitForExistence(timeout: 5))
        settle(0.5)
        shot("w15c-14-opacity-before")
        // A slow drag from the thumb to the far end, held before the lift.
        let value = Double((slider.value as? String)?.replacingOccurrences(of: "%", with: "") ?? "10") ?? 10
        let from = slider.coordinate(withNormalizedOffset: CGVector(dx: max(0.02, (value / 100 - 0.05) / 0.95), dy: 0.5))
        let to = slider.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
        from.press(forDuration: 0.3, thenDragTo: to, withVelocity: 120, thenHoldForDuration: 1.0)
        settle(0.5)
        shot("w15c-14-opacity-after")
        // One undo goes back to the opacity before the drag.
        app.element("editor.undo").tap()
        settle(0.8)
        shot("w15c-14-opacity-undone")
    }

    // MARK: Free corner resize

    func testShapeCornerResizesFreely() {
        launch(rectangle + "objects:dismissMenu;", extra: ["-NibAnyInput"])
        let before = selectionBounds
        XCTAssertEqual(before.width, 190, accuracy: 3, "the rectangle is not selected: \(before)")
        // The bottom-right handle, dragged right only.
        at(320, 420).press(forDuration: 0.2, thenDragTo: at(420, 425), withVelocity: 300, thenHoldForDuration: 0.2)
        settle(1)
        let after = selectionBounds
        shot("w15c-15-corner-resized")
        XCTAssertGreaterThan(after.width, before.width + 70, "the corner did not resize: \(after)")
        // Free: the height follows the pointer (about 5 pt), not the width's ratio (about +63 pt).
        XCTAssertLessThan(after.height - before.height, 25, "the aspect ratio is still locked: \(before) -> \(after)")
        XCTAssertEqual(after.minX, before.minX, accuracy: 2, "the opposite corner moved")
        XCTAssertEqual(after.minY, before.minY, accuracy: 2, "the opposite corner moved")
    }

    /// A dotted rectangle resized from a corner showed its dots as blurred ovals,
    /// spaced differently along the sides: the shape's picture was stretched while it was resized. It is
    /// drawn again at the new size (its view keeps a scale of 1).
    func testDottedShapeIsDrawnAgainWhileResizedNotStretched() {
        launch(rectangle + "objects:dismissMenu;",
               extra: ["-NibAnyInput", "-NibTestHooks", "-editorShapeTool", "<7b2264617368223a22646f74746564222c227769647468223a347d>"])
        let field = app.element("debug.cmd")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("shapepreview 2 1\n")
        let answer = app.element("debug.answer")
        let end = Date().addingTimeInterval(3)
        while !(((answer.value as? String) ?? "").hasPrefix("a=")), Date() < end { settle(0.1) }
        let text = (answer.value as? String) ?? ""
        func value(_ key: String) -> Double {
            Double(text.split(separator: ";").first { $0.hasPrefix(key + "=") }?.split(separator: "=").last ?? "") ?? -1
        }
        XCTAssertEqual(value("a"), 1, accuracy: 0.01, "the shape's picture was stretched sideways: \(text)")
        XCTAssertEqual(value("d"), 1, accuracy: 0.01, "the shape's picture was stretched: \(text)")
        XCTAssertEqual(value("w"), 2 * value("w0"), accuracy: 2, "the shape was not drawn at the new width: \(text)")
        XCTAssertEqual(value("h"), value("h0"), accuracy: 2, "the height changed: \(text)")
        shot("handtry-c4-dotted-rectangle")
    }

    // MARK: One sub-bar

    func testPenTapOnAShapeKeepsOnlyThePenBar() {
        launch(rectangle + "objects:deselect;wait:0.5;tap:tool.writing;wait:0.8;")
        XCTAssertTrue(app.element("tool.writing").isSelected)
        let options = app.element("editor.toolOptions")
        XCTAssertTrue(options.exists, "the pen bar is not up")
        // A finger tap on the rectangle's left side selects it (Object Selection) with the pen still on.
        at(130, 360).tap()
        let bar = app.element("selection.actions")
        XCTAssertTrue(bar.waitForExistence(timeout: 3), "the tap did not select the shape")
        settle(0.6)
        shot("w15c-16-pen-shape-selected")
        XCTAssertFalse(app.element("shape.subbar").exists, "the Shapes sub-bar shows over the pen bar")
        XCTAssertTrue(options.exists && options.isHittable, "the pen bar went away")
        XCTAssertTrue(app.element("tool.writing").isSelected, "the pen is no longer the tool")
        // With the Lasso as the tool, a selected shape keeps its Shapes bar, alone.
        at(500, 600).tap()
        app.element("tool.lasso").tap()
        settle(0.5)
        at(130, 360).tap()
        XCTAssertTrue(app.element("shape.subbar").waitForExistence(timeout: 3), "the Shapes bar is gone with the Lasso")
        XCTAssertFalse(options.exists && options.isHittable, "two sub-bars with the Lasso")
        shot("w15c-16-lasso-shape-selected")
    }

    // MARK: Elements

    func testElementsHangsFromItsButtonAndEndsTextMode() {
        launch()
        app.element("tool.text").tap()
        let textBar = app.element("text.subbar")
        XCTAssertTrue(textBar.waitForExistence(timeout: 5))
        let barBottom = textBar.frame.maxY
        app.element("tool.element").tap()
        let tabs = app.element("elements.tabs")
        XCTAssertTrue(tabs.waitForExistence(timeout: 5))
        settle(0.8)
        shot("w15c-w14-12-elements-attached")
        XCTAssertFalse(textBar.exists, "the Text sub-bar stayed up under Elements")
        XCTAssertFalse(app.element("tool.text").isSelected, "Text still looks selected")
        let button = app.element("tool.element").frame
        // The card's title row starts right under the button, above where the sub-bar's bottom was.
        XCTAssertLessThan(tabs.frame.minY, barBottom + 60, "the card hangs under the sub-bar: tabs \(tabs.frame), bar bottom \(barBottom)")
        XCTAssertGreaterThan(tabs.frame.minY, button.maxY)
    }
}
