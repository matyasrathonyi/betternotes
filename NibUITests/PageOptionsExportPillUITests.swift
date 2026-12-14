import XCTest
import PDFKit

/// The page options card, the export option sheets with PDF Data Format
/// and an Editable PDF on disk, and the recording pill under the tool row at the right.
/// Sample library, dark, landscape, Small Text Size. Screenshots go to `$NIB_SHOT_DIR`.
@MainActor
final class PageOptionsExportPillUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    private var shotDirectory: URL? {
        ProcessInfo.processInfo.environment["NIB_SHOT_DIR"].map { URL(filePath: $0, directoryHint: .isDirectory) }
    }

    private func launch(_ extra: [String]) {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibSeedLibrary", "showcase", "-NibAppearance", "dark", "-editorPreferences", "<7b7d>",
                                "-NibSidebarWindow", "NO",
                                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryS"] + extra
        app.launch()
    }

    private func shot(_ name: String) {
        sleep(1)
        guard let dir = shotDirectory else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appending(path: "\(name).png"))
    }

    func testPageOptionsCard() {
        launch(["-NibOpenNotebook", "Biology"])
        let sidebar = app.element("editor.sidebar")
        XCTAssertTrue(sidebar.waitForExistence(timeout: 25))
        sidebar.tap()
        let chevron = app.element("sidebar.pageMenu.1")
        XCTAssertTrue(chevron.waitForExistence(timeout: 5))
        chevron.tap()
        let first = app.element("pageMenu.addBefore"), last = app.element("pageMenu.trash")
        XCTAssertTrue(first.waitForExistence(timeout: 5), "the page options card did not open")
        // A card right of the row's `...`, rows 50 pt apart.
        XCTAssertGreaterThan(first.frame.minX, chevron.frame.maxX - 4, "the card is not anchored right of the chevron")
        // Twelve rows since import phase 4a added Page Label... (was eleven, 500 pt).
        XCTAssertEqual(last.frame.minY - first.frame.minY, 550, accuracy: 3)
        XCTAssertEqual(first.frame.width, 248, accuracy: 4)
        shot("w6-page-options-card")
        app.element("pageMenu.export").tap()
        XCTAssertTrue(app.element("export.sheet").waitForExistence(timeout: 5))
        XCTAssertFalse(app.element("export.format.Nib Ink").exists, "the page export has three cards")
        app.element("export.close").tap()
    }

    /// Where the app writes the export and the runner reads it. `$NIB_SHOT_DIR/w6-export` when set,
    /// else a folder in the runner's temporary directory, so a plain test run needs no setup. The
    /// simulator's app and runner share the Mac's file system; on a device the app cannot write into
    /// the runner's container, so there the test needs a shared folder and is skipped without one.
    private func exportDirectory() throws -> URL {
        if let dir = shotDirectory { return dir.appending(path: "w6-export", directoryHint: .isDirectory) }
        #if targetEnvironment(simulator)
        return URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
            .appending(path: "nib-w6-export-\(UUID().uuidString)", directoryHint: .isDirectory)
        #else
        throw XCTSkip("on a device the app cannot write where the runner reads; set TEST_RUNNER_NIB_SHOT_DIR to a shared folder")
        #endif
    }

    func testEditablePDFExport() throws {
        let dir = try exportDirectory()
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if shotDirectory == nil { addTeardownBlock { try? FileManager.default.removeItem(at: dir) } }
        launch(["-NibExportDirectory", dir.path])
        let menu = app.element("notebook.Biology.menu")
        XCTAssertTrue(menu.waitForExistence(timeout: 20))
        menu.tap()
        app.element("docmenu.export").tap()
        XCTAssertTrue(app.element("export.sheet").waitForExistence(timeout: 5))
        app.element("export.toggleOptions").tap()
        let recognition = app.switches["export.recognition"]
        XCTAssertTrue(recognition.waitForExistence(timeout: 5), "PDF options have no Enable Handwriting Recognition")
        XCTAssertEqual(recognition.value as? String, "1")
        shot("w6-export-pdf-options")
        app.element("export.dataFormat").tap()
        let editable = app.element("export.dataFormat.Editable")
        XCTAssertTrue(editable.waitForExistence(timeout: 5), "PDF Data Format did not open")
        shot("w6-export-data-format")
        editable.tap()
        app.element("export.dataFormatBack").tap()
        XCTAssertTrue(app.element("export.format.PDF").label.contains("Editable"), app.element("export.format.PDF").label)
        // Image options: Export Images as Zip File; the own format has no switches.
        app.element("export.format.Image").tap()
        XCTAssertTrue(app.switches["export.zip"].waitForExistence(timeout: 5))
        app.element("export.format.PDF").tap()
        app.element("export.confirm").tap()
        XCTAssertTrue(app.element("export.sheet").waitForNonExistence(timeout: 60))
        let pdf = dir.appending(path: "Biology.pdf")
        let document = try XCTUnwrap(PDFDocument(url: pdf), "no PDF at \(pdf.path)")
        var inks = 0
        for i in 0..<document.pageCount {
            inks += document.page(at: i)?.annotations.filter { $0.type == "Ink" }.count ?? 0
        }
        XCTAssertGreaterThan(inks, 0, "Editable wrote no ink annotations")
        let text = document.string ?? ""
        XCTContext.runActivity(named: "recognised text: \(text.prefix(200))") { _ in }
    }

    func testRecordingPillTopRight() {
        launch(["-NibOpenNotebook", "Biology", "-NibAudioRecord"])
        let pill = app.element("audio.pill")
        XCTAssertTrue(pill.waitForExistence(timeout: 25), "no recording pill (microphone allowed?)")
        sleep(2)
        let window = app.windows.firstMatch.frame
        // Under the tool row (about 115 pt from the top), 16 pt from the right edge (the
        // inset every corner pill and capsule uses).
        XCTAssertLessThan(pill.frame.minY, 140, "the pill is not under the tool row: \(pill.frame)")
        XCTAssertEqual(window.maxX - pill.frame.maxX, 16, accuracy: 3)
        shot("w6-record-pill")
        app.element("audio.pill.stop").tap()
    }
}
