import XCTest

/// Betternotes in the system share sheet (Share/), driven from other apps: a photo from Photos, and a web
/// page from Safari (saved as a Markdown note). The extension writes into the App Group's share inbox; the app, launched on a
/// test library with `-NibShareInbox`, imports it. Runs on the iPhone
/// and the iPad. Photos needs a picture in the simulator's library (`xcrun simctl addmedia`); the test fails
/// when there is none. Shots and page trees go to `build/share-shots/<device>/`.
@MainActor
final class ShareExtensionUITests: XCTestCase {
    private var app: XCUIApplication!
    private let photos = XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow")

    override func setUp() async throws {
        continueAfterFailure = false
        // Portrait on the phone, landscape on the iPad (as the other iPad runs).
        XCUIDevice.shared.orientation = PhoneRun.orientation
    }

    override func tearDown() async throws {
        photos.terminate()
        app?.terminate()
    }

    /// Photos > a photo > Share > Betternotes: the sheet shows "1 image", Save; the app then has the photo as a
    /// notebook in the library and says so.
    func testPhotoFromPhotosBecomesANotebook() throws {
        photos.launch()
        dismissSystemAlert()
        // Photos' first-launch "What's New" sheet (iPad).
        let whatsNew = photos.buttons["Continue"].firstMatch
        if whatsNew.waitForExistence(timeout: 3) { whatsNew.tap() }
        let share = photos.buttons["Share"].firstMatch
        // Photos reopens where it was left: the grid, or a photo (then Share is already there).
        if !share.waitForExistence(timeout: 5) {
            let grid = photos.images.matching(identifier: "PXGGridLayout-Info")
            if !grid.firstMatch.waitForExistence(timeout: 15) { dump(photos, "photos-grid") }
            // The first one the sidebar does not cover (iPad).
            let photo = grid.allElementsBoundByIndex.first { $0.isHittable }
            if photo == nil { dump(photos, "photos-grid-covered") }
            XCTAssertNotNil(photo, "no photo in the simulator's Photos library")
            photo?.tap()
            dismissSystemAlert()
        }
        if !share.waitForExistence(timeout: 10) { dump(photos, "photos-photo") }
        share.tap()
        try openBetternotes(from: photos, shot: "photo")
        let sheet = shareSheetRoot(photos)
        let summary = sheet.descendants(matching: .any).matching(identifier: "share.summary").firstMatch
        if !summary.waitForExistence(timeout: 15) {
            dump(photos, "photo-sheet-photos")
            dump(XCUIApplication(bundleIdentifier: "com.matyasrathonyi.nib.share"), "photo-sheet-ext")
            dump(XCUIApplication(bundleIdentifier: "com.apple.springboard"), "photo-sheet-springboard")
        }
        XCTAssertTrue(summary.label.contains("1 image"), "the sheet says \(summary.label), not 1 image")
        let title = sheet.textFields["share.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap()
        title.typeText("Shared photo")
        save("photo-2-sheet")
        sheet.buttons["share.save"].tap()
        XCTAssertTrue(sheet.buttons["share.save"].waitForNonExistence(timeout: 10), "the sheet did not close")

        launchNib()
        XCTAssertTrue(app.element("Shared photo").waitForExistence(timeout: 20) ||
                      app.staticTexts["Shared photo"].waitForExistence(timeout: 5),
                      "the shared photo is not in the library")
        save("photo-3-library")
    }

    /// Text and links go to Markdown notes. A web page shared from Safari with a typed line becomes a new
    /// note in the Inbox folder; shared again with a note picked under "Add to", it is added to the end of that note.
    /// The library lives in the test runner's temporary folder, so the test checks the files' bytes.
    func testLinkFromSafariBecomesAMarkdownNoteThenIsAppended() throws {
        let root = URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
            .appending(path: "share-md-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let documents = root.appending(path: "Documents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try Data("# Reading list\n".utf8).write(to: documents.appending(path: "Reading list.md"))
        func bytes(_ path: String) -> String? {
            (try? Data(contentsOf: documents.appending(path: path))).map { String(decoding: $0, as: UTF8.self) }
        }
        app = XCUIApplication()
        app.launchArguments = PhoneRun.arguments(["-NibStorageRoot", root.path, "-libraryViewMode", "list",
                                                  "-NibCoaches", "off", "-NibOnboarding", "off", "-NibShareInbox",
                                                  "-NibAppearance", "light", "-AppleLocale", "en_US", "-AppleLanguages", "(en)"])
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 20))
        settle(2) // the note list reaches the share inbox
        app.terminate()

        // 1. A new note in Inbox, with a line typed above the link.
        let safari = try shareFromSafari(shot: "md-link")
        let line = safari.descendants(matching: .any).matching(identifier: "share.line").firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 5), "the sheet has no line field")
        line.tap()
        line.typeText("Read later")
        try pick("New Note in Inbox", in: safari, shot: "md-link")
        save("md-link-3-sheet")
        safari.buttons["share.save"].tap()
        XCTAssertTrue(safari.buttons["share.save"].waitForNonExistence(timeout: 10), "the sheet did not close")
        safari.terminate()

        app.launch()
        let made = "Inbox/Example Domain.md"
        waitUntil("the link is not a note in Inbox; it holds \(bytes(made)?.debugDescription ?? "nothing")") {
            bytes(made) == "Read later\n\n[Example Domain](https://example.com/)\n"
        }
        XCTAssertTrue(app.element("folder.Inbox").waitForExistence(timeout: 10))
        save("md-link-4-library")
        settle(2) // the new note reaches the sheet's list
        app.terminate()

        // 2. The same page again, added to the end of "Reading list".
        let again = try shareFromSafari(shot: "md-append")
        try pick("Reading list", in: again, shot: "md-append")
        save("md-append-3-sheet")
        again.buttons["share.save"].tap()
        XCTAssertTrue(again.buttons["share.save"].waitForNonExistence(timeout: 10), "the sheet did not close")
        again.terminate()

        app.launch()
        waitUntil("the link was not added to Reading list; it holds \(bytes("Reading list.md")?.debugDescription ?? "nothing")") {
            bytes("Reading list.md") == "# Reading list\n\n[Example Domain](https://example.com/)\n"
        }
        XCTAssertEqual(bytes(made), "Read later\n\n[Example Domain](https://example.com/)\n", "the Inbox note changed")
        let note = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Reading list'")).firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 10))
        note.tap()
        let text = app.element("mdnote.text")
        XCTAssertTrue(text.waitForExistence(timeout: 15), "the note did not open")
        settle(1)
        save("md-append-4-note")
    }

    // MARK: Steps

    /// Safari on example.com > Share > Betternotes; returns Safari once the sheet says "Link".
    private func shareFromSafari(shot: String) throws -> XCUIApplication {
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        safari.open(try XCTUnwrap(URL(string: "https://example.com/")))
        dismissSystemAlert()
        settle(4)
        let share = safari.buttons.matching(NSPredicate(format: "label == 'Share' OR identifier == 'ShareButton'")).firstMatch
        if !share.waitForExistence(timeout: 5) {
            let more = safari.buttons.matching(NSPredicate(format: "label IN {'More', 'Page Menu', 'Tab Overview'} OR identifier == 'PageFormatMenuButton'")).firstMatch
            dump(safari, "\(shot)-safari-page")
            if more.exists { more.tap() }
        }
        if !share.waitForExistence(timeout: 5) { dump(safari, "\(shot)-safari-menu") }
        share.tap()
        try openBetternotes(from: safari, shot: shot)
        let summary = safari.descendants(matching: .any).matching(identifier: "share.summary").firstMatch
        if !summary.waitForExistence(timeout: 15) { dump(safari, "\(shot)-sheet") }
        XCTAssertEqual(summary.label, "Link")
        return safari
    }

    /// Picks `name` under "Add to" and comes back to the sheet.
    private func pick(_ name: String, in host: XCUIApplication, shot: String) throws {
        host.descendants(matching: .any).matching(identifier: "share.note").firstMatch.tap()
        let row = host.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
        if !row.waitForExistence(timeout: 5) { dump(host, "\(shot)-notes") }
        save("\(shot)-2-notes")
        row.tap()
        settle(1)
        // Tapping the row that is already selected stays on the list.
        if !host.buttons["share.save"].exists {
            host.buttons.matching(NSPredicate(format: "identifier == 'BackButton' AND label == 'Betternotes'")).firstMatch.tap()
        }
        XCTAssertTrue(host.buttons["share.save"].waitForExistence(timeout: 5), "not back on the sheet")
    }

    private func waitUntil(_ what: String, timeout: TimeInterval = 20, _ check: @escaping () -> Bool) {
        let e = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in check() }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [e], timeout: timeout), .completed, what)
    }

    /// Finds Betternotes in the share sheet's app row (scrolling it, or through More) and taps it.
    private func openBetternotes(from host: XCUIApplication, shot: String) throws {
        let row = host.collectionViews.cells.matching(identifier: "Betternotes").firstMatch
        let byLabel = host.cells.matching(NSPredicate(format: "label == 'Betternotes'")).firstMatch
        let button = host.buttons.matching(NSPredicate(format: "label == 'Betternotes'")).firstMatch
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if row.exists || byLabel.exists || button.exists { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        save("\(shot)-1-share-sheet")
        for _ in 0..<4 where !(row.exists || byLabel.exists || button.exists) {
            // The app row scrolls sideways; Betternotes is new, so it may sit at the end.
            host.collectionViews.firstMatch.cells.firstMatch.swipeLeft()
        }
        let target = [row, byLabel, button].first { $0.exists }
        if target == nil { dump(host, "\(shot)-share-sheet") }
        let found = try XCTUnwrap(target, "Betternotes is not in the share sheet")
        found.tap()
    }

    /// A first-launch question from the system ("Photos Would Like to Send You Notifications"): Don't Allow.
    private func dismissSystemAlert() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let deny = springboard.alerts.buttons.matching(NSPredicate(format: "label IN {'Don\u{2019}t Allow', \"Don't Allow\", 'Not Now'}")).firstMatch
        if deny.waitForExistence(timeout: 3) { deny.tap() }
    }

    /// The share extension's views show inside the host app's tree.
    private func shareSheetRoot(_ host: XCUIApplication) -> XCUIApplication { host }

    private func launchNib() {
        app = XCUIApplication.freshLibrary()
        app.launchArguments = PhoneRun.arguments(app.launchArguments + ["-NibCoaches", "off", "-NibOnboarding", "off",
                                                                         "-NibShareInbox"])
        app.launch()
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private var shotDir: URL {
        let device = UIDevice.current.userInterfaceIdiom == .phone ? "iphone" : "ipad"
        let dir = NibRepo.root.appending(path: "build/share-shots/\(device)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func save(_ name: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: shotDir.appending(path: "\(name).png"))
    }

    private func dump(_ host: XCUIApplication, _ name: String) {
        save("\(name)-dump")
        try? host.debugDescription.write(to: shotDir.appending(path: "\(name).txt"), atomically: true, encoding: .utf8)
    }
}
