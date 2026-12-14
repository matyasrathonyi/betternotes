import XCTest

/// Text documents edited on two devices (FORMAT.md section 11 "Merging", App/TextDocument/TextDocSync.swift). The DEBUG
/// hook `-NibTextRemoteEdit` plays the other device: a coordinated write of `text/document.json` some seconds after the
/// document opens, which is what iCloud's download of another device's save looks like to the open editor.
@MainActor
final class TextSyncUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    private func open(_ mode: String, extra: [String] = []) {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "light", "-NibNewTextDoc", "Sync",
                                "-NibTextPanel", "caretEnd", "-NibTextRemoteEdit", mode, "-NibTextRemoteDelay", "8"] + extra + TextMode.args
        app.launch()
        XCTAssertTrue(app.element("textdoc.text").waitForExistence(timeout: 20), "text document did not open")
        sleep(2)  // the caret and keyboard of `caretEnd`
    }

    private var text: String { app.element("textdoc.text").value as? String ?? "" }
    private var debug: String { app.element("textdoc.debug").label }

    private func waitForText(_ fragment: String, timeout: TimeInterval = 20) {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if text.contains(fragment) { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        XCTFail("\(fragment) did not appear; text ends \(String(text.suffix(200)).debugDescription); debug \(debug)")
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    /// The other device adds a paragraph while this one types at the end: both show, without a reopen and without a
    /// conflict, and typing goes on where the caret was.
    func testAnotherDevicesParagraphAppearsAndTypingGoesOn() {
        open("other")
        app.typeText("Typed here")
        waitForText("Written on another device")
        XCTAssertTrue(text.contains("Typed here"), text)
        XCTAssertTrue(debug.contains("conflicts=0"), debug)
        app.typeText(" and more")
        XCTAssertTrue(text.contains("Typed here and more"), "the caret moved: \(String(text.suffix(200)).debugDescription)")
        shot("text-sync-other-paragraph")
    }

    /// The escape hatch `-NibTextMergeOff YES` (TextMergeSwitch): the open document does not follow the other device's
    /// write, and typing goes on.
    func testMergeOffKeepsTheOldBehaviour() {
        open("other", extra: ["-NibTextMergeOff", "YES"])
        app.typeText("Typed here")
        // The other device's write happens (the debug hook says so), and the editor does not follow it.
        var wrote = false
        let end = Date().addingTimeInterval(16)
        while Date() < end {
            if debug.contains("remote: wrote=1") { wrote = true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        XCTAssertTrue(wrote, "the other device's write did not happen: \(debug)")
        XCTAssertFalse(text.contains("Written on another device"), "merged with merging off: \(String(text.suffix(200)).debugDescription)")
        XCTAssertFalse(debug.contains("sync: merged"), debug)
        app.typeText(" and more")
        XCTAssertTrue(text.contains("Typed here and more"), String(text.suffix(200)).debugDescription)
        // The next save writes ours and keeps the other device's version beside it.
        let saved = Date().addingTimeInterval(10)
        while Date() < saved, !debug.contains("save: theirs kept beside") { RunLoop.current.run(until: Date().addingTimeInterval(0.25)) }
        XCTAssertTrue(debug.contains("save: theirs kept beside"), debug)
    }

    /// Both devices edit the last paragraph: both versions stay, the other device's marked as a conflict copy.
    func testTheSameParagraphOnBothDevicesKeepsBoth() {
        open("same")
        app.typeText(" typed here")
        waitForText("(edited on another device)")
        XCTAssertTrue(text.contains("typed here"), text)
        XCTAssertTrue(debug.contains("conflicts=1"), debug)
        shot("text-sync-same-paragraph")
    }
}
