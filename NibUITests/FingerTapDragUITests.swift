import XCTest

/// A finger drag never selects or moves an object: the app waits briefly to tell a tap from a drag; a drag
/// scrolls the canvas, a tap selects the object.
///
/// Pencil Only on (fingers do not draw), Biology page 2 with its text box and image, plus a rectangle and a
/// sticky note made at launch. With the pen, pencil, highlighter, eraser and lasso:
/// - a finger drag that starts on an object that is not selected scrolls the page; nothing is selected and
///   nothing moves (before, the drag selected the object and moved it);
/// - a finger tap on an object selects it;
/// - a finger drag that starts on the selection moves it, and the page does not scroll.
/// The same for handwriting selected with the lasso.
@MainActor
final class FingerTapDragUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    /// The tools by shortcut key (EditorShortcuts.swift) and the status name each one shows.
    private let tools: [(key: String, status: String)] = [
        ("p", "pen"), ("2", "pencil"), ("h", "highlighter"), ("e", "eraser"), ("v", "lasso"),
    ]
    private let kinds = ["text", "image", "shape", "sticky"]

    /// Fails on the old code: the drag selected the object and moved it, the page stayed.
    func testFingerDragOnAnUnselectedObjectScrollsThePage() throws {
        launch()
        let start = objects()
        XCTAssertEqual(Set(start.map(\.kind)), Set(kinds), "missing objects: \(ask("objframes"))")
        var up = true
        for tool in tools {
            pick(tool)
            for kind in kinds {
                place(0.04)
                let before = objects()
                let o = try XCTUnwrap(before.first { $0.kind == kind })
                let y0 = offsetY()
                let from = grabPoint(o)
                drag(from, by: CGVector(dx: 0, dy: up ? -180 : 180))
                up.toggle()
                settle(1.5)
                let after = objects()
                if tool.status == "pen" { shot("finger-drag-\(kind)-scrolls") }
                let y1 = offsetY()
                XCTAssertGreaterThan(abs(y1 - y0), 40, "\(tool.status) \(kind): the page did not scroll (\(y0) -> \(y1))")
                XCTAssertFalse(selected(), "\(tool.status) \(kind): the drag selected it: \(ask("objframes"))")
                for (b, a) in zip(before, after) {
                    XCTAssertEqual(a.kind, b.kind)
                    XCTAssertEqual(a.frame.minX, b.frame.minX, accuracy: 0.5, "\(tool.status) \(kind): the \(b.kind) moved: \(b.frame) -> \(a.frame)")
                    XCTAssertEqual(a.frame.minY, b.frame.minY, accuracy: 0.5, "\(tool.status) \(kind): the \(b.kind) moved: \(b.frame) -> \(a.frame)")
                }
                waitForStatus("tool=\(tool.status);", "\(tool.status) \(kind): the drag changed the tool")
            }
        }
        XCTAssertEqual(count("undo"), undoAtStart, "a drag made an undo step")
    }

    /// A finger tap selects each object with each tool; a finger drag that starts on the selection moves
    /// that object (the others and the page stay); undo puts it back.
    func testFingerTapSelectsAndADragOnTheSelectionMovesIt() throws {
        launch()
        for tool in tools {
            pick(tool)
            for kind in kinds {
                place(0.04)
                let before = objects()
                let o = try XCTUnwrap(before.first { $0.kind == kind })
                let at = grabPoint(o)
                let tapped = Date()
                window(at).tap()
                XCTAssertTrue(app.element("selection.actions").waitForExistence(timeout: 3),
                              "\(tool.status) \(kind): the finger tap did not select it")
                // Informational: a tap is handled on the lift, with no double-tap wait.
                if tool.status == "pen" { print("[finger-tap] \(kind) selected after \(Date().timeIntervalSince(tapped)) s (XCUITest included)") }
                XCTAssertTrue(selected())
                let y0 = offsetY()
                drag(at, by: CGVector(dx: 90, dy: 60))
                settle(1)
                let after = objects()
                if tool.status == "pen" { shot("finger-drag-selected-\(kind)-moves") }
                XCTAssertEqual(offsetY(), y0, accuracy: 2, "\(tool.status) \(kind): the page scrolled under a drag on the selection")
                for (b, a) in zip(before, after) {
                    let dx = a.frame.minX - b.frame.minX, dy = a.frame.minY - b.frame.minY
                    if b.kind == kind {
                        XCTAssertGreaterThan(dx, 30, "\(tool.status) \(kind): the selection did not move right: \(b.frame) -> \(a.frame)")
                        XCTAssertGreaterThan(dy, 20, "\(tool.status) \(kind): the selection did not move down: \(b.frame) -> \(a.frame)")
                    } else {
                        XCTAssertEqual(abs(dx) + abs(dy), 0, accuracy: 0.5, "\(tool.status) \(kind): the \(b.kind) moved too")
                    }
                }
                waitForStatus("tool=\(tool.status);", "\(tool.status) \(kind): the drag changed the tool")
                app.element("editor.undo").tap()
                var back = try XCTUnwrap(objects().first { $0.kind == kind })
                let deadline = Date().addingTimeInterval(3)
                while abs(back.frame.minX - o.frame.minX) > 0.5, Date() < deadline {
                    settle(0.3)
                    back = try XCTUnwrap(objects().first { $0.kind == kind })
                }
                XCTAssertEqual(back.frame.minX, o.frame.minX, accuracy: 0.5, "\(tool.status) \(kind): undo did not put it back")
                XCTAssertEqual(back.frame.minY, o.frame.minY, accuracy: 0.5, "\(tool.status) \(kind): undo did not put it back")
                putDown()
            }
        }
    }

    /// With the text box selected, a finger drag that starts on the image scrolls the page;
    /// the text box stays selected and nothing moves. Fails on the old code (the drag selected the image and
    /// moved it).
    func testFingerDragOnAnotherObjectScrollsAndKeepsTheSelection() throws {
        launch()
        place(0.04)
        let before = objects()
        let text = try XCTUnwrap(before.first { $0.kind == "text" })
        let image = try XCTUnwrap(before.first { $0.kind == "image" })
        window(text.center).tap()
        XCTAssertTrue(app.element("selection.actions").waitForExistence(timeout: 3), "the tap did not select the text box")
        let kept = selectionBounds
        let y0 = offsetY()
        drag(image.center, by: CGVector(dx: 0, dy: -180))
        settle(1.5)
        shot("finger-drag-other-object-scrolls")
        XCTAssertGreaterThan(abs(offsetY() - y0), 40, "the page did not scroll")
        XCTAssertTrue(selected(), "the drag put the selection down")
        XCTAssertEqual(selectionBounds, kept, "the selection changed: \(kept) -> \(selectionBounds)")
        for (b, a) in zip(before, objects()) {
            XCTAssertEqual(a.frame, b.frame, "the \(b.kind) moved: \(b.frame) -> \(a.frame)")
        }
    }

    /// Two short lines far apart, selected by one lasso. A finger drag across the blank
    /// middle of the selection's box scrolls (the selection stays where it is); a drag on one of the lines
    /// moves the selection. Fails on the old code (the blank middle counted as the selection and moved it).
    func testFingerDragAcrossASparseInkSelectionScrolls() throws {
        launch(then: "inkline:90,740,150,745;wait:0.5;inkline:460,740,520,745;wait:0.5;"
               + "tap:tool.lasso;wait:0.6;lasso:80,725,450,35;wait:1;objects:dismissMenu;",
               extra: [])
        waitForStatus("tool=lasso;")
        place(-0.3)
        XCTAssertTrue(app.element("selection.actions").waitForExistence(timeout: 5), "the lines are not selected")
        let b0 = selectionBounds
        XCTAssertGreaterThan(b0.width, 300, "both lines are not selected: \(b0)")
        let y0 = offsetY()
        drag(pagePoint(CGPoint(x: 305, y: 742)), by: CGVector(dx: 0, dy: -180))
        settle(1.5)
        shot("finger-drag-sparse-ink-gap-scrolls")
        XCTAssertGreaterThan(abs(offsetY() - y0), 40, "a drag across the blank middle of the selection did not scroll")
        XCTAssertEqual(selectionBounds, b0, "a drag across the blank middle moved the selection: \(b0) -> \(selectionBounds)")
        place(-0.3)
        let y1 = offsetY()
        drag(pagePoint(CGPoint(x: 120, y: 742)), by: CGVector(dx: 80, dy: -50))
        settle(1)
        let b1 = selectionBounds
        XCTAssertEqual(offsetY(), y1, accuracy: 2, "the page scrolled under a drag on the selected line")
        XCTAssertGreaterThan(b1.minX - b0.minX, 30, "a drag on a selected line did not move the selection: \(b0) -> \(b1)")
    }

    /// Handwriting selected with the lasso: a finger drag on the selection moves it; once it is put down,
    /// a finger drag on the same handwriting scrolls the page. A guard, not a proof: the old code passes
    /// it too (its drag only ever selected objects, never ink).
    func testFingerDragMovesAnInkSelectionAndScrollsOverUnselectedInk() throws {
        launch(then: "tap:tool.lasso;wait:0.6;lasso:70,515,460,170;wait:1;objects:dismissMenu;")
        waitForStatus("tool=lasso;")
        place(-0.2)
        XCTAssertTrue(app.element("selection.actions").waitForExistence(timeout: 5), "the handwriting is not selected")
        let b0 = selectionBounds
        XCTAssertGreaterThan(b0.width, 200, "the handwriting is not selected: \(b0)")
        let middle = pagePoint(CGPoint(x: b0.midX, y: b0.midY))
        let y0 = offsetY()
        drag(middle, by: CGVector(dx: 90, dy: -60))
        settle(1)
        shot("finger-drag-ink-selection-moves")
        let b1 = selectionBounds
        XCTAssertEqual(offsetY(), y0, accuracy: 2, "the page scrolled under a drag on the ink selection")
        XCTAssertGreaterThan(b1.minX - b0.minX, 30, "the ink selection did not move right: \(b0) -> \(b1)")
        XCTAssertLessThan(b1.minY - b0.minY, -20, "the ink selection did not move up: \(b0) -> \(b1)")
        app.element("editor.undo").tap()
        settle(0.6)
        putDown()
        XCTAssertFalse(app.element("selection.actions").exists, "the selection stayed")
        place(-0.2)
        let y1 = offsetY()
        drag(pagePoint(CGPoint(x: 200, y: 600)), by: CGVector(dx: 0, dy: -180))
        settle(1.5)
        XCTAssertGreaterThan(abs(offsetY() - y1), 40, "a drag on unselected handwriting did not scroll")
        XCTAssertFalse(app.element("selection.actions").exists, "a drag on unselected handwriting selected it")
    }

    // MARK: Steps

    private var undoAtStart = 0

    /// Biology, page 2 (a text box and an image), with a rectangle and a sticky note added, nothing selected, the pen as the tool, Pencil Only on; `then` runs after that.
    private func launch(then steps: String = "", extra: [String] = []) {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += extra + ["-NibAppearance", "dark", "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>",
                                "-editorShapeTool", "<7b7d>", "-NibCoaches", "off", "-NibTestHooks", "-NibPencilOnly",
                                "-NibSeedLibrary", "showcase", "-NibOpenNotebook", "Biology",
                                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryS",
                                "-NibSceneSteps", "tap:tool.writing;key:pen;wait:0.6;page:1;wait:1;"
                                    + "tap:tool.shapes;wait:0.5;tap:shapeTool.rectangle;drag:80,260,280,330;wait:0.8;"
                                    + "objects:deselect;wait:0.3;tap:tool.stickyNote;wait:0.8;objtap:200,430;wait:1;"
                                    + "objects:endEditing;objects:deselect;wait:0.5;tap:tool.writing;wait:0.4;key:pen;wait:0.6;"
                                    + steps + "objects:done"]
        app.launch()
        XCTAssertTrue(app.element("scene.done").waitForExistence(timeout: 120), "scene steps did not finish")
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 10))
        settle(1)
        undoAtStart = count("undo")
    }

    private func pick(_ tool: (key: String, status: String)) {
        app.typeKey(tool.key, modifierFlags: [])
        waitForStatus("tool=\(tool.status);", "picking the \(tool.status)")
        settle(0.4)
    }

    /// Page 2's top at fraction `f` of the screen, without animation.
    private func place(_ f: Double) {
        _ = ask("scroll place 1 \(f)")
        settle(0.5)
    }

    /// A tap on an empty part of page 2 puts the selection down.
    private func putDown() {
        window(pagePoint(CGPoint(x: 500, y: 130))).tap()
        settle(0.6)
        XCTAssertFalse(selected(), "a tap on an empty spot left the selection: \(ask("objframes"))")
    }

    /// Where a finger takes the object: its middle (the rectangle has the default fill; its sides have
    /// resize handles).
    private func grabPoint(_ o: (kind: String, frame: CGRect, center: CGPoint)) -> CGPoint { o.center }

    private func drag(_ from: CGPoint, by v: CGVector) {
        window(from).press(forDuration: 0.05, thenDragTo: window(CGPoint(x: from.x + v.dx, y: from.y + v.dy)))
    }

    private func window(_ p: CGPoint) -> XCUICoordinate {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: p.x, dy: p.y))
    }

    /// The window point of page 2 point `p`, from the text box's and the image's page frames and window
    /// centres (`objframes`): the canvas element's frame is not exactly the page.
    private func pagePoint(_ p: CGPoint) -> CGPoint {
        let list = objects()
        guard let t = list.first(where: { $0.kind == "text" }), let i = list.first(where: { $0.kind == "image" }),
              abs(i.frame.midX - t.frame.midX) > 1 else {
            XCTFail("no text box and image to map page points: \(ask("objframes"))")
            return .zero
        }
        let k = (i.center.x - t.center.x) / (i.frame.midX - t.frame.midX)
        return CGPoint(x: t.center.x + (p.x - t.frame.midX) * k, y: t.center.y + (p.y - t.frame.midY) * k)
    }

    // MARK: Readouts

    private var status: String { (app.element("debug.status").value as? String) ?? "" }

    private func value(_ key: String) -> String {
        guard let r = status.range(of: "\(key)=") else { return "" }
        return String(status[r.upperBound...].prefix { $0 != ";" })
    }

    private func count(_ key: String) -> Int { Int(value(key).prefix { $0.isNumber }) ?? -1 }

    private func offsetY() -> CGFloat {
        CGFloat(Double(value("off").split(separator: ",").last ?? "") ?? .nan)
    }

    private func waitForStatus(_ fragment: String, _ message: String = "", timeout: TimeInterval = 10) {
        let predicate = NSPredicate(format: "value CONTAINS %@", fragment)
        let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: app.element("debug.status"))],
                                      timeout: timeout)
        XCTAssertEqual(result, .completed, "\(message) expected \(fragment), status is \(status)")
    }

    /// The selection's page bounds (DEBUG label on the selection bar).
    private var selectionBounds: CGRect {
        NSCoder.cgRect(for: app.element("selection.actions").label.replacingOccurrences(of: "bounds=", with: ""))
    }

    private func selected() -> Bool { ask("objframes").hasSuffix("sel=1") }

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

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: screenshot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] else { return }
        let url = URL(filePath: dir, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try? screenshot.pngRepresentation.write(to: url.appending(path: "\(name).png"))
    }
}
