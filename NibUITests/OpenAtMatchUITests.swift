import XCTest

/// A library search hit opens its item at the match. The seeded library
/// (`-NibSeedLibrary open-at-match`, App/Debug/OpenAtMatchSeed.swift) has one item of each kind with "quokkafind" away
/// from its start; the search page starts with that word. Each test taps that item's hit and checks the match shows:
/// the notebook's own find bar with a match, the system find bar on the word in a Document and a Markdown note, the
/// card in a study set. The board's text has been in the library index since system search,
/// so its hit is listed above the Cards group; no test opens it yet. With `TEST_RUNNER_NIB_SHOT_DIR=<folder>` the screenshots are written there.
@MainActor
final class OpenAtMatchUITests: XCTestCase {
    var app: XCUIApplication!
    static let word = "quokkafind"

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = PhoneRun.orientation
    }

    private var shotDirectory: URL? {
        ProcessInfo.processInfo.environment["NIB_SHOT_DIR"].map { URL(filePath: $0, directoryHint: .isDirectory) }
    }

    private func save(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: shot)
        a.name = PhoneRun.isPhone ? "iphone-" + name : name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = shotDirectory else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: dir.appending(path: "\(PhoneRun.isPhone ? "iphone-" : "")\(name).png"))
        try? Data(app.debugDescription.utf8).write(to: dir.appending(path: "\(PhoneRun.isPhone ? "iphone-" : "")\(name).tree.txt"))
    }

    /// Launches on the seeded library's search page and taps the hit `search.hit.<title>.<page>.text`.
    private func openHit(title: String, page: Int, kind: String, containing words: String? = nil) {
        app = XCUIApplication()
        app.launchArguments = PhoneRun.arguments(["-NibStorageRoot", "uitest-\(UUID().uuidString)", "-NibSeedLibrary", "open-at-match",
                               "-NibScene", "library-search", "-NibSearchText", Self.word,
                               "-NibAppearance", "light", "-NibAnyInput", "-NibCoaches", "off",
                               "-libraryViewMode", "grid", "-librarySort", "modified"] + TextMode.args)
        app.launch()
        let id = "search.hit.\(title).\(page).text"
        // Two hits on one page share the identifier: the one whose snippet (in its label) has `words`.
        let hit = words.map { w in
            app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@", id, w)).firstMatch
        } ?? app.element(id)
        // The results list builds its rows as they come into view: a hit far down (the Cards group after every
        // page hit, with the keyboard up) is not there until the list is scrolled toward it.
        let anyHit = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'search.hit.'")).firstMatch
        if !hit.waitForExistence(timeout: 10), anyHit.waitForExistence(timeout: 30), !hit.waitForExistence(timeout: 5) {
            hideFullKeyboard()
            for _ in 0..<6 where !hit.exists { app.swipeUp(velocity: .slow) }
        }
        if !hit.waitForExistence(timeout: 5) {
            save("open-at-match-\(kind)-nohit")
            XCTFail("no library search hit for \(title), page \(page)")
            return
        }
        // The results list may hold the hit out of view (iPhone, or a keyboard up): scroll until it can be tapped.
        // A full keyboard from the search field can cover the last result: hidden with its own key, as a person would.
        if !hit.isHittable { hideFullKeyboard() }
        // Toward the hit: up when it is below the middle, down when above (under the field or the bar).
        let middle = app.windows.firstMatch.frame.midY
        for _ in 0..<6 where !hit.isHittable {
            if hit.frame.midY > middle { app.swipeUp(velocity: .slow) } else { app.swipeDown(velocity: .slow) }
        }
        XCTAssertTrue(hit.isHittable, "the hit for \(title) cannot be tapped: \(hit.frame)")
        hit.tap()
    }

    /// A full keyboard from the search field is hidden with its own key, as a person would.
    private func hideFullKeyboard() {
        let kb = app.keyboards.firstMatch
        guard kb.exists, kb.frame.height > 150 else { return }
        let hide = kb.descendants(matching: .any).matching(NSPredicate(format:
            "label ==[c] 'Hide keyboard' OR identifier ==[c] 'Hide keyboard' OR label ==[c] 'dismiss' OR identifier ==[c] 'dismiss'")).firstMatch
        if hide.exists && hide.isHittable { hide.tap() } else { kb.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.88)).tap() }
        Thread.sleep(forTimeInterval: 1.0)
    }

    /// The notebook's own find bar (`FindBar`, NotebookSearchViews.swift) with a match counted.
    private func expectFindBar(_ kind: String) {
        let bar = app.element("find.bar")
        XCTAssertTrue(bar.waitForExistence(timeout: 30), "no find bar after opening the \(kind) hit")
        let count = app.element("find.count")
        XCTAssertTrue(count.waitForExistence(timeout: 10))
        let counted = NSPredicate { _, _ in count.label.contains("match") && !count.label.contains("No matches") }
        let waited = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: counted, object: nil)], timeout: 15)
        Thread.sleep(forTimeInterval: 1.0)
        save("open-at-match-\(kind)")
        XCTAssertEqual(waited, .completed, "find bar count: \(count.label)")
        XCTAssertEqual(app.element("find.query").label.trimmingCharacters(in: .whitespaces), Self.word)
    }

    /// The system find bar (Documents and Markdown notes) with the word in its field, the opened hit's match current
    /// ("2 of 2": the item holds the word twice and the later hit was opened), and Next stepping on (wraps to "1 of 2").
    private func expectSystemFind(_ kind: String) {
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 30), "no find bar after opening the \(kind) hit")
        let filled = NSPredicate { _, _ in (field.value as? String)?.localizedCaseInsensitiveContains(Self.word) == true }
        let waited = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: filled, object: nil)], timeout: 10)
        Thread.sleep(forTimeInterval: 1.0)
        save("open-at-match-\(kind)")
        XCTAssertEqual(waited, .completed, "find field holds \(String(describing: field.value))")
        keyboardCheck(kind)
        let count = app.element("find.resultLabel")
        XCTAssertTrue(count.waitForExistence(timeout: 20), "no match count in the find bar")
        let current = NSPredicate { _, _ in count.label == "2 of 2" }
        let opened = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: current, object: nil)], timeout: 20)
        XCTAssertEqual(opened, .completed, "the opened hit's match is not the current one: \(count.label)")
        let next = app.element("find.nextButton")
        XCTAssertTrue(next.waitForExistence(timeout: 20))
        next.tap()
        let stepped = NSPredicate { _, _ in count.label == "1 of 2" }
        // Generous waits: on a loaded build server the bar took over 5 s to count the step.
        let moved = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: stepped, object: nil)], timeout: 20)
        Thread.sleep(forTimeInterval: 0.8)
        save("open-at-match-\(kind)-next")
        XCTAssertEqual(moved, .completed, "Next did not step: \(count.label)")
    }

    /// With the full software keyboard (a simulator with keyboard minimisation off, KeyboardEmptyStatesUITests' note):
    /// the find bar's field would bring it up over the match; it goes at once and the bar stays at the bottom with the
    /// word. Nothing to check when only the minimised bar comes up (a hardware keyboard keeps the field focused).
    private func keyboardCheck(_ kind: String) {
        Thread.sleep(forTimeInterval: 1.5)
        let kb = app.keyboards.firstMatch
        let full = kb.exists && kb.frame.height > 150
        save("open-at-match-\(kind)-keyboard")
        XCTAssertFalse(full, "the full keyboard is up over the \(kind): \(kb.frame)")
        XCTAssertTrue(app.searchFields.firstMatch.exists, "the find bar went with the keyboard")
    }

    func testNotebook() {
        openHit(title: "Find Notebook", page: 3, kind: "notebook")
        expectFindBar("notebook")
    }

    func testDocument() {
        openHit(title: "Find Document", page: 1, kind: "document", containing: "deep in the document")
        XCTAssertTrue(app.element("textdoc.text").waitForExistence(timeout: 30), "the document did not open")
        expectSystemFind("document")
    }

    func testMarkdownNote() {
        openHit(title: "Find Note", page: 1, kind: "markdown", containing: "line ninety")
        XCTAssertTrue(app.element("mdnote.text").waitForExistence(timeout: 30), "the note did not open")
        expectSystemFind("markdown")
    }

    func testStudySet() {
        openHit(title: "Find Cards", page: 1, kind: "studyset")
        let card = app.element("studyset.card.24")
        XCTAssertTrue(card.waitForExistence(timeout: 30), "card 25 is not in the list")
        let shown = NSPredicate { _, _ in card.isHittable }
        let waited = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: shown, object: nil)], timeout: 10)
        save("open-at-match-studyset")
        XCTAssertEqual(waited, .completed, "card 25 is not on screen: \(card.frame)")
    }
}
