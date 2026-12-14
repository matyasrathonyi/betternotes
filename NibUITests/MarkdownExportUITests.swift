import PDFKit
import XCTest

/// Markdown note Share > Export as PDF and Export as Word: the files are written whole (`-NibExportDirectory` takes
/// them instead of the share sheet) and read as the note does, not as its syntax. A long export shows an alert with
/// Cancel while the note stays usable. Runs on the iPad (`test 11`) and the iPhone (`test phone`).
/// `TEST_RUNNER_NIB_EXPORT_KEEP=<dir>` copies the exported files there to look at.
@MainActor
final class MarkdownExportUITests: XCTestCase {
    var app: XCUIApplication!
    var root: URL!

    override func setUp() async throws {
        continueAfterFailure = false
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        root = URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
            .appending(path: "mdexport-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    override func tearDown() async throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private var documents: URL { root.appending(path: "Documents", directoryHint: .isDirectory) }
    private var exports: URL { root.appending(path: "Exports", directoryHint: .isDirectory) }

    private func launch(_ extra: [String] = []) {
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", root.path, "-libraryViewMode", "grid", "-librarySort", "modified",
                               "-NibAnyInput", "-NibAppearance", "light", "-NibCoaches", "off",
                               "-AppleLocale", "en_US", "-AppleLanguages", "(en)",
                               "-NibExportDirectory", exports.path] + extra
        app.launch()
    }

    private func waitUntil(_ what: String, timeout: TimeInterval = 20, _ check: @escaping () -> Bool) {
        let e = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in check() }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [e], timeout: timeout), .completed, what)
    }

    private func open(_ name: String, source: String, caret: Int, extra: [String] = []) throws -> XCUIElement {
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try Data(source.utf8).write(to: documents.appending(path: "\(name).md"))
        launch(["-NibMarkdownCaret", "\(caret)"] + extra)
        let tile = app.element("notebook.\(name)")
        XCTAssertTrue(tile.waitForExistence(timeout: 30), "the library did not show \(name)")
        tile.tap()
        let text = app.element("mdnote.text")
        XCTAssertTrue(text.waitForExistence(timeout: 20), "the note did not open")
        waitUntil("\(name) did not load") { (text.value as? String) == source }
        return text
    }

    private func keep(_ file: URL) {
        guard let dir = ProcessInfo.processInfo.environment["NIB_EXPORT_KEEP"] else { return }
        let to = URL(filePath: dir, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
        let target = to.appending(path: (UIDevice.current.userInterfaceIdiom == .phone ? "phone-" : "ipad-") + file.lastPathComponent)
        try? FileManager.default.removeItem(at: target)
        try? FileManager.default.copyItem(at: file, to: target)
    }

    static let sample = """
    ---
    tags: [export]
    ---
    # Export sample

    A claim[^1] with <b>bold</b>, <mark>marked</mark> and x<sup>2</sup>, see [[Other note|the other note]].

    > [!note] Keep this
    > Inside the callout.

    | Name | Value |
    |---|---|
    | one | 1 |
    | two | 2 |

    - [ ] open task
    - [x] done task

    $$
    \\int_0^1 x\\,dx = \\frac{1}{2}
    $$

    %%a comment%%

    [^1]: The source of the claim.

    """

    /// Both formats from one note with every construct: the PDF's text reads as the note does; the Word file is
    /// written whole (its text is checked on the Mac after the run, `textutil`).
    func testExportAsPDFAndWord() throws {
        let source = Self.sample
        _ = try open("Export", source: source, caret: source.utf16.count)
        app.element("mdnote.share").tap()
        app.buttons["Export as PDF"].firstMatch.tap()
        let pdfFile = exports.appending(path: "Export.pdf")
        waitUntil("no PDF written") { FileManager.default.fileExists(atPath: pdfFile.path) }
        let pdf = try XCTUnwrap(PDFDocument(url: pdfFile), "the PDF does not open")
        let s = (0..<pdf.pageCount).compactMap { pdf.page(at: $0)?.string }.joined(separator: "\n")
        for expected in ["Export sample", "A claim", "bold", "Keep this", "Inside the callout.", "Value", "two",
                         "open task", "The source of the claim.", "the other note"] {
            XCTAssertTrue(s.contains(expected), "the PDF has no \"\(expected)\": \(s)")
        }
        for absent in ["tags", "[!note]", "[^1]", "<b>", "a comment", "[["] {
            XCTAssertFalse(s.contains(absent), "the PDF shows \"\(absent)\": \(s)")
        }
        keep(pdfFile)

        app.element("mdnote.share").tap()
        app.buttons["Export as Word"].firstMatch.tap()
        let wordFile = exports.appending(path: "Export.docx")
        waitUntil("no Word file written") { FileManager.default.fileExists(atPath: wordFile.path) }
        let zip = try Data(contentsOf: wordFile)
        XCTAssertEqual(zip.prefix(2), Data("PK".utf8), "the Word file is not a zip")
        keep(wordFile)
        // The note itself is unchanged.
        XCTAssertEqual(try String(contentsOf: documents.appending(path: "Export.md"), encoding: .utf8), source)
    }

    /// A 2,000-line note: with the export held back six seconds (`-NibExportDelay`, DEBUG) the alert shows and answers
    /// while the work runs; Cancel stops it, nothing is written, and the note takes typing at once. Then it exports.
    func testLongExportShowsProgressAndCancels() throws {
        var lines = ["# Long"]
        for i in 0..<2000 { lines.append(i % 10 == 0 ? "## Part \(i)" : "Line \(i) with **bold** and a [[link]].") }
        let source = lines.joined(separator: "\n") + "\n"
        let text = try open("Long", source: source, caret: 0, extra: ["-NibExportDelay", "6"])
        app.element("mdnote.share").tap()
        app.buttons["Export as PDF"].firstMatch.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "no progress alert")
        XCTAssertTrue(alert.label.contains("Exporting"), alert.label)
        alert.buttons["Cancel"].tap()
        waitUntil("the alert stayed", timeout: 3) { !alert.exists }
        // The note answers at once after the Cancel, and the export wrote nothing.
        text.tap()
        app.typeText("Z")
        waitUntil("typing did not reach the note") { (text.value as? String)?.contains("Z") == true }
        RunLoop.current.run(until: Date().addingTimeInterval(4))
        XCTAssertFalse(FileManager.default.fileExists(atPath: exports.appending(path: "Long.pdf").path), "a cancelled export wrote its file")

        // Not cancelled, the same note exports.
        app.element("mdnote.share").tap()
        app.buttons["Export as PDF"].firstMatch.tap()
        let file = exports.appending(path: "Long.pdf")
        waitUntil("the long note did not export", timeout: 60) { FileManager.default.fileExists(atPath: file.path) }
        XCTAssertGreaterThan(PDFDocument(url: file)?.pageCount ?? 0, 20)
    }

    // MARK: Convert

    /// Every file under `url` with its bytes (a folder or package compared before and after).
    private func snapshot(_ url: URL) -> [String: Data] {
        var out: [String: Data] = [:]
        let base = url.standardizedFileURL.path
        if let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let f as URL in e where (try? f.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                out[String(f.standardizedFileURL.path.dropFirst(base.count))] = try? Data(contentsOf: f)
            }
        }
        return out
    }

    private func entries() -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: documents.path)) ?? [])
    }

    /// Convert to Betternotes Document: a new text document beside the note, opened, reading as the note does (the
    /// callout's title and body, the table, the picture); the note's file is unchanged.
    func testConvertToBetternotesDocument() throws {
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        let png = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 30)).pngData { ctx in
            UIColor.systemTeal.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        }
        try png.write(to: documents.appending(path: "pic.png"))
        let source = Self.sample + "\n![[pic.png]]\n"
        _ = try open("Convert", source: source, caret: source.utf16.count)
        let before = entries()
        let noteBytes = try Data(contentsOf: documents.appending(path: "Convert.md"))
        let tabMenu = app.element("editor.tabMenu")
        XCTAssertTrue(tabMenu.waitForExistence(timeout: 10))
        tabMenu.tap()
        let convert = app.element("tabMenu.convertToDocument")
        XCTAssertTrue(convert.waitForExistence(timeout: 5), "the tab menu has no Convert to Betternotes Document")
        convert.tap()
        let body = app.element("textdoc.text")
        XCTAssertTrue(body.waitForExistence(timeout: 30), "the new document did not open")
        waitUntil("the document has not the note's text") { ((body.value as? String) ?? "").contains("Inside the callout.") }
        let text = (body.value as? String) ?? ""
        for expected in ["Keep this", "The source of the claim.", "open task"] {
            XCTAssertTrue(text.contains(expected), "no \"\(expected)\" in \(text)")
        }
        for absent in ["[!note]", "[^1]", "tags:", "<b>"] {
            XCTAssertFalse(text.contains(absent), "\"\(absent)\" in \(text)")
        }
        let added = entries().subtracting(before)
        XCTAssertEqual(added.count, 1, "new entries \(added)")
        let package = documents.appending(path: try XCTUnwrap(added.first), directoryHint: .isDirectory)
        XCTAssertTrue(snapshot(package).keys.contains { $0.contains("/assets/") && $0.hasSuffix(".png") }, "the picture was not copied: \(snapshot(package).keys.sorted())")
        XCTAssertEqual(try Data(contentsOf: documents.appending(path: "Convert.md")), noteBytes, "the note changed")
    }

    /// Save as Markdown Note: a new note beside the document with its pictures in a new folder, opened; the
    /// document's package is unchanged, byte for byte.
    func testSaveAsMarkdownNote() throws {
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        launch(["-NibNewTextDoc", "Rich", "-NibTextSample", "mixed"])
        let body = app.element("textdoc.text")
        XCTAssertTrue(body.waitForExistence(timeout: 60), "the text document did not open")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let before = entries()
        let package = documents.appending(path: try XCTUnwrap(before.first { !$0.hasSuffix(".md") }), directoryHint: .isDirectory)
        let packageBytes = snapshot(package)
        let tabMenu = app.element("editor.tabMenu")
        XCTAssertTrue(tabMenu.waitForExistence(timeout: 10))
        tabMenu.tap()
        let save = app.element("tabMenu.saveAsMarkdownNote")
        XCTAssertTrue(save.waitForExistence(timeout: 5), "the tab menu has no Save as Markdown Note")
        save.tap()
        let note = app.element("mdnote.text")
        XCTAssertTrue(note.waitForExistence(timeout: 30), "the new note did not open")
        let added = entries().subtracting(before)
        let md = try XCTUnwrap(added.first { $0.hasSuffix(".md") }, "no new note: \(added)")
        let text = try String(contentsOf: documents.appending(path: md), encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("# Mixed document"), String(text.prefix(200)))
        // The sample has a picture: it goes into a new folder beside the note, which the note points to.
        let images = try XCTUnwrap(added.first { $0.hasSuffix(" images") }, "no images folder: \(added)")
        let files = (try? FileManager.default.contentsOfDirectory(atPath: documents.appending(path: images).path)) ?? []
        XCTAssertEqual(files.count, 1, "\(files)")
        XCTAssertTrue(text.contains("<\(images)/image-1."), "the note does not point to its picture: \(text)")
        // The cover thumbnail is the app's own (written when the document's tab goes to the background); the
        // document's files must be the same bytes.
        func content(_ s: [String: Data]) -> [String: Data] { s.filter { !$0.key.hasPrefix("/thumbs/") } }
        XCTAssertEqual(content(snapshot(package)), content(packageBytes), "the document's package changed")
    }
}
