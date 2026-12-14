import XCTest

/// Pull to Add Page: the pull past the end of the last page, tried with real finger
/// paths. `testCaptureScenarios` is the recording run (`TEST_RUNNER_PULL_SCENE` picks the notebook,
/// scrolling direction, zoom and appearance; each gesture's start goes to `timeline.tsv` in
/// `NIB_SHOT_DIR` so video frames can be matched to it). The other tests check the outcomes.
@MainActor
final class PullToAddPageUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    private struct Scene {
        var notebook = "Biology"
        var preferences = "{}"
        var zoom = "1"
        var appearance = "dark"
        var horizontal: Bool { preferences.contains("horizontal") }
    }

    private static func scene(_ name: String) -> Scene {
        switch name {
        case "one-light": return Scene(notebook: "Literature", appearance: "light")
        case "horizontal": return Scene(preferences: #"{"scrollDirection":"horizontal"}"#)
        case "zoom-in": return Scene(zoom: "2")
        default: return Scene()
        }
    }

    private func launch(_ scene: Scene) {
        app = XCUIApplication()
        let hex = scene.preferences.utf8.map { String(format: "%02x", $0) }.joined()
        app.launchArguments = ["-NibStorageRoot", "pull-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                               "-NibAppearance", scene.appearance, "-NibOpenNotebook", scene.notebook, "-NibTestHooks",
                               "-NibPencilOnly", "-NibStartZoom", scene.zoom, "-editorPreferences", "<\(hex)>",
                               "-NibCoaches", "off"]
        app.launch()
        XCTAssertTrue(app.element("canvas.0").waitForExistence(timeout: 30), "the notebook did not open")
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 10))
        PathGesture.window = app.windows.firstMatch.frame
        settle(1.5)
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private var status: String {
        app.element("debug.refresh").tap()
        return (app.element("debug.status").value as? String) ?? ""
    }

    private func value(_ key: String, in s: String) -> String {
        guard let r = s.range(of: ";\(key)=") ?? s.range(of: "\(key)=") else { return "" }
        return String(s[r.upperBound...].prefix { $0 != ";" })
    }

    private var pages: Int { Int(value("pages", in: status)) ?? -1 }

    private var timeline: [String] = []
    private func mark(_ label: String) {
        timeline.append(String(format: "%.3f\t%@", Date().timeIntervalSince1970, label))
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] else { return }
        let url = URL(filePath: dir, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try? (timeline.joined(separator: "\n") + "\n").write(to: url.appending(path: "timeline.tsv"), atomically: true, encoding: .utf8)
    }

    private var window: CGRect { PathGesture.window }

    /// A finger path along the scrolling axis: `along` are distances moved towards the end of the
    /// notebook (up in vertical, left in horizontal), from a start near the trailing edge.
    private func pull(_ along: [CGFloat], duration: Double, hold: Double = 0.25, horizontal: Bool) throws {
        let start = horizontal ? CGPoint(x: window.width - 60, y: window.height * 0.55)
                               : CGPoint(x: window.width * 0.5, y: window.height - 40)
        let points = [start] + along.map { d in
            horizontal ? CGPoint(x: start.x - d, y: start.y) : CGPoint(x: start.x, y: start.y - d)
        }
        try PathGesture.draw(points, duration: duration, hold: hold)
        settle(duration + hold + 0.2)
    }

    /// Gets to the end of the notebook with drags shorter than the threshold (on a busy simulator a fast
    /// path arrives at about 700 pt/s, a real pull speed, so long "flicks" there are pulls).
    private func toEnd(horizontal: Bool) throws {
        for _ in 0..<12 {
            try pull([360], duration: 0.2, hold: 0, horizontal: horizontal)
            settle(0.5)
        }
        settle(1.0)
    }

    private var offsetY: Double {
        Double(value("off", in: status).split(separator: ",").last ?? "") ?? .nan
    }

    // MARK: Outcomes

    /// A pull short of the threshold, and a pull past it dragged back under it, add nothing and spring back
    /// to the end of the notebook.
    func testShortPullAndPullBackAddNothing() throws {
        launch(Scene())
        try toEnd(horizontal: false)
        let before = pages
        let end = offsetY
        try pull([300], duration: 1.0, horizontal: false)
        settle(1.0)
        XCTAssertEqual(pages, before, "a short pull added a page")
        XCTAssertEqual(offsetY, end, accuracy: 1, "a short pull did not spring back to the end")
        try pull([500, 200], duration: 2.0, horizontal: false)
        settle(1.0)
        XCTAssertEqual(pages, before, "a pull dragged back under the threshold added a page")
        XCTAssertEqual(offsetY, end, accuracy: 1, "a pull dragged back did not spring back to the end")
    }

    /// A pull past the threshold adds exactly one page at the end and lands on it; one Undo removes it.
    func testLongPullAddsOnePageThatOneUndoRemoves() throws {
        launch(Scene())
        try toEnd(horizontal: false)
        let before = pages
        try pull([460], duration: 1.4, horizontal: false)
        settle(1.5)
        let s = status
        XCTAssertEqual(Int(value("pages", in: s)), before + 1, "a long pull did not add exactly one page: \(s)")
        XCTAssertEqual(Int(value("page", in: s)), before, "did not land on the new page: \(s)")
        app.element("editor.undo").tap()
        settle(1.2)
        XCTAssertEqual(pages, before, "one Undo did not remove the added page")
    }

    // MARK: Recording run

    func testCaptureScenarios() throws {
        let name = ProcessInfo.processInfo.environment["PULL_SCENE"] ?? "many-dark"
        let s = Self.scene(name)
        launch(s)
        let h = s.horizontal
        try toEnd(horizontal: h)
        mark("at-end pages=\(pages)")
        mark("slow-short-200")
        try pull([200], duration: 1.2, horizontal: h)
        settle(1.2)
        mark("after slow-short pages=\(pages)")
        mark("pull-500-back-to-150")
        try pull([500, 150], duration: 2.4, horizontal: h)
        settle(1.2)
        mark("after pull-back pages=\(pages)")
        mark("release-before-395")
        try pull([405], duration: 1.6, horizontal: h)
        settle(1.2)
        mark("after before pages=\(pages)")
        mark("release-after-445")
        try pull([455], duration: 1.6, horizontal: h)
        settle(1.6)
        mark("after after pages=\(pages)")
        mark("undo")
        app.element("editor.undo").tap()
        settle(1.6)
        mark("after undo pages=\(pages)")
        try toEnd(horizontal: h)
        mark("fast-flick-460")
        try pull([470], duration: 0.15, hold: 0, horizontal: h)
        settle(1.8)
        mark("after flick pages=\(pages)")
        mark("far-pull-700")
        try pull([700], duration: 1.6, horizontal: h)
        settle(1.8)
        mark("after far pages=\(pages)")
        mark("done")
    }
}
