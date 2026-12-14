import XCTest

/// A new notebook with a cover has the cover as
/// page 1 and opens on page 2; Change Template on the cover page opens on the
/// Cover tab and changes that page; No Cover removes it, and Undo brings it back.
extension EditorTests {
    func testNewNotebookCoverIsPageOneAndChangeTemplateUpdatesIt() {
        app.element("library.new").tap()
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let name = app.element("newNotebook.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Covered W13A")
        app.element("newNotebook.template.grid").tap()
        XCTAssertTrue(app.setSwitch("newNotebook.coverToggle", on: true))
        app.element("newNotebook.create").tap()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 15))
        waitForStatus("pages=2;", "the cover is a page")
        waitForStatus("page=1;", "a new notebook opens on its first paper page")
        waitForStatus("pill=2 of 2;")
        attachScreenshot("w13a-new-notebook-page-2")

        // Go to Page 1: the cover.
        // More redesign: the panel's number field (Return goes).
        app.element("editor.more").tap()
        let goTo = app.element("more.goToPage.field")
        XCTAssertTrue(goTo.waitForExistence(timeout: 5))
        goTo.tap()
        goTo.typeText("1\n")
        waitForStatus("page=0;")
        waitForStatus("pill=1 of 2;")

        // Change Template on the cover page opens on the Cover tab; a new design changes page 1. More's
        // items belong to the page shown when it opened, so it is opened again on the cover.
        app.element("editor.more").tap()
        app.element("more.changeTemplate").tap()
        let apply = app.element("templateSheet.apply")
        XCTAssertTrue(apply.waitForExistence(timeout: 5), "template sheet did not open")
        let bundle = app.element("template.cover.bundle")
        XCTAssertTrue(bundle.waitForExistence(timeout: 3), "the sheet did not open on the Cover tab")
        bundle.tap()
        attachScreenshot("w13a-change-template-cover-tab")
        apply.tap()
        waitForStatus("pages=2;")
        waitForStatus("undo=1;")
        attachScreenshot("w13a-cover-changed")

        // No Cover: the cover page goes, Undo brings it back.
        app.element("editor.more").tap()
        app.element("more.changeTemplate").tap()
        XCTAssertTrue(apply.waitForExistence(timeout: 5))
        XCTAssertTrue(app.setSwitch("templateSheet.coverToggle", on: false), "the Cover switch did not turn off")
        apply.tap()
        waitForStatus("pages=1;", "No Cover did not remove the cover page")
        waitForStatus("pill=1 of 1;")
        app.element("editor.undo").tap()
        waitForStatus("pages=2;", "Undo did not bring the cover page back")
    }
}
