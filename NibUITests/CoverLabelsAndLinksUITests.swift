import XCTest

/// Import phase 4a: a PDF cover on page 1, page labels in the page indicator and the Pages tab (and Page Label...
/// in the page menu), link areas that a finger tap follows and the lasso selects (Open Link, Edit Link).
/// The notebook comes from `-NibSeedLibrary phase4a`. Screenshots go to `$NIB_SHOTS_DIR` when set.
@MainActor
final class CoverLabelsAndLinksUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "p4a-\(UUID().uuidString)", "-NibSeedLibrary", "phase4a",
                               "-NibAppearance", "light", "-NibOpenNotebook", "Linked Notes", "-NibTestHooks",
                               "-NibPencilOnly", "-NibCoaches", "off", "-editorPreferences", "<7b7d>"]
        app.launch()
        XCTAssertTrue(app.element("canvas.0").waitForExistence(timeout: 30), "the notebook did not open")
        settle(1.5)
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func shot(_ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOTS_DIR"] else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation
            .write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }

    private func status(_ key: String) -> String {
        let refresh = app.element("debug.refresh")
        if refresh.exists { refresh.tap() }
        let status = (app.element("debug.status").value as? String) ?? ""
        guard let r = status.range(of: ";\(key)=") ?? (status.hasPrefix("\(key)=") ? status.range(of: "\(key)=") : nil) else { return "" }
        return String(status[r.upperBound...].prefix { $0 != ";" })
    }

    /// The page indicator's text, from the test hooks' status (the pill fades out, so it is not always readable).
    private var pill: String { status("pill") }

    /// Shows page `index` through the Pages tab and closes the sidebar again.
    private func show(page index: Int) {
        app.element("editor.sidebar").tap()
        let cell = app.element("sidebar.page.\(index)")
        XCTAssertTrue(cell.waitForExistence(timeout: 8))
        cell.tap()
        settle(1)
        app.element("editor.sidebar").tap()
        settle(1)
    }

    private func waitForPill(_ text: String, timeout: TimeInterval = 8) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if pill == text { return true }
            settle(0.25)
        }
        return false
    }

    private var links: XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'link.'"))
    }

    func testCoverLabelsAndLinks() {
        // The notebook opens on its first paper page, labelled i; page 1 is the PDF cover.
        XCTAssertTrue(waitForPill("i (2 of 4)"), "pill: \(pill)")
        show(page: 0)
        XCTAssertTrue(waitForPill("1 of 4"), "pill: \(pill)")
        shot("p4a-01-cover")

        // The Pages tab shows the labels instead of the numbers.
        app.element("editor.sidebar").tap()
        let second = app.element("sidebar.page.1")
        XCTAssertTrue(second.waitForExistence(timeout: 8))
        XCTAssertTrue(second.label.contains("i"), "sidebar label: \(second.label)")
        XCTAssertTrue(app.element("sidebar.page.3").label.contains("A-1"))
        settle(1)
        shot("p4a-02-sidebar")

        // Page Label... in the page menu edits the label.
        app.element("sidebar.pageMenu.2").tap()
        let row = app.element("pageMenu.label")
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        let field = app.textFields["pageLabel.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.clearAndType("B-7")
        app.alerts.buttons["Save"].tap()
        let third = app.element("sidebar.page.2")
        let deadline = Date().addingTimeInterval(5)
        while !third.label.contains("B-7"), Date() < deadline { settle(0.25) }
        XCTAssertTrue(third.label.contains("B-7"), "edited label: \(third.label)")

        // To the first paper page: its label in the page indicator, its two links on the page.
        second.tap()
        settle(1)
        app.element("editor.sidebar").tap()
        settle(1)
        XCTAssertTrue(waitForPill("i (2 of 4)"), "pill: \(pill)")
        XCTAssertTrue(links.firstMatch.waitForExistence(timeout: 8))
        XCTAssertEqual(links.count, 2)
        settle(1)
        shot("p4a-03-links")

        // A finger tap on the page link with a writing tool follows it to the last page.
        app.element("tool.writing").tap()
        settle(0.8)
        XCTAssertNotEqual(status("tool"), "lasso")
        let pageLink = links.matching(NSPredicate(format: "value == 'Page'")).firstMatch
        XCTAssertTrue(pageLink.exists)
        pageLink.tap()
        XCTAssertTrue(waitForPill("A-1 (4 of 4)"), "the link was not followed: \(pill)")
        shot("p4a-04-followed")

        // Move to Trash and Undo bring the linked page back with its label, and the
        // link still leads to it.
        app.element("editor.sidebar").tap()
        let menu = app.element("sidebar.pageMenu.3")
        XCTAssertTrue(menu.waitForExistence(timeout: 8))
        menu.tap()
        let trash = app.element("pageMenu.trash")
        XCTAssertTrue(trash.waitForExistence(timeout: 5))
        trash.tap()
        let confirm = app.alerts.buttons["Move to Trash"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        let gone = Date().addingTimeInterval(5)
        while app.element("sidebar.page.3").exists, Date() < gone { settle(0.25) }
        XCTAssertFalse(app.element("sidebar.page.3").exists, "the page was not removed")
        app.element("editor.sidebar").tap()
        settle(1)
        app.element("editor.undo").tap()
        settle(1)
        app.element("editor.sidebar").tap()
        let restored = app.element("sidebar.page.3")
        XCTAssertTrue(restored.waitForExistence(timeout: 8))
        XCTAssertTrue(restored.label.contains("A-1"), "restored label: \(restored.label)")
        settle(0.5)
        shot("p4a-07-undo-delete")
        app.element("sidebar.page.1").tap()
        settle(1)
        app.element("editor.sidebar").tap()
        settle(1)
        XCTAssertTrue(waitForPill("i (2 of 4)"), "pill: \(pill)")
        links.matching(NSPredicate(format: "value == 'Page'")).firstMatch.tap()
        XCTAssertTrue(waitForPill("A-1 (4 of 4)"), "the link lost its page: \(pill)")
    }

    func testLassoSelectsALinkWithOpenAndEditLink() {
        XCTAssertTrue(waitForPill("i (2 of 4)"), "pill: \(pill)")
        let web = links.matching(NSPredicate(format: "value BEGINSWITH 'https'")).firstMatch
        XCTAssertTrue(web.waitForExistence(timeout: 8))
        if status("tool") != "lasso" { app.element("tool.lasso").tap() }
        settle(0.8)
        XCTAssertEqual(status("tool"), "lasso")
        web.tap()
        let more = app.element("selection.more")
        let selected = more.waitForExistence(timeout: 5)
        shot("p4a-05-link-selected")
        XCTAssertTrue(selected, "the link was not selected")
        more.tap()
        XCTAssertTrue(app.buttons["Edit Link"].waitForExistence(timeout: 5) || app.element("selection.editLink").exists)
        XCTAssertTrue(app.buttons["Open Link"].exists || app.element("selection.openLink").exists)
        settle(0.5)
        shot("p4a-05-link-menu")
        app.buttons["Edit Link"].tap()
        XCTAssertTrue(app.navigationBars["Edit Link"].waitForExistence(timeout: 5))
        // The field shows the current address and the button says Save.
        let field = app.textFields["link.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "https://www.apple.com")
        XCTAssertEqual(app.buttons["link.add"].label, "Save")
        XCTAssertTrue(app.buttons["link.add"].isEnabled)
        settle(0.5)
        shot("p4a-06-edit-link")
    }
}

private extension XCUIElement {
    func clearAndType(_ text: String) {
        if let current = value as? String, !current.isEmpty, current != placeholderValue {
            typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        }
        typeText(text)
    }
}
