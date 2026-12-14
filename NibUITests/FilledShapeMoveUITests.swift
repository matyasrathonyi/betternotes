import XCTest

/// A shape snapped with Draw Shape and Fill Color is an ink outline plus a fill object under it; a
/// tap on the shape selected the fill alone, so a move left the outline behind. Now the selection takes the
/// whole shape: fill and outline move together, undo puts both back, and after the notebook is closed and
/// opened again the shape still moves as one. Nib Ink on the pen, as on a device.
@MainActor
final class FilledShapeMoveUITests: PenAndShapeToolsUITests {

    /// This class's own tests. The tests it inherits run in PenAndShapeToolsUITests (and under Nib Ink in
    /// EngineShapesUITests); here they are skipped instead of run a third time.
    static let ownTests = ["testFilledShapeMovesWithItsOutline", "testTappedFilledShapeKeepsTheShapeBar",
                           "testDuplicateLeavesTheOriginalWhole", "testAlignMovesAFilledShapeAsOne",
                           "testOutlineTapAndLassoLoopTakeTheWholeShape"]

    override func setUp() async throws {
        try await super.setUp()
        guard Self.ownTests.contains(where: { name.contains("\($0)]") }) else {
            throw XCTSkip("an inherited test; it runs in PenAndShapeToolsUITests")
        }
    }

    /// Fails on the old code: the fill moved, the outline (ink box) stayed where it was.
    func testFilledShapeMovesWithItsOutline() throws {
        launch()
        let r = box(0.15, 0.2, 0.3, 0.18)
        try drawFilledShape(r)
        let ink0 = inkBox(), fill0 = try fillFrame()
        XCTAssertGreaterThan(ink0.width, 50, "no outline: \(ask("inkbox"))")
        shot("filled-shape-before")

        // The Lasso, a tap on the fill, a drag from inside the shape.
        try moveShape(r, by: CGVector(dx: 140, dy: 90), name: "first")
        let ink1 = inkBox(), fill1 = try fillFrame()
        let dx = fill1.minX - fill0.minX, dy = fill1.minY - fill0.minY
        XCTAssertGreaterThan(dx, 30, "the fill did not move: \(fill0) -> \(fill1)")
        XCTAssertEqual(ink1.minX - ink0.minX, dx, accuracy: 2, "the outline did not move with the fill: \(ink0) -> \(ink1), fill \(fill0) -> \(fill1)")
        XCTAssertEqual(ink1.minY - ink0.minY, dy, accuracy: 2, "the outline did not move with the fill: \(ink0) -> \(ink1), fill \(fill0) -> \(fill1)")

        // One undo puts both back.
        undo()
        settle(0.8)
        let ink2 = inkBox(), fill2 = try fillFrame()
        XCTAssertEqual(fill2.minX, fill0.minX, accuracy: 1, "undo did not put the fill back")
        XCTAssertEqual(fill2.minY, fill0.minY, accuracy: 1, "undo did not put the fill back")
        XCTAssertEqual(ink2.minX, ink0.minX, accuracy: 1, "undo did not put the outline back")
        XCTAssertEqual(ink2.minY, ink0.minY, accuracy: 1, "undo did not put the outline back")
        shot("filled-shape-undone")

        // Close the notebook, open it again: the shape still moves as one.
        app.element("editor.close").tap()
        let item = app.element("notebook.Shapes")
        XCTAssertTrue(item.waitForExistence(timeout: 15))
        item.tap()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 20))
        waitForStatus("fills=1;", "the fill is gone after reopening")
        settle(1)
        let ink3 = inkBox(), fill3 = try fillFrame()
        XCTAssertEqual(fill3.minX, fill0.minX, accuracy: 1)
        XCTAssertEqual(ink3.minX, ink0.minX, accuracy: 1)
        try moveShape(r, by: CGVector(dx: -60, dy: 120), name: "reopened")
        let ink4 = inkBox(), fill4 = try fillFrame()
        let dx4 = fill4.minX - fill3.minX, dy4 = fill4.minY - fill3.minY
        XCTAssertGreaterThan(dy4, 30, "after reopening the fill did not move: \(fill3) -> \(fill4)")
        XCTAssertEqual(ink4.minX - ink3.minX, dx4, accuracy: 2, "after reopening the outline stayed: \(ink3) -> \(ink4)")
        XCTAssertEqual(ink4.minY - ink3.minY, dy4, accuracy: 2, "after reopening the outline stayed: \(ink3) -> \(ink4)")
    }

    /// A tapped filled shape keeps the shape bar (Shape Style first, Lock Shape in More), not
    /// the transform bar; Edit Shape is off (it would move the fill's corners away from the ink outline).
    /// Fails on the old code: the tap showed the transform bar (Align, no Shape Style).
    func testTappedFilledShapeKeepsTheShapeBar() throws {
        launch()
        let r = box(0.15, 0.2, 0.3, 0.18)
        try drawFilledShape(r)
        key("v")
        waitForStatus("tool=lasso;")
        tapWindow(try fill().center)
        XCTAssertTrue(app.element("selection.actions").waitForExistence(timeout: 5), "the tap did not select the shape")
        shot("filled-shape-bar")
        XCTAssertTrue(app.element("shape.style").waitForExistence(timeout: 3), "the tapped filled shape has no Shape Style (shape bar)")
        XCTAssertFalse(app.element("selection.align").exists, "the tapped filled shape shows the transform bar")
        XCTAssertFalse(app.element("shape.edit").isEnabled, "Edit Shape is on for a filled ink shape")
        app.element("selection.more").tap()
        let lock = app.buttons["Lock Shape"].firstMatch
        XCTAssertTrue(lock.waitForExistence(timeout: 3), "Lock Shape is not in More")
        shot("filled-shape-more")
        lock.tap()
        settle(0.8)
        XCTAssertTrue(app.element("selection.lock").waitForExistence(timeout: 3), "Lock Shape did not lock the shape")
        // Locked: a drag from inside moves neither the fill nor its outline.
        let ink0 = inkBox(), fill0 = try fillFrame()
        let inside = try fill().center
        let origin = app.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: inside.x, dy: inside.y))
            .press(forDuration: 0.3, thenDragTo: origin.withOffset(CGVector(dx: inside.x + 120, dy: inside.y + 60)),
                   withVelocity: 400, thenHoldForDuration: 0.2)
        settle(1)
        shot("filled-shape-locked-drag")
        let ink1 = inkBox(), fill1 = try fillFrame()
        XCTAssertEqual(fill1.minX, fill0.minX, accuracy: 0.5, "the locked fill moved: \(fill0) -> \(fill1)")
        XCTAssertEqual(ink1.minX, ink0.minX, accuracy: 0.5, "the locked shape's outline moved: \(ink0) -> \(ink1)")
    }

    /// A duplicate of a large filled shape lands 20 pt off; it kept the original's outline
    /// date, so the original's fill matched the copy's outline too and a move of the original took it.
    /// Fails on the old code: the copy's outline left with the original.
    func testDuplicateLeavesTheOriginalWhole() throws {
        launch()
        let r = box(0.08, 0.1, 0.6, 0.45)
        try drawFilledShape(r)
        key("v")
        waitForStatus("tool=lasso;")
        tapWindow(try fill().center)
        XCTAssertTrue(app.element("selection.actions").waitForExistence(timeout: 5), "the tap did not select the shape")
        app.element("selection.duplicate").tap()
        settle(1)
        waitForStatus("fills=2;", "Duplicate made no second fill")
        tapWindow(CGPoint(x: r.maxX + 200, y: r.maxY + 120))
        let fills0 = shapes()
        XCTAssertEqual(fills0.count, 2, "\(ask("objframes"))")
        let boxes0 = inkBoxes().sorted { $0.minX < $1.minX }
        XCTAssertEqual(boxes0.count, 2, "two outlines expected: \(ask("inkboxes"))")
        // The rule's room is 10% of the fill's size on each axis: past about 250 pt it reaches the copy's
        // outline 20 pt off (with the stroke's width).
        XCTAssertGreaterThan(boxes0.first?.width ?? 0, 260, "the shape is not wide enough for the review case: \(boxes0)")
        XCTAssertGreaterThan(boxes0.first?.height ?? 0, 260, "the shape is not tall enough for the review case: \(boxes0)")
        let original = fills0[0], copy = fills0[1]
        shot("filled-shape-duplicated")

        // A tap on the original where the copy does not cover it (its left side), a drag from there.
        let k = (copy.center.x - original.center.x) / (copy.frame.midX - original.frame.midX)
        let p = CGPoint(x: original.center.x - (original.frame.width / 2 - 10) * k, y: original.center.y)
        tapWindow(p)
        XCTAssertTrue(app.element("selection.actions").waitForExistence(timeout: 5), "the tap did not select the original")
        let origin = app.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: p.x, dy: p.y))
            .press(forDuration: 0.3, thenDragTo: origin.withOffset(CGVector(dx: p.x + 150, dy: p.y + 60)),
                   withVelocity: 400, thenHoldForDuration: 0.2)
        settle(1)
        shot("filled-shape-original-moved")
        let fills1 = shapes()
        let movedFill = try XCTUnwrap(fills1.first { abs($0.frame.minX - original.frame.minX) > 30 }, "the original did not move: \(fills1)")
        let dx = movedFill.frame.minX - original.frame.minX, dy = movedFill.frame.minY - original.frame.minY
        let boxes1 = inkBoxes()
        // The copy's outline is where it was; the original's moved with its fill.
        XCTAssertTrue(boxes1.contains { abs($0.minX - boxes0[1].minX) < 1 && abs($0.minY - boxes0[1].minY) < 1 },
                      "the copy's outline left with the original: \(boxes0) -> \(boxes1), fill moved \(dx), \(dy)")
        XCTAssertTrue(boxes1.contains { abs($0.minX - boxes0[0].minX - dx) < 2 && abs($0.minY - boxes0[0].minY - dy) < 2 },
                      "the original's outline did not move with its fill: \(boxes0) -> \(boxes1), fill moved \(dx), \(dy)")
    }

    /// Align on a lasso selection with a filled shape and loose ink moved the fill by its own offset and the
    /// outline with the ink group, splitting the shape.
    func testAlignMovesAFilledShapeAsOne() throws {
        launch()
        let r = box(0.5, 0.2, 0.25, 0.18)  // room on its left for the loose ink and the loop
        try drawFilledShape(r)
        // Loose ink to the left of the shape: Align Left lines everything up with its left edge.
        key("p")
        waitForStatus("tool=pen;")
        try draw([CGPoint(x: r.minX - 160, y: r.maxY + 40), CGPoint(x: r.minX - 120, y: r.maxY + 48),
                  CGPoint(x: r.minX - 80, y: r.maxY + 42)], duration: 0.5)
        let fill0 = try fillFrame()
        let boxes0 = inkBoxes()
        XCTAssertEqual(boxes0.count, 2, "\(ask("inkboxes"))")
        let outline0 = try XCTUnwrap(boxes0.max { $0.width * $0.height < $1.width * $1.height })
        // The Lasso around both.
        key("v")
        waitForStatus("tool=lasso;")
        try PathGesture.draw(Outlines.rectangle(CGRect(x: r.minX - 200, y: r.minY - 40, width: r.width + 240,
                                                       height: r.height + 120)), duration: 1.2)
        XCTAssertTrue(app.element("selection.actions").waitForExistence(timeout: 5), "the lasso selected nothing")
        // Align sits on the Transform bar.
        let transform = app.element("selection.transform")
        XCTAssertTrue(transform.waitForExistence(timeout: 3), "no Transform on the lasso bar")
        transform.tap()
        settle(0.6)
        let align = app.element("selection.align")
        XCTAssertTrue(align.waitForExistence(timeout: 3), "no Align on the Transform bar")
        align.tap()
        let left = app.buttons["Align Left"].firstMatch
        XCTAssertTrue(left.waitForExistence(timeout: 3), "no Align Left")
        XCTAssertTrue(left.isEnabled, "Align is off for a filled shape and loose ink")
        left.tap()
        settle(1)
        shot("filled-shape-aligned")
        let fill1 = try fillFrame()
        let outline1 = try XCTUnwrap(inkBoxes().max { $0.width * $0.height < $1.width * $1.height })
        let dx = fill1.minX - fill0.minX
        XCTAssertLessThan(dx, -50, "Align Left did not move the shape: \(fill0) -> \(fill1)")
        XCTAssertEqual(outline1.minX - outline0.minX, dx, accuracy: 2,
                       "the outline did not move with its fill: \(outline0) -> \(outline1), fill \(fill0) -> \(fill1)")
        XCTAssertEqual(outline1.minY - outline0.minY, fill1.minY - fill0.minY, accuracy: 2, "the outline moved apart vertically")
    }

    /// A lasso poke on a filled object used to move only the fill. The poke inside the fill is `testFilledShapeMovesWithItsOutline`; here the
    /// other ways in: a Lasso tap on the outline itself (just outside the fill), and a lasso loop around the shape.
    /// Each drag moves outline and fill together; one Undo puts both back. The outline tap fails on main's code
    /// (it selected the outline alone, and the fill stayed).
    func testOutlineTapAndLassoLoopTakeTheWholeShape() throws {
        launch()
        let r = box(0.3, 0.2, 0.3, 0.2)
        try drawFilledShape(r)
        key("v")
        waitForStatus("tool=lasso;")
        let ink0 = inkBox(), fill0 = try fillFrame()
        let ways: [(String, () throws -> Void)] = [
            ("outline tap", { self.tapWindow(CGPoint(x: r.minX - 2, y: r.midY)) }),
            ("lasso loop", {
                try PathGesture.draw(Outlines.rectangle(r.insetBy(dx: -40, dy: -40)), duration: 1.2)
                self.settle(1)
            }),
        ]
        for (name, select) in ways {
            try select()
            XCTAssertTrue(app.element("selection.actions").waitForExistence(timeout: 5), "\(name): nothing selected")
            let inside = try fill().center
            let origin = app.coordinate(withNormalizedOffset: .zero)
            origin.withOffset(CGVector(dx: inside.x, dy: inside.y))
                .press(forDuration: 0.3, thenDragTo: origin.withOffset(CGVector(dx: inside.x + 120, dy: inside.y + 70)),
                       withVelocity: 400, thenHoldForDuration: 0.2)
            settle(1)
            shot("filled-shape-\(name.replacingOccurrences(of: " ", with: "-"))")
            let ink1 = inkBox(), fill1 = try fillFrame()
            let dx = fill1.minX - fill0.minX, dy = fill1.minY - fill0.minY
            XCTAssertGreaterThan(dx, 30, "\(name): the fill did not move: \(fill0) -> \(fill1), ink \(ink0) -> \(ink1)")
            XCTAssertEqual(ink1.minX - ink0.minX, dx, accuracy: 2, "\(name): the outline did not move with the fill: \(ink0) -> \(ink1)")
            XCTAssertEqual(ink1.minY - ink0.minY, dy, accuracy: 2, "\(name): the outline did not move with the fill: \(ink0) -> \(ink1)")
            undo()
            settle(0.8)
            let ink2 = inkBox(), fill2 = try fillFrame()
            XCTAssertEqual(fill2.minX, fill0.minX, accuracy: 1, "\(name): undo did not put the fill back")
            XCTAssertEqual(ink2.minX, ink0.minX, accuracy: 1, "\(name): undo did not put the outline back")
            tapWindow(CGPoint(x: r.maxX + 200, y: r.maxY + 150))
        }
    }

    // MARK: Steps

    /// Draw Shape, a rectangle through `r` (window points): an ink outline with its fill.
    private func drawFilledShape(_ r: CGRect) throws {
        key("d")
        waitForStatus("tool=drawShape;")
        let before = max(count("fills"), 0)
        try draw(Outlines.rectangle(r), duration: 1)
        waitForStatus("fills=\(before + 1);", "no fill")
    }

    /// With the Lasso: a tap inside the shape `r` (window points, as drawn) selects it, a drag from there
    /// moves it; the selection is put down after.
    private func moveShape(_ r: CGRect, by v: CGVector, name: String) throws {
        key("v")
        waitForStatus("tool=lasso;")
        let inside = try fill().center
        tapWindow(inside)
        XCTAssertTrue(app.element("selection.actions").waitForExistence(timeout: 5), "\(name): the tap did not select the shape")
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let from = origin.withOffset(CGVector(dx: inside.x, dy: inside.y))
        from.press(forDuration: 0.3, thenDragTo: origin.withOffset(CGVector(dx: inside.x + v.dx, dy: inside.y + v.dy)),
                   withVelocity: 400, thenHoldForDuration: 0.2)
        settle(1)
        shot("filled-shape-moved-\(name)")
        tapWindow(CGPoint(x: r.maxX + 260, y: r.maxY + 260))
    }

    private func tapWindow(_ p: CGPoint) {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: p.x, dy: p.y)).tap()
        settle(0.8)
    }

    private static func rect(_ s: some StringProtocol) -> CGRect? {
        let v = s.split(separator: ",").compactMap { Double($0) }
        return v.count == 4 ? CGRect(x: v[0], y: v[1], width: v[2], height: v[3]) : nil
    }

    private func inkBox() -> CGRect {
        Self.rect(ask("inkbox").replacingOccurrences(of: "inkbox=", with: "")) ?? .null
    }

    /// Each stroke's box on the current page (`inkboxes`), page points.
    private func inkBoxes() -> [CGRect] {
        ask("inkboxes").replacingOccurrences(of: "inkboxes=", with: "").split(separator: "|").compactMap { Self.rect($0) }
    }

    private func shapes() -> [(kind: String, frame: CGRect, center: CGPoint)] {
        objects().filter { $0.kind == "shape" }.sorted { $0.frame.minX < $1.frame.minX }
    }

    private func fill() throws -> (kind: String, frame: CGRect, center: CGPoint) {
        try XCTUnwrap(shapes().first, "no fill: \(ask("objframes"))")
    }

    private func fillFrame() throws -> CGRect { try fill().frame }

    private func ask(_ text: String) -> String {
        let field = app.element("debug.cmd")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let answer = app.element("debug.answer")
        let before = (answer.value as? String) ?? ""
        field.tap()
        field.typeText(text + "\n")
        let end = Date().addingTimeInterval(2)
        while ((answer.value as? String) ?? "") == before, Date() < end { settle(0.1) }
        let value = (answer.value as? String) ?? ""
        // The on-screen keyboard of the command field covers the lower half of the page until it goes.
        let gone = Date().addingTimeInterval(3)
        while app.keyboards.count > 0, Date() < gone { settle(0.1) }
        return value
    }

    /// `objframes`: kind, page frame and window centre of every object on the current page.
    private func objects() -> [(kind: String, frame: CGRect, center: CGPoint)] {
        let answer = ask("objframes")
        guard let list = answer.components(separatedBy: "objs=").last?.components(separatedBy: ";").first,
              !list.isEmpty else { return [] }
        return list.components(separatedBy: "|").compactMap { item in
            let parts = item.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { return nil }
            let halves = parts[1].split(separator: "@")
            let f = halves.first?.split(separator: ",").compactMap { Double($0) } ?? []
            let c = halves.last?.split(separator: ",").compactMap { Double($0) } ?? []
            guard f.count == 4, c.count == 2 else { return nil }
            return (String(parts[0]), CGRect(x: f[0], y: f[1], width: f[2], height: f[3]), CGPoint(x: c[0], y: c[1]))
        }
    }
}
