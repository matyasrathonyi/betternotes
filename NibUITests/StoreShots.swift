import XCTest

/// App Store screenshots: launches Nib on the `store` seed library (StoreSeed and its demo files)
/// in light appearance, landscape, opens each scene and writes `<role>.png` to
/// `$NIB_SHOTS_DIR`. Roles to shoot come from `$NIB_SHOTS` (comma separated); without it the test does nothing.
/// A role ending in `-zoom` pinches the page open first (a close-up for detail crops).
@MainActor
final class StoreShots: XCTestCase {
    struct Scene {
        var args: [String]
        /// Two-finger spread on the page, from and to this many points apart.
        var pinch: (from: Double, to: Double)? = nil
        /// Where the pinch is centred, as a share of the window.
        var pinchAt = CGPoint(x: 0.5, y: 0.5)
        var wait: Double = 0
        /// Accessibility ids tapped once the scene is up.
        var presses: [String] = []
        /// Text the shot waits for (up to two minutes) before it is taken, such as search results that need the
        /// handwriting read first.
        var until: String? = nil
        /// A library item (its title) tapped once the library is up: Documents and Markdown notes, which have no
        /// launch hook.
        var open: String? = nil
        /// Accessibility ids held (touch and hold) once the scene is up: the iPhone's New button.
        var holds: [String] = []
        /// An accessibility id the shot waits for (up to two minutes), such as a library search hit.
        var untilID: String? = nil
        var dark = false
        /// Puts the software keyboard away before the shot (the search field brings it up).
        var hideKeyboard = false
    }

    /// A new library folder per run (the seed wipes and rewrites it on every launch anyway).
    static let root = "store-shots-\(UUID().uuidString.prefix(8))"

    static func defaults(demo: String, dark: Bool = false) -> [String] {
        ["-NibStorageRoot", root, "-NibSeedLibrary", "store", "-NibStoreDemo", demo, "-NibAppearance", dark ? "dark" : "light",
         "-libraryViewMode", "grid", "-librarySort", "modified", "-AppleLocale", "en_US", "-AppleLanguages", "(en)",
         "-NibCoaches", "off", "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>"]
    }

    static let pen = "tap:tool.writing;key:pen"
    static let board = ["-NibOpenNotebook", "Science Fair", "-NibBoardPanel", "nozoom"]
    static let tabs = ["-NibOpenTabs", "Algebra,Sleep and Memory,Spanish,Science Fair"]

    static let scenes: [String: Scene] = [
        "library": Scene(args: [], wait: 2),
        "write": Scene(args: ["-NibOpenNotebook", "Biology", "-NibSceneSteps", pen]),
        "write-zoom": Scene(args: ["-NibOpenNotebook", "Biology", "-NibSceneSteps", pen], pinch: (160, 420),
                            pinchAt: CGPoint(x: 0.45, y: 0.6), wait: 2, presses: ["tool.writing"]),
        // The ball pen: its popover (one slider) fits the 11-inch screen; the fountain pen's scrolls and cuts its last row.
        "pens": Scene(args: ["-NibOpenNotebook", "Biology", "-NibSceneSteps", pen + ";wait:0.6;tap:tool.pen"], wait: 1.5,
                      presses: ["penType.ball"]),
        "pdf": Scene(args: ["-NibOpenNotebook", "Sleep and Memory", "-NibSceneSteps", "tap:tool.writing;key:highlighter"]),
        "pdf-zoom": Scene(args: ["-NibOpenNotebook", "Sleep and Memory", "-NibSceneSteps", "tap:tool.writing;key:highlighter"],
                          pinch: (160, 400), pinchAt: CGPoint(x: 0.6, y: 0.45), wait: 2,
                          presses: ["tool.writing"]),
        "search": Scene(args: ["-NibOpenNotebook", "Biology", "-NibSceneSteps",
                               pen + ";wait:4;tap:editor.search;wait:0.8;text:search.field=mitochondria"], wait: 1.5,
                        until: "matches found"),
        "whiteboard": Scene(args: board, wait: 1),
        "whiteboard-zoom": Scene(args: board, pinch: (160, 260), pinchAt: CGPoint(x: 0.5, y: 0.55), wait: 2),
        "study": Scene(args: ["-NibOpenNotebook", "Biology Terms"], wait: 4),
        "study-session": Scene(args: ["-NibOpenNotebook", "Biology Terms", "-NibStudyPanel", "study"], wait: 4),
        // Import: the New menu (Import from Files, Scan Document, Photo Library). The import summary is not shot.
        "import": Scene(args: [], wait: 1, presses: ["library.new"]),
        "tabs": Scene(args: tabs + ["-NibOpenNotebook", "Biology", "-NibSceneSteps", pen], wait: 1),
        // Later scenes, iPad and iPhone.
        "document": Scene(args: [], wait: 3, open: "Lisbon in May"),
        "markdown": Scene(args: [], wait: 3, open: "Cell Respiration"),
        "markdown-dark": Scene(args: [], wait: 3, open: "Cell Respiration", dark: true),
        "library-dark": Scene(args: [], wait: 2, dark: true),
        "find-handwriting": Scene(args: ["-NibScene", "library-search", "-NibSearchText", "mitochondria"], wait: 2,
                                  untilID: "search.hit.Biology.1.handwriting", hideKeyboard: true),
        "tags": Scene(args: [], wait: 2, presses: ["sidebar.tag.biology"]),
        "read": Scene(args: ["-NibOpenNotebook", "Biology"], wait: 2),
        "new": Scene(args: [], wait: 1.5, holds: ["library.new"]),
        // The iPhone's Search tab: the library's tags head it; a tag puts #tag in the field.
        "search-tab": Scene(args: [], wait: 2, presses: ["sidebar.search"], hideKeyboard: true),
        "tag-results": Scene(args: [], wait: 2, presses: ["sidebar.search", "search.tag.biology"], hideKeyboard: true),
    ]

    func testShootStoreScenes() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["NIB_SHOTS_DIR"], let list = env["NIB_SHOTS"] else { throw XCTSkip("no NIB_SHOTS") }
        let demo = try NibRepo.path("tools/store-shots/demo")
        XCUIDevice.shared.orientation = PhoneRun.orientation
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        for id in list.split(separator: ",").map(String.init) {
            guard let scene = Self.scenes[id] else { XCTFail("unknown scene \(id)"); continue }
            let app = XCUIApplication()
            app.launchArguments = PhoneRun.arguments(Self.defaults(demo: demo, dark: scene.dark) + scene.args)
            app.launch()
            // Seeding and the first open after an install take a while: wait for the library or an editor, then for the
            // scene's steps and the page's ink.
            let ready = NSPredicate { _, _ in
                app.descendants(matching: .any)["library.new"].exists || app.descendants(matching: .any)["editor.close"].exists
            }
            _ = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: ready, object: nil)], timeout: 120)
            Thread.sleep(forTimeInterval: 6)
            if let title = scene.open {
                let item = app.descendants(matching: .any)["notebook.\(title)"].firstMatch
                if PhoneRun.isPhone { PhoneRun.reveal(item, in: app) }
                if item.waitForExistence(timeout: 20) { item.tap() } else { XCTFail("\(id): no library item \(title)") }
                Thread.sleep(forTimeInterval: 5)
            }
            for target in scene.holds {
                app.descendants(matching: .any)[target].firstMatch.press(forDuration: 0.8)
                Thread.sleep(forTimeInterval: 1.2)
            }
            for target in scene.presses {
                app.descendants(matching: .any)[target].firstMatch.tap()
                Thread.sleep(forTimeInterval: 1.2)
            }
            if let p = scene.pinch {
                let w = app.windows.firstMatch.frame
                try pinch(at: CGPoint(x: w.minX + w.width * scene.pinchAt.x, y: w.minY + w.height * scene.pinchAt.y),
                          from: p.from, to: p.to, over: 0.6, window: w)
            }
            if let text = scene.until {
                let found = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
                if !found.waitForExistence(timeout: 120) { XCTFail("\(id): no \"\(text)\" after 120 s") }
            }
            if let target = scene.untilID {
                let found = app.descendants(matching: .any)[target].firstMatch
                if !found.waitForExistence(timeout: 120) { XCTFail("\(id): no \(target) after 120 s") }
            }
            if scene.hideKeyboard { hideKeyboard(app) }
            Thread.sleep(forTimeInterval: scene.wait)
            let shot = XCUIScreen.main.screenshot()
            if env["NIB_SHOTS_TREE"] != nil {
                try? Data(app.debugDescription.utf8).write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(id).tree.txt"))
            }
            try shot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(id).png"))
            app.terminate()
        }
    }

    /// The iPad keyboard's own Hide key; on the iPhone the keyboard's Search or Return key, which ends editing.
    private func hideKeyboard(_ app: XCUIApplication) {
        let kb = app.keyboards.firstMatch
        guard kb.waitForExistence(timeout: 3) else { return }
        for name in ["Hide keyboard", "search", "Search", "return", "Return", "done", "Done"] {
            let key = kb.buttons[name]
            if key.exists && key.isHittable { key.tap(); break }
        }
        Thread.sleep(forTimeInterval: 1.2)
    }

    /// Run once on a new iPad simulator before the shots: Settings > Multitasking & Gestures > Full Screen Apps, so the
    /// shots show no window corner and no app name in the status bar. Touches only the simulator it runs on.
    func testFullScreenAppsMode() throws {
        guard ProcessInfo.processInfo.environment["NIB_SHOTS_DIR"] != nil, !PhoneRun.isPhone else { throw XCTSkip("iPad shots only") }
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.launch()
        let row = settings.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Multitasking & Gestures")).firstMatch
        for _ in 0..<8 where !(row.exists && row.isHittable) {
            settings.tables.firstMatch.exists ? settings.tables.firstMatch.swipeUp() : settings.collectionViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(row.waitForExistence(timeout: 10), "no Multitasking & Gestures row")
        row.tap()
        Thread.sleep(forTimeInterval: 1.5)
        let full = settings.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Full Screen Apps")).firstMatch
        XCTAssertTrue(full.waitForExistence(timeout: 10), "no Full Screen Apps choice")
        full.tap()
        Thread.sleep(forTimeInterval: 2)
        let dir = ProcessInfo.processInfo.environment["NIB_SHOTS_DIR"]!
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("settings-mode.png"))
        try? Data(settings.debugDescription.utf8).write(to: URL(fileURLWithPath: dir).appendingPathComponent("settings-mode.tree.txt"))
        settings.terminate()
    }

    /// Two fingers on the diagonal around `c`, `from` to `to` points apart, over `d` seconds.
    private func pinch(at c: CGPoint, from: Double, to: Double, over d: Double, window: CGRect) throws {
        func path(_ s: Double) -> MultiTouch.Path {
            let k = 0.7071 / 2
            var steps: [MultiTouch.Step] = [.init(point: CGPoint(x: c.x + s * from * k, y: c.y + s * from * k), time: 0)]
            for i in 1...24 {
                let t = Double(i) / 24
                let r = (from + (to - from) * t) * k
                steps.append(.init(point: CGPoint(x: c.x + s * r, y: c.y + s * r), time: 0.05 + d * t))
            }
            return .init(steps: steps, liftAt: d + 0.3)
        }
        PathGesture.window = window
        try MultiTouch.perform([path(-1), path(1)])
    }
}
