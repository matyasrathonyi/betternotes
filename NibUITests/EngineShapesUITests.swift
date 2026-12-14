import XCTest

/// Shapes on Nib Ink. Every PenAndShapeToolsUITests test runs again here (the inherited tests: Draw Shape,
/// dashes, Draw and Hold, fills, tape, eraser settings; since PencilKit was removed PenAndShapeToolsUITests draws with
/// Nib Ink too, so the two runs are the same), plus checks that
/// the snapped shape is made of engine strokes, is one undo step, and redoes; and an instrumented run of
/// held and Draw Shape snaps for the detectors (D1, D2 at the snap).
@MainActor
final class EngineShapesUITests: PenAndShapeToolsUITests {

    func testHoldSnapLandsAsEngineStrokesInOneUndoStep() throws {
        launch()
        key("p")
        waitForStatus("tool=pen;")
        waitForStatus("engine=nib;", "the pen does not draw with Nib Ink")
        let snap = try draw(Outlines.rectangle(box(0.15, 0.2, 0.3, 0.15)), duration: 1.2, hold: 1.1)
        XCTAssertTrue(snap.hasPrefix("rectangle"), "snap=\(snap)")
        settle(0.5)
        XCTAssertEqual(count("strokes"), 1, "the held rectangle is one stroke: \(status)")
        XCTAssertEqual(count("estrokes"), 1, "the snapped rectangle is an engine stroke: \(status)")
        shot("engine-hold-rectangle")
        // One undo step takes the shape (and with it the drawn stroke: it never reached the page).
        undo()
        XCTAssertEqual(count("strokes"), 0, status)
        XCTAssertEqual(count("estrokes"), 0, status)
        waitForStatus("undo=0;", "more than one undo step")
        app.typeKey("z", modifierFlags: [.command, .shift])
        settle(0.6)
        XCTAssertEqual(count("estrokes"), 1, "redo: \(status)")
        shot("engine-hold-rectangle-redo")
    }

    func testDrawShapeDrawsWithNibInk() throws {
        launch()
        key("d")
        waitForStatus("tool=drawShape;")
        waitForStatus("engine=nib;", "Draw Shape does not draw with Nib Ink")
        let snap = try draw(Outlines.ellipse(square(0.15, 0.15, 0.25)), duration: 1)
        XCTAssertTrue(snap.hasPrefix("circle"), "snap=\(snap)")
        settle(0.4)
        XCTAssertEqual(count("estrokes"), count("strokes"), "Draw Shape strokes are engine strokes: \(status)")
        XCTAssertEqual(count("estrokes"), 1, status)
        // Held with Draw Shape: snaps under the resting pen.
        let held = try draw(Outlines.triangle(box(0.55, 0.2, 0.25, 0.15)), duration: 1, hold: 1.1)
        XCTAssertTrue(held.hasPrefix("triangle"), "snap=\(held)")
        settle(0.4)
        XCTAssertEqual(count("estrokes"), 2, status)
        shot("engine-drawshape-circle-triangle")
        undo()
        XCTAssertEqual(count("estrokes"), 1, "one undo per shape: \(status)")
    }

    /// Tape on Nib Ink: the strip is made from the engine's points, never ink; the live strip at the lift
    /// is the strip (centre lines within 0.5 page pt); one undo step per strip; Straight Tape too.
    func testTapeOnNibInk() throws {
        launch()
        key("a")
        waitForStatus("tool=tape;")
        waitForStatus("engine=nib;", "tape does not take the pen through Nib Ink")
        let r = box(0.1, 0.2, 0.4, 0.2)
        let wave = (0...40).map { i -> CGPoint in
            let t = Double(i) / 40
            return CGPoint(x: r.minX + r.width * t, y: r.midY + sin(t * .pi * 2) * r.height / 2)
        }
        try PathGesture.draw(wave, duration: 1.2)
        settle(1)
        waitForStatus("tape=1;")
        XCTAssertEqual(count("strokes"), 0, "tape left ink: \(status)")
        XCTAssertEqual(count("estrokes"), 0, "tape left engine ink: \(status)")
        let delta = tapeDelta()
        XCTAssertGreaterThanOrEqual(delta, 0, "no engine tape preview was measured")
        XCTAssertLessThan(delta, 0.5, "the live strip at the lift is not the strip: \(delta) pt")
        shot("engine-tape-curved")
        undo()
        waitForStatus("tape=0;", "one undo takes the strip")
        app.typeKey("z", modifierFlags: [.command, .shift])
        settle(0.5)
        waitForStatus("tape=1;")
        // A slow held stroke: the preview stays the strip at the lift.
        let r2 = box(0.1, 0.55, 0.6, 0.2)
        let wave2 = (0...40).map { i -> CGPoint in
            let t = Double(i) / 40
            return CGPoint(x: r2.minX + r2.width * t, y: r2.midY + sin(t * .pi * 2) * r2.height / 2)
        }
        try PathGesture.draw(wave2, duration: 3, hold: 1)
        settle(1)
        waitForStatus("tape=2;")
        XCTAssertLessThan(tapeDelta(), 0.5, "held tape: preview against strip")
        XCTAssertEqual(count("strokes"), 0, status)
        shot("engine-tape-two")
    }

    /// Tape on a curve: along a
    /// curved drag, no part of the live strip that a frame drew for good moves in a later frame (the
    /// old live strip re-simplified the whole line every event, so its corners jumped), the live strip
    /// at the lift is the strip, and the strip is smooth (no 2 pt piece turns more than 10 degrees from
    /// the one before it along a smooth drag).
    func testTapeLiveStripCornersNeverMove() throws {
        launch()
        key("a")
        waitForStatus("tool=tape;")
        waitForStatus("engine=nib;", "tape does not take the pen through Nib Ink")
        let c = box(0.45, 0.4, 0, 0).origin, r = box(0, 0, 0.18, 0).width
        // Three quarters of a circle, then a quarter of a second circle turning the other way (an S with no
        // corner: the second circle starts where and in the direction the first ends).
        let arc = (0...48).map { i -> CGPoint in
            let a = -Double.pi / 2 + Double(i) / 48 * 1.5 * .pi
            return CGPoint(x: c.x + r * cos(a), y: c.y + r * sin(a))
        }
        let s = (1...16).map { i -> CGPoint in
            let a = -Double(i) / 16 * .pi / 2
            return CGPoint(x: c.x - 2 * r + r * cos(a), y: c.y + r * sin(a))
        }
        try PathGesture.draw(arc + s, duration: 2)
        settle(1)
        waitForStatus("tape=1;")
        let live = ask("tapelive")
        shot("engine-tape-live-curve")
        func value(_ key: String) -> Double {
            let part = live.split(separator: ";").first { $0.hasPrefix(key + "=") }
            return part.flatMap { Double($0.split(separator: "=").last ?? "") } ?? -1
        }
        let frames = Double(live.components(separatedBy: "frames=").last?.split(separator: ";").first ?? "") ?? -1
        XCTAssertGreaterThanOrEqual(frames, 20, "too few live frames: \(live)")
        XCTAssertEqual(value("moved"), 0, "a live corner drawn for good moved later: \(live)")
        XCTAssertLessThan(tapeDelta(), 0.5, "the live strip at the lift is not the strip")
        let turn = ask("tapeturn")
        let maxTurn = Double(turn.replacingOccurrences(of: "tapeTurn=", with: "")) ?? 999
        XCTAssertLessThanOrEqual(maxTurn, 10, "the strip has a visible corner: \(turn)")
        print("[tape-live] \(live) \(turn)")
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
        return (answer.value as? String) ?? ""
    }

    private func tapeDelta() -> Double {
        let field = app.element("debug.cmd")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let answer = app.element("debug.answer")
        field.tap()
        field.typeText("tapedelta\n")
        let end = Date().addingTimeInterval(2)
        while !(((answer.value as? String) ?? "").hasPrefix("tapeDelta=")), Date() < end { settle(0.1) }
        let v = ((answer.value as? String) ?? "").replacingOccurrences(of: "tapeDelta=", with: "")
        return Double(v) ?? -1
    }

    /// The detectors at the snap: the field recorder and the frame ring on, five held pen shapes and
    /// three Draw Shape shapes (one held), idle, background (closes the field chunk).
    func testInstrumentedSnaps() throws {
        launch(["-inkFieldChunkSeconds", "600", "-inkRingDumpAll", "-inkRingScale", "1", "-inkRing", "4"])
        key("p")
        waitForStatus("engine=nib;")
        // Below the tool options capsule (a stroke starting under it does not reach the page).
        let held: [[CGPoint]] = [
            Outlines.line(box(0.08, 0.2, 0, 0).origin, box(0.4, 0.24, 0, 0).origin),
            Outlines.rectangle(box(0.08, 0.3, 0.22, 0.1)),
            Outlines.ellipse(square(0.4, 0.28, 0.15)),
            Outlines.triangle(box(0.65, 0.28, 0.2, 0.12)),
            Outlines.arrow(from: box(0.5, 0.2, 0, 0).origin, to: box(0.85, 0.16, 0, 0).origin),
        ]
        for points in held {
            let snap = try draw(points, duration: 1, hold: 1.1)
            XCTAssertFalse(snap.hasPrefix("none"), "snap=\(snap)")
            settle(0.5)
        }
        key("d")
        waitForStatus("tool=drawShape;")
        for (points, hold) in [(Outlines.rectangle(box(0.08, 0.6, 0.22, 0.1)), 0.0),
                               (Outlines.ellipse(square(0.4, 0.58, 0.15)), 0.0),
                               (Outlines.triangle(box(0.65, 0.6, 0.2, 0.12)), 1.1)] {
            let snap = try draw(points, duration: 1, hold: hold)
            XCTAssertFalse(snap.hasPrefix("none"), "snap=\(snap)")
            settle(0.5)
        }
        XCTAssertEqual(count("estrokes"), count("strokes"), status)
        shot("engine-instrumented-snaps")
        settle(5)
        XCUIDevice.shared.press(.home)
        settle(3)
    }
    /// The detectors and the field ledger's `tape` frames (latency) over tape on Nib Ink: a curved
    /// strip, a straight one and a slow held one, then four pen strokes across them, idle, background
    /// (closes the field chunk).
    func testInstrumentedTape() throws {
        launch(["-inkFieldChunkSeconds", "600", "-inkRingDumpAll", "-inkRingScale", "1", "-inkRing", "4"])
        key("a")
        waitForStatus("tool=tape;")
        waitForStatus("engine=nib;")
        let c = box(0.45, 0.4, 0, 0).origin, r = box(0, 0, 0.15, 0).width
        let arc = (0...48).map { i -> CGPoint in
            let a = -Double.pi / 2 + Double(i) / 48 * 1.5 * .pi
            return CGPoint(x: c.x + r * cos(a), y: c.y + r * sin(a))
        }
        try PathGesture.draw(arc, duration: 1.5)
        settle(1)
        try PathGesture.draw([box(0.1, 0.7, 0, 0).origin, box(0.5, 0.72, 0, 0).origin, box(0.85, 0.7, 0, 0).origin], duration: 0.8)
        settle(1)
        let r2 = box(0.1, 0.15, 0.7, 0.1)
        let wave = (0...40).map { i -> CGPoint in
            let t = Double(i) / 40
            return CGPoint(x: r2.minX + r2.width * t, y: r2.midY + sin(t * .pi * 2) * r2.height / 2)
        }
        try PathGesture.draw(wave, duration: 3, hold: 0.5)
        settle(1)
        waitForStatus("tape=3;")
        XCTAssertEqual(count("strokes"), 0, "tape left ink: \(status)")
        print("[tape-live] \(ask("tapelive"))")
        // Pen strokes over and next to the strips, so the detectors judge ink frames around tape.
        key("p")
        waitForStatus("tool=pen;")
        waitForStatus("engine=nib;")
        for k in 0..<4 {
            let y = 0.3 + Double(k) * 0.12
            try draw([box(0.1, y, 0, 0).origin, box(0.45, y + 0.01, 0, 0).origin, box(0.85, y, 0, 0).origin], duration: 0.6)
            settle(0.4)
        }
        XCTAssertEqual(count("estrokes"), 4, status)
        shot("engine-instrumented-tape")
        settle(5)
        XCUIDevice.shared.press(.home)
        settle(3)
    }
}
