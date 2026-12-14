import XCTest

/// Library open speed with many tabs (template-paper notebooks opened from the library were seen to draw
/// their first paper tile about 1.1 s after the open, under the cover's 2x clock, with 35 tabs open). Seeded test
/// library: 45 lined (template paper) notebooks and 5 PDF notebooks, 35 of them open as tabs. Opens five template and
/// five PDF notebooks from the library by tapping their covers, then again after a background and foreground cycle,
/// then `+ New` and Quick Note. The app writes the `perf` events (`open`, `cover`, `menu`/`newPanel`, `create`,
/// `foreground`) and the `paperTiles` / `paperWhy` facts; DEBUG logs them as `[NibField]` lines: read them from the
/// simulator log after the run. Environment through `TEST_RUNNER_` variables: `NIB_COVER_SPEED` (`-NibCoverSpeed`), `NIB_OPEN_MOTION`, `NIB_OPEN_MS`,
/// `NIB_COVER_ROUNDS` (opens of each kind, default 5), `NIB_CLOCK_LAG`, `NIB_COVER_OLD`.
@MainActor
final class CoverOpenSpeedUITests: XCTestCase {
    var app: XCUIApplication!

    func testLibraryOpensWithManyTabs() {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication()
        let tabs = (1...34).map { "Notebook \($0)" }.joined(separator: ",")
        app.launchArguments = ["-NibStorageRoot", "cover-\(UUID().uuidString)", "-NibSeedLibrary", "perf",
                               "-NibSeedCount", "45", "-NibSeedPDF", "5", "-libraryViewMode", "grid",
                               "-librarySort", "modified", "-NibCoaches", "off",
                               "-NibOpenTabs", tabs, "-NibOpenNotebook", "Notebook 35"]
        let env = ProcessInfo.processInfo.environment
        if let speed = env["NIB_COVER_SPEED"], !speed.isEmpty { app.launchArguments += ["-NibCoverSpeed", speed] }
        // `NIB_OPEN_MOTION` (`-NibOpenMotion slide|system`) and `NIB_OPEN_MS` (`-NibOpenMotionMs`): how the editor comes
        // up over the library (`LibrarySlide`).
        if let motion = env["NIB_OPEN_MOTION"], !motion.isEmpty { app.launchArguments += ["-NibOpenMotion", motion] }
        if let ms = env["NIB_OPEN_MS"], !ms.isEmpty { app.launchArguments += ["-NibOpenMotionMs", ms] }
        // `NIB_CLOCK_LAG` ms: the window's clock behind the global one (DEBUG `-NibClockLag`); `NIB_COVER_OLD=1`: the
        // speed-up's old beginTime on the global clock (`-NibCoverClockOld`), for the paired check.
        if let lag = env["NIB_CLOCK_LAG"], !lag.isEmpty { app.launchArguments += ["-NibClockLag", lag] }
        if env["NIB_COVER_OLD"] == "1" { app.launchArguments += ["-NibCoverClockOld", "YES"] }
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["canvas.0"].waitForExistence(timeout: 90))
        Thread.sleep(forTimeInterval: 3)
        close()
        let rounds = Int(ProcessInfo.processInfo.environment["NIB_COVER_ROUNDS"] ?? "") ?? 5
        openEach(rounds)
        // A background and foreground cycle, as in the observed session (Nib came back from the background before the opens).
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 5)
        app.activate()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 15))
        Thread.sleep(forTimeInterval: 2)
        openEach(2)
        app.element("library.new").tap()
        let quick = app.element("library.new.quickNote")
        XCTAssertTrue(quick.waitForExistence(timeout: 5))
        quick.tap()
        Thread.sleep(forTimeInterval: 4)
        close()
    }

    /// Opens `n` template notebooks (Notebook 45 down) and `n` PDF notebooks, alternating, each held 3 s.
    private func openEach(_ n: Int) {
        for i in 0..<n {
            for title in ["Notebook \(45 - i)", "PDF \(i + 1)"] {
                let cell = app.element("notebook.\(title)")
                if !cell.waitForExistence(timeout: 5) || !cell.isHittable { app.swipeUp() }
                guard cell.waitForExistence(timeout: 10) else {
                    XCTFail("no cover \(title)")
                    continue
                }
                cell.tap()
                Thread.sleep(forTimeInterval: 3)
                close()
            }
        }
    }

    private func close() {
        let close = app.element("editor.close")
        guard close.waitForExistence(timeout: 15) else { return XCTFail("no editor") }
        close.tap()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 15))
        Thread.sleep(forTimeInterval: 1.5)
    }
}
