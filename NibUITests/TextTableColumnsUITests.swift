import XCTest

/// Tables: a column border drags (and undoes), Tab moves through the cells and adds a
/// row in the last one, and in the page view a split table repeats its header row on the next sheet, with the page
/// check at 0 mismatches; the cell menu turns the repeat off. With `NIB_SHOT_DIR=<folder>` the screenshots and the
/// check report are written there.
@MainActor
final class TextTableColumnsUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    private func save(_ name: String, text: String? = nil) {
        let shot = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: shot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"].map({ URL(filePath: $0, directoryHint: .isDirectory) })
        else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: dir.appending(path: "\(name).png"))
        if let text { try? Data(text.utf8).write(to: dir.appending(path: "\(name).txt")) }
    }

    private func count(_ prefix: String) -> Int {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).count
    }

    func testColumnBorderDragsAndTabAddsARow() {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "light", "-NibNewTextDoc", "Columns"] + TextMode.args
        app.launch()
        let cell = app.element("textdoc.table.cell.1.0")
        XCTAssertTrue(cell.waitForExistence(timeout: 30), "the sample table did not open")
        let before = cell.frame.width
        let border = app.element("textdoc.table.columnBorder.0")
        XCTAssertTrue(border.exists, "no column border handle")
        let start = border.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 120, dy: 0)))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let after = app.element("textdoc.table.cell.1.0").frame.width
        XCTAssertGreaterThan(after, before + 60, "the first column did not widen (\(before) to \(after))")
        save("columns-dragged")
        app.element("editor.undo").tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertEqual(app.element("textdoc.table.cell.1.0").frame.width, before, accuracy: 2, "undo did not put the width back")
        app.element("editor.redo").tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertEqual(app.element("textdoc.table.cell.1.0").frame.width, after, accuracy: 2, "redo did not widen it again")

        // Tab through the last cell adds a row.
        let columns = count("textdoc.table.cell.0.")
        let rows = count("textdoc.table.cell.") / max(1, columns)
        app.element("textdoc.table.cell.\(rows - 1).\(columns - 1)").tap()
        app.typeKey(XCUIKeyboardKey.tab.rawValue, modifierFlags: [])
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertEqual(count("textdoc.table.cell.") / columns, rows + 1, "Tab in the last cell did not add a row")
        app.typeText("new row")
        XCTAssertEqual(app.element("textdoc.table.cell.\(rows).0").value as? String, "new row", "the caret is not in the new row")
        save("columns-tab-new-row")

        // Saved: the width survives a relaunch.
        sleep(3)
        app.terminate()
        app.launch()
        XCTAssertTrue(app.element("textdoc.table.cell.1.0").waitForExistence(timeout: 30))
        XCTAssertEqual(app.element("textdoc.table.cell.1.0").frame.width, after, accuracy: 2, "the dragged width was not kept")
    }

    func testSplitTableRepeatsItsHeaderInPageView() {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "light", "-NibNewTextDoc", "Header repeat",
                                "-NibTextSample", "cells", "-NibTextPageView", "YES", "-NibTextPageOverlay", "NO",
                                "-NibTextShotPages", "table"]
        app.launch()
        let check = app.element("textdoc.pagecheck")
        XCTAssertTrue(check.waitForExistence(timeout: 60), "the page view never applied its pages")
        let probe = app.element("textdoc.pageshot")
        XCTAssertTrue(probe.waitForExistence(timeout: 20))
        let first = Int(probe.label.split(separator: " ").last ?? "") ?? 0
        for p in [first, first + 1] {
            let deadline = Date().addingTimeInterval(40)
            while Date() < deadline, !(probe.exists && probe.label == "page \(p)") {
                RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            }
            save("header-repeat-page\(p)", text: p == first ? check.label : nil)
        }
        let report = app.element("textdoc.pagecheck").label
        for field in ["pageMismatch 0", "offsetMismatch 0", "lineCountMismatch 0", "lineBreakMismatch 0", "tablePieceMismatch 0"] {
            XCTAssertTrue(report.contains(field), "\(field) expected: \(report)")
        }
        // The first table of the sample may split too and repeat its own header ("Style"): the long table's is "Item".
        let longHeaderRepeats = {
            self.app.descendants(matching: .any).matching(identifier: "textdoc.table.repeat.0.0").allElementsBoundByIndex
                .contains { ($0.value as? String) == "Item" }
        }
        XCTAssertTrue(longHeaderRepeats(), "the split table shows no repeated header")

        // The cell menu turns it off; the check stays at 0. A cell of the long table on screen: rows past the first
        // table's five.
        let target = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "textdoc.table.cell.")).allElementsBoundByIndex
            .first { e in
                let parts = e.identifier.split(separator: ".")
                return parts.count == 5 && (Int(parts[3]) ?? 0) > 5 && e.isHittable
            }
        guard let target else { return XCTFail("no cell of the long table on screen") }
        target.press(forDuration: 1.2)
        let toggle = app.buttons["Repeat Header Row"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "no Repeat Header Row in the cell menu")
        toggle.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        XCTAssertFalse(longHeaderRepeats(), "the header still repeats after turning it off")
        let off = app.element("textdoc.pagecheck").label
        XCTAssertTrue(off.contains("pageMismatch 0") && off.contains("tablePieceMismatch 0"), off)
        save("header-repeat-off", text: off)
    }
}
