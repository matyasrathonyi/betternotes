import XCTest

/// The New Notebook sheet's cover gallery is the Route family (Routes, Lines,
/// Crossings; none of the old catalogue's names), a chosen cover makes the notebook, and the choice is still
/// there after a relaunch on the same library.
@MainActor
final class RouteCoversUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "routecovers-\(UUID().uuidString)", "-libraryViewMode", "grid",
                               "-librarySort", "modified", "-NibAppearance", "light"]
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 15))
    }

    private func openCoverTab() {
        app.element("library.new").tap()
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        XCTAssertTrue(app.element("newNotebook.name").waitForExistence(timeout: 5))
        app.element("newNotebook.tab.cover").tap()
        XCTAssertTrue(app.element("template.cover.junction").waitForExistence(timeout: 5), "no Route covers in the gallery")
    }

    /// Swipes until `element` sits inside the window, then waits for the scroll to settle.
    @discardableResult
    private func scroll(to element: XCUIElement, swipe: () -> Void, attempts: Int = 8) -> Bool {
        let window = app.windows.firstMatch.frame
        func onScreen() -> Bool {
            guard element.exists else { return false }
            let f = element.frame
            return !f.isEmpty && window.insetBy(dx: 0, dy: 20).contains(CGPoint(x: f.midX, y: f.midY))
        }
        for _ in 0..<attempts where !onScreen() { swipe() }
        guard onScreen() else { return false }
        var last = element.frame
        for _ in 0..<20 {
            Thread.sleep(forTimeInterval: 0.25)
            let now = element.frame
            if abs(now.minY - last.minY) < 0.5, abs(now.minX - last.minX) < 0.5 { return onScreen() }
            last = now
        }
        return onScreen()
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private func labelled(_ label: String) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "label ==[c] %@", label))
    }

    func testRouteGalleryChoosesCoverAndRemembersItAfterRelaunch() {
        openCoverTab()
        // Route groups and designs, the default selected.
        for group in ["Routes", "Lines", "Crossings"] {
            XCTAssertTrue(labelled(group).firstMatch.exists, "group \(group) missing")
        }
        for id in ["junction", "bundle", "jog", "transfer", "bow", "highway", "crossing", "switch"] {
            XCTAssertTrue(app.element("template.cover.\(id)").exists, "design \(id) missing")
        }
        XCTAssertTrue(app.element("template.cover.junction").isSelected, "Junction is not the default")
        XCTAssertEqual(app.element("templates.color").value as? String, "Metro")
        // No group or design name of the old catalogue.
        for old in ["Journey", "Bright", "Simple", "Solid", "Plain", "Colorful", "Geometric", "Celebration", "Patterns",
                    "Black and White"] {
            XCTAssertEqual(labelled(old).count, 0, "old cover name \(old) still shows")
        }
        for oldID in ["journey", "bright", "simple", "solid", "plain", "blossom"] {
            XCTAssertFalse(app.element("template.cover.\(oldID)").exists, "old cover id \(oldID) still shows")
        }
        shot("route-covers-sheet")

        // Choose Bow in Midnight.
        let bow = app.element("template.cover.bow")
        XCTAssertTrue(scroll(to: bow, swipe: { self.app.swipeUp() }), "Bow not reachable")
        shot("route-covers-gallery")
        bow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(bow.isSelected, "Bow did not select")
        XCTAssertFalse(app.element("template.cover.junction").isSelected)
        let color = app.element("templates.color")
        XCTAssertTrue(scroll(to: color, swipe: { self.app.swipeDown() }), "Color row not reachable")
        color.tap()
        let midnight = app.element("coverColor.midnight")
        XCTAssertTrue(midnight.waitForExistence(timeout: 5), "Bow has no Midnight colourway")
        // Bow's colourways only (famC.cjs): no Graphite.
        XCTAssertFalse(app.element("coverColor.graphite").exists)
        midnight.tap()
        XCTAssertTrue(midnight.waitForNonExistence(timeout: 5))
        XCTAssertEqual(color.value as? String, "Midnight")

        let name = app.element("newNotebook.name")
        name.tap()
        name.typeText("Route Bow")
        app.element("newNotebook.create").tap()
        let close = app.element("editor.close")
        XCTAssertTrue(close.waitForExistence(timeout: 15))
        close.tap()
        XCTAssertTrue(app.element("notebook.Route Bow").waitForExistence(timeout: 10))
        shot("route-covers-library")

        // Relaunch on the same library: the sheet starts with Bow in Midnight.
        app.terminate()
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 15))
        XCTAssertTrue(app.element("notebook.Route Bow").waitForExistence(timeout: 10), "the notebook did not persist")
        openCoverTab()
        let again = app.element("template.cover.bow")
        XCTAssertTrue(scroll(to: again, swipe: { self.app.swipeUp() }), "Bow not reachable after relaunch")
        XCTAssertTrue(again.isSelected, "the cover choice did not persist")
        let colorAgain = app.element("templates.color")
        XCTAssertTrue(scroll(to: colorAgain, swipe: { self.app.swipeDown() }))
        XCTAssertEqual(colorAgain.value as? String, "Midnight", "the colourway did not persist")
        shot("route-covers-relaunch")
        app.element("newNotebook.cancel").tap()
    }
}
