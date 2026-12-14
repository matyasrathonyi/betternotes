import XCTest

/// On a board, a selection is copied, more ink is drawn, then another app
/// asks for the copied image (the pasteboard's PNG is made only then). Making that image must not leave the board's
/// earlier ink behind as the lasso's ink: the new stroke can be lassoed and deleted, and the copied one stays. Before
/// the fix the image was drawn from the board as it was at Copy and that ink was kept as the board's current ink, so
/// the lasso found nothing at the new stroke (and a Delete, Move or Color would have committed the old ink, dropping
/// every stroke drawn since the Copy).
@MainActor
final class BoardLassoClipboardUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testCopiedImageRequestKeepsLaterInk() throws {
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "uitest-boardclip-\(UUID().uuidString)", "-libraryViewMode", "grid",
                               "-NibTestHooks", "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>",
                               "-NibAnyInput", "-NibAppearance", "light", "-NibNewWhiteboard", "Clip Board",
                               "-editorLassoOptions", "<7b7d>"]
        app.launch()
        XCTAssertTrue(app.element("board.canvas").waitForExistence(timeout: 30), "whiteboard did not open")
        XCTAssertTrue(app.element("debug.cmd").waitForExistence(timeout: 10), "no board test hooks")
        settle(1)

        // Stroke A, lassoed and copied.
        command("btool ball")
        drag((0.3, 0.35), (0.5, 0.35))
        let a = status()
        XCTAssertEqual(int(a, "engine"), 1, "\(a)")
        let boxA = try XCTUnwrap(bounds(a), "\(a)")
        lasso(boxA)
        barButton("selection.copy")

        // Stroke B, drawn after the copy.
        command("btool ball")
        drag((0.3, 0.65), (0.5, 0.65))
        let ab = status()
        XCTAssertEqual(int(ab, "engine"), 2, "\(ab)")
        let boxAB = try XCTUnwrap(bounds(ab), "\(ab)")
        let boxB = CGRect(x: boxAB.minX, y: boxA.maxY + 45, width: boxAB.width, height: boxAB.maxY - boxA.maxY - 45)

        // Another app asks for the copied image (the key goes to the board once a tap on blank board with the Lasso has
        // taken the focus from the command field).
        command("btool lasso")
        app.element("board.canvas").coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.15)).tap()
        settle(0.5)
        app.typeKey(XCUIKeyboardKey.F19.rawValue, modifierFlags: [])
        settle(2)

        // Lasso B and delete it: A stays.
        lasso(boxB)
        barButton("selection.delete")
        let after = status()
        XCTAssertEqual(int(after, "engine"), 1, "the delete took the wrong ink: \(after)")
        let left = try XCTUnwrap(bounds(after), "\(after)")
        XCTAssertEqual(left.minY, boxA.minY, accuracy: 2, "the stroke left is not the copied one: \(boxA) vs \(left)")
    }

    // MARK: Helpers

    /// A button of the selection's Transform bar (Copy, Delete).
    private func barButton(_ id: String) {
        let transform = app.element("selection.transform")
        XCTAssertTrue(transform.waitForExistence(timeout: 5), "no lasso bar")
        transform.tap()
        settle(0.5)
        let b = app.element(id)
        XCTAssertTrue(b.waitForExistence(timeout: 5), "no \(id)")
        b.tap()
        settle(0.8)
    }

    private func lasso(_ r: CGRect) {
        command("btool lasso")
        XCTAssertEqual(command("blasso \(Int(r.minX - 30)) \(Int(r.minY - 30)) \(Int(r.width + 60)) \(Int(r.height + 60))"), "lassoed")
        let end = Date().addingTimeInterval(5)
        while command("bsel?") != "selected=1", Date() < end { settle(0.3) }
        XCTAssertEqual(command("bsel?"), "selected=1", "the lasso selected nothing round \(r): \(status())")
        settle(0.4)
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

    private func bounds(_ f: [String: String]) -> CGRect? {
        let v = (f["bounds"] ?? "").split(separator: ",").compactMap { Double($0) }
        return v.count == 4 ? CGRect(x: v[0], y: v[1], width: v[2], height: v[3]) : nil
    }

    private func drag(_ a: (CGFloat, CGFloat), _ b: (CGFloat, CGFloat)) {
        let canvas = app.element("board.canvas")
        canvas.coordinate(withNormalizedOffset: CGVector(dx: a.0, dy: a.1))
            .press(forDuration: 0.05, thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: b.0, dy: b.1)),
                   withVelocity: .slow, thenHoldForDuration: 0.05)
        settle(0.5)
    }
}
