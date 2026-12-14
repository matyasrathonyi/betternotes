import XCTest

/// Act before dismiss: a choice in the library's New panel, the Images popover, the font popover's
/// `More Fonts...` and the document menu's Duplicate starts in the turn of the tap instead of after the closing
/// animation. Each test runs the place once as it is now and once with `-NibActAfterDismiss` (the old logic), so the
/// DEBUG `ActTiming` lines in the app's `tmp/act-timing.log` pair up; and it checks that a fast second tap neither
/// presents twice nor loses the first choice.
@MainActor
final class ActBeforeDismissUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    private func launchLibrary(old: Bool, seed: Bool = false) {
        app = XCUIApplication.freshLibrary()
        if seed { app.launchArguments += ["-NibSeedLibrary", "showcase"] }
        if old { app.launchArguments.append("-NibActAfterDismiss") }
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 20))
    }

    private func launchNotebook(old: Bool, steps: String) {
        app = XCUIApplication()
        app.launchArguments = ["-editorPreferences", "<7b7d>", "-NibAnyInput",
                               "-NibStorageRoot", "uitest-act-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                               "-NibAppearance", "dark", "-NibOpenNotebook", "Biology",
                               "-NibSceneSteps", "tap:tool.writing;key:pen;wait:0.6;" + steps + ";objects:done"]
        if old { app.launchArguments.append("-NibActAfterDismiss") }
        app.launch()
        XCTAssertTrue(app.element("scene.done").waitForExistence(timeout: 40), "scene steps did not finish")
    }

    /// A screenshot to `NIB_SHOT_DIR` (when set) as well as the result bundle.
    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"].map({ URL(filePath: $0, directoryHint: .isDirectory) })
        else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appending(path: "\(name).png"))
    }

    /// New panel: Folder brings up its sheet once, even with a second tap right after the first; Notebook its sheet.
    func testNewPanelChoicesOpenOnce() {
        for old in [false, true] {
            launchLibrary(old: old)
            app.element("library.new").tap()
            let folder = app.element("library.new.folder")
            XCTAssertTrue(folder.waitForExistence(timeout: 5))
            sleep(1) // a person reads the panel; a tap during its opening waits for UIKit's presentation
            folder.doubleTap()
            let name = app.element("newFolder.name")
            XCTAssertTrue(name.waitForExistence(timeout: 5), "no New Folder sheet (old \(old))")
            if !old { shot("act-newpanel-folder-sheet") }
            XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "newFolder.name").count, 1)
            app.element("newFolder.cancel").tap()
            XCTAssertTrue(name.waitForNonExistence(timeout: 5))

            app.element("library.new").tap()
            let notebook = app.element("library.new.notebook")
            XCTAssertTrue(notebook.waitForExistence(timeout: 5))
            sleep(1)
            notebook.tap()
            XCTAssertTrue(app.element("newNotebook.create").waitForExistence(timeout: 5), "no New Notebook sheet (old \(old))")
            app.terminate()
        }
    }

    /// Quick Note (the presenter is free about 40 ms after the row instead of 250): a fast second tap on
    /// the row still makes one note and opens one editor, with no panel left over it; the same for the old path
    /// (`-NibDismissTintOld YES`).
    func testQuickNoteOpensOnce() {
        for old in [false, true] {
            app = XCUIApplication.freshLibrary()
            if old { app.launchArguments += ["-NibDismissTintOld", "YES"] }
            app.launch()
            XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 20))
            sleep(1)
            let tintBefore = color(of: app.element("library.new"))
            app.element("library.new").tap()
            let quick = app.element("library.new.quickNote")
            XCTAssertTrue(quick.waitForExistence(timeout: 5))
            sleep(1)
            quick.doubleTap()
            let close = app.element("editor.close")
            XCTAssertTrue(close.waitForExistence(timeout: 15), "no editor (old \(old))")
            XCTAssertFalse(quick.exists, "the New panel is still up over the editor (old \(old))")
            XCTAssertFalse(app.element("editor.tab.1").exists, "two tabs (old \(old))")
            if !old { shot("act-quicknote-editor") }
            sleep(2)
            close.tap()
            let folder = app.element("folder.Quick Notes")
            XCTAssertTrue(folder.waitForExistence(timeout: 15))
            sleep(1)
            // The library's tint is back (a dimmed tint left over from the panel paled `+ New`).
            let tintAfter = color(of: app.element("library.new"))
            XCTAssertLessThan(zip(tintBefore, tintAfter).map { abs($0 - $1) }.max() ?? 1, 0.08,
                              "+ New changed colour after Quick Note: \(tintBefore) -> \(tintAfter) (old \(old))")
            folder.tap()
            let notes = app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier BEGINSWITH 'notebook.Untitled (Draft)'"))
            XCTAssertTrue(notes.firstMatch.waitForExistence(timeout: 10))
            sleep(1)
            // One cell per note (its `.menu`, `.date` and `.favorite` parts carry the same prefix).
            let titles = Set(notes.allElementsBoundByIndex.map(\.identifier)
                .filter { !$0.hasSuffix(".menu") && !$0.hasSuffix(".date") && !$0.hasSuffix(".favorite") })
            XCTAssertEqual(titles.count, 1, "Quick Note made \(titles.count) notes (old \(old))")
            app.terminate()
        }
    }

    /// The screen's colour (r, g, b in 0...1) a few points inside the element's leading edge, at its middle height.
    private func color(of element: XCUIElement) -> [Double] {
        let shot = XCUIScreen.main.screenshot().image
        guard let cg = shot.cgImage else { return [] }
        let scale = Double(cg.width) / Double(shot.size.width)
        let f = element.frame
        let x = Int((f.minX + 8) * scale), y = Int(f.midY * scale)
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: -Double(x), y: -Double(cg.height - 1 - y), width: Double(cg.width), height: Double(cg.height)))
        return px.prefix(3).map { Double($0) / 255 }
    }

    /// Images: Files and Photos come up as pickers once the popover is gone; the camera button closes it too.
    func testImagesPickersOpen() {
        for old in [false, true] {
            launchNotebook(old: old, steps: "wait:0.5")
            for (row, check) in [("Files", "Cancel"), ("Photos", "Cancel")] {
                app.element("tool.image").tap()
                let insert = app.element("images.insertFrom")
                XCTAssertTrue(insert.waitForExistence(timeout: 5))
                insert.tap()
                let item = app.buttons[row].firstMatch
                XCTAssertTrue(item.waitForExistence(timeout: 5), "no \(row) row")
                sleep(1)
                item.tap()
                XCTAssertTrue(app.element("images.popover").waitForNonExistence(timeout: 5), "popover stayed (\(row))")
                // Both pickers are system services in their own processes, started on the present. On a loaded
                // test Mac (load average about 230) Nib presented the Files picker 6 s after the tap
                // and the system started DocumentManagerUICore.Service 42 s after that; an earlier run's picker
                // showed 12.6 s after the tap. The app's part ends at the present, so the wait covers the service.
                let cancel = app.buttons[check].firstMatch
                XCTAssertTrue(cancel.waitForExistence(timeout: 90), "no \(row) picker (old \(old))")
                if !old { shot("act-images-\(row)") }
                cancel.tap()
                XCTAssertTrue(cancel.waitForNonExistence(timeout: 10))
            }
            app.element("tool.image").tap()
            let camera = app.element("images.camera")
            XCTAssertTrue(camera.waitForExistence(timeout: 5))
            sleep(1)
            camera.tap()
            // The iOS 26 simulator offers a camera (the Mac's); without one an alert comes. Either way the popover goes.
            XCTAssertTrue(camera.waitForNonExistence(timeout: 5), "popover stayed (camera, old \(old))")
            sleep(2)
            shot("act-images-camera-old\(old ? 1 : 0)")
            app.terminate()
        }
    }

    /// The text box's font popover: `More Fonts...` brings up the system font picker.
    ///
    /// Host-specific: the picker is out of process on iOS 27 (FontPickerUIService), and UIKit drops it
    /// when the service has not built it about 3 s after the present. On a loaded test Mac (load average over
    /// 200) the service took 3.4 to 4 s, cold and warm, so the picker never showed; on a less
    /// loaded Mac's simulator the same build shows it (2.15 s cold, 51 ms warm) and on the iPad it opens. On the slow host a
    /// missing picker is an expected failure; everywhere else it fails the test.
    func testMoreFontsOpensPicker() {
        for old in [false, true] {
            launchNotebook(old: old, steps: "page:1;wait:0.8;tap:tool.lasso;wait:0.6;objtap:150,170;wait:0.6;tap:text.font;wait:1")
            let more = app.element("font.more")
            XCTAssertTrue(more.waitForExistence(timeout: 5), "no font popover")
            sleep(1)
            more.tap()
            XCTAssertTrue(more.waitForNonExistence(timeout: 5), "font popover stayed")
            let picker = app.navigationBars.firstMatch.waitForExistence(timeout: 10) || app.searchFields.firstMatch.exists
            if !picker && Self.slowFontPickerHost {
                // The old logic still gets its run after an expected failure (`continueAfterFailure` would end it).
                continueAfterFailure = true
                defer { continueAfterFailure = false }
                XCTExpectFailure("Slow host: the font picker service is too slow for UIKit's 3 s limit",
                                 options: .nonStrict()) {
                    XCTFail("no font picker (old \(old), host \(ProcessInfo.processInfo.hostName))")
                }
            } else {
                XCTAssertTrue(picker, "no font picker (old \(old), host \(ProcessInfo.processInfo.hostName))")
            }
            app.terminate()
        }
    }

    /// The slow test host, where the font picker service is too slow (see `testMoreFontsOpensPicker`).
    private static var slowFontPickerHost: Bool {
        return ProcessInfo.processInfo.environment["NIB_SLOW_FONT_PICKER"] == "1"
    }

    /// Document menu: Duplicate makes one copy, also with a second tap right after the first.
    func testDuplicateStartsOnce() {
        for old in [false, true] {
            launchLibrary(old: old, seed: true)
            let menu = app.element("notebook.Biology.menu")
            XCTAssertTrue(menu.waitForExistence(timeout: 15))
            menu.tap()
            let duplicate = app.element("docmenu.duplicate")
            XCTAssertTrue(duplicate.waitForExistence(timeout: 5))
            sleep(1)
            duplicate.doubleTap()
            let copies = app.descendants(matching: .any).matching(identifier: "notebook.Biology 2")
            XCTAssertTrue(copies.firstMatch.waitForExistence(timeout: 15), "no copy (old \(old))")
            sleep(2)
            XCTAssertFalse(app.element("notebook.Biology 3").exists, "two copies (old \(old))")
            app.terminate()
        }
    }
}
