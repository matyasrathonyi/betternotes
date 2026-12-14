import XCTest

/// After-screenshots on the sample library (dark, Small text), one test per surface so a
/// failed step only loses its own shot. Attachments are named `w11b-<defect>`; run with
/// `-only-testing:NibUITests/SampleSurfaceShots` and export the attachments from the result bundle.
@MainActor
final class SampleSurfaceShots: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    private func launch(_ extra: [String], steps: String? = nil, editor: Bool = false) {
        app = XCUIApplication()
        var args = ["-NibStorageRoot", "uitest-w11b-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                    "-NibAppearance", "dark", "-libraryViewMode", "grid", "-librarySort", "modified",
                    "-editorPreferences", "<7b7d>", "-editorToolState", "<>", "-NibAnyInput",
                    "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryS",
                    "-AppleLocale", "en_US", "-AppleLanguages", "(en)",
                    // Scene shots: pageless documents.
                    "-NibTextPageView", "NO"] + extra
        if let steps {
            args += ["-NibSceneSteps", editor ? "tap:tool.writing;key:pen;wait:0.6;" + steps + ";objects:done" : steps]
        }
        app.launchArguments = args
        app.launch()
        if editor { XCTAssertTrue(app.element("scene.done").waitForExistence(timeout: 40), "scene steps did not finish") }
    }

    private func shot(_ name: String, settle: TimeInterval = 1.2) {
        Thread.sleep(forTimeInterval: settle)
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = "w11b-\(name)"
        a.lifetime = .keepAlways
        add(a)
    }

    /// The Lasso's options panel opens on its first use in a fresh launch; a tap on the dark margin
    /// left of the page closes it without touching the page.
    private func closeLassoPanel() {
        guard app.staticTexts["Lasso Tool"].exists else { return }
        point(60, 760).tap()
        Thread.sleep(forTimeInterval: 0.8)
    }

    private func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
    }

    private func tapMenu(_ label: String) {
        let item = app.menuItems[label].exists ? app.menuItems[label] : app.buttons[label].firstMatch
        if item.waitForExistence(timeout: 4) { item.tap() } else { XCTFail("no \(label)") }
    }

    func testBookmarksEmptyHint() {
        launch(["-NibOpenNotebook", "Math"], steps: "tap:editor.sidebar;wait:0.8", editor: true)
        app.element("sidebar.filter").tap()
        tapMenu("Bookmarks Only")
        shot("QA2-002-bookmarks-empty")
    }

    func testLinkBoxSelectsOnLassoTap() {
        launch(["-NibOpenNotebook", "Biology", "-NibHideSoftwareKeyboard"],
               steps: "tap:tool.text;wait:0.6;objtap:150,640;wait:0.8;objects:type=https://example.com;objects:link=https://example.com;objects:endEditing;wait:0.6;tap:tool.lasso;wait:0.6;objtap:200,652;wait:1",
               editor: true)
        closeLassoPanel()
        shot("QA2-004-link-selected")
        let more = app.element("selection.more")
        if more.waitForExistence(timeout: 4) {
            more.tap()
            XCTAssertTrue(app.buttons["Open Link"].waitForExistence(timeout: 4) || app.menuItems["Open Link"].exists, "no Open Link")
            shot("QA2-004-link-more-open-link")
        }
    }

    func testLongPressNearLink() {
        launch(["-NibOpenNotebook", "Biology", "-NibHideSoftwareKeyboard"],
               steps: "tap:tool.text;wait:0.6;objtap:150,640;wait:0.8;objects:type=https://example.com;objects:link=https://example.com;objects:endEditing;wait:0.6;tap:tool.lasso;wait:0.6;objects:deselect",
               editor: true)
        closeLassoPanel()
        // A real press on empty paper above the link, so the menu shows above the touch and the link
        // stays in view under it.
        point(488, 608).press(forDuration: 1.0)
        shot("QA2-005-longpress-near-link")
    }

    func testShapeCommentSelected() {
        launch(["-NibOpenNotebook", "Biology"],
               steps: "tap:tool.shapes;wait:0.5;tap:shapeTool.rectangle;drag:100,420,280,520;wait:0.8;objects:comment=Check the area;objects:dismissMenu;objects:deselect;tap:tool.lasso;wait:0.6;objtap:190,470;wait:0.6;objects:dismissMenu",
               editor: true)
        closeLassoPanel()
        shot("QA2-007-comment-badge-selected")
    }

    func testConnectorBarClearsShape() {
        launch(["-NibOpenNotebook", "Biology"],
               steps: "tap:tool.shapes;wait:0.5;tap:shapeTool.rectangle;drag:100,420,280,560;wait:0.8;tap:tool.shapes;wait:0.5;tap:shapeTool.elbow;drag:280,490,430,360;wait:0.8",
               editor: true)
        shot("QA2-009-connector-bar")
    }

    func testHoldOnSelectedShape() {
        launch(["-NibOpenNotebook", "Biology"],
               steps: "tap:tool.shapes;wait:0.5;tap:shapeTool.rectangle;drag:100,420,280,520;wait:0.8;objects:dismissMenu;tap:tool.lasso;wait:0.6;objtap:190,470;wait:0.6;objects:dismissMenu",
               editor: true)
        closeLassoPanel()
        shot("QA2-010-before-hold")
        // The rectangle's centre on screen (page point 190,470 on the centred Biology page).
        point(505, 542).press(forDuration: 1.0)
        shot("QA2-010-after-hold")
        // The shape's own menu (Zoom | Add Link | Add Comment) may show above the bar; the
        // page's menu (with Start Typing) must not.
        XCTAssertFalse(app.buttons["Start Typing"].exists || app.menuItems["Start Typing"].exists, "the page menu opened on the selection")
    }

    func testRotateHandleNearPageBottom() {
        launch(["-NibOpenNotebook", "Biology"],
               steps: "tap:tool.shapes;wait:0.5;tap:shapeTool.rectangle;drag:160,690,330,760;wait:0.8;objects:dismissMenu",
               editor: true)
        shot("QA2-011-rotate-handle")
    }

    func testTapeOverConnector() {
        launch(["-NibOpenNotebook", "Biology"],
               steps: "tap:tool.shapes;wait:0.5;tap:shapeTool.rectangle;drag:100,420,280,520;wait:0.8;tap:tool.shapes;wait:0.5;tap:shapeTool.elbow;drag:280,470,420,700;wait:0.8;objects:deselect;tap:tool.lasso;wait:0.6;objtap:190,470;wait:0.6;objects:dismissMenu;objects:moveBy=0,-30;wait:0.6;objects:deselect;tap:tool.writing;key:pen;wait:0.6;objects:addTape=360,600,520,600;wait:1",
               editor: true)
        closeLassoPanel()
        shot("QA2-017-tape-over-connector")
    }

    func testShareAndExportFits() {
        launch(["-NibOpenNotebook", "Biology"], steps: "", editor: true)
        app.element("editor.share").tap()
        let row = app.element("share.thisPage")
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        shot("QA2-015-share")
        // Every item shows in full, so the menu has nothing to scroll (QA2-015).
        let last = app.element("share.present")
        XCTAssertTrue(last.exists)
        XCTAssertLessThan(last.frame.maxY, app.windows.firstMatch.frame.maxY - 40)
    }

    func testDataFormatPage() {
        launch(["-NibDocumentMenu", "Biology"])
        let export = app.element("docmenu.export")
        XCTAssertTrue(export.waitForExistence(timeout: 20))
        export.tap()
        let options = app.element("export.toggleOptions")
        XCTAssertTrue(options.waitForExistence(timeout: 8))
        options.tap()
        shot("QA2-016-options")
        app.element("export.dataFormat").tap()
        shot("QA2-016-data-format")
    }

    func testNewPanelArrow() {
        launch([])
        let new = app.element("library.new")
        XCTAssertTrue(new.waitForExistence(timeout: 20))
        new.tap()
        shot("QA2-021-new-panel") // QA2-021 is parked: the system's glass arrow stays.
    }

    func testStudyOptionsArrow() {
        launch(["-NibStudySet", "Spanish Verbs", "-NibStudyPanel", "study"])
        let options = app.element("study.options")
        XCTAssertTrue(options.waitForExistence(timeout: 25))
        options.tap()
        XCTAssertTrue(app.element("study.option.shuffle").waitForExistence(timeout: 5))
        shot("QA2-021-study-options-arrow")
    }

    func testSettingsDocumentEditingPortrait() {
        launch([], steps: "wait:1.5;present:settings")
        let row = app.element("settings.documentEditing")
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        XCUIDevice.shared.orientation = .portrait
        shot("QA2-027-doc-editing-portrait", settle: 2)
        XCUIDevice.shared.orientation = .landscapeLeft
        shot("QA2-027-doc-editing-landscape", settle: 2)
    }

    func testNewBoard() {
        launch(["-NibNewWhiteboard", "Showcase Undo Board"])
        XCTAssertTrue(app.element("editor.undo").waitForExistence(timeout: 25))
        shot("QA2-028-new-board", settle: 2)
    }

    func testSlashMenuTall() {
        launch(["-NibSimulatedKeyboard", "388", "-NibNewTextDoc", "Showcase Text Slash Sim", "-NibEmptyTextDoc", "-NibTextPanel", "slash"])
        XCTAssertTrue(app.element("textdoc.slashMenu").waitForExistence(timeout: 25))
        shot("QA2-029-slash-keyboard", settle: 2)
        XCUIDevice.shared.orientation = .portrait
        shot("QA2-029-slash-portrait", settle: 2.5)
    }

    func testLassoMoreMenuPortrait() {
        launch(["-NibOpenNotebook", "Biology", "-NibImagePlayground", "on"],
               steps: "tap:tool.lasso;wait:0.6;loop:40,60,520,260;wait:0.8", editor: true)
        XCUIDevice.shared.orientation = .portrait
        Thread.sleep(forTimeInterval: 2)
        let more = app.element("selection.more")
        if more.waitForExistence(timeout: 5) { more.tap() }
        shot("lasso-more-portrait", settle: 1.5)
    }

    func testLassoMoreMenuLandscape() {
        launch(["-NibOpenNotebook", "Biology", "-NibImagePlayground", "on"],
               steps: "tap:tool.lasso;wait:0.6;loop:40,60,520,260;wait:0.8", editor: true)
        closeLassoPanel()
        let more = app.element("selection.more")
        if more.waitForExistence(timeout: 5) { more.tap() }
        shot("lasso-more-landscape", settle: 1.5)
    }

    func testStickyHandwritingHandsOverToPen() {
        launch(["-NibOpenNotebook", "Biology"],
               steps: "tap:tool.stickyNote;wait:0.8;objtap:260,360;wait:1;tap:sticky.handwriting;wait:1", editor: true)
        shot("sticky-handwriting-pen")
    }

    func testSelectModeStudySetCover() {
        launch(["-NibSeedStudySet", "Spanish Verbs"])
        let view = app.element("library.viewOptions")
        XCTAssertTrue(view.waitForExistence(timeout: 20))
        view.tap()
        let select = app.element("library.select")
        if select.waitForExistence(timeout: 4) { select.tap() } else { tapMenu("Select") }
        shot("select-studyset")
    }
}
