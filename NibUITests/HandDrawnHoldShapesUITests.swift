import XCTest

/// Shape completion for hand-drawn circles, triangles and the like: Draw and
/// Hold with Nib Ink on the pen, drawn as a quick hand draws (`HandOutlines`: round corners, bowed sides,
/// a close that overruns, a slightly oval circle), not tidy outlines. The shape must land
/// while the finger still rests, as one engine stroke and one undo step. The old
/// recogniser left both of these strokes as drawn.
@MainActor
final class HandDrawnHoldShapesUITests: PenAndShapeToolsUITests {

    func testHandDrawnTriangleAndCircleSnapWhileHeld() throws {
        launch()
        key("p")
        waitForStatus("tool=pen;")
        waitForStatus("engine=nib;", "the pen does not draw with Nib Ink")
        try snapAndUndo("triangle", HandOutlines.triangle(box(0.12, 0.15, 0.32, 0.3)), "triangle")
        try snapAndUndo("circle", HandOutlines.circle(square(0.55, 0.12, 0.3)), "circle")
        // Zoomed in: the hold radius stays 8 screen points and the shapes still snap. XCUITest's pinch does
        // not zoom the page on the simulator (PinchSnapSqueezeUITests), so the DEBUG pinch field ends one at 2x fit.
        let pinch = app.element("debug.pinch")
        XCTAssertTrue(pinch.waitForExistence(timeout: 5))
        pinch.tap()
        pinch.typeText("2,0\n")
        settle(1.5)
        XCTAssertGreaterThan(Double(value("zoom")) ?? 1, 1.3, "the page did not zoom: \(status)")
        try snapAndUndo("triangle-zoomed", HandOutlines.triangle(box(0.3, 0.3, 0.3, 0.25)), "triangle")
        try snapAndUndo("circle-zoomed", HandOutlines.circle(square(0.35, 0.3, 0.25)), "circle")
    }

    /// Draws `points`, rests 1.1 s (the hold is 0.72 s), lifts: the snap came during the rest, the page holds one engine
    /// stroke, and one undo takes it.
    private func snapAndUndo(_ name: String, _ points: [CGPoint], _ expected: String) throws {
        let held = count("hsnap")
        let snap = try draw(points, duration: 1.0, hold: 1.1)
        XCTAssertTrue(snap.hasPrefix(expected), "\(name): snap=\(snap)")
        settle(0.4)
        XCTAssertEqual(count("strokes"), 1, "\(name): \(status)")
        XCTAssertEqual(count("estrokes"), 1, "\(name): the snapped shape is not an engine stroke: \(status)")
        shot("s7-hold-\(name)")
        undo()
        waitForStatus("strokes=0;", "\(name): one undo did not take the shape:", timeout: 5)
        // The hold counter moves only in the snap under the resting finger (the status line is refreshed
        // inside that snap, before the count, so it is read after the undo).
        XCTAssertEqual(count("hsnap"), held + 1, "\(name): not snapped while the finger rested: \(status)")
    }
}
