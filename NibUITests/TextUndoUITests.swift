import XCTest

/// Undo in a text document with a hardware keyboard (Cmd-Z): it steps back through every typed change, in Editing over
/// a Return and in Suggesting through each suggested keystroke. UIKit empties the text view's undo manager when the
/// app edits the text itself (`keepingUndo`, TextMarkdownTyping.swift): Undo then took back one step and stopped.
@MainActor
final class TextUndoUITests: XCTestCase {
    var app: XCUIApplication!
    private var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = isPhone ? .portrait : .landscapeLeft
    }

    override func tearDown() async throws { app?.terminate() }

    private func settle(_ s: TimeInterval = 0.8) { Thread.sleep(forTimeInterval: s) }
    private var text: String { app.element("textdoc.text").value as? String ?? "" }

    private func setMode(_ title: String) {
        app.element("textdoc.modeButton").tap()
        let b = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        XCTAssertTrue(b.waitForExistence(timeout: 5), "no \(title) in the mode menu")
        b.tap()
        settle()
    }

    /// A sample document with the caret right after "organelles" in its first paragraph.
    private func open() -> XCUIElement {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "light", "-NibNewTextDoc", "Undo Doc",
                                "-NibTextPanel", "select:organelles"] + TextMode.args
        app.launch()
        let textView = app.element("textdoc.text")
        XCTAssertTrue(textView.waitForExistence(timeout: 30), "text document did not open")
        settle(1.5)
        textView.typeKey(.rightArrow, modifierFlags: [])
        settle(0.5)
        return textView
    }

    /// One character per call (a string in one call can arrive as one insertion), each its own change.
    private func type(_ s: String, into view: XCUIElement) {
        for ch in s {
            view.typeText(String(ch))
            settle(0.6)
        }
    }

    private func undo(_ view: XCUIElement) {
        view.typeKey("z", modifierFlags: .command)
        settle()
    }

    func testUndoStepsBackOverAReturn() throws {
        try XCTSkipIf(isPhone, "a hardware keyboard check for the iPad")
        let view = open()
        let before = text
        type("ab", into: view)
        view.typeText("\n")
        settle(0.6)
        type("cd", into: view)
        XCTAssertTrue(text.contains("organellesab\ncd"), "typing did not land: \(text)")
        for _ in 0 ..< 6 where text != before { undo(view) }
        XCTAssertEqual(text, before, "Undo did not step back through the Return and the typing before it")
    }

    func testUndoStepsBackThroughSuggestedTyping() throws {
        try XCTSkipIf(isPhone, "a hardware keyboard check for the iPad")
        let view = open()
        let before = text
        // The mode menu leaves the caret and the keyboard focus where they were (TextSuggestionsUITests).
        setMode("Suggesting")
        type("xyz", into: view)
        XCTAssertTrue(text.contains("organellesxyz"), "suggested typing did not land: \(text)")
        undo(view)
        XCTAssertTrue(text.contains("organellesxy") && !text.contains("organellesxyz"), "first Undo: \(text)")
        undo(view)
        XCTAssertTrue(text.contains("organellesx") && !text.contains("organellesxy"), "second Undo: \(text)")
        undo(view)
        XCTAssertEqual(text, before, "third Undo did not take back the first suggested keystroke")
    }
}
