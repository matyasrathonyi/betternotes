import XCTest

/// Captures for the Vaults page and Quick Open look: the generated
/// sample library (`-NibSeedLibrary showcase`) beside a generated vault, Documents as a list next to Vaults, then Quick
/// Open and the command palette, light and dark. Writes the shots and the measured frames (`frames-<look>.json`) to
/// `NIB_SHOT_DIR` (`TEST_RUNNER_NIB_SHOT_DIR`). Runs on the iPad and the iPhone.
@MainActor
final class VaultsLookCaptureUITests: XCTestCase {
    var app: XCUIApplication!
    var root: URL!
    var frames: [String: [String: CGFloat]] = [:]

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = PhoneRun.orientation
        root = URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
            .appending(path: "vaultslook-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    override func tearDown() async throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    func testCaptureLight() throws { try capture(appearance: "light") }
    func testCaptureDark() throws { try capture(appearance: "dark") }

    private func capture(appearance: String) throws {
        let vault = root.appending(path: "Sample Vault", directoryHint: .isDirectory)
        func put(_ path: String, _ text: String) throws {
            let u = vault.appending(path: path)
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: u)
        }
        try put(".obsidian/app.json", "{}")
        try put("Home.md", "# Home\n\nSee [[Plan]].\n")
        try put("Reading List.md", "- One\n- Two\n")
        try put("Projects/Plan.md", "# Plan\n")
        try put("Projects/Ideas.md", "# Ideas\n")
        try put("Journal/2026-12-09.md", "Today.\n")
        try put("Attachments/diagram.txt", "not a note\n")
        try FileManager.default.createDirectory(at: vault.appending(path: "Empty"), withIntermediateDirectories: true)

        app = XCUIApplication()
        app.launchArguments = PhoneRun.arguments([
            "-NibStorageRoot", root.path, "-NibSeedLibrary", "showcase", "-NibOpenVault", vault.path,
            "-libraryViewMode", "list", "-librarySort", "modified", "-NibAnyInput", "-NibAppearance", appearance,
            "-NibCoaches", "off", "-NibOnboarding", "off", "-AppleLocale", "en_US", "-AppleLanguages", "(en)"])
        app.launch()
        let look = "\(PhoneRun.isPhone ? "iphone" : "ipad")-\(appearance)"

        // Documents as a list: the reference.
        let documents = element("sidebar.documents").exists ? element("sidebar.documents") : app.buttons["Documents"].firstMatch
        if documents.waitForExistence(timeout: 20) { documents.tap() }
        let firstRow = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'notebook.'")).firstMatch
        XCTAssertTrue(firstRow.waitForExistence(timeout: 30), "the sample library did not load")
        sleep(1)
        shot("\(look)-documents")
        record("documents.row", firstRow)
        record("documents.new", element("library.new"))

        // Vaults.
        let section = element("sidebar.vaults").exists ? element("sidebar.vaults") : app.buttons["Vaults"].firstMatch
        XCTAssertTrue(section.waitForExistence(timeout: 20), "the Vaults section did not appear")
        section.tap()
        let home = element("vaults.row.Home.md")
        XCTAssertTrue(home.waitForExistence(timeout: 15), "the vault tree did not list Home")
        element("vaults.row.Projects").tap()
        XCTAssertTrue(element("vaults.row.Projects/Plan.md").waitForExistence(timeout: 5), "the folder did not open")
        sleep(1)
        shot("\(look)-vaults")
        record("vaults.note", home)
        record("vaults.folder", element("vaults.row.Projects"))
        record("vaults.child", element("vaults.row.Projects/Plan.md"))
        record("vaults.open", element("vaults.open"))
        record("vaults.menu", element("vaults.menu.Sample Vault"))

        // Quick Open and the command palette (keyboard: the simulator's hardware keys).
        app.typeKey("o", modifierFlags: [.command, .shift])
        let field = element("quickOpen.field")
        if field.waitForExistence(timeout: 10) {
            // The panel's top right after it opens and a second later (it must not move).
            record("quickOpen.early", element("quickOpen"))
            sleep(1)
            shot("\(look)-quick-open")
            record("quickOpen", element("quickOpen"))
            record("quickOpen.field", field)
            record("quickOpen.row", app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier BEGINSWITH 'quickOpen.row.'")).firstMatch)
            app.typeKey("m", modifierFlags: [])
            app.typeKey("a", modifierFlags: [])
            app.typeKey(XCUIKeyboardKey.downArrow.rawValue, modifierFlags: [])
            sleep(1)
            shot("\(look)-quick-open-typed")
            close(field, "quickOpen")
        } else {
            XCTFail("Quick Open did not open")
        }
        app.typeKey("p", modifierFlags: [.command, .shift])
        let palette = element("commandPalette.field")
        if palette.waitForExistence(timeout: 10) {
            sleep(1)
            shot("\(look)-palette")
            record("commandPalette", element("commandPalette"))
            record("commandPalette.row", app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier BEGINSWITH 'commandPalette.row.'")).firstMatch)
            close(palette, "commandPalette")
        } else {
            XCTFail("the command palette did not open")
        }
        writeFrames(look)
    }

    /// Escape, recorded (1 closed, 0 did not); when it stays open, a tap outside the panel (recorded too), then a swipe
    /// down for a sheet, so the run goes on.
    private func close(_ field: XCUIElement, _ name: String) {
        app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
        let e = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !field.exists }, object: nil)
        let closed = XCTWaiter().wait(for: [e], timeout: 5) == .completed
        frames["\(name).escapeClosed"] = ["value": closed ? 1 : 0]
        if !closed {
            // Outside the panel and clear of the software keyboard and the status bar: the top right corner of the
            // window on the iPad, the 16 pt margin beside the panel on the iPhone.
            let outside = PhoneRun.isPhone ? CGVector(dx: 0.02, dy: 0.35) : CGVector(dx: 0.95, dy: 0.04)
            app.coordinate(withNormalizedOffset: outside).tap()
            let gone = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !field.exists },
                                                                        object: nil)], timeout: 5) == .completed
            frames["\(name).tapOutsideClosed"] = ["value": gone ? 1 : 0]
            if field.exists { app.swipeDown(velocity: .fast) }
        }
    }

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func record(_ name: String, _ e: XCUIElement) {
        guard e.exists else { return }
        let f = e.frame
        frames[name] = ["x": f.minX, "y": f.minY, "w": f.width, "h": f.height]
    }

    private func waitUntil(_ what: String, timeout: TimeInterval = 10, _ check: @escaping () -> Bool) {
        let e = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in check() }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [e], timeout: timeout), .completed, what)
    }

    private var shotDir: URL? {
        ProcessInfo.processInfo.environment["NIB_SHOT_DIR"].map { URL(filePath: $0, directoryHint: .isDirectory) }
    }

    private func shot(_ name: String) {
        let s = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: s)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = shotDir else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? s.pngRepresentation.write(to: dir.appending(path: "\(name).png"))
    }

    private func writeFrames(_ look: String) {
        guard let dir = shotDir, let data = try? JSONSerialization.data(withJSONObject: frames, options: [.prettyPrinted, .sortedKeys])
        else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: dir.appending(path: "frames-\(look).json"))
    }
}
