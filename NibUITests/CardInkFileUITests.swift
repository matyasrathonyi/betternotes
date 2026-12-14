import XCTest

/// A study card side's handwriting is Nib's ink file (`cards/ink/<sha256>.nibink`, FORMAT.md
/// study sets and section 15). Real finger strokes on a new card, Done, the app closed and opened again, and the side's
/// ink comes back where it was; the card editor's probe (`cardEditor.ink`) names the stored file's extension (`file`).
/// Card ink used to be PencilKit data (`.pkdrawing`): `file` was `pkdrawing`, and old card ink was read.
@MainActor
final class CardInkFileUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testCardInkSavesAsNibInkAndSurvivesRelaunch() throws {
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
        XCTAssertTrue(ink.contains("file=-;"), "a new card's side has a stored file: \(ink)")
        try draw(y: 0.3)
        try draw(y: 0.65)
        XCTAssertTrue(ink.hasPrefix("estrokes=2;strokes=2;"), "\(ink)")
        let box = field("ebox")
        app.element("cardEditor.done").tap()
        let front = app.element("studyset.card.0.front")
        XCTAssertTrue(front.waitForExistence(timeout: 10), "the card was not saved")
        XCTAssertTrue(front.label.contains("Handwriting"), "the saved front has no handwriting: \(front.label)")
        settle(1.5)
        shot("card-nibink-saved")

        // Close the app and open the set again: the side's ink is read from its file.
        app.terminate()
        app.launch()
        let again = app.element("studyset.card.0.front")
        XCTAssertTrue(again.waitForExistence(timeout: 20), "the set did not open again")
        XCTAssertTrue(again.label.contains("Handwriting"), "the reopened front has no handwriting: \(again.label)")
        again.tap()
        XCTAssertTrue(canvas.waitForExistence(timeout: 5), "the card editor did not open")
        let deadline = Date().addingTimeInterval(6)
        while !ink.hasPrefix("estrokes=2;"), Date() < deadline { settle(0.2) }
        XCTAssertTrue(ink.hasPrefix("estrokes=2;strokes=2;"), "the reopened side lost strokes: \(ink)")
        XCTAssertEqual(field("file"), "nibink", "card ink is not Nib's ink file: \(ink)")
        XCTAssertEqual(field("ebox"), box, "the reopened strokes moved")
        shot("card-nibink-reopened")
        app.element("cardEditor.cancel").tap()
    }

    /// A card whose side names an old `.pkdrawing` file (a set made with the old card ink) shows no handwriting in the side
    /// editor, and Done without new ink keeps the side's file (it is never cleared or rewritten; no converter).
    func testOldPencilKitCardInkIsNotReadAndKept() throws {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibTestHooks", "-NibAppearance", "light", "-NibStudySet", "Legacy",
                                "-NibStudySetLegacyInk", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryS"]
        app.launch()
        XCTAssertTrue(app.element("studyset.card.0").waitForExistence(timeout: 20), "no sample cards")
        // The List is lazy: card 3 exists once it scrolls near the screen.
        let front = app.element("studyset.card.2.front")
        for _ in 0..<4 where !front.exists { app.element("studyset.card.0").swipeUp() }
        XCTAssertTrue(front.waitForExistence(timeout: 5), "no handwritten sample card")
        XCTAssertTrue(front.label.contains("Handwriting"), "\(front.label)")
        front.tap()
        XCTAssertTrue(canvas.waitForExistence(timeout: 5), "no card editor")
        XCTAssertTrue(probe.waitForExistence(timeout: 5), "no ink probe")
        settle(2)
        XCTAssertTrue(ink.hasPrefix("estrokes=0;strokes=0;"), "old PencilKit card ink was read: \(ink)")
        XCTAssertEqual(field("file"), "pkdrawing", "\(ink)")
        app.element("cardEditor.done").tap()
        let saved = app.element("studyset.card.2.front")
        if !saved.waitForExistence(timeout: 5) { for _ in 0..<4 where !saved.exists { app.element("studyset.card.0").swipeUp() } }
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        settle(1)
        XCTAssertTrue(saved.label.contains("Handwriting"), "Done cleared the side's old ink file: \(saved.label)")
        saved.tap()
        XCTAssertTrue(canvas.waitForExistence(timeout: 5))
        settle(1)
        XCTAssertEqual(field("file"), "pkdrawing", "the side's file changed: \(ink)")
        app.element("cardEditor.cancel").tap()
    }

    /// A stroke drawn on a card side before its stored ink was read, then Done, stored
    /// the stroke alone as the side's ink and the stored handwriting was gone. Now the side takes no ink until the read
    /// ends and says it is loading; Done while it loads keeps the side's file. The read is slowed by a DEBUG hook.
    func testDrawingBeforeTheStoredInkIsReadCannotReplaceIt() throws {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibTestHooks", "-NibAppearance", "light", "-NibStudySet", "Slow",
                                "-NibCardInkReadDelay", "15", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryS"]
        app.launch()
        let front = openHandwrittenFront()
        PathGesture.window = app.windows.firstMatch.frame
        XCTAssertEqual(field("load"), "loading", "\(ink)")
        XCTAssertTrue(app.element("cardEditor.inkNote").exists, "the side does not say its handwriting is loading")
        try draw(y: 0.85)
        XCTAssertTrue(ink.hasPrefix("estrokes=0;"), "the pen drew before the side's ink was read: \(ink)")
        XCTAssertEqual(field("load"), "loading", "the read ended before Done; raise the delay: \(ink)")
        app.element("cardEditor.done").tap()
        XCTAssertTrue(front.waitForExistence(timeout: 10))
        XCTAssertTrue(front.label.contains("Handwriting"), "Done dropped the side's handwriting: \(front.label)")

        // Open again: the stored strokes are all there once read, and the pen draws on top of them.
        front.tap()
        XCTAssertTrue(canvas.waitForExistence(timeout: 5))
        let deadline = Date().addingTimeInterval(40)
        while field("load") != "ready", Date() < deadline { settle(0.5) }
        XCTAssertEqual(field("load"), "ready", "\(ink)")
        let stored = Int(field("estrokes")) ?? 0
        XCTAssertGreaterThan(stored, 0, "the side's stored ink is gone: \(ink)")
        XCTAssertFalse(app.element("cardEditor.inkNote").exists, "the loading note stayed")
        try draw(y: 0.85)
        XCTAssertEqual(Int(field("estrokes")), stored + 1, "\(ink)")
        app.element("cardEditor.cancel").tap()
        let discard = app.buttons["Discard Changes"]
        if discard.waitForExistence(timeout: 3) { discard.tap() }
    }

    /// A side whose file cannot be read (an old `.pkdrawing` side) says so, takes no ink, and Done keeps its file: a
    /// stroke drawn there used to be stored in place of the unread file.
    func testAnUnreadableSideTakesNoInkAndKeepsItsFile() throws {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibTestHooks", "-NibAppearance", "light", "-NibStudySet", "Legacy",
                                "-NibStudySetLegacyInk", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryS"]
        app.launch()
        let front = openHandwrittenFront()
        PathGesture.window = app.windows.firstMatch.frame
        let deadline = Date().addingTimeInterval(10)
        while field("load") != "unreadable", Date() < deadline { settle(0.2) }
        XCTAssertEqual(field("load"), "unreadable", "\(ink)")
        let note = app.element("cardEditor.inkNote")
        XCTAssertTrue(note.exists && note.label.contains("could not read"), "no note on the unreadable side: \(note.label)")
        try draw(y: 0.5)
        XCTAssertTrue(ink.hasPrefix("estrokes=0;"), "the pen drew on a side whose file could not be read: \(ink)")
        shot("card-unreadable-side")
        app.element("cardEditor.done").tap()
        XCTAssertTrue(front.waitForExistence(timeout: 10))
        front.tap()
        XCTAssertTrue(canvas.waitForExistence(timeout: 5))
        settle(1)
        XCTAssertEqual(field("file"), "pkdrawing", "Done replaced the unread file: \(ink)")
        app.element("cardEditor.cancel").tap()
    }

    /// Opens the sample set's handwritten front (card 3) in the side editor; returns its list cell.
    private func openHandwrittenFront() -> XCUIElement {
        XCTAssertTrue(app.element("studyset.card.0").waitForExistence(timeout: 20), "no sample cards")
        let front = app.element("studyset.card.2.front")
        for _ in 0..<4 where !front.exists { app.element("studyset.card.0").swipeUp() }
        XCTAssertTrue(front.waitForExistence(timeout: 5), "no handwritten sample card")
        front.tap()
        XCTAssertTrue(canvas.waitForExistence(timeout: 5), "no card editor")
        XCTAssertTrue(probe.waitForExistence(timeout: 5), "no ink probe")
        return front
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
