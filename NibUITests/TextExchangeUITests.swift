import XCTest

/// Markdown and Word in and out of text documents (App/TextDocument/TextDocExchange.swift,
/// App/Library/LibraryStore+TextImport.swift). Export: the Share menu lists both next to PDF and each hands a file to
/// the share sheet. Import: a Word file and a Markdown file with an image beside it each open as a text document.
/// Screenshots go to `NIB_SHOT_DIR` when set.
@MainActor
final class TextExchangeUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    private func save(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: shot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"].map({ URL(filePath: $0, directoryHint: .isDirectory) })
        else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: dir.appending(path: "\(name).png"))
    }

    private func closeShareSheet() {
        let sheet = app.otherElements["ActivityListView"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), "the share sheet did not open")
        let close = app.buttons["Close"].firstMatch
        if close.exists { close.tap() } else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.05)).tap() }
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 10), "the share sheet did not close")
    }

    func testShareMenuExportsMarkdownAndWord() {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "light", "-NibNewTextDoc", "Exchange check"] + TextMode.args
        app.launch()
        XCTAssertTrue(app.element("textdoc.text").waitForExistence(timeout: 60), "text document did not open")
        app.element("share").tap()
        let word = app.buttons["Export as Word"].firstMatch
        XCTAssertTrue(word.waitForExistence(timeout: 5), "Export as Word is not in the Share menu")
        XCTAssertTrue(app.buttons["Export as Markdown"].firstMatch.exists, "Export as Markdown is not in the Share menu")
        XCTAssertTrue(app.buttons["Export as PDF"].firstMatch.exists, "Export as PDF went missing")
        save("textexchange-share-menu")
        word.tap()
        save("textexchange-share-word")
        closeShareSheet()
        app.element("share").tap()
        let markdown = app.buttons["Export as Markdown"].firstMatch
        XCTAssertTrue(markdown.waitForExistence(timeout: 5))
        markdown.tap()
        closeShareSheet()
    }

    func testWordAndMarkdownFilesOpenAsTextDocuments() throws {
        let fixtures = try NibRepo.path("NibKit/Tests/NibTextExchangeTests/Fixtures")
        for (file, shot) in [("exchange-sample.docx", "textexchange-imported-word"), ("exchange-sample.md", "textexchange-imported-markdown")] {
            app = XCUIApplication.freshLibrary()
            app.launchArguments += ["-NibAnyInput", "-NibAppearance", "light", "-NibImportText", fixtures + "/" + file] + TextMode.args
            app.launch()
            let body = app.element("textdoc.text")
            XCTAssertTrue(body.waitForExistence(timeout: 60), "\(file) did not open as a text document")
            let text = body.value as? String ?? ""
            for expected in ["Sample document", "First heading", "Nested bullet", "Open task", "let x = 1"] {
                XCTAssertTrue(text.contains(expected), "\(file): \(expected) is missing from the document")
            }
            save(shot)
            app.terminate()
        }
    }
}
