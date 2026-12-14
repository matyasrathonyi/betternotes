import XCTest

/// Pinch zoom stays where the fingers are. The page point under the pinch's centre
/// must stay under it through the pinch (zoom in, zoom out to the fit, two-finger pan while pinching), and after the
/// lift the page settles into place frame by frame, not in one jump.
///
/// Measured from `probe zoomlog?` (DEBUG, PageStackView): per transaction the first page's frame in the window and the
/// pinch's centre: "t gesture zZ xMINX..MAXX yMINY offO inI pPX,PY nN". The page point under the centre, as a fraction
/// of the page's width on screen, times that width is the anchor drift in screen points. The same probe exists in the
/// old code, so the test runs unchanged on it and fails there.
@MainActor
final class ZoomAnchorUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    // MARK: Rows

    struct Row {
        var t = 0.0, gesture = "", z = 0.0, minX = 0.0, maxX = 0.0, minY = 0.0, px = 0.0, py = 0.0, n = 0
        var width: Double { maxX - minX }
        var centreX: Double { (minX + maxX) / 2 }
        /// The page point under the pinch centre, in page widths.
        var anchor: (Double, Double) { width > 0 ? ((px - minX) / width, (py - minY) / width) : (0, 0) }
    }

    static func parse(_ s: String) -> [Row] {
        s.components(separatedBy: " | ").compactMap { line in
            let parts = line.split(separator: " ").map(String.init)
            guard parts.count >= 9, let t = Double(parts[0]) else { return nil }
            var r = Row(t: t, gesture: parts[1])
            for p in parts.dropFirst(2) {
                if p.hasPrefix("z") { r.z = Double(p.dropFirst()) ?? 0 }
                else if p.hasPrefix("x") {
                    let e = p.dropFirst().components(separatedBy: "..").compactMap(Double.init)
                    if e.count == 2 { r.minX = e[0]; r.maxX = e[1] }
                } else if p.hasPrefix("y") { r.minY = Double(p.dropFirst()) ?? 0 }
                else if p.hasPrefix("p") {
                    let e = p.dropFirst().split(separator: ",").compactMap { Double($0) }
                    if e.count == 2 { r.px = e[0]; r.py = e[1] }
                } else if p.hasPrefix("n") { r.n = Int(p.dropFirst()) ?? 0 }
            }
            return r
        }
    }

    struct Drift { var total = 0.0, step = 0.0, steps = 0, zoomFrom = 0.0, zoomTo = 0.0 }

    /// Over the pinch rows with two touches (one run, the longest): how far the page point that was under the centre
    /// at the first row is from the centre at the last row (`total`), and the largest such move between two rows
    /// (`step`), both in screen points.
    static func drift(_ rows: [Row]) -> Drift {
        var runs: [[Row]] = [[]]
        for r in rows {
            if r.gesture == "pinch", r.n == 2 { runs[runs.count - 1].append(r) } else if !runs[runs.count - 1].isEmpty { runs.append([]) }
        }
        guard let run = runs.max(by: { $0.count < $1.count }), run.count >= 2 else { return Drift() }
        var d = Drift(steps: run.count - 1, zoomFrom: run[0].width, zoomTo: run[run.count - 1].width)
        let a0 = run[0].anchor, last = run[run.count - 1]
        d.total = hypot(last.anchor.0 - a0.0, last.anchor.1 - a0.1) * last.width
        for i in 1..<run.count {
            let a = run[i - 1].anchor, b = run[i].anchor
            d.step = max(d.step, hypot(b.0 - a.0, b.1 - a.1) * run[i].width)
        }
        return d
    }

    /// After the last pinch row: the largest move of the page (left edge and top) between two transactions, and the
    /// page centre's distance from the window's centre at rest (x).
    static func settle(_ rows: [Row], windowMidX: Double) -> (largestStep: Double, steps: Int, restOffCentre: Double, restWidth: Double) {
        guard let i = rows.lastIndex(where: { $0.gesture == "pinch" }), i + 1 < rows.count else {
            let w = rows.last?.width ?? 0
            return (0, 0, abs((rows.last?.centreX ?? 0) - windowMidX), w)
        }
        var largest = 0.0
        var prev = rows[i]
        var steps = 0
        for r in rows[(i + 1)...] where r.width > 0 {
            // A bake changes the zoom scale, not the page on screen: compare frames, which do not change at a bake.
            largest = max(largest, hypot(r.minX - prev.minX, r.minY - prev.minY), abs(r.width - prev.width))
            prev = r
            steps += 1
        }
        return (largest, steps, abs(prev.centreX - windowMidX), prev.width)
    }

    // MARK: Gestures

    /// Two fingers around `c` (window points), `from` to `to` points apart on a horizontal line, over `d` seconds,
    /// with the centre moving by `move` on the way.
    private func pinch(at c: CGPoint, from: Double, to: Double, over d: Double, move: CGVector = .zero) throws {
        func path(_ s: Double) -> MultiTouch.Path {
            var steps: [MultiTouch.Step] = [.init(point: CGPoint(x: c.x + s * from / 2, y: c.y), time: 0)]
            for i in 1...48 {
                let t = Double(i) / 48
                let half = (from + (to - from) * t) / 2
                steps.append(.init(point: CGPoint(x: c.x + move.dx * t + s * half, y: c.y + move.dy * t), time: 0.05 + d * t))
            }
            return .init(steps: steps, liftAt: d + 0.15)
        }
        PathGesture.window = app.windows.firstMatch.frame
        try MultiTouch.perform([path(-1), path(1)])
    }

    private func measure(_ label: String, _ gesture: () throws -> Void) rethrows -> [Row] {
        _ = command("probe zoomlog")
        try gesture()
        settle(2)
        let raw = command("probe zoomlog?")
        let rows = Self.parse(raw)
        print("[s1] \(label): \(rows.count) rows")
        for r in rows { print("[s1] \(label) \(r.gesture) z\(r.z) x\(r.minX)..\(r.maxX) y\(r.minY) p\(r.px),\(r.py) n\(r.n)") }
        return rows
    }

    // MARK: Tests

    /// At the fit a portrait page is narrower than the landscape window. A spread at the right part of the page to
    /// about 3x keeps the page point under the fingers within 3 pt; the old zoom-step clamp kept the page centred
    /// while it grew, so the point slid out from under the fingers (hundreds of points).
    func testPinchInAtTheSideKeepsThePointUnderTheFingers() throws {
        launch()
        let w = app.windows.firstMatch.frame
        let c = CGPoint(x: w.minX + w.width * 0.66, y: w.minY + w.height * 0.6)
        let rows = try measure("in") { try pinch(at: c, from: 60, to: 190, over: 1.0) }
        let d = Self.drift(rows)
        print("[s1] in: drift \(d.total) pt, worst step \(d.step) pt over \(d.steps) steps, width \(d.zoomFrom) to \(d.zoomTo)")
        XCTAssertGreaterThanOrEqual(d.steps, 10, "the pinch did not zoom")
        XCTAssertGreaterThan(d.zoomTo, d.zoomFrom * 1.8, "the pinch did not zoom in far enough")
        XCTAssertLessThanOrEqual(d.total, 3, "the page point under the fingers drifted \(d.total) pt during the pinch")
        XCTAssertLessThanOrEqual(d.step, 3, "the page point under the fingers jumped \(d.step) pt in one step")
        attach("s1-in")
    }

    /// From about 2.6x, a pinch at the side back past the fit: the point stays under the fingers while the zoom
    /// changes, and after the lift the page moves to the centre over several frames (no step over 60 pt) and ends
    /// centred at the fit.
    func testPinchOutAtTheSideSettlesSmoothlyAtTheFit() throws {
        launch()
        let w = app.windows.firstMatch.frame
        let c = CGPoint(x: w.minX + w.width * 0.66, y: w.minY + w.height * 0.6)
        try pinch(at: CGPoint(x: w.midX, y: w.midY), from: 60, to: 170, over: 0.8)
        settle(2)
        let rows = try measure("out") { try pinch(at: c, from: 260, to: 50, over: 1.0) }
        let d = Self.drift(rows.filter { $0.gesture != "pinch" || $0.width > 0 })
        let s = Self.settle(rows, windowMidX: Double(w.midX))
        print("[s1] out: drift \(d.total) pt, worst step \(d.step) over \(d.steps) steps, width \(d.zoomFrom) to \(d.zoomTo); settle largest step \(s.largestStep) pt over \(s.steps) turns, rest \(s.restOffCentre) pt off centre, width \(s.restWidth)")
        XCTAssertGreaterThanOrEqual(d.steps, 10, "the pinch did not zoom")
        XCTAssertLessThan(d.zoomTo, d.zoomFrom * 0.6, "the pinch did not zoom out")
        XCTAssertLessThanOrEqual(d.total, 3, "the page point under the fingers drifted \(d.total) pt during the pinch")
        XCTAssertLessThanOrEqual(d.step, 3, "the page point under the fingers jumped \(d.step) pt in one step")
        XCTAssertLessThanOrEqual(s.restOffCentre, 1, "the page did not end centred at the fit")
        XCTAssertLessThanOrEqual(s.largestStep, 60, "the page jumped \(s.largestStep) pt after the lift")
        attach("s1-out")
    }

    /// Two fingers spreading a little while both move right and down (a pan inside the pinch): the page follows the
    /// centre.
    func testPinchWithPanFollowsTheFingers() throws {
        launch()
        let w = app.windows.firstMatch.frame
        try pinch(at: CGPoint(x: w.midX, y: w.midY), from: 60, to: 150, over: 0.8)
        settle(2)
        let c = CGPoint(x: w.minX + w.width * 0.4, y: w.minY + w.height * 0.45)
        let rows = try measure("pan") { try pinch(at: c, from: 120, to: 170, over: 1.0, move: CGVector(dx: 160, dy: 90)) }
        let d = Self.drift(rows)
        print("[s1] pan: drift \(d.total) pt, worst step \(d.step) over \(d.steps) steps")
        XCTAssertGreaterThanOrEqual(d.steps, 10, "the pinch did not run")
        XCTAssertLessThanOrEqual(d.total, 3, "the page point under the fingers drifted \(d.total) pt during the pinch and pan")
        XCTAssertLessThanOrEqual(d.step, 3, "the page point under the fingers jumped \(d.step) pt in one step")
    }

    /// Stress case: Nib goes to the background with two fingers down in a pinch below the fit at the side of the
    /// page (if the synthesizer returns before the lift, as it may). Back in Nib the page sits at the fit, centred.
    func testHomeDuringAPinchBelowTheFitEndsAtTheFit() throws {
        launch()
        let w = app.windows.firstMatch.frame
        let fit = app.element("canvas.0").frame
        let c = CGPoint(x: w.minX + w.width * 0.66, y: w.minY + w.height * 0.6)
        func path(_ s: Double) -> MultiTouch.Path {
            var steps: [MultiTouch.Step] = [.init(point: CGPoint(x: c.x + s * 110, y: c.y), time: 0)]
            for i in 1...24 {
                let t = Double(i) / 24
                steps.append(.init(point: CGPoint(x: c.x + s * (110 - 70 * t), y: c.y), time: 0.05 + 0.8 * t))
            }
            steps.append(.init(point: CGPoint(x: c.x + s * 40, y: c.y), time: 3.4))
            return .init(steps: steps, liftAt: 3.5)
        }
        PathGesture.window = w
        let t0 = Date()
        try MultiTouch.perform([path(-1), path(1)])
        print("[s1] home mid-pinch: the synthesizer returned after \(Date().timeIntervalSince(t0)) s (lift at 3.5 s)")
        settle(1.2)
        XCUIDevice.shared.press(.home)
        settle(3)
        app.activate()
        settle(3)
        let end = app.element("canvas.0").frame
        print("[s1] home mid-pinch: fit \(fit), after \(end)")
        XCTAssertEqual(end.width, fit.width, accuracy: 1, "the page did not end at the fit")
        XCTAssertEqual(end.midX, w.midX, accuracy: 1, "the page did not end centred")
    }

    /// A one-finger drag that starts during the settle after an off-centre pinch cancels the
    /// settle, whose end was the bake. The zoom must still bake (zoom scale back to 1) once the drag ends. The settle
    /// is slowed to 4 s (DEBUG `-zoomSettleSeconds`): the synthesizer returns about 0.36 s after the lift, later than
    /// the real 0.2 s settle. `TEST_RUNNER_SETTLE_OLD=1`: the old logic (`-settleDragBakeOld YES`), expected to fail.
    func testDragDuringTheSettleStillBakes() throws {
        var extra = ["-zoomSettleSeconds", "4"]
        if ProcessInfo.processInfo.environment["SETTLE_OLD"] == "1" { extra += ["-settleDragBakeOld", "YES"] }
        launch(extra)
        let w = app.windows.firstMatch.frame
        let c = CGPoint(x: w.minX + w.width * 0.66, y: w.minY + w.height * 0.6)
        // To about 1.8x: off-centre and narrower than the window (the settle runs), away from the width snap.
        _ = command("probe zoomlog")
        try pinch(at: c, from: 60, to: 110, over: 1.0)
        // The page stack's DEBUG probe (its accessibility value, refreshed every 0.5 s): no typing, so it is read
        // while the settle runs.
        settle(0.6)
        let during = (app.element("editor.pageStack").value as? String) ?? ""
        // Without the page stack gesture probe the settle cannot be seen, so skip.
        if during.isEmpty { throw XCTSkip("needs the page stack gesture probe") }
        try PathGesture.draw([CGPoint(x: w.midX - 60, y: w.midY + 160), CGPoint(x: w.midX - 60, y: w.midY - 90)],
                             duration: 0.4, settle: 0.02)
        settle(5)
        let after = command("probe bakes?")
        let rows = Self.parse(command("probe zoomlog?"))
        let part = { (v: String) in v.split(separator: ";").filter { ["settle", "snap", "anim", "drag", "decel"].contains($0.split(separator: "=").first.map(String.init) ?? "") }.joined(separator: ";") }
        print("[s1] drag during the settle: during \(part(during)) after \(after)")
        for r in rows where r.gesture != "pinch" { print("[s1] drag-settle \(r.gesture) z\(r.z) x\(r.minX)..\(r.maxX) y\(r.minY)") }
        XCTAssertTrue(during.contains("settle=1"), "the settle was not running when the drag began: \(part(during))")
        XCTAssertTrue(after.contains("zs=1.000"), "the zoom stayed unbaked after a drag during the settle: \(after)")
        XCTAssertTrue(after.contains("pending=0"), "a bake was left pending: \(after)")
    }

    // MARK: Interrupting a snap

    /// One finger, two quick taps at `p` (window points), through the event synthesizer (it does not wait for the
    /// app to go idle, so the taps land inside a running snap).
    private func doubleTap(at p: CGPoint) throws {
        PathGesture.window = app.windows.firstMatch.frame
        try PathGesture.perform(touches: [([.init(point: p, time: 0)], 0.04), ([.init(point: p, time: 0.15)], 0.19)])
    }

    /// The largest move of the first page's frame on screen between two logged frames (left edge, right edge, top),
    /// in screen points, and where it happened. `skipFinger`: not between two scroll frames at the same zoom (the
    /// finger's own move; the synthesizer sometimes delivers several samples in one frame).
    static func largestStep(_ rows: [Row], skipFinger: Bool = false) -> (step: Double, at: String) {
        var best = (step: 0.0, at: "-")
        for (a, b) in zip(rows, rows.dropFirst()) {
            if skipFinger, a.gesture == "scroll", b.gesture == "scroll", abs(a.z - b.z) < 0.0001 { continue }
            let s = max(abs(b.minX - a.minX), abs(b.maxX - a.maxX), abs(b.minY - a.minY))
            if s > best.step { best = (s, String(format: "%@ z%.3f > %@ z%.3f", a.gesture, a.z, b.gesture, b.z)) }
        }
        return best
    }

    /// A second double tap during the double tap's snap (slowed to 2 s, DEBUG `-zoomSnapSeconds`): the snap stops on
    /// the frame on screen and the page goes back to the whole page from there. Before, the first snap
    /// jumped to the screen width and baked before the second began.
    func testDoubleTapDuringTheSnapTakesOverWithoutAJump() throws {
        launch(["-zoomSnapSeconds", "2"])
        let w = app.windows.firstMatch.frame
        let p = CGPoint(x: w.midX + 40, y: w.midY)
        _ = command("probe zoomlog")
        try doubleTap(at: p)
        settle(0.5)
        try doubleTap(at: p)
        settle(3)
        let rows = Self.parse(command("probe zoomlog?"))
        XCTAssertGreaterThan(rows.count, 20, "too few frames logged")
        guard let first = rows.first, let last = rows.last, first.width > 0 else { return }
        let widthZoom = w.width / first.width
        let peak = rows.map(\.z).max() ?? 0
        let step = Self.largestStep(rows)
        print("[snap] double tap twice: rows \(rows.count) widthZoom \(String(format: "%.3f", widthZoom)) peak \(String(format: "%.3f", peak)) largest step \(String(format: "%.1f", step.step)) at \(step.at) final width \(String(format: "%.1f", last.width)) vs \(String(format: "%.1f", first.width))")
        for r in rows.prefix(400) { print(String(format: "[snap] dt2 %.4f %@ z%.4f x%.1f..%.1f y%.1f", r.t, r.gesture, r.z, r.minX, r.maxX, r.minY)) }
        XCTAssertGreaterThan(peak, 1.05, "the first snap did not start")
        XCTAssertLessThan(peak, widthZoom - 0.02, "the first snap reached the width: the second double tap did not take over")
        XCTAssertLessThan(step.step, 40, "the page jumped between two frames: \(step.at)")
        XCTAssertEqual(last.width, first.width, accuracy: 1, "the page did not end at the whole page")
        attach("double-tap-twice-end")
    }

    /// A one-finger drag during the double tap's snap (slowed to 3 s): the snap stops where it is, the page follows
    /// the finger with no jump, and the zoom bakes when the drag ends. Before, each snap frame wrote its
    /// offset over the drag.
    func testDragDuringTheSnapFollowsTheFinger() throws {
        launch(["-zoomSnapSeconds", "3"])
        let w = app.windows.firstMatch.frame
        let p = CGPoint(x: w.midX + 40, y: w.midY)
        _ = command("probe bakes")
        _ = command("probe zoomlog")
        try doubleTap(at: p)
        settle(0.4)
        try PathGesture.draw([CGPoint(x: w.midX - 60, y: w.midY + 160), CGPoint(x: w.midX - 60, y: w.midY - 90)],
                             duration: 0.4, settle: 0.02)
        settle(4)
        let after = command("probe bakes?")
        let rows = Self.parse(command("probe zoomlog?"))
        guard let first = rows.first, first.width > 0 else { return XCTFail("no frames logged") }
        let widthZoom = w.width / first.width
        let scrolls = rows.filter { $0.gesture == "scroll" }
        let travel = (scrolls.map(\.minY).max() ?? 0) - (scrolls.map(\.minY).min() ?? 0)
        let peak = rows.map(\.z).max() ?? 0
        let step = Self.largestStep(rows, skipFinger: true)
        print("[snap] drag during the snap: rows \(rows.count) scroll rows \(scrolls.count) travel \(String(format: "%.1f", travel)) peak \(String(format: "%.3f", peak)) widthZoom \(String(format: "%.3f", widthZoom)) largest step \(String(format: "%.1f", step.step)) at \(step.at) after \(after)")
        for r in rows.prefix(400) { print(String(format: "[snap] drag %.4f %@ z%.4f x%.1f..%.1f y%.1f", r.t, r.gesture, r.z, r.minX, r.maxX, r.minY)) }
        XCTAssertGreaterThan(peak, 1.02, "the snap did not start")
        XCTAssertLessThan(peak, widthZoom - 0.02, "the snap ran on to the width under the drag")
        XCTAssertGreaterThan(travel, 120, "the page did not follow the finger during the snap")
        XCTAssertLessThan(step.step, 40, "the page jumped between two frames: \(step.at)")
        XCTAssertTrue(after.contains("pending=0"), "a bake was left pending: \(after)")
    }

    // MARK: Helpers

    private func launch(_ extra: [String] = []) {
        app = XCUIApplication()
        app.launchArguments += ["-NibTestHooks", "-NibCoaches", "off", "-NibNoPalmFilter", "-editorPreferences", "<7b7d>",
                                "-editorToolState", "<7b7d>", "-NibPencilOnly",
                                "-NibStorageRoot", "lane3-zoom-\(UUID().uuidString.prefix(8))"]
        // `TEST_RUNNER_ZOOM_OLD=1` on the xcodebuild command line: the same binary with the old logic (expected to fail).
        if ProcessInfo.processInfo.environment["ZOOM_OLD"] == "1" { app.launchArguments += ["-zoomAnchorOld", "YES"] }
        app.launchArguments += extra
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
        name.typeText("Zoom Anchor")
        app.element("newNotebook.template.grid").tap()
        app.setNewNotebookCover(false)
        app.element("newNotebook.create").tap()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 20))
        XCTAssertTrue(app.element("canvas.0").waitForExistence(timeout: 10))
        PathGesture.window = app.windows.firstMatch.frame
        settle(1)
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
