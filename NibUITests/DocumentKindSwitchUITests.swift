import XCTest

/// Switching a document's kind in place from its tab menu (Document, Hybrid, Markdown): the rich document becomes a
/// `.md` note after a confirmation that names what Markdown cannot hold, and switching back before editing brings the
/// document back byte for byte; a note switched to a document and back is the same bytes. Cmd-Z right after a switch
/// changes nothing. Screenshots go to `NIB_SHOT_DIR` when set. Runs on the iPad (`test 11`) and the iPhone (`test phone`).
@MainActor
final class DocumentKindSwitchUITests: XCTestCase {
    var app: XCUIApplication!
    var root: URL!

    override func setUp() async throws {
        continueAfterFailure = false
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        root = URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
            .appending(path: "kinds-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    override func tearDown() async throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private var documents: URL { root.appending(path: "Documents", directoryHint: .isDirectory) }
    private var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    private func launch(_ extra: [String] = []) {
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", root.path, "-libraryViewMode", "grid", "-librarySort", "modified",
                               "-NibAnyInput", "-NibAppearance", "light", "-NibCoaches", "off",
                               "-AppleLocale", "en_US", "-AppleLanguages", "(en)"] + extra
        app.launch()
    }

    private func shot(_ name: String) {
        let s = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: s)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] else { return }
        let url = URL(filePath: dir, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try? s.pngRepresentation.write(to: url.appending(path: "\(isPhone ? "iphone" : "ipad")-\(name).png"))
    }

    private func waitUntil(_ what: String, timeout: TimeInterval = 20, _ check: @escaping () -> Bool) {
        let e = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in check() }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [e], timeout: timeout), .completed, what)
    }

    private func entries() -> Set<String> {
        Set(((try? FileManager.default.contentsOfDirectory(atPath: documents.path)) ?? []).filter { !$0.hasPrefix(".") })
    }

    /// Every file under `dir` with its bytes (cover thumbnails left out: the app writes them when a tab leaves).
    private func snapshot(_ dir: URL) -> [String: Data] {
        var out: [String: Data] = [:]
        let base = dir.standardizedFileURL.path
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isDirectoryKey]) else { return out }
        for case let f as URL in e where (try? f.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true {
            let rel = String(f.standardizedFileURL.path.dropFirst(base.count))
            if !rel.hasPrefix("/thumbs/") { out[rel] = try? Data(contentsOf: f) }
        }
        return out
    }

    /// Kept records anywhere under the test root (outside `Documents`).
    private func keptRecords() -> [URL] {
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
        return e.compactMap { $0 as? URL }.filter { $0.lastPathComponent == "kept.json" && !$0.path.contains("/Documents/") }
    }

    private func pick(_ id: String) {
        let menu = app.element("editor.tabMenu")
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        menu.tap()
        let item = app.element(id)
        XCTAssertTrue(item.waitForExistence(timeout: 5), "no \(id) in the tab menu")
        shot("menu-\(id.split(separator: ".").last ?? "")")
        item.tap()
    }

    /// Rich document to Markdown (confirmed) and back: the same package bytes, the note gone, nothing kept.
    func testRichToMarkdownAndBackRestoresTheDocument() throws {
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        launch(["-NibNewTextDoc", "Rich", "-NibTextSample", "mixed"])
        let body = app.element("textdoc.text")
        XCTAssertTrue(body.waitForExistence(timeout: 60), "the text document did not open")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let packageName = try XCTUnwrap(entries().first { $0.hasSuffix(".nibnote") })
        let package = documents.appending(path: packageName, directoryHint: .isDirectory)
        let before = snapshot(package)
        pick("tabMenu.kind.markdown")
        let confirm = app.alerts["Switch to Markdown?"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "no confirmation for a document Markdown cannot hold whole")
        shot("confirm-lossy")
        confirm.buttons["Switch to Markdown"].tap()
        let note = app.element("mdnote.text")
        XCTAssertTrue(note.waitForExistence(timeout: 30), "the note did not open in the tab")
        waitUntil("the document is still in the library") { !FileManager.default.fileExists(atPath: package.path) }
        let md = try XCTUnwrap(entries().first { $0.hasSuffix(".md") }, "no note: \(entries())")
        XCTAssertEqual(keptRecords().count, 1, "the document was not kept")
        // The package as kept (saved on the way out of its editor) is what switching back must restore, byte for byte.
        let keptFolder = try XCTUnwrap(keptRecords().first).deletingLastPathComponent()
        let kept = snapshot(keptFolder.appending(path: packageName, directoryHint: .isDirectory))
        XCTAssertFalse(kept.isEmpty, "no kept package")
        XCTAssertEqual(Set(kept.keys), Set(before.keys).union(kept.keys), "the kept package lost files")
        let noteBytes = try Data(contentsOf: documents.appending(path: md))
        shot("switched-markdown")
        // Cmd-Z right after the switch: nothing from before the switch is undone (a new editor, its own history).
        let undo = app.element("editor.undo")
        if undo.exists, undo.isEnabled { undo.tap() }
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertTrue(note.exists)
        XCTAssertEqual(try Data(contentsOf: documents.appending(path: md)), noteBytes, "undo after the switch changed the note")
        // Back as the kind it was (Hybrid: the sample follows the Settings switch, on by default).
        pick("tabMenu.kind.hybrid")
        XCTAssertTrue(body.waitForExistence(timeout: 30), "the document did not come back")
        waitUntil("the note is still there") { !FileManager.default.fileExists(atPath: self.documents.appending(path: md).path) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: package.path), "not back under its name: \(entries())")
        XCTAssertEqual(snapshot(package), kept, "the document is not the same bytes as kept")
        XCTAssertTrue(keptRecords().isEmpty, "the kept copy stayed")
        shot("switched-back")
    }

    /// A note switched to a Hybrid document and back, unedited: the same bytes.
    func testMarkdownToHybridAndBackKeepsTheBytes() throws {
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        let source = "# Plain\r\n\r\nSome *text*  \n- [ ] task\n\n| a | b |\n|---|---|\n| 1 | 2 |\n"
        let file = documents.appending(path: "Plain.md")
        try Data(source.utf8).write(to: file)
        launch()
        let tile = app.element("notebook.Plain")
        XCTAssertTrue(tile.waitForExistence(timeout: 30))
        tile.tap()
        XCTAssertTrue(app.element("mdnote.text").waitForExistence(timeout: 20))
        pick("tabMenu.kind.hybrid")
        let body = app.element("textdoc.text")
        XCTAssertTrue(body.waitForExistence(timeout: 30), "the document did not open in the tab")
        waitUntil("the note is still there") { !FileManager.default.fileExists(atPath: file.path) }
        XCTAssertNotNil(entries().first { $0.hasSuffix(".nibnote") })
        shot("switched-hybrid")
        pick("tabMenu.kind.markdown")
        let confirm = app.alerts["Switch to Markdown?"]
        if confirm.waitForExistence(timeout: 2) { confirm.buttons["Switch to Markdown"].tap() }
        XCTAssertTrue(app.element("mdnote.text").waitForExistence(timeout: 30))
        waitUntil("the note did not come back") { FileManager.default.fileExists(atPath: file.path) }
        XCTAssertEqual(try Data(contentsOf: file), Data(source.utf8), "the note is not the same bytes")
    }

    /// + New offers each kind: Document keeps typed Markdown as text, Hybrid Document formats it, whatever the
    /// Settings switch says (pinned on here, so Document shows the difference).
    func testNewOffersEachKind() throws {
        for (row, expectHeading) in [("textDoc", false), ("hybridDoc", true)] {
            root = URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
                .appending(path: "kinds-\(UUID().uuidString)", directoryHint: .isDirectory)
            launch(["-NibMarkdownTyping", "YES", "-NibMarkdownState", "-NibTextPageView", "NO"])
            let new = app.element("library.new")
            XCTAssertTrue(new.waitForExistence(timeout: 20))
            new.tap()
            let item = app.element("library.new.\(row)")
            XCTAssertTrue(item.waitForExistence(timeout: 5), "no \(row) row in New")
            if row == "hybridDoc" { shot("new-panel") }
            item.tap()
            let body = app.element("textdoc.text")
            XCTAssertTrue(body.waitForExistence(timeout: 30), "New > \(row) opened nothing")
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            body.tap()
            body.typeText("Doc\n# a")
            let state = app.element("textdoc.mdstate")
            waitUntil("\(row): typed Markdown \(expectHeading ? "did not format" : "formatted")") {
                state.exists && state.label.contains(expectHeading ? "heading1:a" : "paragraph:# a")
            }
            app.terminate()
            try? FileManager.default.removeItem(at: root)
        }
    }
}
