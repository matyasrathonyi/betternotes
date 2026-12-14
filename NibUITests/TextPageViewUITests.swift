import XCTest

/// Text document page view (`-NibTextPageView YES`): the paginator's generated documents open with paper
/// sheets, and the in-app check (`textdoc.pagecheck`) reports how far the editor is from the paginator. With
/// `TEST_RUNNER_NIB_SHOT_DIR=<folder>` the screenshots (paginator outlines drawn over the editor) and the reports are
/// written there.
@MainActor
final class TextPageViewUITests: XCTestCase {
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

    /// Opens a generated sample in the page view and returns the check's report once the pages are applied.
    private func open(_ sample: String, pages: [Int], pageView: Bool = true, overlay: Bool = true, shotPages: String? = nil) -> String {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "light", "-NibNewTextDoc", "Page view \(sample)",
                                "-NibTextSample", sample, "-NibTextPageOverlay", overlay ? "YES" : "NO",
                                "-NibTextShotPages", shotPages ?? pages.map(String.init).joined(separator: ",")]
        app.launchArguments += ["-NibTextPageView", pageView ? "YES" : "NO"]
        app.launch()
        XCTAssertTrue(app.element("textdoc.text").waitForExistence(timeout: 30), "text document did not open")
        guard pageView else { return "" }
        let check = app.element("textdoc.pagecheck")
        XCTAssertTrue(check.waitForExistence(timeout: 60), "the page view never applied its pages")
        return check.label
    }

    private func shoot(_ sample: String, pages: [Int], report: String, suffix: String = "") {
        for p in pages {
            // Read the label directly: a predicate expectation polls about every 9 s on a large document (each failed
            // check captures the whole accessibility tree) and can miss a page shown for 6 s.
            let probe = app.element("textdoc.pageshot")
            let deadline = Date().addingTimeInterval(40)
            while Date() < deadline, !(probe.exists && probe.label == "page \(p)") {
                RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            }
            XCTAssertEqual(probe.label, "page \(p)", "the page view never showed page \(p)")
            save("\(sample)-page\(p)\(suffix)", text: p == pages.first ? report : nil)
        }
    }

    func testSixtyPageSampleInPageView() {
        let pages = [1, 2, 20, 33, 34, 60]
        let report = open("sixty", pages: pages)
        print("NIB-PAGECHECK sixty: \(report)")
        XCTAssertTrue(report.contains("pages "), report)
        shoot("sixty", pages: pages, report: report)
    }

    func testMixedSampleInPageView() {
        let pages = [1, 2, 3, 4]
        let report = open("mixed", pages: pages)
        print("NIB-PAGECHECK mixed: \(report)")
        shoot("mixed", pages: pages, report: report)
    }

    func testMixedSampleInPageViewDark() {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "dark", "-NibNewTextDoc", "Page view dark",
                                "-NibTextSample", "mixed", "-NibTextPageView", "YES", "-NibTextShotPages", "1"]
        app.launch()
        XCTAssertTrue(app.element("textdoc.pagecheck").waitForExistence(timeout: 60), "the page view never applied its pages")
        shoot("mixed-dark", pages: [1], report: app.element("textdoc.pagecheck").label)
    }

    /// Tables with long cells: rows grow with their text and long tables split between rows across sheets.
    func testTablesSampleInPageView() {
        let pages = [1, 2, 3, 4]
        let report = open("tables", pages: pages)
        print("NIB-PAGECHECK tables: \(report)")
        XCTAssertTrue(report.contains("pages "), report)
        shoot("tables", pages: pages, report: report)
    }

    /// The same pages without the paginator's outlines, as a user sees them, and the 45-row table of the sixty
    /// sample across its first two sheets (`-NibTextShotPages table` picks them).
    func testTablesAsShownWithoutOverlay() {
        let report = open("tables", pages: [1, 2], overlay: false)
        shoot("tables", pages: [1, 2], report: report, suffix: "-clean")
        let sixtyReport = open("sixty", pages: [], overlay: false, shotPages: "table")
        let probe = app.element("textdoc.pageshot")
        XCTAssertTrue(probe.waitForExistence(timeout: 20))
        let first = Int(probe.label.split(separator: " ").last ?? "") ?? 0
        XCTAssertGreaterThan(first, 1)
        shoot("sixty-table45", pages: [first, first + 1], report: sixtyReport, suffix: "-clean")
    }

    func testTablesSamplePageless() {
        _ = open("tables", pages: [], pageView: false)
        sleep(3)
        save("tables-pageless")
    }

    /// `-NibTextPageView NO`: pageless, no sheets, no check. (Page view is the default:
    /// TextPagelessUITests.)
    func testPagelessWithTheLaunchArgument() {
        _ = open("mixed", pages: [], pageView: false)
        sleep(3)
        XCTAssertFalse(app.element("textdoc.pagecheck").exists)
        save("mixed-pageless")
    }
}
