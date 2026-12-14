import XCTest

/// The page zoom regression and the ball pen on Nib's engine.
/// Uses the DEBUG hooks: `debug.status` carries `zoom=` (stack zoom factor relative to fit), `cpinch=`
/// (live page canvases whose own pinch could zoom only the ink) and `engine=` (ball pen engine state).
@MainActor
final class InkEngineUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication.freshLibrary()
        // A real iPad's palm filter can refuse synthetic finger drags (DEBUG switch).
        app.launchArguments += ["-NibTestHooks", "-editorPreferences", "<7b7d>", "-NibNoPalmFilter"]
    }

    private func launch(_ extra: [String] = []) {
        app.launchArguments += extra
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 15))
    }

    /// Before the fix every attached page canvas had a live pinch (UIKit re-enables it when the canvas
    /// joins a window), so two fingers zoomed only the strokes and the stack zoom stayed at 1.
    func testPinchZoomsThePageNotOnlyTheInk() {
        // Pencil only (the default): fingers scroll and zoom, as on a device.
        launch()
        openNewNotebook("Zoom Regression")
        app.element("debug.inject").tap()
        waitForStatus("strokes=1;")
        // Record both symptoms when it fails: the stack does not zoom, and the canvas can pinch.
        continueAfterFailure = true
        let canvas = app.element("canvas.0")
        XCTAssertTrue(canvas.waitForExistence(timeout: 10))
        XCTAssertEqual(zoom, 1, accuracy: 0.05)
        canvas.pinch(withScale: 2.5, velocity: 1)
        let zoomed = XCTWaiter().wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in self.zoom > 1.3 }, object: nil)], timeout: 10)
        XCTAssertEqual(zoomed, .completed, "the page stack did not zoom, status \(status)")
        attachScreenshot("ink-zoom-after-pinch")
        waitForStatus("cpinch=0;", "a page canvas can pinch its own ink")
        continueAfterFailure = false
        // A second page attaches a new slot (the moment UIKit re-enabled the pinch before the fix).
        app.element("editor.addPage").tap()
        let card = app.element("addPage.card.Current Template")
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.tap()
        waitForStatus("pages=2;")
        waitForStatus("cpinch=0;", "a newly attached canvas can pinch its own ink")
    }

    /// The ball pen on Nib's engine: a finger drag (finger drawing on) makes one engine stroke that is
    /// saved in the page (strokes and estrokes count it), undoes and redoes, and the eraser takes it.
    func testBallPenDrawsThroughNibEngine() {
        launch(["-NibAnyInput"])
        openNewNotebook("Engine Ball Pen")
        selectBallPen()
        waitForStatus("engine=nib;", "the ball pen is not on Nib's engine")
        let canvas = app.element("canvas.0")
        XCTAssertTrue(canvas.waitForExistence(timeout: 10))
        let from = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.3))
        let to = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.36))
        attachScreenshot("ink-engine-before-drag")
        from.press(forDuration: 0.05, thenDragTo: to)
        waitForStatus("estrokes=1", "the drag did not make an engine stroke")
        waitForStatus("strokes=1;")
        waitForStatus("undo=1;")
        attachScreenshot("ink-engine-ball-pen-stroke")
        app.element("editor.undo").tap()
        waitForStatus("estrokes=0")
        app.element("editor.redo").tap()
        waitForStatus("estrokes=1")
        // The eraser across the stroke: it is cut in two (Standard) or removed (Stroke).
        app.element("tool.eraser").tap()
        waitForStatus("tool=eraser;")
        let a = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.47, dy: 0.2))
        let b = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.49, dy: 0.45))
        a.press(forDuration: 0.05, thenDragTo: b)
        let erased = XCTWaiter().wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in !self.status.contains("estrokes=1") }, object: nil)], timeout: 10)
        XCTAssertEqual(erased, .completed, "the eraser did not change the engine stroke, status \(status)")
        attachScreenshot("ink-engine-ball-pen-erased")
        app.element("editor.undo").tap()
        waitForStatus("estrokes=1", "undo did not bring the erased engine stroke back")
    }

    /// Budgets measurable on the simulator: the engine layer presents no
    /// frame while nothing moves, and drawing strokes stays within CPU and memory metrics (reported by
    /// XCTest; GPU, energy and real latency are measured on the iPad).
    func testEngineIsIdleWhenNothingMovesAndLight() {
        launch(["-NibAnyInput"])
        openNewNotebook("Engine Budget")
        selectBallPen()
        let canvas = app.element("canvas.0")
        XCTAssertTrue(canvas.waitForExistence(timeout: 10))
        var row = 0
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        measure(metrics: [XCTCPUMetric(application: app), XCTMemoryMetric(application: app)], options: options) {
            for _ in 0..<4 {
                let y = 0.15 + Double(row % 14) * 0.05
                row += 1
                canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: y))
                    .press(forDuration: 0.02, thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: y + 0.02)))
            }
        }
        // Idle: no engine frame while nothing moves (after the finished layer's compaction, 2 s
        // after the last change).
        Thread.sleep(forTimeInterval: 3)
        app.element("debug.refresh").tap()
        let before = counter("eframes")
        XCTAssertGreaterThan(before, 0, "the engine layer never presented, status \(status)")
        Thread.sleep(forTimeInterval: 3)
        app.element("debug.refresh").tap()
        let after = counter("eframes")
        XCTAssertEqual(before, after, "the engine layer presented \(after - before) frames while idle")
        attachScreenshot("ink-engine-budget-page")
    }

    // MARK: Device budgets (run on the iPad, finger input)

    private static let ink = (subsystem: "com.matyasrathonyi.nib", category: "ink")
    private func signpost(_ name: String) -> XCTOSSignpostMetric {
        XCTOSSignpostMetric(subsystem: Self.ink.subsystem, category: Self.ink.category, name: name)
    }

    /// A notebook whose first page holds `count` engine strokes (`-NibInjectEngine`), ball pen selected.
    private func openDensePage(_ title: String, count: Int = 500, extra: [String] = []) {
        launch(["-NibAnyInput", "-NibInjectEngine", "\(count)"] + extra)
        openNewNotebook(title)
        app.element("debug.inject").tap()
        let filled = XCTWaiter().wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in self.counter("estrokes") >= count * 9 / 10 }, object: nil)], timeout: 30)
        XCTAssertEqual(filled, .completed, "the dense page did not fill, status \(status)")
        selectBallPen()
    }

    private func drawRows(_ canvas: XCUIElement, rows: Int, start: inout Int) {
        for _ in 0..<rows {
            let y = 0.12 + Double(start % 16) * 0.05
            start += 1
            canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: y))
                .press(forDuration: 0.05, thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: y + 0.03)),
                       withVelocity: 400, thenHoldForDuration: 0)
        }
    }

    /// B2 (main thread per event), B11 (stroke end), live encode, CPU and memory while writing on a
    /// dense page (500 engine strokes).
    func testDenseBallPenStrokeBudgets() {
        openDensePage("Dense Strokes")
        let canvas = app.element("canvas.0")
        XCTAssertTrue(canvas.waitForExistence(timeout: 10))
        var row = 0
        drawRows(canvas, rows: 1, start: &row) // warm-up
        let options = XCTMeasureOptions()
        options.iterationCount = 5
        measure(metrics: [signpost("ink.event"), signpost("ink.commit.lift"), signpost("ink.commit.model"),
                          signpost("ink.commit"), signpost("ink.live.encode"),
                          XCTCPUMetric(application: app), XCTMemoryMetric(application: app)], options: options) {
            drawRows(canvas, rows: 4, start: &row)
        }
        app.element("debug.refresh").tap()
        print("[ink-budget] dense strokes status \(status)")
        attachScreenshot("ink-dense-strokes")
    }

    /// B12: the eraser moving across a dense page (engine strokes cut), main thread and render.
    func testDenseEraseBudget() {
        openDensePage("Dense Erase")
        let canvas = app.element("canvas.0")
        XCTAssertTrue(canvas.waitForExistence(timeout: 10))
        app.element("tool.eraser").tap()
        waitForStatus("tool=eraser;")
        var column = 0
        let options = XCTMeasureOptions()
        options.iterationCount = 5
        measure(metrics: [signpost("ink.erase"), signpost("ink.erase.render"), XCTCPUMetric(application: app),
                          XCTMemoryMetric(application: app)], options: options) {
            for _ in 0..<2 {
                let x = 0.1 + Double(column % 16) * 0.05
                column += 1
                canvas.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.08))
                    .press(forDuration: 0.02, thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: x + 0.02, dy: 0.9)),
                           withVelocity: 600, thenHoldForDuration: 0)
            }
        }
        app.element("debug.refresh").tap()
        print("[ink-budget] dense erase status \(status)")
        attachScreenshot("ink-dense-erase")
    }

    /// B8 (engine part of opening): close and reopen a notebook with a dense engine page; the page's
    /// split, decode and hand-over is the `ink.page.show` signpost, the whole reopen the clock.
    func testReopenDenseEngineNotebook() {
        openDensePage("Dense Open")
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        options.invocationOptions = [.manuallyStart, .manuallyStop]
        measure(metrics: [signpost("ink.page.show"), XCTClockMetric(), XCTMemoryMetric(application: app)], options: options) {
            app.element("editor.close").tap()
            let item = app.element("notebook.Dense Open")
            XCTAssertTrue(item.waitForExistence(timeout: 15))
            startMeasuring()
            item.tap()
            XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 20))
            waitForStatus("estrokes=", timeout: 20)
            stopMeasuring()
        }
        attachScreenshot("ink-dense-reopen")
    }

    /// B1 with finger input (not Apple Pencil): touch timestamp to presented frame, the engine's ball pen per frame
    /// pacing (`-NibInkLatencyProbe`), 12 strokes each. PencilKit's ball pen, the run it was compared with, went with
    /// PencilKit.
    func testLatencyPerFramePacing() {
        var results: [String] = []
        // `-inkLiveImmediate YES` (UIUpdateLink immediate presentation) crashes iPadOS 27.1 in
        // CA::Render::encode_set_low_latency, so only the default path is compared.
        // Engine runs per frame pacing (`-inkLiveLink`).
        for link in ["update", "display", "direct"] {
            let engine = "nib"
            app = XCUIApplication.freshLibrary()
            app.launchArguments += ["-NibTestHooks", "-editorPreferences", "<7b7d>", "-NibNoPalmFilter",
                                    "-NibInkTiming", "-NibInkLatencyProbe", "-inkLiveLink", link]
            launch(["-NibAnyInput"])
            openNewNotebook("Latency \(engine) \(link)")
            app.element("tool.writing").tap()
            if !status.contains("tool=pen;") { app.element("tool.pen").tap() }
            waitForStatus("tool=pen;")
            selectBallPen()
            let canvas = app.element("canvas.0")
            XCTAssertTrue(canvas.waitForExistence(timeout: 10))
            var row = 0
            drawRows(canvas, rows: 12, start: &row)
            Thread.sleep(forTimeInterval: 1)
            XCTAssertFalse(status.hasPrefix("strokes=0;"), "engine=\(engine): the drags drew nothing, status \(status)")
            app.element("debug.refresh").tap()
            results.append("engine=\(engine) link=\(link) \(status)")
            print("[ink-budget] latency engine=\(engine) link=\(link) status \(status)")
            attachScreenshot("ink-latency-\(engine)-\(link)")
            app.terminate()
        }
        let a = XCTAttachment(string: results.joined(separator: "\n"))
        a.name = "ink-latency"
        a.lifetime = .keepAlways
        add(a)
    }

    private func counter(_ name: String) -> Int {
        let part = status.split(separator: ";").first { $0.hasPrefix(name + "=") }
        return part.flatMap { Int($0.dropFirst(name.count + 1)) } ?? -1
    }

    /// Pen tool, Ball Pen type (its popover), then checks that Nib's engine draws it.
    func selectBallPen() {
        // A second tap on the selected Writing tool hides its sub-bar, and Writing is the
        // default tool, so tap it only when the pen button is not already on screen.
        let pen = app.element("tool.pen")
        // Hittability is only asked once the button has a frame. The collapsed sub-bar keeps the pen
        // button in the tree with a zero frame, and asking `hittable` then fails the test ("Activation
        // point invalid"), which a predicate on `hittable` did whenever it was evaluated in that state.
        func penShows(_ timeout: TimeInterval) -> Bool {
            let end = Date().addingTimeInterval(timeout)
            repeat {
                if pen.exists, pen.frame.width > 1, pen.frame.height > 1, pen.isHittable { return true }
                Thread.sleep(forTimeInterval: 0.25)
            } while Date() < end
            return false
        }
        if !penShows(1) {
            app.element("tool.writing").tap()
            // The tap hid the sub-bar when Writing was already selected: the next one shows it.
            if !penShows(2) { app.element("tool.writing").tap() }
        }
        XCTAssertTrue(penShows(5), "the pen sub-bar did not show")
        if !status.contains("tool=pen;") { app.element("tool.pen").tap() }
        waitForStatus("tool=pen;")
        // A fresh library's pen is the Ball Pen (`engine=nib` shows without the popover).
        if !status.contains("engine=nib;") {
            // A tap on the selected pen opens its popover with the pen types.
            app.element("tool.pen").tap()
            let ball = app.element("penType.ball")
            XCTAssertTrue(ball.waitForExistence(timeout: 5), "pen type popover did not open")
            ball.tap()
            // Close the popover with a tap on the status bar strip, away from the page. UIKit sometimes
            // swallows the first outside tap while the pen type change settles, so try a few times.
            var gone = XCTWaiter.Result.timedOut
            // First the status bar strip, then the empty area right of the page (off the canvas).
            let outside = [CGVector(dx: 0.5, dy: 0.01), CGVector(dx: 0.97, dy: 0.6), CGVector(dx: 0.97, dy: 0.8)]
            for spot in outside where gone != .completed {
                if ball.exists { app.coordinate(withNormalizedOffset: spot).tap() }
                gone = XCTWaiter().wait(for: [XCTNSPredicateExpectation(
                    predicate: NSPredicate(format: "exists == false"), object: ball)], timeout: 3)
            }
            XCTAssertEqual(gone, .completed, "the pen popover stayed open")
        }
        waitForStatus("engine=nib;", "the ball pen is not on Nib's engine")
    }

    // MARK: Steps

    private var zoom: Double {
        let part = status.split(separator: ";").first { $0.hasPrefix("zoom=") }
        return part.flatMap { Double($0.dropFirst(5)) } ?? 0
    }

    func openNewNotebook(_ title: String) {
        app.element("library.new").tap()
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let name = app.element("newNotebook.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText(title)
        app.element("newNotebook.template.grid").tap()
        app.setNewNotebookCover(false)
        app.element("newNotebook.create").tap()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 15))
        waitForStatus("pages=1;")
    }

    var status: String { (app.element("debug.status").value as? String) ?? "" }

    func waitForStatus(_ fragment: String, _ message: String = "", timeout: TimeInterval = 10) {
        let element = app.element("debug.status")
        let predicate = NSPredicate(format: "value CONTAINS %@", fragment)
        let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)],
                                      timeout: timeout)
        XCTAssertEqual(result, .completed, "\(message) expected \(fragment), status is \(status)")
    }

    func attachScreenshot(_ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
