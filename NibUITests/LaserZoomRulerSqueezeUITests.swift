import XCTest

/// Laser pointer, zoom window, Time Keeper, ruler, squeeze palette and the Accessories popover,
/// exercised with real gestures on the sample library's Biology notebook (dark, landscape,
/// fingers draw). Screenshots go to `$NIB_SHOT_DIR` when set (`TEST_RUNNER_NIB_SHOT_DIR=<folder>`).
@MainActor
final class LaserZoomRulerSqueezeUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "w15b-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                               "-NibAppearance", "dark", "-NibOpenNotebook", "Biology", "-NibTestHooks",
                               "-NibAnyInput", "-editorPreferences", NibToolbarPrefs.full, "-NibCoaches", "off",
                               "-ruler.angle", "0"]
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

    private var strokes: Int { Int(value("strokes")) ?? -1 }

    private func shot(_ name: String, settle seconds: TimeInterval = 0.6) {
        if seconds > 0 { settle(seconds) }
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"].map({ URL(filePath: $0, directoryHint: .isDirectory) })
        else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appending(path: "\(name).png"))
    }

    private func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
    }

    /// A long wavy finger drag from `a` through `points`, slow enough to look like a hand.
    private func drag(_ from: CGPoint, _ to: CGPoint, hold: TimeInterval = 0) {
        point(from.x, from.y).press(forDuration: 0.05, thenDragTo: point(to.x, to.y), withVelocity: 400,
                                    thenHoldForDuration: hold)
    }

    private var laserState: String { (app.element("editor.laser").value as? String) ?? "" }

    // MARK: 1. Laser

    func testLaserNeverInksAndEnds() {
        let before = strokes
        let laser = app.element("tool.laser")
        laser.tap()
        XCTAssertTrue(laser.waitForValue("1", timeout: 5))
        // The reported path: pick Dot in the laser's own popover, then point.
        laser.tap()
        XCTAssertTrue(app.element("laser.dot").waitForExistence(timeout: 5))
        app.element("laser.dot").tap()
        settle(0.5)
        if app.element("laser.dot").exists { point(60, 700).tap() }
        XCTAssertEqual(laser.value as? String, "1", "the laser should still be on")
        drag(CGPoint(x: 400, y: 380), CGPoint(x: 780, y: 520))
        // The dot is gone the moment the finger lifts.
        XCTAssertEqual(laserState, "none", "the dot lingers after lift")
        settle(0.5)
        XCTAssertEqual(strokes, before, "the laser dot left real ink")
        shot("w15b-laser-dot-after")

        // Line: kept whole while drawing (a 3 s drag), held, then gone in under a second.
        laser.tap()
        XCTAssertTrue(app.element("laser.line").waitForExistence(timeout: 5))
        app.element("laser.line").tap()
        settle(0.5)
        if app.element("laser.line").exists { point(60, 700).tap() }
        drag(CGPoint(x: 300, y: 300), CGPoint(x: 900, y: 600), hold: 0.3)
        let after = laserState
        XCTAssertTrue(after.hasPrefix("fading"), "the line should hold then fade after lift: \(after)")
        shot("w15b-laser-line-held", settle: 0.05)
        settle(1.2)
        XCTAssertEqual(laserState, "none", "the trail is still up a second after lift")
        XCTAssertEqual(strokes, before, "the laser line turned into ink")
        shot("w15b-laser-line-gone", settle: 0)

        // Picking a tool on the squeeze palette while the laser is on ends the laser; ink works again.
        app.element("debug.squeeze").tap()
        XCTAssertTrue(app.element("squeeze.palette").waitForExistence(timeout: 3))
        app.element("squeeze.pen").tap()
        XCTAssertTrue(laser.waitForValue("0", timeout: 3), "a palette tool should take over from the laser")
        app.element("debug.squeeze").tap()
        XCTAssertTrue(app.element("squeeze.palette").waitForNonExistence(timeout: 2))
        drag(CGPoint(x: 400, y: 450), CGPoint(x: 700, y: 480))
        settle(0.8)
        XCTAssertEqual(strokes, before + 1, "the pen should ink again after the laser")
    }

    // MARK: 2. Zoom window

    func testZoomWindowShowsThePageAndWritesOnIt() {
        app.element("tool.accessories").tap()
        let row = app.buttons["Zoom Window"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        let pane = app.element("zoomWindow.pane")
        XCTAssertTrue(pane.waitForExistence(timeout: 5), "no zoom pane")
        let box = app.element("zoomWindow.box")
        XCTAssertTrue(box.waitForExistence(timeout: 3))
        let page = app.element("canvas.0").exists && app.element("canvas.0").frame.intersects(box.frame)
            ? app.element("canvas.0") : app.element("canvas.1")
        // The box: about 36 % of the page's width, never a sliver of a line.
        let share = box.frame.width / page.frame.width
        XCTAssertTrue(share > 0.2 && share < 0.4, "box is \(share) of the page width")
        shot("w15b-zoom-open")

        // Write a long line of loops in the pane: one stroke lands on the page under the box.
        let before = strokes
        let area = app.element("zoomWindow.canvas")
        XCTAssertTrue(area.exists)
        let p = pane.frame
        drag(CGPoint(x: p.minX + 80, y: p.midY + 10), CGPoint(x: p.minX + 700, y: p.midY - 10))
        settle(1)
        XCTAssertEqual(strokes, before + 1, "the pane's stroke did not land on the page")
        shot("w15b-zoom-written")

        // Move the box with a long finger drag; it follows the finger.
        let start = box.frame
        drag(CGPoint(x: start.midX, y: start.midY), CGPoint(x: start.midX + 120, y: start.midY + 90))
        settle(0.5)
        let moved = box.frame
        XCTAssertGreaterThan(moved.midX - start.midX, 60, "the box did not follow the drag")
        XCTAssertGreaterThan(moved.midY - start.midY, 40, "the box did not follow the drag")
        // Resize with the grip: wider box, less magnification.
        let grip = app.element("zoomWindow.resize").frame
        drag(CGPoint(x: grip.midX, y: grip.midY), CGPoint(x: grip.midX + 80, y: grip.midY))
        settle(0.6)
        XCTAssertGreaterThan(box.frame.width, moved.width + 30, "the grip did not resize the box")
        shot("w15b-zoom-moved-resized")
        // The arrows move the box (animated) and the pane keeps showing the page.
        app.element("zoomtool_enter").tap()
        settle(0.5)
        XCTAssertGreaterThan(box.frame.minY, moved.minY, "return did not move the box down")
        shot("w15b-zoom-new-line")
        app.element("zoomtool_close").tap()
    }

    // MARK: 3 and 4. Time Keeper and ruler

    func testRulerTurnsWithDialAndSnapsInk() {
        app.element("tool.accessories").tap()
        app.buttons["Ruler"].firstMatch.tap()
        let ruler = app.element("ruler")
        XCTAssertTrue(ruler.waitForExistence(timeout: 5), "no ruler")
        shot("w15b-ruler-flat")
        // Two fingers turn it; the dial shows the angle live and stays a moment after the lift.
        let stack = app.element("editor.pageStack").frame
        let mid = CGPoint(x: stack.midX, y: stack.midY)
        ruler.rotate(-0.35, withVelocity: -1)
        // The dial stays a moment after the fingers lift: catch it at once.
        shot("w15b-ruler-turned-dial", settle: 0)
        let dial = app.element("ruler.angle")
        XCTAssertTrue(dial.exists, "no angle dial after turning")
        let angleText = (ruler.value as? String) ?? ""
        XCTAssertNotEqual(angleText, "0 degrees", "the ruler did not turn")
        // A finger stroke starting just past the turned bottom edge becomes a straight line on it.
        let deg = Double(angleText.split(separator: " ").first ?? "0") ?? 0
        let a = deg * .pi / 180
        let dir = CGVector(dx: cos(a), dy: -sin(a)), normal = CGVector(dx: sin(a), dy: cos(a))
        let off: CGFloat = 64 + 14
        let s0 = CGPoint(x: mid.x - 220 * dir.dx + off * normal.dx, y: mid.y - 220 * dir.dy + off * normal.dy)
        let s1 = CGPoint(x: mid.x + 120 * dir.dx + (off - 8) * normal.dx, y: mid.y + 120 * dir.dy + (off - 8) * normal.dy)
        let before = strokes
        app.typeKey("p", modifierFlags: [])
        drag(s0, s1)
        settle(0.8)
        XCTAssertEqual(strokes, before + 1, "the ruler line was not added")
        shot("w15b-ruler-line")
        app.typeKey("r", modifierFlags: [])
        settle(0.2)
        XCTAssertFalse(ruler.exists && ruler.isHittable, "R did not hide the ruler")

        app.typeKey("k", modifierFlags: [])
        let tk = app.element("timeKeeper")
        XCTAssertTrue(tk.waitForExistence(timeout: 5))
        shot("w15b-time-keeper")
    }

    // MARK: 5. Squeeze palette

    /// `azimuth`: the Pencil barrel's direction in degrees, as a real squeeze's hover pose gives it.
    private func squeeze(at p: CGPoint, azimuth: Double? = nil) {
        let field = app.element("debug.squeezeAt")
        field.tap()
        field.typeText(String(format: "%.1f,%.1f", p.x, p.y) + (azimuth.map { String(format: ",%.1f", $0) } ?? "") + "\n")
        app.element("debug.squeeze").tap()
    }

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

    /// Squeeze rework: the Pencil hovering over width, colour or shortcuts opens their flyout beside
    /// the item; hovering a tool closes it; the band never moves for it; a tap opens it too (no hover).
    func testSqueezeFlyoutsOpenOnHover() {
        let palette = app.element("squeeze.palette")
        squeeze(at: CGPoint(x: 700, y: 430))
        XCTAssertTrue(palette.waitForExistence(timeout: 3))
        let ids = ["squeeze.undo", "squeeze.redo", "squeeze.quick", "squeeze.pen", "squeeze.sizes", "squeeze.colors"]
        let before = ids.map { app.element($0).frame }
        func hover(_ id: String) {
            let field = app.element("debug.squeezeAt")
            field.tap()
            field.typeText("hover,\(id)\n")
        }
        // A real Pencil's hover: a stream of events over the item, no forced timer (a forced timer never opened on the iPad).
        hover("stream:squeeze.colors")
        // The stream lasts 2.5 s: the old dwell, restarted by every event, would open only after it ends.
        XCTAssertTrue(app.element("squeeze.color.0").waitForExistence(timeout: 1.5), "a hover stream over the colour item opened nothing")
        settle(2.6)
        hover("none")
        app.element("squeeze.colors").tap()
        XCTAssertTrue(app.element("squeeze.color.0").waitForNonExistence(timeout: 2))
        hover("squeeze.colors")
        XCTAssertTrue(app.element("squeeze.color.0").waitForExistence(timeout: 2), "hovering the colour item opened nothing")
        XCTAssertFalse(app.element("squeeze.width.0").exists)
        let colour = app.element("squeeze.colors").frame, first = app.element("squeeze.color.0").frame
        XCTAssertLessThan(hypot(colour.midX - first.midX, colour.midY - first.midY), 150, "the colour flyout is far from its item")
        XCTAssertEqual(ids.map { app.element($0).frame }, before, "the band moved when the flyout opened")
        hover("squeeze.sizes")
        XCTAssertTrue(app.element("squeeze.width.2").waitForExistence(timeout: 2), "hovering the width item opened nothing")
        XCTAssertTrue(app.element("squeeze.color.0").waitForNonExistence(timeout: 2), "two flyouts at once")
        hover("squeeze.quick")
        XCTAssertTrue(app.element("squeeze.addPage").waitForExistence(timeout: 2), "hovering shortcuts opened nothing")
        hover("squeeze.pen")
        XCTAssertTrue(app.element("squeeze.addPage").waitForNonExistence(timeout: 2), "hovering a tool left the flyout up")
        XCTAssertEqual(ids.map { app.element($0).frame }, before, "the band moved")
        // A tap opens a flyout without hover, a pick applies it.
        app.element("squeeze.colors").tap()
        XCTAssertTrue(app.element("squeeze.color.1").waitForExistence(timeout: 2))
        app.element("squeeze.color.1").tap()
        XCTAssertTrue(palette.exists, "picking a colour closed the palette")
        app.element("debug.squeeze").tap()
        XCTAssertTrue(palette.waitForNonExistence(timeout: 2))
    }

    /// Hover must not stick on the squeeze palette; moving off cancels it, as for the colours: an item's disc shows only while the Pencil hovers over it. Width and shortcuts kept a grey disc
    /// while their flyout stayed open after the hover left; the colour item and flyout items already cleared.
    func testSqueezeHoverDiscClearsWhenHoverLeaves() {
        squeeze(at: CGPoint(x: 700, y: 430))
        XCTAssertTrue(app.element("squeeze.palette").waitForExistence(timeout: 3))
        squeezeHover("none")
        // Mean channel difference of the middle of an item's box (the disc, past its glyph) against `base`.
        func middle(_ id: String) -> [UInt8] {
            settle(0.5)
            let image = app.element(id).screenshot().image
            guard let cg = image.cgImage else { return [] }
            let w = cg.width / 2, h = cg.height / 2
            let crop = cg.cropping(to: CGRect(x: cg.width / 4, y: cg.height / 4, width: w, height: h))!
            var data = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            ctx?.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: h))
            return data
        }
        func diff(_ a: [UInt8], _ b: [UInt8]) -> Double {
            guard a.count == b.count, !a.isEmpty else { return 255 }
            var sum = 0
            for i in 0..<a.count where i % 4 != 3 { sum += abs(Int(a[i]) - Int(b[i])) }
            return Double(sum) / Double(a.count / 4 * 3)
        }
        for (item, items) in [("squeeze.sizes", ["squeeze.width.0", "squeeze.width.1", "squeeze.width.2"]),
                              ("squeeze.quick", ["squeeze.addPage"]),
                              ("squeeze.colors", ["squeeze.color.0", "squeeze.color.1"])] {
            let base = middle(item)
            squeezeHover(item)
            XCTAssertTrue(app.element(items[0]).waitForExistence(timeout: 2), "hovering \(item) opened nothing")
            // An item that is not the current one (the current width sits on the violet disc, not a hover disc).
            let flyoutItem = items.first { (app.element($0).value as? String) != "1" } ?? items[0]
            let hovered = middle(item)
            squeezeHover("none")
            let left = middle(item)
            XCTAssertTrue(app.element(flyoutItem).exists, "hover leaving closed the \(item) flyout")
            XCTAssertGreaterThan(diff(hovered, base), 3, "\(item) showed no disc while hovered")
            XCTAssertLessThan(diff(left, base), 1.5, "\(item) kept its disc after the hover left (\(diff(left, base)))")
            // A flyout item clears too (it did before).
            let itemBase = middle(flyoutItem)
            squeezeHover(flyoutItem)
            // A colour swatch covers the middle of its own disc, so only the clearing is measured there.
            let itemHovered = middle(flyoutItem)
            if item != "squeeze.colors" {
                XCTAssertGreaterThan(diff(itemHovered, itemBase), 3, "\(flyoutItem) showed no disc while hovered")
            }
            squeezeHover("none")
            XCTAssertLessThan(diff(middle(flyoutItem), itemBase), 1.5, "\(flyoutItem) kept its disc after the hover left")
            shot("squeeze-hover-left-\(item)", settle: 0)
            squeezeHover("squeeze.pen") // closes the flyout (a tool under the Pencil), then lifts
            XCTAssertTrue(app.element(flyoutItem).waitForNonExistence(timeout: 2))
            squeezeHover("none")
        }
    }

    func testSqueezePaletteArcFollowsThePencil() {
        let palette = app.element("squeeze.palette")
        let window = app.windows.firstMatch.frame
        // Right side: the arc bows to the right; Undo at its lower end.
        for (name, p, facing) in [("right", CGPoint(x: 1000, y: 470), 0.0), ("left", CGPoint(x: 220, y: 470), 180.0),
                                  ("top", CGPoint(x: 600, y: 200), -90.0)] {
            squeeze(at: p)
            XCTAssertTrue(palette.waitForExistence(timeout: 3), "no palette at \(name)")
            let n = paletteNumbers()
            let f = n["facing"]?.first ?? 999
            var d = abs(f - facing).truncatingRemainder(dividingBy: 360)
            if d > 180 { d = 360 - d }
            // Top: 70 pt under the tool bars the arc does not fit facing up, so it turns away (up to 90 degrees)
            // before it moves off the tip.
            XCTAssertLessThan(d, name == "top" ? 95 : 40, "\(name): facing \(f)")
            if let u = n["undo"], let c = n["color"], name != "top" {
                XCTAssertGreaterThan(u[1], c[1], "\(name): Undo is not at the lower end")
            }
            // Undo is the upper one of the pair (Redo at the very end); level ends: Undo nearer the middle.
            if let u = n["undo"], let r = n["redo"], let c = n["color"] {
                // Undo is nearer the arc's middle (and the colour end) than Redo in every placement; when the ends
                // are not level (the top squeeze turns the arc to face sideways) it is also the upper one.
                XCTAssertLessThan(hypot(u[0] - c[0], u[1] - c[1]), hypot(r[0] - c[0], r[1] - c[1]),
                                  "\(name): Redo sits nearer the arc's middle than Undo")
                if abs(u[1] - r[1]) > 4 { XCTAssertLessThan(u[1], r[1], "\(name): Undo is not above Redo") }
            }
            for id in ["squeeze.undo", "squeeze.redo", "squeeze.quick", "squeeze.sizes", "squeeze.colors"] {
                XCTAssertTrue(window.contains(app.element(id).frame), "\(name): \(id) off screen")
            }
            // The arc turns away from an edge before it leaves the tip.
            if name != "top" { XCTAssertLessThan(n["shift"]?.first ?? 999, 1, "\(name): the ring moved off the Pencil tip") }
            // Closer and a bit bigger: items 102 pt from the tip (112 before),
            // and 36 pt apart along the band (34 before). Then a bit bigger again: all of
            // it 1.15 times that, items 117.3 pt from the tip and 41.4 pt apart, the band's inner edge 93 pt out.
            if name != "top", let u = n["undo"], let r = n["redo"], let t = n["tip"], t.count == 2 {
                XCTAssertEqual(hypot(u[0] - t[0], u[1] - t[1]), 117.3, accuracy: 1.5, "\(name): Undo is not 117.3 pt from the tip")
                XCTAssertEqual(hypot(u[0] - r[0], u[1] - r[1]), 41.4, accuracy: 1.5, "\(name): items are not 41.4 pt apart")
                let undo = app.element("squeeze.undo").frame
                XCTAssertGreaterThanOrEqual(undo.width, 40.9, "\(name): the items did not grow (\(undo.size))")
            }
            shot("w15b-squeeze-\(name)", settle: 0.3)
            app.element("debug.squeeze").tap()
            XCTAssertTrue(palette.waitForNonExistence(timeout: 2), "\(name): the squeeze did not close it")
        }

        // A real squeeze: the arc faces away from the barrel (barrel at 50.5 degrees,
        // arc facing 230.5), its ring centred on the tip.
        squeeze(at: CGPoint(x: 676.2, y: 431.2), azimuth: 50.5)
        XCTAssertTrue(palette.waitForExistence(timeout: 3), "no palette for the azimuth squeeze")
        let f = paletteNumbers()["facing"]?.first ?? 999
        XCTAssertLessThan(abs(f - 230.5), 2, "azimuth squeeze: facing \(f)")
        shot("w15b-squeeze-azimuth", settle: 0.3)
        app.element("debug.squeeze").tap()
        XCTAssertTrue(palette.waitForNonExistence(timeout: 2))

        // Live tool switch, then the outer arcs.
        squeeze(at: CGPoint(x: 700, y: 430))
        XCTAssertTrue(palette.waitForExistence(timeout: 3))
        app.element("squeeze.highlighter").tap()
        XCTAssertEqual(value("tool"), "highlighter")
        XCTAssertTrue(palette.exists)
        app.element("squeeze.sizes").tap()
        XCTAssertTrue(app.element("squeeze.width.2").waitForExistence(timeout: 2), "no sizes arc")
        shot("w15b-squeeze-sizes", settle: 0.3)
        app.element("squeeze.width.2").tap()
        XCTAssertFalse(app.element("squeeze.width.2").exists, "the sizes arc stayed up")
        app.element("squeeze.colors").tap()
        XCTAssertTrue(app.element("squeeze.color.0").waitForExistence(timeout: 2), "no colours arc")
        shot("w15b-squeeze-colors", settle: 0.3)
        app.element("squeeze.color.1").tap()
        app.element("squeeze.quick").tap()
        XCTAssertTrue(app.element("squeeze.addPage").waitForExistence(timeout: 2), "no shortcuts flyout")
        for id in ["squeeze.clearPage", "squeeze.bookmark", "squeeze.laser", "squeeze.ruler"] {
            XCTAssertTrue(app.element(id).exists, "no \(id) in the shortcuts flyout")
        }
        shot("w15b-squeeze-quick", settle: 0.3)
        app.element("squeeze.quick").tap()
        XCTAssertTrue(palette.exists, "the palette closed")

        // The tools scroll along the arc: drag across the tool window to reach the eraser.
        if !app.element("squeeze.eraser").isHittable {
            let a = app.element("squeeze.pencil").frame, b = app.element("squeeze.highlighter").frame
            drag(CGPoint(x: a.midX, y: a.midY), CGPoint(x: b.midX - (a.midX - b.midX) * 2, y: b.midY - (a.midY - b.midY) * 2))
            settle(0.5)
        }
        shot("w15b-squeeze-scrolled", settle: 0.2)
        if app.element("squeeze.eraser").isHittable {
            app.element("squeeze.eraser").tap()
            XCTAssertEqual(value("tool"), "eraser")
        }

        // The next stroke closes it and draws.
        app.element("debug.squeeze").tap()
        XCTAssertTrue(palette.waitForNonExistence(timeout: 2))
        app.typeKey("p", modifierFlags: [])
        squeeze(at: CGPoint(x: 700, y: 430))
        XCTAssertTrue(palette.waitForExistence(timeout: 3))
        if !app.element("squeeze.pen").isHittable {
            let a = app.element("squeeze.highlighter").frame, b = app.element("squeeze.pencil").frame
            drag(CGPoint(x: a.midX, y: a.midY), CGPoint(x: b.midX, y: b.midY))
            settle(0.5)
        }
        app.element("squeeze.pen").tap()
        XCTAssertEqual(value("tool"), "pen")
        let before = strokes
        // On the page (it runs from about x 360 to 850), below the arc.
        drag(CGPoint(x: 420, y: 700), CGPoint(x: 720, y: 720))
        XCTAssertTrue(palette.waitForNonExistence(timeout: 2), "the next stroke did not close the palette")
        settle(0.8)
        XCTAssertEqual(strokes, before + 1, "the closing stroke should draw")
    }

    /// The shortcuts flyout's Clear Page clears the page on two taps only (never on hover, one tap
    /// only arms it), closes the palette, and one Undo brings every stroke back. The flyout's toggles (ruler, bookmark) work from it too.
    func testSqueezeShortcutsClearPageIsOneUndo() {
        let palette = app.element("squeeze.palette")
        drag(CGPoint(x: 420, y: 700), CGPoint(x: 720, y: 720))
        settle(0.8)
        let before = strokes
        XCTAssertGreaterThan(before, 0, "nothing on the page to clear")
        func hover(_ id: String) {
            let field = app.element("debug.squeezeAt")
            field.tap()
            field.typeText("hover,\(id)\n")
        }
        squeeze(at: CGPoint(x: 700, y: 430))
        XCTAssertTrue(palette.waitForExistence(timeout: 3))
        hover("squeeze.quick")
        XCTAssertTrue(app.element("squeeze.clearPage").waitForExistence(timeout: 2), "hovering shortcuts opened nothing")
        let order = ["squeeze.clearPage", "squeeze.bookmark", "squeeze.addPage", "squeeze.laser", "squeeze.ruler"]
        for id in order { XCTAssertTrue(app.element(id).exists, "no \(id)") }
        let window = app.windows.firstMatch.frame
        for id in order { XCTAssertTrue(window.contains(app.element(id).frame), "\(id) off screen") }
        // A Pencil resting on Clear Page does nothing.
        hover("squeeze.clearPage")
        settle(0.6)
        XCTAssertEqual(strokes, before, "hovering Clear Page cleared the page")
        XCTAssertTrue(palette.exists)
        shot("squeeze-shortcuts-hover-clear", settle: 0.2)
        // One tap only arms it (one tap at the Pencil tip was too easy); it disarms on its own.
        let clear = app.element("squeeze.clearPage")
        clear.tap()
        settle(0.4)
        XCTAssertEqual(clear.value as? String, "armed", "the first tap did not arm Clear Page")
        XCTAssertEqual(strokes, before, "one tap cleared the page")
        XCTAssertTrue(palette.exists)
        shot("squeeze-shortcuts-clear-armed", settle: 0.1)
        settle(3)
        XCTAssertEqual(clear.value as? String, "0", "Clear Page stayed armed")
        clear.tap()
        clear.tap()
        XCTAssertTrue(palette.waitForNonExistence(timeout: 2), "Clear Page left the palette up")
        settle(0.8)
        // `strokes` counts the whole notebook; the page on screen held at least the stroke drawn above.
        XCTAssertLessThan(strokes, before, "Clear Page left the page as it was")
        squeeze(at: CGPoint(x: 700, y: 430))
        XCTAssertTrue(palette.waitForExistence(timeout: 3))
        app.element("squeeze.undo").tap()
        settle(0.8)
        XCTAssertEqual(strokes, before, "one Undo did not bring the page back")
        XCTAssertTrue(palette.exists, "Undo closed the palette")

        // Ruler: a toggle, shown as on in the flyout the next time.
        app.element("squeeze.quick").tap()
        XCTAssertTrue(app.element("squeeze.ruler").waitForExistence(timeout: 2))
        XCTAssertEqual(app.element("squeeze.ruler").value as? String, "0")
        app.element("squeeze.ruler").tap()
        XCTAssertTrue(palette.waitForNonExistence(timeout: 2))
        squeeze(at: CGPoint(x: 700, y: 430))
        XCTAssertTrue(palette.waitForExistence(timeout: 3))
        app.element("squeeze.quick").tap()
        XCTAssertTrue(app.element("squeeze.ruler").waitForExistence(timeout: 2))
        XCTAssertEqual(app.element("squeeze.ruler").value as? String, "1", "the ruler is not shown as on")
        // Bookmark: flips the page's bookmark, and the flyout shows the new state.
        let wasBookmarked = app.element("squeeze.bookmark").value as? String
        app.element("squeeze.bookmark").tap()
        XCTAssertTrue(palette.waitForNonExistence(timeout: 2))
        squeeze(at: CGPoint(x: 700, y: 430))
        XCTAssertTrue(palette.waitForExistence(timeout: 3))
        app.element("squeeze.quick").tap()
        XCTAssertTrue(app.element("squeeze.bookmark").waitForExistence(timeout: 2))
        XCTAssertEqual(app.element("squeeze.bookmark").value as? String, wasBookmarked == "1" ? "0" : "1",
                       "the bookmark did not flip (was \(wasBookmarked ?? "-"))")
        shot("squeeze-shortcuts-on", settle: 0.3)
        app.element("debug.squeeze").tap()
        XCTAssertTrue(palette.waitForNonExistence(timeout: 2))
    }

    private func squeezeHover(_ id: String) {
        let field = app.element("debug.squeezeAt")
        field.tap()
        field.typeText("hover,\(id)\n")
    }

    /// Scrolling the tools sometimes failed: the tool row scrolls with no
    /// flyout, with each flyout open (by tap or hover) and with a hover wait running, from the outer part of the
    /// first tool too (the old start check ran where the pan recognised, a third of a slot on, outside the row).
    func testSqueezeToolRowScrollsInEveryState() {
        let palette = app.element("squeeze.palette")
        squeeze(at: CGPoint(x: 700, y: 430))
        XCTAssertTrue(palette.waitForExistence(timeout: 3))
        squeezeHover("slowtimers")
        func scrollThere(_ state: String, keeps flyoutItem: String?) {
            XCTAssertTrue(app.element("squeeze.lasso").exists, "\(state): the row did not start at the lasso")
            XCTAssertFalse(app.element("squeeze.eraser").exists, "\(state): the eraser already in the row")
            let a = app.element("squeeze.lasso").frame, b = app.element("squeeze.pen").frame
            let d = CGVector(dx: a.midX - b.midX, dy: a.midY - b.midY)
            // Down on the outer third of the first tool, then on past the shortcuts item (a straight drag leaves the
            // arc, so 6 item widths of line turned the row by a little over 3 slots; 10 since the 10 pt scroll slop,
            // which the row does not follow).
            drag(CGPoint(x: a.midX + d.dx * 0.3, y: a.midY + d.dy * 0.3), CGPoint(x: a.midX + d.dx * 10, y: a.midY + d.dy * 10))
            settle(0.7)
            XCTAssertTrue(app.element("squeeze.eraser").exists && app.element("squeeze.eraser").isHittable,
                          "\(state): the tool row did not scroll to the eraser; palette saw \(palette.label)")
            XCTAssertFalse(app.element("squeeze.lasso").exists, "\(state): the lasso is still in the row")
            if let flyoutItem { XCTAssertTrue(app.element(flyoutItem).exists, "\(state): the scroll closed the flyout") }
            XCTAssertTrue(palette.exists, "\(state): the scroll closed the palette")
            XCTAssertEqual(value("tool"), "pen", "\(state): the drag picked a tool")
            // And back, from the middle of the row the other way.
            let t = app.element("squeeze.tape").frame, e = app.element("squeeze.eraser").frame, s = app.element("squeeze.drawShape").frame
            let u = CGVector(dx: e.midX - s.midX, dy: e.midY - s.midY)
            drag(CGPoint(x: t.midX, y: t.midY), CGPoint(x: t.midX + u.dx * 10, y: t.midY + u.dy * 10))
            settle(0.7)
            XCTAssertTrue(app.element("squeeze.lasso").exists && app.element("squeeze.lasso").isHittable,
                          "\(state): the tool row did not scroll back; palette saw \(palette.label)")
            if let flyoutItem { XCTAssertTrue(app.element(flyoutItem).exists, "\(state): the scroll back closed the flyout") }
        }
        scrollThere("no flyout", keeps: nil)
        app.element("squeeze.sizes").tap()
        XCTAssertTrue(app.element("squeeze.width.0").waitForExistence(timeout: 2))
        scrollThere("width flyout", keeps: "squeeze.width.0")
        squeezeHover("squeeze.colors")
        XCTAssertTrue(app.element("squeeze.color.0").waitForExistence(timeout: 2))
        scrollThere("colour flyout by hover", keeps: "squeeze.color.0")
        app.element("squeeze.quick").tap()
        XCTAssertTrue(app.element("squeeze.addPage").waitForExistence(timeout: 2))
        scrollThere("shortcuts flyout", keeps: "squeeze.addPage")
        // The Pencil rests on a tool with the flyout up (its 3 s close wait runs): a touch ends the wait.
        squeezeHover("pending:squeeze.pen")
        scrollThere("close wait running", keeps: "squeeze.addPage")
        settle(3.2)
        XCTAssertTrue(app.element("squeeze.addPage").exists, "the close wait outlived the touch")
        shot("squeeze-scroll-states", settle: 0.1)
        app.element("debug.squeeze").tap()
        XCTAssertTrue(palette.waitForNonExistence(timeout: 2))
    }

    /// Actions on the palette: taps on the palette with hover around them. A tap on an
    /// item whose flyout hover opened keeps it; a tap during a pending hover wait is not undone when the wait ends;
    /// each shortcut works on a tap (Add Page adds, the laser toggles).
    func testSqueezeTapsWithHover() {
        let palette = app.element("squeeze.palette")
        squeeze(at: CGPoint(x: 700, y: 430))
        XCTAssertTrue(palette.waitForExistence(timeout: 3))
        // Hover opens shortcuts, then a tap on the item: it stays open (it closed again before).
        squeezeHover("squeeze.quick")
        XCTAssertTrue(app.element("squeeze.addPage").waitForExistence(timeout: 2))
        app.element("squeeze.quick").tap()
        settle(0.5)
        XCTAssertTrue(app.element("squeeze.addPage").exists, "a tap after hover closed the shortcuts flyout")
        app.element("squeeze.quick").tap()
        XCTAssertTrue(app.element("squeeze.addPage").waitForNonExistence(timeout: 2), "the second tap did not close it")
        // A tap on colour while the hover wait over width runs: colour stays, width never opens.
        squeezeHover("slowtimers")
        squeezeHover("pending:squeeze.sizes")
        app.element("squeeze.colors").tap()
        XCTAssertTrue(app.element("squeeze.color.0").waitForExistence(timeout: 2))
        settle(3.3)
        XCTAssertTrue(app.element("squeeze.color.0").exists, "the hover wait closed the flyout the tap opened")
        XCTAssertFalse(app.element("squeeze.width.0").exists, "the hover wait ran on after the tap")
        // A colour picked while a close wait runs (the Pencil rested on a tool): the pick applies.
        squeezeHover("pending:squeeze.pen")
        app.element("squeeze.color.1").tap()
        XCTAssertTrue(app.element("squeeze.color.1").waitForNonExistence(timeout: 2))
        XCTAssertTrue(palette.exists)
        // Add Page adds a page and closes the palette.
        let pages = Int(value("pages")) ?? -1
        app.element("squeeze.quick").tap()
        XCTAssertTrue(app.element("squeeze.addPage").waitForExistence(timeout: 2))
        app.element("squeeze.addPage").tap()
        XCTAssertTrue(palette.waitForNonExistence(timeout: 2), "Add Page left the palette up")
        settle(0.8)
        XCTAssertEqual(Int(value("pages")), pages + 1, "Add Page did not add a page")
        // Laser Pointer: on, then off again from the flyout.
        let laser = app.element("tool.laser")
        squeeze(at: CGPoint(x: 700, y: 430))
        XCTAssertTrue(palette.waitForExistence(timeout: 3))
        app.element("squeeze.quick").tap()
        XCTAssertTrue(app.element("squeeze.laser").waitForExistence(timeout: 2))
        app.element("squeeze.laser").tap()
        XCTAssertTrue(laser.waitForValue("1", timeout: 3), "the laser shortcut did not turn the laser on")
        squeeze(at: CGPoint(x: 700, y: 430))
        XCTAssertTrue(palette.waitForExistence(timeout: 3))
        app.element("squeeze.quick").tap()
        XCTAssertTrue(app.element("squeeze.laser").waitForExistence(timeout: 2))
        XCTAssertEqual(app.element("squeeze.laser").value as? String, "1", "the laser is not shown as on")
        app.element("squeeze.laser").tap()
        XCTAssertTrue(laser.waitForValue("0", timeout: 3), "the laser shortcut did not turn the laser off")
    }

    // MARK: 6. Accessories popover attached

    func testAccessoriesHangsFromItsButton() {
        let button = app.element("tool.accessories")
        button.tap()
        let card = app.element("popover.accessories")
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        settle(0.6)
        let bar = app.navigationBars["Accessories"].firstMatch
        let top = bar.exists ? bar.frame.minY : card.frame.minY
        let gap = top - button.frame.maxY
        shot("w15b-accessories-attached", settle: 0)
        // The arrow (about 13 pt) plus the card's top inset above its title bar; under the sub-bar
        // it was about 60 pt.
        XCTAssertLessThan(gap, 30, "the Accessories card floats \(gap) pt under its button")
    }
}
