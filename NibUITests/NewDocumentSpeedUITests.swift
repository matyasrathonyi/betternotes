import XCTest

/// Fresh-page wait (new notebooks were seen to show bare paper about 3.75 s before the first paper tile).
/// Drives the real creation paths from the library: Quick Note, the New Notebook sheet, and opening an existing notebook
/// as the control. The app writes one field `perf` event per action (FieldPerf, DEBUG also logs `[NibField] perf {...}`):
/// read them from the simulator log after the run. The test itself only drives the taps.
@MainActor
final class NewDocumentSpeedUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication.freshLibrary()
        // Paired before/after in one build: the old order (rescan before the editor, sheet up until the notebook is made).
        if ProcessInfo.processInfo.environment["NIB_CREATE_OLD"] == "1" {
            app.launchArguments += ["-NibCreateWaitsOld", "YES"]
        }
        // Instant paper paired runs: the old logic (paper colour until the first tile).
        if ProcessInfo.processInfo.environment["NIB_PAPER_OLD"] == "1" {
            app.launchArguments += ["-NibPaperPictureOff", "YES"]
        }
        // Presenter-free paired runs: UIKit's tint animators after the New panel and the sheet (the old wait).
        if ProcessInfo.processInfo.environment["NIB_TINT_OLD"] == "1" {
            app.launchArguments += ["-NibDismissTintOld", "YES"]
        }
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 15))
    }

    func testNewDocumentTimeline() {
        for _ in 0..<3 {
            app.element("library.new").tap()
            let quick = app.element("library.new.quickNote")
            XCTAssertTrue(quick.waitForExistence(timeout: 5))
            quick.tap()
            closeEditorAfterPaper()
        }
        for i in 0..<2 {
            app.element("library.new").tap()
            app.menuItem("library.new.notebook", label: "Notebook").tap()
            let create = app.element("newNotebook.create")
            XCTAssertTrue(create.waitForExistence(timeout: 5))
            if i == 0 { app.setNewNotebookCover(false) }
            create.tap()
            closeEditorAfterPaper()
        }
        // Control: an existing notebook opened from the library (the same full-screen cover).
        let folder = app.element("folder.Quick Notes")
        XCTAssertTrue(folder.waitForExistence(timeout: 10))
        folder.tap()
        for _ in 0..<2 {
            let cell = app.element("notebook.Untitled (Draft)")
            XCTAssertTrue(cell.waitForExistence(timeout: 10))
            cell.tap()
            closeEditorAfterPaper()
        }
    }

    /// A second slow case: a notebook created while five tabs were open, in a
    /// session some minutes old. Seeded library, five tabs, tab switches, then `NIB_SESSION_AGE` seconds (default 120)
    /// before creating from the library (Quick Note twice, the sheet once). Read the `perf` events and `paperTiles` /
    /// `paperWhy` facts from the log.
    func testCreateWithFiveTabsOpen() {
        app.terminate()
        let aged = XCUIApplication()
        aged.launchArguments = ["-NibStorageRoot", "tabs-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                                "-libraryViewMode", "grid", "-librarySort", "modified", "-NibCoaches", "off",
                                "-NibOpenTabs", "Math,Literature,History,Journal", "-NibOpenNotebook", "Biology"]
        if ProcessInfo.processInfo.environment["NIB_PAPER_OLD"] == "1" { aged.launchArguments += ["-NibPaperPictureOff", "YES"] }
        aged.launch()
        app = aged
        XCTAssertTrue(app.descendants(matching: .any)["canvas.0"].waitForExistence(timeout: 60))
        for i in [1, 2, 3, 4, 0] {
            let tab = app.element("editor.tab.\(i)")
            if tab.waitForExistence(timeout: 5) { tab.tap() }
            Thread.sleep(forTimeInterval: 2)
        }
        let age = Double(ProcessInfo.processInfo.environment["NIB_SESSION_AGE"] ?? "") ?? 120
        Thread.sleep(forTimeInterval: age)
        app.element("editor.close").tap()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 15))
        for _ in 0..<2 {
            app.element("library.new").tap()
            let quick = app.element("library.new.quickNote")
            XCTAssertTrue(quick.waitForExistence(timeout: 5))
            quick.tap()
            closeEditorAfterPaper()
        }
        app.element("library.new").tap()
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let create = app.element("newNotebook.create")
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        app.setNewNotebookCover(false)
        create.tap()
        closeEditorAfterPaper()
    }

    /// Waits past the slow case (5 s) so `paperCovered` lands, then goes back to the library.
    private func closeEditorAfterPaper() {
        let close = app.element("editor.close")
        XCTAssertTrue(close.waitForExistence(timeout: 15))
        Thread.sleep(forTimeInterval: 5)
        close.tap()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 15))
        Thread.sleep(forTimeInterval: 1)
    }
}
