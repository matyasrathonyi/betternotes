import XCTest

/// Onboarding: the three intro pages, the start page and their branches. Screenshots
/// go to `$NIB_SHOT_DIR` when it is set (`TEST_RUNNER_NIB_SHOT_DIR`).
@MainActor
final class OnboardingIntroUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        app?.terminate()
        XCUIDevice.shared.orientation = .portrait
    }

    private func launch(_ args: [String]) {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibCoaches", "off"] + args
        app.launch()
    }

    private func title(is text: String) {
        let title = app.element("onboarding.title")
        let match = NSPredicate(format: "label == %@", text)
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: match, evaluatedWith: title)], timeout: 10), .completed,
                       "title \(title.label), wanted \(text)")
    }

    /// intro1 > Continue > intro2 > Skip intro > start > Go to my library: the library, and the cover is gone.
    func testIntroSkipToLibrary() {
        XCUIDevice.shared.orientation = .landscapeLeft
        launch(["-NibOnboarding", "on"])
        XCTAssertTrue(appear("onboarding.screen.intro1"))
        title(is: "Write like on paper")
        XCTAssertTrue(app.element("intro.import").exists)
        app.element("intro.continue").tap()
        XCTAssertTrue(appear("onboarding.screen.intro2"))
        title(is: "Notes, PDFs, boards and cards")
        app.element("intro.skip").tap()
        XCTAssertTrue(appear("onboarding.screen.start"))
        title(is: "Your first page is ready")
        XCTAssertFalse(app.element("intro.import").exists, "the capsule is on pages 1 to 3 only")
        app.element("welcome.notNow").tap()
        XCTAssertTrue(app.element("onboarding.buttons").waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 5))
    }

    /// A sideways swipe turns the page like Continue, and back the other way.
    func testSwipeTurnsPages() {
        XCUIDevice.shared.orientation = .landscapeLeft
        launch(["-NibOnboardingStage", "intro1"])
        XCTAssertTrue(appear("onboarding.screen.intro1"))
        app.element("onboarding.title").swipeLeft()
        XCTAssertTrue(appear("onboarding.screen.intro2"))
        app.element("onboarding.title").swipeLeft()
        XCTAssertTrue(appear("onboarding.screen.intro3"))
        app.element("onboarding.title").swipeRight()
        XCTAssertTrue(appear("onboarding.screen.intro2"))
    }

    /// intro1 > the capsule > the guide > the back chevron > intro1.
    func testCapsuleToGuideAndBack() {
        XCUIDevice.shared.orientation = .landscapeLeft
        launch(["-NibOnboardingStage", "intro1"])
        XCTAssertTrue(appear("onboarding.screen.intro1"))
        app.element("intro.import").tap()
        XCTAssertTrue(appear("onboarding.screen.guide"))
        XCTAssertTrue(app.element("guide.notNow").exists)
        app.element("guide.back").tap()
        XCTAssertTrue(appear("onboarding.screen.intro1"))
        title(is: "Write like on paper")
    }

    /// start > New notebook: the cover goes and a notebook opens in the editor, made as the
    /// library's New > Notebook makes it, not a Quick Note. The remembered New Notebook choices are seeded to Dotted,
    /// White, A5 (a Quick Note is Squared, Yellow, Nib Standard), so the `doc?` hook tells the two apart by paper and
    /// size as well as by folder: the notebook sits at the library's top level, not in Quick Notes.
    func testNewNotebookOpensTheEditor() {
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication.freshLibrary()
        let args = app.launchArguments
        let root = args.firstIndex(of: "-NibStorageRoot").map { args[$0 + 1] } ?? ""
        let remembered = #"{"coverOn":true,"coverDesign":"junction","coverVariant":"metro","paper":"dotted","#
            + #""paperColor":"white","size":{"w":419.53,"h":595.28}}"#
        let hex = Data(remembered.utf8).map { String(format: "%02x", $0) }.joined()
        app.launchArguments += ["-NibCoaches", "off", "-NibTestHooks", "-NibOnboardingStage", "start",
                                "-newNotebookDefaults-" + root.replacingOccurrences(of: "/", with: "_"), "<\(hex)>"]
        app.launch()
        XCTAssertTrue(appear("onboarding.screen.start"))
        app.element("start.newNotebook").tap()
        XCTAssertTrue(app.element("onboarding.buttons").waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.element("editor.close").waitForExistence(timeout: 20), "no editor:\n\(app.debugDescription)")
        XCTAssertTrue(app.element("debug.cmd").waitForExistence(timeout: 10), "no test hooks")
        let doc = command("doc?")
        XCTAssertTrue(doc.hasPrefix("folder=;"), "not at the library's top level: \(doc)")
        XCTAssertFalse(doc.contains("Quick Notes"), "a Quick Note: \(doc)")
        XCTAssertTrue(doc.contains("paper=dotted,white;"), "not the remembered paper: \(doc)")
        XCTAssertTrue(doc.contains("size=420x595"), "not the remembered size: \(doc)")
        XCTAssertTrue(doc.contains("cover=1"), "no remembered cover: \(doc)")
        shot("new-notebook-editor")
    }

    /// A `debug.cmd` command of the editor's test hooks and its answer.
    private func command(_ text: String) -> String {
        let field = app.element("debug.cmd")
        let answer = app.element("debug.answer")
        let before = (answer.value as? String) ?? ""
        field.tap()
        field.typeText(text + "\n")
        let end = Date().addingTimeInterval(5)
        while ((answer.value as? String) ?? "") == before, Date() < end { settle(0.1) }
        return (answer.value as? String) ?? ""
    }

    /// The button block has one frame on pages 1 to 4 in each layout (wide, narrow, a 320 pt window), and the capsule
    /// overlaps nothing, the largest text included. At the largest text the block scrolls after the text when pinned
    /// buttons would leave the text too little room (`OnboardingLayout.buttonsScroll`), so its place follows the text
    /// there and only the capsule is checked.
    func testButtonBlockIsTheSameOnEveryPage() {
        let largest = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        let layouts: [(String, UIDeviceOrientation, [String])] = [
            ("wide", .landscapeLeft, []), ("narrow", .portrait, []),
            ("window320", .landscapeLeft, ["-NibNarrowWindow", "320"]), ("largest", .landscapeLeft, largest),
            ("largest-port", .portrait, largest),
        ]
        for (tag, orientation, args) in layouts {
            XCUIDevice.shared.orientation = orientation
            launch(["-NibOnboardingStage", "intro1"] + args)
            XCTAssertTrue(appear("onboarding.screen.intro1"))
            settle(0.5)
            // The main button's slot is filled on every page: its frame is the block's position.
            let main = app.element("intro.continue").frame
            let window = app.windows.firstMatch.frame
            // One drawing slot and one title place on every page (the drawings differ in shape; each fits its slot).
            let slot = visualFrame()
            let titleOrigin = app.element("onboarding.title").frame.origin
            let dots = app.element("intro.dots").frame
            for (page, next) in [("intro1", "intro2"), ("intro2", "intro3"), ("intro3", "start")] {
                XCTAssertTrue(appear("onboarding.screen.\(page)"))
                settle(0.4)
                if !tag.hasPrefix("largest") {
                    XCTAssertEqual(app.element("intro.continue").frame, main, "\(tag): the block moved on \(page)")
                }
                XCTAssertEqual(visualFrame(), slot, "\(tag): the drawing's slot moved on \(page)")
                XCTAssertEqual(app.element("onboarding.title").frame.origin, titleOrigin, "\(tag): the title moved on \(page)")
                XCTAssertEqual(app.element("intro.dots").frame, dots, "\(tag): the dots moved on \(page)")
                checkCapsule(tag: "\(tag) \(page)", window: window)
                if tag == "largest-port" {
                    // One scroll for the whole column: the title and the message's first line are on screen, unclipped.
                    for id in ["onboarding.title", "onboarding.message"] {
                        let f = app.element(id).frame
                        XCTAssertTrue(window.contains(CGRect(x: f.minX, y: f.minY, width: f.width, height: min(f.height, 40))),
                                      "\(tag) \(page): \(id) \(f) not on screen")
                    }
                    app.element("onboarding.title").swipeUp()
                    settle(0.5)
                }
                shot("\(tag)-\(page)")
                app.element("intro.continue").tap()
                XCTAssertTrue(appear("onboarding.screen.\(next)"))
            }
            settle(0.4)
            if !tag.hasPrefix("largest") {
                XCTAssertEqual(app.element("start.newNotebook").frame, main, "\(tag): the block moved on the start page")
            }
            XCTAssertEqual(visualFrame(), slot, "\(tag): the drawing's slot moved on the start page")
            XCTAssertEqual(app.element("onboarding.title").frame.origin, titleOrigin, "\(tag): the title moved on the start page")
            shot("\(tag)-start")
            app.terminate()
        }
    }

    private func visualFrame() -> CGRect {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'onboarding.visual.'")).firstMatch.frame
    }

    /// The capsule sits inside the window, at least the corner gap below the safe area top and the status bar, and
    /// clear of the title, the drawing and the buttons.
    private func checkCapsule(tag: String, window: CGRect) {
        let capsule = app.element("intro.import").frame
        XCTAssertTrue(window.contains(capsule), "\(tag): capsule \(capsule) outside the window \(window)")
        // The iPad's safe area top in a full-height window is the status bar (24 pt); the bar's own frame when the
        // system reports it (iPad: the capsule sat 16 pt from the top, under the status bar icons).
        let bar = XCUIApplication(bundleIdentifier: "com.apple.springboard").statusBars.firstMatch
        let barBottom = max(bar.exists ? bar.frame.maxY : 0, 24)
        XCTAssertGreaterThanOrEqual(capsule.minY, window.minY + barBottom + 16,
                                    "\(tag): capsule \(capsule) not 16 pt below the status bar (bottom \(barBottom))")
        for id in ["onboarding.title", "onboarding.buttons"] {
            let other = app.element(id).frame
            XCTAssertFalse(capsule.intersects(other), "\(tag): capsule \(capsule) overlaps \(id) \(other)")
        }
        let visual = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'onboarding.visual.'")).firstMatch
        if visual.exists {
            XCTAssertFalse(capsule.intersects(visual.frame), "\(tag): capsule \(capsule) overlaps the drawing \(visual.frame)")
        }
    }

    /// Page 1 held for a screen recording of the drawing drawing in (light, then dark), only with `NIB_SHOT_DIR`.
    func testPageOneDrawInHold() throws {
        guard ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] != nil else { throw XCTSkip("recording run only") }
        for (orientation, appearance) in [(UIDeviceOrientation.landscapeLeft, "light"), (.portrait, "dark")] {
            XCUIDevice.shared.orientation = orientation
            launch(["-NibOnboardingStage", "intro1", "-NibAppearance", appearance])
            XCTAssertTrue(appear("onboarding.screen.intro1"))
            settle(7)
            if orientation == .portrait {
                // Page 1 and page 2 at the same scale: one slot, the drawing fitted inside it.
                shot("slot-port-\(appearance)-intro1")
                app.element("intro.continue").tap()
                XCTAssertTrue(appear("onboarding.screen.intro2"))
                settle(4)
                shot("slot-port-\(appearance)-intro2")
            }
            app.terminate()
        }
    }

    /// Waits for an element; prints the tree when it does not come (the failure's evidence).
    private func appear(_ id: String) -> Bool {
        if app.element(id).waitForExistence(timeout: 30) { return true }
        print("TREE \(id) missing:\n\(app.debugDescription)")
        shot("missing-\(id)")
        return false
    }

    private func shot(_ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] else { return }
        settle(2.5)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let screen = XCUIScreen.main.screenshot().image
        let format = UIGraphicsImageRendererFormat()
        format.scale = screen.scale
        let upright = UIGraphicsImageRenderer(size: screen.size, format: format).image { _ in screen.draw(at: .zero) }
        try? upright.pngData()?.write(to: URL(filePath: dir).appending(path: "\(name).png"))
    }

    private func settle(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
}
