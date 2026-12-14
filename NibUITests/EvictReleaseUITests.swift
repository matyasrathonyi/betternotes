import XCTest

/// Freeing far pages' ink (field log: a 354 ms hang in `NotebookSession.evictDrawings`, freeing ink arrays
/// on the main thread). Jumps through "Perf 300 Inked" so pages far behind are dropped, paired: the old free on the main
/// thread (`-NibEvictReleaseOnMain YES`) and the new background release. The app writes one `evict` field event per
/// drop (`dropped`, `mainMs`, `onMain`), DEBUG logs it as `[NibField] evict`: read them from the simulator log. The
/// test checks the app survives the jumps; `[NibScene] inkdump strokes=` after the jump back to page 0 shows the dropped
/// page read back with its strokes.
@MainActor
final class EvictReleaseUITests: XCTestCase {
    func testFarPagesDropPaired() {
        continueAfterFailure = false
        let jumps = stride(from: 0, through: 120, by: 15).map { "page:\($0);wait:0.8" } + ["page:0;wait:1.5;inkdump"]
        for run in 0..<2 {
            let old = run % 2 == 1
            let app = XCUIApplication()
            app.launchArguments = ["-editorPreferences", "<7b7d>", "-NibAnyInput",
                                   "-NibStorageRoot", "uitest-evict-\(UUID().uuidString)", "-NibSeedLibrary", "perf-pages",
                                   "-NibOpenNotebook", "Perf 300 Inked",
                                   "-NibSceneSteps", "wait:1;" + jumps.joined(separator: ";") + ";objects:done",
                                   "-NibEvictReleaseOnMain", old ? "YES" : "NO"]
            app.launch()
            XCTAssertTrue(app.element("scene.done").waitForExistence(timeout: 240), "scene steps did not finish (old \(old))")
            XCTAssertEqual(app.state, .runningForeground, "app is gone (old \(old))")
            // Page 0 again, read back from disk after it was dropped: its strokes show.
            if run < 2 {
                let name = "evict-back-\(old ? "old" : "new")"
                let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                a.name = name
                a.lifetime = .keepAlways
                add(a)
                if let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] {
                    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                    try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(filePath: dir).appending(path: "\(name).png"))
                }
            }
            app.terminate()
        }
    }
}
