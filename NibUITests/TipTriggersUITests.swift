import XCTest

/// Onboarding tips: tips shown by their real trigger and every tip forced with `-NibTip <id>`.
/// Each check: the card shows ("Got it" is `tip.gotIt`), it is not at the bottom of the window, it does not cover the
/// control it hangs from, and it is inside the window. Pictures go to `NIB_SHOT_DIR` when set (`tips/<name>.png`).
@MainActor
final class TipTriggersUITests: XCTestCase {
    private var app: XCUIApplication!

    static let base = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL", "-AppleLocale", "en_US",
                       "-AppleLanguages", "(en)", "-NibCoaches", "off"]
    static let showcase = ["-NibStorageRoot", "showcase", "-NibSeedLibrary", "showcase", "-libraryViewMode", "grid",
                          "-librarySort", "modified", "-editorPreferences", "<7b7d>"]

    override func setUp() async throws { continueAfterFailure = true }

    override func tearDown() async throws {
        app?.terminate()
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    // MARK: Real trigger

    /// Tip 6: a second notebook opens while one is open; the tip hangs from the new tab. Light and dark, landscape
    /// and portrait.
    func testTabsTipFromASecondNotebook() {
        let variants: [(String, UIDeviceOrientation, String)] = [
            ("land-light", .landscapeLeft, "light"), ("land-dark", .landscapeLeft, "dark"),
            ("port-light", .portrait, "light"), ("port-dark", .portrait, "dark"),
        ]
        for (name, orientation, appearance) in variants {
            XCUIDevice.shared.orientation = orientation
            app = XCUIApplication()
            app.launchArguments = Self.base + Self.showcase
                + ["-NibAppearance", appearance, "-NibOpenNotebook", "Biology", "-NibTips", "on,reset,all"]
            app.launch()
            let home = app.element("editor.close")
            XCTAssertTrue(home.waitForExistence(timeout: 40), "\(name): no editor")
            settle(1)
            // No tip at launch or at the first notebook.
            XCTAssertFalse(app.element("tip.gotIt").exists, "\(name): a tip showed without its moment")
            home.tap()
            let math = app.element("notebook.Math")
            XCTAssertTrue(math.waitForExistence(timeout: 15), "\(name): no Math in the library")
            // The library slides in first: tap once it is at rest, and again if the first tap landed during the slide.
            settle(1.5)
            let second = app.element("editor.tab.1")
            for _ in 0..<2 where !second.exists {
                if math.exists, math.isHittable { math.tap() }
                _ = second.waitForExistence(timeout: 12)
            }
            XCTAssertTrue(second.exists, "\(name): no second tab")
            check(tip: "tabs", anchor: "editor.tabMenu", name: "tabs-real-\(name)")
            app.terminate()
        }
    }

    /// Tip 8 counts Settings > Index PDF and Handwritten Notes as "handwriting read". That holds only if search
    /// finds a word on a page nobody searched before, without the test hooks' `ocr` read first, within the time a
    /// person waits (10 s).
    func testSearchFindsAWordOnAFreshPage() throws {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibTestHooks", "-NibAnyInput", "-NibCoaches", "off", "-NibNoPalmFilter",
                                "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>"]
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 20))
        app.element("library.new").tap()
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let name = app.element("newNotebook.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Fresh")
        app.element("newNotebook.template.blank").tap()
        XCTAssertTrue(app.setSwitch("newNotebook.coverToggle", on: false))
        app.element("newNotebook.create").tap()
        let canvas = app.element("canvas.0")
        XCTAssertTrue(canvas.waitForExistence(timeout: 20))
        PathGesture.window = app.windows.firstMatch.frame
        settle(1)
        app.typeKey("p", modifierFlags: [])
        settle(0.5)
        let f = canvas.frame.intersection(app.windows.firstMatch.frame)
        let word = InkReadersUITests.word("FILE", origin: (0.15, 0.3), height: 0.16, width: 0.07, gap: 0.035)
        for stroke in word {
            try PathGesture.draw(stroke.map { CGPoint(x: f.minX + f.width * $0.0, y: f.minY + f.height * $0.1) },
                                 duration: 0.5)
            settle(0.3)
        }
        settle(1)
        app.element("editor.search").tap()
        let field = app.element("search.field")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("file")
        let start = Date()
        let found = app.element("search.result.1").waitForExistence(timeout: 10)
        print("[tips] fresh-page search found=\(found) after \(String(format: "%.1f", Date().timeIntervalSince(start))) s")
        shot("search-fresh-page")
        XCTAssertTrue(found, "search did not find a word on a page never read before within 10 s")
    }

    /// L8, the first writing pause: a fresh library on the import path (so the shape-hold tip
    /// is skipped), five handwriting-like strokes, a rest of three seconds, and the record tip (the simulator has no
    /// Apple Pencil Pro) hangs from the microphone button.
    func testFirstWritingPauseShowsTheRecordTip() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibTestHooks", "-NibAnyInput", "-NibCoaches", "off", "-NibNoPalmFilter",
                                "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>", "-NibAppearance", "light",
                                "-NibTips", "on,reset", "-nib.onboarding.path", "goodnotes"]
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 20))
        app.element("library.new").tap()
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        XCTAssertTrue(app.element("newNotebook.name").waitForExistence(timeout: 5))
        app.element("newNotebook.template.blank").tap()
        XCTAssertTrue(app.setSwitch("newNotebook.coverToggle", on: false))
        app.element("newNotebook.create").tap()
        let canvas = app.element("canvas.0")
        XCTAssertTrue(canvas.waitForExistence(timeout: 20))
        PathGesture.window = app.windows.firstMatch.frame
        settle(1)
        app.typeKey("p", modifierFlags: [])
        settle(0.5)
        let f = canvas.frame.intersection(app.windows.firstMatch.frame)
        // A short wavy word per stroke (like cursive "mmm"), each on its own line: handwriting, not a shape attempt.
        func line(_ i: Int) -> [CGPoint] {
            let y: CGFloat = f.minY + f.height * (0.3 + 0.06 * CGFloat(i))
            let x0: CGFloat = f.minX + f.width * (0.2 + 0.03 * CGFloat(i % 2))
            let width: CGFloat = f.width * 0.12
            return (0...36).map { (k: Int) -> CGPoint in
                let t = CGFloat(k) / 36
                let x: CGFloat = x0 + width * t + 3 * sin(t * 19)
                let up: CGFloat = 14 * abs(sin(t * .pi * 3.5))
                return CGPoint(x: x, y: y - up)
            }
        }
        for i in 0..<4 {
            try PathGesture.draw(line(i), duration: 0.4)
            settle(0.3)
        }
        // Four strokes and a long rest: nothing.
        settle(4)
        XCTAssertFalse(app.element("tip.gotIt").exists, "a tip showed after four strokes")
        try PathGesture.draw(line(4), duration: 0.4)
        check(tip: "record", anchor: "tool.record", name: "first-pause-record")
        XCTAssertEqual(app.element("tip.record").value as? String, "anchor", "the record tip did not hang from its button")
    }

    /// A one-moment tip whose control is in the overflow (narrow window): the text coach still shows, at the top
    /// centre under the bars, when the Text tool is picked (here by its key).
    func testTextCoachAtTopCentreInANarrowWindow() {
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication()
        app.launchArguments = Self.base.filter { $0 != "-NibCoaches" && $0 != "off" } + Self.showcase
            + ["-NibCoaches", "on", "-NibAppearance", "light", "-NibOpenNotebook", "Biology", "-NibNarrowWindow", "320",
               "-NibSceneSteps", "wait:1.5;key:text;wait:0.8"]
        app.launch()
        XCTAssertTrue(app.element("editor.close").waitForExistence(timeout: 40), "no editor")
        check(tip: "textTool", anchor: nil, name: "text-coach-narrow")
        let card = app.element("text.coach")
        XCTAssertEqual(card.value as? String, "top", "the text coach did not fall back to the top centre")
        let window = app.windows.firstMatch.frame
        XCTAssertEqual(card.frame.midX, window.midX, accuracy: 2, "not centred")
    }

    /// The first illustrated tip after launch draws in with the card: the time from the card appearing to the first
    /// drawn stroke (the draw-in's meter, DEBUG value of `tip.drawing`), Reduce Motion off.
    func testFirstIllustratedTipDrawsInWithTheCard() {
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication()
        app.launchArguments = Self.base + Self.showcase
            + ["-NibAppearance", "dark", "-NibOpenNotebook", "Biology", "-NibTip", "searchInk", "-NibReduceMotion", "off"]
        app.launch()
        XCTAssertTrue(app.element("tip.gotIt").waitForExistence(timeout: 60), "no tip")
        settle(0.8)
        shot("first-tip-0.8s")
        settle(5)
        let value = (app.element("tip.gotIt").value as? String) ?? ""
        print("[tips] first-tip drawing timing: \(value)")
        guard let r = value.range(of: "first ink "), let ms = Double(value[r.upperBound...].prefix { "0123456789.".contains($0) })
        else { return XCTFail("no draw-in meter: \(value)") }
        XCTAssertLessThan(ms, 300, "the first stroke came \(ms) ms after the card")
        XCTAssertFalse(value.contains("over 0 draws"), "the draw-in drew nothing: \(value)")
    }

    /// Reduce Motion: the still drawing is in the card's first frame (drawn on the main thread at the first layout).
    func testReduceMotionStillInTheFirstFrame() {
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication()
        app.launchArguments = Self.base + Self.showcase
            + ["-NibAppearance", "light", "-NibOpenNotebook", "Biology", "-NibTip", "searchInk", "-NibReduceMotion", "on"]
        app.launch()
        XCTAssertTrue(app.element("tip.gotIt").waitForExistence(timeout: 60), "no tip")
        shot("reduce-motion-first")
        let value = (app.element("tip.gotIt").value as? String) ?? ""
        print("[tips] reduce-motion still: \(value)")
        XCTAssertTrue(value.contains("still drawn"), "no still in the first layout: \(value)")
    }

    // MARK: Forced

    /// Every tip forced at its anchor in four layouts (the contact sheet's shots): landscape light, portrait dark, the
    /// narrowest Split View width and the largest text. Each line of `[tips]` output says whether the card hung from
    /// its control or fell back to the top centre; a fallback while the control is on screen fails.
    func testForcedTipsLandscapeLight() { forcedTips(only: "land-light") }
    func testForcedTipsPortraitDark() { forcedTips(only: "port-dark") }
    func testForcedTipsNarrow() { forcedTips(only: "narrow-light") }
    func testForcedTipsLargestText() { forcedTips(only: "axxxl-light") }

    private func forcedTips(only: String) {
        let anchors: [String: String?] = [
            "pencilSqueeze": "tool.writing", "pencilDoubleTap": "tool.writing", "shapeHold": "tool.writing",
            "lasso": "tool.lasso", "studyCard": "tool.lasso", "zoomWindow": "tool.accessories",
            "tabs": "editor.tabMenu", "pullToAdd": nil, "searchInk": "editor.search", "record": "tool.record",
            "tape": "tool.tape", "convertText": "tool.lasso", "presentLaser": "tool.laser",
            "textTool": "tool.text", "drawShape": "tool.drawShape", "pinCoach": "tool.text", "highlightCoach": "tool.text",
        ]
        let largest = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        let variants: [(String, UIDeviceOrientation, String, [String])] = [
            ("land-light", .landscapeLeft, "light", []), ("port-dark", .portrait, "dark", []),
            ("narrow-light", .landscapeLeft, "light", ["-NibNarrowWindow", "320"]),
            ("axxxl-light", .landscapeLeft, "light", largest),
        ]
        for (variant, orientation, appearance, extra) in variants where variant == only {
            XCUIDevice.shared.orientation = orientation
            for (tip, anchor) in anchors.sorted(by: { $0.key < $1.key }) {
                app = XCUIApplication()
                var args = Self.base + Self.showcase
                    + ["-NibAppearance", appearance, "-NibOpenNotebook", "Biology", "-NibTip", tip] + extra
                if tip == "presentLaser" { args += ["-NibSimulateMirroring"] }
                // Tape and Draw Shape hang from their writing sub-tool: the pen is the tool from launch.
                if tip == "tape" || tip == "drawShape" { args += ["-editorToolState", "<7b7d>"] }
                app.launchArguments = args
                app.launch()
                XCTAssertTrue(app.element("editor.close").waitForExistence(timeout: 40), "\(tip) \(variant): no editor")
                check(tip: tip, anchor: anchor, name: "forced-\(tip)-\(variant)")
                app.terminate()
            }
        }
    }

    // MARK: Checks

    /// The tips that moved into the system keep today's card ids (AppTips.cardID).
    static let cardIDs = ["textTool": "text.coach", "pinCoach": "coach.pin", "highlightCoach": "coach.highlight",
                          "tape": "editor.hint.tape", "drawShape": "editor.hint.drawShape"]

    private func check(tip: String, anchor: String?, name: String) {
        let gotIt = app.element("tip.gotIt")
        // A loaded simulator can take a while after the editor shows (the forced tip retries while the bars settle).
        guard gotIt.waitForExistence(timeout: 20) else {
            XCTFail("\(name): no tip")
            shot(name)
            return
        }
        settle(0.8) // the card's entrance; the drawing is drawing in
        shot(name)
        let card = app.element(Self.cardIDs[tip] ?? "tip.\(tip)")
        let window = app.windows.firstMatch.frame
        guard card.exists else {
            XCTFail("\(name): no card tip.\(tip)")
            return
        }
        let f = card.frame
        XCTAssertTrue(window.insetBy(dx: -1, dy: -1).contains(f), "\(name): card \(f) outside the window \(window)")
        // Never at the bottom where the hand rests: the card's top is in the upper half.
        XCTAssertLessThan(f.minY, window.midY, "\(name): card at the bottom \(f)")
        let hang = (card.value as? String) ?? "?"
        var anchorShown = false
        if let anchor {
            let a = app.element(anchor)
            anchorShown = a.exists && a.frame.width > 1 && window.contains(a.frame) && a.isHittable
            if a.exists, a.frame.width > 1 {
                XCTAssertFalse(f.insetBy(dx: 2, dy: 2).intersects(a.frame), "\(name): card \(f) covers \(anchor) \(a.frame)")
            }
            XCTAssertFalse(hang == "top" && anchorShown, "\(name): fell back to the top centre while \(anchor) is on screen")
        }
        print("[tips] \(name) hang=\(hang) control=\(anchor ?? "none") controlShown=\(anchorShown) card=\(fmt(f)) window=\(fmt(window))")
    }

    private func settle(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }

    private func fmt(_ r: CGRect) -> String { String(format: "%.0f,%.0f %.0fx%.0f", r.minX, r.minY, r.width, r.height) }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] else { return }
        let folder = URL(filePath: dir, directoryHint: .isDirectory).appending(path: "tips", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: folder.appending(path: "\(name).png"))
    }
}
