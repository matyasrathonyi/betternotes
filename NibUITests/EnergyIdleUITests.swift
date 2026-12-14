import XCTest

/// Energy guards: every screen at rest keeps the display asleep. On the iPad at rest every
/// editor and the library present nothing and the main thread sleeps; these
/// tests keep it that way. Each opens one screen, waits for it to settle, then reads the app's
/// counters (`-NibEnergyProbe`, element `debug.energy`, App/System/EnergyRegistry.swift) twice, `window` seconds apart,
/// and fails if in between a display link ticked or still runs, an update link asks for continuous updates, an ink
/// surface presented a frame, or an animation that never ends is alive. The failure names the owner.
///
/// `testEndlessDriftIsCaught` is the guard's own check: with the old endless drift (`-NibInkIdleRounds 0`) the empty
/// library must fail the same rule.
@MainActor
final class EnergyIdleUITests: XCTestCase {
    var app: XCUIApplication!
    private let window: TimeInterval = 6

    override func setUp() async throws {
        continueAfterFailure = false
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
    }

    private func launch(_ extra: [String], root: String? = nil) {
        app = XCUIApplication.freshLibrary()
        if let root, let i = app.launchArguments.firstIndex(of: "-NibStorageRoot") { app.launchArguments[i + 1] = root }
        app.launchArguments += ["-NibEnergyProbe", "-NibTestHooks", "-NibAnyInput", "-NibAppearance", "light",
                                "-NibCoaches", "off", "-AppleLocale", "en_US", "-AppleLanguages", "(en)"] + extra
        app.launch()
    }

    // MARK: Counts

    private struct Counts {
        var fields: [String: String] = [:]
        var owners: [String: [String: Int]] = [:]

        init(_ line: String) {
            for part in line.split(separator: ";") {
                guard let eq = part.firstIndex(of: "=") else { continue }
                fields[String(part[..<eq])] = String(part[part.index(after: eq)...])
            }
            for group in (fields["detail"] ?? "").split(separator: "|") {
                guard let colon = group.firstIndex(of: ":") else { continue }
                var d: [String: Int] = [:]
                for item in group[group.index(after: colon)...].split(separator: ",") {
                    guard let slash = item.lastIndex(of: "/"), let n = Int(item[item.index(after: slash)...]) else { continue }
                    d[String(item[..<slash])] = n
                }
                owners[String(group[..<colon])] = d
            }
        }

        func int(_ k: String) -> Int { Int(fields[k] ?? "") ?? -1 }
        func by(_ k: String) -> [String: Int] { owners[k] ?? [:] }
    }

    private func read() -> Counts {
        let e = app.element("debug.energy")
        XCTAssertTrue(e.waitForExistence(timeout: 10), "no debug.energy element (is -NibEnergyProbe on?)")
        let line = (e.value as? String) ?? ""
        XCTAssertNotNil(Counts(line).fields["t"], "debug.energy has no counts: \(line)")
        return Counts(line)
    }

    /// What kept the display awake between `a` and `b`, one phrase each; empty when the screen rested.
    private func awake(_ a: Counts, _ b: Counts) -> [String] {
        var out: [String] = []
        for (k, v) in b.by("ticks").sorted(by: { $0.key < $1.key }) where v - (a.by("ticks")[k] ?? 0) > 0 {
            out.append("display link \(k): \(v - (a.by("ticks")[k] ?? 0)) frames")
        }
        for (k, v) in b.by("running").sorted(by: { $0.key < $1.key }) where v > 0 { out.append("display link \(k): \(v) running") }
        for (k, v) in b.by("cont").sorted(by: { $0.key < $1.key }) where v > 0 { out.append("update link \(k): \(v) continuous") }
        let frames = b.int("eframes") - a.int("eframes")
        if frames > 0 { out.append("ink: \(frames) frames") }
        for (k, v) in b.by("inf").sorted(by: { $0.key < $1.key }) where v > 0 { out.append("animation \(k): \(v) endless") }
        return out
    }

    private func attach(_ name: String, _ a: Counts, _ b: Counts) {
        let text = "before: \(a.fields)\nafter: \(b.fields)\n"
        let att = XCTAttachment(string: text)
        att.name = name
        att.lifetime = .keepAlways
        add(att)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Settles `settle` seconds, then fails if anything kept the display awake over `window` seconds.
    private func assertRests(_ name: String, settle: TimeInterval = 4, file: StaticString = #filePath, line: UInt = #line) {
        Thread.sleep(forTimeInterval: settle)
        let a = read()
        Thread.sleep(forTimeInterval: window)
        let b = read()
        attach(name, a, b)
        let wakes = b.int("wakes") - a.int("wakes")
        print("[EnergyIdle] \(name): wakes \(wakes) in \(window) s; timers \(b.by("timers")); enabled \(b.by("enabled"))")
        XCTAssertEqual(awake(a, b), [], "\(name): the display did not rest", file: file, line: line)
    }

    // MARK: Screens

    func testLibraryWithItemsRests() {
        launch(["-NibSeedLibrary", "showcase"])
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 30), "the library did not appear")
        assertRests("library")
    }

    /// The empty library's drawing drifts 2 rounds (about 14 s after its draw-in), then rests.
    func testEmptyLibraryRestsAfterTheDrift() {
        launch([])
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 30), "the library did not appear")
        let deadline = Date().addingTimeInterval(40)
        var c = read()
        while !c.by("inf").isEmpty, Date() < deadline {
            Thread.sleep(forTimeInterval: 2)
            c = read()
        }
        assertRests("empty library", settle: 1)
    }

    func testEndlessDriftIsCaught() {
        launch(["-NibInkIdleRounds", "0"])
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 30), "the library did not appear")
        Thread.sleep(forTimeInterval: 20)
        let a = read()
        Thread.sleep(forTimeInterval: 2)
        let b = read()
        attach("endless drift", a, b)
        // Any endless animation: the drift's layer is named by the nearest app view (InkAnimationView).
        XCTAssertTrue(awake(a, b).contains { $0.hasPrefix("animation ") }, "the endless drift was not counted: \(b.fields)")
        print("[EnergyIdle] endless drift: \(b.by("inf"))")
    }

    func testNotebookRests() {
        launch(["-NibSeedLibrary", "showcase", "-NibOpenNotebook", "Biology"])
        XCTAssertTrue(app.element("canvas.0").waitForExistence(timeout: 30), "the notebook did not open")
        assertRests("notebook")
    }

    func testWhiteboardRests() {
        launch(["-NibNewWhiteboard", "Energy Board", "-NibBoardStrokes", "300"])
        XCTAssertTrue(app.element("board.canvas").waitForExistence(timeout: 30), "the whiteboard did not open")
        assertRests("whiteboard")
    }

    func testTextDocumentRests() {
        launch(["-NibNewTextDoc", "Cell Biology"] + TextMode.args)
        XCTAssertTrue(app.element("textdoc.text").waitForExistence(timeout: 30), "the text document did not open")
        assertRests("text document")
    }

    func testMarkdownNoteRests() throws {
        let root = URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
            .appending(path: "energy-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let documents = root.appending(path: "Documents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        let body = "# Energy\n\nA note at rest.\n\n- [ ] one\n- [x] two\n\n" + (1...40).map { "Line \($0) of the note." }.joined(separator: "\n") + "\n"
        try Data(body.utf8).write(to: documents.appending(path: "Energy.md"))
        launch(["-NibMarkdownAutoNameOff", "YES"], root: root.path)
        let tile = app.element("notebook.Energy")
        XCTAssertTrue(tile.waitForExistence(timeout: 30), "the library did not show the note")
        tile.tap()
        XCTAssertTrue(app.element("mdnote.text").waitForExistence(timeout: 30), "the note did not open")
        assertRests("markdown note")
    }
}
