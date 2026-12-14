import XCTest

/// Print for every kind: Share > Print (in a bar too narrow for Share, More's Print row) brings up the system print UI
/// for a notebook, a whiteboard, a Document, a Hybrid Document and a Markdown note. Runs on the iPad (`test 11`) and
/// the iPhone (`test phone`); each test cancels the print UI, nothing is sent to a printer.
@MainActor
final class PrintUITests: XCTestCase {
    var app: XCUIApplication!
    var root: URL!

    override func setUp() async throws {
        continueAfterFailure = false
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        root = URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
            .appending(path: "print-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    override func tearDown() async throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private func launch(_ extra: [String]) {
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", root.path, "-libraryViewMode", "grid", "-librarySort", "modified",
                               "-NibAnyInput", "-NibAppearance", "light", "-NibCoaches", "off",
                               "-AppleLocale", "en_US", "-AppleLanguages", "(en)"] + extra
        app.launch()
    }

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func settle(_ seconds: TimeInterval) {
        _ = XCTWaiter().wait(for: [XCTestExpectation(description: "settle")], timeout: seconds)
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = (UIDevice.current.userInterfaceIdiom == .phone ? "phone-" : "ipad-") + name
        a.lifetime = .keepAlways
        add(a)
    }

    /// Opens Share (`share`), or More when the bar folded Share into it (`more`, then `moreRow`), and taps `item`
    /// and the items after it.
    private func choosePrint(share: String, items: [String], more: String = "editor.more", moreItems: [String]) {
        let button = element(share)
        XCTAssertTrue(button.waitForExistence(timeout: 30) || element(more).waitForExistence(timeout: 5), "the editor did not open")
        settle(1.5)
        let path: [String]
        if button.exists && button.isHittable {
            button.tap()
            path = items
        } else {
            element(more).tap()
            path = moreItems
        }
        for id in path {
            let row = element(id)
            XCTAssertTrue(row.waitForExistence(timeout: 8), "no \(id)")
            for _ in 0..<10 where !row.isHittable { app.swipeUp() }
            row.tap()
        }
    }

    /// The system print options (a popover from Share on the iPad, a sheet on the iPhone).
    private func printUIShows() -> Bool {
        let end = Date().addingTimeInterval(30)
        while Date() < end {
            if app.navigationBars["Print Options"].exists || app.staticTexts["Print Options"].exists
                || app.staticTexts["Printer"].exists || app.buttons["Printer"].exists { return true }
            settle(0.3)
        }
        return false
    }

    private func closePrintUI() {
        let cancel = app.navigationBars.buttons["Cancel"].firstMatch
        if cancel.exists { cancel.tap() } else {
            app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.7)).tap()
        }
        settle(1)
        XCTAssertFalse(app.navigationBars["Print Options"].exists, "the print UI did not close")
    }

    private func checkPrint(_ name: String) {
        XCTAssertTrue(printUIShows(), "\(name): Print did not bring up the print UI")
        shot("print-\(name)")
        closePrintUI()
    }

    func testNotebookPrints() {
        launch(["-NibSeedLibrary", "showcase", "-NibOpenNotebook", "Biology"])
        choosePrint(share: "editor.share", items: ["share.print", "share.print.all"],
                    moreItems: ["more.share", "share.print.all"])
        checkPrint("notebook")
    }

    func testWhiteboardPrints() {
        launch(["-NibNewWhiteboard", "Print Board", "-NibBoardSample"])
        choosePrint(share: "editor.share", items: ["share.print"], moreItems: ["more.print"])
        checkPrint("whiteboard")
    }

    func testDocumentPrints() {
        launch(["-NibNewTextDoc", "Print Doc"])
        choosePrint(share: "share", items: ["share.print"], more: "more", moreItems: ["share.print"])
        checkPrint("document")
    }

    func testHybridDocumentPrints() {
        launch(["-NibNewTextDoc", "Print Hybrid", "-NibHybridTextDoc"])
        choosePrint(share: "share", items: ["share.print"], more: "more", moreItems: ["share.print"])
        checkPrint("hybrid")
    }

    func testMarkdownNotePrints() throws {
        let documents = root.appending(path: "Documents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try Data("# Print sample\n\nSome **bold** text and a list:\n\n- one\n- two\n".utf8)
            .write(to: documents.appending(path: "Print Note.md"))
        launch([])
        let tile = element("notebook.Print Note")
        XCTAssertTrue(tile.waitForExistence(timeout: 30), "the library did not show the note")
        tile.tap()
        XCTAssertTrue(element("mdnote.text").waitForExistence(timeout: 20), "the note did not open")
        choosePrint(share: "mdnote.share", items: ["share.print"], more: "mdnote.share", moreItems: ["share.print"])
        checkPrint("markdown")
    }
}
