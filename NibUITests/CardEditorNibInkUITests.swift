import XCTest

/// The study card side editor writes and erases with Nib Ink. Real finger paths draw two Nib
/// Ink strokes on a new card (ball pen), the pen bar's eraser (Nib's Stroke eraser) takes one, the pen bar's undo and
/// redo move one step each, Done saves the card, and the side opens again with the kept stroke where it was. Before this
/// stage the side editor was a PencilKit canvas with PencilKit's pen, so the first assertion failed (`estrokes` 0).
/// Stage 5f: the side holds Nib's model (`NibDrawing`) and its canvas is no longer a `PKCanvasView` (`pkviews=0`; before
/// 5f the probe had no such field and the sheet held a PencilKit canvas).
@MainActor
final class CardEditorNibInkUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testCardSideDrawsErasesSavesAndReopensOnNibInk() throws {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibTestHooks", "-NibAppearance", "dark", "-NibStudySet", "Ink",
                                "-NibStudySetEmpty", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryS"]
        app.launch()
        let add = app.element("studyset.addCard")
        XCTAssertTrue(add.waitForExistence(timeout: 20))
        add.tap()
        XCTAssertTrue(canvas.waitForExistence(timeout: 5), "no card editor")
        XCTAssertTrue(probe.waitForExistence(timeout: 5), "no ink probe")
        PathGesture.window = app.windows.firstMatch.frame
        settle(1)
        XCTAssertTrue(ink.hasPrefix("estrokes=0;strokes=0;"), "a new card's side starts empty: \(ink)")
        // Stage 5f: the side's canvas is Nib's own; no PencilKit view anywhere in the sheet (it was a PKCanvasView before,
        // and the probe had no `pkviews` field).
        XCTAssertEqual(field("pkviews"), "0", "the card editor still holds PencilKit views: \(ink)")

        // Stroke A (top) and stroke B (bottom).
        try draw(y: 0.3)
        XCTAssertTrue(ink.hasPrefix("estrokes=1;strokes=1;"), "the card's stroke is not a Nib Ink stroke: \(ink)")
        try draw(y: 0.7)
        XCTAssertTrue(ink.hasPrefix("estrokes=2;strokes=2;"), "\(ink)")
        shot("card-two-strokes")

        // Undo and redo: one stroke per step.
        tap("cardEditor.undo")
        XCTAssertTrue(ink.hasPrefix("estrokes=1;strokes=1;"), "undo takes one stroke: \(ink)")
        tap("cardEditor.redo")
        XCTAssertTrue(ink.hasPrefix("estrokes=2;strokes=2;"), "redo puts it back: \(ink)")
        XCTAssertTrue(ink.contains("redo=0;"), "\(ink)")

        // The eraser across stroke B only: Nib's Stroke eraser takes it whole.
        tap("cardEditor.eraser")
        try erase(fromY: 0.55, toY: 0.88)
        XCTAssertTrue(ink.hasPrefix("estrokes=1;strokes=1;"), "the eraser should take stroke B: \(ink)")
        let box = field("ebox")
        shot("card-erased")
        tap("cardEditor.undo")
        XCTAssertTrue(ink.hasPrefix("estrokes=2;strokes=2;"), "one undo brings stroke B back: \(ink)")
        tap("cardEditor.redo")
        XCTAssertTrue(ink.hasPrefix("estrokes=1;strokes=1;"), "redo erases it again: \(ink)")
        XCTAssertTrue(ink.contains("redo=0;"), "the erase was more than one step: \(ink)")
        XCTAssertEqual(field("ebox"), box)

        app.element("cardEditor.done").tap()
        let front = app.element("studyset.card.0.front")
        XCTAssertTrue(front.waitForExistence(timeout: 10), "the card was not saved")
        XCTAssertTrue(front.label.contains("Handwriting"), "the saved front has no handwriting: \(front.label)")
        settle(1)
        shot("card-saved")

        // Open the side again: the kept stroke comes back as the same Nib Ink stroke.
        front.tap()
        XCTAssertTrue(canvas.waitForExistence(timeout: 5), "the card editor did not open again")
        let deadline = Date().addingTimeInterval(5)
        while !ink.hasPrefix("estrokes=1;"), Date() < deadline { settle(0.2) }
        XCTAssertTrue(ink.hasPrefix("estrokes=1;strokes=1;"), "the reopened side lost its stroke: \(ink)")
        XCTAssertEqual(field("ebox"), box, "the reopened stroke moved")
        shot("card-reopened")
        app.element("cardEditor.cancel").tap()
    }

    /// A finger taps Back while the eraser is dragged over the front. The drag belongs to the front: what
    /// it erased before the switch stays erased, and the back is untouched (its stroke stays, no undo step from the
    /// front lands under it). Before the fix the drag kept erasing with the front's stroke positions on the back's
    /// strokes: the back's stroke went (or the app crashed on a position past its end) and the lift filed the front's
    /// ink as the back's undo step.
    func testEraserDragAcrossASideSwitchLeavesTheBackAlone() throws {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibTestHooks", "-NibAppearance", "light", "-NibStudySet", "Ink",
                                "-NibStudySetEmpty", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryS"]
        app.launch()
        let add = app.element("studyset.addCard")
        XCTAssertTrue(add.waitForExistence(timeout: 20))
        add.tap()
        XCTAssertTrue(canvas.waitForExistence(timeout: 5), "no card editor")
        XCTAssertTrue(probe.waitForExistence(timeout: 5), "no ink probe")
        PathGesture.window = app.windows.firstMatch.frame
        settle(1)
        // Front: strokes A (top) and B (bottom). Back: one stroke where the front's B is.
        try draw(y: 0.3)
        try draw(y: 0.7)
        XCTAssertTrue(ink.hasPrefix("estrokes=2;"), "\(ink)")
        let sides = app.element("cardEditor.side")
        tap(sides.buttons["Back"])
        try draw(y: 0.7)
        XCTAssertTrue(ink.hasPrefix("estrokes=1;"), "the back's stroke: \(ink)")
        tap(sides.buttons["Front"])
        XCTAssertTrue(ink.hasPrefix("estrokes=2;"), "the front came back with its two strokes: \(ink)")
        tap(app.element("cardEditor.eraser"))

        // The eraser goes down the middle of the card (over A at about 0.35 s, over B at about 1.2 s); a second finger
        // taps Back at 0.55 s, between the two.
        let back = sides.buttons["Back"].frame
        var drag: [PathGesture.Step] = []
        let n = 48
        for k in 0...n {
            let t = Double(k) / Double(n)
            drag.append(.init(point: point(0.5, 0.15 + 0.77 * t), time: 0.05 + 1.6 * t))
        }
        let tapBack = [PathGesture.Step(point: CGPoint(x: back.midX, y: back.midY), time: 0.55)]
        try PathGesture.perform(touches: [(drag, 1.7), (tapBack, 0.65)])
        settle(2)
        XCTAssertTrue(app.state == .runningForeground, "the app quit during the drag")
        XCTAssertEqual(sides.buttons["Back"].isSelected, true, "the side did not switch")
        XCTAssertTrue(ink.hasPrefix("estrokes=1;"), "the front's eraser drag erased the back: \(ink)")
        XCTAssertTrue(ink.contains("undo=0;"), "an undo step of the front landed under the back: \(ink)")
        shot("card-switch-mid-erase-back")
        tap(sides.buttons["Front"])
        XCTAssertTrue(ink.hasPrefix("estrokes=1;"), "the front should keep B (erased only A before the switch): \(ink)")
        shot("card-switch-mid-erase-front")
        app.element("cardEditor.cancel").tap()
    }

    // MARK: Helpers

    private var canvas: XCUIElement { app.element("cardEditor.canvas") }
    private var probe: XCUIElement { app.element("cardEditor.ink") }
    private var ink: String { (probe.value as? String) ?? "" }

    private func field(_ key: String) -> String {
        guard let r = ink.range(of: "\(key)=") else { return "" }
        return String(ink[r.upperBound...].prefix { $0 != ";" })
    }

    private func settle(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    private func tap(_ id: String) { tap(app.element(id)) }

    private func tap(_ element: XCUIElement) {
        let before = ink
        element.tap()
        let deadline = Date().addingTimeInterval(3)
        while ink == before, Date() < deadline { settle(0.1) }
        settle(0.3)
    }

    /// A point on the card (fractions of the card).
    private func point(_ x: Double, _ y: Double) -> CGPoint {
        let f = app.element("cardEditor.card").frame
        return CGPoint(x: f.minX + f.width * x, y: f.minY + f.height * y)
    }

    private func draw(y: Double) throws {
        let before = ink
        try PathGesture.draw([point(0.25, y), point(0.5, y + 0.04), point(0.75, y)], duration: 0.5)
        let deadline = Date().addingTimeInterval(5)
        while ink == before, Date() < deadline { settle(0.1) }
        settle(0.4)
    }

    private func erase(fromY a: Double, toY b: Double) throws {
        let before = ink
        try PathGesture.draw([point(0.5, a), point(0.505, (a + b) / 2), point(0.5, b)], duration: 0.6)
        let deadline = Date().addingTimeInterval(5)
        while ink == before, Date() < deadline { settle(0.1) }
        settle(0.4)
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"].map({ URL(filePath: $0, directoryHint: .isDirectory) })
        else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appending(path: "\(name).png"))
    }
}
