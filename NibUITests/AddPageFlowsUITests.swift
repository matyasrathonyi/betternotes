import XCTest

/// Page flows: the Add Page panel, the template sheet from Add Page and Change Template,
/// Go to Page, and the sidebar page menu (Add Page After popover, Rotate at once).
extension EditorTests {
    func testAddPagePanelTemplateSheetAndGoToPage() {
        openNewNotebook("Pages S4")

        app.element("editor.addPage").tap()
        let current = app.element("addPage.card.Current Template")
        XCTAssertTrue(current.waitForExistence(timeout: 5), "Add Page panel did not open")
        XCTAssertTrue(app.element("addPage.placement").exists)
        attachScreenshot("s4-add-page-panel")
        current.tap()
        waitForStatus("pages=2;")

        // More from Templates...: the template sheet without the Cover tab; Done adds a page.
        app.element("editor.addPage").tap()
        app.element("panel.moreTemplates").tap()
        let apply = app.element("templateSheet.apply")
        XCTAssertTrue(apply.waitForExistence(timeout: 5), "template sheet did not open from Add Page")
        XCTAssertFalse(app.element("templateSheet.tab").exists, "Add Page's sheet should have no Cover tab")
        app.element("newNotebook.template.dotted").tap()
        attachScreenshot("s4-more-from-templates")
        apply.tap()
        waitForStatus("pages=3;")
        waitForStatus("page=2;")

        // Change Template: the sheet with the Cover tab; Done changes the page (one undo step).
        app.element("editor.undo").tap()
        waitForStatus("pages=2;")
        app.element("editor.more").tap()
        app.element("more.changeTemplate").tap()
        XCTAssertTrue(apply.waitForExistence(timeout: 5), "template sheet did not open from Change Template")
        XCTAssertTrue(app.element("templateSheet.tab").exists)
        app.element("newNotebook.template.ruled-wide").tap()
        attachScreenshot("s4-change-template-sheet")
        apply.tap()
        waitForStatus("pages=2;")
        waitForStatus("undo=1;")

        // Go to Page (More redesign): the panel's number field; Return goes.
        app.element("editor.more").tap()
        let goTo = app.element("more.goToPage.field")
        XCTAssertTrue(goTo.waitForExistence(timeout: 5))
        goTo.tap()
        goTo.typeText("1")
        attachScreenshot("s4-go-to-page")
        goTo.typeText("\n")
        waitForStatus("page=0;")
    }

    /// Add page speed: a template card adds the page in the same turn as the panel closes. A stroke drawn
    /// on the new page at once is kept through close and reopen, and Undo takes the stroke, then the page.
    func testTemplateCardPageTakesAStrokeAtOnce() {
        openNewNotebook("Card At Once")
        // The tool persists between runs (an earlier test can leave the eraser): pick the pen.
        selectWriting()
        XCTAssertTrue(app.element("tool.pen").waitForExistence(timeout: 5))
        if !status.contains("tool=pen;") { app.element("tool.pen").tap() }
        waitForStatus("tool=pen;")
        app.element("editor.addPage").tap()
        let card = app.element("addPage.card.Current Template")
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.tap()
        // No wait for the landing: the new page's canvas is there and draws straight away.
        let canvas = app.element("canvas.1")
        XCTAssertTrue(canvas.waitForExistence(timeout: 2), "the new page's canvas did not attach")
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.3))
            .press(forDuration: 0.05, thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.35)))
        waitForStatus("pages=2;")
        waitForStatus("page=1;")
        waitForStatus("strokes=1;", "the stroke on the new page was not taken")

        app.element("editor.close").tap()
        let item = app.element("notebook.Card At Once")
        XCTAssertTrue(item.waitForExistence(timeout: 15))
        item.tap()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 15))
        waitForStatus("pages=2;", "the new page was not saved")
        waitForStatus("strokes=1;", "the stroke on the new page was not saved")

        // Undo after a reopen starts empty, so check the undo order in a fresh add: stroke first, then the page.
        app.element("editor.addPage").tap()
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.tap()
        waitForStatus("pages=3;")
        inject()
        waitForStatus("undo=1;")
        app.element("editor.undo").tap()
        waitForStatus("pages=3;")
        app.element("editor.undo").tap()
        waitForStatus("pages=2;", "Undo did not take the added page")
    }

    func testSidebarAddPageAfterAndRotate() {
        openNewNotebook("Sidebar S4")
        app.element("editor.sidebar").tap()
        let menu = app.element("sidebar.pageMenu.0")
        XCTAssertTrue(menu.waitForExistence(timeout: 5))

        menu.tap()
        app.element("pageMenu.addAfter").tap()  // the page options card
        let current = app.element("addPage.card.Current Template")
        XCTAssertTrue(current.waitForExistence(timeout: 5), "Add Page After did not open the Add Page panel")
        XCTAssertFalse(app.element("addPage.placement").exists, "the sidebar's Add Page panel has no placement control")
        attachScreenshot("s4-sidebar-add-page-after")
        current.tap()
        waitForStatus("pages=2;")

        // Rotate acts at once, 90 degrees clockwise; Undo turns it back.
        menu.tap()
        app.element("pageMenu.rotate").tap()
        waitForStatus("undo=1;")
        attachScreenshot("s4-sidebar-rotated")
    }
}
