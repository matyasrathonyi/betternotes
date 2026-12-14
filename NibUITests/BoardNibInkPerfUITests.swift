import XCTest

/// Display frame gaps on a 3,000-stroke board while real swipes and pinches move it, Nib
/// Ink strokes (`-NibBoardEngineStrokes`). A measurement, not a gate: each run attaches its
/// numbers and writes them to `$NIB_SHOT_DIR/board-perf-<kind>.txt` when set.
@MainActor
final class BoardNibInkPerfUITests: XCTestCase {
    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    func testFrameTime3000NibInkStrokes() { measure(engine: true) }
    // The PencilKit-strokes half of this comparison is gone (stage 5 test cleanup): boards draw only Nib Ink.

    private func measure(engine: Bool) {
        let app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "uitest-boardperf-\(UUID().uuidString)", "-NibTestHooks",
                               "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>", "-NibAppearance", "light",
                               "-NibNewWhiteboard", "Perf Board", "-NibBoardStrokes", "3000"]
            + (engine ? ["-NibBoardEngineStrokes"] : [])
        app.launch()
        let canvas = app.descendants(matching: .any).matching(identifier: "board.canvas").firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 60))
        let field = app.descendants(matching: .any).matching(identifier: "debug.cmd").firstMatch
        let answer = app.descendants(matching: .any).matching(identifier: "debug.answer").firstMatch
        func command(_ t: String) -> String {
            let before = (answer.value as? String) ?? ""
            field.tap()
            field.typeText(t + "\n")
            let end = Date().addingTimeInterval(3)
            while ((answer.value as? String) ?? "") == before, Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
            return (answer.value as? String) ?? ""
        }
        // The seed spans x -9000 to 8700, y -4000 to 11000: show its middle at 50%, where hundreds of strokes are on screen.
        _ = command("bzoom 0.5 -1200 -600")
        let status = command("bstatus")
        var lines = ["kind=\(engine ? "nib" : "pencilkit")", "status=\(status)"]
        func run(_ name: String, _ body: () -> Void) {
            _ = command("bmeter start")
            body()
            lines.append("\(name): " + command("bmeter stop"))
        }
        let a = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
        let b = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
        // XCUITest has no two-finger drag: with Pencil Only on (`bfinger 0`) one finger scrolls the board, with the ball
        // pen as the tool so Nib Ink's input is on while it scrolls. Then the same swipes with fingers drawing: strokes
        // drawn and committed on the 3,000-stroke board.
        _ = command("btool ball")
        _ = command("bfinger 0")
        lines.append("tool=" + command("bstatus"))
        run("pinch") {
            canvas.pinch(withScale: 2.5, velocity: 1.5)
            canvas.pinch(withScale: 0.4, velocity: -1.5)
        }
        run("pan") {
            for _ in 0..<3 {
                a.press(forDuration: 0.05, thenDragTo: b, withVelocity: .fast, thenHoldForDuration: 0)
                b.press(forDuration: 0.05, thenDragTo: a, withVelocity: .fast, thenHoldForDuration: 0)
            }
        }
        lines.append("after pan=" + command("bstatus"))
        _ = command("bfinger 1")
        run("draw") {
            for i in 0..<6 {
                let y = 0.2 + CGFloat(i) * 0.1
                canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: y))
                    .press(forDuration: 0.05, thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: y + 0.02)),
                           withVelocity: .default, thenHoldForDuration: 0)
            }
        }
        lines.append("after draw=" + command("bstatus"))
        let text = lines.joined(separator: "\n")
        let att = XCTAttachment(string: text)
        att.name = "board-perf-\(engine ? "nib" : "pencilkit")"
        att.lifetime = .keepAlways
        add(att)
        if let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] {
            let url = URL(filePath: dir, directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try? text.write(to: url.appending(path: "board-perf-\(engine ? "nib" : "pencilkit").txt"), atomically: true, encoding: .utf8)
        }
        print("[board-perf]\n" + text)
    }
}
