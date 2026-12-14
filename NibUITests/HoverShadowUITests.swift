import XCTest

/// Nib's hover shadow and Settings > Document Editing > Show Hover Shadow.
/// XCUITest and WDA cannot hover, so the DEBUG command `hover <x> <y> <z>` places the shadow as a hover
/// event does; the switch itself is flipped through the real Settings page, opened from the editor's
/// More panel while the notebook stays open (the switch must work live).
@MainActor
final class HoverShadowUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibTestHooks", "-editorPreferences", NibToolbarPrefs.full, "-editorToolState", "<7b7d>", "-NibNoPalmFilter",
                                "-NibAnyInput",
                                // Every Nib Ink tool, as on a device (the shadow per tool).
                                // The simulator reports Show Hover Tool Preview off.
                                "-NibHoverSystemPreview", "YES",
                                // Every touch move during contact also arrives as a hover sample (contact test).
                                "-NibHoverDuringContact", "YES"]
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 15))
    }

    func testHoverShadowShowsFadesAndSwitchesOffLive() {
        openNewNotebook("Hover Shadow")
        selectBallPen()
        // The reset tool state's pen type is not the ball pen (the only engine tool by default).
        command("ballpen")
        waitForStatus("engine=nib;", "the ball pen is not on Nib's engine")

        // On (the default): the shadow shows, PencilKit's hover is off on the engine page.
        let low = fields(command("hover 0.5 0.4 0.1"))
        XCTAssertEqual(low["hover"], "shown", "\(low)")
        XCTAssertEqual(low["pkhover"], "off", "PencilKit's hover stays on under Nib's shadow: \(low)")
        let high = fields(command("hover 0.5 0.45 0.9"))
        XCTAssertEqual(high["hover"], "shown", "\(high)")
        XCTAssertGreaterThan(Double(low["alpha"] ?? "0") ?? 0, Double(high["alpha"] ?? "1") ?? 1,
                             "the shadow does not fade with height: \(low) \(high)")
        XCTAssertGreaterThan(Double(low["d"] ?? "0") ?? 0, 0)
        attachScreenshot("hover-shadow-on")

        // D13: hovering presents no ink frame. Ten hover moves, then the engine frame count.
        let before = Int(fields(command("hover 0.3 0.3 0.5"))["eframes"] ?? "-1") ?? -1
        for i in 0..<10 { _ = command("hover 0.\(3 + i % 5) 0.3 0.5") }
        let after = Int(fields(command("hover 0.3 0.3 0.5"))["eframes"] ?? "-2") ?? -2
        XCTAssertEqual(before, after, "hovering presented \(after - before) engine frames")
        _ = command("hover end")

        // Off, from Settings inside the open notebook, while a dot shows: the settings notification
        // hides it and switches PencilKit's hover (read with `hover state`, which applies nothing).
        XCTAssertEqual(fields(command("hover 0.5 0.4 0.1"))["hover"], "shown")
        setHoverShadow(false)
        let live = fields(command("hover state"))
        XCTAssertEqual(live["hover"], "hidden", "the dot stayed with the switch off: \(live)")
        XCTAssertEqual(live["pkhover"], "off", "\(live)")
        let off = fields(command("hover 0.5 0.4 0.1"))
        XCTAssertEqual(off["hover"], "hidden", "the shadow shows with the switch off: \(off)")
        XCTAssertEqual(off["pkhover"], "off", "\(off)")
        attachScreenshot("hover-shadow-off")

        // On again, live.
        setHoverShadow(true)
        let on = fields(command("hover 0.5 0.4 0.1"))
        XCTAssertEqual(on["hover"], "shown", "the shadow did not come back: \(on)")
        _ = command("hover end")

        // The eraser shows Nib's ring (never PencilKit's preview with it), and the switch hides it.
        app.element("tool.eraser").tap()
        waitForStatus("tool=eraser;")
        let switched = fields(command("hover state"))
        XCTAssertEqual(switched["pkhover"], "off", "PencilKit's hover stays on under the eraser ring: \(switched)")
        let eraser = fields(command("hover 0.5 0.4 0.1"))
        XCTAssertEqual(eraser["hover"], "shown", "\(eraser)")
        XCTAssertEqual(eraser["shape"], "ring", "\(eraser)")
        XCTAssertEqual(eraser["pkhover"], "off", "\(eraser)")
        setHoverShadow(false)
        let eraserOff = fields(command("hover 0.5 0.4 0.1"))
        XCTAssertEqual(eraserOff["hover"], "hidden", "the ring shows with the switch off: \(eraserOff)")
        XCTAssertEqual(eraserOff["pkhover"], "off", "the switch does not turn PencilKit's hover off: \(eraserOff)")
        setHoverShadow(true)
    }

    /// The shadow takes each tool's own nib, as the engine draws it: a round dot as wide as
    /// the ball pen's, brush's, highlighter's and pencil's line, the fountain's flat nib as an ellipse at its
    /// angle, the highlighter in its half-strength ink, and a grey ring as wide as the eraser. It follows a
    /// tool, size or colour change while it shows, the eraser's size slots and the zoom. Old code drew one
    /// round dot for every pen and nothing for the eraser.
    func testHoverShadowTakesEachToolsNib() {
        openNewNotebook("Hover Per Tool")
        selectBallPen()
        command("ballpen")
        waitForStatus("engine=nib;", "the ball pen is not on Nib's engine")

        func hover(_ name: String, at x: Double = 0.5) -> [String: String] {
            let f = fields(command("hover \(x) 0.4 0.1"))
            XCTAssertEqual(f["hover"], "shown", "\(name): \(f)")
            attachScreenshot("hover-\(name)")
            return f
        }
        func num(_ f: [String: String], _ k: String) -> Double { Double(f[k] ?? "") ?? -1 }
        /// A round nib as wide as the engine's line (5 pt at the least, so a fine pen still shows).
        func assertRound(_ f: [String: String], _ name: String) {
            XCTAssertEqual(f["shape"], "round", "\(name): \(f)")
            XCTAssertEqual(num(f, "major"), num(f, "minor"), accuracy: 0.01, "\(name): \(f)")
            XCTAssertGreaterThan(num(f, "edw"), 0, "\(name) is not on Nib Ink: \(f)")
            XCTAssertEqual(num(f, "major"), max(5, num(f, "edw")), accuracy: 0.05, "\(name) is not the line's width: \(f)")
        }

        let ball = hover("ball")
        assertRound(ball, "ball pen")
        XCTAssertEqual(ball["fill"]?.suffix(2), "FF", "the ball pen's ink is opaque: \(ball)")

        // A tool picked while the shadow shows: the new nib at once, before the next hover sample.
        command("fountainpen")
        let live = fields(command("hover state"))
        XCTAssertEqual(live["hover"], "shown", "\(live)")
        XCTAssertEqual(live["shape"], "ellipse", "the shadow kept the old tool's nib: \(live)")
        let fountain = hover("fountain")
        XCTAssertEqual(fountain["shape"], "ellipse", "\(fountain)")
        // Tip Flatness 33% (the default) is an axis ratio of 0.6; without roll the nib angle is pi/6, so
        // the long axis lies at 120 degrees.
        XCTAssertEqual(num(fountain, "minor") / num(fountain, "major"), 0.6, accuracy: 0.02, "\(fountain)")
        XCTAssertEqual(num(fountain, "angle"), 120, accuracy: 0.5, "\(fountain)")
        XCTAssertEqual(num(fountain, "major"), max(5, num(fountain, "edw")), accuracy: 0.05, "\(fountain)")

        command("brushpen")
        assertRound(hover("brush"), "brush")

        command("highlighter")
        waitForStatus("tool=highlighter;")
        let hl = hover("highlighter")
        assertRound(hl, "highlighter")
        XCTAssertEqual(hl["fill"]?.suffix(2), "80", "the highlighter's shadow is not its half-strength ink: \(hl)")
        XCTAssertGreaterThan(num(hl, "major"), num(ball, "major") * 2, "\(hl) vs \(ball)")

        command("pencil")
        waitForStatus("tool=pencil;")
        assertRound(hover("pencil"), "pencil")

        // Size and colour changes while it shows: the shadow follows at once.
        command("ballpen")
        let before = hover("ball-size-before", at: 0.4)
        command("width 8")
        let wider = fields(command("hover state"))
        XCTAssertGreaterThan(num(wider, "major"), num(before, "major") + 1, "the size change did not reach the shadow: \(before) to \(wider)")
        assertRound(wider, "ball pen after the size change")
        let colour = app.element("options.color.1")
        if colour.waitForExistence(timeout: 3) {
            colour.tap()
            let recoloured = fields(command("hover state"))
            XCTAssertNotEqual(recoloured["fill"], wider["fill"], "the colour change did not reach the shadow: \(wider) to \(recoloured)")
        }

        // The eraser: a ring as wide as what it erases, for each size slot.
        app.element("tool.eraser").tap()
        waitForStatus("tool=eraser;")
        var diameters: [Double] = []
        for i in 0..<3 {
            let slot = app.element("options.eraserSize.\(i)")
            XCTAssertTrue(slot.waitForExistence(timeout: 5), "no eraser size \(i)")
            slot.tap()
            let ring = hover("eraser-\(i)")
            XCTAssertEqual(ring["shape"], "ring", "\(ring)")
            XCTAssertEqual(num(ring, "major"), max(5, num(ring, "erd")), accuracy: 0.05, "the ring is not the eraser's size: \(ring)")
            XCTAssertEqual(ring["pkhover"], "off", "\(ring)")
            diameters.append(num(ring, "major"))
        }
        XCTAssertEqual(Set(diameters.map { Int($0.rounded()) }).count, 3, "the ring does not follow the size slots: \(diameters)")

        // Zoomed in: the ring still matches the eraser, the pen's nib still matches its line.
        let field = app.element("debug.pinch")
        if field.waitForExistence(timeout: 3) {
            field.tap()
            field.typeText("2.500,1.00\n")
            sleep(2)
            let zoomedRing = hover("eraser-zoomed")
            XCTAssertEqual(num(zoomedRing, "major"), max(5, num(zoomedRing, "erd")), accuracy: 0.05, "\(zoomedRing)")
            selectBallPen()
            command("fountainpen")
            let zf = hover("fountain-zoomed")
            XCTAssertEqual(zf["shape"], "ellipse", "\(zf)")
            XCTAssertEqual(num(zf, "major"), max(5, num(zf, "edw")), accuracy: 0.05, "\(zf)")
        }
        _ = command("hover end")
    }

    /// Every tool casts its own silhouette while the Pencil hovers, following azimuth, tilt and height;
    /// the Stroke eraser keeps PencilKit's own (its canvas holds PencilKit's eraser with drawing on, so Nib casts
    /// none there) and its hover preview is a small x. Hovering makes nothing: no stroke, nothing to undo.
    func testToolShadowForEveryTool() {
        openNewNotebook("Tool Shadows")
        selectBallPen()
        command("ballpen")
        waitForStatus("engine=nib;", "the ball pen is not on Nib's engine")
        let before = fields(status)
        func num(_ f: [String: String], _ k: String) -> Double { Double(f[k] ?? "") ?? -1 }
        /// A hover at the right hander's pose (barrel toward the lower right, 50 degrees up, low over the glass).
        @discardableResult
        func shadow(_ name: String, _ silhouette: String, shot: Bool = true) -> [String: String] {
            let f = fields(command("hover 0.45 0.4 0.1 - 0.6 0.9"))
            XCTAssertEqual(f["tshadow"], "shown", "\(name): \(f)")
            XCTAssertEqual(f["tsil"], silhouette, "\(name): \(f)")
            if shot { attachScreenshot("toolshadow-\(name)") }
            return f
        }
        func pick(_ id: String) {
            let b = app.element(id)
            XCTAssertTrue(b.waitForExistence(timeout: 5), "no \(id)")
            b.tap()
        }

        let ball = shadow("ballpen", "ballPen")
        XCTAssertEqual(ball["hover"], "shown", "the ball pen's own hover preview went: \(ball)")
        XCTAssertEqual(ball["shape"], "round", "the ball pen's hover preview changed: \(ball)")
        XCTAssertEqual(num(ball, "tangle"), 0.6 * 180 / .pi, accuracy: 0.5, "the shadow does not follow the azimuth: \(ball)")
        // Tilt: standing up, the shadow is shorter and nearly gone (PencilKit's own fades out past about 75 degrees).
        let upright = fields(command("hover 0.45 0.4 0.1 - 0.6 1.45"))
        XCTAssertLessThan(num(upright, "tlen"), num(ball, "tlen"), "\(upright) vs \(ball)")
        XCTAssertLessThan(num(upright, "topacity"), num(ball, "topacity") * 0.2, "\(upright) vs \(ball)")
        // Crisp at the tip, softer along the barrel.
        XCTAssertGreaterThan(num(ball, "tbarrel"), num(ball, "tblur") * 4, "\(ball)")
        // Height: higher is softer and fainter.
        let high = fields(command("hover 0.45 0.4 0.9 - 0.6 0.9"))
        XCTAssertGreaterThan(num(high, "tblur"), num(ball, "tblur"), "\(high)")
        XCTAssertLessThan(num(high, "topacity"), num(ball, "topacity"), "\(high)")
        // Another azimuth: the shadow turns with the barrel.
        let left = fields(command("hover 0.45 0.4 0.1 - 2.5 0.9"))
        XCTAssertEqual(num(left, "tangle"), 2.5 * 180 / .pi, accuracy: 0.5, "\(left)")

        command("fountainpen")
        // Roll turns the fountain's nib edge-on (Pencil Pro): the path changes, the shadow still shows.
        shadow("fountainpen", "fountainPen")
        XCTAssertEqual(fields(command("hover 0.45 0.4 0.1 1.5 0.6 0.9"))["tshadow"], "shown")
        command("brushpen")
        shadow("brushpen", "brushPen")
        command("pencil")
        waitForStatus("tool=pencil;")
        shadow("pencil", "pencil")
        command("highlighter")
        waitForStatus("tool=highlighter;")
        shadow("highlighter", "highlighter")
        selectBallPen()
        pick("tool.tape")
        waitForStatus("tool=tape;")
        shadow("tape", "tape")

        pick("tool.eraser")
        waitForStatus("tool=eraser;")
        let standard = shadow("eraser-standard", "eraser")
        XCTAssertEqual(standard["shape"], "ring", "the Standard eraser's ring changed: \(standard)")
        // The Stroke eraser is Nib's on every stroke: PencilKit's drawing gesture is off, so
        // it casts no shadow of its own, and Nib's shows, with Nib's x as the hover preview.
        pick("options.eraserMode")
        pick("eraserType.stroke")
        app.closePopover(app.element("eraserType.stroke"), tapAt: app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.9)))
        let stroke = shadow("eraser-stroke-x", "eraserStroke")
        XCTAssertEqual(stroke["hover"], "shown", "\(stroke)")
        XCTAssertEqual(stroke["shape"], "cross", "the Stroke eraser's hover preview is not the x: \(stroke)")
        XCTAssertEqual(stroke["pkdraw"], "0", "PencilKit still draws (and casts its shadow) under the Stroke eraser: \(stroke)")

        pick("tool.lasso")
        waitForStatus("tool=lasso;")
        shadow("lasso", "stylus")
        // Text, Shapes and Sticky Note point with the stylus. In their modes the DEBUG field cannot take the
        // keyboard, so the command sets the mode and hovers at once; the Lasso button then ends the mode.
        for mode in ["text", "shape", "sticky"] {
            let f = fields(command("hover 0.45 0.4 0.1 - 0.6 0.9 \(mode)"))
            XCTAssertEqual(f["tshadow"], "shown", "\(mode): \(f)")
            XCTAssertEqual(f["tsil"], "stylus", "\(mode): \(f)")
            attachScreenshot("toolshadow-\(mode)")
            pick("tool.lasso")
            waitForStatus("tool=lasso;")
        }
        _ = command("hover end")
        // On the 11 inch simulator the Laser Pointer is folded into More Tools.
        if app.element("tool.laser").exists { pick("tool.laser") } else {
            pick("tool.moreTools")
            pick("moreTools.Laser Pointer")
        }
        shadow("laser", "laser")
        _ = command("hover end")
        XCTAssertEqual(fields(command("hover state"))["tshadow"], "hidden", "the shadow stayed after the hover ended")

        let after = fields(status)
        XCTAssertEqual(after["strokes"], before["strokes"], "\(before) to \(after)")
        XCTAssertEqual(after["undo"], before["undo"], "\(before) to \(after)")
    }

    /// Contact sheets of every tool's shadow at several poses: PNGs straight to `$NIB_SHOTS_DIR`
    /// (pass `TEST_RUNNER_NIB_SHOTS_DIR=<dir>`), named `<tool>__<pose>.png`. Without the directory the test does nothing.
    func testToolShadowSheets() throws {
        guard let dir = ProcessInfo.processInfo.environment["NIB_SHOTS_DIR"] else { throw XCTSkip("no NIB_SHOTS_DIR") }
        app.terminate()
        if let rps = ProcessInfo.processInfo.environment["NIB_SHADOW_RPS"] { app.launchArguments += ["-NibShadowRadiusPerSigma", rps] }
        let only = ProcessInfo.processInfo.environment["NIB_SHADOW_ONLY"].map { Set($0.split(separator: ",").map(String.init)) }
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 15))
        openNewNotebook("Tool Shadow Sheets")
        selectBallPen()
        command("ballpen")
        waitForStatus("engine=nib;", "the ball pen is not on Nib's engine")
        func pick(_ id: String) {
            let b = app.element(id)
            XCTAssertTrue(b.waitForExistence(timeout: 5), "no \(id)")
            b.tap()
        }
        // name, altitude (rad), zOffset, roll ("-" for none). Azimuth 0.3: the barrel toward the right, a little down.
        let poses: [(String, Double, Double, String)] = [
            ("a75-low", 1.31, 0.1, "-"), ("a45-low", 0.785, 0.1, "-"), ("a15-low", 0.26, 0.1, "-"),
            ("a75-high", 1.31, 0.75, "-"), ("a45-high", 0.785, 0.75, "-"), ("a15-high", 0.26, 0.75, "-"),
            ("a45-roll0", 0.785, 0.1, "0"), ("a45-roll90", 0.785, 0.1, "1.571"), ("a45-roll180", 0.785, 0.1, "3.142"),
        ]
        // The pose fitted to a reference for the nearest Apple tool:
        // altitude (rad), zOffset, azimuth (rad).
        let reference: [String: (Double, Double, Double)] = [
            "ballpen": (0.524, 0.61, -0.025), "pencil": (0.611, 0.61, -0.107), "fountainpen": (0.611, 0.76, 0.034),
            "brushpen": (0.524, 0.76, -0.049), "highlighter": (0.611, 0.57, -0.019), "eraser-standard": (0.785, 0.69, -0.029),
            "eraser-stroke": (0.873, 0.57, -0.013), "lasso": (0.698, 0.53, -0.092),
        ]
        func shoot(_ tool: String, _ silhouette: String, mode: String = "") {
            if let only, !only.contains(tool) { return }
            var all = poses.map { ($0.0, $0.1, $0.2, $0.3, 0.3) }
            if let r = reference[tool] { all.append(("ref", r.0, r.1, "-", r.2)) }
            // The page without any shadow, to measure the shadow against (the paper has a grid).
            _ = command("hover end")
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(tool)__base.png"))
            for (name, alt, z, roll, azimuth) in all {
                let f = fields(command("hover 0.12 0.3 \(z) \(roll) \(azimuth) \(alt) \(mode)".trimmingCharacters(in: .whitespaces)))
                XCTAssertEqual(f["tsil"], silhouette, "\(tool) \(name): \(f)")
                let png = XCUIScreen.main.screenshot().pngRepresentation
                try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(tool)__\(name).png"))
                if !mode.isEmpty { pick("tool.lasso"); waitForStatus("tool=lasso;") }
            }
            _ = command("hover end")
        }
        shoot("ballpen", "ballPen")
        command("fountainpen"); shoot("fountainpen", "fountainPen")
        command("brushpen"); shoot("brushpen", "brushPen")
        command("pencil"); waitForStatus("tool=pencil;"); shoot("pencil", "pencil")
        command("highlighter"); waitForStatus("tool=highlighter;"); shoot("highlighter", "highlighter")
        selectBallPen(); pick("tool.tape"); waitForStatus("tool=tape;"); shoot("tape", "tape")
        pick("tool.eraser"); waitForStatus("tool=eraser;")
        for (mode, silhouette) in [("standard", "eraser"), ("precision", "eraserPrecision"), ("stroke", "eraserStroke")] {
            pick("options.eraserMode")
            pick("eraserType.\(mode)")
            app.closePopover(app.element("eraserType.\(mode)"), tapAt: app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.9)))
            shoot("eraser-\(mode)", silhouette)
        }
        pick("tool.lasso"); waitForStatus("tool=lasso;"); shoot("lasso", "stylus")
        for mode in ["text", "shape", "sticky"] { shoot(mode, "stylus", mode: mode) }
        if app.element("tool.laser").exists { pick("tool.laser") } else {
            pick("tool.moreTools")
            pick("moreTools.Laser Pointer")
        }
        shoot("laser", "laser")
    }

    /// The tool shadow stays while
    /// the Pencil writes, erases or drags, with every tool. It continues from the hover's pose at height zero, follows
    /// every touch event, is never behind the ink's input, and hands over from hover to touch and back where the tip is
    /// (no jump, no gap). The simulator has no Pencil, so `-NibShadowTouchAsPencil` lets the finger stand in (it keeps
    /// the last hover's angles) and `hover grace` keeps the shadow up after the lift until the next DEBUG hover command,
    /// which comes far later than a real Pencil's next hover sample. Old code: `cshown=0`, hidden at the lift.
    func testToolShadowStaysWhileWriting() throws {
        app.terminate()
        app.launchArguments += ["-NibShadowTouchAsPencil", "YES"]
        // `TEST_RUNNER_NIB_OLD_LOGIC=1`: the old behaviour (hidden at contact) in the same binary.
        if ProcessInfo.processInfo.environment["NIB_OLD_LOGIC"] == "1" { app.launchArguments += ["-NibToolShadowContact", "NO"] }
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 15))
        openNewNotebook("Contact Shadow")
        selectBallPen()
        command("ballpen")
        waitForStatus("engine=nib;", "the ball pen is not on Nib's engine")
        _ = command("hover grace 120")
        func pick(_ id: String) {
            let b = app.element(id)
            XCTAssertTrue(b.waitForExistence(timeout: 5), "no \(id)")
            b.tap()
        }
        func num(_ f: [String: String], _ k: String) -> Double { Double(f[k] ?? "") ?? -1 }
        let f = canvasFrame()
        var row = 0
        /// Hovers low over the stroke's start, writes a stroke from there, then hovers over its end.
        func write(_ name: String, _ silhouette: String, ink: Bool = true) throws {
            let y = (f.minY + f.height * (0.22 + 0.055 * Double(row))).rounded()
            row += 1
            let a = CGPoint(x: (f.minX + f.width * 0.3).rounded(), y: y), b = CGPoint(x: (f.minX + f.width * 0.55).rounded(), y: y + 12)
            _ = command("hover tracereset")
            let hovered = fields(command("hover win \(a.x) \(a.y) 0.02 - 0.6 0.9"))
            XCTAssertEqual(hovered["tshadow"], "shown", "\(name): \(hovered)")
            XCTAssertEqual(hovered["tsil"], silhouette, "\(name): \(hovered)")
            try PathGesture.draw([a, b], duration: 0.8)
            // Lifted: the shadow waits where the tip left the glass for the next hover sample.
            let lifted = fields(command("hover state"))
            XCTAssertEqual(lifted["pendown"], "0", "\(name): \(lifted)")
            XCTAssertEqual(lifted["tshadow"], "shown", "\(name): the shadow went at the lift: \(lifted)")
            XCTAssertGreaterThan(num(lifted, "csamples"), 10, "\(name): too few touch samples placed the shadow: \(lifted)")
            XCTAssertEqual(lifted["cshown"], lifted["csamples"], "\(name): the shadow was hidden during the stroke: \(lifted)")
            XCTAssertEqual(lifted["lands"], "1", "\(name): the hover's shadow did not carry into the touch: \(lifted)")
            XCTAssertLessThan(num(lifted, "landjump"), 2, "\(name): the shadow jumped at the landing: \(lifted)")
            XCTAssertEqual(lifted["behind"], "0", "\(name): an ink frame showed newer input than the shadow: \(lifted)")
            if ink { XCTAssertGreaterThan(num(lifted, "inkframes"), 5, "\(name): no ink frames were checked: \(lifted)") }
            let back = fields(command("hover win \(b.x) \(b.y) 0.02 - 0.6 0.9"))
            XCTAssertEqual(back["tshadow"], "shown", "\(name): \(back)")
            XCTAssertEqual(back["lifts"], "1", "\(name): the hover did not take the shadow over from the touch: \(back)")
            XCTAssertLessThan(num(back, "liftjump"), 2, "\(name): the shadow jumped at the lift: \(back)")
            print("[contact] \(name) samples \(lifted["csamples"] ?? "-") ms/sample \(lifted["cms"] ?? "-") max \(lifted["cmax"] ?? "-") "
                  + "land \(lifted["landjump"] ?? "-") lift \(back["liftjump"] ?? "-") ink frames \(lifted["inkframes"] ?? "-") behind \(lifted["behind"] ?? "-") rebuilds \(lifted["rebuilds"] ?? "-")")
        }
        try write("ballpen", "ballPen")
        command("fountainpen"); try write("fountainpen", "fountainPen")
        command("brushpen"); try write("brushpen", "brushPen")
        command("pencil"); waitForStatus("tool=pencil;"); try write("pencil", "pencil")
        command("highlighter"); waitForStatus("tool=highlighter;"); try write("highlighter", "highlighter")
        selectBallPen(); pick("tool.tape"); waitForStatus("tool=tape;"); try write("tape", "tape", ink: false)
        pick("tool.eraser"); waitForStatus("tool=eraser;")
        for (mode, silhouette) in [("standard", "eraser"), ("precision", "eraserPrecision"), ("stroke", "eraserStroke")] {
            pick("options.eraserMode")
            pick("eraserType.\(mode)")
            app.closePopover(app.element("eraserType.\(mode)"), tapAt: app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.9)))
            row = mode == "standard" ? 0 : row   // erase over the pens' strokes
            try write("eraser-\(mode)", silhouette, ink: false)
        }
        row = 9
        pick("tool.lasso"); waitForStatus("tool=lasso;"); try write("lasso", "stylus", ink: false)
        if app.element("tool.laser").exists { pick("tool.laser") } else {
            pick("tool.moreTools")
            pick("moreTools.Laser Pointer")
        }
        row = 10
        try write("laser", "laser", ink: false)
        // A Pencil lifted out of range: no hover sample comes, and the shadow goes after the grace (the real one).
        _ = command("hover end")
        _ = command("hover grace")
        selectBallPen()
        command("ballpen")
        waitForStatus("engine=nib;")
        let y = (f.minY + f.height * 0.8).rounded()
        _ = command("hover win \(f.minX + f.width * 0.3) \(y) 0.02 - 0.6 0.9")
        try PathGesture.draw([CGPoint(x: f.minX + f.width * 0.3, y: y), CGPoint(x: f.minX + f.width * 0.5, y: y)], duration: 0.5)
        sleep(1)
        XCTAssertEqual(fields(command("hover state"))["tshadow"], "hidden", "the shadow stayed after the Pencil left")
    }

    /// What the contact shadow costs the ink: the synthetic corpus replayed through the live path (`-NibInkReplay`), the
    /// shadow following every replayed sample as it follows the Pencil's touch, with `NIB_REPLAY_SHADOW=on` or `off`
    /// (`TEST_RUNNER_NIB_REPLAY_SHADOW`). The run report (main thread per run loop iteration, CA commit, GPU per frame)
    /// lands in the app's InkRuns folder; the shadow's own time per sample is printed. Skipped without the variable.
    func testContactShadowReplayCost() throws {
        guard let mode = ProcessInfo.processInfo.environment["NIB_REPLAY_SHADOW"] else { throw XCTSkip("no NIB_REPLAY_SHADOW") }
        app.terminate()
        app.launchArguments += ["-NibInkTiming", "-NibInkReplay", "synthetic", "-NibInkReplayRepeat", "3",
                                "-NibToolShadowContact", mode == "off" ? "NO" : "YES",
                                // `wobble`: the shadow on, the tilt swinging so the outline rebuilds often (worst case).
                                "-NibShadowReplayWobble", mode == "wobble" ? "YES" : "NO"]
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 15))
        openNewNotebook("Replay shadow \(mode)")
        let deadline = Date().addingTimeInterval(150)
        while !status.contains("replay=done"), Date() < deadline {
            Thread.sleep(forTimeInterval: 3)
            app.element("debug.refresh").tap()
        }
        XCTAssertTrue(status.contains("replay=done"), "the replay did not finish: \(status)")
        let f = fields(command("hover state"))
        if mode != "off" {
            XCTAssertGreaterThan(Int(f["csamples"] ?? "") ?? 0, 100, "\(f)")
            XCTAssertEqual(f["cshown"], f["csamples"], "the shadow did not show during the replay: \(f)")
            XCTAssertEqual(f["behind"], "0", "\(f)")
        }
        print("[contact-replay] \(mode) samples \(f["csamples"] ?? "-") ms/sample \(f["cms"] ?? "-") max \(f["cmax"] ?? "-") "
              + "inkframes \(f["inkframes"] ?? "-") behind \(f["behind"] ?? "-") rebuilds \(f["rebuilds"] ?? "-")")
    }

    /// A touch
    /// on the page hides the dot at once, a stroke drawn with the dot showing leaves it hidden, and on a
    /// Nib Ink page the canvas holds PencilKit's clear tool, so PencilKit previews nothing there. The Standard eraser
    /// is Nib's on every page (an inert canvas tool): Nib shows its ring and its
    /// eraser tool shadow, and its circle cuts the stroke. (Since PencilKit was removed, the PencilKit stroke this test
    /// also drew and erased is gone; no tool draws one and notebook pages store Nib Ink only.)
    func testHoverHidesAtContactAndPencilKitPreviewsNothing() throws {
        openNewNotebook("Hover Contact")
        selectBallPen()
        command("ballpen")
        waitForStatus("engine=nib;", "the ball pen is not on Nib's engine")
        let engine = fields(command("hover state"))
        XCTAssertEqual(engine["ctool"], "none", "the page canvas holds a PencilKit tool: \(engine)")
        let ink0 = fields(command("elength"))
        let shown = fields(command("hover 0.5 0.4 0.1"))
        XCTAssertEqual(shown["hover"], "shown")
        XCTAssertGreaterThanOrEqual(Double(shown["d"] ?? "0") ?? 0, 5, "a thin pen's dot is too small to see: \(shown)")
        // A real stroke while the dot shows. `-NibHoverDuringContact` turns every move of it into a hover
        // sample at the glass too, so the dot is sampled during the stroke, not only after it.
        try stroke(y: 0.5)
        sleep(1)
        let after = fields(command("hover state"))
        XCTAssertEqual(after["hover"], "hidden", "the dot stayed through a stroke: \(after)")
        XCTAssertEqual(after["contact"], "0", "\(after)")
        XCTAssertEqual(after["showingAtTouch"], "1", "the dot was not up when the stroke began: \(after)")
        XCTAssertGreaterThan(Int(after["touches"] ?? "") ?? 0, Int(shown["touches"] ?? "") ?? 0,
                             "the contact watcher saw no touch of the stroke: \(shown) to \(after)")
        let moves = (Int(after["moves"] ?? "") ?? 0) - (Int(shown["moves"] ?? "") ?? 0)
        XCTAssertGreaterThan(moves, 3, "too few samples during the stroke: \(shown) to \(after)")
        XCTAssertEqual(after["visibleDown"], shown["visibleDown"], "the dot showed during the stroke: \(shown) to \(after)")
        // The stroke is Nib Ink, and the clear PencilKit tool added no invisible PencilKit stroke.
        let ink1 = fields(command("elength"))
        XCTAssertEqual(Int(ink1["estrokes"] ?? "") ?? -1, (Int(ink0["estrokes"] ?? "") ?? 0) + 1, "no engine stroke: \(ink0) to \(ink1)")
        XCTAssertEqual(ink1["pkstrokes"], ink0["pkstrokes"], "a PencilKit stroke came with the engine stroke: \(ink0) to \(ink1)")
        XCTAssertGreaterThan(Double(ink1["elen"] ?? "0") ?? 0, Double(ink0["elen"] ?? "0") ?? 0)

        // A real eraser pass over the stroke.
        app.element("tool.eraser").tap()
        waitForStatus("tool=eraser;")
        // Standard (the default): the canvas keeps an inert tool and PencilKit's drawing gesture off, so PencilKit
        // previews and casts nothing; Nib shows the ring and the eraser's tool shadow.
        let eraser = fields(command("hover 0.5 0.4 0.1 - 0.6 0.9"))
        XCTAssertEqual(eraser["ctool"], "none", "the page canvas holds a PencilKit tool under Nib's eraser: \(eraser)")
        XCTAssertEqual(eraser["pkdraw"], "0", "PencilKit's drawing gesture is on under Nib's eraser: \(eraser)")
        XCTAssertEqual(eraser["hover"], "shown", "\(eraser)")
        XCTAssertEqual(eraser["shape"], "ring", "the Standard eraser's hover preview is not Nib's ring: \(eraser)")
        XCTAssertEqual(eraser["tshadow"], "shown", "no tool shadow for the Standard eraser: \(eraser)")
        XCTAssertEqual(eraser["tsil"], "eraser", "\(eraser)")
        _ = command("hover end")
        let canvasTool = command("canvastool")
        XCTAssertTrue(canvasTool.contains("canvastool=none") && canvasTool.contains("nibErases=1"), canvasTool)
        let f = canvasFrame()
        try PathGesture.draw([CGPoint(x: f.minX + f.width * 0.5, y: f.minY + f.height * 0.42),
                              CGPoint(x: f.minX + f.width * 0.5, y: f.minY + f.height * 0.68)], duration: 0.6)
        sleep(1)
        let erased = fields(command("elength"))
        // The engine stroke keeps its points under a mask: its visible length drops.
        XCTAssertLessThan(Double(erased["evis"] ?? "0") ?? 0, Double(ink1["evis"] ?? "0") ?? 0, "the engine stroke was not erased: \(erased)")
        // Back to the ball pen: clear again.
        selectBallPen()
        command("ballpen")
        waitForStatus("engine=nib;")
        XCTAssertEqual(fields(command("hover state"))["ctool"], "none")
    }

    /// The pen's Stroke Settings Dashed and Dotted
    /// tiles work on Nib Ink. Each is picked with a real tap, a real stroke is drawn, and the saved stroke is
    /// dashed or dotted (it draws fewer, cut pieces of its line); Solid draws the whole line again. On old code
    /// the tiles did nothing for pens.
    func testPenDashedAndDottedDrawOnNibInk() throws {
        openNewNotebook("Pen Dash")
        selectBallPen()
        command("ballpen")
        waitForStatus("engine=nib;", "the ball pen is not on Nib's engine")
        func pick(_ style: String) {
            let width = app.element("options.width.1")
            XCTAssertTrue(width.waitForExistence(timeout: 5))
            width.tap()
            let tile = app.element("stroke.\(style)")
            if !tile.waitForExistence(timeout: 2) { width.tap() }
            XCTAssertTrue(tile.waitForExistence(timeout: 5), "no \(style) tile in the pen's Stroke Settings")
            tile.tap()
            Thread.sleep(forTimeInterval: 0.4)
            XCTAssertEqual(tile.value as? String, "1", "the \(style) tile did not take the tap")
            attachScreenshot("pen-stroke-settings-\(style)")
            // Close it with a tap on its slot (a tap on the page would draw a dot with finger drawing on).
            width.tap()
            let gone = NSPredicate(format: "exists == false")
            _ = XCTWaiter().wait(for: [expectation(for: gone, evaluatedWith: tile)], timeout: 3)
        }
        var y: CGFloat = 0.3
        func drawAndRead(_ name: String) throws -> [String: String] {
            try stroke(y: y)
            y += 0.08
            sleep(1)
            attachScreenshot("pen-\(name)")
            return fields(command("edash"))
        }
        func num(_ f: [String: String], _ k: String) -> Int { Int(f[k] ?? "") ?? -1 }
        func len(_ f: [String: String], _ k: String) -> Double { Double(f[k] ?? "") ?? -1 }

        pick("dashed")
        XCTAssertEqual(fields(command("edash"))["style"], "dashed", "the engine style is not dashed")
        let dashed = try drawAndRead("ball-dashed")
        XCTAssertEqual(dashed["edash"], "dashed", "\(dashed)")
        XCTAssertGreaterThan(num(dashed, "drawn"), 2, "\(dashed)")
        // A dash is 2.89 sizes on and 3.92 off: well under the whole line is drawn. (Piece counts can match by chance:
        // 26 and 26 once at load 445.)
        XCTAssertLessThan(len(dashed, "dlen"), 0.8 * len(dashed, "llen"), "the dashed stroke draws its whole line: \(dashed)")
        // The style belongs to the thickness slot: another slot still draws solid, and slot 1 keeps
        // Dashed when picked again.
        app.element("options.width.2").tap()
        let other = try drawAndRead("ball-slot2-solid")
        XCTAssertEqual(other["edash"], "solid", "slot 3 took slot 2's style: \(other)")
        app.element("options.width.1").tap()
        XCTAssertEqual(fields(command("edash"))["style"], "dashed", "slot 2 lost its style")

        pick("dotted")
        let dotted = try drawAndRead("ball-dotted")
        XCTAssertEqual(dotted["edash"], "dotted", "\(dotted)")
        XCTAssertGreaterThan(num(dotted, "drawn"), num(dashed, "drawn"), "dots are denser than dashes: \(dashed) \(dotted)")

        // Every pen type on Nib Ink draws it.
        for pen in ["fountainpen", "brushpen"] {
            command(pen)
            let f = try drawAndRead("\(pen)-dotted")
            XCTAssertEqual(f["edash"], "dotted", "\(pen): \(f)")
            XCTAssertEqual(f["tool"], pen == "fountainpen" ? "fountainPen" : "brushPen", "\(f)")
        }

        // Dash-Dot: the pens' fourth tile; a dash and a dot in turn, on every pen type.
        command("ballpen")
        pick("dashDotted")
        let dashDot = try drawAndRead("ball-dashdotted")
        XCTAssertEqual(dashDot["edash"], "dashDotted", "\(dashDot)")
        XCTAssertLessThan(len(dashDot, "dlen"), 0.8 * len(dashDot, "llen"), "the dash-dot stroke draws its whole line: \(dashDot)")
        XCTAssertGreaterThan(len(dashDot, "dlen"), 0.2 * len(dashDot, "llen"), "the dash-dot stroke draws only dots: \(dashDot)")
        for pen in ["fountainpen", "brushpen"] {
            command(pen)
            let f = try drawAndRead("\(pen)-dashdotted")
            XCTAssertEqual(f["edash"], "dashDotted", "\(pen): \(f)")
        }

        command("ballpen")
        pick("solid")
        let solid = try drawAndRead("ball-solid")
        XCTAssertEqual(solid["edash"], "solid", "\(solid)")
        XCTAssertEqual(num(solid, "drawn"), num(solid, "line"), "\(solid)")
        XCTAssertEqual(len(solid, "dlen"), len(solid, "llen"), accuracy: 0.5, "\(solid)")
        // Undo takes the solid stroke; the brush's dash-dot one before it stays dash-dotted.
        app.element("editor.undo").tap()
        sleep(1)
        XCTAssertEqual(fields(command("edash"))["edash"], "dashDotted")
    }

    private func canvasFrame() -> CGRect {
        PathGesture.window = app.windows.firstMatch.frame
        return app.element("canvas.0").frame.intersection(app.windows.firstMatch.frame)
    }

    private func stroke(y: CGFloat) throws {
        let f = canvasFrame()
        try PathGesture.draw([CGPoint(x: f.minX + f.width * 0.3, y: f.minY + f.height * y),
                              CGPoint(x: f.minX + f.width * 0.5, y: f.minY + f.height * (y + 0.02)),
                              CGPoint(x: f.minX + f.width * 0.7, y: f.minY + f.height * y)], duration: 0.6)
    }

    /// Picking pen types in the open Pen popover keeps it open where it is: no
    /// new presentation, no move to a rebuilt anchor, the same top edge and width; the pen chip follows the pick.
    /// The Ball pen shows one slider, so its popover is shorter than the Fountain's and Brush's (the
    /// approved design): the height follows the pen type, the same for a type each time, and holds steady after a pick.
    func testPenTypePopoverStaysOpenWhilePicking() {
        openNewNotebook("Pen Types")
        selectBallPen()
        let before = fields(command("popovers"))
        let pen = app.element("tool.pen")
        pen.tap()
        let first = app.element("penType.fountain")
        if !first.waitForExistence(timeout: 2) { pen.tap() }
        XCTAssertTrue(first.waitForExistence(timeout: 5), "the pen popover did not open")
        let popover = app.element("popover.penType")
        XCTAssertTrue(popover.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 0.6)
        let frame = popover.frame
        func samePlace(_ a: CGRect, _ b: CGRect) -> Bool {
            abs(a.minX - b.minX) <= 1 && abs(a.minY - b.minY) <= 1 && abs(a.width - b.width) <= 1
        }
        var heights: [String: CGFloat] = [:]
        for type in ["fountain", "ball", "brush", "ball"] {
            let tile = app.element("penType.\(type)")
            tile.tap()
            // Sampled through the 0.9 s after the tap (the field build closed it 0.45 to 0.7 s after a pick
            // and stepped its height for 300 ms): open, same origin and size, in every sample.
            // At least 3 samples: under load one query can take over 0.45 s, so the window grows until it has them.
            var samples: [CGRect] = []
            let end = Date().addingTimeInterval(0.9)
            repeat {
                XCTAssertTrue(popover.exists, "the popover closed after \(type) (sample \(samples.count))")
                samples.append(popover.frame)
            } while Date() < end || samples.count < 3
            for (i, r) in samples.enumerated() {
                XCTAssertTrue(samePlace(r, frame), "the popover moved after \(type), sample \(i): \(frame) to \(r)")
                XCTAssertEqual(r.height, samples[0].height, accuracy: 1, "the popover's height stepped after \(type), sample \(i): \(samples)")
            }
            if let h = heights[type] {
                XCTAssertEqual(samples[0].height, h, accuracy: 1, "\(type) came back at another height: \(h) to \(samples[0].height)")
            }
            heights[type] = samples[0].height
            XCTAssertTrue(tile.isHittable, "the popover closed after \(type)")
            XCTAssertEqual(pen.label, tile.label, "the pen chip does not show \(type)")
        }
        if let ball = heights["ball"], let fountain = heights["fountain"] {
            XCTAssertLessThan(ball, fountain, "the Ball pen (one slider) is not shorter than the Fountain pen (four): \(heights)")
        }
        attachScreenshot("pen-type-popover-open")
        // Close it with a second tap on its chip (the debug field's tap would only dismiss it), then read
        // the counts.
        // Under load (a simulator at load 300 to 600) the close took over 5 s; a second tap then reopened it.
        // One tap, a longer wait.
        pen.tap()
        let gone = NSPredicate(format: "exists == false")
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: gone, evaluatedWith: popover)], timeout: 15), .completed,
                       "the popover did not close")
        Thread.sleep(forTimeInterval: 0.5)
        let after = fields(command("popovers"))
        XCTAssertEqual(Int(after["presents"] ?? "") ?? -1, (Int(before["presents"] ?? "") ?? 0) + 1,
                       "the popover was presented again: \(before) to \(after)")
        XCTAssertEqual(after["swaps"], before["swaps"], "the popover moved to a rebuilt anchor: \(before) to \(after)")
    }

    /// More > Editor Settings (Settings on Editor) > Show Hover Shadow, then back to the page.
    private func setHoverShadow(_ on: Bool) {
        app.element("editor.more").tap()
        let settings = app.element("more.settings")
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        let row = app.element("settings.documentEditing")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "Editor Settings did not open Settings with its Editing page")
        row.tap()
        let toggle = app.switches["settings.hoverShadow"]
        // Editor's page is long and lazy: scroll down to the row when it is below the fold.
        let list = app.collectionViews.containing(.switch, identifier: "settings.pullToAddPage").firstMatch
        _ = list.waitForExistence(timeout: 5)
        for _ in 0..<6 where !(toggle.exists && toggle.isHittable) { list.swipeUp(velocity: .slow); sleep(1) }
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "no Show Hover Shadow row")
        XCTAssertTrue(app.staticTexts["Show Hover Shadow"].exists)
        if (toggle.value as? String == "1") != on {
            // The switch itself, not the row's centre (a SwiftUI toggle row takes taps on its switch).
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        }
        XCTAssertEqual(toggle.value as? String, on ? "1" : "0", "the switch did not change")
        if !on { attachScreenshot("hover-shadow-settings-off") }
        // Close Settings with its Done check.
        app.element("settings.done").tap()
        XCTAssertTrue(toggle.waitForNonExistence(timeout: 5), "Settings did not close")
        sleep(1)
    }

    // MARK: Helpers (as InkLivePathUITests)

    @discardableResult
    func command(_ text: String) -> String {
        let field = app.element("debug.cmd")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let answer = app.element("debug.answer")
        let before = (answer.value as? String) ?? ""
        field.tap()
        field.typeText(text + "\n")
        let end = Date().addingTimeInterval(2)
        while ((answer.value as? String) ?? "") == before, Date() < end { Thread.sleep(forTimeInterval: 0.1) }
        return (answer.value as? String) ?? ""
    }

    func selectBallPen() {
        let pen = app.element("tool.pen")
        func penShows(_ timeout: TimeInterval) -> Bool {
            let end = Date().addingTimeInterval(timeout)
            repeat {
                if pen.exists, pen.frame.width > 1, pen.frame.height > 1, pen.isHittable { return true }
                Thread.sleep(forTimeInterval: 0.25)
            } while Date() < end
            return false
        }
        if !penShows(1) {
            app.element("tool.writing").tap()
            if !penShows(2) { app.element("tool.writing").tap() }
        }
        XCTAssertTrue(penShows(5), "the pen sub-bar did not show")
        if !status.contains("tool=pen;") { app.element("tool.pen").tap() }
        waitForStatus("tool=pen;")
    }

    func openNewNotebook(_ title: String) {
        for _ in 0..<3 {
            app.element("library.new").tap()
            if app.element("library.new.notebook").waitForExistence(timeout: 3) || app.buttons["Notebook"].exists { break }
        }
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let name = app.element("newNotebook.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText(title)
        app.element("newNotebook.template.grid").tap()
        app.setNewNotebookCover(false)
        app.element("newNotebook.create").tap()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 15))
        waitForStatus("pages=1;")
    }

    var status: String { (app.element("debug.status").value as? String) ?? "" }

    func waitForStatus(_ fragment: String, _ message: String = "", timeout: TimeInterval = 10) {
        let predicate = NSPredicate(format: "value CONTAINS %@", fragment)
        let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: app.element("debug.status"))],
                                      timeout: timeout)
        XCTAssertEqual(result, .completed, "\(message) expected \(fragment), status is \(status)")
    }

    func attachScreenshot(_ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private func fields(_ answer: String) -> [String: String] {
        var out: [String: String] = [:]
        for part in answer.split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2 { out[kv[0]] = kv[1] }
        }
        return out
    }
}
