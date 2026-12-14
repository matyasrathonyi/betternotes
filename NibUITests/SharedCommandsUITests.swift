import XCTest

/// One command table for the Mac and the iPad (`MacMenuBar`): the iPad's menu bar is built
/// from the same table as the Mac's, and its keys work with a hardware keyboard. Presses a handful of the table's
/// shortcuts in a Markdown note (Command-E, B, ], [ and W), checks the built menu bar (`-NibMenuDump`) has the table's document menus, and saves
/// it as the package test's fixture (`MenuBarAuditTests`). Runs on the iPad simulator.
///
/// Simulator keys: Command with a letter arrives; Return and Delete through
/// `typeKey` insert nothing, Home and Option- or Command-Delete never arrive, so none of those are used here. The first
/// key after launch can be dropped (pressed again once), and SwiftUI's menu keys (Shift-Command-P, the Command Palette)
/// never arrive, before the shared table too.
@MainActor
final class SharedCommandsUITests: XCTestCase {
    var app: XCUIApplication!
    var root: URL!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
        root = URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
            .appending(path: "sharedcmds-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private var dump: URL { root.appending(path: "menubar.json") }

    private func waitUntil(_ message: String, timeout: TimeInterval = 8, _ check: @escaping () -> Bool) {
        let e = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in check() }, object: nil)
        if XCTWaiter().wait(for: [e], timeout: timeout) != .completed { XCTFail(message) }
    }

    private func waitFor(_ timeout: TimeInterval, _ check: @escaping () -> Bool) -> Bool {
        let e = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in check() }, object: nil)
        return XCTWaiter().wait(for: [e], timeout: timeout) == .completed
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] else { return }
        let url = URL(filePath: dir, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: url.appending(path: "\(name).png"))
    }

    private func launch() {
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", root.appending(path: "store").path, "-libraryViewMode", "grid",
                               "-librarySort", "modified", "-NibAnyInput", "-NibAppearance", "light",
                               "-NibCoaches", "off", "-AppleLocale", "en_US", "-AppleLanguages", "(en)",
                               "-NibMenuDump", dump.path]
        app.launch()
    }

    private func openNewNote() -> XCUIElement {
        let new = app.element("library.new")
        XCTAssertTrue(new.waitForExistence(timeout: 30), "the library did not appear")
        new.tap()
        app.element("library.new.markdownNote").tap()
        let text = app.element("mdnote.text")
        XCTAssertTrue(text.waitForExistence(timeout: 20), "the note did not open")
        return text
    }

    func testTableShortcutsInAMarkdownNote() throws {
        launch()
        _ = openNewNote()
        app.typeText("Plan")

        // Format > Inline Code, shown as Source Mode in a Markdown note: Command-E.
        // The window keeps the mode it had last (the scene's state), so the check is relative to it.
        let mode = app.element("mdnote.mode")
        let start = mode.value as? String
        let other = start == "On" ? "Off" : "On"
        app.typeKey("e", modifierFlags: .command)
        if !waitFor(4, { (mode.value as? String) == other }) {
            // Known: the simulator drops the first hardware key after launch (the build before the shared table too).
            XCTContext.runActivity(named: "first Command-E was not delivered; pressing again") { _ in }
            app.typeKey("e", modifierFlags: .command)
        }
        waitUntil("Command-E did not switch the mode") { (mode.value as? String) == other }
        app.typeKey("e", modifierFlags: .command)
        waitUntil("Command-E did not switch back") { (mode.value as? String) == start }
        // Bold and the indents type Markdown in Live Preview and in Source alike; Live Preview for the rest.
        if start == "On" {
            app.typeKey("e", modifierFlags: .command)
            waitUntil("Command-E did not leave Source Mode") { (mode.value as? String) == "Off" }
        }

        // Format > Font > Bold (Command-B) types the Markdown on the selected word (the table's handler).
        app.typeKey("a", modifierFlags: .command)
        app.typeKey("b", modifierFlags: .command)
        let text = app.element("mdnote.text")
        waitUntil("Command-B did not bold the word; the note holds \(String(describing: text.value))") {
            (text.value as? String) == "**Plan**"
        }
        // Format > Text > Increase and Decrease Indent (Command-] and Command-[).
        app.typeKey("]", modifierFlags: .command)
        waitUntil("Command-] did not indent; the note holds \(String(describing: text.value))") {
            (text.value as? String)?.hasSuffix("**Plan**") == true && (text.value as? String) != "**Plan**"
        }
        app.typeKey("[", modifierFlags: .command)
        waitUntil("Command-[ did not outdent; the note holds \(String(describing: text.value))") {
            (text.value as? String) == "**Plan**"
        }
        shot("shared-01-note-after-keys")

        // The built menu bar: the table's document menus, each item with its key (`MenuDump`).
        waitUntil("the menu bar was not written to \(dump.path)") { FileManager.default.fileExists(atPath: self.dump.path) }
        let data = try Data(contentsOf: dump)
        let leaves = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] ?? []
        func leaf(_ action: String) -> [String: Any]? { leaves.first { $0["action"] as? String == action } }
        XCTAssertEqual(leaf("nibMenu_bold:")?["path"] as? [String], ["Format", "Font"])
        XCTAssertEqual(leaf("nibMenu_closeTab:")?["input"] as? String, "w")
        XCTAssertEqual(leaf("nibMenu_nextTab:")?["path"] as? [String], ["Window"])
        XCTAssertNotNil(leaf("nibMenu_pen:"), "the iPad's Tools menu has no Pen")
        XCTAssertNotNil(leaf("nibOpenFiles:"), "File has no Open")
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        attachment.name = "menubar-ipad.json"
        attachment.lifetime = .keepAlways
        add(attachment)
        // TEST_RUNNER_NIB_WRITE_FIXTURE=1: the package test's fixture from this run.
        if ProcessInfo.processInfo.environment["NIB_WRITE_FIXTURE"] == "1" {
            let fixture = try NibRepo.path("NibKit/Tests/NibEditingTests/Fixtures")
            try data.write(to: URL(filePath: fixture).appending(path: "menubar-ipad.json"))
        }

        // File > Close Tab (Command-W): the note's tab closes and the library is back.
        app.typeKey("w", modifierFlags: .command)
        waitUntil("Command-W did not close the note's tab", timeout: 15) {
            !self.app.element("mdnote.text").exists && self.app.element("library.new").exists
        }
    }

    /// The iPad's menu bar (iPadOS 27: the app's name beside the date at the top left opens it), captured with a note
    /// open. A capture, not a check: the menus' contents are checked from the dump above.
    func testMenuBarCapture() {
        launch()
        _ = openNewNote()
        app.typeText("Plan")
        shot("shared-02-note-before-menu")
        // The app's name beside the date at the top left shows the menu bar (iPadOS 27); then a menu's title opens it.
        // Points measured on the 11 inch simulator in landscape (`shared-03-menu-bar`).
        func tap(_ x: CGFloat) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0)).withOffset(CGVector(dx: x, dy: 10)).tap()
            Thread.sleep(forTimeInterval: 1.5)
        }
        tap(215)
        shot("shared-03-menu-bar")
        tap(423)
        shot("shared-04-format-menu")
        app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
        Thread.sleep(forTimeInterval: 1)
        tap(215)
        tap(660)
        shot("shared-05-window-menu")
        app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
    }

    /// The iPad's look before and after the shared table: the library and a new note, captured for a pixel compare
    /// with the build before it (`NIB_SHOT_DIR`; the same test run against both apps).
    func testLookForPixelCompare() {
        launch()
        let new = app.element("library.new")
        XCTAssertTrue(new.waitForExistence(timeout: 30), "the library did not appear")
        Thread.sleep(forTimeInterval: 2)
        shot("look-library")
        new.tap()
        app.element("library.new.markdownNote").tap()
        XCTAssertTrue(app.element("mdnote.text").waitForExistence(timeout: 20), "the note did not open")
        Thread.sleep(forTimeInterval: 2)
        shot("look-note")
    }
}
