import XCTest

/// The rule: every switch from the library to the editor is the editor sliding up from the bottom,
/// whatever started it (`LibrarySlide`, App/Editor/LibrarySlide.swift). One test per path, each on its own seeded
/// library: the path brings the editor up and the test waits until it rests at the top of the screen, then goes back
/// to the library. DEBUG builds stop (`assertionFailure`, the app crashes and the test fails) when the editor comes
/// up or goes another way, so every path here also checks the routing.
/// `TEST_RUNNER_NIB_OPEN_MOTION` passes `-NibOpenMotion` (`system`: the behaviour before, for the paired timings).
/// `TEST_RUNNER_NIB_SLIDE_HOLD` seconds each landed editor stays (default 2), for screen recordings.
@MainActor
final class LibrarySlideUITests: XCTestCase {
    var app: XCUIApplication!
    private var root = ""

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        root = "slide-\(UUID().uuidString)"
    }

    private var hold: TimeInterval {
        Double(ProcessInfo.processInfo.environment["NIB_SLIDE_HOLD"] ?? "") ?? 2
    }

    /// `ready`: the element that shows the launch is done (a restored editor hides the library under it).
    private func launch(seed: Bool = true, ready: String = "library.new", _ extra: [String] = []) {
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", root, "-libraryViewMode", "grid", "-librarySort", "modified",
                               "-NibCoaches", "off", "-AppleLocale", "en_US", "-AppleLanguages", "(en)"]
        if seed { app.launchArguments += ["-NibSeedLibrary", "perf", "-NibSeedCount", "6", "-NibSeedPDF", "1"] }
        if let motion = ProcessInfo.processInfo.environment["NIB_OPEN_MOTION"], !motion.isEmpty {
            app.launchArguments += ["-NibOpenMotion", motion]
        }
        // `TEST_RUNNER_NIB_EXTRA_ARGS`: more launch arguments, space separated (`-NibPerfLog`).
        if let more = ProcessInfo.processInfo.environment["NIB_EXTRA_ARGS"], !more.isEmpty {
            app.launchArguments += more.split(separator: " ").map(String.init)
        }
        app.launchArguments += extra
        app.launch()
        XCTAssertTrue(app.element(ready).waitForExistence(timeout: 60), "no \(ready)")
        Thread.sleep(forTimeInterval: 1.5)
    }

    /// The editor is up and at rest: its Home button exists, is hittable and sits at the top of the screen.
    private func expectEditorLanded(_ path: String, timeout: TimeInterval = 20, hold: TimeInterval? = nil) {
        let home = app.element("editor.close")
        XCTAssertTrue(home.waitForExistence(timeout: timeout), "\(path): no editor")
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, !(home.isHittable && home.frame.minY < 120) { Thread.sleep(forTimeInterval: 0.1) }
        XCTAssertTrue(home.isHittable, "\(path): the editor's Home button is not hittable")
        XCTAssertLessThan(home.frame.minY, 120, "\(path): the editor is not at rest at the top")
        Thread.sleep(forTimeInterval: hold ?? self.hold)
    }

    /// Home: back to the library (the slide down).
    private func goHome() {
        let home = app.element("editor.close")
        home.tap()
        // Back where the open started: the library grid or its search page.
        XCTAssertTrue(home.waitForNonExistence(timeout: 15), "the editor stayed after Home")
        let back = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier IN {'library.new', 'search.field'}")).firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 15), "no library after Home")
        Thread.sleep(forTimeInterval: 1.5)
    }

    private func tapCover(_ title: String) {
        let cell = app.element("notebook.\(title)")
        XCTAssertTrue(cell.waitForExistence(timeout: 10), "no notebook \(title)")
        cell.tap()
    }

    // MARK: Opening an existing notebook

    func testCoverInGrid() {
        launch()
        tapCover("Notebook 5")
        expectEditorLanded("grid cover")
        goHome()
    }

    func testRowInList() {
        launch(["-libraryViewMode", "list"])
        tapCover("Notebook 4")
        expectEditorLanded("list row")
        goHome()
    }

    func testPDFCover() {
        launch()
        tapCover("PDF 1")
        expectEditorLanded("PDF cover")
        goHome()
    }

    func testSearchTitleResult() {
        launch()
        app.element("library.search").tap()
        let field = app.element("search.field")
        XCTAssertTrue(field.waitForExistence(timeout: 5), "no search field")
        field.tap()
        field.typeText("Notebook 3")
        Thread.sleep(forTimeInterval: 1.5)
        tapCover("Notebook 3")
        expectEditorLanded("search title result")
        goHome()
    }

    func testSearchRecents() {
        launch()
        tapCover("Notebook 2")
        expectEditorLanded("first open")
        goHome()
        app.element("library.search").tap()
        let recent = app.element("search.recent.Notebook 2")
        XCTAssertTrue(recent.waitForExistence(timeout: 5), "no recent")
        Thread.sleep(forTimeInterval: 1)
        recent.tap()
        expectEditorLanded("search recents")
        goHome()
    }

    /// Home keeps the tabs: the library's Open Tabs menu goes back to one.
    func testOpenTabsMenu() {
        launch()
        tapCover("Notebook 1")
        expectEditorLanded("first open")
        goHome()
        app.element("library.openTabs").tap()
        let row = app.buttons["Notebook 1"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "no Open Tabs row")
        row.tap()
        expectEditorLanded("open tabs menu")
        goHome()
    }

    /// Closing the last tab goes back to the library (the slide down).
    func testCloseLastTab() {
        launch()
        tapCover("Notebook 6")
        expectEditorLanded("open")
        app.element("editor.tabClose").tap()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 15), "no library after closing the tab")
        Thread.sleep(forTimeInterval: 1.5)
    }

    /// A window that showed its editor at quit comes back to it after the library loaded.
    func testRestoreAtLaunch() {
        launch()
        tapCover("Notebook 3")
        expectEditorLanded("open")
        // The tabs are saved when the app goes to the background.
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 2)
        app.terminate()
        launch(seed: false, ready: "editor.close")
        expectEditorLanded("restore at launch")
        goHome()
    }

    // MARK: New documents

    private func choose(_ id: String) {
        app.element("library.new").tap()
        let row = app.element("library.new.\(id)")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "no row \(id)")
        row.tap()
    }

    func testQuickNote() {
        launch()
        choose("quickNote")
        expectEditorLanded("quick note")
        goHome()
    }

    func testNewNotebook() {
        launch()
        app.element("library.new").tap()
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let create = app.element("newNotebook.create")
        XCTAssertTrue(create.waitForExistence(timeout: 5), "no New Notebook sheet")
        Thread.sleep(forTimeInterval: 1)
        create.tap()
        expectEditorLanded("new notebook")
        goHome()
    }

    /// New Notebook with a double tap on Create (the sheet no longer holds the slide: `SheetRelease`): one
    /// notebook and one editor, the sheet gone under the landed editor, and the library's colour back after Home (a
    /// presenter left dimmed would pale `+ New`). `TEST_RUNNER_NIB_EXTRA_ARGS=-NibSheetHoldOld YES` runs the old wait.
    func testNewNotebookDoubleCreate() {
        launch()
        let tintBefore = color(of: app.element("library.new"))
        app.element("library.new").tap()
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let create = app.element("newNotebook.create")
        XCTAssertTrue(create.waitForExistence(timeout: 5), "no New Notebook sheet")
        Thread.sleep(forTimeInterval: 1)
        create.doubleTap()
        expectEditorLanded("new notebook")
        XCTAssertFalse(app.element("newNotebook.create").exists, "the New Notebook sheet is still there over the editor")
        XCTAssertFalse(app.element("editor.tab.1").exists, "two tabs")
        goHome()
        let tintAfter = color(of: app.element("library.new"))
        XCTAssertLessThan(zip(tintBefore, tintAfter).map { abs($0 - $1) }.max() ?? 1, 0.08,
                          "+ New changed colour after New Notebook: \(tintBefore) -> \(tintAfter)")
        let made = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'notebook.Untitled Notebook'"))
        XCTAssertTrue(made.firstMatch.waitForExistence(timeout: 10), "no new notebook in the library")
        let titles = Set(made.allElementsBoundByIndex.map(\.identifier)
            .filter { !$0.hasSuffix(".menu") && !$0.hasSuffix(".date") && !$0.hasSuffix(".favorite") })
        XCTAssertEqual(titles.count, 1, "Create made \(titles.count) notebooks")
    }

    /// The screen's colour (r, g, b in 0...1) a few points inside the element's leading edge, at its middle height.
    private func color(of element: XCUIElement) -> [Double] {
        let shot = XCUIScreen.main.screenshot().image
        guard let cg = shot.cgImage else { return [] }
        let scale = Double(cg.width) / Double(shot.size.width)
        let f = element.frame
        let x = Int((f.minX + 8) * scale), y = Int(f.midY * scale)
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: -Double(x), y: -Double(cg.height - 1 - y), width: Double(cg.width), height: Double(cg.height)))
        return px.prefix(3).map { Double($0) / 255 }
    }

    // MARK: Frame captures

    /// Open and close of the heaviest fixtures (`-NibSeedLibrary perf-pages`: "Perf 300 Inked", "Perf 500 PDF"), each
    /// twice, for a screen recording (`xcrun simctl io recordVideo`) checked frame by frame.
    /// `TEST_RUNNER_NIB_EXTRA_ARGS=-NibOpenBeforeSlideOld YES` opens as a library in
    /// iCloud storage does (no open off the main thread before the slide); add `-NibSlowOpenMs 300`
    /// for a slow iCloud open.
    /// Runs only with `TEST_RUNNER_NIB_FRAME_CAPTURE=1`.
    func testHeavyOpenCloseFrames() throws {
        // A capture harness (300 and 500 page fixtures, minutes): only when asked, not in regular runs.
        try XCTSkipUnless(ProcessInfo.processInfo.environment["NIB_FRAME_CAPTURE"] == "1",
                          "TEST_RUNNER_NIB_FRAME_CAPTURE=1 runs it")
        launch(seed: false, ["-NibSeedLibrary", "perf-pages"])
        for title in ["Perf 300 Inked", "Perf 500 PDF", "Perf 300 Inked", "Perf 500 PDF"] {
            let cell = app.element("notebook.\(title)")
            XCTAssertTrue(cell.waitForExistence(timeout: 240), "no notebook \(title)")
            Thread.sleep(forTimeInterval: 1)
            cell.tap()
            expectEditorLanded(title)
            goHome()
        }
    }

    /// Capture harness for the close with a changed first page: the grid sorted by date, the notebook that stands last
    /// opens, gets a scribble on its first page and closes, twice. The library must come back with that notebook's new
    /// cover already in the first place (before, the cover and the place changed in one frame 0.5 to 1.4 s after the
    /// slide down). Runs only with `TEST_RUNNER_NIB_FRAME_CAPTURE=1`.
    func testCloseChangedCoverFrames() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["NIB_FRAME_CAPTURE"] == "1",
                          "TEST_RUNNER_NIB_FRAME_CAPTURE=1 runs it")
        launch()
        PathGesture.window = app.windows.firstMatch.frame
        // The seeded notebooks whose cover is their first page (Notebook 1 and 4 have designed covers).
        for (round, title) in ["Notebook 2", "Notebook 3"].enumerated() {
            XCTAssertNotEqual(firstNotebookInGrid(), title)
            app.element("notebook.\(title)").tap()
            expectEditorLanded(title)
            let f = firstPageFrame()
            func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: f.minX + f.width * x, y: f.minY + f.height * y) }
            // A thick zigzag across the top of page 1, so the cover visibly changes.
            let y = 0.12 + Double(round) * 0.1
            try PathGesture.draw([point(0.15, y), point(0.3, y + 0.06), point(0.45, y), point(0.6, y + 0.06),
                                  point(0.75, y)], duration: 0.6)
            Thread.sleep(forTimeInterval: 1)
            goHome()
            XCTAssertEqual(firstNotebookInGrid(), title, "the closed notebook is not first in the date-sorted grid")
        }
    }

    /// Home after writing on a notebook's first page: in the date-sorted grid the notebook is first as soon as the
    /// editor is gone (before, it moved there only when the rescan after the slide came back, 0.5 to 1.4 s later).
    func testClosedNotebookFirstAtOnce() throws {
        launch()
        PathGesture.window = app.windows.firstMatch.frame
        let title = "Notebook 2" // its cover is its first page
        XCTAssertNotEqual(title, firstNotebookInGrid(), "already first")
        app.element("notebook.\(title)").tap()
        expectEditorLanded(title, hold: 0.5)
        let f = firstPageFrame()
        try PathGesture.draw([CGPoint(x: f.minX + f.width * 0.2, y: f.minY + f.height * 0.15),
                              CGPoint(x: f.minX + f.width * 0.7, y: f.minY + f.height * 0.2)], duration: 0.5)
        Thread.sleep(forTimeInterval: 1)
        let home = app.element("editor.close")
        home.tap()
        XCTAssertTrue(home.waitForNonExistence(timeout: 15), "the editor stayed after Home")
        XCTAssertEqual(firstNotebookInGrid(), title, "the closed notebook was not first when the library came back")
    }

    /// Titles of the grid's notebook cells in reading order.
    private func notebooksInGrid() -> [String] {
        let cells = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'notebook.'"))
            .allElementsBoundByIndex.filter { cell in
                cell.frame.width > 40 && ![".date", ".favorite", ".menu"].contains { cell.identifier.hasSuffix($0) }
            }
        return cells.sorted { a, b in
            abs(a.frame.minY - b.frame.minY) > 20 ? a.frame.minY < b.frame.minY : a.frame.minX < b.frame.minX
        }.map { String($0.identifier.dropFirst("notebook.".count)) }
    }

    /// The on-screen part of the first page (the editor opens a seeded notebook there; the pen is the tool).
    private func firstPageFrame() -> CGRect {
        let canvas = app.element("canvas.0")
        XCTAssertTrue(canvas.waitForExistence(timeout: 10), "no first page")
        let f = canvas.frame.intersection(app.windows.firstMatch.frame)
        XCTAssertGreaterThan(f.height, 200, "the first page is not on screen")
        return f
    }

    private func firstNotebookInGrid() -> String { notebooksInGrid().first ?? "" }

    func testWhiteboard() {
        launch()
        choose("whiteboard")
        XCTAssertTrue(app.element("board.canvas").waitForExistence(timeout: 20), "no board")
        expectEditorLanded("whiteboard")
        goHome()
    }

    func testTextDocument() {
        launch()
        choose("textDoc")
        XCTAssertTrue(app.element("textdoc.text").waitForExistence(timeout: 20), "no text document")
        expectEditorLanded("text document")
        goHome()
    }
}
