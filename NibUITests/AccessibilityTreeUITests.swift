import XCTest

/// The editor's accessibility tree has each live page as one element ("Page N"), never one element per stroke.
/// PencilKit made each stroke of the drawing an element, also strokes
/// off screen and those of the pages above and below the screen; a test runner's full snapshot (XCTest, WebDriverAgent)
/// read them all on the main thread.
@MainActor
final class AccessibilityTreeUITests: XCTestCase {
    func testEachPageIsOneElement() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        // 300 pages of 60 strokes each (FixtureGenerator `notebook-300`, DEBUG only).
        app.launchArguments += ["-NibTestHooks", "-NibCoaches", "off", "-NibPencilOnly",
                                "-NibStorageRoot", "axtree-notebook-300", "-NibFixture", "notebook-300",
                                "-NibOpenNotebook", "Big Notebook"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 180))
        XCTAssertTrue(app.element("canvas.0").waitForExistence(timeout: 30))
        RunLoop.current.run(until: Date().addingTimeInterval(2))

        var listed = 0, canvases = 0, labelled = 0
        func walk(_ s: XCUIElementSnapshot) {
            if s.identifier.hasPrefix("canvas.") {
                canvases += 1
                listed += s.children.count
                if let n = Int(s.identifier.dropFirst("canvas.".count)), s.label == "Page \(n + 1)" { labelled += 1 }
                return
            }
            s.children.forEach(walk)
        }
        let start = Date()
        walk(try app.snapshot())
        print("[axtree] canvases=\(canvases) labelled=\(labelled) elements inside=\(listed) snapshot \(String(format: "%.2f", Date().timeIntervalSince(start))) s")
        XCTAssertGreaterThan(canvases, 1, "expected the live pages around the start page")
        XCTAssertEqual(labelled, canvases, "a page is not one element labelled with its number")
        XCTAssertEqual(listed, 0, "a page lists elements inside it")
    }
}
