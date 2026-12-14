import XCTest

/// Quick Note and the note intents, through the same request the intents set (`SystemRequests`):
/// `nib://quick-note` (New Quick Note and the Control Center control), `nib://open?path=` (Open Note) and, in Debug
/// builds, `nib://append?path=&text=` (Append to Note's `QuickCapture.append`). The library lives in the test runner's
/// temporary folder, so the test checks the files' bytes. Runs on the iPhone simulator.
@MainActor
final class QuickNoteUITests: XCTestCase {
    private var app: XCUIApplication!
    private var root: URL!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = PhoneRun.orientation
        root = URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
            .appending(path: "quicknote-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        app?.terminate()
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private var documents: URL { root.appending(path: "Documents", directoryHint: .isDirectory) }

    private func bytes(_ path: String) -> String? {
        (try? Data(contentsOf: documents.appending(path: path))).map { String(decoding: $0, as: UTF8.self) }
    }

    private func launch() {
        app = XCUIApplication()
        app.launchArguments = PhoneRun.arguments(["-NibStorageRoot", root.path, "-libraryViewMode", "list",
                                                  "-NibCoaches", "off", "-NibOnboarding", "off", "-NibAppearance", "light",
                                                  "-AppleLocale", "en_US", "-AppleLanguages", "(en)"])
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "library.new").firstMatch
            .waitForExistence(timeout: 30), "the library did not appear")
    }

    private func waitUntil(_ what: String, timeout: TimeInterval = 15, _ check: @escaping () -> Bool) {
        let e = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in check() }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [e], timeout: timeout), .completed, what)
    }

    private var shotDir: URL {
        let device = UIDevice.current.userInterfaceIdiom == .phone ? "iphone" : "ipad"
        let dir = NibRepo.root.appending(path: "build/quicknote-shots/\(device)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func save(_ name: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: shotDir.appending(path: "\(name).png"))
    }

    private func inboxNotes() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: documents.appending(path: "Inbox").path)) ?? [])
            .filter { $0.hasSuffix(".md") }
    }

    /// New Quick Note: an empty note in Inbox opens with the keyboard up, so typing goes straight into the file.
    func testQuickNoteOpensReadyToType() throws {
        launch()
        app.open(try XCTUnwrap(URL(string: "nib://quick-note")))
        let text = app.descendants(matching: .any).matching(identifier: "mdnote.text").firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 20), "no note opened")
        waitUntil("no Quick Note in Inbox") { self.inboxNotes().count == 1 }
        let name = try XCTUnwrap(inboxNotes().first)
        XCTAssertTrue(name.hasPrefix("Quick Note "), "named \(name)")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10), "the keyboard is not up")
        save("quick-1-open")
        app.typeText("Buy oat milk")
        waitUntil("the typing was not saved; file holds \(bytes("Inbox/\(name)")?.debugDescription ?? "nothing")") {
            self.bytes("Inbox/\(name)") == "Buy oat milk"
        }
        save("quick-2-typed")
    }

    /// Open Note opens a Markdown note by its library path; Append to Note adds to its end while the library is open.
    func testOpenNoteAndAppendToNote() throws {
        try Data("# Reading list\n".utf8).write(to: documents.appending(path: "Reading list.md"))
        launch()
        var append = URLComponents(string: "nib://append")!
        append.queryItems = [URLQueryItem(name: "path", value: "Reading list.md"),
                             URLQueryItem(name: "text", value: "From a shortcut")]
        app.open(try XCTUnwrap(append.url))
        waitUntil("the text was not appended; file holds \(bytes("Reading list.md")?.debugDescription ?? "nothing")") {
            self.bytes("Reading list.md") == "# Reading list\n\nFrom a shortcut\n"
        }
        app.open(try XCTUnwrap(URL(string: "nib://open?path=Reading%20list.md")))
        let text = app.descendants(matching: .any).matching(identifier: "mdnote.text").firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 20), "the note did not open")
        waitUntil("the note shows \((text.value as? String)?.debugDescription ?? "nothing")") {
            (text.value as? String)?.contains("From a shortcut") == true
        }
        save("open-1-note")
    }
}
