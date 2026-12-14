import XCTest

/// Whiteboard tiles are Nib's ink file (`boards/<id>/ink/<tx>_<ty>.nibink`, FORMAT.md
/// sections 10 and 15). Real finger strokes on the board (`-NibAnyInput`), saved, the app closed and opened again; the
/// board's `debug.cmd` hooks (BoardTestHooks.swift) read its model and list its tile files on disk (`bfiles`). In
/// PencilKit-era builds tiles were PencilKit data (`.pkdrawing`): the file checks fail there, and old tiles were read.
@MainActor
final class BoardInkFileUITests: XCTestCase {
    var app: XCUIApplication!
    private var root = ""

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    /// Strokes of several tools, one partly erased with the Precision eraser (a mask), in two tiles far apart: saved as
    /// `.nibink` tiles only, and after the app is closed and opened again the board holds the same strokes (tools,
    /// masks, bounds) and has nothing to undo.
    func testBoardTilesSaveAsNibInkAndSurviveReopen() {
        launch()
        for (tool, y) in [("ball", 0.3), ("pencil", 0.42), ("highlighter", 0.54), ("fountain", 0.66)] as [(String, CGFloat)] {
            command("btool \(tool)")
            drag((0.3, y), (0.65, y + 0.02))
        }
        command("btool precision")
        drag((0.45, 0.25), (0.45, 0.48))
        // A second tile: board point (3000, 3000) is in tile (1, 1).
        command("bzoom 1 3000 3000")
        command("btool brush")
        drag((0.3, 0.4), (0.6, 0.45))
        let drawn = status()
        XCTAssertEqual(int(drawn, "engine"), 5, "\(drawn)")
        XCTAssertGreaterThanOrEqual(int(drawn, "masked"), 1, "the Precision eraser masked nothing: \(drawn)")
        save()
        let files = fields(command("bfiles"))
        XCTAssertEqual(int(files, "pkdrawing"), 0, "tiles saved as PencilKit data: \(files)")
        XCTAssertEqual(int(files, "other"), 0, "\(files)")
        XCTAssertGreaterThanOrEqual(int(files, "nibink"), 2, "not one .nibink file per tile: \(files)")
        XCTAssertEqual(int(files, "conflicts"), 0, "\(files)")
        shot("board-nibink-saved")

        app.terminate()
        launch(root: root)
        let reopened = status()
        XCTAssertEqual(int(reopened, "engine"), 5, "strokes lost: \(drawn) -> \(reopened)")
        XCTAssertEqual(int(reopened, "pk"), 0, "\(reopened)")
        XCTAssertEqual(reopened["tools"].map(sorted), drawn["tools"].map(sorted), "tools changed: \(drawn) -> \(reopened)")
        XCTAssertEqual(reopened["masked"], drawn["masked"], "masks lost: \(drawn) -> \(reopened)")
        XCTAssertEqual(reopened["undo"], "0", "a reopened board has something to undo")
        if let a = bounds(drawn), let b = bounds(reopened) {
            XCTAssertEqual(a.minX, b.minX, accuracy: 1); XCTAssertEqual(a.minY, b.minY, accuracy: 1)
            XCTAssertEqual(a.maxX, b.maxX, accuracy: 1); XCTAssertEqual(a.maxY, b.maxY, accuracy: 1)
        } else {
            XCTFail("no bounds: \(drawn) -> \(reopened)")
        }
        // Opening wrote nothing.
        XCTAssertEqual(fields(command("bfiles")), files, "opening the board changed its files")
        shot("board-nibink-reopened")
    }

    /// A board whose tiles are PencilKit data (`.pkdrawing`, as boards stored them before stage 3c) opens blank and
    /// writable; its old files stay on disk untouched and new ink is saved beside them as `.nibink` (no converter).
    func testOldPencilKitTilesAreNotReadAndStayOnDisk() {
        launch(["-NibBoardLegacyTiles", "60"])
        let start = status()
        XCTAssertEqual(int(start, "strokes"), 0, "old PencilKit tiles were read: \(start)")
        let old = fields(command("bfiles"))
        let oldTiles = int(old, "pkdrawing")
        XCTAssertGreaterThan(oldTiles, 0, "no old tiles: \(old)")
        XCTAssertEqual(int(old, "nibink"), 0, "\(old)")
        command("btool ball")
        drag((0.3, 0.5), (0.6, 0.5))
        XCTAssertEqual(int(status(), "engine"), 1, "the board is not writable")
        save()
        let after = fields(command("bfiles"))
        XCTAssertEqual(int(after, "pkdrawing"), oldTiles, "old tiles were removed: \(old) -> \(after)")
        XCTAssertEqual(int(after, "nibink"), 1, "\(after)")
        app.terminate()
        launch(root: root)
        let reopened = status()
        XCTAssertEqual(int(reopened, "engine"), 1, "\(reopened)")
        XCTAssertEqual(int(reopened, "strokes"), 1, "\(reopened)")
        XCTAssertEqual(int(fields(command("bfiles")), "pkdrawing"), oldTiles)
    }

    /// A board's ink is Nib's own model (`NibDrawing`) from load to save. Opening a seeded
    /// board, writing with two tools, the Standard eraser, undo, redo, saving and opening again convert no stroke to or
    /// from the tagged PencilKit form (`openPk`, `savePk` and `pkconv?` count `EngineInk.encode` and
    /// `EngineInk.decode`), and the reopened board holds what was drawn. Before stage 5f the board decoded every tile
    /// to PencilKit strokes and decoded those again on open (300 here), and encoded every pen lift.
    func testBoardPathMakesNoPencilKitConversions() {
        launch(["-NibBoardStrokes", "300"])
        let opened = status()
        XCTAssertEqual(int(opened, "engine"), 300, "\(opened)")
        let open = fields(command("bperf"))
        XCTAssertEqual(int(open, "openPk"), 0, "the open converted strokes to or from PencilKit: \(open)")
        XCTAssertEqual(command("pkconv0"), "pkconv=0")
        command("bzoom 1 -9000 -4000")
        command("btool ball")
        drag((0.3, 0.5), (0.6, 0.52))
        command("btool pencil")
        drag((0.3, 0.6), (0.6, 0.62))
        command("btool standard")
        drag((0.45, 0.45), (0.45, 0.66))
        let erased = status()
        command("btool ball")
        XCTAssertEqual(tapUndo(), true)
        XCTAssertEqual(tapRedo(), true)
        let drawn = status()
        XCTAssertEqual(drawn["strokes"], erased["strokes"], "undo and redo changed the board: \(erased) -> \(drawn)")
        XCTAssertGreaterThan(int(drawn, "engine"), 300, "\(drawn)")
        save()
        let saved = fields(command("bperf"))
        XCTAssertEqual(int(saved, "savePk"), 0, "the save converted strokes: \(saved)")
        XCTAssertEqual(command("pkconv?"), "pkconv=0", "drawing, erasing, undo, redo or saving converted strokes")

        app.terminate()
        launch(["-NibBoardStrokes", "300"], root: root)
        let reopened = status()
        XCTAssertEqual(reopened["engine"], drawn["engine"], "strokes lost: \(drawn) -> \(reopened)")
        XCTAssertEqual(reopened["tools"].map(sorted), drawn["tools"].map(sorted), "\(drawn) -> \(reopened)")
        XCTAssertEqual(int(fields(command("bperf")), "openPk"), 0, "the reopen converted strokes")
    }

    /// On the iPad, after a same-launch reopen both highlighter strokes were missing in 3 of
    /// 5 reopens. The board's first frame came at the content origin (an await between the strokes reaching the surface
    /// and the saved viewport) and the highlighter layer kept that picture. Five reopens from the library in one launch:
    /// each time the highlighter layer presents only at the board's own camera (`offcam` 0) and draws both strokes.
    /// `NIB_BOARD_OPEN_LATE_WAIT` (runner environment) adds `-NibBoardOpenLateWait`, a wait at the old place: then
    /// this fails.
    func testHighlightersShowAfterSameLaunchReopens() {
        let late = ProcessInfo.processInfo.environment["NIB_BOARD_OPEN_LATE_WAIT"] != nil
        launch(late ? ["-NibBoardOpenLateWait"] : [])
        command("btool highlighter")
        drag((0.3, 0.4), (0.6, 0.42))
        drag((0.3, 0.5), (0.6, 0.52))
        command("btool ball")
        drag((0.3, 0.6), (0.6, 0.62))
        XCTAssertEqual(fields(command("bhl"))["board"], "2", "the highlighter strokes were not drawn: \(status())")
        var answers: [String] = []
        for i in 1...5 {
            app.element("editor.close").tap()
            let tile = app.element("notebook.File Board")
            XCTAssertTrue(tile.waitForExistence(timeout: 15), "no board in the library (reopen \(i))")
            tile.tap()
            XCTAssertTrue(canvas.waitForExistence(timeout: 30), "the board did not open again (reopen \(i))")
            XCTAssertTrue(app.element("debug.cmd").waitForExistence(timeout: 10), "no board test hooks (reopen \(i))")
            settle(1)
            answers.append("reopen \(i): \(command("bhl"))")
        }
        let text = (late ? "late wait\n" : "") + answers.joined(separator: "\n")
        let att = XCTAttachment(string: text)
        att.name = "board-reopen-highlighters"
        att.lifetime = .keepAlways
        add(att)
        if let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] {
            let url = URL(filePath: dir, directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try? text.write(to: url.appending(path: "board-reopen-highlighters.txt"), atomically: true, encoding: .utf8)
        }
        for a in answers {
            let f = fields(a.components(separatedBy: ": ").last ?? "")
            XCTAssertEqual(f["board"], "2", "highlighter strokes lost: \(text)")
            XCTAssertEqual(f["offcam"], "0", "the highlighter layer drew before the board's viewport: \(text)")
            XCTAssertEqual(f["drawn"], "2", "the highlighter layer does not draw both strokes: \(text)")
            XCTAssertGreaterThan(Int(f["presents"] ?? "") ?? 0, 0, "the highlighter layer never presented: \(text)")
        }
    }

    private func tapUndo() -> Bool { tapCapsule("editor.undo") }
    private func tapRedo() -> Bool { tapCapsule("editor.redo") }

    private func tapCapsule(_ id: String) -> Bool {
        let b = app.element(id)
        guard b.waitForExistence(timeout: 5) else { return false }
        b.tap()
        settle(0.5)
        return true
    }

    /// A measurement, not a gate: the 3,000-stroke speed board (`-NibBoardStrokes 3000`, Nib Ink strokes; before stage 3c
    /// `-NibBoardEngineStrokes` asked for them) opened, one stroke drawn and saved, the app closed and the board opened
    /// again. The app logs `board.open` and `board.save` (LibraryPerf, read from the simulator's log afterwards); the
    /// tile files on disk (`bfiles`) are attached and written to `$NIB_SHOT_DIR/board3000-files.txt` when set.
    func testThreeThousandStrokeBoardOpenSaveReopen() {
        launch(["-NibBoardStrokes", "3000", "-NibBoardEngineStrokes"])
        let start = status()
        XCTAssertEqual(int(start, "engine"), 3000, "\(start)")
        let created = command("bfiles")
        command("btool ball")
        drag((0.3, 0.5), (0.6, 0.52))
        let firstOpen = command("bperf")
        save()
        let saved = command("bfiles")
        let savePerf = command("bperf")
        app.terminate()
        launch(["-NibBoardStrokes", "3000", "-NibBoardEngineStrokes"], root: root)
        let reopened = status()
        XCTAssertEqual(int(reopened, "engine"), 3001, "\(reopened)")
        let reopenPerf = command("bperf")
        let text = "created: \(created)\nfirst open: \(firstOpen)\nafter one-stroke save: \(saved)\n\(savePerf)\n"
            + "reopened: \(reopenPerf)\nstatus: \(reopened)"
        let att = XCTAttachment(string: text)
        att.name = "board3000-files"
        att.lifetime = .keepAlways
        add(att)
        if let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] {
            let url = URL(filePath: dir, directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try? text.write(to: url.appending(path: "board3000-files.txt"), atomically: true, encoding: .utf8)
        }
    }

    // MARK: Helpers

    private func launch(_ extra: [String] = [], root existing: String? = nil) {
        root = existing ?? "uitest-boardfile-\(UUID().uuidString)"
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", root, "-libraryViewMode", "grid", "-librarySort", "modified",
                               "-NibTestHooks", "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>",
                               "-NibAnyInput", "-NibAppearance", "light",
                               "-NibNewWhiteboard", "File Board"] + extra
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

    private func save() {
        XCTAssertEqual(command("bsave"), "saving")
        let end = Date().addingTimeInterval(10)
        while command("bsaved?") != "saved=1", Date() < end { settle(0.3) }
        XCTAssertEqual(command("bsaved?"), "saved=1", "the board did not save")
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

    private func sorted(_ list: String) -> String { list.split(separator: ",").sorted().joined(separator: ",") }

    private func bounds(_ f: [String: String]) -> CGRect? {
        let v = (f["bounds"] ?? "").split(separator: ",").compactMap { Double($0) }
        return v.count == 4 ? CGRect(x: v[0], y: v[1], width: v[2], height: v[3]) : nil
    }

    private var canvas: XCUIElement { app.element("board.canvas") }

    private func drag(_ a: (CGFloat, CGFloat), _ b: (CGFloat, CGFloat)) {
        canvas.coordinate(withNormalizedOffset: CGVector(dx: a.0, dy: a.1))
            .press(forDuration: 0.05, thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: b.0, dy: b.1)),
                   withVelocity: .slow, thenHoldForDuration: 0.05)
        settle(0.5)
    }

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
}
