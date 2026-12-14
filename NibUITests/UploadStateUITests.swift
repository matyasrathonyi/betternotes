import XCTest

/// iCloud upload state: the library cell's upload icon and the one status line under the Storage toggle,
/// for each upload state. Runs on a build without the iCloud entitlement: `-NibFakeICloud` puts the library in
/// iCloud mode on a plain folder (iCloud never reports on it), and the DEBUG `-NibFakeUploadState` shows one
/// state on every notebook. Screenshots: the test's attachments, and `TEST_RUNNER_NIB_SHOT_DIR` when set.
@MainActor
final class UploadStateUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testUploadIconsAndStorageStatusLine() {
        let folder = "c2-upload-\(UUID().uuidString.prefix(8))"
        // (state argument, the status line starts with, what the cell's value says after its date: the icon's text)
        let cases: [(String?, String, String?)] = [
            ("uploading", "Uploading 1 notebook", "Uploading"),
            ("waiting", "Uploading 1 notebook", "Waiting to upload"),
            ("error", "1 notebook could not be uploaded", "Upload failed"),
            ("uploaded", "All notebooks are in iCloud", nil),
            // No fake state: the plain folder is never reported on, so nothing claims "in iCloud".
            (nil, "Checking iCloud for 1 notebook", nil),
        ]
        var first = true
        for (state, line, icon) in cases {
            let app = XCUIApplication()
            // The import offer of an empty library is marked as shown (the fake iCloud library is not a test root),
            // and the first-run stage is done: a stage left by an earlier `-NibOnboarding on` test in the same
            // simulator would put the onboarding cover over the library.
            app.launchArguments = ["-NibFakeICloud", folder, "-libraryViewMode", "grid", "-librarySort", "modified",
                                   "-nib.onboarding.goodnotesOffered", "YES", "-nib.onboarding.stage", "done"]
            if let state { app.launchArguments += ["-NibFakeUploadState", state] }
            app.launch()
            XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 30), "no library")
            if first {
                shot("launch")
                makeNotebook(app, "Biology")
                first = false
            }
            let cell = app.element("notebook.Biology")
            XCTAssertTrue(cell.waitForExistence(timeout: 10))
            let name = state ?? "none"
            shot("library-\(name)")
            // The cell is one accessibility element: the icon's text is the end of its value.
            let value = cell.value as? String ?? ""
            if let icon {
                XCTAssertTrue(value.hasSuffix(", \(icon)"), "\(name): \(value)")
            } else {
                XCTAssertFalse(value.lowercased().contains("upload"), "\(name): \(value)")
            }

            openStorageSettings(app)
            let status = app.element("storage.uploadStatus")
            XCTAssertTrue(status.waitForExistence(timeout: 5), "no status line for \(name)")
            XCTAssertTrue(status.label.hasPrefix(line), "\(name): \(status.label)")
            shot("storage-\(name)")
            app.terminate()
        }
    }

    private func makeNotebook(_ app: XCUIApplication, _ title: String) {
        // iCloud mode creates nothing before the first listing: on the plain folder the query never gathers, so
        // New is usable after the gather timeout (15 s).
        let new = app.element("library.new")
        let hittable = expectation(for: NSPredicate(format: "isHittable == true"), evaluatedWith: new)
        wait(for: [hittable], timeout: 40)
        sleep(1)
        new.tap()
        // In portrait the first tap can only close the sidebar that covers the library: tap again then.
        if !app.element("library.new.notebook").waitForExistence(timeout: 2) && !app.buttons["Notebook"].firstMatch.exists {
            new.tap()
        }
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let name = app.element("newNotebook.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText(title)
        app.element("newNotebook.create").tap()
        let close = app.element("editor.close")
        XCTAssertTrue(close.waitForExistence(timeout: 15), "the new notebook did not open")
        close.tap()
    }

    private func openStorageSettings(_ app: XCUIApplication) {
        let menu = app.element("library.menu")
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.tap()
        if !app.element("menu.settings").waitForExistence(timeout: 2) && !app.buttons["Settings"].firstMatch.exists {
            menu.tap()
        }
        app.menuItem("menu.settings", label: "Settings").tap()
        let backup = app.element("settings.backup")
        XCTAssertTrue(backup.waitForExistence(timeout: 5))
        backup.tap()
        let storage = app.element("backup.storage")
        XCTAssertTrue(storage.waitForExistence(timeout: 5))
        storage.tap()
    }

    private func shot(_ name: String) {
        sleep(1)
        let png = XCUIScreen.main.screenshot().pngRepresentation
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? png.write(to: URL(filePath: dir).appending(path: "\(name).png"))
        }
    }
}
