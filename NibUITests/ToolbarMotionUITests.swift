import XCTest

/// Toolbar motion: the selected tool shows its colour icon again
/// (tool row and options capsule), and the toolbar animates (tile cross-fade, options bar
/// sliding behind the tool row while the next comes out, in-place cross-fades in the capsule).
/// Stills go to `NIB_SHOT_DIR` when set; `testMotionSequence*` runs a timed sequence of taps (scene steps, the
/// controls' own actions) for a simulator recording.
@MainActor
final class ToolbarMotionUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    private static let tools = ["tool.lasso", "tool.writing", "tool.eraser", "tool.text", "tool.element", "tool.image",
                                "tool.shapes", "tool.stickyNote", "tool.laser"]

    private func launch(_ appearance: String, steps: String = "", extra: [String] = []) {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAppearance", appearance, "-editorPreferences", NibToolbarPrefs.full, "-NibCoaches", "off",
                                "-NibSeedLibrary", "showcase", "-NibOpenTabs", "Math,Literature,History,Journal",
                                "-NibOpenNotebook", "Biology", "-NibTestHooks",
                                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
                                "-NibSceneSteps", "tap:tool.writing;key:pen;wait:0.6;" + steps + "objects:done"] + extra
        app.launch()
        XCTAssertTrue(app.element("scene.done").waitForExistence(timeout: 90), "scene steps did not finish")
        settle(0.8)
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: screenshot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] else { return }
        let url = URL(filePath: dir, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try? screenshot.pngRepresentation.write(to: url.appending(path: "\(name).png"))
    }

    private var selectedTools: [String] {
        Self.tools.filter { id in
            let e = app.element(id)
            return e.exists && (e.value as? String) == "1"
        }
    }

    /// Pixels of `element` within `tolerance` of `rgb` (0 to 255), from a screenshot of it.
    private func count(_ rgb: (Int, Int, Int), tolerance: Int = 28, in element: XCUIElement) -> Int {
        guard let cg = element.screenshot().image.cgImage else { return 0 }
        let w = cg.width, h = cg.height
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 0 }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var n = 0
        for i in stride(from: 0, to: data.count, by: 4)
        where abs(Int(data[i]) - rgb.0) <= tolerance && abs(Int(data[i + 1]) - rgb.1) <= tolerance
            && abs(Int(data[i + 2]) - rgb.2) <= tolerance {
            n += 1
        }
        return n
    }

    // MARK: Colour icons

    func testToolStillsDark() { stills("dark") }
    func testToolStillsLight() { stills("light") }

    /// Every tool selected in turn, then every writing sub-tool. The selected Eraser shows its colour icon (the
    /// cyan band of `eraserTool`'s colour layers, #45BFDB) on the pale violet tile (#DCCDFB dark, #E6DAFD light);
    /// before, it was a white glyph on the violet #8E51F2 tile, which has neither.
    private func stills(_ appearance: String) {
        launch(appearance)
        for tool in Self.tools {
            app.element(tool).tap()
            settle(0.8)
            shot("tm-\(appearance)-\(tool)")
            XCTAssertEqual(selectedTools, [tool], "\(appearance): after \(tool)")
            if tool == "tool.eraser" {
                let eraser = app.element("tool.eraser")
                XCTAssertGreaterThan(count((0x45, 0xBF, 0xDB), in: eraser), 20, "\(appearance): the selected eraser has no colour")
                let tile = appearance == "dark" ? (0xDC, 0xCD, 0xFB) : (0xE6, 0xDA, 0xFD)
                XCTAssertGreaterThan(count(tile, tolerance: 10, in: eraser), 200, "\(appearance): no pale violet tile")
            }
            if tool == "tool.element" || tool == "tool.image" {
                // Their cards open over the page; a tap on the page closes them.
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.75)).tap()
                settle(0.6)
            }
        }
        app.element("tool.writing").tap()
        settle(0.7)
        for sub in ["tool.pencil", "tool.highlighter", "tool.tape", "tool.drawShape", "tool.pen"] {
            let e = app.element(sub)
            guard e.exists else { continue }
            e.tap()
            settle(0.7)
            shot("tm-\(appearance)-sub-\(sub)")
        }
        let pen = app.element("tool.pen")
        XCTAssertGreaterThan(count(appearance == "dark" ? (0xDC, 0xCD, 0xFB) : (0xE6, 0xDA, 0xFD), tolerance: 10, in: pen), 150,
                             "\(appearance): the selected pen chip has no pale violet tile")
    }

    /// The pen's ink line under its chip with inks that are hard to see: black, white, the tile's own violet, the
    /// accent, the dark bar's grey and the light bar's.
    func testInkLineStillsDark() { inkStills("dark") }
    func testInkLineStillsLight() { inkStills("light") }

    private func inkStills(_ appearance: String) {
        // Its own tool state (EditorTestHooks.toolStateKey): the colours it sets never reach the simulator's shared
        // `editorToolState`, which other tests read.
        launch(appearance, extra: ["-NibStartPenType", "fountain"])
        for hex in ["000000", "FFFFFF", "DCCDFB", "E6DAFD", "8E51F2", "1F1F22", "F6F6F8"] {
            app.element("options.color.0").tap()
            settle(0.5)
            if !app.element("popover.color").exists { app.element("options.color.0").tap(); settle(0.5) }
            // The hex field is on the picker's Custom tab.
            let custom = app.segmentedControls["color.tabs"].buttons["Custom"]
            if custom.waitForExistence(timeout: 3), !custom.isSelected { custom.tap(); settle(0.4) }
            let field = app.element("color.hex")
            if field.waitForExistence(timeout: 3) {
                field.tap()
                field.typeText(XCUIKeyboardKey.delete.rawValue + String(repeating: XCUIKeyboardKey.delete.rawValue, count: 8)
                               + hex + "\n")
                settle(0.4)
            } else {
                XCTFail("\(appearance): no hex field for \(hex)")
            }
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.9)).tap()
            settle(0.7)
            shot("tm-\(appearance)-ink-\(hex)")
        }
    }

    // MARK: Motion

    /// A slow pass and a fast pass of tool changes, for `xcrun simctl io recordVideo`: Writing to Eraser and back
    /// (bars swap), Highlighter, Pen (in place), Lasso (bar goes), Writing (bar comes), other width and colour presets and back,
    /// then quick taps 80 and 140 ms apart (`rapid:` steps), which must settle on Writing with its bar under the tool row.
    func testMotionSequenceDark() { motion("dark") }
    func testMotionSequenceLight() { motion("light") }

    private func motion(_ appearance: String) {
        let slow = "wait:2.0;tap:tool.eraser;wait:1.2;tap:tool.writing;wait:1.2;tap:tool.highlighter;wait:1.2;tap:tool.pen;"
            + "wait:1.2;tap:tool.lasso;wait:1.2;tap:tool.writing;wait:1.2;tap:options.width.2;wait:1.2;tap:options.color.2;"
            + "wait:1.2;tap:options.width.1;wait:1.2;tap:options.color.1;"
            + "wait:1.2;tap:tool.text;wait:1.2;tap:tool.writing;wait:1.2;"
        let fast = "rapid:80=tool.eraser,tool.writing,tool.eraser,tool.lasso,tool.writing,tool.highlighter,tool.pen;wait:1.5;"
            + "rapid:140=tool.eraser,tool.writing,tool.lasso,tool.writing,tool.text,tool.writing;wait:1.5;"
        launch(appearance, steps: slow + fast)
        settle(0.5)
        shot("tm-\(appearance)-after-quick-taps")
        XCTAssertEqual(selectedTools, ["tool.writing"], "\(appearance): quick taps did not settle on Writing")
        let bar = app.element("editor.toolOptions")
        XCTAssertTrue(bar.exists && bar.isHittable, "\(appearance): the options bar is not showing after the quick taps")
        let row = app.element("tool.writing").frame
        XCTAssertLessThan(abs(bar.frame.minY - (row.maxY + 8)), 12, "\(appearance): the bar did not land under the tool row: \(bar.frame)")
    }
    /// Sub-tool changes for a recording (Highlighter to Tape and back, Pencil, Pen), each
    /// glyph keeping one size and one drawing in both states. Ends on the Pen: its chip and the tool row's Writing
    /// button show the pen type's colour icon with its blue barrel (#45BFDB; it was white and black, which read
    /// as a black glyph next to the yellow pencil and the green highlighter), and the sub-tools stay where they were.
    func testSubtoolMotionDark() { subtoolMotion("dark") }
    func testSubtoolMotionLight() { subtoolMotion("light") }

    private func subtoolMotion(_ appearance: String) {
        let steps = "wait:2.0;tap:tool.highlighter;wait:1.2;tap:tool.tape;wait:1.2;tap:tool.highlighter;wait:1.2;"
            + "tap:tool.pencil;wait:1.2;tap:tool.highlighter;wait:1.2;tap:tool.pen;wait:1.2;tap:tool.tape;wait:1.2;"
            + "tap:tool.pen;wait:1.2;"
        launch(appearance, steps: steps)
        shot("tm-\(appearance)-subtool-pen")
        let pen = app.element("tool.pen")
        XCTAssertGreaterThan(count((0x45, 0xBF, 0xDB), in: pen), 20, "\(appearance): the selected pen chip has no colour")
        XCTAssertGreaterThan(count((0x45, 0xBF, 0xDB), in: app.element("tool.writing")), 20,
                             "\(appearance): the Writing button's pen has no colour")
        // No sub-tool moved because another was selected (the selected one only makes room inside its own chip).
        let ids = ["tool.pen", "tool.pencil", "tool.highlighter", "tool.tape"]
        let before = ids.map { app.element($0).frame.minX }
        app.element("tool.highlighter").tap()
        settle(0.8)
        app.element("tool.tape").tap()
        settle(0.8)
        shot("tm-\(appearance)-subtool-tape")
        XCTAssertEqual(ids.map { app.element($0).frame.minX }, before, "\(appearance): sub-tools moved")
    }
}
