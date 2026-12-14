import XCTest
import QuartzCore

/// Zoom to sharp (measured on the iPad: Nib 0.5 s too slow from the WDA request to the final sharp frame).
///
/// Probe, not a gate: prints what a test runner's touch injection costs in Nib's editor (an accessibility snapshot of
/// the app, which WDA resolves for every point of a gesture), and the always-on `zoom` field event (`ZoomPerf`) of a
/// pinch in and a pinch out on a dense page. Simulator timings are relative only.
@MainActor
final class ZoomSharpUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testSnapshotCostAndZoomEvent() throws {
        let pages = Int(ProcessInfo.processInfo.environment["ZOOM_PAGES"] ?? "") ?? 6
        launch(["-NibInjectEngine", "1500"])
        for _ in 1..<pages { _ = command("addpage") }
        app.element("debug.inject").tap()
        settle(2)
        snapshotCost("editor")
        let w = app.windows.firstMatch.frame
        let c = CGPoint(x: w.midX, y: w.midY)
        // The bench's gesture: 60 to 220 pt radius on the diagonal over 0.45 s, then back.
        var t0 = Date()
        print("[zoomsharp] pinch in: request at abs \(CACurrentMediaTime())")
        try pinch(at: c, from: 120, to: 440, over: 0.45)
        print("[zoomsharp] pinch in: synthesizer returned after \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
        settle(3)
        snapshotCost("editor zoomed")
        t0 = Date()
        print("[zoomsharp] pinch out: request at abs \(CACurrentMediaTime())")
        try pinch(at: c, from: 440, to: 120, over: 0.45)
        print("[zoomsharp] pinch out: synthesizer returned after \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
        settle(3)
        print("[zoomsharp] zoom events: \(command("zoomperf?"))")
    }

    /// Scroll start (measured on the iPad: Nib's pages start moving 260 to 370 ms late under an injected
    /// two-finger drag). Prints the app's `scroll` events (`ScrollPerf`) for the bench's drags, with the runner's request
    /// time on the same clock: two fingers 440 pt in 0.8 s, two fingers in 0.3 s, one finger in 0.3 s (Pencil Only).
    func testScrollStart() throws {
        let pages = Int(ProcessInfo.processInfo.environment["ZOOM_PAGES"] ?? "") ?? 6
        launch(["-NibInjectEngine", "300"])
        for _ in 1..<pages { _ = command("addpage") }
        app.element("debug.inject").tap()
        settle(2)
        snapshotCost("editor")
        let w = app.windows.firstMatch.frame
        let any = ProcessInfo.processInfo.environment["ZOOM_ANY"] == "1"
        let runs = any ? [(2, 0.8, true), (2, 0.3, false), (1, 0.3, true)]
            : [(2, 0.8, true), (2, 0.8, false), (2, 0.3, true), (2, 0.3, false), (1, 0.3, true), (1, 0.8, false)]
        for (fingers, d, up) in runs {
            let dy = up ? -440.0 : 440.0
            let y0 = up ? w.midY + 220 : w.midY - 220
            let t0 = CACurrentMediaTime()
            try drag(fingers: fingers, from: CGPoint(x: w.midX, y: y0), dy: dy, over: d)
            print("[zoomsharp] drag \(fingers)f \(d)s: request at abs \(t0), returned after \(Int((CACurrentMediaTime() - t0) * 1000)) ms")
            settle(2.5)
        }
        print("[zoomsharp] scroll events (finger draws \(any)): \(command("scrollperf?"))")
    }

    /// `fingers` fingers 60 pt apart, side by side, moving `dy` points over `d` seconds after a 50 ms touch-down pause.
    private func drag(fingers: Int, from p: CGPoint, dy: Double, over d: Double) throws {
        func path(_ x: Double) -> MultiTouch.Path {
            var steps: [MultiTouch.Step] = [.init(point: CGPoint(x: p.x + x, y: p.y), time: 0)]
            for i in 1...24 {
                let t = Double(i) / 24
                steps.append(.init(point: CGPoint(x: p.x + x, y: p.y + dy * t), time: 0.05 + d * t))
            }
            return .init(steps: steps, liftAt: 0.05 + d + 0.001)
        }
        PathGesture.window = app.windows.firstMatch.frame
        try MultiTouch.perform(fingers == 1 ? [path(0)] : [path(-30), path(30)])
    }

    /// WDA resolves the application's coordinate space for every point of a gesture before it sends any touch. Loops
    /// that resolution for `ZOOM_LOOP` seconds in the editor (a shell samples the app meanwhile; see research notes).
    func testCoordinateLoop() throws {
        let seconds = Double(ProcessInfo.processInfo.environment["ZOOM_LOOP"] ?? "") ?? 12
        launch(["-NibInjectEngine", "300"])
        app.element("debug.inject").tap()
        settle(2)
        print("[zoomsharp] views: \(command("views?"))")
        print("[zoomsharp] loop editor start")
        let end = Date().addingTimeInterval(seconds)
        var ms: [Int] = []
        while Date() < end {
            let t = Date()
            _ = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 10, dy: 10)).screenPoint
            ms.append(Int(Date().timeIntervalSince(t) * 1000))
        }
        let sorted = ms.sorted()
        print("[zoomsharp] loop editor: n \(ms.count) median \(sorted[sorted.count / 2]) ms min \(sorted.first ?? 0) max \(sorted.last ?? 0)")
    }

    /// The benchmark's injection path in miniature: WebDriverAgent resolves the application's coordinate (an accessibility
    /// snapshot of the whole app, answered on its main thread) for the points of a W3C gesture before it sends a touch.
    /// Here `k` resolutions run right before a two-finger drag; the app's `scroll` event says when the first touch
    /// landed (`absDown`) on the runner's clock. A control app (Settings) shows what the same resolution costs there.
    func testInjectionDelayFollowsSnapshotCost() throws {
        launch(["-NibInjectEngine", "300"])
        app.element("debug.inject").tap()
        settle(2)
        // The command field's keyboard is part of the tree while it is up; the bench has none.
        app.element("debug.cmd").tap()
        app.typeText("\n")
        settle(1)
        snapshotCost("editor, keyboard down")
        let w = app.windows.firstMatch.frame
        for k in [0, 6] {
            let t0 = CACurrentMediaTime()
            for _ in 0..<k { _ = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 700, dy: 680)).screenPoint }
            try drag(fingers: 2, from: CGPoint(x: w.midX, y: w.midY + 220), dy: -440, over: 0.8)
            print("[zoomsharp] inject k=\(k): request at abs \(t0)")
            settle(4)
        }
        print("[zoomsharp] inject scroll events: \(command("scrollperf?"))")
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.activate()
        _ = settings.wait(for: .runningForeground, timeout: 10)
        settle(2)
        var ms: [Int] = []
        for _ in 0..<5 {
            let t = Date()
            _ = settings.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 10, dy: 10)).screenPoint
            ms.append(Int(Date().timeIntervalSince(t) * 1000))
        }
        let n = (try? settings.snapshot()).map { s -> Int in
            func c(_ x: XCUIElementSnapshot) -> Int { 1 + x.children.reduce(0) { $0 + c($1) } }
            return c(s)
        } ?? 0
        print("[zoomsharp] control app Settings: coordinate ms \(ms), \(n) elements")
        settings.terminate()
    }

    /// What one accessibility snapshot of the whole app costs on Nib's main thread (`AXSnapshotProbe`, timed inside the
    /// app) per screen: library, editor with one page, editor with `ZOOM_PAGES` pages, the pages sidebar open. The
    /// runner prints its abs time around each phase; `axcost*` lists every snapshot as end:ms on the same clock.
    func testSnapshotCostByScreen() throws {
        app = XCUIApplication()
        app.launchArguments += ["-NibTestHooks", "-NibCoaches", "off", "-editorPreferences", "<7b7d>",
                                "-editorToolState", "<7b7d>", "-NibPencilOnly",
                                "-NibStorageRoot", "zoomsharp-\(UUID().uuidString.prefix(8))", "-NibInjectEngine", "300",
                                "-NibAXTimer", "YES"]
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 30))
        settle(1)
        phase("library")
        openNotebook()
        app.element("debug.inject").tap()
        settle(1)
        app.element("debug.cmd").tap()
        app.typeText("\n")
        settle(1)
        phase("editor 1 page")
        let pages = Int(ProcessInfo.processInfo.environment["ZOOM_PAGES"] ?? "") ?? 30
        for _ in 1..<pages { _ = command("addpage") }
        app.element("debug.cmd").tap()
        app.typeText("\n")
        settle(1)
        phase("editor \(pages) pages")
        print("[zoomsharp] views: \(command("views?"))")
        let cost = command("axcost?")
        print("[zoomsharp] axcost: \(cost)")
        XCTAssertTrue(cost.contains("enabled=1;installed=1;"), "the timer did not install with -NibAXTimer YES: \(cost)")
        XCTAssertFalse(cost.contains(";n=0;"), "the timer recorded no snapshot: \(cost)")
        print("[zoomsharp] axcost records: \(command("axcost*"))")
        if ProcessInfo.processInfo.environment["ZOOM_TREE"] == "1" {
            for line in app.debugDescription.split(separator: "\n") { print("[zoomsharp] tree: \(line)") }
        }
    }

    /// Probe (AX_FIXTURE=library-500|notebook-300|pdf-900, AX_OPEN=<title>): the snapshot's size, depth and cost with
    /// a fixture library and, with AX_OPEN, that notebook open. The first snapshot of the launch is timed separately.
    func testSnapshotCostFixture() throws {
        let env = ProcessInfo.processInfo.environment
        let fixture = env["AX_FIXTURE"] ?? "notebook-300"
        app = XCUIApplication()
        app.launchArguments += ["-NibTestHooks", "-NibCoaches", "off", "-NibPencilOnly",
                                "-NibStorageRoot", "axsnap-\(fixture)", "-NibFixture", fixture, "-NibAXTimer", "YES"]
        if let open = env["AX_OPEN"] { app.launchArguments += ["-NibOpenNotebook", open] }
        app.launch()
        if env["AX_OPEN"] != nil {
            XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 120))
        } else {
            XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 120))
        }
        settle(3)
        // The debug command field is the editor's (EditorTestHooks): the library run measures the snapshots only.
        let editor = env["AX_OPEN"] != nil
        if editor { print("[axsnap] axcost before first: \(command("axcost?"))") }
        phase("\(fixture) \(env["AX_OPEN"] ?? "library") first")
        phase("\(fixture) \(env["AX_OPEN"] ?? "library") again")
        if editor {
            print("[axsnap] views: \(command("views?"))")
            print("[axsnap] axcost: \(command("axcost?"))")
            print("[axsnap] axcost records: \(command("axcost*"))")
        }
        if env["ZOOM_TREE"] == "1" {
            for line in app.debugDescription.split(separator: "\n") { print("[axsnap] tree: \(line)") }
        }
    }

    /// Without `-NibAXTimer YES` the accessibility snapshot timer is never installed (default off everywhere), even
    /// after many snapshots and perf actions.
    func testAXTimerOffByDefault() throws {
        launch()
        snapshotCost("editor, no flag")
        let cost = command("axcost?")
        print("[zoomsharp] axcost without the flag: \(cost)")
        XCTAssertTrue(cost.hasPrefix("enabled=0;installed=0;n=0;"), "the timer is active without -NibAXTimer YES: \(cost)")
    }

    private func phase(_ label: String) {
        let t0 = CACurrentMediaTime()
        snapshotCost(label)
        print("[zoomsharp] phase \(label): abs \(t0) to \(CACurrentMediaTime())")
    }

    private func openNotebook() {
        for _ in 0..<3 {
            app.element("library.new").tap()
            if app.element("library.new.notebook").waitForExistence(timeout: 3) || app.buttons["Notebook"].exists { break }
        }
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let name = app.element("newNotebook.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("AX Cost")
        app.element("newNotebook.template.grid").tap()
        app.setNewNotebookCover(false)
        app.element("newNotebook.create").tap()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 30))
        XCTAssertTrue(app.element("canvas.0").waitForExistence(timeout: 15))
        settle(1)
    }

    /// What resolving a coordinate costs (WDA does this for every point of a W3C action), and the tree's size.
    private func snapshotCost(_ label: String) {
        var ms: [Int] = []
        for _ in 0..<5 {
            let t = Date()
            _ = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 10, dy: 10)).screenPoint
            ms.append(Int(Date().timeIntervalSince(t) * 1000))
        }
        let t = Date()
        let snap = try? app.snapshot()
        let snapMs = Int(Date().timeIntervalSince(t) * 1000)
        var counts: [String: Int] = [:]
        var total = 0
        var maxDepth = 0
        func walk(_ s: XCUIElementSnapshot, depth: Int) {
            total += 1
            maxDepth = max(maxDepth, depth)
            let key = "\(s.elementType.rawValue)"
            counts[key, default: 0] += 1
            for ch in s.children { walk(ch, depth: depth + 1) }
        }
        if let snap { walk(snap, depth: 0) }
        let top = counts.sorted { $0.value > $1.value }.prefix(8).map { "type\($0.key)=\($0.value)" }.joined(separator: " ")
        print("[zoomsharp] \(label): coordinate ms \(ms), snapshot \(snapMs) ms, \(total) elements, depth \(maxDepth): \(top)")
        if ProcessInfo.processInfo.environment["ZOOM_TREE"] == "1" { print(app.debugDescription) }
    }

    /// Two fingers on the diagonal around `c`, `from` to `to` points apart, over `d` seconds (the bench's pinch).
    private func pinch(at c: CGPoint, from: Double, to: Double, over d: Double) throws {
        func path(_ s: Double) -> MultiTouch.Path {
            let k = 0.7071 / 2
            var steps: [MultiTouch.Step] = [.init(point: CGPoint(x: c.x + s * from * k, y: c.y + s * from * k), time: 0)]
            for i in 1...24 {
                let t = Double(i) / 24
                let r = (from + (to - from) * t) * k
                steps.append(.init(point: CGPoint(x: c.x + s * r, y: c.y + s * r), time: 0.05 + d * t))
            }
            return .init(steps: steps, liftAt: d + 0.06)
        }
        PathGesture.window = app.windows.firstMatch.frame
        try MultiTouch.perform([path(-1), path(1)])
    }

    private func launch(_ extra: [String] = []) {
        app = XCUIApplication()
        app.launchArguments += ["-NibTestHooks", "-NibCoaches", "off", "-NibNoPalmFilter", "-editorPreferences", "<7b7d>",
                                "-editorToolState", "<7b7d>",
                                ProcessInfo.processInfo.environment["ZOOM_ANY"] == "1" ? "-NibAnyInput" : "-NibPencilOnly",
                                "-NibStorageRoot", "zoomsharp-\(UUID().uuidString.prefix(8))"]
        app.launchArguments += extra
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 30))
        for _ in 0..<3 {
            app.element("library.new").tap()
            if app.element("library.new.notebook").waitForExistence(timeout: 3) || app.buttons["Notebook"].exists { break }
        }
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let name = app.element("newNotebook.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Zoom Sharp")
        app.element("newNotebook.template.grid").tap()
        app.setNewNotebookCover(false)
        app.element("newNotebook.create").tap()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 30))
        XCTAssertTrue(app.element("canvas.0").waitForExistence(timeout: 15))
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
        let end = Date().addingTimeInterval(5)
        while ((answer.value as? String) ?? "") == before, Date() < end { settle(0.1) }
        return (answer.value as? String) ?? ""
    }
}
