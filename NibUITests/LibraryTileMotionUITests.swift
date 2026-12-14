import XCTest

/// Library tiles animate when an item joins or leaves the grid: delete, move and a new folder fade
/// and scale the tile while its neighbours slide over, instead of changing in one frame. Each test runs the three
/// actions on the seeded library with pauses between them, so a screen recording made around the run
/// (`xcrun simctl io <udid> recordVideo`, read frame by frame) shows each change on its own;
/// `testTileMotionOld` runs them with `-NibTileMotionOld YES` (one frame, as before) for the paired capture. Only with
/// `TEST_RUNNER_NIB_TILE_CAPTURE=1` are the pauses long enough to record, and only then does the old run run.
@MainActor
final class LibraryTileMotionUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    func testTileMotion() { run(old: false) }

    func testTileMotionOld() throws {
        try XCTSkipUnless(capturing, "paired capture only (TEST_RUNNER_NIB_TILE_CAPTURE=1)")
        run(old: true)
    }

    private var capturing: Bool { ProcessInfo.processInfo.environment["NIB_TILE_CAPTURE"] == "1" }

    private func run(old: Bool) {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibSeedLibrary", "showcase", "-NibAppearance", "light"]
        if old { app.launchArguments += ["-NibTileMotionOld", "YES"] }
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 30))
        XCTAssertTrue(app.element("notebook.Math").waitForExistence(timeout: 30))
        pause(3)

        // Delete: the document menu's Move to Trash, confirmed.
        app.element("notebook.Math.menu").tap()
        app.menuItem("docmenu.trash", label: "Move to Trash").tap()
        let confirm = app.alerts.buttons["Trash"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(app.element("notebook.Math").waitForNonExistence(timeout: 10))
        pause(3)

        // Move: Journal into Work from the Move sheet.
        app.element("notebook.Journal.menu").tap()
        app.menuItem("docmenu.move", label: "Move to Folder").tap()
        let destination = app.element("move.destination.Work")
        XCTAssertTrue(destination.waitForExistence(timeout: 5))
        destination.tap()
        let move = app.element("move.confirm")
        XCTAssertTrue(move.waitForExistence(timeout: 5))
        move.tap()
        XCTAssertTrue(app.element("notebook.Journal").waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.element("move.confirm").waitForNonExistence(timeout: 5), "the Move sheet stayed up")
        pause(3)

        // Create: a folder from the New panel.
        app.element("library.new").tap()
        app.menuItem("library.new.folder", label: "Folder").tap()
        let field = app.element("newFolder.name")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("Tiles")
        app.element("newFolder.create").tap()
        XCTAssertTrue(app.element("folder.Tiles").waitForExistence(timeout: 10))
        XCTAssertTrue(field.waitForNonExistence(timeout: 5), "the New Folder page stayed up")
        pause(3)

        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = old ? "tile-motion-old-end" : "tile-motion-end"
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func pause(_ s: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(capturing ? s : 1))
    }
}
