import XCTest

/// Squeeze palette polish: renders of the open palette (light and dark, in the middle and near an
/// edge) and frame captures of its motion with the palette's clock slowed down (`squeezehover:slowmo:<x>`).
/// Pictures and numbers go to `$NIB_SHOT_DIR` when set (`TEST_RUNNER_NIB_SHOT_DIR=<folder>`).
@MainActor
final class SqueezePolishUITests: XCTestCase {
    var app: XCUIApplication!

    private func launch(_ appearance: String, frames: Bool = false) {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "sqp-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                               "-NibAppearance", appearance, "-NibOpenNotebook", "Biology", "-NibTestHooks",
                               "-NibAnyInput", "-editorPreferences", NibToolbarPrefs.full, "-NibCoaches", "off"]
        if frames, let dir { app.launchEnvironment["NIB_SHOT_DIR"] = dir.appending(path: "frames").path }
        app.launch()
        XCTAssertTrue(app.element("canvas.0").waitForExistence(timeout: 25), "the notebook did not open")
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 10))
        settle(1)
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private var dir: URL? {
        ProcessInfo.processInfo.environment["NIB_SHOT_DIR"].map { URL(filePath: $0, directoryHint: .isDirectory) }
    }

    private func shot(_ name: String) {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        let a = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? png.write(to: dir.appending(path: "\(name).png"))
    }

    private func note(_ line: String) {
        guard let dir else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: "numbers.txt")
        let old = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        try? (old + line + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    private func type(_ text: String) {
        let field = app.element("debug.squeezeAt")
        field.tap()
        field.typeText(text + "\n")
    }

    private func squeeze(at p: CGPoint) {
        type(String(format: "%.1f,%.1f", p.x, p.y))
        app.element("debug.squeeze").tap()
    }

    private func hook(_ id: String) { type("hover,\(id)") }

    private func paletteNumbers() -> [String: [Double]] {
        let v = (app.element("squeeze.palette").value as? String) ?? ""
        var out: [String: [Double]] = [:]
        for part in v.split(separator: ";") {
            let kv = part.split(separator: "=")
            guard kv.count == 2 else { continue }
            out[String(kv[0])] = kv[1].split(separator: ",").compactMap { Double($0) }
        }
        return out
    }

    /// The tip to the middle of the band (Undo's centre), the pitch (Undo to Redo) and an item's touch box.
    private func measure(_ tag: String) {
        let n = paletteNumbers()
        guard let u = n["undo"], let r = n["redo"], let t = n["tip"], u.count == 2, r.count == 2, t.count == 2 else {
            return note("\(tag): no numbers")
        }
        let undo = app.element("squeeze.undo").frame
        note(String(format: "%@: radius %.1f pt (ring diameter through the items %.1f pt), pitch %.1f pt, item box %.1f pt",
                    tag, hypot(u[0] - t[0], u[1] - t[1]), 2 * hypot(u[0] - t[0], u[1] - t[1]),
                    hypot(u[0] - r[0], u[1] - r[1]), undo.width))
    }

    private func renders(_ appearance: String) {
        launch(appearance)
        let palette = app.element("squeeze.palette")
        let window = app.windows.firstMatch.frame
        for (name, p) in [("middle", CGPoint(x: window.midX, y: window.midY + 40)),
                          ("edge-right", CGPoint(x: window.maxX - 40, y: window.midY + 60)),
                          ("edge-top", CGPoint(x: window.midX - 150, y: 200))] {
            squeeze(at: p)
            XCTAssertTrue(palette.waitForExistence(timeout: 3), "no palette at \(name)")
            settle(0.6)
            measure("\(appearance) \(name)")
            for id in ["squeeze.undo", "squeeze.redo", "squeeze.quick", "squeeze.sizes", "squeeze.colors"] {
                XCTAssertTrue(window.contains(app.element(id).frame), "\(name): \(id) off screen")
            }
            shot("\(appearance)-\(name)")
            app.element("squeeze.colors").tap()
            XCTAssertTrue(app.element("squeeze.color.0").waitForExistence(timeout: 2), "\(name): no colours flyout")
            settle(0.5)
            shot("\(appearance)-\(name)-colors")
            app.element("debug.squeeze").tap()
            XCTAssertTrue(palette.waitForNonExistence(timeout: 2), "\(name): the squeeze did not close it")
        }
    }

    func testRendersLight() { renders("light") }
    func testRendersDark() { renders("dark") }

    /// Frames of the open, a flyout opening, a flyout switch, a change of mind mid-sweep and a close in the middle
    /// of the open, rendered in the app every display frame (`frames:<tag>`, `SqueezeFrameProbe`) at a third of
    /// the speed (`slowmo:3`); XCUITest's own screenshots wait for the motion to end.
    func testMotionFrames() {
        launch("dark", frames: true)
        let window = app.windows.firstMatch.frame
        let p = CGPoint(x: window.midX, y: window.midY + 40)
        hook("slowmo:3")
        type(String(format: "%.1f,%.1f", p.x, p.y))
        let squeezeButton = app.element("debug.squeeze")
        hook("frames:open")
        squeezeButton.tap()
        XCTAssertTrue(app.element("squeeze.palette").waitForExistence(timeout: 3))
        settle(1.5)
        hook("frames:flyout-open")
        hook("squeeze.sizes")
        settle(1.5)
        hook("frames:flyout-switch")
        hook("squeeze.colors")
        settle(1.5)
        hook("frames:flyout-midswitch")
        hook("seq:60:squeeze.quick,squeeze.sizes")
        settle(1.5)
        // The tool row let go mid-drag: it settles from where it is, with its speed.
        hook("frames:scroll")
        let a = app.element("squeeze.pencil").frame, b = app.element("squeeze.highlighter").frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: a.midX, dy: a.midY))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: b.midX - (a.midX - b.midX) * 0.8, dy: b.midY - (a.midY - b.midY) * 0.8)),
                   withVelocity: 300, thenHoldForDuration: 0)
        settle(1.5)
        hook("frames:close")
        squeezeButton.tap()
        XCTAssertTrue(app.element("squeeze.palette").waitForNonExistence(timeout: 4))
        settle(1.5)
        // A second squeeze 80 ms (240 ms slowed) into the open: the close starts from where the open is.
        hook("frames:reverse")
        hook("reverse:240")
        settle(2)
        hook("slowmo:1")
    }
}
