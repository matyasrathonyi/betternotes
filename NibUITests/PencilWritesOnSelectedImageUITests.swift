import XCTest

/// With a selection held for another tool, a Pencil
/// stroke that starts INSIDE a selected image writes on it (ink); the image moves only from its handles or its
/// outline. Before, the held selection's overlay took every touch inside the image's box, so the stroke
/// moved the image. The simulator has no Pencil: fingers draw (`-NibAnyInput`) and stand in for it, with
/// Settings > Object Selection on (a pen tap on an image selects it) and Nib Ink on the pen, as on a device.
@MainActor
final class PencilWritesOnSelectedImageUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    /// Fails on the old code: the stroke inside the image moved it and made no ink.
    func testPenStrokeInsideASelectedImageWritesAndTheOutlineStillMoves() throws {
        launch()
        place(0.04)
        let img0 = try image()
        // A pen tap on the image selects it (Object Selection), the pen stays the tool.
        tapWindow(img0.center)
        XCTAssertTrue(app.element("selection.actions").waitForExistence(timeout: 5), "the pen tap did not select the image: \(status)")
        waitForStatus("tool=pen;")
        shot("item3-image-selected")
        // A stroke that starts inside the image: ink, the image stays.
        let before = count("strokes")
        let c = img0.center
        try PathGesture.draw([CGPoint(x: c.x - 50, y: c.y), CGPoint(x: c.x, y: c.y + 18), CGPoint(x: c.x + 50, y: c.y - 6)],
                             duration: 0.6)
        let deadline = Date().addingTimeInterval(5)
        while count("strokes") == before, Date() < deadline { settle(0.2) }
        settle(0.5)
        shot("item3-stroke-inside-image")
        let img1 = try image()
        XCTAssertEqual(count("strokes"), before + 1, "the stroke inside the selected image was not ink: \(status)")
        XCTAssertEqual(img1.frame.minX, img0.frame.minX, accuracy: 0.5, "the stroke moved the image: \(img0.frame) -> \(img1.frame)")
        XCTAssertEqual(img1.frame.minY, img0.frame.minY, accuracy: 0.5, "the stroke moved the image: \(img0.frame) -> \(img1.frame)")
        waitForStatus("tool=pen;")
        // Selected again: a drag that starts on its outline (left side, a quarter down: no handle there)
        // moves it, and makes no ink.
        tapWindow(CGPoint(x: c.x + 30, y: c.y + 40))
        XCTAssertTrue(app.element("selection.actions").waitForExistence(timeout: 5), "the second pen tap did not select the image: \(status)")
        let strokes = count("strokes")
        let edge = windowPoint(CGPoint(x: img1.frame.minX + 1, y: img1.frame.minY + img1.frame.height * 0.25))
        let origin = app.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: edge.x, dy: edge.y))
            .press(forDuration: 0.3, thenDragTo: origin.withOffset(CGVector(dx: edge.x + 120, dy: edge.y + 80)))
        settle(1)
        shot("item3-outline-drag-moves")
        let img2 = try image()
        XCTAssertEqual(count("strokes"), strokes, "the drag from the outline made ink: \(status)")
        XCTAssertGreaterThan(img2.frame.minX - img1.frame.minX, 30, "the outline drag did not move the image: \(img1.frame) -> \(img2.frame)")
        XCTAssertGreaterThan(img2.frame.minY - img1.frame.minY, 20, "the outline drag did not move the image: \(img1.frame) -> \(img2.frame)")
        waitForStatus("tool=pen;")
    }

    /// The band follows a rotated image's own frame. Rotated 40 degrees, its box is far wider
    /// than the picture: a stroke that starts in the box but off the picture writes, and a drag from the
    /// picture's visible left edge moves it. Failed before the fix (the band followed the box: that stroke moved
    /// the image, that drag wrote).
    func testRotatedImageBandFollowsItsEdges() throws {
        launch(steps: "page:1;wait:1;tap:tool.lasso;wait:0.6;objtap:440,340;wait:0.6;objects:rotateBy=40;wait:0.8;"
               + "objects:deselect;wait:0.4;tap:tool.writing;key:pen;wait:0.6")
        place(0.04)
        let img0 = try image()
        let c = CGPoint(x: img0.frame.midX, y: img0.frame.midY)
        let angle = 40 * Double.pi / 180
        /// A point of the image in its own (unrotated) coordinates, from its centre, on the page.
        func onImage(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: c.x + x * cos(angle) - y * sin(angle), y: c.y + x * sin(angle) + y * cos(angle))
        }
        tapWindow(img0.center)
        XCTAssertTrue(app.element("selection.actions").waitForExistence(timeout: 5), "the pen tap did not select the image: \(status)")
        shot("item3-rotated-selected")
        // In the box's left band (where the old band was) but off the picture and clear of the handles: ink, the
        // image stays.
        let before = count("strokes")
        let offPicture = windowPoint(CGPoint(x: c.x - 150, y: c.y - 60))
        try PathGesture.draw([offPicture, CGPoint(x: offPicture.x - 40, y: offPicture.y + 10), CGPoint(x: offPicture.x - 80, y: offPicture.y)],
                             duration: 0.5)
        let deadline = Date().addingTimeInterval(5)
        while count("strokes") == before, Date() < deadline { settle(0.2) }
        settle(0.5)
        shot("item3-rotated-corner-stroke")
        let img1 = try image()
        XCTAssertEqual(count("strokes"), before + 1, "a stroke off the rotated picture was not ink: \(status)")
        XCTAssertEqual(img1.frame.minX, img0.frame.minX, accuracy: 0.5, "a stroke off the rotated picture moved it")
        // Selected again: a drag from the middle of its visible left edge moves it and makes no ink.
        tapWindow(img0.center)
        XCTAssertTrue(app.element("selection.actions").waitForExistence(timeout: 5), "the second pen tap did not select the image: \(status)")
        let strokes = count("strokes")
        let edge = windowPoint(onImage(-img0.frame.width / 2 + 2, 0))
        let origin = app.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: edge.x, dy: edge.y))
            .press(forDuration: 0.3, thenDragTo: origin.withOffset(CGVector(dx: edge.x + 120, dy: edge.y + 80)))
        settle(1)
        shot("item3-rotated-edge-drag")
        let img2 = try image()
        XCTAssertEqual(count("strokes"), strokes, "the drag from the rotated edge made ink: \(status)")
        XCTAssertGreaterThan(img2.frame.minX - img1.frame.minX, 30, "the rotated edge drag did not move the image: \(img1.frame) -> \(img2.frame)")
    }

    /// While a held image is being cropped (More > Crop), a stroke inside the crop box does not
    /// write; the crop stays up. Before the fix the stroke wrote on the image and dropped the selection mid-crop.
    func testStrokeInsideACropBoxDoesNotWrite() throws {
        launch()
        place(0.04)
        let img0 = try image()
        tapWindow(img0.center)
        XCTAssertTrue(app.element("selection.actions").waitForExistence(timeout: 5), "the pen tap did not select the image: \(status)")
        _ = ask("objects crop")
        _ = ask("objects cropInset=30")
        XCTAssertTrue(app.element("crop.done").waitForExistence(timeout: 5), "no crop bar")
        let before = count("strokes")
        let c = img0.center
        try PathGesture.draw([CGPoint(x: c.x - 30, y: c.y), CGPoint(x: c.x, y: c.y + 12), CGPoint(x: c.x + 30, y: c.y - 4)],
                             duration: 0.5)
        settle(1.5)
        shot("item3-crop-stroke")
        XCTAssertEqual(count("strokes"), before, "a stroke inside the crop box wrote: \(status)")
        XCTAssertTrue(app.element("crop.done").exists, "the crop ended under the stroke")
    }

    // MARK: Steps

    static let objectSelection = ["-editorPreferences", "<7b226f626a65637453656c656374696f6e223a747275657d>"]

    private func launch(steps: String = "tap:tool.writing;key:pen;wait:0.6;page:1;wait:1") {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAppearance", "dark", "-editorToolState", "<7b7d>", "-NibCoaches", "off",
                                "-NibTestHooks", "-NibAnyInput",
                                "-NibSeedLibrary", "showcase", "-NibOpenNotebook", "Biology",
                                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryS",
                                "-NibSceneSteps", steps + ";objects:done"]
            + Self.objectSelection
        app.launch()
        XCTAssertTrue(app.element("scene.done").waitForExistence(timeout: 120), "scene steps did not finish")
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 10))
        PathGesture.window = app.windows.firstMatch.frame
        settle(1)
    }

    private func place(_ f: Double) {
        _ = ask("scroll place 1 \(f)")
        settle(0.5)
    }

    /// The window point of page 2 point `p`, from the text box's and the image's page frames and window
    /// centres (`objframes`): the canvas element's frame is not exactly the page.
    private func windowPoint(_ p: CGPoint) -> CGPoint {
        let list = objects()
        guard let t = list.first(where: { $0.kind == "text" }), let i = list.first(where: { $0.kind == "image" }),
              abs(i.frame.midX - t.frame.midX) > 1 else {
            XCTFail("no text box and image to map page points: \(ask("objframes"))")
            return .zero
        }
        let k = (i.center.x - t.center.x) / (i.frame.midX - t.frame.midX)
        return CGPoint(x: t.center.x + (p.x - t.frame.midX) * k, y: t.center.y + (p.y - t.frame.midY) * k)
    }

    private func tapWindow(_ p: CGPoint) {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: p.x, dy: p.y)).tap()
        settle(0.8)
    }

    private func image() throws -> (frame: CGRect, center: CGPoint) {
        let o = try XCTUnwrap(objects().first { $0.kind == "image" }, "no image: \(ask("objframes"))")
        return (o.frame, o.center)
    }

    // MARK: Readouts

    private var status: String { (app.element("debug.status").value as? String) ?? "" }

    private func value(_ key: String) -> String {
        guard let r = status.range(of: "\(key)=") else { return "" }
        return String(status[r.upperBound...].prefix { $0 != ";" })
    }

    private func count(_ key: String) -> Int { Int(value(key).prefix { $0.isNumber }) ?? -1 }

    private func waitForStatus(_ fragment: String, _ message: String = "", timeout: TimeInterval = 10) {
        let predicate = NSPredicate(format: "value CONTAINS %@", fragment)
        let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: app.element("debug.status"))],
                                      timeout: timeout)
        XCTAssertEqual(result, .completed, "\(message) expected \(fragment), status is \(status)")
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
        // The on-screen keyboard of the command field covers the lower half of the page until it goes.
        let gone = Date().addingTimeInterval(3)
        while app.keyboards.count > 0, Date() < gone { settle(0.1) }
        return value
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
