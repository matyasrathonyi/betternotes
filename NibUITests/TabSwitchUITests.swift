import XCTest

/// Tab switch flicker. Each tab switch built a new
/// editor whose page area showed the bare surround colour (near black in dark mode) for about 100 to 250 ms before
/// the next notebook's page was drawn. The app's `debug.tabSwitch` probe (`-NibTabSwitchProbe`, TabSwitchProbe.swift)
/// renders every frame of each switch and counts frames whose page area is bare. The old switch
/// (`-NibTabSwitchOld YES`) must show such frames, so the probe is known to catch them; the new one must show none,
/// in light and dark mode and when tabs are tapped in quick succession. Real taps on the tab titles.
@MainActor
final class TabSwitchUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
    }

    /// Biology is the last, active tab after Math, Literature, History and Journal (sample library).
    private func launch(appearance: String, old: Bool, extra: [String] = [], steps: String = "objects:done") {
        // Portrait, as the recordings are measured; another test may leave landscape.
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAppearance", appearance, "-editorPreferences", "<7b7d>", "-NibCoaches", "off",
                                "-NibSeedLibrary", "showcase", "-NibOpenTabs", "Math,Literature,History,Journal",
                                "-NibOpenNotebook", "Biology", "-NibTestHooks", "-NibTabSwitchProbe",
                                "-NibTabSwitchOld", old ? "YES" : "NO", "-NibSceneSteps", steps] + extra
        app.launch()
        XCTAssertTrue(app.element("scene.done").waitForExistence(timeout: 40), "scene steps did not finish")
        settle(0.8)
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private struct Probe {
        var switches = 0, frames = 0, blank = 0, running = 0
        var holds = ""
        var blankAt = ""
        var covers = 0
    }

    private func probe() -> Probe {
        let value = (app.element("debug.tabSwitch").value as? String) ?? ""
        var p = Probe()
        for part in value.split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2 else { continue }
            switch kv[0] {
            case "switches": p.switches = Int(kv[1]) ?? 0
            case "frames": p.frames = Int(kv[1]) ?? 0
            case "blank": p.blank = Int(kv[1]) ?? 0
            case "running": p.running = Int(kv[1]) ?? 0
            case "holds": p.holds = kv[1]
            case "blankAt": p.blankAt = kv[1]
            case "covers": p.covers = Int(kv[1]) ?? 0
            default: break
            }
        }
        return p
    }

    private func tapTab(_ index: Int) {
        let title = app.element("editor.tabTitle.\(index)")
        guard title.waitForExistence(timeout: 5) else { return XCTFail("tab \(index) title not found") }
        title.tap()
    }

    private func activeIndex(count: Int) -> Int? {
        (0..<count).first { !app.element("editor.tabClose.\($0)").exists }
    }

    /// Switches to Journal, Math and back to Biology, one at a time.
    private func switchAround() {
        for target in [3, 0, 4] {
            tapTab(target)
            settle(2.0)
            XCTAssertEqual(activeIndex(count: 5), target, "tab \(target) did not become active")
        }
    }

    private func report(_ name: String, _ p: Probe) {
        let a = XCTAttachment(string: "switches=\(p.switches) frames=\(p.frames) blank=\(p.blank) holds=\(p.holds) blankAt=\(p.blankAt)")
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        print("TabSwitch \(name): switches=\(p.switches) frames=\(p.frames) blank=\(p.blank) holds=\(p.holds) blankAt=\(p.blankAt)")
    }

    /// The old switch shows bare page frames: the probe sees the flicker.
    func testOldSwitchShowsBarePage() {
        for appearance in ["light", "dark"] {
            launch(appearance: appearance, old: true)
            switchAround()
            let p = probe()
            report("old-\(appearance)", p)
            XCTAssertEqual(p.switches, 3, "\(appearance): switches")
            XCTAssertGreaterThan(p.frames, 30, "\(appearance): the probe did not watch the switches")
            XCTAssertGreaterThan(p.blank, 0, "\(appearance): the old switch showed no bare page; the probe cannot catch the flicker")
            app.terminate()
        }
    }

    /// No frame of a switch shows a bare page area, light and dark.
    func testSwitchNeverShowsBarePage() {
        for appearance in ["light", "dark"] {
            launch(appearance: appearance, old: false)
            switchAround()
            let p = probe()
            report("new-\(appearance)", p)
            XCTAssertEqual(p.switches, 3, "\(appearance): switches")
            XCTAssertGreaterThan(p.frames, 30, "\(appearance): the probe did not watch the switches")
            XCTAssertEqual(p.blank, 0, "\(appearance): a switch showed the bare page area")
            XCTAssertFalse(p.holds.contains("-"), "\(appearance): a hold ran out before the notebook opened: \(p.holds)")
            app.terminate()
        }
    }

    /// Tabs tapped in quick succession: the next tap lands as soon as the previous switch has its new editor (while
    /// the old picture is held or fading out). Every switch runs, the last tapped tab ends active, nothing is bare.
    func testQuickSuccessionEndsOnLastTab() {
        launch(appearance: "light", old: false)
        for (n, target) in [2, 0, 1].enumerated() {
            tapTab(target)
            let start = Date()
            while probe().switches < n + 1, Date().timeIntervalSince(start) < 3 {}
        }
        settle(2.4)
        XCTAssertEqual(activeIndex(count: 5), 1, "the last tapped tab (Literature) should be active")
        let p = probe()
        report("quick", p)
        XCTAssertEqual(p.switches, 3)
        XCTAssertEqual(p.blank, 0, "a quick switch showed the bare page area")
        XCTAssertFalse(p.holds.contains("-"), "a hold ran out before the notebook opened: \(p.holds)")
    }

    private func status(_ key: String) -> String? {
        let value = (app.element("debug.status").value as? String) ?? ""
        return value.split(separator: ";").first { $0.hasPrefix(key + "=") }.map { String($0.dropFirst(key.count + 1)) }
    }

    private func offset() -> CGPoint? {
        let v = (status("off") ?? "").split(separator: ",").compactMap { Double($0) }
        return v.count == 2 ? CGPoint(x: v[0], y: v[1]) : nil
    }

    /// A tab comes back at the zoom and scroll it was left at, already there when it shows (the zoom is restored with
    /// the pages, before the first frame); a tab never zoomed stays fitted. The old switch opened every tab fitted.
    func testZoomAndScrollKeptPerTab() {
        for old in [true, false] {
            launch(appearance: "light", old: old)
            for _ in 0..<2 { app.typeKey("=", modifierFlags: .command); settle(0.4) }
            settle(0.6)
            guard let zoom = Double(status("zoom") ?? ""), let off = offset() else { return XCTFail("no debug status") }
            XCTAssertGreaterThan(zoom, 1.2, "the shortcut did not zoom in")
            tapTab(3)
            settle(2.0)
            XCTAssertEqual(Double(status("zoom") ?? "") ?? 0, 1, accuracy: 0.02, "Journal was never zoomed")
            tapTab(4)
            settle(2.0)
            XCTAssertEqual(activeIndex(count: 5), 4, "Biology did not become active")
            let back = Double(status("zoom") ?? "") ?? 0
            let p = probe()
            report(old ? "zoom-old" : "zoom-new", p)
            print("TabSwitch zoom \(old ? "old" : "new"): left \(zoom) at \(off), back \(back) at \(offset() ?? .zero)")
            if old {
                XCTAssertEqual(back, 1, accuracy: 0.02, "old switch: expected the tab to come back fitted")
            } else {
                XCTAssertEqual(back, zoom, accuracy: 0.02, "Biology came back at another zoom")
                if let now = offset() {
                    XCTAssertEqual(now.x, off.x, accuracy: 2, "Biology came back scrolled elsewhere (x)")
                    XCTAssertEqual(now.y, off.y, accuracy: 2, "Biology came back scrolled elsewhere (y)")
                }
                XCTAssertEqual(p.blank, 0, "a zoomed switch showed the bare page area")
            }
            app.terminate()
        }
    }

    /// A tab tapped while the notebook still saves on its way to another tab is where the switch goes; the old switch
    /// ignored it. `-NibSlowClose 3` keeps the save running; the two taps are the app's scripted taps on the tab
    /// titles (the buttons' own actions, with the row's enabled check), 0.4 s apart: XCUITest holds a tap until the app
    /// is idle, which is after the whole switch.
    func testTabTappedDuringSaveIsSwitchedTo() {
        for old in [true, false] {
            launch(appearance: "light", old: old, extra: ["-NibSlowClose", "3"],
                   steps: "wait:1.5;tap:editor.tabTitle.3;wait:0.4;tap:editor.tabTitle.0;wait:5;objects:done")
            settle(1)
            let p = probe()
            report(old ? "retarget-old" : "retarget-new", p)
            if old {
                XCTAssertEqual(activeIndex(count: 5), 3, "old switch: expected the tap during the save to be dropped")
            } else {
                XCTAssertEqual(activeIndex(count: 5), 0, "the tab tapped during the save (Math) should be active")
                XCTAssertEqual(p.switches, 1, "the switch should go straight to Math")
                XCTAssertEqual(p.blank, 0)
            }
            app.terminate()
        }
    }

    /// The share of the page area (middle of the screen, under the bars) far from the page's own colour, in a real
    /// screenshot (Metal ink included): 0 when the page or its ink is missing.
    private func inkOnScreen() -> Double {
        guard let cg = XCUIScreen.main.screenshot().image.cgImage else { return 0 }
        let w = cg.width, h = cg.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        var samples: [(Int, Int, Int)] = []
        var counts: [Int: Int] = [:]
        for y in stride(from: h * 25 / 100, to: h * 85 / 100, by: 3) {
            for x in stride(from: w * 25 / 100, to: w * 75 / 100, by: 3) {
                let i = (y * w + x) * 4
                let c = (Int(px[i]), Int(px[i + 1]), Int(px[i + 2]))
                samples.append(c)
                counts[(c.0 / 8) << 10 | (c.1 / 8) << 5 | c.2 / 8, default: 0] += 1
            }
        }
        guard let mode = counts.max(by: { $0.value < $1.value })?.key, !samples.isEmpty else { return 0 }
        let paper = ((mode >> 10) * 8 + 4, ((mode >> 5) & 31) * 8 + 4, (mode & 31) * 8 + 4)
        let inked = samples.filter { abs($0.0 - paper.0) + abs($0.1 - paper.1) + abs($0.2 - paper.2) > 150 }.count
        return Double(inked) / Double(samples.count)
    }

    /// Right after the scene's ready marker (which now waits for any held page to go) or the editor's first status.
    private func checkPageAndInk(_ name: String) {
        settle(0.6)
        let p = probe()
        let ink = inkOnScreen()
        print("TabSwitch \(name): covers=\(p.covers) ink=\(String(format: "%.4f", ink))")
        XCTAssertEqual(p.covers, 0, "\(name): a held old page is still over the editor")
        XCTAssertGreaterThan(ink, 0.003, "\(name): the page or most of its ink is missing")
    }

    /// A capture launched straight into a notebook came out once with most of
    /// the ink missing and once with no page. A cold launch into a notebook, a launch that restores one tab and opens
    /// another (a switch during launch), and a first open from the library all end with the page and its ink on
    /// screen and nothing held over it.
    func testLaunchAndFirstOpenShowPageAndInk() {
        XCUIDevice.shared.orientation = .portrait
        let root = "uitest-\(UUID().uuidString)"
        let base = ["-NibStorageRoot", root, "-libraryViewMode", "grid", "-librarySort", "modified",
                    "-NibAppearance", "light", "-editorPreferences", "<7b7d>", "-NibCoaches", "off",
                    "-NibSeedLibrary", "showcase", "-NibTestHooks", "-NibTabSwitchProbe", "-NibTabSwitchOld", "NO"]
        // Cold launch into Biology (Math and Journal open as tabs first).
        app = XCUIApplication()
        app.launchArguments = base + ["-NibOpenTabs", "Math,Journal", "-NibOpenNotebook", "Biology",
                                      "-NibSceneSteps", "objects:done"]
        app.launch()
        XCTAssertTrue(app.element("scene.done").waitForExistence(timeout: 40), "scene steps did not finish")
        checkPageAndInk("cold launch")
        app.terminate()
        // The same library again: the window restores Biology, then the launch opens Math (a switch during launch).
        app = XCUIApplication()
        app.launchArguments = base + ["-NibOpenNotebook", "Math", "-NibSceneSteps", "objects:done"]
        app.launch()
        XCTAssertTrue(app.element("scene.done").waitForExistence(timeout: 40), "scene steps did not finish")
        checkPageAndInk("restore then open")
        app.terminate()
        // First open from the library: a fresh library, Biology tapped (landscape, as the library tests).
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAppearance", "light", "-editorPreferences", "<7b7d>", "-NibCoaches", "off",
                                "-NibSeedLibrary", "showcase", "-NibTestHooks", "-NibTabSwitchProbe"]
        app.launch()
        XCTAssertTrue(app.element("notebook.Biology.menu").waitForExistence(timeout: 30), "Biology is not in the library")
        app.element("notebook.Biology").tap()
        XCTAssertTrue(app.element("editor.more").waitForExistence(timeout: 20), "the notebook did not open")
        checkPageAndInk("first open")
        app.terminate()
    }
}
