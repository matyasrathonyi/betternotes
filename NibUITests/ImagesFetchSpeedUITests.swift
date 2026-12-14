import XCTest

/// Images popover hang (field log: 862 and 1111 ms on the main thread, `ImagesPopover.refresh` waiting on
/// the photos daemon inside `PHAsset.fetchAssets`). Opens the popover from a fresh launch, paired: the old fetch on the
/// main thread (`-NibImagesFetchOnMain YES`) and the new one off it, alternating. The app writes `imagesPopover`
/// (`loadMs`: main thread time building the popover) and `imagesFetch` (`ms`, `onMain`) field events, DEBUG logs them
/// as `[NibField]`: read them from the simulator log after the run. Needs Photos access granted to the app
/// (`xcrun simctl privacy <sim> grant photos com.matyasrathonyi.nib`); without it the test only checks the popover.
@MainActor
final class ImagesFetchSpeedUITests: XCTestCase {
    func testImagesPopoverOpensPaired() {
        continueAfterFailure = false
        for run in 0..<6 {
            let old = run % 2 == 1
            let app = XCUIApplication()
            app.launchArguments = ["-editorPreferences", "<7b7d>", "-NibAnyInput",
                                   "-NibStorageRoot", "uitest-images-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                                   "-NibAppearance", "dark", "-NibOpenNotebook", "Biology",
                                   "-NibSceneSteps", "tap:tool.writing;key:pen;wait:0.6;objects:done",
                                   "-NibImagesFetchOnMain", old ? "YES" : "NO"]
            app.launch()
            XCTAssertTrue(app.element("scene.done").waitForExistence(timeout: 40), "scene steps did not finish")
            app.element("tool.image").tap()
            XCTAssertTrue(app.element("images.popover").waitForExistence(timeout: 10), "no popover (old \(old))")
            if run == 0 { shot("images-popover-new-early") }
            // With access, the grid's first tile (a placeholder or a photo) is there; then the photos land.
            if app.element("images.grid").exists {
                XCTAssertTrue(app.element("images.photo.0").waitForExistence(timeout: 10), "no photo (old \(old))")
            }
            sleep(1)
            if run < 2 { shot("images-popover-\(old ? "old" : "new")") }
            app.terminate()
        }
    }

    /// A screenshot to `NIB_SHOT_DIR` (when set) as well as the result bundle.
    private func shot(_ name: String) {
        let image = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: image)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"].map({ URL(filePath: $0, directoryHint: .isDirectory) })
        else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? image.pngRepresentation.write(to: dir.appending(path: "\(name).png"))
    }
}
