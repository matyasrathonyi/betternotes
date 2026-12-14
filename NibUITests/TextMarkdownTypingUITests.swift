import XCTest

/// Markdown typing in a text document: each typed sequence gives the expected blocks. The state comes from the DEBUG
/// label `textdoc.mdstate` (`type[,indent][,x]:text{marks}` per block). Screenshots go to `NIB_SHOT_DIR` when set. Runs
/// on the iPad and the iPhone.
@MainActor
final class TextMarkdownTypingUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    private var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    private func save(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: shot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"].map({ URL(filePath: $0, directoryHint: .isDirectory) })
        else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: dir.appending(path: "\(isPhone ? "phone" : "ipad")-\(name).png"))
        // The state label is behind a covering page (Settings): no state then.
        guard app.element("textdoc.mdstate").exists else { return }
        try? Data(state.utf8).write(to: dir.appending(path: "\(isPhone ? "phone" : "ipad")-\(name).txt"))
    }

    private var state: String { app.element("textdoc.mdstate").label }

    /// The blocks part of the state (without the selection).
    private var blocks: String {
        let s = state
        guard let at = s.range(of: " @", options: .backwards) else { return s }
        return String(s[..<at.lowerBound])
    }

    private func waitForBlocks(_ expected: String, timeout: TimeInterval = 8) -> String {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if blocks == expected { return expected }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        return blocks
    }

    /// `pinsTyping`: Markdown typing on for this launch (`-NibMarkdownTyping YES`), whatever a saved choice says. The
    /// switch test turns it off in Settings, so it launches without the pin.
    private func open(sample: Bool = false, extra: [String] = [], pinsTyping: Bool = true) -> XCUIElement {
        app = XCUIApplication.freshLibrary()
        let pin = pinsTyping && !extra.contains("-NibMarkdownTyping") ? ["-NibMarkdownTyping", "YES"] : []
        app.launchArguments += extra + pin + ["-NibAnyInput", "-NibNewTextDoc", sample ? "Cell Biology" : "Markdown", "-NibMarkdownState",
                                "-NibTextPageView", "NO"] + (sample ? [] : ["-NibEmptyTextDoc"])
        app.launch()
        let text = app.element("textdoc.text")
        XCTAssertTrue(text.waitForExistence(timeout: 30))
        sleep(1)
        // The sample's table is tapped by the test itself (the keyboard would cover it on the phone).
        if !sample { text.tap() }
        return text
    }

    /// Every block shortcut, typed in one go, and the cases that stay text.
    func testBlockShortcutsType() {
        let text = open()
        text.typeText("Doc\n# Heading\n## Two\n#### Four\n- one\ntwo\n\n1. a\nb\n\n- [ ] buy\nsell\n\n")
        text.typeText("> q1\nq2\n\nout #hashtag 2 * 3\n---\n```swift\nlet x\n")
        let expected = "title:Doc | heading1:Heading | heading2:Two | heading3:Four | bullet:one | bullet:two | number:a | number:b"
            + " | check:buy | check:sell | quote:q1 | quote:q2 | paragraph:out #hashtag 2 * 3 | divider: | code:let x | code: | paragraph:"
        XCTAssertEqual(waitForBlocks(expected), expected)
        save("md-blocks")
    }

    /// Cmd-Z right after a conversion gives back the characters as typed; Redo converts again.
    func testUndoGivesBackTheTypedMarker() {
        let text = open()
        // The space as a keystroke of its own, as a person types it: the phone's keyboard otherwise takes a whole
        // typed string in one run-loop turn, which UIKit undoes as one step.
        text.typeText("Doc\n#")
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        text.typeText(" ")
        XCTAssertEqual(waitForBlocks("title:Doc | heading1: | paragraph:"), "title:Doc | heading1: | paragraph:")
        app.element("editor.undo").tap()
        XCTAssertEqual(waitForBlocks("title:Doc | paragraph:#  | paragraph:"), "title:Doc | paragraph:#  | paragraph:")
        save("md-undo-literal")
        app.element("editor.redo").tap()
        XCTAssertEqual(waitForBlocks("title:Doc | heading1: | paragraph:"), "title:Doc | heading1: | paragraph:")
        // The typing goes on in the heading after the redo, and a second undo after the literal takes the typing back.
        text.typeText("Hi")
        XCTAssertEqual(waitForBlocks("title:Doc | heading1:Hi | paragraph:"), "title:Doc | heading1:Hi | paragraph:")
        // A marker typed in front of existing words: they become the heading.
        text.typeText("\nwords")
        for _ in 0 ..< 5 { app.typeKey(XCUIKeyboardKey.leftArrow.rawValue, modifierFlags: []) }
        text.typeText("- ")
        XCTAssertEqual(waitForBlocks("title:Doc | heading1:Hi | bullet:words | paragraph:"), "title:Doc | heading1:Hi | bullet:words | paragraph:")
    }

    /// Tab nests an item, Return on an empty nested item outdents it, Return on an empty top item ends the list.
    func testListKeys() {
        let text = open()
        text.typeText("Doc\n- a\n")
        // The on-screen keyboard's Tab key (a hardware key event is dropped while it is up).
        let tab = app.keyboards.keys["tab"]
        if tab.exists { tab.tap() } else { app.typeKey(XCUIKeyboardKey.tab.rawValue, modifierFlags: []) }
        text.typeText("b\n\nc\n\nend")
        let expected = "title:Doc | bullet:a | bullet,1:b | bullet:c | paragraph:end | paragraph:"
        XCTAssertEqual(waitForBlocks(expected), expected)
        save("md-lists")
    }

    // MARK: Inline

    /// Every inline row, typed character by character: the closing marker converts, the markers go. `[` and the
    /// backtick pair up and the typed closer steps over the paired one.
    func testInlineMarkersConvert() {
        let text = open()
        text.typeText("Doc\na **bold** b *it* c ~~gone~~ d ==hi== e `code` f [go](https://example.org) g")
        let expected = "title:Doc | paragraph:a bold b it c gone d hi e code f go g"
            + "{b@2-6 i@9-11 s@14-18 h@21-23 c@26-30 l=https://example.org@33-35} | paragraph:"
        XCTAssertEqual(waitForBlocks(expected), expected)
        save("md-inline")
    }

    /// Markers in prose stay text: mid-word, `2 * 3 * 4`, snake_case and a URL with underscores, a hashtag, and
    /// anything in a code block or a code span.
    func testInlineProseStaysText() {
        let text = open()
        text.typeText("Doc\n2 * 3 * 4 snake_case_x a_b_c foo*bar* #tag\n`a *b*` x\n```\n**x**\n")
        let expected = "title:Doc | paragraph:2 * 3 * 4 snake_case_x a_b_c foo*bar* #tag | paragraph:a *b* x{c@0-5}"
            + " | code:**x** | code: | paragraph:"
        XCTAssertEqual(waitForBlocks(expected), expected)
        save("md-inline-text")
    }

    /// Cmd-Z right after an inline conversion gives back the markers; Redo converts again.
    func testInlineUndoGivesBackTheMarkers() {
        let text = open()
        text.typeText("Doc\n**b*")
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        text.typeText("*")
        XCTAssertEqual(waitForBlocks("title:Doc | paragraph:b{b@0-1} | paragraph:"), "title:Doc | paragraph:b{b@0-1} | paragraph:")
        app.element("editor.undo").tap()
        XCTAssertEqual(waitForBlocks("title:Doc | paragraph:**b** | paragraph:"), "title:Doc | paragraph:**b** | paragraph:")
        save("md-inline-undo")
        app.element("editor.redo").tap()
        XCTAssertEqual(waitForBlocks("title:Doc | paragraph:b{b@0-1} | paragraph:"), "title:Doc | paragraph:b{b@0-1} | paragraph:")
    }

    /// A marker typed over a selection wraps it: `*` makes it italic, a second `*` bold; `[` puts brackets around it.
    /// Pairs: `(` gives `()`, Backspace takes the empty pair, `"` pairs and steps over its closer.
    func testWrapAndPairs() {
        let text = open()
        text.typeText("Doc\nsay word")
        for _ in 0 ..< 4 { app.typeKey(XCUIKeyboardKey.leftArrow.rawValue, modifierFlags: .shift) }
        text.typeText("*")
        XCTAssertEqual(waitForBlocks("title:Doc | paragraph:say word{i@4-8} | paragraph:"), "title:Doc | paragraph:say word{i@4-8} | paragraph:")
        text.typeText("*")
        XCTAssertEqual(waitForBlocks("title:Doc | paragraph:say word{b@4-8} | paragraph:"), "title:Doc | paragraph:say word{b@4-8} | paragraph:")
        save("md-wrap")
        app.typeKey(XCUIKeyboardKey.rightArrow.rawValue, modifierFlags: [])
        text.typeText(" (")
        XCTAssertEqual(waitForBlocks("title:Doc | paragraph:say word (){b@4-8} | paragraph:"), "title:Doc | paragraph:say word (){b@4-8} | paragraph:")
        text.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssertEqual(waitForBlocks("title:Doc | paragraph:say word {b@4-8} | paragraph:"), "title:Doc | paragraph:say word {b@4-8} | paragraph:")
        text.typeText("\"hi\" ok")
        let expected = "title:Doc | paragraph:say word \"hi\" ok{b@4-8} | paragraph:"
        XCTAssertEqual(waitForBlocks(expected), expected)
        save("md-pairs")
    }

    /// Table cells take the inline shortcuts (and not the block ones).
    func testTableCellInline() {
        _ = open(sample: true)
        let cell = app.element("textdoc.table.cell.1.1")
        XCTAssertTrue(cell.waitForExistence(timeout: 10))
        cell.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        app.typeText(" **b**")
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline, (cell.value as? String) != "Holds DNA b" { RunLoop.current.run(until: Date().addingTimeInterval(0.3)) }
        save("md-cell")
        XCTAssertEqual(cell.value as? String, "Holds DNA b")
        // Undo right after: the cell's text as typed (the closing marker included).
        app.element("editor.undo").tap()
        let back = Date().addingTimeInterval(8)
        while Date() < back, (cell.value as? String) != "Holds DNA **b**" { RunLoop.current.run(until: Date().addingTimeInterval(0.3)) }
        print("MD-CELL-UNDO=\((cell.value as? String) ?? "nil")")
        XCTAssertEqual(cell.value as? String, "Holds DNA **b**")
    }

    // MARK: Link editor and the setting

    /// Cmd-K (iPad and Mac) or Format > Link (iPhone) on a selection: the link editor, Return saves. On the link again
    /// it shows the address; closing it without Return leaves it as it was.
    func testLinkEditor() {
        let text = open()
        text.typeText("Doc\nsee docs")
        for _ in 0 ..< 4 { app.typeKey(XCUIKeyboardKey.leftArrow.rawValue, modifierFlags: .shift) }
        let editor = app.element("textdoc.linkEditor")
        if isPhone {
            app.element("textdoc.phone.format").tap()
            let link = app.element("textdoc.link")
            XCTAssertTrue(link.waitForExistence(timeout: 5), "no Link in the Format sheet")
            link.tap()
        } else {
            // The first Command key press can be dropped while the on-screen keyboard is up.
            app.typeKey("k", modifierFlags: .command)
            if !editor.waitForExistence(timeout: 2) { app.typeKey("k", modifierFlags: .command) }
        }
        XCTAssertTrue(editor.waitForExistence(timeout: 5), "the link editor did not open")
        XCTAssertEqual(app.element("textdoc.link.text").value as? String, "docs")
        save("md-link-editor")
        app.typeText("example.org\n")
        let expected = "title:Doc | paragraph:see docs{l=https://example.org@4-8} | paragraph:"
        XCTAssertEqual(waitForBlocks(expected), expected)
        XCTAssertFalse(editor.exists, "the link editor stayed open")
        save("md-link")
        guard !isPhone else { return }
        // On the link: the editor shows its address; closing it without Return changes nothing.
        app.typeKey(XCUIKeyboardKey.leftArrow.rawValue, modifierFlags: [])
        app.typeKey("k", modifierFlags: .command)
        if !editor.waitForExistence(timeout: 2) { app.typeKey("k", modifierFlags: .command) }
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertEqual(app.element("textdoc.link.url").value as? String, "https://example.org")
        // A tap outside closes it and changes nothing (Escape does the same on the Mac; the simulator drops a hardware
        // Escape while the on-screen keyboard is up).
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)).tap()
        let gone = Date().addingTimeInterval(5)
        while Date() < gone, editor.exists { RunLoop.current.run(until: Date().addingTimeInterval(0.3)) }
        XCTAssertFalse(editor.exists, "a tap outside did not close the link editor")
        XCTAssertEqual(blocks, expected)
    }

    /// Settings > Editor > Markdown Typing off: Markdown stays as typed.
    func testMarkdownTypingOff() {
        let text = open(extra: ["-NibMarkdownTyping", "NO"])
        text.typeText("Doc\n# a **b** (x")
        let expected = "title:Doc | paragraph:# a **b** (x | paragraph:"
        XCTAssertEqual(waitForBlocks(expected), expected)
    }

    /// The switch itself: turned off in Settings > Editor while the document is open, the next `# ` stays text.
    /// The choice is saved under this launch's own test library (`DebugIsolation`), so it ends with the test: it no
    /// longer turns Markdown typing off for later runs on the same simulator.
    func testMarkdownTypingSwitch() {
        _ = open(extra: ["-NibSceneSteps", "wait:4;present:settings-editor"], pinsTyping: false)
        let toggle = app.switches["settings.markdownTyping"]
        let list = app.collectionViews["settings.editor.list"]
        XCTAssertTrue(list.waitForExistence(timeout: 15), "Settings > Editor did not open")
        for _ in 0 ..< 6 where !(toggle.exists && toggle.isHittable) { list.swipeUp(velocity: .slow) }
        XCTAssertTrue(toggle.isHittable, "no Markdown Typing switch")
        // Load Web Images (Markdown notes) sits under it, on by default.
        let web = app.switches["settings.webImages"]
        for _ in 0 ..< 3 where !(web.exists && web.isHittable) { list.swipeUp(velocity: .slow) }
        XCTAssertTrue(web.isHittable, "no Load Web Images switch")
        XCTAssertEqual(web.value as? String, "1")
        save("md-settings")
        XCTAssertEqual(toggle.value as? String, "1")
        // The switch's own control, not the row's label.
        toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        XCTAssertEqual(toggle.value as? String, "0")
        app.element("settings.done").tap()
        let text = app.element("textdoc.text")
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.tap()
        text.typeText("Doc\n# a")
        let expected = "title:Doc | paragraph:# a | paragraph:"
        XCTAssertEqual(waitForBlocks(expected), expected)
    }

    /// Document or Hybrid per document, from its tab menu: Document keeps typed Markdown as text whatever the Settings
    /// switch says, Hybrid formats it again.
    func testDocumentKindPerDocument() {
        let text = open()
        func pick(_ id: String) {
            let menu = app.element("editor.tabMenu")
            XCTAssertTrue(menu.waitForExistence(timeout: 10))
            menu.tap()
            let item = app.element(id)
            XCTAssertTrue(item.waitForExistence(timeout: 5), "no \(id) in the tab menu")
            save("kind-menu-\(id)")
            item.tap()
            text.tap()
        }
        text.typeText("Doc\n")
        pick("tabMenu.kind.document")
        text.typeText("# a **b**\n")
        let plain = "title:Doc | paragraph:# a **b** | paragraph: | paragraph:"
        XCTAssertEqual(waitForBlocks(plain), plain)
        pick("tabMenu.kind.hybrid")
        text.typeText("# c")
        let hybrid = "title:Doc | paragraph:# a **b** | heading1:c | paragraph:"
        XCTAssertEqual(waitForBlocks(hybrid), hybrid)
        save("kind-hybrid")
    }
}
