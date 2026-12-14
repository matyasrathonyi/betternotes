import XCTest

/// The page snaps to the screen width at the end of a pinch, and Nib's own Apple
/// Pencil Pro squeeze palette (opened with the DEBUG `debug.squeeze` button, no Pencil Pro needed).
@MainActor
final class PinchSnapSqueezeUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "w10d-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                               "-NibAppearance", "dark", "-NibOpenNotebook", "Biology", "-NibTestHooks",
                               "-NibAnyInput", "-editorPreferences", "<7b7d>", "-NibCoaches", "off"]
        app.launch()
        XCTAssertTrue(app.element("canvas.0").waitForExistence(timeout: 25), "the notebook did not open")
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 10))
        settle(1)
        app.typeKey("p", modifierFlags: [])
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private var status: String {
        app.element("debug.refresh").tap()
        return (app.element("debug.status").value as? String) ?? ""
    }

    private func value(_ key: String) -> String {
        let s = status
        guard let r = s.range(of: "\(key)=") else { return "" }
        return String(s[r.upperBound...].prefix { $0 != ";" })
    }

    private var pageWidth: CGFloat { app.element("canvas.0").frame.width }

    // MARK: Width snap

    private func zoom() -> (CGFloat, CGFloat) {
        settle(1)
        return (CGFloat(Double(value("zoom")) ?? 0), CGFloat(Double(value("fitw")) ?? 0))
    }

    /// A pinch that ends at `factor` times fit with `velocity` (scale per second). XCUITest's own
    /// `pinch(withScale:velocity:)` does not zoom the page on the simulator (UIKit sees the pinch
    /// begin and end with no change), so the DEBUG `debug.pinch` field ends one there and Nib runs
    /// its real snap after it. Real two-finger pinches were checked by hand on a device.
    private func pinch(to factor: CGFloat, velocity: CGFloat) -> CGFloat {
        let field = app.element("debug.pinch")
        field.tap()
        field.typeText(String(format: "%.3f,%.2f\n", factor, velocity))
        return zoom().0
    }

    func testPinchSnapsToScreenWidth() {
        let (start, width) = zoom()
        XCTAssertEqual(start, 1, accuracy: 0.01)
        XCTAssertGreaterThan(width, 1.5, "landscape: the page should start much narrower than the screen")
        // A slow pinch that ends near the screen width settles exactly at it, edge to edge.
        XCTAssertEqual(pinch(to: width * 0.95, velocity: 1), width, accuracy: 0.02, "a slow pinch near the width did not snap")
        XCTAssertEqual(pageWidth, app.windows.firstMatch.frame.width, accuracy: 2)
        // A quick pinch in goes back to the zoom before the snap (the whole page).
        XCTAssertEqual(pinch(to: width * 0.8, velocity: -10), 1, accuracy: 0.02, "a quick pinch in did not go back")
        // A quick pinch out goes straight to the width.
        XCTAssertEqual(pinch(to: 1.3, velocity: 10), width, accuracy: 0.02, "a quick pinch out did not snap to the width")
        // A slow pinch far past the width stays where it ends; a quick pinch in from there comes back to the width.
        XCTAssertEqual(pinch(to: width * 1.4, velocity: 1), width * 1.4, accuracy: 0.03, "a slow pinch past the width moved")
        XCTAssertEqual(pinch(to: width * 1.2, velocity: -10), width, accuracy: 0.02, "a quick pinch in from above did not land on the width")
        // A slow pinch far below the width stays.
        XCTAssertEqual(pinch(to: 1.5, velocity: -1), 1.5, accuracy: 0.03, "a slow pinch far from the width moved")
    }

    // MARK: Squeeze palette

    /// The palette is modal for VoiceOver (it hides the editor's elements), so the DEBUG button is
    /// pressed at its place, as a Pencil squeeze would come from anywhere.
    private func squeeze(_ at: CGRect) {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: at.midX, dy: at.midY)).tap()
    }

    /// The palette is an arc now; LaserZoomRulerSqueezeUITests covers it in depth.
    func testSqueezePalette() {
        let strokes = value("strokes")
        let button = app.element("debug.squeeze").frame
        squeeze(button)
        let palette = app.element("squeeze.palette")
        XCTAssertTrue(palette.waitForExistence(timeout: 3), "the squeeze palette did not open")
        let window = app.windows.firstMatch.frame
        for id in ["squeeze.undo", "squeeze.quick", "squeeze.pen", "squeeze.sizes", "squeeze.colors"] {
            let e = app.element(id)
            XCTAssertTrue(e.exists, "\(id) missing")
            XCTAssertTrue(window.contains(e.frame), "\(id) outside the window: \(e.frame)")
        }
        // The Saved Styles slot beside the colour is hidden for now.
        XCTAssertFalse(app.element("squeeze.styles").exists, "the hidden Saved Styles slot shows")
        XCTAssertTrue(app.element("squeeze.pen").isSelected)
        // A tool applies live and keeps the palette open.
        app.element("squeeze.highlighter").tap()
        XCTAssertTrue(app.element("squeeze.highlighter").isSelected)
        XCTAssertEqual(value("tool"), "highlighter")
        XCTAssertTrue(palette.exists, "picking a tool closed the palette")
        // The squeeze again (here the DEBUG button) closes it; nothing inked.
        squeeze(button)
        XCTAssertTrue(palette.waitForNonExistence(timeout: 2), "a second squeeze did not close the palette")
        XCTAssertEqual(value("strokes"), strokes)
    }
}
