import XCTest

/// Formatting inside table cells (TextBlocks.swift `TableBlockView`): with the caret in a
/// cell the format bar is enabled and formats that cell, the paragraph-only controls are off, undo takes a change back,
/// the result survives a relaunch, and the formatted cells sample keeps the page view check at 0 mismatches. With
/// `NIB_SHOT_DIR=<folder>` the screenshots and the check report are written there.
@MainActor
final class TextTableFormatUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    private var shotDirectory: URL? {
        ProcessInfo.processInfo.environment["NIB_SHOT_DIR"].map { URL(filePath: $0, directoryHint: .isDirectory) }
    }

    private func save(_ name: String, text: String? = nil) {
        let shot = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: shot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = shotDirectory else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: dir.appending(path: "\(name).png"))
        if let text { try? Data(text.utf8).write(to: dir.appending(path: "\(name).txt")) }
    }

    private func value(_ id: String) -> String? { app.element(id).value as? String }

    /// Selects a cell's whole text: a triple tap selects its paragraph (a cell is one paragraph).
    private func selectCell(_ cell: XCUIElement) {
        cell.tap(withNumberOfTaps: 3, numberOfTouches: 1)
        sleep(1)
    }

    func testFormatBarFormatsTheCellBeingEdited() {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "light", "-NibNewTextDoc", "Cell format",
                                // Pageless: the tap that leaves the cell (top of the text view) is the header band
                                // in page view.
                                "-NibTextPageView", "NO"]
        app.launch()
        let cell = app.element("textdoc.table.cell.1.1")
        XCTAssertTrue(cell.waitForExistence(timeout: 30), "the sample table did not open")
        cell.tap()
        let bar = app.element("textdoc.formatbar")
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "no format bar")
        let center = app.element("textdoc.align.center")
        XCTAssertTrue(center.waitForEnabled(), "the bar stays disabled in a table cell")
        XCTAssertFalse(app.element("textdoc.spacing").isEnabled, "paragraph spacing is on in a cell")
        XCTAssertFalse(app.element("textdoc.indent.increase").isEnabled, "indent is on in a cell")
        XCTAssertEqual(value("textdoc.size"), "16", "a cell's size is the table's 16 pt")

        // The whole cell: centre, three points larger. The cell's text is selected with a triple tap on it, not Cmd-A:
        // while the simulator shows the on-screen keyboard UIKit drops hardware Cmd-A and Cmd-arrow
        // (TextFormatUITests), and the formatting then went to the caret alone.
        selectCell(cell)
        center.tap()
        XCTAssertTrue(center.waitUntilSelected(), "centre did not take in the cell")
        for _ in 0..<3 { app.element("textdoc.size.up").tap() }
        XCTAssertEqual(value("textdoc.size"), "19")

        // Undo the last size step through the editor's button, then redo it.
        app.element("editor.undo").tap()
        XCTAssertEqual(value("textdoc.size"), "18", "undo did not take the size step back")
        app.element("editor.redo").tap()
        XCTAssertEqual(value("textdoc.size"), "19", "redo did not step the size again")

        // Bold and italic by shortcut (when the simulator passes them on), read in the shot.
        app.typeKey("b", modifierFlags: .command)
        app.typeKey("i", modifierFlags: .command)
        XCTAssertEqual(value("textdoc.table.cell.1.1"), "Holds DNA", "formatting changed the cell's text")
        save("cell-formatted")

        // Typing on in the cell keeps its text wrapping and the row growing. The caret goes to the end with a tap
        // past the text.
        cell.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        app.typeText(" and a longer note that wraps onto more lines inside its column")
        let fit = app.element("textdoc.table.fit")
        XCTAssertEqual(fit.label, "fits", "a formatted cell is taller than its row")
        save("cell-typed")

        // Out of the cell the paragraph controls come back.
        app.element("textdoc.text").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05)).tap()
        XCTAssertTrue(app.element("textdoc.spacing").waitForEnabled(), "paragraph spacing stays off outside the table")

        // Saved: relaunch, the caret in the cell shows its size and alignment again.
        sleep(3)
        app.terminate()
        app.launch()
        let again = app.element("textdoc.table.cell.1.1")
        XCTAssertTrue(again.waitForExistence(timeout: 30), "document did not reopen")
        XCTAssertTrue((again.value as? String ?? "").hasPrefix("Holds DNA and a longer note"), "the typed text was not kept")
        again.tap()
        selectCell(again)
        XCTAssertTrue(app.element("textdoc.align.center").waitUntilSelected(), "the cell's alignment was not kept")
        XCTAssertEqual(value("textdoc.size"), "19", "the cell's size was not kept")
        save("cell-after-relaunch")
    }

    /// Formatted cells in the page view: rows take their formatted cells' heights on both sides of a split, and the
    /// check against the paginator stays at 0 mismatches.
    func testFormattedCellsSampleInPageView() {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "light", "-NibNewTextDoc", "Cells sample",
                                "-NibTextSample", "cells", "-NibTextPageView", "YES", "-NibTextPageOverlay", "YES",
                                "-NibTextShotPages", "1,2,3"]
        app.launch()
        let check = app.element("textdoc.pagecheck")
        XCTAssertTrue(check.waitForExistence(timeout: 60), "the page view never applied its pages")
        let report = check.label
        print("NIB-PAGECHECK cells: \(report)")
        for p in [1, 2, 3] {
            let probe = app.element("textdoc.pageshot")
            let deadline = Date().addingTimeInterval(40)
            while Date() < deadline, !(probe.exists && probe.label == "page \(p)") {
                RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            }
            save("cells-page\(p)", text: p == 1 ? report : nil)
        }
        let latest = app.element("textdoc.pagecheck").label
        for field in ["pageMismatch 0", "offsetMismatch 0", "lineCountMismatch 0", "lineBreakMismatch 0", "tablePieceMismatch 0"] {
            XCTAssertTrue(latest.contains(field), "\(field) expected: \(latest)")
        }
        XCTAssertFalse(latest.contains("tablePieces 0 "), "the long table did not split: \(latest)")
    }
}

extension XCUIElement {
    func waitUntilSelected(_ timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if exists && isSelected { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return exists && isSelected
    }

    func waitForEnabled(_ timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if exists && isEnabled { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return exists && isEnabled
    }
}
