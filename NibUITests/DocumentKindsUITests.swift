import XCTest

/// Whiteboards and text documents. Each scene launches a fresh library with the DEBUG hooks
/// `-NibNewWhiteboard` / `-NibNewTextDoc` and a panel flag, then saves a screenshot to
/// `$NIB_SHOT_DIR` when set (pass `TEST_RUNNER_NIB_SHOT_DIR=<folder>` to xcodebuild).
@MainActor
final class DocumentKindsUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    private func launch(_ extra: [String]) {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "light"] + extra
        app.launch()
    }

    private var shotDirectory: URL? {
        ProcessInfo.processInfo.environment["NIB_SHOT_DIR"].map { URL(filePath: $0, directoryHint: .isDirectory) }
    }

    private func shot(_ name: String, settle: UInt32 = 2) {
        sleep(settle)
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = shotDirectory else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appending(path: "\(name).png"))
    }

    private func board(_ panel: String?, strokes: Int = 0) {
        var args = ["-NibNewWhiteboard", "S6b Board"]
        if strokes > 0 { args += ["-NibBoardStrokes", String(strokes)] }
        if let panel { args += ["-NibBoardPanel", panel] }
        launch(args)
        XCTAssertTrue(app.element("board.canvas").waitForExistence(timeout: 20), "whiteboard did not open")
    }

    private func text(_ panel: String?, empty: Bool = false) {
        var args = ["-NibNewTextDoc", "Cell Biology"] + TextMode.args
        if empty { args.append("-NibEmptyTextDoc") }
        if let panel { args += ["-NibTextPanel", panel] }
        launch(args)
        XCTAssertTrue(app.element("textdoc.text").waitForExistence(timeout: 20), "text document did not open")
    }

    // MARK: Whiteboard scenes

    func testBoardEmpty() { board(nil); shot("wb-01-empty") }
    func testBoardThousandsOfStrokes() { board(nil, strokes: 3000); shot("wb-02-3000-strokes", settle: 3) }
    func testBoardMinimap() {
        board("minimap", strokes: 3000)
        XCTAssertTrue(app.element("board.minimap").waitForExistence(timeout: 10))
        shot("wb-03-minimap", settle: 3)
    }
    func testBoardAddMenu() {
        board("add")
        XCTAssertTrue(app.element("import-menu-viewMore").waitForExistence(timeout: 10))
        shot("wb-04-add-menu")
    }
    func testBoardTemplatesGallery() {
        board("gallery")
        XCTAssertTrue(app.element("templates.addToBoard").waitForExistence(timeout: 10))
        shot("wb-05-templates-gallery")
    }
    func testBoardTemplateAdded() { board("template"); shot("wb-06-template-kwl", settle: 3) }
    func testBoardMore() {
        board("more")
        XCTAssertTrue(app.element("board.backgroundPattern").waitForExistence(timeout: 10))
        shot("wb-07-more")
    }
    func testBoardSidebar() {
        board("sidebar")
        XCTAssertTrue(app.element("board.row.0").waitForExistence(timeout: 10))
        shot("wb-08-boards-sidebar")
    }
    func testBoardExport() {
        board("export")
        XCTAssertTrue(app.element("export.confirm").waitForExistence(timeout: 10))
        shot("wb-09-export")
    }
    func testBoardZoomMenu() {
        board(nil, strokes: 3000)
        let zoom = app.element("zoom_level_button")
        XCTAssertTrue(zoom.waitForExistence(timeout: 10))
        zoom.tap()
        shot("wb-10-zoom-menu")
    }

    // MARK: Text document scenes

    func testTextEmpty() { text(nil, empty: true); shot("td-01-empty") }
    func testTextSample() { text(nil); shot("td-02-sample") }
    func testTextSlashMenu() {
        // A real "/" typed at the start of the empty last paragraph.
        text("caretEnd")
        let body = app.element("textdoc.text")
        sleep(2)
        app.typeText("/")
        let opened = app.element("textdoc.slashMenu").waitForExistence(timeout: 6)
        if !opened { shot("td-03-slash-missing", settle: 0) }
        let tail = String((body.value as? String ?? "?").suffix(30)).debugDescription
        XCTAssertTrue(opened, "slash menu did not open; text ends with \(tail); debug: \(app.element("textdoc.debug").label)")
        shot("td-03-slash-menu", settle: 0)
        let early = app.element("textdoc.debug").label
        shot("td-03b-slash-menu-later", settle: 2)
        print("S6B-DEBUG early=\(early) later=\(app.element("textdoc.debug").label) menu=\(app.element("textdoc.slashMenu").exists) text=\(String((body.value as? String ?? "?").suffix(20)).debugDescription)")
        // Picking a row removes the "/" and turns the paragraph into that block.
        let row = app.element("slash.Check List")
        if !row.isHittable { app.element("textdoc.slashMenu").swipeUp() }
        row.tap()
        XCTAssertFalse(app.element("textdoc.slashMenu").waitForExistence(timeout: 2), "menu stayed open")
        XCTAssertFalse((body.value as? String ?? "").hasSuffix("/"), "the / was not removed")
        shot("td-03-slash-menu")
    }
    func testTextFormat() {
        text("format")
        XCTAssertTrue(app.element("format.style.heading1").waitForExistence(timeout: 10))
        shot("td-04-format-styles")
    }
    /// Tables are edited in place: a cell is a text field inside the document.
    func testTextTableCellEditsInline() {
        text(nil)
        let cell = app.element("textdoc.table.cell.1.1")
        XCTAssertTrue(cell.waitForExistence(timeout: 5), "the table's live cells are not in the document")
        // The caret goes where the cell is touched: tap after the text. A plain `tap()` lands on the text view's
        // activation point, the start of its text, and the first Cmd-Right after it does not move the caret in the
        // simulator.
        cell.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        app.typeText(" and RNA")
        XCTAssertTrue(app.element("textdoc.table.cell.1.1").waitForExistence(timeout: 2))
        XCTAssertEqual(app.element("textdoc.table.cell.1.1").value as? String, "Holds DNA and RNA")
        shot("td-06-table-edit")
    }

    /// Release QA C1: the cell menu's edits go through `TableEdit` (NibKit). On the sample table Add Column and Add Row
    /// add a column and a row where they did, and Delete Column and Delete Row take them away again.
    func testTextTableCellMenuAddsAndDeletes() {
        text(nil)
        let cell = app.element("textdoc.table.cell.1.1")
        XCTAssertTrue(cell.waitForExistence(timeout: 5), "the table's live cells are not in the document")
        func count(_ prefix: String) -> Int {
            app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).count
        }
        let columns = count("textdoc.table.cell.0."), rows = count("textdoc.table.cell.") / max(1, columns)
        func menu(_ r: Int, _ c: Int, _ title: String) {
            app.element("textdoc.table.cell.\(r).\(c)").press(forDuration: 1.2)
            let item = app.buttons[title]
            XCTAssertTrue(item.waitForExistence(timeout: 5), "no \(title) in the cell menu")
            item.tap()
            RunLoop.current.run(until: Date().addingTimeInterval(1))
        }
        menu(1, 0, "Add Column")
        XCTAssertEqual(count("textdoc.table.cell.0."), columns + 1, "Add Column")
        XCTAssertEqual(app.element("textdoc.table.cell.1.1").value as? String ?? "", "", "the new column is not after the cell")
        menu(1, 1, "Add Row")
        XCTAssertEqual(count("textdoc.table.cell.") / (columns + 1), rows + 1, "Add Row")
        shot("td-08-table-menu-added")
        menu(2, 1, "Delete Row")
        menu(1, 1, "Delete Column")
        XCTAssertEqual(count("textdoc.table.cell.0."), columns, "Delete Column")
        XCTAssertEqual(count("textdoc.table.cell.") / columns, rows, "Delete Row")
        XCTAssertEqual(app.element("textdoc.table.cell.1.1").value as? String, "Holds DNA", "a cell moved")
        shot("td-09-table-menu-deleted")
    }

    func testTextColumnEditsInline() {
        text(nil)
        let column = app.element("textdoc.column.0")
        XCTAssertTrue(column.waitForExistence(timeout: 5), "the columns block has no live text views")
        column.tap()
        app.typeText("Cell wall: ")
        let value = app.element("textdoc.column.0").value as? String ?? ""
        XCTAssertTrue(value.contains("Cell wall: ") && value.contains("Plant cell"), "column text is \(value)")
        shot("td-07-column-edit")
    }

    func testTextMore() { text("more"); shot("td-05-more") }

    // MARK: Library New menu

    func testLibraryNewWhiteboardAndTextDoc() {
        launch([])
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 15))
        app.element("library.new").tap()
        shot("lib-01-new-menu", settle: 1)
        app.menuItem("library.new.whiteboard", label: "Whiteboard").tap()
        XCTAssertTrue(app.element("board.canvas").waitForExistence(timeout: 20), "New > Whiteboard did not open a board")
        shot("lib-02-new-whiteboard")
    }

    func testLibraryNewTextDoc() {
        launch([])
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 15))
        app.element("library.new").tap()
        app.menuItem("library.new.textDoc", label: "Document").tap()
        XCTAssertTrue(app.element("textdoc.text").waitForExistence(timeout: 20), "New > Text Doc did not open a document")
        shot("lib-03-new-textdoc")
    }
}
