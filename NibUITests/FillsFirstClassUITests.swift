import XCTest

/// Fills behave like anything else the user drew, Scribble to Erase included. A shape snapped with Draw Shape and Fill Color
/// is an ink outline plus a fill object under it; each operation treats the two as one thing. Nib Ink on the pen,
/// as on a device.
@MainActor
final class FillsFirstClassUITests: PenAndShapeToolsUITests {

    /// This class's own tests; the tests it inherits run in PenAndShapeToolsUITests.
    static let ownTests = ["testScribbleOverAFilledShapeErasesIt", "testScribbleOverAWordOnABigBoxKeepsTheBox",
                           "testScribbleOverWritingInASmallBoxKeepsTheBox",
                           "testEraseByTypeFollowsTheOutlinesTool", "testFrontKeepsTheFillUnderTheInk",
                           "testLassoedFilledShapeIsNotHandwriting", "testShapeBarStyleKeepsAFilledShapeWhole",
                           "testRotateAndResizeKeepTheShapeWhole", "testHandleResizeKeepsTheFillWithItsOutline",
                           "testTiltedFilledShapeResizesWhole"]

    override func setUp() async throws {
        try await super.setUp()
        guard Self.ownTests.contains(where: { name.contains("\($0)]") }) else {
            throw XCTSkip("an inherited test; it runs in PenAndShapeToolsUITests")
        }
    }

    /// A pen scribble over a filled shape erases it, outline and fill, as one step; Undo brings both back and
    /// Redo takes both again. Fails without this PR: the scribble over the fill erased nothing and stayed as ink.
    func testScribbleOverAFilledShapeErasesIt() throws {
        launch()
        let r = box(0.15, 0.2, 0.3, 0.18)
        try drawFilledShape(r)
        key("p")
        waitForStatus("tool=pen;")
        settle(0.5)
        let before = count("strokes")
        shot("fill-scribble-before")
        try PathGesture.draw(zigzag(r.insetBy(dx: r.width * 0.12, dy: r.height * 0.15)), duration: 1.2)
        settle(1.2)
        shot("fill-scribble-after")
        waitForStatus("fills=0;", "the scribble left the fill")
        XCTAssertEqual(count("strokes"), before - 1, "the outline (and the scribble) should be gone: \(status)")

        undo()
        waitForStatus("fills=1;", "one undo did not bring the fill back")
        XCTAssertEqual(count("strokes"), before, "one undo did not bring the outline back with the fill: \(status)")
        settle(0.5)
        shot("fill-scribble-undone")

        app.typeKey("z", modifierFlags: [.command, .shift])
        settle(0.6)
        waitForStatus("fills=0;", "redo did not take the fill again")
        XCTAssertEqual(count("strokes"), before - 1, "redo did not take the outline again: \(status)")
    }

    /// A scribble over a word written on a big filled box erases the word and leaves the box (the scribble covers
    /// little of the box). Passes on main too; it keeps the new rule from taking every box a scribble touches.
    func testScribbleOverAWordOnABigBoxKeepsTheBox() throws {
        launch()
        let r = box(0.1, 0.15, 0.5, 0.4)
        try drawFilledShape(r)
        key("p")
        waitForStatus("tool=pen;")
        let before = count("strokes")
        // A "word": a gentle wave inside the box.
        let word = CGRect(x: r.midX - 40, y: r.midY - 10, width: 80, height: 20)
        try draw((0...16).map { k in
            CGPoint(x: word.minX + word.width * CGFloat(k) / 16, y: word.midY + sin(CGFloat(k) / 16 * .pi * 2) * word.height / 2)
        }, duration: 0.6)
        XCTAssertEqual(count("strokes"), before + 1, "the word was not written: \(status)")
        try PathGesture.draw(zigzag(word.insetBy(dx: -8, dy: -8)), duration: 1)
        settle(1.2)
        shot("fill-scribble-word")
        XCTAssertEqual(count("strokes"), before, "the scribble should take the word only: \(status)")
        waitForStatus("fills=1;", "the scribble over the word took the box")
    }

    /// A scribble over writing inside a small filled box takes the writing and keeps the box,
    /// fill and outline. The same scribble over the empty box takes the box (`testScribbleOverAFilledShapeErasesIt`).
    /// Before the fix, the scribble covered half the box's inside and took the box with the writing.
    func testScribbleOverWritingInASmallBoxKeepsTheBox() throws {
        launch()
        let r = box(0.15, 0.2, 0.3, 0.18)
        try drawFilledShape(r)
        key("p")
        waitForStatus("tool=pen;")
        settle(0.5)
        let before = count("strokes")
        // A title across most of the box: a wave inside it.
        let title = r.insetBy(dx: r.width * 0.2, dy: r.height * 0.3)
        try draw((0...24).map { k in
            CGPoint(x: title.minX + title.width * CGFloat(k) / 24,
                    y: title.midY + sin(CGFloat(k) / 24 * .pi * 3) * title.height / 2)
        }, duration: 0.8)
        XCTAssertEqual(count("strokes"), before + 1, "the title was not written: \(status)")
        try PathGesture.draw(zigzag(r.insetBy(dx: r.width * 0.12, dy: r.height * 0.15)), duration: 1.2)
        settle(1.2)
        shot("fill-scribble-title")
        XCTAssertEqual(count("strokes"), before, "the scribble should take the title only: \(status)")
        waitForStatus("fills=1;", "the scribble over the title took the box")
    }

    /// Erase by Type takes a filled shape by its outline's tool: a Pencil shape (Draw and Hold with Fill Color)
    /// stays under Pen and goes, fill and outline, under Pencil, in one undo step. Fails without this PR: Pen took
    /// the whole shape (the fill counted as Pen and the Nib Ink pencil outline's ink type said Pen too).
    func testEraseByTypeFollowsTheOutlinesTool() throws {
        launch()
        key("2")
        waitForStatus("tool=pencil;")
        let snap = try draw(Outlines.rectangle(box(0.15, 0.2, 0.3, 0.18)), duration: 1.6, hold: 1.0)
        XCTAssertTrue(snap.hasPrefix("rectangle"), "Draw and Hold did not snap: \(snap)")
        waitForStatus("fills=1;", "the held pencil shape has no fill")
        let strokes = count("strokes")
        XCTAssertGreaterThan(strokes, 0)
        eraseByType("pen")
        XCTAssertEqual(count("strokes"), strokes, "Erase by Type > Pen took the pencil outline: \(status)")
        waitForStatus("fills=1;", "Erase by Type > Pen took the pencil shape's fill")
        eraseByType("pencil")
        XCTAssertEqual(count("strokes"), 0, "Erase by Type > Pencil left the pencil outline: \(status)")
        waitForStatus("fills=0;", "Erase by Type > Pencil left the fill")
        shot("fill-erase-by-type-pencil")
        undo()
        waitForStatus("fills=1;", "one undo did not bring the fill back")
        XCTAssertEqual(count("strokes"), strokes, "one undo did not bring the outline back: \(status)")
    }

    /// Front on a selected filled shape keeps its fill under the ink (its outline and later strokes over it).
    /// Fails without this PR: the fill went over the ink item ("zorder=ink,shape").
    func testFrontKeepsTheFillUnderTheInk() throws {
        launch()
        let r = box(0.15, 0.2, 0.3, 0.18)
        try drawFilledShape(r)
        XCTAssertEqual(ask("zorder"), "zorder=shape,ink")
        key("v")
        waitForStatus("tool=lasso;")
        tapWindow(CGPoint(x: r.midX, y: r.midY))
        XCTAssertTrue(app.element("selection.actions").waitForExistence(timeout: 5), "the tap did not select the shape")
        _ = ask("objects front")
        settle(0.6)
        XCTAssertEqual(ask("zorder"), "zorder=shape,ink", "Front put the fill over the ink")
        undo()
        _ = ask("objects back")
        settle(0.6)
        XCTAssertEqual(ask("zorder"), "zorder=shape,ink")
    }

    /// A lasso round a filled shape alone offers no Edit Handwriting: its outline is a drawing, not words (Convert
    /// turned the outline into text and left the fill).
    func testLassoedFilledShapeIsNotHandwriting() throws {
        launch()
        let r = box(0.3, 0.2, 0.3, 0.2)
        try drawFilledShape(r)
        key("v")
        waitForStatus("tool=lasso;")
        try PathGesture.draw(Outlines.rectangle(r.insetBy(dx: -40, dy: -40)), duration: 1.2)
        settle(1)
        XCTAssertTrue(app.element("selection.actions").waitForExistence(timeout: 5), "the loop selected nothing")
        shot("fill-lasso-bar")
        XCTAssertFalse(app.element("selection.editHandwriting").exists, "a lassoed filled shape offers Edit Handwriting")
    }

    /// The shape bar on a tapped filled shape: Stroke Settings and the type tiles leave the fill as it is (they
    /// gave the fill an object outline of its own under the ink, or another type than its ink outline), and Fill
    /// Color off takes the fill away and keeps the ink outline (it drew a second outline). Fails without this PR.
    func testShapeBarStyleKeepsAFilledShapeWhole() throws {
        launch()
        let r = box(0.15, 0.2, 0.3, 0.18)
        try drawFilledShape(r)
        XCTAssertEqual(ask("fillinfo"), "fillinfo=rectangle:s0:f1:o1")
        let strokes = count("strokes")
        selectShape(r)
        XCTAssertFalse(app.element("shape.stroke").isEnabled, "Stroke Settings is on for a filled ink shape")
        _ = ask("objects stroke=4")
        XCTAssertEqual(ask("fillinfo"), "fillinfo=rectangle:s0:f1:o1", "Stroke Settings gave the fill an outline of its own")
        _ = ask("objects convertTo=ellipse")
        XCTAssertEqual(ask("fillinfo"), "fillinfo=rectangle:s0:f1:o1", "a type tile changed the fill alone")
        _ = ask("objects fill=off")
        waitForStatus("fills=0;", "Fill Color off left the fill (as an outline)")
        XCTAssertEqual(count("strokes"), strokes, "Fill Color off took the ink outline: \(status)")
        undo()
        waitForStatus("fills=1;", "one undo did not bring the fill back")
    }

    /// Rotate, then resize the selection evenly: the fill still matches its outline (`fillinfo` o1), so a later tap
    /// and move take both. (A one-axis stretch of a turned shape cannot keep the pair together; its handles keep
    /// proportions, `testTiltedFilledShapeResizesWhole`.)
    func testRotateAndResizeKeepTheShapeWhole() throws {
        launch()
        let r = box(0.25, 0.25, 0.25, 0.15)
        try drawFilledShape(r)
        selectShape(r)
        for (step, name) in [("rotateBy=30", "rotate"), ("scaleBy=1.6,1.6", "uniform resize")] {
            _ = ask("objects \(step)")
            settle(0.6)
            let info = ask("fillinfo")
            shot("fill-\(name.replacingOccurrences(of: " ", with: "-"))")
            XCTAssertTrue(info.hasSuffix(":o1"), "\(name): the fill lost its outline: \(info)")
        }
    }

    /// A grey-filled ellipse resized from a handle: the outline shrank, the fill kept its old height. A tall snapped ellipse's fill is stored wide and turned a quarter
    /// turn; while a handle was dragged its view scaled its own width by the page's x scale, so it stayed tall.
    /// The drag is the overlay's own pan from the bottom edge dot (`objects dragHandle`), held before the lift.
    /// Fails without this PR: the held fill keeps its height. After the lift fill and outline end together; Undo and Redo
    /// move both.
    func testHandleResizeKeepsTheFillWithItsOutline() throws {
        launch()
        let r = box(0.3, 0.12, 0.16, 0.5)
        try drawFilledShape(r, outline: Outlines.ellipse(r), duration: 1.5)
        selectShape(r)
        let v0 = fillView(), ink0 = inkBox()
        XCTAssertEqual(abs(v0.rot), .pi / 2, accuracy: 0.01, "the tall ellipse's fill is not turned a quarter turn: \(v0)")
        _ = ask("objects dragHandle=bottom,0,-80,hold")
        let live = fillView()
        shot("fill-resize-held")
        _ = ask("objects dragRelease")
        settle(0.8)
        let done = fillView(), ink1 = inkBox()
        shot("fill-resize-lifted")
        XCTAssertLessThan(ink1.height, ink0.height - 40, "the drag did not resize the outline: \(ink0) -> \(ink1)")
        XCTAssertEqual(live.view.height, done.box.height, accuracy: 2, "while resizing the fill kept another height: held \(live) lifted \(done)")
        XCTAssertEqual(live.view.width, done.box.width, accuracy: 2, "while resizing the fill had another width: held \(live) lifted \(done)")
        XCTAssertEqual(done.view.height, done.box.height, accuracy: 2, "after lifting the fill is drawn at another height: \(done)")
        assertSameBox(done.box, ink1, "after the bottom-edge drag")
        undo()
        settle(0.8)
        assertSameBox(fillView().box, inkBox(), "after Undo")
        XCTAssertEqual(inkBox().height, ink0.height, accuracy: 1, "Undo did not put the outline back")
        app.typeKey("z", modifierFlags: [.command, .shift])
        settle(0.8)
        assertSameBox(fillView().box, inkBox(), "after Redo")
        XCTAssertEqual(inkBox().height, ink1.height, accuracy: 1, "Redo did not resize the outline again")
    }

    /// A filled ellipse drawn at a tilt keeps it; its outline cannot be stretched along a page axis without its fill
    /// coming apart (the ink skews, the fill cannot), so its edge and corner handles keep proportions. Fails without this PR:
    /// a bottom-edge drag squashed the outline along the page's y axis and scaled the fill evenly.
    func testTiltedFilledShapeResizesWhole() throws {
        launch()
        let r = box(0.3, 0.15, 0.14, 0.45)
        try drawFilledShape(r, outline: Self.ellipse(r, tilt: 25 * .pi / 180))
        selectShape(r)
        let v0 = fillView()
        XCTAssertGreaterThan(abs(sin(2 * v0.rot)), 0.1, "the ellipse was snapped upright: \(v0)")
        assertSameBox(v0.box, inkBox(), "as drawn")
        for (name, d) in [("bottom", "0,-40"), ("right", "-30,0"), ("bottomRight", "-30,-30")] {
            let ink0 = inkBox()
            _ = ask("objects dragHandle=\(name),\(d)")
            settle(0.8)
            shot("fill-tilted-\(name)")
            let ink1 = inkBox()
            XCTAssertLessThan(ink1.width * ink1.height, ink0.width * ink0.height * 0.95,
                              "tilted, \(name): the drag did not resize: \(ink0) -> \(ink1)")
            assertSameBox(fillView().box, ink1, "tilted, \(name) handle")
            XCTAssertTrue(ask("fillinfo").hasSuffix(":o1"), "tilted, \(name): the fill lost its outline")
        }
    }

    private static func ellipse(_ r: CGRect, tilt: Double) -> [CGPoint] {
        Outlines.ellipse(r).map { p in
            let dx = p.x - r.midX, dy = p.y - r.midY
            return CGPoint(x: r.midX + dx * cos(tilt) - dy * sin(tilt), y: r.midY + dx * sin(tilt) + dy * cos(tilt))
        }
    }

    /// The fill's view frame and its stored turned box (page points) and its turn.
    private func fillView() -> (view: CGRect, box: CGRect, rot: Double) {
        let a = ask("fillview")
        func rect(_ key: String) -> CGRect {
            guard let r = a.range(of: key + "=") else { return .null }
            let v = a[r.upperBound...].prefix { $0 != ";" }.split(separator: ",").compactMap { Double($0) }
            return v.count == 4 ? CGRect(x: v[0], y: v[1], width: v[2], height: v[3]) : .null
        }
        let rot = a.range(of: "rot=").flatMap { Double(a[$0.upperBound...].prefix { $0 != ";" }) } ?? .nan
        return (rect("fillview"), rect("fillbox"), rot)
    }

    private func inkBox() -> CGRect {
        let v = ask("inkbox").replacingOccurrences(of: "inkbox=", with: "").split(separator: ",").compactMap { Double($0) }
        return v.count == 4 ? CGRect(x: v[0], y: v[1], width: v[2], height: v[3]) : .null
    }

    /// The fill's turned box and the outline's centre-line box agree within 4 pt on every side.
    private func assertSameBox(_ fill: CGRect, _ ink: CGRect, _ what: String) {
        for (a, b, side) in [(fill.minX, ink.minX, "left"), (fill.maxX, ink.maxX, "right"), (fill.minY, ink.minY, "top"),
                             (fill.maxY, ink.maxY, "bottom")] {
            XCTAssertEqual(a, b, accuracy: 4, "\(what): the fill's \(side) is off its outline's: fill \(fill) ink \(ink)")
        }
    }

    private func selectShape(_ r: CGRect) {
        key("v")
        waitForStatus("tool=lasso;")
        tapWindow(CGPoint(x: r.midX, y: r.midY))
        XCTAssertTrue(app.element("selection.actions").waitForExistence(timeout: 5), "the tap did not select the shape")
    }

    // MARK: Steps

    private func tapWindow(_ p: CGPoint) {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: p.x, dy: p.y)).tap()
        settle(0.8)
    }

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
        let gone = Date().addingTimeInterval(3)
        while app.keyboards.count > 0, Date() < gone { settle(0.1) }
        return value
    }

    /// More > Erase by Type > `kind`.
    private func eraseByType(_ kind: String) {
        app.element("editor.more").tap()
        app.element("more.eraseByType").tap()
        let item = app.element("more.erase.\(kind)")
        XCTAssertTrue(item.waitForExistence(timeout: 5), "Erase by Type did not open")
        item.tap()
        XCTAssertTrue(item.waitForNonExistence(timeout: 5), "the More menu stayed open")
        settle(1)
    }

    /// Draw Shape, a rectangle through `r` (window points): an ink outline with its fill.
    private func drawFilledShape(_ r: CGRect, outline: [CGPoint]? = nil, duration: Double = 1) throws {
        key("d")
        waitForStatus("tool=drawShape;")
        let before = max(count("fills"), 0)
        try draw(outline ?? Outlines.rectangle(r), duration: duration)
        waitForStatus("fills=\(before + 1);", "no fill")
    }

    /// A back-and-forth zigzag over `r`, top to bottom (window points).
    private func zigzag(_ r: CGRect, swings: Int = 8) -> [CGPoint] {
        (0...swings).map { k in
            CGPoint(x: k % 2 == 0 ? r.minX : r.maxX, y: r.minY + r.height * CGFloat(k) / CGFloat(swings))
        }
    }
}
