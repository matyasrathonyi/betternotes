import XCTest

/// With Settings > Editor > Tool Position: Bottom the bar's panels once opened downward from the
/// bottom row, below the window, so Add Page's cards and the More panel could not be reached.
@MainActor
final class BottomToolsPanelsUITests: XCTestCase {
    func testBarPanelsOpenOnScreenWithToolsAtBottom() {
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            XCUIDevice.shared.orientation = orientation
            let app = XCUIApplication.freshLibrary()
            let hex = Data(#"{"toolPosition":"bottom"}"#.utf8).map { String(format: "%02x", $0) }.joined()
            app.launchArguments += ["-NibCoaches", "off", "-editorPreferences", "<\(hex)>"]
            app.launch()
            let tag = orientation == .portrait ? "portrait" : "landscape"
            XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 30), "\(tag): no library")
            // The New panel; one more tap when a loaded simulator dropped the first.
            for _ in 0..<2 where !app.element("library.new.notebook").exists {
                app.element("library.new").tap()
                _ = app.element("library.new.notebook").waitForExistence(timeout: 10)
            }
            XCTAssertTrue(app.element("library.new.notebook").exists, "\(tag): no New panel")
            app.element("library.new.notebook").tap()
            if app.element("newNotebook.create").waitForExistence(timeout: 10) { app.element("newNotebook.create").tap() }
            XCTAssertTrue(app.element("editor.close").waitForExistence(timeout: 30))
            let window = app.frame
            // The tool row really is at the bottom.
            XCTAssertGreaterThan(app.element("editor.addPage").frame.midY, window.midY, "tools not at the bottom")
            for (button, inside) in [("editor.addPage", "addPage.card.Current Template"), ("editor.more", "more.bookmark")] {
                app.element(button).tap()
                let row = app.element(inside)
                let shown = row.waitForExistence(timeout: 10)
                let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                shot.name = "\(button)-\(tag)"; shot.lifetime = .keepAlways; add(shot)
                XCTAssertTrue(shown, "\(button): no \(inside)")
                // The panel holds still once open (no drift from its fitted height chasing its anchor).
                let early = row.frame
                RunLoop.current.run(until: Date().addingTimeInterval(1))
                XCTAssertEqual(row.frame.minY, early.minY, accuracy: 1, "\(button) (\(tag)): panel moved after opening")
                XCTAssertTrue(window.contains(row.frame), "\(button) (\(tag)): \(inside) at \(row.frame), window \(window)")
                XCTAssertTrue(row.isHittable, "\(button): \(inside) not hittable")
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.5)).tap()
                XCTAssertTrue(row.waitForNonExistence(timeout: 5), "\(button): panel did not close")
            }
            app.terminate()
        }
        XCUIDevice.shared.orientation = .portrait
    }
}
