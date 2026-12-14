import XCTest

/// Headers and footers in the page view: a tap in a sheet's top or bottom margin opens the band editor, the text and
/// the page number and count fields show on every sheet, Different First Page leaves page 1 without the footer, and
/// it all survives a relaunch. Screenshots go to `NIB_SHOT_DIR` when set.
@MainActor
final class TextPageBandsUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    private func save(_ name: String, text: String? = nil) {
        let shot = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: shot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"].map({ URL(filePath: $0, directoryHint: .isDirectory) })
        else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: dir.appending(path: "\(name).png"))
        if let text { try? Data(text.utf8).write(to: dir.appending(path: "\(name).txt")) }
    }

    private func bandLabels(_ id: String) -> [String] {
        app.descendants(matching: .any).matching(identifier: id).allElementsBoundByIndex.map(\.label)
    }

    /// A point in the first sheet's top margin (its header), with the document scrolled to the top.
    private func firstSheetHeader() -> XCUICoordinate {
        // The sheet starts 24 pt under the text view's top.
        app.element("textdoc.text").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: 24 + 40))
    }

    private func menuItem(_ title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    }

    func testHeaderAndFooterWithPageNumbers() {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "light", "-NibNewTextDoc", "Bands check",
                                "-NibTextSample", "mixed", "-NibTextPageView", "YES", "-NibTextPageOverlay", "NO"]
        app.launch()
        XCTAssertTrue(app.element("textdoc.pagecheck").waitForExistence(timeout: 60), "the page view never applied its pages")
        sleep(1)

        // Header: typed, centred.
        firstSheetHeader().tap()
        let band = app.element("textdoc.band.text")
        XCTAssertTrue(band.waitForExistence(timeout: 5), "the header editor did not open")
        band.typeText("Course notes")
        app.element("textdoc.band.align.center").tap()
        save("header-editing")
        app.element("textdoc.band.done").tap()
        XCTAssertFalse(band.waitForExistence(timeout: 1))
        // Done leaves the body alone: no caret in it, no keyboard.
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3), "the keyboard stayed up after Done")
        XCTAssertTrue(bandLabels("textdoc.band.header").contains("Course notes"), "\(bandLabels("textdoc.band.header"))")

        // Footer: "{page} of {pages}", right aligned. The first sheet's top is 36 pt above its header band.
        sleep(1)
        let header = app.descendants(matching: .any).matching(identifier: "textdoc.band.header").firstMatch.frame
        save("before-footer-tap")
        let footerPoint = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: header.midX, dy: header.minY - 36 + 842 - 30))
        footerPoint.tap()
        XCTAssertTrue(band.waitForExistence(timeout: 5), "the footer editor did not open")
        sleep(1)
        save("footer-open", text: app.element("textdoc.debug").label)
        XCTAssertTrue(app.element("textdoc.band.insert").isHittable,
                      "bar at \(app.element("textdoc.band.insert").frame), text at \(band.frame), debug: \(app.element("textdoc.debug").label)")
        app.element("textdoc.band.insert").tap()
        menuItem("Page Number").tap()
        band.typeText(" of ")
        app.element("textdoc.band.insert").tap()
        menuItem("Page Count").tap()
        app.element("textdoc.band.align.right").tap()
        save("footer-editing")
        app.element("textdoc.band.done").tap()
        sleep(2)
        let footers = bandLabels("textdoc.band.footer")
        let pages = footers.count
        XCTAssertGreaterThan(pages, 1, "\(footers)")
        XCTAssertEqual(footers.first, "1 of \(pages)")
        XCTAssertTrue(footers.contains("2 of \(pages)"), "\(footers)")
        save("page1-bands", text: app.element("textdoc.pagecheck").label)

        // Different first page: page 1 loses the footer and header, the others keep them. The footer editor
        // scrolled the document, so the tap goes to page 1's footer where it is now.
        let footer1 = app.descendants(matching: .any).matching(identifier: "textdoc.band.footer").firstMatch.frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: footer1.midX, dy: footer1.midY)).tap()
        XCTAssertTrue(band.waitForExistence(timeout: 5))
        app.element("textdoc.band.options").tap()
        menuItem("Different First Page").tap()
        sleep(1)
        if band.exists { app.element("textdoc.band.done").tap() }
        sleep(2)
        let after = bandLabels("textdoc.band.footer")
        XCTAssertFalse(after.contains("1 of \(pages)"), "\(after)")
        XCTAssertTrue(after.contains("2 of \(pages)"), "\(after)")
        XCTAssertFalse(bandLabels("textdoc.band.header").isEmpty, "later pages keep the header")
        let report = app.element("textdoc.pagecheck").label
        XCTAssertTrue(report.contains("pageMismatch 0"), report)
        app.element("textdoc.text").swipeUp(velocity: .slow)
        sleep(1)
        save("page2-bands", text: report)

        // Saved with the document.
        sleep(2)
        app.terminate()
        app.launch()
        XCTAssertTrue(app.element("textdoc.pagecheck").waitForExistence(timeout: 60))
        sleep(2)
        let reopened = bandLabels("textdoc.band.footer")
        XCTAssertTrue(reopened.contains("2 of \(pages)"), "\(reopened)")
        XCTAssertFalse(reopened.contains("1 of \(pages)"), "\(reopened)")
        save("after-relaunch")
    }

    /// Header text and a Page Setup change made while the header editor is open are two undo steps: one Undo takes
    /// back the setup change only, a second the header text (one group used to take back both).
    func testHeaderTextAndDifferentFirstPageUndoAsTwoSteps() {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "light", "-NibNewTextDoc", "Band undo",
                                "-NibTextSample", "mixed", "-NibTextPageView", "YES", "-NibTextPageOverlay", "NO"]
        app.launch()
        XCTAssertTrue(app.element("textdoc.pagecheck").waitForExistence(timeout: 60), "the page view never applied its pages")
        sleep(1)
        firstSheetHeader().tap()
        let band = app.element("textdoc.band.text")
        XCTAssertTrue(band.waitForExistence(timeout: 5), "the header editor did not open")
        band.typeText("Course notes")
        app.element("textdoc.band.options").tap()
        menuItem("Different First Page").tap()
        sleep(1)
        if band.exists { app.element("textdoc.band.done").tap() }
        sleep(1)
        let headed = bandLabels("textdoc.band.header").filter { $0 == "Course notes" }.count
        let sheets = bandLabels("textdoc.band.footer").count + bandLabels("textdoc.band.header").count
        save("band-undo-0-first-page", text: "\(bandLabels("textdoc.band.header"))")
        XCTAssertGreaterThan(headed, 0, "later sheets show the header: \(bandLabels("textdoc.band.header"))")

        app.element("editor.undo").tap()
        sleep(1)
        let afterOne = bandLabels("textdoc.band.header")
        save("band-undo-1", text: "\(afterOne)")
        XCTAssertEqual(afterOne.filter { $0 == "Course notes" }.count, headed + 1,
                       "one Undo takes back Different First Page only (sheet 1 shows the header again): \(afterOne), sheets \(sheets)")

        app.element("editor.undo").tap()
        sleep(1)
        let afterTwo = bandLabels("textdoc.band.header")
        save("band-undo-2", text: "\(afterTwo)")
        XCTAssertFalse(afterTwo.contains("Course notes"), "a second Undo takes back the header text: \(afterTwo)")
    }

    /// Header text, then Pageless from Page Setup with the header still open (closing the band
    /// for the switch used to register its step unseen, in the switch's group): one Undo goes back to pages with the header,
    /// a second takes the header text back. The document's own choice decides the view (no `-NibTextPageView`).
    func testHeaderTextAndPagelessUndoAsTwoSteps() {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "light", "-NibNewTextDoc", "Band pageless",
                                "-NibTextSample", "mixed", "-NibTextPageOverlay", "NO"]
        app.launch()
        XCTAssertTrue(app.element("textdoc.pagecheck").waitForExistence(timeout: 60), "the page view never applied its pages")
        sleep(1)
        firstSheetHeader().tap()
        let band = app.element("textdoc.band.text")
        XCTAssertTrue(band.waitForExistence(timeout: 5), "the header editor did not open")
        band.typeText("Course notes")
        // The toolbar's More button (the keyboard's numbers key is also identified "more").
        app.buttons.matching(identifier: "more").firstMatch.tap()
        let pageSetup = app.element("textdoc.more.pageSetup")
        XCTAssertTrue(pageSetup.waitForExistence(timeout: 5), "the More menu has no Page Setup")
        pageSetup.tap()
        XCTAssertTrue(app.element("textdoc.pageSetup").waitForExistence(timeout: 5))
        XCTAssertTrue(band.exists, "the header editor stays open under Page Setup")
        app.element("textdoc.pageSetup.mode").buttons["Pageless"].tap()
        sleep(1)
        let dismiss = app.otherElements["PopoverDismissRegion"].firstMatch
        if dismiss.exists { dismiss.tap() }
        sleep(1)
        XCTAssertTrue(bandLabels("textdoc.band.header").isEmpty, "pageless shows no headers: \(bandLabels("textdoc.band.header"))")
        save("band-pageless-0")

        app.element("editor.undo").tap()
        XCTAssertTrue(app.element("textdoc.pagecheck").waitForExistence(timeout: 10), "one Undo goes back to pages")
        sleep(2)
        let afterOne = bandLabels("textdoc.band.header")
        save("band-pageless-1", text: "\(afterOne)")
        XCTAssertTrue(afterOne.contains("Course notes"), "one Undo takes back Pageless only, the header stays: \(afterOne)")

        app.element("editor.undo").tap()
        sleep(1)
        let afterTwo = bandLabels("textdoc.band.header")
        save("band-pageless-2", text: "\(afterTwo)")
        XCTAssertFalse(afterTwo.contains("Course notes"), "a second Undo takes back the header text: \(afterTwo)")
    }

    func testPageNumbersFromPageSetupInDark() {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "dark", "-NibNewTextDoc", "Bands dark",
                                "-NibTextSample", "mixed", "-NibTextPageView", "YES", "-NibTextPageOverlay", "NO"]
        app.launch()
        XCTAssertTrue(app.element("textdoc.pagecheck").waitForExistence(timeout: 60))
        app.element("more").tap()
        app.element("textdoc.more.pageSetup").tap()
        XCTAssertTrue(app.element("textdoc.pageSetup").waitForExistence(timeout: 5))
        app.element("textdoc.pageSetup.pageNumbers").tap()
        menuItem("Bottom Center").tap()
        sleep(1)
        save("dark-page-setup-panel")
        let dismiss = app.otherElements["PopoverDismissRegion"].firstMatch
        if dismiss.exists { dismiss.tap() }
        sleep(2)
        XCTAssertEqual(bandLabels("textdoc.band.footer").first, "1")
        save("dark-page1")
    }
}
