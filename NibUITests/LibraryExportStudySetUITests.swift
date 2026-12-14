import XCTest

/// The compact library header, Restore Lessons, the Nib export's Include Comments and
/// fixed sheet height, and the study set editor's empty state and Cards sidebar.
@MainActor
final class LibraryExportStudySetUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    private func launch(_ extra: [String]) {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "dark",
                                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryS"] + extra
        app.launch()
    }

    /// Search and Menu are glyph buttons, not text pills. The sidebar's toggle is
    /// the system's (sidebar-adaptable tab view).
    func testLibraryHeaderControlsAreCompact() {
        launch(["-NibSeedLibrary", "showcase"])
        for id in ["library.search", "library.menu"] {
            let button = app.element(id)
            XCTAssertTrue(button.waitForExistence(timeout: 20), "\(id) missing")
            XCTAssertLessThan(button.frame.width, 60, "\(id) is \(button.frame.width) pt wide, a text pill")
        }
    }

    /// Troubleshooting has Restore Lessons after Regenerate Missing Thumbnails.
    func testRestoreLessonsRow() {
        launch(["-NibSceneSteps", "wait:1.5;present:settings"])
        let row = app.element("settings.troubleshooting")
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        let restore = app.element("troubleshooting.restoreLessons")
        XCTAssertTrue(restore.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(restore.frame.minY, app.element("troubleshooting.thumbnails").frame.minY)
        restore.tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5))
    }

    /// The Nib format shows Include Comments (off), and switching formats keeps the sheet's frame.
    func testExportSheetKeepsFrameAndNibHasIncludeComments() {
        launch(["-NibSeedLibrary", "showcase", "-NibDocumentMenu", "Biology"])
        let export = app.element("docmenu.export")
        XCTAssertTrue(export.waitForExistence(timeout: 20))
        export.tap()
        let sheet = app.element("export.sheet")
        XCTAssertTrue(sheet.waitForExistence(timeout: 5))
        app.element("export.toggleOptions").tap()
        Thread.sleep(forTimeInterval: 0.8)
        let pdfFrame = sheet.frame
        app.element("export.format.Nib").tap()
        Thread.sleep(forTimeInterval: 0.8)
        let comments = app.switches["export.comments"]
        XCTAssertTrue(comments.waitForExistence(timeout: 3))
        XCTAssertEqual(comments.value as? String, "0", "Include Comments starts off")
        XCTAssertEqual(sheet.frame.minY, pdfFrame.minY, accuracy: 1)
        XCTAssertEqual(sheet.frame.height, pdfFrame.height, accuracy: 1)
        app.element("export.format.Image").tap()
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertEqual(sheet.frame.minY, pdfFrame.minY, accuracy: 1)
        XCTAssertFalse(app.element("export.format.Nib Ink").exists, "Nib Ink is for UI tests only")
    }

    /// At 0 cards Study and Practice All are disabled; the Cards sidebar opens from the tool row.
    func testStudySetEmptyAndSidebar() {
        launch(["-NibStudySet", "Empty", "-NibStudySetEmpty"])
        let study = app.element("studyset.study")
        XCTAssertTrue(study.waitForExistence(timeout: 20))
        XCTAssertFalse(study.isEnabled)
        XCTAssertFalse(app.element("studyset.practice").isEnabled)
        app.element("studyset.tool.sidebar").tap()
        XCTAssertTrue(app.element("studyset.sidebar").waitForExistence(timeout: 5))
        app.element("studyset.sidebar.close").tap()
        XCTAssertTrue(app.element("studyset.sidebar").waitForNonExistence(timeout: 5))
    }
}
