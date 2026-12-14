import XCTest

/// Page view by default, pageless as the document's option.
/// A new document opens on sheets with no launch argument; Page Setup's Pages / Pageless
/// choice switches it at once, undo takes it back, and the choice is saved with the document. On a phone the choice
/// shows disabled under one line. Screenshots go to `NIB_SHOT_DIR` when set.
@MainActor
final class TextPagelessUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    private var shotDirectory: URL? {
        ProcessInfo.processInfo.environment["NIB_SHOT_DIR"].map { URL(filePath: $0, directoryHint: .isDirectory) }
    }

    private func save(_ name: String, text: String? = nil) {
        let shot = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: shot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = shotDirectory else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: dir.appending(path: "\(name).png"))
        if let text { try? Data(text.utf8).write(to: dir.appending(path: "\(name).txt")) }
    }

    /// Waits until the open document shows `mode` ("pages" or "pageless", `textdoc.pagemode`).
    private func waitForMode(_ mode: String, timeout: TimeInterval = 30) {
        let probe = app.element("textdoc.pagemode")
        let shown = expectation(for: NSPredicate(format: "label == %@", mode), evaluatedWith: probe)
        wait(for: [shown], timeout: timeout)
    }

    /// The page check once it has a report for the current sheets ("pages 5/5 ... pageMismatch 0 ...").
    private func pageCheck(timeout: TimeInterval = 60) -> String {
        let check = app.element("textdoc.pagecheck")
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if check.exists, check.label.contains("pages ") { return check.label }
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        }
        return check.exists ? check.label : ""
    }

    private func openPageSetup() {
        app.element("more").tap()
        let row = app.element("textdoc.more.pageSetup")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "More did not open")
        row.tap()
        XCTAssertTrue(app.element("textdoc.pageSetup").waitForExistence(timeout: 5), "Page Setup did not open")
        sleep(1)
    }

    private func closePopover() {
        let dismiss = app.otherElements["PopoverDismissRegion"].firstMatch
        if dismiss.exists { dismiss.tap() } else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.9)).tap() }
        sleep(1)
    }

    private func pick(_ segment: String) {
        let mode = app.element("textdoc.pageSetup.mode")
        XCTAssertTrue(mode.waitForExistence(timeout: 5), "no Pages / Pageless choice")
        mode.buttons[segment].tap()
    }

    func testNewDocumentIsInPageViewAndSwitchesToPagelessAndBack() {
        app = XCUIApplication.freshLibrary()
        // No -NibTextPageView: the document's own choice decides.
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "light", "-NibNewTextDoc", "Pageless check",
                                "-NibTextSample", "mixed", "-NibTextPageOverlay", "NO"]
        app.launch()
        XCTAssertTrue(app.element("textdoc.text").waitForExistence(timeout: 30), "text document did not open")
        waitForMode("pages")
        let first = pageCheck()
        XCTAssertTrue(first.contains("pageMismatch 0"), first)
        XCTAssertTrue(app.element("textdoc.sheets").exists, "a new document opened without sheets")
        save("1-default-pages", text: first)

        openPageSetup()
        XCTAssertTrue(app.element("textdoc.pageSetup.paper").exists, "page view's panel has no paper row")
        save("2-panel-pages")
        pick("Pageless")
        waitForMode("pageless")
        sleep(1)
        XCTAssertFalse(app.element("textdoc.pageSetup.paper").exists, "pageless still shows the paper row")
        XCTAssertFalse(app.element("textdoc.pageSetup.margin.top").exists, "pageless still shows the margins")
        XCTAssertTrue(app.element("textdoc.pageSetup.modeNote").exists, "pageless has no note")
        save("3-panel-pageless")
        closePopover()
        XCTAssertFalse(app.element("textdoc.sheets").exists, "pageless still shows sheets")
        save("4-doc-pageless")

        // One undo step each way.
        app.element("editor.undo").tap()
        waitForMode("pages")
        app.element("editor.redo").tap()
        waitForMode("pageless")

        // Saved with the document.
        sleep(3)
        app.terminate()
        app.launch()
        XCTAssertTrue(app.element("textdoc.text").waitForExistence(timeout: 30), "document did not reopen")
        waitForMode("pageless")
        sleep(2)
        save("5-pageless-after-relaunch")

        // Back to Pages: the same sheets, and the editor and paginator still agree.
        openPageSetup()
        pick("Pages")
        waitForMode("pages")
        XCTAssertTrue(app.element("textdoc.pageSetup.paper").waitForExistence(timeout: 5), "Pages did not bring the paper row back")
        closePopover()
        let back = pageCheck()
        XCTAssertTrue(back.contains("pageMismatch 0") && back.contains("offsetMismatch 0"), back)
        save("6-back-to-pages", text: back)

        // The launch argument still overrides the document's choice (tests name the mode they mean).
        sleep(3)
        app.terminate()
        app.launchArguments += ["-NibTextPageView", "NO"]
        app.launch()
        XCTAssertTrue(app.element("textdoc.text").waitForExistence(timeout: 30), "document did not reopen")
        waitForMode("pageless")
    }

    /// The pageless panel in dark mode and at the largest text size: the note whole, inside the panel.
    func testPagelessPanelDarkAndLargestText() {
        for (appearance, size) in [("dark", "UICTContentSizeCategoryL"), ("light", "UICTContentSizeCategoryAccessibilityXXXL")] {
            app = XCUIApplication.freshLibrary()
            app.launchArguments += ["-NibAnyInput", "-NibAppearance", appearance, "-NibNewTextDoc", "Pageless \(appearance)",
                                    "-NibTextSample", "mixed", "-NibTextPageOverlay", "NO",
                                    "-UIPreferredContentSizeCategoryName", size]
            app.launch()
            waitForMode("pages")
            openPageSetup()
            pick("Pageless")
            waitForMode("pageless")
            sleep(1)
            let name = size.replacingOccurrences(of: "UICTContentSizeCategory", with: "")
            save("panel-pageless-\(appearance)-\(name)")
            let panel = app.element("textdoc.pageSetup").frame
            let note = app.element("textdoc.pageSetup.modeNote").frame
            XCTAssertTrue(panel.insetBy(dx: -1, dy: -1).contains(note), "note \(note) outside \(panel)")
            app.terminate()
        }
    }

    /// iPhone: every document is pageless; Page Setup shows the document's choice
    /// disabled under "Page view is on iPad and Mac."
    func testPhoneShowsTheChoiceDisabled() throws {
        try XCTSkipUnless(PhoneRun.isPhone, "iPhone only")
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "light", "-NibNewTextDoc", "Phone pageless",
                                "-NibTextSample", "mixed", "-NibCoaches", "off"]
        app.launch()
        XCTAssertTrue(app.element("textdoc.text").waitForExistence(timeout: 30), "text document did not open")
        waitForMode("pageless")
        XCTAssertFalse(app.element("textdoc.sheets").exists, "sheets on a phone")
        openPageSetup()
        let mode = app.element("textdoc.pageSetup.mode")
        XCTAssertTrue(mode.waitForExistence(timeout: 5))
        sleep(1)
        save("phone-panel")
        // XCUITest reports a disabled segmented control's segments as enabled; the tap below shows it is not.
        XCTAssertTrue(mode.buttons["Pages"].isSelected, "a new document's choice is Pages")
        let note = app.element("textdoc.pageSetup.modeNote")
        XCTAssertTrue(note.exists, "no note under the choice")
        let line = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Page view is on iPad and Mac"))
        XCTAssertTrue(line.firstMatch.exists, "the phone line is missing")
        // Tapping the disabled Pageless does nothing: the document stays as stored.
        mode.buttons["Pageless"].tap()
        sleep(1)
        XCTAssertTrue(mode.buttons["Pages"].isSelected, "a phone changed the document's choice")
    }
}
