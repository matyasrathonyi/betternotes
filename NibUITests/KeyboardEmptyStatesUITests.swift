import XCTest

/// The search empty states with the software keyboard up (on the iPad, in landscape the keyboard
/// covered the notebook and board search panel's drawing and hint, and the library's no-results line). The
/// text sits above the keyboard; the drawing, when shown, ends above the text. Landscape and portrait, light
/// and dark. Pictures go to `$NIB_SHOT_DIR` (`TEST_RUNNER_NIB_SHOT_DIR`).
///
/// Which keyboard comes up depends on the simulator, not on the app: a simulator that has seen the Mac's keyboard as
/// a hardware keyboard shows only a small bar in the corner (with minimization on, the default), one booted without
/// it shows the full keyboard. The `Down` tests hide a full keyboard with its own
/// Hide key and check the panel's drawing keeps its full size. The `Up` tests need the full keyboard and skip when
/// only the bar comes up; to run them on such a simulator, turn minimization off first (`xcrun simctl spawn <udid>
/// defaults write com.apple.keyboard.preferences AutomaticMinimizationEnabled -bool NO`; the Hide key turns it on
/// again). One test per orientation keeps each under the 300 s test time limit on a loaded Mac.
@MainActor
final class KeyboardEmptyStatesUITests: XCTestCase {
    private var app: XCUIApplication!
    private var dir: String? { ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] }

    override func setUp() { continueAfterFailure = true }

    override func tearDown() async throws {
        app?.terminate()
        XCUIDevice.shared.orientation = .portrait
    }

    func testKeyboardUpLandscape() throws { try run(keyboard: true, .landscapeLeft, "landscape") }

    func testKeyboardUpPortrait() throws { try run(keyboard: true, .portrait, "portrait") }

    func testKeyboardDownLandscape() throws { try run(keyboard: false, .landscapeLeft, "landscape") }

    func testKeyboardDownPortrait() throws { try run(keyboard: false, .portrait, "portrait") }

    private func run(keyboard up: Bool, _ orientation: UIDeviceOrientation, _ tag: String) throws {
        for appearance in ["light", "dark"] {
            XCUIDevice.shared.orientation = orientation
            let name = { (screen: String) in "\(screen)-\(tag)-\(appearance)\(up ? "" : "-nokb")" }

            // Notebook: the search panel, nothing typed (drawing and hint).
            launch(["-NibSeedLibrary", "showcase", "-NibOpenNotebook", "Biology"], appearance, ready: "canvas.0")
            openPanel()
            try prepare(keyboard: up)
            check(texts: [app.element("search.empty")], art: app.element("search.emptyArt"), keyboard: up, name("notebook"))

            // Board: the same panel.
            launch(["-NibNewWhiteboard", "Keyboard Board", "-NibBoardSample"], appearance, ready: "board.canvas")
            openPanel()
            try prepare(keyboard: up)
            check(texts: [app.element("search.empty")], art: app.element("search.emptyArt"), keyboard: up, name("board"))

            // Library: search with no results (title and line). An empty library, so the page search ends at once.
            launch(["-NibScene", "library-search", "-NibSearchText", "zqxjv"], appearance, ready: "search.field")
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8), "no keyboard on library search")
            settle(1.5)
            try prepare(keyboard: up)
            check(texts: [app.staticTexts["No Results for \u{201C}zqxjv\u{201D}"],
                          app.staticTexts["Check the spelling or try a new search."]],
                  art: nil, keyboard: up, name("library"))
        }
    }

    private func launch(_ args: [String], _ appearance: String, ready: String) {
        app?.terminate()
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", appearance, "-AppleLocale", "en_US",
                                "-AppleLanguages", "(en)"] + args
        app.launch()
        XCTAssertTrue(app.element(ready).waitForExistence(timeout: 30), "\(ready) did not appear for \(args)")
        settle(1.5)
    }

    private func openPanel() {
        app.element("editor.search").tap()
        XCTAssertTrue(app.element("search.field").waitForExistence(timeout: 8), "no search panel")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8), "no keyboard with the search panel")
        settle(1.5)
    }

    /// The keyboard frame, `.zero` when no keyboard is up (a hidden full keyboard leaves none).
    private var keyboardFrame: CGRect {
        let keyboard = app.keyboards.firstMatch
        return keyboard.exists ? keyboard.frame : .zero
    }

    private func isFull(_ keyboard: CGRect) -> Bool {
        let screen = app.windows.firstMatch.frame
        return keyboard.width > screen.width * 0.9 && keyboard.minY < screen.maxY - 200
    }

    /// Up: skips when only the corner bar came up (see the class note). Down: a full keyboard is hidden with its Hide
    /// key (the bottom right key on the iPad keyboard), as a person would.
    private func prepare(keyboard up: Bool) throws {
        let full = isFull(keyboardFrame)
        if up {
            if !full { throw XCTSkip("the simulator shows the minimized keyboard bar; the Up tests need the full keyboard (class note)") }
            return
        }
        guard full else { return }
        let keys = app.keyboards.firstMatch.descendants(matching: .any)
        let hide = keys.matching(NSPredicate(format: "label ==[c] 'Hide keyboard' OR identifier ==[c] 'Hide keyboard' OR label ==[c] 'dismiss' OR identifier ==[c] 'dismiss'")).firstMatch
        if hide.exists && hide.isHittable {
            hide.tap()
        } else {
            app.keyboards.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.88)).tap()
        }
        settle(1.5)
        XCTAssertFalse(isFull(keyboardFrame), "the full keyboard did not hide: \(keyboardFrame)\n\(app.keyboards.firstMatch.debugDescription)")
    }

    /// Keyboard up: each text ends above the full software keyboard, and a shown drawing ends above the first
    /// text. Keyboard down (the corner bar or none): the panel's drawing keeps its full 188 pt height.
    private func check(texts: [XCUIElement], art: XCUIElement?, keyboard up: Bool, _ name: String) {
        let keyboard = keyboardFrame
        let screen = app.windows.firstMatch.frame
        let full = isFull(keyboard)
        XCTAssertEqual(full, up, "\(name): keyboard \(keyboard) is \(full ? "full" : "not full") on screen \(screen)")
        for text in texts {
            guard text.waitForExistence(timeout: 30) else { XCTFail("\(name): \(text) missing\n\(app.debugDescription)"); continue }
            if up {
                XCTAssertLessThanOrEqual(text.frame.maxY, keyboard.minY, "\(name): text \(text.frame) under the keyboard \(keyboard)")
            }
            XCTAssertLessThanOrEqual(text.frame.maxY, screen.maxY, "\(name): text \(text.frame) off screen")
        }
        if let art, art.exists, let first = texts.first, first.exists {
            XCTAssertLessThanOrEqual(art.frame.maxY, first.frame.minY + 0.5, "\(name): drawing \(art.frame) over the text")
            if !up { XCTAssertEqual(art.frame.height, 188, accuracy: 0.5, "\(name): drawing not at full size \(art.frame)") }
        } else if let art, !up {
            XCTAssertTrue(art.exists, "\(name): drawing hidden with the keyboard down")
        }
        save(name)
    }

    private func save(_ name: String) {
        guard let dir else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        // Drawn upright: a landscape shot's bitmap is the portrait buffer with an orientation flag.
        let screen = XCUIScreen.main.screenshot().image
        let format = UIGraphicsImageRendererFormat()
        format.scale = screen.scale
        let upright = UIGraphicsImageRenderer(size: screen.size, format: format).image { _ in screen.draw(at: .zero) }
        try? upright.pngData()?.write(to: URL(filePath: dir).appending(path: "\(name).png"))
    }

    private func settle(_ s: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
}
