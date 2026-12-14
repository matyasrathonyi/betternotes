import XCTest

/// Saved pen styles: save the pen from the pen popover, change pen, bring the style back from
/// its tile, draw with it; Save Current Style refuses a pen already saved; Edit Saved Styles reorders and deletes.
@MainActor
final class SavedPenStylesUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication.freshLibrary()
        // `-NibSqueezeStyles`: the squeeze palette's Saved Styles slot, hidden by default.
        app.launchArguments += ["-NibTestHooks", "-NibAnyInput", "-NibSqueezeStyles", "-NibAppearance", "dark", "-NibCoaches", "off",
                                "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>"]
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 20))
        app.element("library.new").tap()
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let name = app.element("newNotebook.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Saved styles")
        app.element("newNotebook.template.grid").tap()
        XCTAssertTrue(app.setSwitch("newNotebook.coverToggle", on: false))
        app.element("newNotebook.create").tap()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 20))
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testSaveApplyReorderDelete() {
        // Brush pen, the thick slot, Dotted, the first colour slot.
        setPen(type: "brush", width: 2, color: 0, dash: "dotted")
        openPenPopover()
        let save = app.element("pen.saveStyle")
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertTrue(save.isEnabled, "Save Current Style is off before anything is saved")
        save.tap()
        let tile0 = app.element("savedStyle.0")
        XCTAssertTrue(tile0.waitForExistence(timeout: 5), "no tile after Save Current Style")
        XCTAssertEqual(tile0.value as? String, "1", "the saved style is not shown as the current pen")
        XCTAssertFalse(save.isEnabled, "Save Current Style still on for a pen already saved")
        XCTAssertTrue(app.element("pen.saveStyle.note").exists, "no footnote for the refused save")
        shot("popover-one-style")
        close()

        // Ball pen, the thin slot, solid, the third colour: another pen. Save it too.
        setPen(type: "ball", width: 0, color: 2, dash: "solid")
        openPenPopover()
        XCTAssertEqual(app.element("savedStyle.0").value as? String, "0", "the brush style still shown as the current pen")
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(app.element("savedStyle.1").waitForExistence(timeout: 5))
        XCTAssertEqual(app.element("savedStyle.1").value as? String, "1")

        // The brush style's tile brings it back; the popover stays open.
        app.element("savedStyle.0").tap()
        settle(0.6)
        XCTAssertEqual(app.element("savedStyle.0").value as? String, "1", "tapping the tile did not bring the style back")
        XCTAssertEqual(app.element("penType.brush").value as? String, "1", "the pen type is not the style's")
        shot("popover-two-styles")
        close()
        XCTAssertEqual(app.element("options.width.2").value as? String, "1", "the thick slot is not selected")
        XCTAssertEqual(app.element("options.color.0").value as? String, "1", "the first colour is not selected")

        // A stroke draws with the brush.
        let before = strokes()
        let a = app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.5))
        a.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.55)))
        settle(1)
        XCTAssertEqual(strokes(), before + 1, "the stroke did not land")
        let dump = command("pkdump")
        XCTAssertTrue(dump.contains("brush"), "the stroke is not a brush stroke: \(dump)")

        // Edit Saved Styles: drag the second above the first, then delete the (now) second.
        openPenPopover()
        app.element("pen.savedStyles").tap()
        let row0 = app.cells["savedStyles.row.0"], row1 = app.cells["savedStyles.row.1"]
        XCTAssertTrue(row1.waitForExistence(timeout: 5), "Edit Saved Styles shows no rows")
        let label0 = row0.staticTexts.firstMatch.label, label1 = row1.staticTexts.firstMatch.label
        XCTAssertTrue(label0.hasPrefix("Brush Pen") && label0.hasSuffix("Dotted"), "first row: \(label0)")
        XCTAssertTrue(label1.hasPrefix("Ball Pen") && label1.hasSuffix("Solid"), "second row: \(label1)")
        shot("edit-saved-styles")
        let grip = reorderControl(row1).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        grip.press(forDuration: 0.6, thenDragTo: reorderControl(row0).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)))
        settle(1)
        XCTAssertTrue(app.cells["savedStyles.row.0"].staticTexts.firstMatch.label.hasPrefix("Ball Pen"), "the drag did not reorder")
        deleteRow(app.cells["savedStyles.row.1"])
        settle(1)
        XCTAssertFalse(app.cells["savedStyles.row.1"].exists, "the row was not deleted")
        XCTAssertTrue(app.cells["savedStyles.row.0"].staticTexts.firstMatch.label.hasPrefix("Ball Pen"))
        app.navigationBars.buttons.firstMatch.tap()
        settle(0.8)
        XCTAssertTrue(app.element("savedStyle.0").waitForExistence(timeout: 5))
        XCTAssertFalse(app.element("savedStyle.1").exists, "the pen popover still shows two styles")
        XCTAssertTrue((app.element("savedStyle.0").label).hasPrefix("Ball Pen"), "the pen popover's order is not the list's")
        close()
    }

    /// The squeeze palette's Saved Styles flyout at both palette sides; a style picked from another tool
    /// applies and closes the palette; Save Current Style from the flyout adds one.
    func testPaletteStylesFlyout() {
        setPen(type: "brush", width: 2, color: 0, dash: "dotted")
        openPenPopover()
        app.element("pen.saveStyle").tap()
        XCTAssertTrue(app.element("savedStyle.0").waitForExistence(timeout: 5))
        close()
        // Another tool: the highlighter.
        app.typeKey("h", modifierFlags: [])
        settle(0.5)

        let size = app.windows.firstMatch.frame.size
        for (side, x) in [("left", 0.25), ("right", 0.75)] {
            squeeze(at: CGPoint(x: size.width * x, y: size.height * 0.55))
            let opener = app.element("squeeze.styles")
            XCTAssertTrue(opener.waitForExistence(timeout: 5), "\(side): no Saved Styles slot on the palette")
            opener.tap()
            XCTAssertTrue(app.element("squeeze.style.0").waitForExistence(timeout: 3), "\(side): the flyout shows no style")
            XCTAssertTrue(app.element("squeeze.style.save").exists, "\(side): no Save Current Style item")
            XCTAssertFalse(app.element("squeeze.style.save").isEnabled, "\(side): Save is on while the highlighter is the tool")
            shot("palette-styles-\(side)")
            app.element("debug.squeeze").tap()
            settle(0.8)
        }

        squeeze(at: CGPoint(x: size.width * 0.5, y: size.height * 0.55))
        app.element("squeeze.styles").tap()
        let item = app.element("squeeze.style.0")
        XCTAssertTrue(item.waitForExistence(timeout: 3))
        item.tap()
        settle(1)
        XCTAssertFalse(app.element("squeeze.palette").exists, "the palette stayed open after a style pick")
        XCTAssertEqual(app.element("options.width.2").value as? String, "1", "the style's width slot is not selected")
        XCTAssertEqual(app.element("options.color.0").value as? String, "1", "the style's colour is not selected")
        openPenPopover()
        XCTAssertEqual(app.element("savedStyle.0").value as? String, "1", "the pen is not the saved style")
        XCTAssertEqual(app.element("penType.brush").value as? String, "1")
        close()

        // Save from the flyout: another width, then Save Current Style; a second item appears and the flyout stays.
        _ = command("width 6")
        squeeze(at: CGPoint(x: size.width * 0.5, y: size.height * 0.55))
        app.element("squeeze.styles").tap()
        let save = app.element("squeeze.style.save")
        XCTAssertTrue(save.waitForExistence(timeout: 3))
        XCTAssertTrue(save.isEnabled, "Save is off for a pen not saved yet")
        save.tap()
        XCTAssertTrue(app.element("squeeze.style.1").waitForExistence(timeout: 3), "Save from the flyout added nothing")
        XCTAssertFalse(app.element("squeeze.style.save").isEnabled, "Save still on for the pen just saved")
        shot("palette-styles-two")
    }

    private func squeeze(at p: CGPoint) {
        let field = app.element("debug.squeezeAt")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        settle(0.3)
        field.typeText(String(format: "%.1f,%.1f", p.x, p.y) + "\n")
        app.element("debug.squeeze").tap()
        XCTAssertTrue(app.element("squeeze.palette").waitForExistence(timeout: 5), "the palette did not open")
        settle(0.4)
    }

    // MARK: Helpers

    private func setPen(type: String, width: Int, color: Int, dash: String) {
        openPenPopover()
        app.element("penType.\(type)").tap()
        settle(0.5)
        close()
        let slot = app.element("options.width.\(width)")
        XCTAssertTrue(slot.waitForExistence(timeout: 5))
        if (slot.value as? String) != "1" { slot.tap(); settle(0.5) }
        slot.tap()
        let tile = app.element("stroke.\(dash)")
        XCTAssertTrue(tile.waitForExistence(timeout: 5), "Stroke Settings did not open")
        tile.tap()
        settle(0.5)
        close()
        let c = app.element("options.color.\(color)")
        XCTAssertTrue(c.waitForExistence(timeout: 5))
        if (c.value as? String) != "1" { c.tap(); settle(0.5) }
    }

    private func openPenPopover() {
        let pen = app.element("tool.pen")
        if !pen.waitForExistence(timeout: 5) { app.typeKey("p", modifierFlags: []) }
        XCTAssertTrue(pen.waitForExistence(timeout: 10), "no pen button")
        for _ in 0..<3 {
            pen.tap()
            if app.element("penType.ball").waitForExistence(timeout: 2.5) { return }
        }
        XCTFail("the pen popover did not open")
    }

    private func close() {
        for _ in 0..<2 where app.element("penType.ball").exists || app.element("stroke.solid").exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.85)).tap()
            settle(1)
        }
    }

    private func reorderControl(_ cell: XCUIElement) -> XCUIElement {
        let grip = cell.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Reorder'")).firstMatch
        XCTAssertTrue(grip.waitForExistence(timeout: 3), "no reorder control on the row")
        return grip
    }

    /// The row's red minus (the system delete accessory, which XCUITest does not list as a button: it sits at the
    /// row's leading edge), then the Delete action it reveals.
    private func deleteRow(_ cell: XCUIElement) {
        XCTAssertTrue(cell.waitForExistence(timeout: 3), "no row to delete")
        let minus = cell.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 22, dy: 0))
        let confirm = app.buttons["Delete"]
        for _ in 0..<2 where !confirm.exists {
            minus.tap()
            _ = confirm.waitForExistence(timeout: 3)
        }
        if !confirm.exists { print("SAVED-STYLES row buttons: \(cell.buttons.allElementsBoundByIndex.map(\.label))") }
        XCTAssertTrue(confirm.exists, "the minus did not reveal Delete")
        confirm.tap()
    }

    private func strokes() -> Int {
        let status = (app.element("debug.status").value as? String) ?? app.element("debug.status").label
        let part = status.split(separator: ";").first { $0.hasPrefix("strokes=") }
        return part.flatMap { Int($0.dropFirst(8)) } ?? -1
    }

    private func command(_ text: String) -> String {
        let field = app.element("debug.cmd")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let answer = app.element("debug.answer")
        let before = (answer.value as? String) ?? ""
        // After a drawn stroke the first tap can land before the field takes focus: tap again until it has it.
        for _ in 0..<3 {
            field.tap()
            settle(0.5)
            if (field.value(forKey: "hasKeyboardFocus") as? Bool) == true { break }
        }
        field.typeText(text + "\n")
        let end = Date().addingTimeInterval(3)
        while ((answer.value as? String) ?? "") == before, Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        return (answer.value as? String) ?? ""
    }

    private func settle(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
