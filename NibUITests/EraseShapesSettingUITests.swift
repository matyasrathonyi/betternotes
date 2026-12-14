import XCTest

/// Settings > Pen Gestures > Erase Shapes and Highlighter. Off: snapped ink shapes (with their
/// fills) and highlighter strokes are kept from the eraser (every mode) and from Scribble to Erase. On (the default):
/// they are erased like any ink. Nib Ink on the pen, highlighter and pencil, as on a device.
@MainActor
final class EraseShapesSettingUITests: PenAndShapeToolsUITests {

    /// This class's own tests; the tests it inherits run in PenAndShapeToolsUITests.
    static let ownTests = ["testOffKeepsShapesAndHighlighterFromTheEraser", "testOnErasesShapesAndHighlighter",
                           "testOffKeepsShapesAndHighlighterFromTheScribble"]

    override func setUp() async throws {
        try await super.setUp()
        guard Self.ownTests.contains(where: { name.contains("\($0)]") }) else {
            throw XCTSkip("an inherited test; it runs in PenAndShapeToolsUITests")
        }
    }

    /// The saved Pen Gestures settings with Erase Shapes and Highlighter `on`, as a launch argument.
    private func gestures(eraseShapes on: Bool) -> [String] {
        let json = #"{"scribbleToErase":true,"eraseShapesAndHighlighter":\#(on),"circleToLasso":true}"#
        return ["-editorPenGestures", "<" + Data(json.utf8).map { String(format: "%02x", $0) }.joined() + ">"]
    }

    /// A gentle wave across `r` (a word), window points.
    private func wave(_ r: CGRect) -> [CGPoint] {
        (0...20).map { k in
            CGPoint(x: r.minX + r.width * CGFloat(k) / 20, y: r.midY + sin(CGFloat(k) / 20 * .pi * 2) * r.height / 2)
        }
    }

    /// One column, top to bottom: a snapped line (Draw Shape), a filled rectangle (Draw Shape with its fill), a
    /// highlighter stroke and a pen word. Returns the rectangle and the column.
    private func drawColumn() throws -> (rect: CGRect, column: CGRect) {
        let column = box(0.15, 0.12, 0.3, 0.62)
        key("d")
        waitForStatus("tool=drawShape;")
        let y0 = column.minY + 10
        let snap = try draw([CGPoint(x: column.minX, y: y0), CGPoint(x: column.midX, y: y0 + 1),
                             CGPoint(x: column.maxX, y: y0)], duration: 0.6)
        XCTAssertNotEqual(snap, "none", "the line did not snap: \(status)")
        let rect = CGRect(x: column.minX, y: column.minY + column.height * 0.2, width: column.width, height: column.height * 0.25)
        try draw(Outlines.rectangle(rect), duration: 1)
        waitForStatus("fills=1;", "no fill")
        key("h")
        waitForStatus("tool=highlighter;")
        let hy = column.minY + column.height * 0.62
        try draw([CGPoint(x: column.minX, y: hy), CGPoint(x: column.midX, y: hy + 2), CGPoint(x: column.maxX, y: hy)],
                 duration: 0.5)
        key("p")
        waitForStatus("tool=pen;")
        try draw(wave(CGRect(x: column.minX, y: column.minY + column.height * 0.82, width: column.width, height: 20)),
                 duration: 0.6)
        XCTAssertEqual(count("strokes"), 4, "line, rectangle, highlighter and word: \(status)")
        return (rect, column)
    }

    /// The eraser goes down the middle of the column.
    private func eraseDown(_ column: CGRect) throws {
        try PathGesture.draw([CGPoint(x: column.midX, y: column.minY - 10), CGPoint(x: column.midX + 3, y: column.maxY + 10)],
                             duration: 0.8)
        settle(1.2)
    }

    /// Off: the Stroke eraser takes the pen word only; the Precision eraser cuts nothing of what is left. Fails
    /// without the fix: the eraser took the line, the rectangle with its fill and the highlighter stroke too.
    func testOffKeepsShapesAndHighlighterFromTheEraser() throws {
        launch(gestures(eraseShapes: false))
        let (rect, column) = try drawColumn()
        key("e")
        waitForStatus("tool=eraser;")
        selectEraserMode("stroke")
        try eraseDown(column)
        shot("eraseshapes-off-stroke")
        XCTAssertEqual(count("strokes"), 3, "the Stroke eraser should take the word only: \(status)")
        waitForStatus("fills=1;", "the Stroke eraser took the fill")
        let ink = shapePixels(column)
        selectEraserMode("precision")
        try eraseDown(column)
        shot("eraseshapes-off-precision")
        XCTAssertEqual(count("strokes"), 3, "the Precision eraser took a stroke: \(status)")
        waitForStatus("fills=1;", "the Precision eraser took the fill")
        XCTAssertGreaterThan(Double(shapePixels(column)), Double(ink) * 0.97, "the Precision eraser cut a kept stroke")
        XCTAssertGreaterThan(shapePixels(rect), 200, "the rectangle's outline is not drawn")
    }

    /// On (the default): the Stroke eraser takes everything it crosses, the rectangle with its fill. Passes on main
    /// too; it keeps the setting from protecting shapes when on.
    func testOnErasesShapesAndHighlighter() throws {
        launch(gestures(eraseShapes: true))
        let (_, column) = try drawColumn()
        key("e")
        waitForStatus("tool=eraser;")
        selectEraserMode("stroke")
        try eraseDown(column)
        shot("eraseshapes-on-stroke")
        XCTAssertEqual(count("strokes"), 0, "the Stroke eraser should take every stroke it crossed: \(status)")
        waitForStatus("fills=0;", "the Stroke eraser left the fill")
    }

    /// Off: a pen scribble over a snapped line, a highlighter stroke and a word takes the word only. Fails without
    /// the fix: the scribble took the line, and the Nib Ink highlighter stroke too (its ink type is not marker).
    func testOffKeepsShapesAndHighlighterFromTheScribble() throws {
        launch(gestures(eraseShapes: false))
        let area = box(0.15, 0.2, 0.3, 0.16)
        key("d")
        waitForStatus("tool=drawShape;")
        let y1 = area.minY + area.height * 0.2
        let snap = try draw([CGPoint(x: area.minX, y: y1), CGPoint(x: area.midX, y: y1 + 1), CGPoint(x: area.maxX, y: y1)],
                            duration: 0.6)
        XCTAssertNotEqual(snap, "none", "the line did not snap: \(status)")
        key("h")
        waitForStatus("tool=highlighter;")
        let y2 = area.midY
        try draw([CGPoint(x: area.minX, y: y2), CGPoint(x: area.midX, y: y2 + 2), CGPoint(x: area.maxX, y: y2)], duration: 0.5)
        key("p")
        waitForStatus("tool=pen;")
        try draw(wave(CGRect(x: area.minX, y: area.minY + area.height * 0.72, width: area.width, height: area.height * 0.2)),
                 duration: 0.6)
        XCTAssertEqual(count("strokes"), 3, "line, highlighter and word: \(status)")
        try PathGesture.draw((0...8).map { k in
            CGPoint(x: k % 2 == 0 ? area.minX - 6 : area.maxX + 6, y: area.minY - 6 + (area.height + 12) * CGFloat(k) / 8)
        }, duration: 1.2)
        settle(1.2)
        shot("eraseshapes-off-scribble")
        XCTAssertEqual(count("strokes"), 2, "the scribble should take the word only (and go itself): \(status)")
    }
}
