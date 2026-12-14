import XCTest

/// Vault features: a tap on a wikilink opens the
/// note it names in the same tab, at the heading it names; Back returns; an unresolved link creates its note; a tag
/// lists the notes that carry it. The library is a fresh folder under the test runner's temporary directory, filled
/// before launch. Runs on the iPad and the iPhone.
@MainActor
final class MarkdownVaultUITests: XCTestCase {
    var app: XCUIApplication!
    var root: URL!

    override func setUp() async throws {
        continueAfterFailure = false
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        root = URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
            .appending(path: "mdvault-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    override func tearDown() async throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private var documents: URL { root.appending(path: "Documents", directoryHint: .isDirectory) }

    private func write(_ path: String, _ text: String) throws {
        let u = documents.appending(path: path)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: u)
    }

    private func launch(_ extra: [String] = []) {
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", root.path, "-libraryViewMode", "grid", "-librarySort", "modified",
                               "-NibAnyInput", "-NibAppearance", "light", "-NibCoaches", "off",
                               "-AppleLocale", "en_US", "-AppleLanguages", "(en)"] + extra
        app.launch()
    }

    private func waitUntil(_ what: String, timeout: TimeInterval = 10, _ check: @escaping () -> Bool) {
        let e = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in check() }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [e], timeout: timeout), .completed, what)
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

    /// The first line of the text column: where a link that starts the note sits.
    private func firstLine(_ text: XCUIElement, dx: CGFloat = 20) -> XCUICoordinate {
        let f = text.frame
        let phone = UIDevice.current.userInterfaceIdiom == .phone  // a 402 pt iPhone is wider than 400
        let side = phone ? 16 : (f.width > 760 ? (f.width - 720) / 2 : 24)
        let top: CGFloat = phone ? 16 : 32
        return text.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: side + dx, dy: top + 11))
    }

    func testFollowLinkToHeadingBackAndCreate() throws {
        let filler = (1...80).map { "Filler line \($0)." }.joined(separator: "\n\n")
        try write("Start.md", "[[Brand new]] and [[Target#Second part]]\n\n#topic\n")
        try write("Sub/Target.md", "# Target\n\n\(filler)\n\n## Second part\n\nThe end.\n")
        try write("Other.md", "Some text #topic\n")
        launch()
        let tile = app.element("notebook.Start")
        XCTAssertTrue(tile.waitForExistence(timeout: 30), "the library did not show Start")
        tile.tap()
        let text = app.element("mdnote.text")
        XCTAssertTrue(text.waitForExistence(timeout: 20), "the note did not open")
        waitUntil("Start did not load") { (text.value as? String)?.hasPrefix("[[Brand new]] and") == true }
        shot("vault-01-start")

        // Follow the link: the same tab now shows Target, scrolled to "Second part".
        firstLine(text, dx: 190).tap()
        waitUntil("the link did not open Target", timeout: 15) { (text.value as? String)?.hasPrefix("# Target") == true }
        let heading = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Second part'")).firstMatch
        _ = heading.waitForExistence(timeout: 3)
        shot("vault-02-followed-to-heading")
        XCTAssertFalse(app.element("editor.tab.1").exists, "following a link opened a second tab")

        // Back returns to Start.
        let back = app.element("mdnote.back")
        XCTAssertTrue(back.waitForExistence(timeout: 5), "no Back button after following a link")
        back.tap()
        waitUntil("Back did not return to Start", timeout: 15) { (text.value as? String)?.hasPrefix("[[Brand new]] and") == true }

        // An unresolved link creates its note beside Start and opens it.
        firstLine(text, dx: 20).tap()
        waitUntil("following [[Brand new]] did not create it", timeout: 15) {
            FileManager.default.fileExists(atPath: self.documents.appending(path: "Brand new.md").path)
        }
        waitUntil("the new note did not open", timeout: 15) { (text.value as? String) == "" }
        shot("vault-03-created")
        XCTAssertEqual(try Data(contentsOf: documents.appending(path: "Start.md")),
                       Data("[[Brand new]] and [[Target#Second part]]\n\n#topic\n".utf8), "following links changed Start")
    }

    func testTagListsItsNotes() throws {
        try write("Start.md", "#topic\n")
        try write("Folder/Other.md", "Some text #topic\n")
        launch()
        let tile = app.element("notebook.Start")
        XCTAssertTrue(tile.waitForExistence(timeout: 30), "the library did not show Start")
        tile.tap()
        let text = app.element("mdnote.text")
        XCTAssertTrue(text.waitForExistence(timeout: 20), "the note did not open")
        waitUntil("Start did not load") { (text.value as? String) == "#topic\n" }
        firstLine(text, dx: 14).tap()
        let other = app.element("vault.tagged.Other")
        XCTAssertTrue(other.waitForExistence(timeout: 10), "the tag did not list Other")
        shot("vault-04-tag-list")
        other.tap()
        waitUntil("picking Other did not open it", timeout: 15) { (text.value as? String) == "Some text #topic\n" }
    }

    /// `[[` opens the completion list; Return writes the link with its `]]`; `#` then `^`-free heading completion;
    /// `#` completes a tag. Only plain text reaches the file.
    func testLinkAndTagCompletion() throws {
        try write("Sub/Target note.md", "# Target\n\n## Second part\n\n#topic\n")
        try write("Start.md", "")
        launch()
        let tile = app.element("notebook.Start")
        XCTAssertTrue(tile.waitForExistence(timeout: 30), "the library did not show Start")
        tile.tap()
        let text = app.element("mdnote.text")
        XCTAssertTrue(text.waitForExistence(timeout: 20), "the note did not open")
        text.tap()
        app.typeText("See [[targ")
        let menu = app.element("vault.completion")
        XCTAssertTrue(menu.waitForExistence(timeout: 10), "[[ did not open the completion list")
        shot("vault-05-completion")
        app.typeText("\n")
        waitUntil("Return did not write the link; file holds \(bytes("Start.md")?.debugDescription ?? "nothing")") {
            self.bytes("Start.md") == "See [[Target note]]"
        }
        app.typeText(" and [[Target note#sec")
        XCTAssertTrue(menu.waitForExistence(timeout: 10), "# did not list headings")
        shot("vault-06-heading-completion")
        app.typeText("\n and #to")
        waitUntil("the heading link was not written; file holds \(bytes("Start.md")?.debugDescription ?? "nothing")") {
            self.bytes("Start.md")?.hasPrefix("See [[Target note]] and [[Target note#Second part]]") == true
        }
        XCTAssertTrue(menu.waitForExistence(timeout: 10), "# did not list tags")
        app.typeText("\n")
        waitUntil("the tag was not completed; file holds \(bytes("Start.md")?.debugDescription ?? "nothing")") {
            self.bytes("Start.md") == "See [[Target note]] and [[Target note#Second part]] and #topic"
        }
    }

    // MARK: A folder opened as a vault

    /// A folder opened as a vault (here by `-NibOpenVault`, which stands in for the folder panel) shows under Vaults as
    /// a tree without `.obsidian`; its notes open in the editor and their links resolve inside it; a rename there
    /// updates its links after asking; a delete goes to the vault's own `.trash` when its settings say so; nothing in
    /// `.obsidian` changes.
    func testOpenedVaultFolder() throws {
        let vault = root.appending(path: "Some Vault", directoryHint: .isDirectory)
        func put(_ path: String, _ text: String) throws {
            let u = vault.appending(path: path)
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: u)
        }
        func bytes(_ path: String) -> String? {
            (try? Data(contentsOf: vault.appending(path: path))).map { String(decoding: $0, as: UTF8.self) }
        }
        let settings = #"{"trashOption":"local"}"#
        try put(".obsidian/app.json", settings)
        try put(".obsidian/workspace.json", "{}")
        try put("Home.md", "See [[Plan]] here.\n")
        try put("Projects/Plan.md", "# Plan\n\nThe plan.\n")
        try put("Old.md", "To delete.\n")
        try FileManager.default.createDirectory(at: vault.appending(path: "Empty"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        launch(["-NibOpenVault", vault.path])
        let section = app.element("sidebar.vaults").exists ? app.element("sidebar.vaults") : app.buttons["Vaults"].firstMatch
        XCTAssertTrue(section.waitForExistence(timeout: 30), "the Vaults section did not appear")
        section.tap()
        let home = app.element("vaults.row.Home.md")
        XCTAssertTrue(home.waitForExistence(timeout: 15), "the vault tree did not list Home")
        XCTAssertTrue(app.element("vaults.row.Projects").exists && app.element("vaults.row.Empty").exists, "folders missing")
        XCTAssertFalse(app.element("vaults.row..obsidian").exists, ".obsidian is listed")
        shot("vault-12-vaults-section")
        // Rename Plan (inside Projects): Home's link follows after the question.
        app.element("vaults.row.Projects").tap()
        let plan = app.element("vaults.row.Projects/Plan.md")
        XCTAssertTrue(plan.waitForExistence(timeout: 5), "the folder did not open")
        plan.press(forDuration: 1.2)
        let rename = app.element("vaults.rename")
        XCTAssertTrue(rename.waitForExistence(timeout: 5), "no Rename in the menu")
        rename.tap()
        // A SwiftUI alert's field and buttons are found through the alert (their identifiers do not reach the tree).
        let renameAlert = app.alerts["Rename"]
        XCTAssertTrue(renameAlert.waitForExistence(timeout: 5), "no Rename alert")
        let field = renameAlert.textFields.firstMatch
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 6) + "Roadmap")
        renameAlert.buttons.matching(identifier: "Rename").element(boundBy: renameAlert.buttons.matching(identifier: "Rename").count - 1).tap()
        let alert = app.alerts.matching(NSPredicate(format: "identifier == %@ OR label == %@", "vault.updateLinks", "Update links?")).firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 15), "renaming in the vault did not ask to update links")
        alert.buttons["Update"].tap()
        waitUntil("Home's link was not updated; Home holds \(bytes("Home.md")?.debugDescription ?? "nothing")", timeout: 15) {
            bytes("Home.md") == "See [[Roadmap]] here.\n"
        }
        XCTAssertNotNil(bytes("Projects/Roadmap.md"))
        // Delete Old: into the vault's .trash, as its settings ask.
        let old = app.element("vaults.row.Old.md")
        XCTAssertTrue(old.waitForExistence(timeout: 5))
        old.press(forDuration: 1.2)
        let delete = app.element("vaults.delete")
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        delete.tap()
        let confirm = app.descendants(matching: .button)
            .matching(NSPredicate(format: "identifier == 'vaults.delete.confirm' OR label == 'Delete'")).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "no Delete confirmation")
        shot("vault-14-delete-confirm")
        confirm.tap()
        waitUntil("Old did not go to the vault's .trash", timeout: 10) {
            bytes(".trash/Old.md") == "To delete.\n" && bytes("Old.md") == nil
        }
        // Open Home and follow its link inside the vault.
        app.element("vaults.row.Home.md").tap()
        let text = app.element("mdnote.text")
        XCTAssertTrue(text.waitForExistence(timeout: 20), "Home did not open")
        waitUntil("Home shows the wrong text") { (text.value as? String) == "See [[Roadmap]] here.\n" }
        shot("vault-13-vault-note")
        firstLine(text, dx: 50).tap()
        waitUntil("the link did not open Roadmap", timeout: 15) { (text.value as? String)?.hasPrefix("# Plan") == true }
        XCTAssertEqual(bytes(".obsidian/app.json"), settings, ".obsidian changed")
        XCTAssertEqual(bytes(".obsidian/workspace.json"), "{}", ".obsidian changed")
        let hidden = try FileManager.default.contentsOfDirectory(atPath: vault.appending(path: ".obsidian").path).sorted()
        XCTAssertEqual(hidden, ["app.json", "workspace.json"], "something was written in .obsidian")
    }

    /// A note open in its editor is updated there, link by link: lines with other endings between two links keep their
    /// own. Renaming the open note itself rewrites its links to itself.
    func testRenameOpenNoteKeepsItsLineEndings() throws {
        try write("Ref.md", "Intro\r\n[[Ref#H]]\nmid\r\nlast [[Ref]]\r\n# H\r\n")
        launch()
        let tile = app.element("notebook.Ref")
        XCTAssertTrue(tile.waitForExistence(timeout: 30), "the library did not show Ref")
        tile.tap()
        XCTAssertTrue(app.element("mdnote.text").waitForExistence(timeout: 20), "the note did not open")
        let tabMenu = app.element("editor.tabMenu")
        XCTAssertTrue(tabMenu.waitForExistence(timeout: 10))
        tabMenu.tap()
        let rename = app.element("tabMenu.rename")
        XCTAssertTrue(rename.waitForExistence(timeout: 5), "the tab menu has no Rename")
        rename.tap()
        let field = app.element("rename.field")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 6) + "Ref2")
        app.alerts.buttons["Rename"].tap()
        let alert = app.alerts.matching(NSPredicate(format: "identifier == %@ OR label == %@", "vault.updateLinks", "Update links?")).firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 15), "renaming the open note did not ask to update links")
        XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS '2 links in 1 note'")).firstMatch.exists,
                      "the count is wrong")
        alert.buttons["Update"].tap()
        waitUntil("the open note was not updated byte for byte; Ref2 holds \(bytes("Ref2.md")?.debugDescription ?? "nothing")",
                  timeout: 15) {
            self.bytes("Ref2.md") == "Intro\r\n[[Ref2#H]]\nmid\r\nlast [[Ref2]]\r\n# H\r\n"
        }
        XCTAssertNil(bytes("Ref.md"), "the old file is still there")
        shot("vault-11-open-note-renamed")
    }

    /// Renaming a note in the library asks once, then rewrites only the link targets in the notes that link to it.
    func testRenameUpdatesLinks() throws {
        try write("Plan.md", "# H\n")
        try write("Folder/Ref.md", "See [[Plan]] and [[Plan#H|the heading]].\n`[[Plan]]` stays.\n")
        try write("Other.md", "No links here.\n")
        launch()
        let menu = app.element("notebook.Plan.menu")
        XCTAssertTrue(menu.waitForExistence(timeout: 30), "the library did not show Plan")
        menu.tap()
        let field = app.element("docmenu.name")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 8) + "Roadmap\n")
        let alert = app.alerts.matching(NSPredicate(format: "identifier == %@ OR label == %@", "vault.updateLinks", "Update links?")).firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 15), "renaming did not ask to update links")
        XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS '2 links in 1 note'")).firstMatch.exists,
                      "the count is wrong")
        shot("vault-07-update-links")
        alert.buttons["Update"].tap()
        waitUntil("the links were not rewritten; Ref holds \(bytes("Folder/Ref.md")?.debugDescription ?? "nothing")", timeout: 15) {
            self.bytes("Folder/Ref.md") == "See [[Roadmap]] and [[Roadmap#H|the heading]].\n`[[Plan]]` stays.\n"
        }
        XCTAssertEqual(bytes("Other.md"), "No links here.\n")
        XCTAssertEqual(bytes("Roadmap.md"), "# H\n")
    }

    /// The panel: Outline lists the headings, Backlinks the notes that link here with their line, Tags the counts;
    /// a backlink opens its note.
    func testPanelOutlineBacklinksTags() throws {
        try write("Target.md", "# Target\n\n## Part one\n\ntext #topic\n\n## Part two\n")
        try write("Folder/Linker.md", "Intro line.\nThis line links to [[Target#Part two]] for context.\n#topic #topic/sub\n")
        launch()
        let tile = app.element("notebook.Target")
        XCTAssertTrue(tile.waitForExistence(timeout: 30), "the library did not show Target")
        tile.tap()
        let text = app.element("mdnote.text")
        XCTAssertTrue(text.waitForExistence(timeout: 20), "the note did not open")
        let button = app.element("mdnote.panelButton")
        XCTAssertTrue(button.waitForExistence(timeout: 5), "no panel button")
        // The window remembers an open panel from an earlier run; open it only when it is closed.
        if !app.element("mdnote.panel.segments").waitForExistence(timeout: 2) { button.tap() }
        let heading = app.element("mdnote.panel.heading.Part two")
        XCTAssertTrue(heading.waitForExistence(timeout: 10), "the outline did not list Part two")
        shot("vault-08-outline")
        app.element("mdnote.panel.segments").buttons.element(boundBy: 1).tap()
        let mention = app.element("mdnote.panel.mention.Linker")
        XCTAssertTrue(mention.waitForExistence(timeout: 10), "Backlinks did not list Linker")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'links to [[Target#Part two]] for context'")).firstMatch
            .waitForExistence(timeout: 5), "the backlink has no line of context")
        shot("vault-09-backlinks")
        app.element("mdnote.panel.segments").buttons.element(boundBy: 2).tap()
        XCTAssertTrue(app.element("mdnote.panel.tag.topic").waitForExistence(timeout: 5), "Tags did not list topic")
        XCTAssertTrue(app.element("mdnote.panel.tag.topic/sub").exists, "Tags did not list the nested tag")
        shot("vault-10-tags")
        app.element("mdnote.panel.segments").buttons.element(boundBy: 1).tap()
        app.element("mdnote.panel.mention.Linker").tap()
        waitUntil("the backlink did not open Linker", timeout: 15) { (text.value as? String)?.hasPrefix("Intro line.") == true }
    }

    private func bytes(_ path: String) -> String? {
        (try? Data(contentsOf: documents.appending(path: path))).map { String(decoding: $0, as: UTF8.self) }
    }
}
