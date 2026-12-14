import XCTest

/// Scan on the iPhone: a Scan button one tap from the phone library. The simulator has no
/// camera, so `-NibFakeScan 3` puts a scanner in VisionKit's place that hands back three drawn sheets; the test checks
/// the half after the camera: one tap makes a notebook with a page per sheet, and it opens. Without the fake the
/// button is as available as Scan Document in the New panel.
/// Runs on the iPhone; on the iPad the phone layout runs in a narrow window.
@MainActor
final class PhoneScanUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = PhoneRun.orientation
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testScanIsOneTapFromThePhoneLibrary() {
        launch(fakeScan: 3)
        let scan = item("library.scan")
        XCTAssertTrue(scan.waitForExistence(timeout: 5), "no Scan button in the phone library")
        let window = app.windows.firstMatch.frame
        XCTAssertTrue(scan.isHittable, "Scan is not hittable")
        XCTAssertTrue(window.contains(scan.frame), "Scan at \(scan.frame) is outside the \(window) window")
        XCTAssertTrue(scan.isEnabled, "Scan is disabled with a scanner")
        save("scan-1-library")
        scan.tap()
        XCTAssertTrue(item("canvas.0").waitForExistence(timeout: 20), "the scanned notebook did not open")
        settle(2)
        save("scan-2-opened")
        // A page per sheet: the pages list shows three.
        item("editor.sidebar").tap()
        XCTAssertTrue(item("sidebar.page.2").waitForExistence(timeout: 5), "the notebook does not have three pages")
        XCTAssertFalse(item("sidebar.page.3").exists, "the notebook has more pages than sheets")
        settle(1)
        save("scan-3-pages")
        item("editor.sidebar").tap()
        settle(0.8)
        // Scanned text is searchable (read on the device when the scan is added): each fake sheet carries
        // "Kestrel receipt" in print.
        item("editor.search").tap()
        XCTAssertTrue(item("search.field").waitForExistence(timeout: 5), "search did not open")
        item("search.field").tap()
        item("search.field").typeText("Kestrel")
        let result = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'search.result.'")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 15), "the scanned text is not found by search")
        settle(1)
        save("scan-4-search")
    }

    /// With VisionKit's own camera the button is as available as the New panel's Scan Document row.
    func testScanFollowsTheNewPanelRow() {
        launch(fakeScan: nil)
        let scan = item("library.scan")
        XCTAssertTrue(scan.waitForExistence(timeout: 5), "no Scan button in the phone library")
        let enabled = scan.isEnabled
        PhoneRun.openNew(item("library.new"))
        let row = item("library.new.scan")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "no Scan Document in the New panel")
        XCTAssertEqual(row.isEnabled, enabled, "Scan and the New panel's Scan Document disagree")
    }

    /// A narrow iPad window without the phone layout keeps the iPad library row: no Scan button there.
    func testNoScanButtonOnTheIPadLibrary() throws {
        try XCTSkipIf(PhoneRun.isPhone, "an iPad check")
        launch(fakeScan: 3, phone: false)
        XCTAssertFalse(item("library.scan").exists, "the iPad library shows the phone's Scan button")
    }

    // MARK: Helpers

    private func launch(fakeScan: Int?, phone: Bool = true) {
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "phonescan-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                               "-NibAppearance", "light", "-libraryViewMode", "grid",
                               "-librarySort", "modified", "-AppleLocale", "en_US", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
                               "-NibCoaches", "off", "-NibNarrowWindow", "375", "-NibNoInkInput", "YES",
                               "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>", "-editorLassoOptions", "<7b7d>"]
            + (phone ? ["-NibPhoneLayout"] : [])
            + (fakeScan.map { ["-NibFakeScan", "\($0)"] } ?? [])
        app.launchArguments = PhoneRun.arguments(app.launchArguments)
        app.launch()
        XCTAssertTrue(item("library.new").waitForExistence(timeout: 30), "the library did not appear")
        settle(1.5)
    }

    private func item(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func save(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: shot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        if PhoneRun.save(shot, name: name) { return }
        let dir = NibRepo.root.appending(path: "build/phone-shots", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: dir.appending(path: "\(name).png"))
    }
}
