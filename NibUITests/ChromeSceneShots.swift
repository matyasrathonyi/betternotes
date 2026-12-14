import XCTest

/// A screenshot pass for showcase scenes: launches Nib with a scene's arguments and writes a PNG per
/// scene to `$NIB_SHOTS_DIR` (pass `TEST_RUNNER_NIB_SHOTS_DIR=<dir>` to xcodebuild). Scenes to shoot
/// come from `$NIB_SHOTS` (comma separated ids); without it the test does nothing.
@MainActor
final class ChromeSceneShots: XCTestCase {
    /// Default scene arguments.
    static let defaults = ["-NibStorageRoot", "showcase", "-NibSeedLibrary", "showcase", "-NibAppearance", "dark",
                           "-libraryViewMode", "grid", "-librarySort", "modified", "-AppleLocale", "en_US",
                           "-AppleLanguages", "(en)",
                           // Default toolbar and tool position: other test runs leave their Settings behind.
                           "-editorPreferences", "<7b7d>"]
    static let tabs = ["-NibOpenTabs", "Math,Literature,History,Journal"]
    /// The design mockups' five tabs (Meeting Notes, Research Paper, the open notebook, Math, Cornell Notes).
    static let reskinTabs = ["-NibOpenTabs", "Meeting Notes,Research Paper,Math,Cornell Notes"]

    /// id: (launch arguments, accessibility ids to tap after the scene settled, extra wait).
    static let scenes: [String: (args: [String], presses: [String], wait: Double)] = [
        "editor-page": (["-NibOpenNotebook", "Biology", "-NibSceneSteps", "tap:tool.writing;key:pen"], [], 0),
        "editor-tabs": (tabs + ["-NibOpenNotebook", "Biology", "-NibSceneSteps", "tap:tool.writing;key:pen"], [], 0),
        "editor-tab-menu": (tabs + ["-NibOpenNotebook", "Biology", "-NibSceneSteps",
                                    "tap:tool.writing;key:pen;wait:0.6;tap:editor.tabMenu"], [], 0),
        "editor-eraser-selected": (tabs + ["-NibOpenNotebook", "Biology", "-NibSceneSteps", "tap:tool.eraser"], [], 0),
        "editor-pencil-selected": (tabs + ["-NibOpenNotebook", "Biology", "-NibSceneSteps", "tap:tool.writing;key:pencil"], [], 0),
        "editor-highlighter-selected": (tabs + ["-NibOpenNotebook", "Biology", "-NibSceneSteps",
                                                "tap:tool.writing;key:highlighter"], [], 0),
        "editor-scroll-page-number": (["-NibPageNumberHold", "-NibOpenNotebook", "Biology", "-NibSceneSteps",
                                       "tap:tool.writing;key:pen;wait:0.5;key:nextPage"], [], 0),
        "editor-thickness-popover": (["-NibOpenNotebook", "Biology", "-NibSceneSteps",
                                      "tap:tool.writing;key:pen;wait:0.6;tap:options.width.*"], [], 0),
        "editor-eraser-filter": (["-NibOpenNotebook", "Biology", "-NibSceneSteps",
                                  "tap:tool.eraser;wait:0.6;tap:options.eraserOptions"], [], 0),
        "editor-pen-settings-fit": (["-NibOpenNotebook", "Biology", "-NibSceneSteps",
                                     "tap:tool.writing;key:pen;wait:0.6;tap:tool.pen;wait:0.8;tap:pen.settings"], [], 0),
        "editor-pen-gestures": (["-NibOpenNotebook", "Biology", "-NibSceneSteps",
                                 "tap:tool.writing;key:pen;wait:0.6;tap:tool.pen;wait:0.8;tap:pen.settings;wait:0.8;tap:pen.gestures"], [], 0),
        "editor-draw-shape-options": (["-NibOpenNotebook", "Biology", "-NibSceneSteps",
                                       "tap:tool.writing;key:drawShape;wait:0.6;tap:tool.drawShape"], [], 0),
        "editor-tape-options": (["-NibOpenNotebook", "Biology", "-NibSceneSteps",
                                 "tap:tool.writing;key:tape;wait:0.6;tap:tool.tape"], [], 0),
        "editor-eraser-type": (["-NibOpenNotebook", "Biology", "-NibSceneSteps",
                                "tap:tool.eraser;wait:0.6;tap:options.eraserMode"], [], 0),
        "editor-eraser-options": (["-NibOpenNotebook", "Biology", "-NibSceneSteps",
                                   "tap:tool.eraser;wait:0.6;tap:options.eraserOptions"], [], 0),
        "editor-pen-subbar-hidden": (["-NibOpenNotebook", "Biology", "-NibSceneSteps", "tap:tool.writing;key:pen"],
                                     ["tool.writing"], 0),
        "editor-eraser-subbar-hidden": (["-NibOpenNotebook", "Biology", "-NibSceneSteps", "tap:tool.eraser"],
                                        ["tool.eraser"], 0),
        "editor-pen-subbar-shown-again": (["-NibOpenNotebook", "Biology", "-NibSceneSteps", "tap:tool.writing;key:pen"],
                                          ["tool.writing", "tool.writing"], 0),
        "editor-color-popover-w5": (["-NibOpenNotebook", "Biology", "-NibSceneSteps",
                                     "tap:tool.writing;key:pen;wait:0.6;tap:options.color.*"], [], 0),
        "editor-highlighter-w5": (["-NibOpenNotebook", "Biology", "-NibSceneSteps", "tap:tool.writing;key:highlighter"], [], 0),
        "editor-eraser-selected-w5": (["-NibOpenNotebook", "Biology", "-NibSceneSteps", "tap:tool.eraser"], [], 0),
        // The highlighter and pencil on Nib Ink.
        "p2-highlighter-options": (p2 + ["-NibSceneSteps", "tap:tool.writing;key:highlighter;wait:0.6;tap:tool.highlighter"], [], 0),
        "p2-pencil-options": (p2 + ["-NibSceneSteps", "tap:tool.writing;key:pencil;wait:0.6;tap:tool.pencil"], [], 0),
        "p2-highlighter-thickness": (p2 + ["-NibSceneSteps", "tap:tool.writing;key:highlighter;wait:0.6;tap:options.width.*"], [], 0),
        "p2-pencil-thickness": (p2 + ["-NibSceneSteps", "tap:tool.writing;key:pencil;wait:0.6;tap:options.width.*"], [], 0),
        // Lasso lift: a Nib Ink highlight drawn in the empty band at page y 371, lassoed alone and held mid-drag over
        // the text row at y 331; the reference draws the same highlight straight onto that row.
        "p2-lift-highlight": (p2 + ["-NibSceneSteps", "tap:tool.writing;key:highlighter;wait:0.6;inkline:75,371,300,371;wait:0.8;"
                                    + "tap:tool.lasso;wait:0.5;lasso:60,359,260,24;wait:0.8;dragheld:150,371,150,331;wait:0.8"], [], 4),
        "p2-dark-highlight": (p2 + ["-NibSceneSteps", "paper:black;wait:0.8;tap:tool.writing;key:highlighter;wait:0.6;inkline:75,331,300,331;wait:0.8;inkline:75,371,300,371;wait:0.8"], [], 2),
        "p2-dark-after": (p2 + ["-NibSceneSteps", "tap:tool.writing;key:highlighter;wait:0.6;inkline:75,331,300,331;wait:0.8;inkline:75,371,300,371;wait:0.8;paper:black;wait:1.5"], [], 2),
        "p2-white-control": (p2 + ["-NibSceneSteps", "tap:tool.writing;key:highlighter;wait:0.6;inkline:75,331,300,331;wait:0.8;inkline:75,371,300,371;wait:0.8"], [], 2),
        "p2-dark-only": (p2 + ["-NibSceneSteps", "wait:1;paper:black;wait:2"], [], 2),
        "p2-dark-ball": (p2 + ["-NibSceneSteps", "tap:tool.writing;key:pen;wait:0.6;inkline:75,371,300,371;wait:0.8;paper:black;wait:2"], [], 2),
        "p2-dark-hl-late": (p2 + ["-NibSceneSteps", "tap:tool.writing;key:highlighter;wait:0.6;inkline:75,371,300,371;wait:3;paper:black;wait:4"], [], 6),
        // Defaults v5: saved Nib Ink highlights, multiplied (the overlay scenes went with the engine tool set).
        "v5-dark-multiply": (p2 + ["-NibSceneSteps", "paper:black;wait:0.8;tap:tool.writing;key:highlighter;wait:0.6;inkline:75,331,300,331;wait:0.5;inkline:75,371,300,371;wait:2"], [], 3),
        // Highlighter multiply backdrop gate: the layer next to the paper, and the old place.
        "hl-gate-dark": (p2 + ["-NibSceneSteps", "paper:black;wait:0.8;tap:tool.writing;key:highlighter;wait:0.6;inkline:75,331,300,331;wait:0.5;inkline:75,371,300,371;wait:2"], [], 3),
        "hl-gate-dark-old": (p2 + ["-hlHost", "surface", "-NibSceneSteps", "paper:black;wait:0.8;tap:tool.writing;key:highlighter;wait:0.6;inkline:75,331,300,331;wait:0.5;inkline:75,371,300,371;wait:2"], [], 3),
        "hl-gate-yellow": (p2 + ["-NibSceneSteps", "paper:yellow;wait:0.8;tap:tool.writing;key:highlighter;wait:0.6;inkline:75,331,300,331;wait:0.5;inkline:75,371,300,371;wait:2"], [], 3),
        "hl-gate-yellow-old": (p2 + ["-hlHost", "surface", "-NibSceneSteps", "paper:yellow;wait:0.8;tap:tool.writing;key:highlighter;wait:0.6;inkline:75,331,300,331;wait:0.5;inkline:75,371,300,371;wait:2"], [], 3),
        "p2-lift-reference": (p2 + ["-NibSceneSteps", "tap:tool.writing;key:highlighter;wait:0.6;inkline:75,331,300,331;wait:0.8;"
                                    + "tap:tool.lasso;wait:0.5"], [], 0),
        // System glass bar, violet accent.
        // Any scene id may end in @light, @dark or @opaque (light or dark appearance; @opaque also forces the bar's
        // Reduce Transparency fallback with -NibOpaqueBar), e.g. reskin-editor@light.
        "reskin-editor": (reskinTabs + ["-NibOpenNotebook", "Biology", "-NibSceneSteps", "tap:tool.writing;key:pen"], [], 0),
        "reskin-pen-popover": (reskinTabs + ["-NibOpenNotebook", "Biology", "-NibSceneSteps",
                                             "tap:tool.writing;key:pen;wait:0.6;tap:tool.pen"], [], 1),
        "reskin-library": ([], [], 0),
        "reskin-scrolled-dark-page": (reskinTabs + ["-NibOpenNotebook", "Journal", "-NibSceneSteps",
                                                    "tap:tool.writing;key:pen;wait:0.5;key:nextPage"], [], 1),
        "reskin-scrolled-pdf": (reskinTabs + ["-NibOpenNotebook", "Research Paper", "-NibSceneSteps",
                                              "tap:tool.writing;key:pen;wait:0.5;key:nextPage"], [], 1),
    ]
    static let p2 = ["-NibOpenNotebook", "Biology"]

    func testShootScenes() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["NIB_SHOTS_DIR"], let list = env["NIB_SHOTS"] else { throw XCTSkip("no NIB_SHOTS") }
        XCUIDevice.shared.orientation = .landscapeLeft
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        for id in list.split(separator: ",").map(String.init) {
            let parts = id.split(separator: "@", maxSplits: 1).map(String.init)
            guard let scene = Self.scenes[parts[0]] else { XCTFail("unknown scene \(id)"); continue }
            let app = XCUIApplication()
            var base = Self.defaults
            if parts.count == 2, let i = base.firstIndex(of: "-NibAppearance") {
                base[i + 1] = parts[1] == "light" ? "light" : "dark"
                if parts[1] == "opaque" { base += ["-NibOpaqueBar", "YES"] }
            }
            app.launchArguments = base + scene.args
            app.launch()
            Thread.sleep(forTimeInterval: 7 + scene.wait)
            for target in scene.presses {
                app.descendants(matching: .any)[target].firstMatch.tap()
                Thread.sleep(forTimeInterval: 1.2)
            }
            let shot = XCUIScreen.main.screenshot()
            try shot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(id).png"))
            // The element tree with frames (points), for measurement tables.
            try Data(app.debugDescription.utf8).write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(id).txt"))
            let a = XCTAttachment(screenshot: shot)
            a.name = id
            a.lifetime = .keepAlways
            add(a)
            app.terminate()
        }
    }

    /// Opens and closes the showcase library's Biology notebook four times with `-NibPerfLog`,
    /// so the `[NibPerf] open.*` lines (OpenTiming) can be read from the simulator log afterwards.
    /// Runs only with `NIB_OPEN_TIMING=1` (pass `TEST_RUNNER_NIB_OPEN_TIMING=1` to xcodebuild).
    func testOpenTiming() throws {
        guard ProcessInfo.processInfo.environment["NIB_OPEN_TIMING"] == "1" else { throw XCTSkip("no NIB_OPEN_TIMING") }
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchArguments = Self.defaults + ["-NibPerfLog", "-NibOpenProbe", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryS"]
        app.launch()
        let card = app.descendants(matching: .any).matching(identifier: "notebook.Biology").firstMatch
        let home = app.descendants(matching: .any).matching(identifier: "editor.close").firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20))
        Thread.sleep(forTimeInterval: 3)
        for _ in 0..<(ProcessInfo.processInfo.environment["NIB_OPEN_RUNS"].flatMap(Int.init) ?? 4) {
            card.tap()
            XCTAssertTrue(home.waitForExistence(timeout: 10))
            Thread.sleep(forTimeInterval: 3)
            home.tap()
            XCTAssertTrue(card.waitForExistence(timeout: 10))
            Thread.sleep(forTimeInterval: 3)
        }
        app.terminate()
    }

    /// The pen popover closed by a tap outside it, then Pen Settings and Pen Gestures pushed,
    /// with `-NibOpenProbe` (frame changes per frame in the log, frames in the app's tmp folder).
    /// `NIB_ANIMATED_DISMISS=1` measures the old UIKit fade. Runs only with `NIB_POPOVER_TIMING=1`.
    func testPopoverTiming() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["NIB_POPOVER_TIMING"] == "1" else { throw XCTSkip("no NIB_POPOVER_TIMING") }
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchArguments = Self.defaults + ["-NibPerfLog", "-NibOpenProbe", "-NibOpenProbeFrames",
                                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryS",
                                               "-NibOpenNotebook", "Biology", "-NibSceneSteps", "tap:tool.writing;key:pen"]
        if env["NIB_ANIMATED_DISMISS"] == "1" { app.launchArguments.append("-NibAnimatedDismiss") }
        app.launch()
        let pen = app.descendants(matching: .any).matching(identifier: "tool.pen").firstMatch
        XCTAssertTrue(pen.waitForExistence(timeout: 20))
        Thread.sleep(forTimeInterval: 4)
        let dir = env["NIB_SHOTS_DIR"]
        func shot(_ name: String) {
            guard let dir else { return }
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
        for i in 0..<3 {
            pen.tap()
            Thread.sleep(forTimeInterval: 2)
            shot("popover-open-\(i)")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.85)).tap()
            Thread.sleep(forTimeInterval: 2)
            shot("popover-closed-\(i)")
        }
        pen.tap()
        Thread.sleep(forTimeInterval: 2)
        let settings = app.descendants(matching: .any).matching(identifier: "pen.settings").firstMatch
        if settings.waitForExistence(timeout: 3) { settings.tap() }
        Thread.sleep(forTimeInterval: 2.5)
        shot("pen-settings-pushed")
        app.terminate()
    }
}
