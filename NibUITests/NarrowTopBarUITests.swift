import XCTest

/// The narrow bar: at 320 pt (`-NibNarrowWindow 320`) the editor's top bar drew buttons on top of each
/// other (the Read Only eye over More Tools, Record over Add Page). Now what does not fit leaves the bar: Record and
/// Accessories for More Tools, Search, Share and Add Page for the More panel. Fails on the code before the change
/// (the frames intersect). Sample library, "Biology", landscape, throwaway library.
@MainActor
final class NarrowTopBarUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "narrowbar-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                               "-NibAppearance", "light", "-libraryViewMode", "grid", "-librarySort", "modified",
                               "-AppleLocale", "en_US", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
                               "-editorPreferences", "<7b7d>", "-NibCoaches", "off", "-NibTestHooks",
                               "-NibOpenNotebook", "Biology", "-NibNarrowWindow", "320"]
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    private func item(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    /// The bar's buttons, in its order.
    private let barIDs = ["editor.sidebar", "editor.search", "editor.editingMode",
                          "tool.lasso", "tool.writing", "tool.eraser", "tool.text", "tool.element", "tool.image",
                          "tool.shapes", "tool.stickyNote", "tool.laser", "tool.moreTools", "tool.record",
                          "tool.accessories", "editor.addPage", "editor.share", "editor.more"]

    func testNoTopBarButtonsOverlapAt320AndEachIsReachable() {
        app.launch()
        XCTAssertTrue(item("canvas.0").waitForExistence(timeout: 30), "Biology did not open")
        settle(2)
        checkBar(barIDs, required: ["tool.lasso", "editor.editingMode"], addPage: "editor.addPage", shot: "narrow-top-bar-320")
    }

    /// The whiteboard shares the bar: it did not fold Search, Share and `+`, so they drew over the tool row
    /// at 320 pt. Now they leave for rows at the top of the board's More panel. A new board in a throwaway library.
    func testBoardTopBarAt320() {
        app.launchArguments.removeAll { $0 == "-NibOpenNotebook" || $0 == "Biology" }
        app.launchArguments += ["-NibNewWhiteboard", "Narrow Board"]
        app.launch()
        XCTAssertTrue(item("board.canvas").waitForExistence(timeout: 30), "the whiteboard did not open")
        settle(2)
        let ids = barIDs.map { $0 == "editor.addPage" ? "whiteboard.add" : $0 }
        checkBar(ids, required: ["tool.lasso"], addPage: "whiteboard.add", shot: "narrow-board-bar-320")

        // The board's More at 320 pt: a popover that runs to the bottom of the window; its list scrolls,
        // so the last Settings row can be reached and tapped.
        item("editor.more").tap()
        XCTAssertTrue(item("more.search").waitForExistence(timeout: 5), "More did not open")
        settle(0.6)
        save("narrow-board-more-320")
        let window = app.windows.firstMatch.frame
        let last = item("panel.documentEditing")
        for _ in 0..<5 where !(last.exists && last.isHittable && last.frame.maxY <= window.maxY + 0.5) {
            // A drag inside the panel (x 26 to 294 pt), from low in it to high: its rows scroll off as it goes.
            let origin = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
            origin.withOffset(CGVector(dx: 160, dy: window.height - 120))
                .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: 160, dy: 260)))
            settle(0.6)
        }
        save("narrow-board-more-320-end")
        XCTAssertTrue(last.exists && last.isHittable, "the board's last Settings row cannot be reached")
        XCTAssertLessThanOrEqual(last.frame.maxY, window.maxY + 0.5, "the last Settings row runs past the window")
        XCTAssertGreaterThanOrEqual(last.frame.minX, window.minX - 0.5, "the last Settings row runs past the window")
        XCTAssertLessThanOrEqual(last.frame.maxX, window.maxX + 0.5, "the last Settings row runs past the window")
    }

    private func save(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }

    /// No two of `ids` overlap, none is squeezed, each is in the bar or reachable from More or More Tools.
    private func checkBar(_ ids: [String], required: [String], addPage: String, shot: String) {
        let window = app.windows.firstMatch.frame
        XCTAssertLessThanOrEqual(window.width, 321, "the window is not 320 pt wide")

        var shown: [(String, CGRect)] = []
        for id in ids {
            let e = item(id)
            guard e.exists, !e.frame.isEmpty, e.frame.minX < window.maxX else { continue }
            shown.append((id, e.frame))
        }
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = shot
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir)
                .appendingPathComponent("\(shot).png"))
        }
        print("[narrow bar] " + shown.map { "\($0.0)=\(Int($0.1.minX))-\(Int($0.1.maxX))" }.joined(separator: " "))

        // Lasso and Editing Mode never leave the bar, and no button is squeezed under its 34 pt floor (on the old code
        // Lasso and Editing Mode were drawn under other buttons and Writing was 6 pt wide, with no frames intersecting).
        for id in required {
            XCTAssertTrue(shown.contains { $0.0 == id }, "\(id) is not in the bar")
        }
        for (id, f) in shown {
            XCTAssertGreaterThanOrEqual(f.width, 33.5, "\(id) is squeezed to \(f.width) pt")
        }
        // No two buttons' frames intersect.
        for i in shown.indices {
            for j in shown.indices where j > i {
                let overlap = shown[i].1.intersection(shown[j].1)
                XCTAssertFalse(!overlap.isNull && overlap.width > 0.5 && overlap.height > 0.5,
                               "\(shown[i].0) \(shown[i].1) overlaps \(shown[j].0) \(shown[j].1)")
            }
        }
        // Every button shown is hittable and inside the window.
        for (id, f) in shown {
            XCTAssertTrue(item(id).isHittable, "\(id) is not hittable")
            XCTAssertLessThanOrEqual(f.maxX, window.maxX + 0.5, "\(id) runs past the window")
        }
        // The ones not in the bar are in More (Search, Add Page, Share) or More Tools (Record, Accessories).
        let inBar = Set(shown.map(\.0))
        let viaMore = ["editor.search": "more.search", addPage: "more.addPage", "editor.share": "more.share"]
            .filter { !inBar.contains($0.key) }
        if !viaMore.isEmpty {
            item("editor.more").tap()
            XCTAssertTrue(item(viaMore.values.first!).waitForExistence(timeout: 5), "More did not open")
            settle(0.6)
            for (button, row) in viaMore {
                XCTAssertTrue(item(row).exists && item(row).isHittable, "\(button) is neither in the bar nor in More")
            }
            // A second tap on More closes it; More Tools is tapped only once the panel is gone (before, at 320 pt the
            // board's More was a sheet over the whole bar, so neither tap reached the bar).
            item("editor.more").tap()
            XCTAssertTrue(item(viaMore.values.first!).waitForNonExistence(timeout: 5), "a second tap on More did not close it")
            settle(0.5)
        }
        let viaTools = ["tool.record": "moreTools.Record", "tool.accessories": "moreTools.Ruler"]
            .filter { !inBar.contains($0.key) }
        if !viaTools.isEmpty {
            XCTAssertTrue(inBar.contains("tool.moreTools"), "More Tools is not in the bar")
            item("tool.moreTools").tap()
            XCTAssertTrue(item(viaTools.values.first!).waitForExistence(timeout: 5), "More Tools did not open")
            for (button, row) in viaTools {
                XCTAssertTrue(item(row).waitForExistence(timeout: 5) && item(row).isHittable,
                              "\(button) is neither in the bar nor in More Tools")
            }
            // Closed again, so a caller starts from the bar alone.
            item("tool.moreTools").tap()
            XCTAssertTrue(item(viaTools.values.first!).waitForNonExistence(timeout: 5), "More Tools did not close")
            settle(0.5)
        }
    }
}
