import XCTest

/// The default bar has no Draw Shape, Elements or Laser Pointer; Toolbar Customization
/// adds and removes them; the laser shows by itself while mirroring (simulated with `debug.cmd` `mirror on`,
/// the simulator has no external display a test can attach) in the last tool slot, and no other control
/// moves. Record and Accessories, after the tools, slide by the laser's slot while it fades in or out
/// (the shift stays, but animated). Shots go to `NIB_SHOT_DIR` when set.
@MainActor
final class ToolbarDefaultsUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    /// The default toolbar (`{}` Settings) on Biology, pen selected.
    private func launch(_ extra: [String] = []) {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAppearance", "dark", "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>",
                                "-NibCoaches", "off", "-NibSeedLibrary", "showcase", "-NibOpenNotebook", "Biology",
                                "-NibTestHooks", "-NibAnyInput",
                                "-NibSceneSteps", "tap:tool.writing;key:pen;wait:0.6;objects:done"] + extra
        app.launch()
        XCTAssertTrue(app.element("scene.done").waitForExistence(timeout: 40), "scene steps did not finish")
        settle(0.8)
    }

    private static let rowTools = ["tool.lasso", "tool.writing", "tool.eraser", "tool.text", "tool.image", "tool.shapes",
                                   "tool.stickyNote"]
    private static let rowOthers = ["editor.sidebar", "editor.addPage", "editor.share", "editor.more"]
    /// After the tools' divider: they make room for the laser's slot (its 46 pt and the 4 pt gap).
    private static let rowActions = ["tool.record", "tool.accessories"]

    func testDefaultBarLeavesOutShapePenStickersAndLaser() {
        launch()
        for id in Self.rowTools + ["tool.pen", "tool.pencil", "tool.highlighter", "tool.tape"] {
            XCTAssertTrue(app.element(id).waitForExistence(timeout: 5), "\(id) missing from the default bar")
        }
        for id in ["tool.element", "tool.laser", "tool.drawShape", "tool.moreTools"] {
            XCTAssertFalse(app.element(id).exists, "\(id) is in the default bar")
        }
        shot("default-bar")
    }

    /// The laser comes with mirroring, in the slot after Sticky Note, and leaves with it; no other control
    /// moves either time. Pointing when mirroring ends goes back to the writing tool used last (Pencil).
    func testLaserShowsOnlyWhileMirroring() {
        launch()
        app.element("tool.pencil").tap()
        settle(0.6)
        let before = frames()
        var actions: [String: CGRect] = [:]
        for id in Self.rowActions { actions[id] = app.element(id).frame }
        XCTAssertFalse(app.element("tool.laser").exists)
        XCTAssertEqual(command("mirror on"), "mirror=on")
        let laser = app.element("tool.laser")
        XCTAssertTrue(laser.waitForExistence(timeout: 5), "no laser while mirroring")
        settle(0.6)
        // The shift stays, but animated. Record and Accessories slid from 50 pt left of
        // their new places; part way they were in between and the laser part faded in.
        assertSlid(motion(), count: 1, from: -50, "laser appeared")
        assertUnmoved(before, frames(), "laser appeared")
        for id in Self.rowActions {
            XCTAssertEqual(app.element(id).frame.minX, actions[id]!.minX + 50, accuracy: 1, "\(id) did not move by the laser's slot")
        }
        let sticky = app.element("tool.stickyNote").frame
        XCTAssertEqual(laser.frame.minX, sticky.maxX + 4, accuracy: 1, "the laser is not in the slot after Sticky Note")
        XCTAssertLessThan(laser.frame.maxX, app.element("tool.record").frame.minX)
        shot("bar-mirroring")
        laser.tap()
        settle(0.6)
        XCTAssertEqual(laser.value as? String, "1", "the laser did not turn on")
        assertUnmoved(before, frames(), "laser selected")
        shot("bar-mirroring-laser-on")
        XCTAssertEqual(command("mirror off"), "mirror=off")
        XCTAssertTrue(laser.waitForNonExistence(timeout: 5), "the laser stayed after mirroring ended")
        settle(0.6)
        assertSlid(motion(), count: 2, from: 50, "laser left")
        assertUnmoved(before, frames(), "laser left")
        for id in Self.rowActions {
            XCTAssertEqual(app.element(id).frame.minX, actions[id]!.minX, accuracy: 1, "\(id) did not come back")
        }
        XCTAssertTrue(status().contains("tool=pencil;"), "not back on Pencil: \(status())")
        XCTAssertTrue(app.element("tool.pencil").isSelected || app.element("tool.writing").isSelected,
                      "the writing tool is not selected")
    }

    /// Reduce Motion: the laser and the shift come and go at once, to the same places.
    func testLaserShiftWithReduceMotionIsNotAnimated() {
        launch(["-NibReduceMotion", "on"])
        let before = frames()
        var actions: [String: CGRect] = [:]
        for id in Self.rowActions { actions[id] = app.element(id).frame }
        XCTAssertEqual(command("mirror on"), "mirror=on")
        XCTAssertTrue(app.element("tool.laser").waitForExistence(timeout: 5), "no laser while mirroring")
        settle(0.6)
        let on = motion()
        XCTAssertEqual(on["animated"], 0, "the shift slid with Reduce Motion: \(on)")
        XCTAssertEqual(on["immediate"], 1, "the laser change was not recorded: \(on)")
        assertUnmoved(before, frames(), "laser appeared")
        for id in Self.rowActions {
            XCTAssertEqual(app.element(id).frame.minX, actions[id]!.minX + 50, accuracy: 1, "\(id) did not move by the laser's slot")
        }
        XCTAssertEqual(command("mirror off"), "mirror=off")
        XCTAssertTrue(app.element("tool.laser").waitForNonExistence(timeout: 5))
        settle(0.6)
        let off = motion()
        XCTAssertEqual(off["animated"], 0, "the shift slid back with Reduce Motion: \(off)")
        XCTAssertEqual(off["immediate"], 2, "the laser leaving was not recorded: \(off)")
        for id in Self.rowActions {
            XCTAssertEqual(app.element(id).frame.minX, actions[id]!.minX, accuracy: 1, "\(id) did not come back")
        }
    }

    /// A display already on at launch: the first layout has the laser and the shifted Record and Accessories,
    /// with no slide. When it leaves later, the row slides back by the laser's slot.
    func testLaunchWithDisplayPlacesTheLaserWithoutMotion() {
        launch(["-NibSimulateMirroring"])
        let laser = app.element("tool.laser")
        XCTAssertTrue(laser.waitForExistence(timeout: 5), "no laser at launch with a display")
        XCTAssertEqual(laser.frame.minX, app.element("tool.stickyNote").frame.maxX + 4, accuracy: 1,
                       "the laser is not in the slot after Sticky Note")
        let launched = motion()
        XCTAssertEqual(launched["animated"], 0, "the row slid at launch: \(launched)")
        let before = frames()
        var actions: [String: CGRect] = [:]
        for id in Self.rowActions { actions[id] = app.element(id).frame }
        shot("bar-launch-mirroring")
        XCTAssertEqual(command("mirror off"), "mirror=off")
        XCTAssertTrue(laser.waitForNonExistence(timeout: 5), "the laser stayed after mirroring ended")
        settle(0.6)
        assertSlid(motion(), count: 1, from: 50, "laser left")
        assertUnmoved(before, frames(), "laser left")
        for id in Self.rowActions {
            XCTAssertEqual(app.element(id).frame.minX, actions[id]!.minX - 50, accuracy: 1,
                           "\(id) was not placed shifted at launch")
        }
    }

    /// Toolbar Customization adds Elements, Laser Pointer and Draw Shape and takes them out again. Added by
    /// hand, the laser stays when mirroring ends.
    func testCustomizeAddsAndRemovesTheThree() {
        launch()
        openCustomization()
        shot("customize-default")
        // More Tools and its footnote sit under the visible tools; the list is lazy, so scroll to them.
        let footnote = app.staticTexts["Laser Pointer shows in the toolbar by itself while your iPad is mirroring or presenting."]
        XCTAssertTrue(reveal(footnote, down: true), "no note on the laser")
        shot("customize-more-tools")
        for id in ["element", "laser"] {
            let add = app.element("toolbarCustomization.add.\(id)")
            XCTAssertTrue(add.waitForExistence(timeout: 5), "no add row for \(id)")
            add.tap()
            XCTAssertTrue(app.element("toolbarCustomization.tool.\(id)").waitForExistence(timeout: 5), "\(id) not added")
        }
        XCTAssertFalse(footnote.exists, "the laser note stayed after adding the laser")
        XCTAssertTrue(reveal(app.element("toolbarCustomization.writingTools"), down: false))
        app.element("toolbarCustomization.writingTools").tap()
        let addShape = app.element("writingTools.add.drawShape")
        XCTAssertTrue(addShape.waitForExistence(timeout: 5), "no add row for Draw Shape")
        shot("customize-writing-tools-default")
        addShape.tap()
        XCTAssertTrue(app.element("writingTools.drawShape").waitForExistence(timeout: 5), "Draw Shape not added")
        closeCustomization()
        for id in ["tool.element", "tool.laser", "tool.drawShape"] {
            XCTAssertTrue(app.element(id).waitForExistence(timeout: 5), "\(id) not in the bar after adding it")
        }
        shot("bar-all-added")
        // Added by hand, the laser does not leave with mirroring.
        XCTAssertEqual(command("mirror on"), "mirror=on")
        XCTAssertEqual(command("mirror off"), "mirror=off")
        XCTAssertTrue(app.element("tool.laser").exists, "a hand-added laser left with mirroring")

        openCustomization()
        XCTAssertTrue(reveal(app.element("toolbarCustomization.tool.laser"), down: true))
        remove("toolbarCustomization.tool.element")
        remove("toolbarCustomization.tool.laser")
        XCTAssertTrue(reveal(app.element("toolbarCustomization.writingTools"), down: false))
        app.element("toolbarCustomization.writingTools").tap()
        XCTAssertTrue(app.element("writingTools.drawShape").waitForExistence(timeout: 5))
        remove("writingTools.drawShape")
        XCTAssertTrue(app.element("writingTools.add.drawShape").waitForExistence(timeout: 5))
        closeCustomization()
        for id in ["tool.element", "tool.laser", "tool.drawShape"] {
            XCTAssertTrue(app.element(id).waitForNonExistence(timeout: 5), "\(id) still in the bar after removing it")
        }
    }

    // MARK: Helpers

    private func openCustomization() {
        app.element("tool.accessories").tap()
        let row = app.element("accessories.Toolbar Customization")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "no Toolbar Customization in Accessories")
        row.tap()
        XCTAssertTrue(app.element("toolbarCustomization.tool.writing").waitForExistence(timeout: 8), "no customize sheet")
        settle(0.6)
    }

    private func closeCustomization() {
        let done = app.element("settings.done")
        if done.exists { done.tap() } else { app.element("toolbarCustomization.tool.writing").swipeDown(velocity: .fast) }
        XCTAssertTrue(app.element("toolbarCustomization.tool.writing").waitForNonExistence(timeout: 8), "the sheet stayed")
        settle(0.8)
    }

    /// Drags the sheet's list (its centre is the window's) until `e` lies well inside the window.
    private func reveal(_ e: XCUIElement, down: Bool) -> Bool {
        let window = app.windows.firstMatch
        func shown() -> Bool {
            guard e.exists else { return false }
            let f = e.frame, w = window.frame
            return !f.isEmpty && f.minY > w.minY + 120 && f.maxY < w.maxY - 120
        }
        for _ in 0..<6 where !shown() {
            let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: down ? 0.7 : 0.4))
            let end = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: down ? 0.4 : 0.7))
            start.press(forDuration: 0.05, thenDragTo: end)
            settle(0.6)
        }
        return shown()
    }

    /// The row's red remove control is 27 pt in (TemplatesSettingsUITests.testRecordAccessoryRemovable).
    private func remove(_ id: String) {
        let row = app.element(id)
        XCTAssertTrue(row.waitForExistence(timeout: 5), "no row \(id)")
        row.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 27, dy: 0)).tap()
        let delete = app.buttons["Delete"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 5), "no Delete for \(id)")
        delete.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 5), "\(id) not removed")
    }

    private func frames() -> [String: CGRect] {
        var out: [String: CGRect] = [:]
        for id in Self.rowTools + Self.rowOthers {
            let e = app.element(id)
            if e.exists { out[id] = e.frame }
        }
        return out
    }

    private func assertUnmoved(_ a: [String: CGRect], _ b: [String: CGRect], _ when: String) {
        XCTAssertEqual(Set(a.keys), Set(b.keys), "\(when): controls appeared or went")
        for (id, f) in a {
            guard let g = b[id] else { continue }
            XCTAssertEqual(f.minX, g.minX, accuracy: 1, "\(id) moved when the \(when)")
            XCTAssertEqual(f.width, g.width, accuracy: 1, "\(id) changed width when the \(when)")
        }
    }

    /// `lasermotion`: the tool row's laser changes, slid (`animated`) or not (`immediate`); for the last slide,
    /// where Record or Accessories started (`from`, pt from its place) and its offset (`mid`) and the laser's
    /// opacity (`alpha`) part way, from the presentation layers.
    private func motion() -> [String: Double] {
        var out: [String: Double] = [:]
        for pair in command("lasermotion").split(separator: " ") {
            let kv = pair.split(separator: "=")
            if kv.count == 2, let v = Double(kv[1]) { out[String(kv[0])] = v }
        }
        return out
    }

    private func assertSlid(_ m: [String: Double], count: Double, from: Double, _ when: String) {
        XCTAssertEqual(m["animated"], count, "\(when): the change did not slide: \(m)")
        XCTAssertEqual(m["from"] ?? .nan, from, accuracy: 1, "\(when): Record did not start at its old place: \(m)")
        let mid = m["mid"] ?? .nan, alpha = m["alpha"] ?? .nan
        XCTAssertTrue(abs(mid) > 0.5 && abs(mid) < abs(from) - 0.5 && mid * from > 0,
                      "\(when): part way, Record was not between its places: \(m)")
        XCTAssertTrue(alpha > 0.02 && alpha < 0.98, "\(when): part way, the laser was not part faded: \(m)")
    }

    private func status() -> String { (app.element("debug.status").value as? String) ?? "" }

    private func command(_ text: String) -> String {
        let field = app.element("debug.cmd")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let answer = app.element("debug.answer")
        let before = (answer.value as? String) ?? ""
        field.tap()
        field.typeText(text + "\n")
        let end = Date().addingTimeInterval(5)
        while ((answer.value as? String) ?? "") == before, Date() < end { settle(0.1) }
        settle(0.4)
        return (answer.value as? String) ?? ""
    }

    private func settle(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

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
}
