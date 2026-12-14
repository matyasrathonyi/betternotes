import XCTest

/// View > Zoom In, Zoom Out and Actual Size with a hardware keyboard on the iPad: the text document's
/// page view zooms with nothing focused and with the caret in the text, and the library's tiles change size.
@MainActor
final class ZoomKeysUITests: XCTestCase {
    private func settle(_ s: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }

    private func waitForValue(_ e: XCUIElement, _ value: String, _ what: String) {
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline, (e.value as? String) != value { settle(0.2) }
        XCTAssertEqual(e.value as? String, value, what)
    }

    func testPageViewZoomKeys() {
        let app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "light", "-NibNewTextDoc", "Zoom keys",
                                "-NibTextSample", "mixed", "-NibTextPageView", "YES"]
        app.launch()
        let text = app.element("textdoc.text")
        XCTAssertTrue(text.waitForExistence(timeout: 30), "text document did not open")
        XCTAssertTrue(app.element("textdoc.pagecheck").waitForExistence(timeout: 60), "the page view never applied its pages")
        let pages = app.element("textdoc.pageScroller")
        waitForValue(pages, "100 percent", "the page view opens at 100 %")
        let before = text.value as? String

        // Nothing focused in the document.
        app.typeKey("=", modifierFlags: .command)
        waitForValue(pages, "125 percent", "Command-= zooms in with nothing focused")
        app.typeKey("-", modifierFlags: .command)
        waitForValue(pages, "100 percent", "Command-minus zooms out with nothing focused")

        // The caret in the text.
        text.tap()
        settle(0.8)
        app.typeKey("-", modifierFlags: .command)
        waitForValue(pages, "80 percent", "Command-minus zooms out with the caret in the text")
        app.typeKey("=", modifierFlags: [.command, .shift])
        waitForValue(pages, "100 percent", "Command-plus zooms in with the caret in the text")
        app.typeKey("=", modifierFlags: .command)
        waitForValue(pages, "125 percent", "Command-= zooms in with the caret in the text")
        app.typeKey("0", modifierFlags: .command)
        waitForValue(pages, "100 percent", "Command-0 goes back to Actual Size")
        XCTAssertEqual(text.value as? String, before, "the zoom keys typed into the document")
    }

    func testLibraryTileSizeKeys() {
        let app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibSeedLibrary", "showcase", "-NibAppearance", "light", "-NibCoaches", "off"]
        app.launch()
        let tile = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'notebook.' AND NOT (identifier ENDSWITH '.menu')")).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 30), "no notebook in the seeded library")
        settle(1)
        let start = tile.frame.width
        func width(after key: String, _ flags: XCUIElement.KeyModifierFlags = .command, expect ratio: CGFloat, _ what: String) {
            app.typeKey(key, modifierFlags: flags)
            let deadline = Date().addingTimeInterval(6)
            while Date() < deadline, abs(tile.frame.width / start - ratio) > 0.03 { settle(0.2) }
            XCTAssertEqual(tile.frame.width / start, ratio, accuracy: 0.03, what)
        }
        width(after: "=", expect: 1.25, "Command-= makes the tiles bigger")
        width(after: "=", expect: 1.5, "Command-= again")
        width(after: "=", expect: 1.5, "the largest size stays")
        width(after: "0", expect: 1, "Command-0 goes back to the default size")
        width(after: "-", expect: 0.875, "Command-minus makes the tiles smaller")
        width(after: "-", expect: 0.75, "Command-minus again")
        width(after: "-", expect: 0.75, "the smallest size stays")
        width(after: "0", expect: 1, "Command-0 again")
    }
}
