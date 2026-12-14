import XCTest

/// After an AirDrop and a return to Nib the canvas stayed frozen until a stroke was drawn. With Pencil Only on one finger scrolls the pages; after leaving Nib (a system gesture
/// that starts on the page, the share sheet, the app in the background) and coming back, one finger must scroll again
/// at once, with no Pencil stroke first.
///
/// The scroll is read from the first page canvas's frame (an accessibility read, no touch), so the check itself does
/// not touch the app between the return and the drag.
@MainActor
final class CanvasLifecycleUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    /// Each way out and back, then a one-finger drag: the pages must move.
    func testOneFingerScrollsAfterComingBack() throws {
        launch()
        XCTAssertGreaterThan(drag("baseline"), 40, "one finger did not scroll before leaving the app")

        // 1. A finger on the page that the system takes for the Home gesture (swipe up from the bottom edge).
        let w = app.windows.firstMatch.frame
        try PathGesture.draw([CGPoint(x: w.midX + 120, y: w.maxY - 2), CGPoint(x: w.midX + 120, y: w.maxY - 420)],
                             duration: 0.25, settle: 0.02)
        settle(2)
        print("[s2] after home swipe: state \(app.state.rawValue)")
        app.activate()
        settle(2.5)
        XCTAssertGreaterThan(drag("home swipe"), 40, "one finger did not scroll after the Home gesture and back")

        // 2. A finger resting on the page while the app goes to the background (Home), then back.
        try restingFinger(at: CGPoint(x: w.midX, y: w.midY), for: 3.0) {
            XCUIDevice.shared.press(.home)
        }
        settle(2)
        print("[s2] after home with a resting finger: state \(app.state.rawValue)")
        app.activate()
        settle(2.5)
        XCTAssertGreaterThan(drag("resting finger"), 40, "one finger did not scroll after Home with a finger down")

        // 3. Control Center pulled down from the top right corner with a finger, then closed.
        try PathGesture.draw([CGPoint(x: w.maxX - 30, y: w.minY + 2), CGPoint(x: w.maxX - 60, y: w.minY + 420)],
                             duration: 0.3, settle: 0.02)
        settle(2)
        print("[s2] after control center: state \(app.state.rawValue)")
        XCUIDevice.shared.press(.home)
        settle(1.5)
        app.activate()
        settle(2.5)
        XCTAssertGreaterThan(drag("control center"), 40, "one finger did not scroll after Control Center")

        // 4. Share > This Page to the system share sheet, closed without sharing.
        app.element("editor.share").tap()
        let exportPage = app.element("share.thisPage")
        if exportPage.waitForExistence(timeout: 5) {
            exportPage.tap()
            let confirm = app.element("export.confirm")
            if confirm.waitForExistence(timeout: 5) {
                confirm.tap()
                let sheet = app.otherElements["ActivityListView"]
                let shown = sheet.waitForExistence(timeout: 15) || app.collectionViews.firstMatch.waitForExistence(timeout: 5)
                print("[s2] share sheet shown: \(shown)")
                attach("s2-share-sheet")
                // Outside the popover: closes it.
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.85)).tap()
                settle(2)
            }
        }
        XCTAssertGreaterThan(drag("share sheet"), 40, "one finger did not scroll after the share sheet")
        attach("s2-end")
    }

    // MARK: Helpers

    /// A one-finger drag up the middle of the page; returns how far the first visible page moved up (points).
    @discardableResult
    private func drag(_ label: String) -> Double {
        let before = pageTop()
        let w = app.windows.firstMatch.frame
        dragCount += 1
        let up = dragCount % 2 == 1  // alternate up and down, so the pages never reach an end
        let a = CGPoint(x: w.midX - 40, y: w.minY + w.height * (up ? 0.72 : 0.35))
        let b = CGPoint(x: w.midX - 40, y: w.minY + w.height * (up ? 0.35 : 0.72))
        try? PathGesture.draw([a, b], duration: 0.45, hold: 0.25, settle: 0.12)
        settle(1.2)
        let after = pageTop()
        let moved = abs(after.y - before.y)
        print("[s2] \(label): page top \(before.y) -> \(after.y) (\(before.id) -> \(after.id)), moved \(moved)")
        return before.id == after.id ? moved : 999
    }

    private var dragCount = 0

    /// The top of the first page canvas on screen (window points) and its identifier.
    private func pageTop() -> (y: Double, id: String) {
        for i in 0..<4 {
            let c = app.element("canvas.\(i)")
            if c.exists, !c.frame.isEmpty { return (Double(c.frame.minY), "canvas.\(i)") }
        }
        return (-1, "none")
    }

    /// One finger down at `p` for `seconds` while `during` runs (the synthesizer may return before the touch lifts).
    private func restingFinger(at p: CGPoint, for seconds: Double, during: () -> Void) throws {
        PathGesture.window = app.windows.firstMatch.frame
        let path = MultiTouch.Path(steps: [.init(point: p, time: 0), .init(point: CGPoint(x: p.x + 1, y: p.y), time: seconds - 0.1)],
                                   liftAt: seconds)
        try MultiTouch.perform([path])
        during()
    }

    private func launch() {
        app = XCUIApplication()
        app.launchArguments += ["-NibTestHooks", "-NibCoaches", "off", "-NibNoPalmFilter", "-editorPreferences", "<7b7d>",
                                "-editorToolState", "<7b7d>", "-NibPencilOnly",
                                "-NibStorageRoot", "lane3-zoom-\(UUID().uuidString.prefix(8))"]
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 20))
        for _ in 0..<3 {
            app.element("library.new").tap()
            if app.element("library.new.notebook").waitForExistence(timeout: 3) || app.buttons["Notebook"].exists { break }
        }
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let name = app.element("newNotebook.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Canvas Lifecycle")
        app.element("newNotebook.template.grid").tap()
        app.setNewNotebookCover(false)
        app.element("newNotebook.create").tap()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 20))
        XCTAssertTrue(app.element("canvas.0").waitForExistence(timeout: 10))
        // Two more pages, so a drag has room to scroll.
        _ = command("addpage")
        _ = command("addpage")
        _ = command("scroll top")
        PathGesture.window = app.windows.firstMatch.frame
        settle(1.5)
    }

    private func settle(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    private func command(_ text: String) -> String {
        let field = app.element("debug.cmd")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let answer = app.element("debug.answer")
        let before = (answer.value as? String) ?? ""
        field.tap()
        field.typeText(text + "\n")
        let end = Date().addingTimeInterval(3)
        while ((answer.value as? String) ?? "") == before, Date() < end { settle(0.1) }
        return (answer.value as? String) ?? ""
    }

    private func attach(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
