import XCTest

/// Page Setup for text documents (More > Page Setup): paper, orientation and margins change the page view's sheets at
/// once, undo takes a change back, and the setup is saved with the document. Screenshots go to `NIB_SHOT_DIR` when set.
@MainActor
final class TextPageSetupUITests: XCTestCase {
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

    /// The paginator's page count in the check report ("pages 5/5 ...").
    private func pages(_ report: String) -> Int? {
        guard let r = report.range(of: #"pages (\d+)/"#, options: .regularExpression) else { return nil }
        return Int(report[r].dropFirst(6).dropLast())
    }

    /// Waits until the check report has a page count other than `old` and returns the report.
    private func waitForPages(other old: Int?, equal want: Int? = nil, timeout: TimeInterval = 30) -> String {
        let check = app.element("textdoc.pagecheck")
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if check.exists, let n = pages(check.label), n != old, want == nil || n == want { return check.label }
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        }
        return check.exists ? check.label : ""
    }

    /// The page count once the report has stopped changing for two seconds (several quick changes each paginate).
    private func settledPages(timeout: TimeInterval = 30) -> String {
        let check = app.element("textdoc.pagecheck")
        var last = check.label, since = Date()
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
            let now = check.label
            if now != last { last = now; since = Date() } else if Date().timeIntervalSince(since) > 2 { break }
        }
        return last
    }

    private func openPageSetup() {
        app.element("more").tap()
        let row = app.element("textdoc.more.pageSetup")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "More did not open")
        row.tap()
        XCTAssertTrue(app.element("textdoc.pageSetup").waitForExistence(timeout: 5), "Page Setup did not open")
    }

    private func closePopover() {
        let dismiss = app.otherElements["PopoverDismissRegion"].firstMatch
        if dismiss.exists { dismiss.tap() } else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.9)).tap() }
        sleep(1)
    }

    func testPageSetupChangesTheSheetsAndIsSaved() {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "light", "-NibNewTextDoc", "Page setup check",
                                "-NibTextSample", "mixed", "-NibTextPageView", "YES", "-NibTextPageOverlay", "NO"]
        app.launch()
        let check = app.element("textdoc.pagecheck")
        XCTAssertTrue(check.waitForExistence(timeout: 60), "the page view never applied its pages")
        let a4 = waitForPages(other: nil)
        let a4Pages = pages(a4)
        save("a4-default", text: a4)

        // A5: smaller sheets, more pages.
        openPageSetup()
        save("panel")
        app.element("textdoc.pageSetup.paper").tap()
        let a5Item = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'A5'")).firstMatch
        XCTAssertTrue(a5Item.waitForExistence(timeout: 5), "the paper menu did not open")
        a5Item.tap()
        let a5 = waitForPages(other: a4Pages)
        let a5Pages = pages(a5)
        XCTAssertGreaterThan(a5Pages ?? 0, a4Pages ?? 0, a5)
        save("panel-a5")

        // Wider side margins: 2 steps more on the left and right.
        for side in ["left", "right"] {
            let inc = app.element("textdoc.pageSetup.margin.\(side)").buttons["Increment"]
            XCTAssertTrue(inc.waitForExistence(timeout: 5))
            inc.tap(); inc.tap()
        }
        _ = waitForPages(other: a5Pages)
        let narrow = settledPages()
        let narrowPages = pages(narrow)
        closePopover()
        save("a5-wide-margins", text: narrow)
        XCTAssertTrue(narrow.contains("pageMismatch 0"), narrow)

        // Landscape A5 (595 pt wide, fits the portrait 11 inch screen).
        openPageSetup()
        app.element("textdoc.pageSetup.orientation").buttons["Landscape"].tap()
        _ = waitForPages(other: narrowPages)
        let landscape = settledPages()
        let landscapePages = pages(landscape)
        closePopover()
        save("a5-landscape", text: landscape)
        XCTAssertTrue(landscape.contains("pageMismatch 0"), landscape)

        // Undo puts portrait back, redo landscape again.
        app.element("editor.undo").tap()
        XCTAssertEqual(pages(waitForPages(other: landscapePages)), narrowPages)
        app.element("editor.redo").tap()
        XCTAssertEqual(pages(waitForPages(other: narrowPages)), landscapePages)

        // Saved with the document: a relaunch opens it on the same sheets.
        sleep(3)
        app.terminate()
        app.launch()
        XCTAssertTrue(app.element("textdoc.pagecheck").waitForExistence(timeout: 60), "document did not reopen in page view")
        let reopened = waitForPages(other: nil, equal: landscapePages)
        XCTAssertEqual(pages(reopened), landscapePages, reopened)
        save("a5-landscape-after-relaunch", text: reopened)
    }

    /// The panel in dark mode and at the largest text size: every row label whole, the controls inside the panel.
    func testPanelDarkAndLargestText() {
        for (appearance, size) in [("dark", "UICTContentSizeCategoryL"), ("light", "UICTContentSizeCategoryAccessibilityXXXL")] {
            app = XCUIApplication.freshLibrary()
            app.launchArguments += ["-NibAnyInput", "-NibAppearance", appearance, "-NibNewTextDoc", "Panel \(appearance)",
                                    "-NibTextSample", "mixed", "-NibTextPageView", "YES", "-NibTextPageOverlay", "NO",
                                    "-UIPreferredContentSizeCategoryName", size]
            app.launch()
            XCTAssertTrue(app.element("textdoc.pagecheck").waitForExistence(timeout: 60))
            openPageSetup()
            sleep(1)
            save("panel-\(appearance)-\(size.replacingOccurrences(of: "UICTContentSizeCategory", with: ""))")
            let panel = app.element("textdoc.pageSetup").frame
            for id in ["textdoc.pageSetup.paper", "textdoc.pageSetup.orientation", "textdoc.pageSetup.margin.top"] {
                let f = app.element(id).frame
                XCTAssertTrue(panel.insetBy(dx: -1, dy: -1).contains(CGPoint(x: f.midX, y: f.midY)) || !app.element(id).isHittable,
                              "\(id) \(f) outside \(panel)")
            }
            app.terminate()
        }
    }
}
