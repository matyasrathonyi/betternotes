import XCTest

/// System search: the test library goes into Core Spotlight (`-NibSpotlightTest YES`), a Debug probe
/// (`-NibSpotlightProbe`, App/Debug/SpotlightProbe.swift) asks Core Spotlight for words the way the system's
/// search does, and a picked result opens through the user activity Spotlight sends, at the page that matched.
/// Fixtures are written as files: a notebook whose second page has a text box and a Markdown note.
@MainActor
final class SpotlightUITests: XCTestCase {
    private var app: XCUIApplication!
    private var root: URL!

    private let notebookID = "5E0A1C2B-0000-4000-8000-00000000A001"
    private let pages = ["5E0A1C2B-0000-4000-8000-00000000B001", "5E0A1C2B-0000-4000-8000-00000000B002",
                         "5E0A1C2B-0000-4000-8000-00000000B003"]

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = PhoneRun.orientation
        root = URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
            .appending(path: "spotlight-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        app?.terminate()
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private var documents: URL { root.appending(path: "Documents", directoryHint: .isDirectory) }
    private var support: URL { root.appending(path: "Support/Nib", directoryHint: .isDirectory) }

    // MARK: Fixtures

    private func writeNotebook() throws {
        let package = documents.appending(path: "Spotlight Bio.nibnote", directoryHint: .isDirectory)
        let fm = FileManager.default
        try fm.createDirectory(at: package.appending(path: "objects"), withIntermediateDirectories: true)
        try fm.createDirectory(at: package.appending(path: "ink"), withIntermediateDirectories: true)
        let pageJSON = pages.enumerated().map { i, id in
            let objects = i > 0 ? #", "objects": "objects/\#(id).json""# : ""
            return #"{ "id": "\#(id)", "size": { "w": 612, "h": 792 }, "paper": { "kind": "blank" }, "ink": "ink/\#(id).nibink", "inked": false\#(objects) }"#
        }.joined(separator: ",\n")
        let manifest = """
        { "format": "nib.notebook", "formatVersion": 3, "minReaderFormatVersion": 3, "id": "\(notebookID)",
          "title": "Spotlight Bio", "createdAt": "2026-12-10T10:00:00Z", "modifiedAt": "2026-12-10T10:00:00Z",
          "createdBy": { "app": "Nib" }, "pages": [\(pageJSON)] }
        """
        try Data(manifest.utf8).write(to: package.appending(path: "manifest.json"))
        // Page 2 and page 3 each hold one text box.
        for (page, text, id) in [(pages[1], "Zanzibarite crystals form slowly", "C001"), (pages[2], "Xylophonic reeds", "C002")] {
            let objects = """
            { "format": "nib.page.objects", "formatVersion": 0, "minReaderFormatVersion": 0, "pageId": "\(page)",
              "layers": [ { "id": "default", "visible": true, "locked": false, "opacity": 1, "items": [
                { "id": "ink-default", "type": "ink", "z": "a0", "src": "ink/\(page).nibink", "role": "main" },
                { "id": "5E0A1C2B-0000-4000-8000-00000000\(id)", "type": "text", "z": "a1",
                  "frame": { "x": 72, "y": 120, "w": 300, "h": 64 }, "rotation": 0, "opacity": 1, "locked": false,
                  "text": "\(text)" } ] } ] }
            """
            try Data(objects.utf8).write(to: package.appending(path: "objects/\(page).json"))
        }
    }

    private func writeNotes() throws {
        try Data("# Pantry\nQuokkaberry jam recipe\n".utf8).write(to: documents.appending(path: "Pantry.md"))
    }

    // MARK: Probe

    private static let words = "zanzibarite quokkaberry spotlight xylophonic"

    private func launch(open word: String? = nil, via: String? = nil) {
        app = XCUIApplication()
        var args = ["-NibStorageRoot", root.path, "-NibSpotlightTest", "YES", "-NibSpotlightProbe", Self.words,
                    "-libraryViewMode", "list", "-NibCoaches", "off", "-NibOnboarding", "off",
                    "-NibAppearance", "light", "-AppleLocale", "en_US", "-AppleLanguages", "(en)"]
        if let word { args += ["-NibSpotlightProbeOpen", word] }
        if let via { args += ["-NibSpotlightProbeOpenVia", via] }
        app.launchArguments = PhoneRun.arguments(args)
        app.launch()
        // With `open`, the result may open before the library is ever on screen.
        guard word == nil else { return }
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "library.new").firstMatch
            .waitForExistence(timeout: 30), "the library did not appear")
    }

    /// The probe's last report (it asks Core Spotlight for every word every 2 s; App/Debug/SpotlightProbe.swift).
    private func report() -> (results: [String: [String]], raw: String)? {
        guard let data = try? Data(contentsOf: support.appending(path: "spotlight-probe.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return (json["results"] as? [String: [String]] ?? [:], String(decoding: data, as: UTF8.self))
    }

    /// Items the last finished sweep wrote (-1 before one finished).
    private func sweepWritten() -> Int {
        guard let data = try? Data(contentsOf: support.appending(path: "spotlight-probe.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return -1 }
        return json["written"] as? Int ?? -1
    }

    /// The sweep's stage lines so far (seconds since launch and the step; App/System/SpotlightIndex.swift).
    private func stages() -> [String] {
        guard let data = try? Data(contentsOf: support.appending(path: "spotlight-probe.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        return json["stages"] as? [String] ?? []
    }

    /// Waits for a sweep that wrote at least `written` items. On a build server at load 200 to 460 each Core
    /// Spotlight call took up to a minute (client state 66 s, a delete 52 s), so the sweep needs minutes
    /// there: the wait goes on while the sweep moves to a new step and fails when it stays on one for 150 s.
    private func waitForSweep(written: Int) {
        var last = stages().last
        var moved = Date()
        let deadline = Date().addingTimeInterval(420)
        while Date() < deadline, sweepWritten() < written, Date().timeIntervalSince(moved) < 150 {
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            let now = stages().last
            if now != last { last = now; moved = Date() }
        }
        XCTAssertGreaterThanOrEqual(sweepWritten(), written, "the sweep did not finish: \(report()?.raw ?? "none")")
    }

    /// What Find in Betternotes' entity query returned for `word` in the probe's last report.
    private func intentIDs(_ word: String) -> [String]? {
        guard let data = try? Data(contentsOf: support.appending(path: "spotlight-probe.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return (json["intents"] as? [String: [String]])?[word]
    }

    /// Waits until the probe's answer for `word` passes `check` (the index is written a few seconds after the
    /// library settles).
    @discardableResult
    private func probeUntil(_ word: String, _ what: String, timeout: TimeInterval = 90,
                            _ check: ([String]) -> Bool) -> [String] {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let ids = report()?.results[word], check(ids) { return ids }
            RunLoop.current.run(until: Date().addingTimeInterval(1))
        }
        let state = (try? String(contentsOf: support.appending(path: "spotlight-state.json"), encoding: .utf8))?.count
        XCTFail("\(what): last report \(report()?.raw ?? "none"), state file \(state.map { "\($0) bytes" } ?? "missing")")
        return report()?.results[word] ?? []
    }

    /// Waits until the editor's page stack mostly shows the page labelled `label` ("Page 2"). The page number pill
    /// fades a moment after the editor opens and then leaves the accessibility tree, so the pages' own frames tell.
    private func waitForPage(_ label: String, _ what: String) {
        let stack = app.descendants(matching: .any).matching(identifier: "editor.pageStack").firstMatch
        XCTAssertTrue(stack.waitForExistence(timeout: 20), "\(what): the notebook did not open")
        let canvases = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'canvas.'"))
        var shown = "none"
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            let area = stack.frame
            let best = canvases.allElementsBoundByIndex.max { a, b in
                let x = a.frame.intersection(area), y = b.frame.intersection(area)
                return (x.isNull ? 0 : x.width * x.height) < (y.isNull ? 0 : y.width * y.height)
            }
            shown = best?.label ?? "none"
            if shown == label { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        XCTFail("\(what) opened at \(shown), not \(label)")
    }

    // MARK: Tests

    /// Words from a notebook page and a Markdown note are found, a note moved to the Trash Bin leaves the index, a
    /// picked page result opens the notebook at that page, and Shortcuts' search and open do the same.
    func testSpotlightFindsOpensAndForgets() throws {
        try writeNotebook()
        try writeNotes()
        launch()

        // This run's sweep first: Core Spotlight may still answer with an earlier run's records (same test domain)
        // until the sweep has rebuilt it, and its queries can be slow while it settles after an install.
        waitForSweep(written: 2)

        let pageID = "p:\(pages[1]):\(notebookID)"
        let found = probeUntil("zanzibarite", "the notebook page was not in Spotlight") { $0.contains(pageID) }
        XCTAssertFalse(found.contains("i:\(notebookID)"), "the notebook's own record matched a page word: \(found)")
        _ = probeUntil("quokkaberry", "the Markdown note was not in Spotlight") { $0 == ["i:md:Pantry.md"] }
        _ = probeUntil("spotlight", "the notebook title was not in Spotlight") { $0.contains("i:\(notebookID)") }

        // Shortcuts and Siri (Find in Betternotes) get the same results from the same index.
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline, intentIDs("zanzibarite")?.contains(pageID) != true {
            RunLoop.current.run(until: Date().addingTimeInterval(1))
        }
        XCTAssertEqual(intentIDs("zanzibarite")?.contains(pageID), true,
                       "Find in Betternotes did not return the page: \(report()?.raw ?? "none")")

        // A note moved to the Trash Bin leaves the index.
        app.element("notebook.Pantry.menu").tap()
        app.menuItem("docmenu.trash", label: "Move to Trash").tap()
        let confirm = app.alerts.buttons["Trash"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "no Move to Trash alert")
        confirm.tap()
        // A sweep of its own (two Core Spotlight calls, each up to a minute on a loaded build server).
        _ = probeUntil("quokkaberry", "the trashed note stayed in Spotlight", timeout: 200) { $0.isEmpty }

        // The sweep's counts and the main thread's longest Spotlight update, for the PR.
        print("SPOTLIGHT-PROBE \(report()?.raw ?? "none")")

        // Picking the page result (after a relaunch: the index outlives the run) opens the notebook at page 2.
        app.terminate()
        launch(open: "zanzibarite")
        waitForPage("Page 2", "the Spotlight result")

        // Open Search Result (Shortcuts) with a result Find in Betternotes returned opens page 3, though the notebook
        // was left open at page 2 (the relaunch restores it): the open moves the editor already on screen
        // (`OpenPlaces`, open at match).
        app.terminate()
        launch(open: "xylophonic", via: "intent")
        waitForPage("Page 3", "Open Search Result")
    }
}
