import XCTest

/// Whiteboards draw, erase, lasso, hover and undo on Nib Ink, as notebook pages do.
/// Strokes are real finger drags on the board (`-NibAnyInput`, the Pencil's stand-in); the board's `debug.cmd` hooks
/// (BoardTestHooks.swift) pick tools and read the board's model. Every test here failed on the board before it moved to
/// Nib Ink (its strokes were PencilKit strokes, its erasers PencilKit's, its undo PencilKit's).
@MainActor
final class BoardNibInkUITests: XCTestCase {
    var app: XCUIApplication!
    private var root = ""

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    private func launch(_ extra: [String] = [], root existing: String? = nil) {
        root = existing ?? "uitest-boardink-\(UUID().uuidString)"
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", root, "-libraryViewMode", "grid", "-librarySort", "modified",
                               "-NibTestHooks", "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>",
                               "-NibAnyInput", "-NibAppearance", "light",
                               "-NibHoverSystemPreview", "YES", "-NibNewWhiteboard", "Ink Board"] + extra
        app.launch()
        XCTAssertTrue(app.element("board.canvas").waitForExistence(timeout: 30), "whiteboard did not open")
        XCTAssertTrue(app.element("debug.cmd").waitForExistence(timeout: 10), "no board test hooks")
        settle(1)
    }

    private func settle(_ s: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }

    @discardableResult
    private func command(_ text: String) -> String {
        let field = app.element("debug.cmd")
        let answer = app.element("debug.answer")
        let before = (answer.value as? String) ?? ""
        field.tap()
        field.typeText(text + "\n")
        let end = Date().addingTimeInterval(3)
        while ((answer.value as? String) ?? "") == before, Date() < end { settle(0.1) }
        return (answer.value as? String) ?? ""
    }

    private func status() -> [String: String] { fields(command("bstatus")) }

    private func fields(_ s: String) -> [String: String] {
        var out: [String: String] = [:]
        for part in s.split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2 { out[kv[0]] = kv[1] }
        }
        return out
    }

    private func int(_ f: [String: String], _ k: String) -> Int { Int(f[k] ?? "") ?? -1 }

    private var canvas: XCUIElement { app.element("board.canvas") }

    private func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
        canvas.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
    }

    /// A finger stroke from `a` to `b` (fractions of the board on screen).
    private func drag(_ a: (CGFloat, CGFloat), _ b: (CGFloat, CGFloat)) {
        at(a.0, a.1).press(forDuration: 0.05, thenDragTo: at(b.0, b.1), withVelocity: .slow, thenHoldForDuration: 0.05)
        settle(0.5)
    }

    private func undo() { app.element("editor.undo").tap(); settle(0.6) }
    private func redo() { app.element("editor.redo").tap(); settle(0.6) }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] else { return }
        let url = URL(filePath: dir, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: url.appending(path: "\(name).png"))
    }

    /// Board rect of the ink (`bounds=x,y,w,h`).
    private func bounds(_ f: [String: String]) -> CGRect? {
        let v = (f["bounds"] ?? "").split(separator: ",").compactMap { Double($0) }
        return v.count == 4 ? CGRect(x: v[0], y: v[1], width: v[2], height: v[3]) : nil
    }

    // MARK: Tools

    /// Every Nib Ink tool draws a Nib Ink stroke on the board (tagged, on the surface, PencilKit's gesture off), each
    /// stroke is one undo step through the board's document, and tape becomes a strip.
    func testEveryToolDrawsNibInkWithOneUndoStep() {
        launch()
        let tools = ["ball", "fountain", "brush", "pencil", "highlighter", "shape"]
        for (i, tool) in tools.enumerated() {
            let picked = fields(command("btool \(tool)"))
            XCTAssertEqual(picked["nib"], "1", "\(tool): Nib Ink does not take the pen: \(picked)")
            XCTAssertEqual(picked["canvas"], "none", "\(tool): the board has a PencilKit canvas: \(picked)")
            XCTAssertEqual(picked["pkgesture"], "0", "\(tool): PencilKit's drawing gesture is on: \(picked)")
            let y = 0.2 + CGFloat(i) * 0.1
            drag((0.25, y), (0.7, y + 0.03))
            let f = status()
            XCTAssertEqual(int(f, "engine"), i + 1, "\(tool): not a Nib Ink stroke: \(f)")
            XCTAssertEqual(int(f, "pk"), 0, "\(tool): a PencilKit stroke: \(f)")
            XCTAssertEqual(int(f, "surface"), i + 1, "\(tool): the surface does not hold it: \(f)")
            XCTAssertEqual(int(f, "cstrokes"), 0, "\(tool): the PencilKit canvas holds ink: \(f)")
        }
        let tags = (status()["tools"] ?? "").split(separator: ",").map(String.init)
        XCTAssertEqual(tags, ["ballPen", "fountainPen", "brushPen", "pencil", "highlighter", "ballPen"], "engine tools as stored")
        shot("board-ink-every-tool")
        // One undo removes one stroke, one redo brings it back.
        undo()
        XCTAssertEqual(int(status(), "engine"), tools.count - 1, "one undo is not one stroke")
        XCTAssertEqual(int(status(), "surface"), tools.count - 1, "the surface kept the undone stroke")
        redo()
        let back = status()
        XCTAssertEqual(int(back, "engine"), tools.count, "redo: \(back)")
        XCTAssertEqual(back["redo"], "0", "more than one step to redo")

        // A highlighter stroke across the pen lines: the lines show through it (its layer multiplies with the board).
        command("btool highlighter")
        drag((0.5, 0.15), (0.52, 0.8))
        shot("board-highlighter-over-ink")
        undo()

        // Tape: the engine stroke becomes a strip, not ink.
        command("btool tape")
        drag((0.25, 0.85), (0.6, 0.85))
        let made = NSPredicate(format: "value == %@", "tape 1")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: made, object: canvas)], timeout: 8), .completed,
                       "the tape stroke did not become a strip (value \(String(describing: canvas.value)))")
        XCTAssertEqual(int(status(), "engine"), tools.count, "tape left ink")
    }

    // MARK: Erasers

    /// Each of the three erasers is Nib's on the board: it changes the Nib Ink strokes it crosses (Precision masks,
    /// Standard splits, Stroke removes), PencilKit erases nothing, and the gesture is one undo step (undo, redo).
    func testThreeErasersAreNibsWithOneUndoStep() {
        launch()
        command("btool ball")
        for y in [0.35, 0.45, 0.55] as [CGFloat] { drag((0.3, y), (0.7, y)) }
        let drawn = status()
        XCTAssertEqual(int(drawn, "engine"), 3, "\(drawn)")
        for (mode, x) in [("precision", 0.4), ("standard", 0.5), ("stroke", 0.6)] as [(String, CGFloat)] {
            let before = status()
            let picked = fields(command("btool \(mode)"))
            XCTAssertEqual(picked["canvas"], "none", "\(mode): the board has a PencilKit canvas: \(picked)")
            XCTAssertEqual(picked["pkgesture"], "0", "\(mode): PencilKit's gesture is on: \(picked)")
            drag((x, 0.25), (x, 0.65))
            let after = status()
            XCTAssertEqual(int(after, "pk"), 0, "\(mode): erasing left PencilKit strokes: \(after)")
            switch mode {
            case "precision":
                XCTAssertGreaterThan(int(after, "masked"), int(before, "masked"), "\(mode) masked nothing: \(after)")
            case "standard":
                XCTAssertGreaterThan(int(after, "engine"), int(before, "engine"), "\(mode) split nothing: \(after)")
            default:
                XCTAssertLessThan(int(after, "engine"), int(before, "engine"), "\(mode) removed nothing: \(after)")
            }
            // One step: undo brings back exactly the board before the gesture, redo the erased one.
            undo()
            let undone = status()
            XCTAssertEqual(undone["engine"], before["engine"], "\(mode): undo: \(undone)")
            XCTAssertEqual(undone["masked"], before["masked"], "\(mode): undo masks: \(undone)")
            redo()
            let redone = status()
            XCTAssertEqual(redone["engine"], after["engine"], "\(mode): redo: \(redone)")
            XCTAssertEqual(redone["masked"], after["masked"], "\(mode): redo masks: \(redone)")
            XCTAssertEqual(redone["redo"], "0", "\(mode): more than one step to redo")
            shot("board-eraser-\(mode)")
        }
    }

    // A board's PencilKit strokes (made before stage 3a) are no longer read since stage 3c (tiles are `.nibink`, engine
    // strokes only): BoardInkFileUITests.testOldPencilKitTilesAreNotReadAndStayOnDisk replaces the test that erased them.

    // MARK: Lasso

    /// The lasso lifts a Nib Ink stroke, a finger drag moves it, and it lands moved, still a Nib Ink stroke, in one
    /// undo step.
    func testLassoMovesNibInkInOneStep() {
        launch()
        command("btool ball")
        drag((0.3, 0.5), (0.5, 0.5))
        let drawn = status()
        guard let b0 = bounds(drawn) else { return XCTFail("no ink: \(drawn)") }
        command("btool lasso")
        XCTAssertEqual(command("blasso \(Int(b0.minX - 30)) \(Int(b0.minY - 30)) \(Int(b0.width + 60)) \(Int(b0.height + 60))"),
                       "lassoed")
        let end = Date().addingTimeInterval(5)
        while command("bsel?") != "selected=1", Date() < end { settle(0.3) }
        XCTAssertEqual(command("bsel?"), "selected=1", "the lasso selected nothing")
        settle(0.5)
        // Drag the selection with a finger from its middle, 0.1 of the board's width to the right.
        at(0.4, 0.5).press(forDuration: 0.3, thenDragTo: at(0.5, 0.5), withVelocity: .slow, thenHoldForDuration: 0.1)
        settle(1)
        let moved = status()
        guard let b1 = bounds(moved) else { return XCTFail("no ink: \(moved)") }
        XCTAssertEqual(int(moved, "engine"), 1, "the moved stroke is not Nib Ink: \(moved)")
        XCTAssertEqual(int(moved, "pk"), 0, "\(moved)")
        // The selection drag starts after the pan's slop, as on a page: the move is most of the finger's, along it.
        let dx = 0.1 * canvas.frame.width / CGFloat(Double(moved["zoom"] ?? "1") ?? 1)
        XCTAssertGreaterThan(b1.minX - b0.minX, dx * 0.6, "the stroke did not move with the finger: \(b0) -> \(b1)")
        XCTAssertLessThan(b1.minX - b0.minX, dx * 1.1, "the stroke moved past the finger: \(b0) -> \(b1)")
        XCTAssertEqual(b1.minY, b0.minY, accuracy: 4, "the stroke moved across: \(b0) -> \(b1)")
        shot("board-lasso-moved")
        undo()
        let back = status()
        guard let b2 = bounds(back) else { return XCTFail("no ink: \(back)") }
        XCTAssertEqual(b2.minX, b0.minX, accuracy: 1, "one undo did not put it back: \(back)")
        XCTAssertEqual(int(back, "engine"), 1)
    }

    // MARK: Hover and tool shadow

    /// Nib's hover shadow and tool shadow show on the board for Nib Ink tools and Nib's erasers; PencilKit's hover is
    /// off under them.
    func testHoverAndToolShadowOnBoard() {
        launch()
        command("btool ball")
        let pen = fields(command("hover 0.5 0.5 0.1"))
        XCTAssertEqual(pen["hover"], "shown", "\(pen)")
        XCTAssertEqual(pen["shape"], "round", "\(pen)")
        XCTAssertEqual(pen["tshadow"], "shown", "\(pen)")
        XCTAssertEqual(pen["tsil"], "ballPen", "\(pen)")
        XCTAssertEqual(pen["pkhover"], "off", "PencilKit's hover under Nib's shadow: \(pen)")
        XCTAssertEqual(pen["pkdraw"], "0", "\(pen)")
        shot("board-hover-ballpen")
        command("hover end")
        command("btool precision")
        let eraser = fields(command("hover 0.5 0.5 0.1"))
        XCTAssertEqual(eraser["hover"], "shown", "\(eraser)")
        XCTAssertEqual(eraser["shape"], "ring", "\(eraser)")
        XCTAssertEqual(eraser["tsil"], "eraserPrecision", "\(eraser)")
        XCTAssertEqual(eraser["tshadow"], "shown", "\(eraser)")
        XCTAssertEqual(eraser["pkhover"], "off", "\(eraser)")
        command("btool stroke")
        let cross = fields(command("hover 0.5 0.5 0.1"))
        XCTAssertEqual(cross["shape"], "cross", "\(cross)")
        XCTAssertEqual(cross["tsil"], "eraserStroke", "\(cross)")
        command("hover end")
    }

    // MARK: Zoom and scroll

    /// A zoom step runs frame by frame (every frame's zoom reaches the board, the centre stays put), and a
    /// second step during the first (slowed to 3 s, DEBUG `-boardZoomSeconds`) takes over from the frame on screen
    /// and counts from where the first was going (two steps of 1.25: 1.5625). Before, a UIView animation stretched
    /// the old picture and blocked touches.
    func testZoomStepsRunFrameByFrameAndStack() {
        launch(["-boardZoomSeconds", "3"])
        command("bzoom 1 -300 -200")
        settle(0.5)
        command("bzoomlog")
        command("bzoomstep 1.25")
        command("bzoomstep 1.25")
        settle(4)
        let log = command("bzoomlog?").components(separatedBy: " | ")
        let frames: [(z: Double, cx: Double, cy: Double)] = log.dropFirst().compactMap { line in
            let p = line.split(separator: " ")
            guard p.count == 3, let z = Double(p[1].dropFirst()) else { return nil }
            let c = p[2].dropFirst().split(separator: ",").compactMap { Double($0) }
            return c.count == 2 ? (z, c[0], c[1]) : nil
        }
        let f = status()
        print("[bzoom] \(log.first ?? "") frames \(frames.count) first \(frames.first.map { "\($0)" } ?? "-") last \(frames.last.map { "\($0)" } ?? "-") status zoom \(f["zoom"] ?? "-")")
        XCTAssertGreaterThan(frames.count, 30, "the zoom did not run frame by frame")
        XCTAssertTrue(zip(frames, frames.dropFirst()).allSatisfy { $1.z >= $0.z - 1e-6 }, "the zoom went back on the way")
        XCTAssertLessThan(zip(frames, frames.dropFirst()).map { $1.z / $0.z }.max() ?? 9, 1.05, "a frame jumped in zoom")
        guard let c0 = frames.first else { return }
        XCTAssertTrue(frames.allSatisfy { abs($0.cx - c0.cx) < 1 && abs($0.cy - c0.cy) < 1 }, "the centre moved during a zoom step")
        XCTAssertEqual(Double(f["zoom"] ?? "") ?? 0, 1.5625, accuracy: 0.001, "two steps did not stack")
        shot("board-zoom-steps-end")
    }

    /// After a real pinch, a stroke lands under the finger; near the board's 40,000 pt edge at 6x too (Float precision
    /// of the surface). XCUITest's drags have their own offset, so the same drag at 100% is the reference: the ends of
    /// every later stroke, in screen points, are within 2 pt of where that one landed.
    func testZoomScrollThenDrawLandsUnderFinger() {
        launch()
        command("btool ball")
        command("bzoom 1 -300 -200")
        let ref = landing(from: (0.3, 0.6), to: (0.6, 0.62), label: "100%")
        undo()
        canvas.pinch(withScale: 2.5, velocity: 2)
        settle(1.5)
        // With fingers drawing, one finger draws and does not scroll the board (its canvas's own pan waits for two).
        let before = status()
        XCTAssertGreaterThan(Double(before["zoom"] ?? "0") ?? 0, 1.1, "the pinch did not zoom: \(before)")
        at(0.5, 0.5).press(forDuration: 0.05, thenDragTo: at(0.5, 0.4))
        settle(0.5)
        let one = status()
        XCTAssertEqual(int(one, "engine"), int(before, "engine") + 1, "one finger did not draw: \(one)")
        XCTAssertEqual(one["off"], before["off"], "one finger scrolled the board: \(before) -> \(one)")
        undo()
        let pinched = landing(from: (0.3, 0.6), to: (0.6, 0.62), label: "after pinch")
        undo()
        // Near the edge at the highest zoom.
        command("bzoom 6 39800 39850")
        let edge = landing(from: (0.3, 0.6), to: (0.6, 0.62), label: "edge 6x")
        shot("board-edge-6x")
        for (r, label) in [(pinched, "after pinch"), (edge, "edge 6x")] {
            XCTAssertEqual(r.left, ref.left, accuracy: 2, "\(label): left end \(r) against 100% \(ref)")
            XCTAssertEqual(r.right, ref.right, accuracy: 2, "\(label): right end \(r) against 100% \(ref)")
            XCTAssertEqual(r.y, ref.y, accuracy: 2, "\(label): line \(r) against 100% \(ref)")
        }
        let text = "100%: \(ref)\nafter pinch: \(pinched)\nedge 6x: \(edge)"
        let att = XCTAttachment(string: text)
        att.name = "board-landing"
        att.lifetime = .keepAlways
        add(att)
    }

    /// Draws one stroke and returns where its ends and middle line landed against the drag's own screen points, in
    /// screen points (the ink's board bounds through the board's zoom and offset).
    private func landing(from a: (CGFloat, CGFloat), to b: (CGFloat, CGFloat), label: String) -> (left: Double, right: Double, y: Double) {
        let f = status()
        drag(a, b)
        let after = status()
        XCTAssertEqual(after["off"], f["off"], "\(label): the board scrolled while drawing: \(f) -> \(after)")
        XCTAssertEqual(after["zoom"], f["zoom"], "\(label): the board zoomed while drawing")
        let last = fields(command("blast?"))
        let pa = (last["a"] ?? "").split(separator: ",").compactMap { Double($0) }
        let pb = (last["b"] ?? "").split(separator: ",").compactMap { Double($0) }
        let off = (f["off"] ?? "").split(separator: ",").compactMap { Double($0) }
        guard let z = Double(f["zoom"] ?? ""), let e = Double(f["ext"] ?? ""), pa.count == 2, pb.count == 2, off.count == 2 else {
            XCTFail("\(label): \(f) \(last)")
            return (0, 0, 0)
        }
        let w = Double(canvas.frame.width), h = Double(canvas.frame.height)
        func sx(_ x: Double) -> Double { (x + e) * z - off[0] }
        func sy(_ y: Double) -> Double { (y + e) * z - off[1] }
        let r = (sx(pa[0]) - Double(a.0) * w, sx(pb[0]) - Double(b.0) * w,
                 (sy(pa[1]) + sy(pb[1])) / 2 - Double(a.1 + b.1) / 2 * h)
        print("[landing] \(label) zoom=\(z) off=\(off) a=\(pa) b=\(pb) w=\(w) h=\(h) -> \(r)")
        return r
    }

    // MARK: Save and reopen

    /// Nib Ink strokes survive save, close and reopen with their tags (tools) and stay off the PencilKit canvas.
    func testSaveCloseReopenKeepsNibInk() {
        launch()
        for (tool, y) in [("ball", 0.3), ("highlighter", 0.45), ("pencil", 0.6)] as [(String, CGFloat)] {
            command("btool \(tool)")
            drag((0.3, y), (0.65, y))
        }
        let drawn = status()
        XCTAssertEqual(int(drawn, "engine"), 3, "\(drawn)")
        XCTAssertEqual(command("bsave"), "saving")
        let end = Date().addingTimeInterval(10)
        while command("bsaved?") != "saved=1", Date() < end { settle(0.3) }
        XCTAssertEqual(command("bsaved?"), "saved=1", "the board did not save")
        app.terminate()
        launch(root: root)
        let reopened = status()
        XCTAssertEqual(int(reopened, "engine"), 3, "\(reopened)")
        XCTAssertEqual(int(reopened, "pk"), 0, "\(reopened)")
        XCTAssertEqual(reopened["tools"], drawn["tools"], "tags changed: \(drawn) -> \(reopened)")
        XCTAssertEqual(int(reopened, "surface"), 3, "the surface does not show them: \(reopened)")
        XCTAssertEqual(int(reopened, "cstrokes"), 0, "\(reopened)")
        XCTAssertEqual(reopened["undo"], "0", "a reopened board has something to undo")
        shot("board-reopened")
    }
}
