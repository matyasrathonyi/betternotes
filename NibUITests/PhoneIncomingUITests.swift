import XCTest
import UIKit

/// Taking things in from other apps on the iPhone. A PDF, an image, a Markdown file and a Word
/// file handed to Betternotes as Files' "Open in", Safari's or Mail's share sheet do (`-NibOpenIncoming <path>`, the
/// same `LibraryStore.openIncoming` as `onOpenURL`) each become a new item in the library, open, and show a short
/// confirmation (`capture.toast`). The New panel's Photo Library picker fits the phone's width.
/// Runs on the iPhone; on the iPad the phone layout runs in a narrow window.
@MainActor
final class PhoneIncomingUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = PhoneRun.orientation
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testIncomingPDFOpensAsANotebook() throws {
        try incoming(file: try Self.makePDF(), opened: "canvas.0", shot: "incoming-pdf")
    }

    func testIncomingImageOpensAsANotebook() throws {
        try incoming(file: try Self.makeImage(), opened: "canvas.0", shot: "incoming-image")
    }

    func testIncomingMarkdownOpensAsATextDocument() throws {
        try incoming(file: try NibRepo.path("NibKit/Tests/NibTextExchangeTests/Fixtures/exchange-sample.md"),
                     opened: "textdoc.text", shot: "incoming-md")
    }

    func testIncomingWordOpensAsATextDocument() throws {
        try incoming(file: try NibRepo.path("NibKit/Tests/NibTextExchangeTests/Fixtures/exchange-sample.docx"),
                     opened: "textdoc.text", shot: "incoming-docx")
    }

    /// New > Photo Library: the system photo picker comes up over the phone library at the window's width.
    func testPhotoLibraryPickerFitsThePhone() {
        launch(incoming: nil)
        PhoneRun.openNew(item("library.new"))
        let row = item("library.new.image")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "no Photo Library in the New panel")
        row.tap()
        // The picker loads its grid out of process; on a cold simulator that takes a few seconds.
        let photo = app.images.matching(NSPredicate(format: "identifier BEGINSWITH 'PXGGridLayout' OR label CONTAINS 'Photo'")).firstMatch
        _ = photo.waitForExistence(timeout: 15)
        settle(2)
        save("incoming-photos-picker")
        // The picker runs out of process: its window is the app's; nothing of the library stays hittable above it.
        XCTAssertFalse(item("library.new").isHittable, "the photo picker did not cover the library")
        // One photo, then the picker's confirm button: a notebook with that photo opens.
        // The picker's grid runs out of process and its element tree is unreliable to walk: the first grid photo by
        // position (portrait phone: under the Private Access banner), then the checkmark at the top right.
        guard PhoneRun.isPhone, !PhoneRun.isLandscape else { return }
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let window = app.windows.firstMatch.frame
        origin.withOffset(CGVector(dx: window.minX + 66, dy: window.minY + 370)).tap()
        settle(1)
        save("incoming-photos-selected")
        origin.withOffset(CGVector(dx: window.maxX - 38, dy: window.minY + 100)).tap()
        XCTAssertTrue(item("canvas.0").waitForExistence(timeout: 30), "the picked photo did not open as a notebook")
        settle(1.5)
        save("incoming-photos-picked")
    }

    // MARK: The walk

    private func incoming(file: String, opened: String, shot: String) throws {
        launch(incoming: file)
        XCTAssertTrue(item(opened).waitForExistence(timeout: 30), "\(shot): the new item did not open")
        let toast = item("capture.toast")
        XCTAssertTrue(toast.waitForExistence(timeout: 5), "\(shot): no confirmation")
        settle(0.4)
        save("\(shot)-1-opened")
        if toast.exists {
            let window = app.windows.firstMatch.frame
            XCTAssertTrue(window.contains(toast.frame), "\(shot): the confirmation at \(toast.frame) is outside \(window)")
        }
        // It goes by itself.
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: toast)
        waitForExpectations(timeout: 6)
    }

    private func launch(incoming file: String?) {
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "phonein-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                               "-NibAppearance", "light", "-libraryViewMode", "grid",
                               "-librarySort", "modified", "-AppleLocale", "en_US", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
                               "-NibCoaches", "off", "-NibNarrowWindow", "375", "-NibNoInkInput", "YES",
                               "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>", "-editorLassoOptions", "<7b7d>",
                               "-NibPhoneLayout"]
            + (file.map { ["-NibOpenIncoming", $0] } ?? [])
        app.launchArguments = PhoneRun.arguments(app.launchArguments)
        app.launch()
        if file == nil {
            XCTAssertTrue(item("library.new").waitForExistence(timeout: 30), "the library did not appear")
            settle(1.5)
        }
    }

    // MARK: Fixtures (written to build/capture-fixtures in the checkout, which the simulator app can read)

    private static func fixtureDirectory() throws -> URL {
        let dir = NibRepo.root.appending(path: "build/capture-fixtures", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// A two-page letter PDF with a heading and lines of text, as a PDF from Safari or Mail.
    static func makePDF() throws -> String {
        let url = try fixtureDirectory().appending(path: "Incoming Handout.pdf")
        let bounds = CGRect(x: 0, y: 0, width: 612, height: 792)
        try UIGraphicsPDFRenderer(bounds: bounds).writePDF(to: url) { ctx in
            for page in 1...2 {
                ctx.beginPage()
                ("Handout page \(page)" as NSString).draw(at: CGPoint(x: 72, y: 72),
                                                         withAttributes: [.font: UIFont.boldSystemFont(ofSize: 28)])
                for line in 0..<20 {
                    ("Line \(line + 1) of the handout text for the import check." as NSString)
                        .draw(at: CGPoint(x: 72, y: 130 + CGFloat(line) * 28), withAttributes: [.font: UIFont.systemFont(ofSize: 14)])
                }
            }
        }
        return url.path
    }

    /// A 1200 x 900 JPEG, as an image saved from Safari or attached to a mail.
    static func makeImage() throws -> String {
        let url = try fixtureDirectory().appending(path: "Incoming Photo.jpg")
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 900), format: format).image { ctx in
            UIColor.systemTeal.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 1200, height: 900))
            UIColor.systemOrange.setFill()
            ctx.fill(CGRect(x: 200, y: 250, width: 800, height: 400))
        }
        try XCTUnwrap(image.jpegData(compressionQuality: 0.85)).write(to: url)
        return url.path
    }

    // MARK: Helpers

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
