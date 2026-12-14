import XCTest

/// The iPhone companion's text document while typing, behind `-NibPhoneTypingRow YES`: one top row (back, title, Share, More); the insert tools and undo in the
/// row over the keyboard, which scrolls sideways; no floating undo pill. Both runs use the title menu
/// (`-NibPhoneTitleMenu YES`) so only the typing row differs. Light and dark; run once more with
/// `TEST_RUNNER_NIB_PHONE_ORIENTATION=landscape`. Shots: `build/phone-shots/iphone-<orientation>/typing-*`.
/// iPhone simulator only, with the software keyboard on.
@MainActor
final class PhoneTypingRowUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        try XCTSkipUnless(PhoneRun.isPhone, "an iPhone simulator check")
        XCUIDevice.shared.orientation = PhoneRun.orientation
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testTypingRowBeforeAndAfter() {
        for light in [true, false] {
            let scheme = light ? "light" : "dark"
            for after in [false, true] {
                launch(light: light, extra: ["-NibPhoneTypingRow", after ? "YES" : "NO"])
                save("typing-\(after ? "after" : "before")-rest-\(scheme)")
                type("zebra ")
                save("typing-\(after ? "after" : "before")-\(scheme)")
                guard after else { continue }
                checkTyping(scheme)
                if light { checkActions() }
            }
        }
    }

    /// While typing: one top row, the keyboard row above the keyboard with 44 pt buttons, no undo pill.
    private func checkTyping(_ when: String) {
        let window = app.windows.firstMatch.frame
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.exists && keyboard.frame.minY < window.maxY - 100,
                      "\(when): no software keyboard (turn the simulator's hardware keyboard off)")
        let title = item("editor.tabMenu")
        // Landscape (`typingHidesRows`, default with the typing row): no top row while typing; the
        // row over the keyboard keeps Hide Keyboard, which brings the top row back.
        let landscape = PhoneRun.isLandscape
        if landscape {
            XCTAssertFalse(title.isHittable && title.frame.maxY > window.minY + 1, "\(when): the top row stays while typing in landscape")
        } else {
            for id in ["share", "more"] {
                let b = top(id)
                XCTAssertTrue(b.isHittable, "\(when): \(id) is not in the top row")
                XCTAssertEqual(b.frame.midY, title.frame.midY, accuracy: 4, "\(when): \(id) \(b.frame) is not level with the title \(title.frame)")
                XCTAssertGreaterThanOrEqual(b.frame.minX, title.frame.maxX - 0.5, "\(when): \(id) overlaps the title")
            }
        }
        let rowsBottom = landscape ? window.minY : title.frame.maxY
        for id in ["nexus-table", "nexus-content", "editor.undo"] {
            XCTAssertFalse(item(id).isHittable, "\(when): \(id) still shows while typing")
        }
        let row = item("textdoc.phoneRow")
        XCTAssertLessThanOrEqual(row.frame.maxY, keyboard.frame.minY + 0.5, "\(when): the row \(row.frame) is under the keyboard \(keyboard.frame)")
        // The rows above the text: the tab row only (46 pt under the status bar), not the tab and tool rows.
        let text = item("textdoc.text")
        XCTAssertLessThanOrEqual(text.frame.minY, rowsBottom + 8, "\(when): the text starts at \(text.frame.minY), under a second row")
        // At least three lines of text (about 29 pt each in a text document) between the top and the keyboard row.
        XCTAssertGreaterThanOrEqual(row.frame.minY - max(text.frame.minY, rowsBottom), 3 * 29 + 12,
                                    "\(when): only \(Int(row.frame.minY - text.frame.minY)) pt of text show above the keyboard row")
        for id in ["format", "undo", "redo", "bold", "hideKeyboard"] {
            let b = item("textdoc.phone.\(id)")
            XCTAssertTrue(b.isHittable, "\(when): no \(id) in the keyboard row")
            XCTAssertGreaterThanOrEqual(min(b.frame.width, b.frame.height), 44, "\(when): \(id) is \(b.frame.size)")
            XCTAssertFalse(b.label.isEmpty, "\(when): \(id) has no VoiceOver label")
        }
        if when == "dark" {
            // Returns while typing: the lines stay in view between the top row and the keyboard row.
            text.typeText("\nline two\nline three\nline four\n")
            settle(1.5)
            save("typing-after-lines-\(when)")
            XCTAssertTrue(drawsBetween(top: rowsBottom + 2, bottom: item("textdoc.phoneRow").frame.minY - 2),
                          "\(when): no text shows above the keyboard row after Returns")
        }
        let lines = max(0, (row.frame.minY - text.frame.minY) / 22)
        print("TYPING \(PhoneRun.isLandscape ? "landscape" : "portrait") \(when): text \(Int(text.frame.minY)) to \(Int(row.frame.minY)) (about \(Int(lines)) lines), keyboard top \(Int(keyboard.frame.minY))")
    }

    /// Undo takes the typing back; the row scrolls to the insert tools; Aa opens the format sheet; Hide Keyboard
    /// brings the tool row back.
    private func checkActions() {
        let undo = item("textdoc.phone.undo")
        XCTAssertTrue(undo.isEnabled, "undo is off after typing")
        undo.tap()
        settle(1)
        XCTAssertFalse((item("textdoc.text").value as? String ?? "").contains("zebra"), "undo in the row did not take the typing back")
        let record = item("textdoc.phone.record")
        if !PhoneRun.isLandscape {
            XCTAssertFalse(record.isHittable, "the row did not need to scroll in portrait (record shows)")
        }
        for _ in 0..<3 where !record.isHittable {
            item("textdoc.phoneRow.scroll").swipeLeft()
            settle(0.8)
        }
        XCTAssertTrue(record.isHittable, "the row did not scroll to Record")
        for id in ["table", "image", "record"] {
            let b = item("textdoc.phone.\(id)")
            XCTAssertTrue(b.isHittable && b.isEnabled, "\(id) is not usable in the row")
            XCTAssertGreaterThanOrEqual(min(b.frame.width, b.frame.height), 44, "\(id) is \(b.frame.size)")
        }
        save("typing-after-scrolled-light")
        item("textdoc.phone.image").tap()
        // The picture menu (#571, AttachSources.menu): Photo Library and Choose Picture always; Take Photo and Scan
        // Document only where the device has a camera and the scanner.
        XCTAssertTrue(app.buttons["Photo Library"].waitForExistence(timeout: 5), "Image opened no picture menu")
        XCTAssertTrue(app.buttons["Choose Picture"].exists, "the picture menu has no Choose Picture")
        settle(1)
        save("typing-after-image-menu-light")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        settle(1)
        if app.keyboards.firstMatch.frame.minY >= app.windows.firstMatch.frame.maxY - 100 { type("") }
        item("textdoc.phone.format").tap()
        XCTAssertTrue(item("textdoc.formatSheet").waitForExistence(timeout: 5), "Aa opened no format sheet")
        settle(1)
        save("typing-after-format-sheet-light")
        item("textdoc.formatSheet.close").tap()
        settle(1.5)
        let hide = item("textdoc.phone.hideKeyboard")
        XCTAssertTrue(hide.waitForExistence(timeout: 5), "the keyboard row did not come back after the sheet")
        hide.tap()
        settle(1.5)
        XCTAssertTrue(item("nexus-table").isHittable, "Hide Keyboard did not bring the tool row back")
        if PhoneRun.isLandscape {
            // Landscape at rest: undo and redo in the tool row, no pill over the text.
            for id in ["textdoc.rowUndo", "textdoc.rowRedo"] {
                let b = item(id)
                XCTAssertTrue(b.isHittable, "Hide Keyboard did not bring \(id) into the tool row")
                XCTAssertEqual(b.frame.midY, item("nexus-table").frame.midY, accuracy: 4, "\(id) \(b.frame) is not in the tool row")
                XCTAssertGreaterThanOrEqual(b.frame.minX, item("nexus-content").frame.maxX, "\(id) overlaps the sidebar button")
                XCTAssertLessThanOrEqual(b.frame.maxX, item("nexus-text").frame.minX, "\(id) overlaps Aa")
            }
            XCTAssertFalse(item("editor.undo").isHittable, "the undo pill still floats over the text in landscape")
        } else {
            XCTAssertTrue(item("editor.undo").isHittable, "Hide Keyboard did not bring the undo pill back")
        }
        XCTAssertGreaterThan(top("share").frame.minY, item("editor.tabMenu").frame.maxY - 1, "Share did not go back to the tool row")
        save("typing-after-hidden-light")
    }

    /// A Markdown note while typing: the tool row's buttons join the top row; a drag down puts the keyboard away and
    /// brings the tool row back.
    func testMarkdownNoteBeforeAndAfter() {
        for light in [true, false] {
            let scheme = light ? "light" : "dark"
            for after in [false, true] {
                launch(light: light, extra: ["-NibPhoneTypingRow", after ? "YES" : "NO"], textDocument: false)
                PhoneRun.openNew(item("library.new"))
                XCTAssertTrue(item("library.new.markdownNote").waitForExistence(timeout: 5), "no Markdown Note in New")
                item("library.new.markdownNote").tap()
                let text = item("mdnote.text")
                XCTAssertTrue(text.waitForExistence(timeout: 20), "the note did not open")
                settle(2)
                if !app.keyboards.firstMatch.exists { text.tap(); settle(1) }
                text.typeText("# Typing row\nzebra one two three\nfour\nfive\nsix\n")
                settle(2)
                save("typing-md-\(after ? "after" : "before")-\(scheme)")
                // The lines typed show between the top rows and the keyboard, today's layout and the typing row's (in
                // landscape a Return once scrolled them all out of sight, `MarkdownTextView.scrollRectToVisible`).
                let rowsEnd = max(item("editor.tabMenu").frame.maxY, item("mdnote.share").frame.maxY + 4)
                let textEnd = after ? item("mdnote.phoneRow").frame.minY : app.keyboards.firstMatch.frame.minY
                XCTAssertTrue(drawsBetween(top: rowsEnd + 2, bottom: textEnd - 2),
                              "\(scheme) \(after ? "after" : "before"): no text shows above the keyboard")
                guard after else { continue }
                let window = app.windows.firstMatch.frame
                let keyboard = app.keyboards.firstMatch
                XCTAssertTrue(keyboard.exists && keyboard.frame.minY < window.maxY - 100, "\(scheme): no software keyboard")
                let title = item("editor.tabMenu")
                for id in ["mdnote.panelButton", "mdnote.mode", "mdnote.share"] {
                    let b = item(id)
                    XCTAssertTrue(b.isHittable, "\(scheme): \(id) is not in the top row")
                    XCTAssertEqual(b.frame.midY, title.frame.midY, accuracy: 4, "\(scheme): \(id) \(b.frame) is not level with the title")
                    XCTAssertGreaterThanOrEqual(b.frame.minX, title.frame.maxX - 0.5, "\(scheme): \(id) overlaps the title")
                }
                XCTAssertLessThanOrEqual(text.frame.minY, title.frame.maxY + 8, "\(scheme): the text starts at \(text.frame.minY), under a second row")
                // The row over the keyboard, as the text document's: 44 pt buttons with labels, right above the keyboard.
                let row = item("mdnote.phoneRow")
                XCTAssertTrue(row.exists, "\(scheme): no row over the keyboard")
                // XCUI's keyboard frame starts under the predictive bar (44 pt), as for the text document's row.
                XCTAssertLessThanOrEqual(row.frame.maxY, keyboard.frame.minY + 0.5, "\(scheme): the row \(row.frame) is under the keyboard \(keyboard.frame)")
                XCTAssertGreaterThanOrEqual(row.frame.maxY, keyboard.frame.minY - 50, "\(scheme): the row \(row.frame) floats above the keyboard \(keyboard.frame)")
                // The row's start: Undo, Redo, Internal Link, Embed, Tag.
                for id in ["undo", "redo", "wikilink", "tag", "hideKeyboard"] {
                    let b = item("mdnote.phone.\(id)")
                    XCTAssertTrue(b.isHittable, "\(scheme): no \(id) in the row")
                    XCTAssertGreaterThanOrEqual(min(b.frame.width, b.frame.height), 44, "\(scheme): \(id) is \(b.frame.size)")
                    XCTAssertFalse(b.label.isEmpty, "\(scheme): \(id) has no VoiceOver label")
                }
                print("TYPING md \(PhoneRun.isLandscape ? "landscape" : "portrait") \(scheme): text \(Int(text.frame.minY)) to row \(Int(row.frame.minY)), keyboard \(Int(keyboard.frame.minY))")
                guard light else { continue }
                // Undo and Redo: Command-Z's steps. Undo changes the text, Redo puts it back exactly.
                let typed = text.value as? String ?? ""
                XCTAssertTrue(item("mdnote.phone.undo").isEnabled, "undo is off after typing")
                item("mdnote.phone.undo").tap()
                settle(1)
                let undone = text.value as? String ?? ""
                XCTAssertNotEqual(undone, typed, "Undo in the row changed nothing")
                XCTAssertTrue(item("mdnote.phone.redo").isEnabled, "redo is off after an undo")
                item("mdnote.phone.redo").tap()
                settle(1)
                XCTAssertEqual(text.value as? String ?? "", typed, "Redo did not put the text back")
                // Bold at the caret types its markers (the note's Format > Bold). Since the touch row
                // it comes after the links and Heading: scroll to it.
                for _ in 0..<3 where !item("mdnote.phone.bold").isHittable {
                    item("mdnote.phoneRow.scroll").swipeLeft()
                    settle(0.8)
                }
                item("mdnote.phone.bold").tap()
                settle(1)
                XCTAssertTrue((text.value as? String ?? "").contains("****"), "Bold typed no markers")
                save("typing-md-after-bold-\(scheme)")
                // Plain typing, Undo, typing again, Undo: each Undo takes the last typing back.
                for word in ["hello", "again"] {
                    text.typeText(word)
                    settle(1)
                    XCTAssertTrue(item("mdnote.phone.undo").isEnabled, "undo is off after typing \(word)")
                    item("mdnote.phone.undo").tap()
                    settle(1)
                    XCTAssertFalse((text.value as? String ?? "").contains(word), "Undo in the row left \(word)")
                }
                // The row scrolls sideways to Link.
                let link = item("mdnote.phone.link")
                for _ in 0..<3 where !link.isHittable {
                    item("mdnote.phoneRow.scroll").swipeLeft()
                    settle(0.8)
                }
                XCTAssertTrue(link.isHittable, "the row did not scroll to Link")
                save("typing-md-after-scrolled-\(scheme)")
                item("mdnote.phone.hideKeyboard").tap()
                settle(1.5)
                XCTAssertFalse(row.exists && row.isHittable, "Hide Keyboard left the row")
                XCTAssertGreaterThan(item("mdnote.share").frame.minY, title.frame.maxY - 1, "Hide Keyboard left Share in the top row")
                save("typing-md-after-hidden-keyboard-\(scheme)")
                text.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
                settle(1.5)
                // A drag down the text puts the keyboard away (the note's interactive dismiss).
                let start = text.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15))
                start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: window.height * 0.75)),
                            withVelocity: .fast, thenHoldForDuration: 0.1)
                settle(1.5)
                save("typing-md-after-hidden-\(scheme)")
                XCTAssertGreaterThan(item("mdnote.share").frame.minY, title.frame.maxY - 1, "the keyboard went but Share stayed in the top row")
            }
        }
    }

    /// Today's layout (no flag): after Returns, the caret's line shows whole above the keyboard and the row over it,
    /// in a text document and a Markdown note (a note's caret line sat half under the keyboard in landscape).
    func testCaretLineAboveTheKeyboard() {
        for note in [false, true] {
            let kind = note ? "note" : "textdoc"
            // A text document of plain paragraphs (nothing blue at the margin but the caret).
            launch(light: true, extra: [], textDocument: !note, sample: "sixty")
            let text: XCUIElement
            if note {
                PhoneRun.openNew(item("library.new"))
                XCTAssertTrue(item("library.new.markdownNote").waitForExistence(timeout: 5), "no Markdown Note in New")
                item("library.new.markdownNote").tap()
                text = item("mdnote.text")
                XCTAssertTrue(text.waitForExistence(timeout: 20), "the note did not open")
                settle(2)
                if !app.keyboards.firstMatch.exists { text.tap(); settle(1) }
            } else {
                text = item("textdoc.text")
                // A first tap on a long document may only stop its scroll: tap until the row over the keyboard shows.
                for _ in 0..<3 where !(item("textdoc.phoneRow").exists && item("textdoc.phoneRow").isHittable) { type("") }
                save("caret-textdoc-opened")
                guard item("textdoc.phoneRow").waitForExistence(timeout: 5) else { XCTFail("no row over the keyboard"); continue }
                // The caret on the last line that shows above the row over the keyboard: Returns push it down.
                let row = item("textdoc.phoneRow").frame
                app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
                    .withOffset(CGVector(dx: 60, dy: row.minY - 14)).tap()
                settle(1)
            }
            // The note ends on Returns (the caret on a new empty line); the text document on a long last line, so its
            // caret shows right of the floating undo pill, which covers a line's start in landscape.
            let chunks = note ? ["one\ntwo\nthree\n", "four\nfive\nsix\nseven\n"]
                : ["one\ntwo\nthree and a longer line", "\nfour\nfive\nsix and seven and eight and"]
            for (i, lines) in chunks.enumerated() {
                text.typeText(lines)
                settle(1.5)
                save("caret-\(kind)-\(i)")
                let keyboard = app.keyboards.firstMatch.frame
                let row = item(note ? "mdnote.phoneRow" : "textdoc.phoneRow")
                let bottom = row.exists && row.frame.height > 0 && row.frame.minY < keyboard.minY ? row.frame.minY : keyboard.minY
                guard let caret = caretFrame(above: bottom + 2) else {
                    XCTFail("\(kind) \(i): no caret found above \(Int(bottom))"); continue
                }
                print("CARET \(PhoneRun.isLandscape ? "landscape" : "portrait") \(kind) \(i): \(caret) above \(Int(bottom))")
                XCTAssertGreaterThanOrEqual(caret.height, 14, "\(kind) \(i): the caret shows only \(caret.height) pt (cut by the keyboard at \(bottom))")
                XCTAssertLessThanOrEqual(caret.maxY, bottom + 0.5, "\(kind) \(i): the caret \(caret) reaches under \(bottom)")
            }
        }
    }

    /// The caret (the tint-coloured bar near the text's leading edge) in screen points, from up to six screenshots
    /// (it blinks). Only pixels above `limit` are searched.
    private func caretFrame(above limit: CGFloat) -> CGRect? {
        let window = app.windows.firstMatch.frame
        for _ in 0..<6 {
            guard let image = XCUIScreen.main.screenshot().image.cgImage, let data = image.dataProvider?.data,
                  let bytes = CFDataGetBytePtr(data) else { return nil }
            let turned = window.width > window.height && image.width < image.height
            let scale = CGFloat(max(image.width, image.height)) / max(window.width, window.height)
            let bpr = image.bytesPerRow, bpp = image.bitsPerPixel / 8
            let bgra = image.bitmapInfo.contains(.byteOrder32Little)
            var minY = CGFloat.infinity, maxY = -CGFloat.infinity, minX = CGFloat.infinity, maxX = -CGFloat.infinity
            // Screen x 0 to 380 pt (the leading margin and the first words), from below the status bar down to `limit`.
            for sy in stride(from: CGFloat(40), to: min(limit, window.maxY), by: 1 / scale) {
                for sx in stride(from: CGFloat(0), to: 380, by: 1 / scale) {
                    let (px, py) = turned ? (window.height - sy, sx) : (sx, sy)
                    let x = Int(px * scale), y = Int(py * scale)
                    guard x >= 0, y >= 0, x < image.width, y < image.height else { continue }
                    let i = y * bpr + x * bpp
                    // The channel order from the image (BGRA little-endian or RGBA), so red text (the sample's red
                    // words, in view with the one top row) is not taken for the caret.
                    let r = Int(bytes[i + (bgra ? 2 : 0)]), g = Int(bytes[i + 1]), b = Int(bytes[i + (bgra ? 0 : 2)])
                    guard b > 150, b - g > 70, b - r > 40 else { continue }
                    minY = min(minY, sy); maxY = max(maxY, sy); minX = min(minX, sx); maxX = max(maxX, sx)
                }
            }
            // A caret is a thin bar: narrow and taller than wide.
            if minY.isFinite, maxX - minX < 4, maxY - minY > 4 {
                return CGRect(x: minX, y: minY, width: maxX - minX + 1 / scale, height: maxY - minY + 1 / scale)
            }
            settle(0.3)
        }
        return nil
    }

    // MARK: Helpers

    /// Whether anything but the page's background colour is drawn in the band (screen points) on the leading half.
    private func drawsBetween(top: CGFloat, bottom: CGFloat) -> Bool {
        let window = app.windows.firstMatch.frame
        guard let image = XCUIScreen.main.screenshot().image.cgImage, let data = image.dataProvider?.data,
              let bytes = CFDataGetBytePtr(data) else { return false }
        let landscapeImage = image.width > image.height
        let scale = CGFloat(max(image.width, image.height)) / max(window.width, window.height)
        let bpr = image.bytesPerRow, bpp = image.bitsPerPixel / 8
        // Landscape shots may come turned (portrait pixels): map screen points through the image's own orientation.
        func pixel(_ x: CGFloat, _ y: CGFloat) -> [UInt8] {
            var (px, py) = (x, y)
            if window.width > window.height && !landscapeImage { (px, py) = (window.height - y, x) }
            let i = Int(py * scale) * bpr + Int(px * scale) * bpp
            return [bytes[i], bytes[i + 1], bytes[i + 2]]
        }
        let ref = pixel(window.minX + 4, (top + bottom) / 2)
        for y in stride(from: top, to: bottom, by: 3) {
            for x in stride(from: window.minX + 10, to: window.midX, by: 3) where pixel(x, y) != ref { return true }
        }
        return false
    }

    /// Types in the body (a text document's first heading is its title).
    private func type(_ text: String) {
        let view = item("textdoc.text")
        view.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: PhoneRun.isLandscape ? 0.6 : 0.45)).tap()
        settle(1.2)
        if !text.isEmpty { view.typeText(text) }
        settle(1)
    }

    private func launch(light: Bool, extra: [String], textDocument: Bool = true, sample: String = "mixed") {
        app?.terminate()
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "typing-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                               "-NibAppearance", light ? "light" : "dark", "-libraryViewMode", "grid",
                               "-librarySort", "modified", "-AppleLocale", "en_US", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
                               "-NibCoaches", "off", "-NibNoInkInput", "YES", "-NibPhoneTitleMenu", "YES",
                               "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>", "-editorLassoOptions", "<7b7d>"]
            + (textDocument ? ["-NibAnyInput", "-NibNewTextDoc", "Typing text", "-NibTextSample", sample] : []) + extra
        app.launch()
        let first = textDocument ? "textdoc.text" : "library.new"
        XCTAssertTrue(item(first).waitForExistence(timeout: 30), "\(first) did not appear")
        settle(2)
    }

    /// The editor's button, not the keyboard's key of the same name ("more").
    private func top(_ id: String) -> XCUIElement {
        let all = app.buttons.matching(identifier: id).allElementsBoundByIndex
        return all.min { $0.frame.minY < $1.frame.minY } ?? item(id)
    }

    private func item(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func save(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: shot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        _ = PhoneRun.save(shot, name: name)
    }
}
