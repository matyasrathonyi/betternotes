import PDFKit
import XCTest

/// PDF export of a text document through the paginator: the PDF has the page view's page count, its paper and the page
/// numbers of the footer. With `NIB_SHOT_DIR` set the PDF, its first pages as images and the page view's first page go
/// there for a side by side look.
@MainActor
final class TextPDFExportUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    private var shotDirectory: URL? {
        ProcessInfo.processInfo.environment["NIB_SHOT_DIR"].map { URL(filePath: $0, directoryHint: .isDirectory) }
    }

    private func save(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: shot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = shotDirectory else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: dir.appending(path: "\(name).png"))
    }

    private func pages(_ report: String) -> Int? {
        guard let r = report.range(of: #"pages (\d+)/"#, options: .regularExpression) else { return nil }
        return Int(report[r].dropFirst(6).dropLast())
    }

    func testExportedPDFHasThePageViewPages() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("the app writes where the runner reads only in the simulator")
        #else
        let dir = (shotDirectory ?? URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory))
            .appending(path: "pdf-export-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "light", "-NibNewTextDoc", "PDF check",
                                "-NibTextSample", "mixed", "-NibTextPageView", "YES", "-NibTextPageOverlay", "NO",
                                "-NibExportDirectory", dir.path]
        app.launch()
        let check = app.element("textdoc.pagecheck")
        XCTAssertTrue(check.waitForExistence(timeout: 60))

        // Letter paper and page numbers at the bottom right.
        app.element("more").tap()
        app.element("textdoc.more.pageSetup").tap()
        XCTAssertTrue(app.element("textdoc.pageSetup").waitForExistence(timeout: 5))
        app.element("textdoc.pageSetup.paper").tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Letter'")).firstMatch.tap()
        sleep(1)
        app.element("textdoc.pageSetup.pageNumbers").tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Bottom Right'")).firstMatch.tap()
        let dismiss = app.otherElements["PopoverDismissRegion"].firstMatch
        if dismiss.exists { dismiss.tap() }
        sleep(3)
        let report = check.label
        let viewPages = try XCTUnwrap(pages(report), report)
        save("pageview-page1")

        app.element("share").tap()
        app.buttons["Export as PDF"].firstMatch.tap()
        let file = dir.appending(path: "Mixed document.pdf")
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline, !FileManager.default.fileExists(atPath: file.path) {
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        let pdf = try XCTUnwrap(PDFDocument(url: file), "no PDF at \(file.path): \(String(describing: try? FileManager.default.contentsOfDirectory(atPath: dir.path)))")
        XCTAssertEqual(pdf.pageCount, viewPages, "PDF pages against the page view's: \(report)")
        for i in 0..<pdf.pageCount {
            let page = try XCTUnwrap(pdf.page(at: i))
            XCTAssertEqual(page.bounds(for: .mediaBox).size, CGSize(width: 612, height: 792))
            let lines = (page.string ?? "").split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            XCTAssertTrue(lines.contains("\(i + 1)"), "page \(i + 1) has no page number: \(lines.suffix(3))")
            if i < 2, let dir = shotDirectory {
                let image = page.thumbnail(of: CGSize(width: 612 * 2, height: 792 * 2), for: .mediaBox)
                try image.pngData()?.write(to: dir.appending(path: "pdf-page\(i + 1).png"))
            }
        }
        #endif
    }
}
