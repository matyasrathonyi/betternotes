import XCTest

/// The Share and Export panel and its Export sheet, the Add Page panel's new rows,
/// More > Delete Specific Items, and Select Pages in the sidebar.
extension EditorTests {
    func testSharePanelExportSheetAndPrintPage() {
        // Share is a system menu (Send a Copy: This Page, Whole Notebook, Print submenu).
        openNewNotebook("Share S4")
        app.element("editor.share").tap()
        let wholeNotebook = app.element("share.wholeNotebook")
        XCTAssertTrue(wholeNotebook.waitForExistence(timeout: 5), "Share menu did not open")
        XCTAssertTrue(app.element("share.thisPage").exists)
        XCTAssertTrue(app.element("share.print").exists)
        attachScreenshot("s4w2-share-panel")
        app.element("share.print").tap()
        XCTAssertTrue(app.element("share.print.all").waitForExistence(timeout: 5), "Print submenu did not open")
        XCTAssertTrue(app.element("share.print.page").exists)
        attachScreenshot("s4w2-share-print")
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.7)).tap()
        XCTAssertTrue(app.element("share.print.all").waitForNonExistence(timeout: 5), "the Share menu did not close")
        app.element("editor.share").tap()
        XCTAssertTrue(wholeNotebook.waitForExistence(timeout: 5))
        wholeNotebook.tap()
        XCTAssertTrue(app.element("export.sheet").waitForExistence(timeout: 5), "Export sheet did not open")
        for card in ["PDF", "Image", "Nib", "Nib Ink"] {
            XCTAssertTrue(app.element("export.format.\(card)").exists, "missing \(card) card")
        }
        attachScreenshot("s4w2-export-sheet")
        app.element("export.close").tap()
    }

    func testAddPageRowsDeleteSpecificItemsAndSelectPages() {
        openNewNotebook("Select S4")
        app.element("editor.addPage").tap()
        XCTAssertTrue(app.element("panel.image").waitForExistence(timeout: 5), "Add Page panel has no Image row")
        XCTAssertTrue(app.element("panel.scan").exists)
        XCTAssertTrue(app.element("panel.takePhoto").exists)
        attachScreenshot("s4w2-add-page-panel")
        app.element("addPage.card.Current Template").tap()
        waitForStatus("pages=2;")

        // More > Erase by Type, one item per kind (each erases that kind at once).
        app.element("editor.more").tap()
        app.element("more.eraseByType").tap()
        let pen = app.element("more.erase.pen")
        XCTAssertTrue(pen.waitForExistence(timeout: 5), "Erase by Type did not open")
        attachScreenshot("s4w2-delete-specific-items")
        pen.tap()
        XCTAssertTrue(pen.waitForNonExistence(timeout: 5), "the More menu stayed open")

        // Select Pages from the sidebar's ... menu: select all, Rotate, Done.
        app.element("editor.sidebar").tap()
        app.element("sidebar.more").tap()
        app.buttons["Select Pages"].firstMatch.tap()
        let selectAll = app.element("sidebar.selectAll")
        XCTAssertTrue(selectAll.waitForExistence(timeout: 5), "Select Pages mode did not start")
        XCTAssertFalse(app.element("sidebar.newPage").exists, "the New tile stays hidden while selecting")
        selectAll.tap()
        attachScreenshot("s4w2-select-pages")
        app.element("sidebar.select.rotate").tap()
        // Two rotations sit on top of Add Page: one Undo turns a page back and keeps both pages.
        sleep(1)
        app.element("sidebar.selectDone").tap()
        app.element("editor.undo").tap()
        sleep(1)
        waitForStatus("pages=2;", "Undo after Rotate should undo a rotation, not the added page")
        XCTAssertTrue(app.element("sidebar.pageMenu.0").waitForExistence(timeout: 5))
    }
}
