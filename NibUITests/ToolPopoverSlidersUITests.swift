import XCTest

/// Tool popover sliders (Fountain Pen popover): the live preview did not update, and adjusting a slider made the
/// popover flash.
///
/// A real finger drag (held before the lift) on each popover slider. The app's DEBUG probe (`popovers` verb,
/// `PopoverProbe`) counts page rebuilds while on screen, preview images shown while a slider is under the finger,
/// popover frames that moved from where they were at touch down, presentations and moves to a rebuilt anchor.
/// The probe is read with the popover closed (the debug field is outside it).
///
/// `-NibPopoverRebuilds` (DEBUG) brings back the old behaviour in the same binary: these tests fail with it.
@MainActor
final class ToolPopoverSlidersUITests: XCTestCase {
    var app: XCUIApplication!

    /// Extra launch arguments (the failing run on the old behaviour sets `NIB_OLD_POPOVERS`).
    private var extra: [String] {
        (ProcessInfo.processInfo.environment["NIB_OLD_POPOVERS"] == "1" ? ["-NibPopoverRebuilds"] : [])
            // The docked test: the sub-bar vertical at the left (its slots are one Thickness menu and the colours).
            + (name.contains("Docked") ? ["-NibSubBarDockStart", "left"] : [])
    }

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibTestHooks", "-NibAnyInput", "-NibAppearance", "dark", "-NibCoaches", "off",
                                "-editorPreferences", NibToolbarPrefs.full, "-editorToolState", "<7b7d>", "-editorShapeTool", "<7b7d>"] + extra
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 20))
        app.element("library.new").tap()
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let name = app.element("newNotebook.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Sliders")
        app.element("newNotebook.template.grid").tap()
        XCTAssertTrue(app.setSwitch("newNotebook.coverToggle", on: false))
        app.element("newNotebook.create").tap()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 20))
        waitForStatus("pages=1;")
        settle(1)
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    // MARK: Pen popover

    /// The Fountain Pen popover: each of the four sliders dragged and held. The preview follows
    /// Tip Flatness and Stroke Stabilization while the finger is down, the popover and every slider stay where
    /// they are, the page is not rebuilt and the popover is presented once.
    func testFountainSlidersMovePreviewLiveAndNothingElse() {
        app.typeKey("p", modifierFlags: [])
        waitForStatus("tool=pen;")
        openPopover("tool.pen", until: "penType.fountain")
        app.element("penType.fountain").tap()
        settle(0.6)
        closePopover("popover.penType")

        let before = probe()
        openPopover("tool.pen", until: "pen.tipFlatness")
        let popover = app.element("popover.penType")
        settle(0.8)
        let frame = popover.frame
        let ids = ["pen.tipSharpness", "pen.pressure", "pen.tipFlatness", "pen.stabilization"]
        let sliderFrames = ids.map { app.sliders[$0].frame }
        let preview = app.element("popover.preview")
        XCTAssertTrue(preview.exists)
        let previewBefore = Self.rgba(preview.screenshot().image)
        shot("fountain-before")

        drag("pen.tipFlatness", from: 1.0 / 3, to: 1)
        XCTAssertEqual(app.sliders["pen.tipFlatness"].value as? String, "100%")
        let previewFlat = Self.rgba(preview.screenshot().image)
        XCTAssertGreaterThan(Self.difference(previewBefore, previewFlat), 200,
                             "the preview did not change with Tip Flatness")
        drag("pen.stabilization", from: 0, to: 0.9)
        XCTAssertGreaterThan(Self.difference(previewFlat, Self.rgba(preview.screenshot().image)), 200,
                             "the preview did not change with Stroke Stabilization")
        drag("pen.tipSharpness", from: 0.5, to: 1)
        drag("pen.pressure", from: 0.5, to: 0)
        shot("fountain-after")
        let shown = ids.map { app.sliders[$0].value as? String }

        assertSame(popover.frame, frame, "the popover moved or resized")
        for (id, f) in zip(ids, sliderFrames) { assertSame(app.sliders[id].frame, f, "\(id) moved or resized") }
        closePopover("popover.penType")

        let after = probe()
        // What the knobs showed at the lift is what was stored: the reopened page shows the same.
        openPopover("tool.pen", until: "pen.tipFlatness")
        XCTAssertEqual(ids.map { app.sliders[$0].value as? String }, shown, "the stored values differ from the knobs")
        closePopover("popover.penType")
        probeCheck(before, after, "presents", { $0 == 1 }, "the popover was presented again: \(before) to \(after)")
        probeCheck(before, after, "swaps", { $0 == 0 }, "the popover moved to another button: \(before) to \(after)")
        probeCheck(before, after, "rebuilds", { $0 == 0 }, "the page was rebuilt under the finger: \(before) to \(after)")
        probeCheck(before, after, "moves", { $0 == 0 }, "the popover moved during a drag: \(before) to \(after)")
        // Tip Flatness (33% to 100%: two ticks) and Stroke Stabilization (continuous) change the Nib Ink sample.
        probeCheck(before, after, "live", { $0 >= 3 },
                                    "the preview did not follow the sliders while the finger was down: \(before) to \(after)")
    }

    // MARK: Stroke Settings (thickness)

    /// The thickness slider changes the selected width slot on every step: the popover stays on its slot button.
    func testThicknessSliderKeepsThePopoverOnItsSlot() {
        app.typeKey("p", modifierFlags: [])
        waitForStatus("tool=pen;")
        let slot = (0..<3).map { app.element("options.width.\($0)") }.first { ($0.value as? String) == "1" }
        XCTAssertNotNil(slot, "no selected width slot")
        guard let slot else { return }
        let slotFrame = slot.frame
        let before = probe()
        slot.tap()
        let slider = app.sliders["thickness.slider"]
        XCTAssertTrue(slider.waitForExistence(timeout: 5), "Stroke Settings did not open")
        settle(0.8)
        let popover = app.element("popover.thickness")
        let frame = popover.frame
        let sliderFrame = slider.frame
        let label = app.element("thickness.value").label
        let from = slider.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        let to = slider.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
        from.press(forDuration: 0.3, thenDragTo: to, withVelocity: 150, thenHoldForDuration: 0.6)
        settle(0.6)
        XCTAssertNotEqual(app.element("thickness.value").label, label, "the width did not change")
        assertSame(popover.frame, frame, "the popover moved or resized")
        assertSame(slider.frame, sliderFrame, "the slider moved or resized")
        assertSame(slot.frame, slotFrame, "the width slot moved or resized")
        shot("thickness-after")
        closePopover("popover.thickness")
        let after = probe()
        probeCheck(before, after, "presents", { $0 == 1 }, "\(before) to \(after)")
        probeCheck(before, after, "swaps", { $0 == 0 }, "the popover moved to a rebuilt slot: \(before) to \(after)")
        probeCheck(before, after, "moves", { $0 == 0 }, "the popover moved during the drag: \(before) to \(after)")
        probeCheck(before, after, "rebuilds", { $0 == 0 }, "the page was rebuilt: \(before) to \(after)")
    }

    // MARK: Highlighter and tape

    /// The highlighter's Stroke Stabilization slider and the tape's switches: no rebuild, nothing moves.
    func testHighlighterSliderAndTapeSwitchesStayInPlace() {
        app.typeKey("p", modifierFlags: [])
        waitForStatus("tool=pen;")
        let highlighter = app.element("tool.highlighter")
        XCTAssertTrue(highlighter.waitForExistence(timeout: 5))
        highlighter.tap()
        waitForStatus("tool=highlighter;")
        let before = probe()
        openPopover("tool.highlighter", until: "highlighter.stabilization")
        let popover = app.element("popover.inkOptions")
        settle(0.8)
        let frame = popover.frame
        drag("highlighter.stabilization", from: 0, to: 0.7)
        XCTAssertNotEqual(app.sliders["highlighter.stabilization"].value as? String, "0%", "the slider did not move")
        let straight = app.switches["highlighter.straightLine"]
        let switchFrame = straight.frame
        straight.tap()
        settle(0.6)
        assertSame(popover.frame, frame, "the highlighter popover moved or resized")
        assertSame(straight.frame, switchFrame, "the switch moved")
        closePopover("popover.inkOptions")

        let tape = app.element("tool.tape")
        tape.tap()
        waitForStatus("tool=tape;")
        openPopover("tool.tape", until: "tape.straight")
        let tapePopover = app.element("popover.tapeOptions")
        settle(0.8)
        let tapeFrame = tapePopover.frame
        // The tape ignores the Pencil's roll, so its popover has no React to Pen Rotation row.
        XCTAssertFalse(app.switches["tape.rotation"].exists, "the tape popover still shows React to Pen Rotation")
        XCTAssertFalse(tapePopover.staticTexts["React to Pen Rotation"].exists, "the tape popover still names roll")
        app.switches["tape.straight"].tap()
        settle(0.6)
        assertSame(tapePopover.frame, tapeFrame, "the tape popover moved or resized")
        closePopover("popover.tapeOptions")
        let after = probe()
        probeCheck(before, after, "rebuilds", { $0 == 0 }, "a page was rebuilt: \(before) to \(after)")
        probeCheck(before, after, "moves", { $0 == 0 }, "\(before) to \(after)")
        probeCheck(before, after, "swaps", { $0 == 0 }, "\(before) to \(after)")
    }

    // MARK: Switches that grey others

    /// Draw and Hold greys its Advanced Options, Pen Gestures greys its second row, Draw Shape's options are
    /// plain switches: each changes in place, the page is not rebuilt and nothing moves.
    func testDrawAndHoldPenGesturesAndDrawShapeSwitchesStayInPlace() {
        app.typeKey("p", modifierFlags: [])
        waitForStatus("tool=pen;")
        let before = probe()
        openPenSettingsPage("pen.drawAndHold")
        let hold = app.switches["ink.drawAndHold"], snap = app.switches["ink.snapToShapes"], fill = app.switches["ink.fillColor"]
        XCTAssertTrue(hold.waitForExistence(timeout: 5), "Draw and Hold did not open")
        let page = app.element("popover.drawAndHold")
        settle(0.8)
        let frame = page.frame
        let frames = [hold.frame, snap.frame, fill.frame]
        let wasOn = hold.value as? String == "1"
        hold.tap()
        hold.waitForValueChange(from: wasOn ? "1" : "0")
        settle(0.3)
        XCTAssertNotEqual(hold.value as? String == "1", wasOn, "Draw and Hold did not switch")
        XCTAssertEqual(snap.isEnabled, !wasOn, "Snap to Other Shapes did not follow Draw and Hold")
        XCTAssertEqual(fill.isEnabled, !wasOn, "Fill Color did not follow Draw and Hold")
        hold.tap()
        hold.waitForValueChange(from: wasOn ? "0" : "1")
        settle(0.3)
        XCTAssertEqual(snap.isEnabled, wasOn, "Snap to Other Shapes did not follow Draw and Hold back")
        if snap.isEnabled { snap.tap(); settle(0.4); snap.tap(); settle(0.4) }
        assertSame(page.frame, frame, "the Draw and Hold page moved or resized")
        for (e, f) in zip([hold, snap, fill], frames) { assertSame(e.frame, f, "a Draw and Hold switch moved") }
        shot("draw-and-hold")
        closePopover("popover.drawAndHold")

        openPenSettingsPage("pen.gestures")
        let scribble = app.switches["pen.scribbleToErase"], shapes = app.switches["pen.scribbleShapes"]
        XCTAssertTrue(scribble.waitForExistence(timeout: 5), "Pen Gestures did not open")
        let gestures = app.element("popover.penGestures")
        settle(0.8)
        let gestureFrame = gestures.frame
        let shapesFrame = shapes.frame
        let scribbleOn = scribble.value as? String == "1"
        scribble.tap()
        scribble.waitForValueChange(from: scribbleOn ? "1" : "0")
        settle(0.3)
        // Erase Shapes and Highlighter also governs the eraser: it stays available.
        XCTAssertTrue(shapes.isEnabled, "Erase Shapes and Highlighter went off with Scribble to Erase")
        scribble.tap()
        scribble.waitForValueChange(from: scribbleOn ? "0" : "1")
        settle(0.3)
        XCTAssertTrue(shapes.isEnabled, "Erase Shapes and Highlighter is not available")
        assertSame(gestures.frame, gestureFrame, "the Pen Gestures page moved or resized")
        assertSame(shapes.frame, shapesFrame, "Erase Shapes and Highlighter moved")
        shot("pen-gestures")
        closePopover("popover.penGestures")

        app.typeKey("d", modifierFlags: [])
        waitForStatus("tool=drawShape;")
        openPopover("tool.drawShape", until: "ink.snapToShapes")
        let shapePopover = app.element("popover.drawShapeOptions")
        settle(0.8)
        let shapeFrame = shapePopover.frame
        let shapeSnap = app.switches["ink.snapToShapes"], shapeFill = app.switches["ink.fillColor"]
        let fillWas = shapeFill.value as? String
        shapeSnap.tap()
        settle(0.4)
        shapeFill.tap()
        shapeFill.waitForValueChange(from: fillWas)
        settle(0.3)
        XCTAssertNotEqual(shapeFill.value as? String, fillWas, "Fill Color did not switch")
        assertSame(shapePopover.frame, shapeFrame, "the Draw Shape popover moved or resized")
        shapeSnap.tap()
        shapeFill.tap()
        settle(0.4)
        closePopover("popover.drawShapeOptions")
        let after = probe()
        probeCheck(before, after, "rebuilds", { $0 == 0 }, "a page was rebuilt: \(before) to \(after)")
        probeCheck(before, after, "moves", { $0 == 0 }, "\(before) to \(after)")
    }

    /// The pen popover, Pen Settings, then the page `row` pushes.
    private func openPenSettingsPage(_ row: String) {
        openPopover("tool.pen", until: "pen.settings")
        app.element("pen.settings").tap()
        XCTAssertTrue(app.element(row).waitForExistence(timeout: 5), "Pen Settings did not open")
        app.element(row).tap()
    }

    // MARK: Colour picker

    /// Taps on the presets and a wheel drag: the check moves, the slot under the popover follows, the page is
    /// not rebuilt and the popover stays on its slot.
    func testColorPickerChangesInPlace() {
        colorPickerChangesInPlace()
    }

    /// The same with the sub-bar docked at the left (vertical slots; the bar gave up in place before).
    func testColorPickerChangesInPlaceDocked() {
        colorPickerChangesInPlace()
    }

    private func colorPickerChangesInPlace() {
        app.typeKey("p", modifierFlags: [])
        waitForStatus("tool=pen;")
        let slot = (0..<8).map { app.element("options.color.\($0)") }.first { ($0.value as? String) == "1" }
        XCTAssertNotNil(slot, "no selected colour slot")
        guard let slot else { return }
        let slotFrame = slot.frame
        let slotLook = Self.rgba(slot.screenshot().image)
        let before = probe()
        slot.tap()
        let popover = app.element("popover.color")
        XCTAssertTrue(popover.waitForExistence(timeout: 5), "the colour picker did not open")
        var layouts = 0
        if !app.element("color.preset.3").exists {
            app.segmentedControls["color.tabs"].buttons.element(boundBy: 0).tap()
            layouts += 1
        }
        XCTAssertTrue(app.element("color.preset.3").waitForExistence(timeout: 5))
        settle(0.8)
        let frame = popover.frame
        for i in [3, 7, 12] {
            let swatch = app.element("color.preset.\(i)")
            swatch.tap()
            settle(0.5)
            XCTAssertTrue(swatch.isSelected, "the check did not move to preset \(i)")
            assertSame(popover.frame, frame, "the colour picker moved after preset \(i)")
        }
        XCTAssertGreaterThan(Self.colorDifference(slotLook, Self.rgba(slot.screenshot().image)), 20,
                             "the colour slot did not follow the picker")
        shot("color-presets")
        // The Custom tab (and its wheel mode) is a new layout: those rebuild, once each.
        app.segmentedControls["color.tabs"].buttons.element(boundBy: 1).tap()
        layouts += 1
        settle(0.6)
        if !app.element("color.wheel").exists, app.element("color.wheelMode").exists {
            app.element("color.wheelMode").tap()
            layouts += 1
            settle(0.6)
        }
        let wheel = app.element("color.wheel")
        XCTAssertTrue(wheel.exists, "no colour wheel")
        let wheelFrame = popover.frame
        let hex = (app.textFields["color.hex"].value as? String) ?? ""
        let a = wheel.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
        let b = wheel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
        a.press(forDuration: 0.3, thenDragTo: b, withVelocity: 150, thenHoldForDuration: 0.5)
        settle(0.7)
        XCTAssertNotEqual((app.textFields["color.hex"].value as? String) ?? "", hex, "the wheel did not change the colour")
        assertSame(popover.frame, wheelFrame, "the colour picker moved with the wheel")
        shot("color-wheel")
        assertSame(slot.frame, slotFrame, "the colour slot moved or resized")
        closePopover("popover.color")
        let after = probe()
        probeCheck(before, after, "presents", { $0 == 1 }, "the picker was presented again: \(before) to \(after)")
        probeCheck(before, after, "swaps", { $0 == 0 }, "the picker moved to a rebuilt slot: \(before) to \(after)")
        probeCheck(before, after, "moves", { $0 == 0 }, "\(before) to \(after)")
        probeCheck(before, after, "rebuilds", { $0 == layouts },
                       "the picker was rebuilt by a preset tap or the wheel (\(layouts) tab changes): \(before) to \(after)")
    }

    // MARK: Helpers

    /// Drags the slider's knob from `from` to `to` (0...1), held 0.6 s before the lift, like a finger.
    private func drag(_ id: String, from: Double, to: Double) {
        let slider = app.sliders[id]
        XCTAssertTrue(slider.waitForExistence(timeout: 5), "no slider \(id)")
        // The knob's centre runs from about 4% to 96% of the slider's width.
        func x(_ v: Double) -> Double { 0.045 + 0.91 * v }
        let a = slider.coordinate(withNormalizedOffset: CGVector(dx: x(from), dy: 0.5))
        let b = slider.coordinate(withNormalizedOffset: CGVector(dx: min(0.99, x(to) + (to >= 1 ? 0.05 : 0)), dy: 0.5))
        a.press(forDuration: 0.3, thenDragTo: b, withVelocity: 120, thenHoldForDuration: 0.6)
        settle(0.7)
    }

    private func openPopover(_ button: String, until id: String) {
        app.openPopover(app.element(button), until: app.element(id))
    }

    /// Closes the popover with one tap on the page's empty right side (a tap closes it; nothing draws) and waits until
    /// it is gone (under load it goes seconds after the tap; a second tap would land on the page).
    private func closePopover(_ id: String) {
        app.closePopover(app.element(id), tapAt: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.85)))
        settle(0.5)
    }

    private func probe() -> [String: String] {
        var out: [String: String] = [:]
        for part in command("popovers").split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2 { out[kv[0]] = kv[1] }
        }
        return out
    }

    /// `NIB_NO_PROBE=1`: the run is on a build from before the probe's counters (the old-code proof on main):
    /// a counter it does not print is not checked; the frames, values and pixels still are.
    private func probeCheck(_ a: [String: String], _ b: [String: String], _ key: String, _ ok: (Int) -> Bool,
                            _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        if b[key] == nil, ProcessInfo.processInfo.environment["NIB_NO_PROBE"] == "1" { return }
        XCTAssertTrue(ok(delta(a, b, key)), "\(key) \(delta(a, b, key)): \(message)", file: file, line: line)
    }

    private func delta(_ a: [String: String], _ b: [String: String], _ key: String) -> Int {
        (Int(b[key] ?? "") ?? -1000) - (Int(a[key] ?? "") ?? 0)
    }

    /// Types a `debug.cmd` command and returns the editor's answer.
    private func command(_ text: String) -> String {
        let field = app.element("debug.cmd")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let answer = app.element("debug.answer")
        let before = (answer.value as? String) ?? ""
        field.tap()
        field.typeText(text + "\n")
        let end = Date().addingTimeInterval(2)
        while ((answer.value as? String) ?? "") == before, Date() < end { Thread.sleep(forTimeInterval: 0.1) }
        // Hide the keyboard (the command field had focus).
        if app.keyboards.count > 0, app.element("debug.refresh").exists { app.element("debug.refresh").tap() }
        settle(0.4)
        return (answer.value as? String) ?? ""
    }

    private func assertSame(_ a: CGRect, _ b: CGRect, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        let same = abs(a.minX - b.minX) <= 1 && abs(a.minY - b.minY) <= 1 && abs(a.width - b.width) <= 1
            && abs(a.height - b.height) <= 1
        XCTAssertTrue(same, "\(message): \(b) to \(a)", file: file, line: line)
    }

    private func waitForStatus(_ fragment: String, _ message: String = "", timeout: TimeInterval = 10) {
        let predicate = NSPredicate(format: "value CONTAINS %@", fragment)
        let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: app.element("debug.status"))],
                                      timeout: timeout)
        let status = (app.element("debug.status").value as? String) ?? ""
        XCTAssertEqual(result, .completed, "\(message) expected \(fragment), status is \(status)")
    }

    private func settle(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    static func rgba(_ image: UIImage) -> [UInt8] {
        guard let cg = image.cgImage else { return [] }
        let w = cg.width, h = cg.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return px
    }

    /// Pixels where any channel differs by more than 40 levels.
    static func colorDifference(_ a: [UInt8], _ b: [UInt8]) -> Int {
        guard a.count == b.count else { return Int.max }
        var n = 0
        for i in stride(from: 0, to: a.count, by: 4)
        where (0..<3).contains(where: { abs(Int(a[i + $0]) - Int(b[i + $0])) > 40 }) { n += 1 }
        return n
    }

    /// Pixels whose brightness differs by more than 60 levels.
    static func difference(_ a: [UInt8], _ b: [UInt8]) -> Int {
        guard a.count == b.count else { return Int.max }
        var n = 0
        for i in stride(from: 0, to: a.count, by: 4) where abs(Int(a[i + 1]) - Int(b[i + 1])) > 60 { n += 1 }
        return n
    }
}
