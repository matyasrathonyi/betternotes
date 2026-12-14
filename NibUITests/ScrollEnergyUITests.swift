import XCTest
import QuartzCore
import CoreGraphics

/// Battery use, scroll energy. On the iPad a notebook scroll (a two-finger drag every 2 s) cost about
/// 450 mW more than the same drags in Settings' list. These runs count what one scroll costs the app in the iPad
/// simulator (ink frames, pieces encoded, drawable resizes, commits, paper tiles, main-thread and process CPU, debug
/// command `scrollwork`), old against new code (`-NibScrollInkOld YES`) in one job, and check that the page at rest
/// after a scroll shows the same pixels both ways.
///
/// Environment (passed with the TEST_RUNNER_ prefix):
/// - `SCROLL_ARMS`: comma-separated arms, `old` or `new`, for example `old,new,new,old`. Without it the test is skipped.
/// - `SCROLL_DRAGS`: drags per arm (default 10), one every 2 s, alternating up and down, 500 pt in 0.5 s (the device run).
/// - `SCROLL_PORTRAIT`: `1` (default) portrait as on the device, `0` landscape.
/// - `SCROLL_MARK`: a file the test writes when an arm's drags begin and removes when they end (for a profiler).
@MainActor
final class ScrollEnergyUITests: XCTestCase {
    var app: XCUIApplication!
    private var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() async throws {
        continueAfterFailure = true
        // A measuring run, not a gate: about 4 minutes, so only when asked for (not in regular runs).
        guard env["SCROLL_ARMS"] != nil else { throw XCTSkip("set TEST_RUNNER_SCROLL_ARMS (old,new,new,old) to run") }
        XCUIDevice.shared.orientation = env["SCROLL_PORTRAIT"] == "0" ? .landscapeLeft : .portrait
    }

    override func tearDown() async throws {
        app?.terminate()
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    func testScrollWorkOldAgainstNew() throws {
        let arms = (env["SCROLL_ARMS"] ?? "old,new,new,old").split(separator: ",").map(String.init)
        let drags = Int(env["SCROLL_DRAGS"] ?? "") ?? 10
        var rest: [String: CGImage] = [:]
        var frames: [String: [Int]] = [:]
        for (i, arm) in arms.enumerated() {
            launch(arm)
            for _ in 1..<6 { _ = command("addpage") }
            print("[scrollenergy] \(arm) \(command("injectall 300"))")
            _ = command("scroll top")
            settle(2)
            _ = command("scrollwork reset")
            _ = command("surf reset")
            if let mark = env["SCROLL_MARK"] { FileManager.default.createFile(atPath: mark, contents: Data("\(arm)\n".utf8)) }
            let t0 = Date()
            let w = app.windows.firstMatch.frame
            for n in 0..<drags {
                let tick = t0.addingTimeInterval(Double(n) * 2)
                if tick > Date() { settle(tick.timeIntervalSinceNow) }
                // Down the notebook first (content moves up), then back, as the device run's drags.
                let up = n % 2 == 0
                try drag(from: CGPoint(x: w.midX, y: up ? w.midY + 250 : w.midY - 250), dy: up ? -500 : 500, over: 0.5, in: w)
            }
            settle(max(0, t0.addingTimeInterval(Double(drags) * 2).timeIntervalSinceNow) + 1)
            if let mark = env["SCROLL_MARK"] { try? FileManager.default.removeItem(atPath: mark) }
            let work = command("scrollwork")
            let surf = command("surf")
            if let n = Self.value("cameraFrames", in: work) { frames[arm, default: []].append(n) }
            print("[scrollenergy] arm \(i) \(arm) drags=\(drags) seconds=\(String(format: "%.1f", Date().timeIntervalSince(t0))) \(work)")
            print("[scrollenergy] arm \(i) \(arm) surf: \(surf)")
            // At rest after a deterministic scroll (whole points from the top, as a drag moves the page): the page
            // must look the same both ways.
            _ = command("scroll top")
            settle(1)
            for _ in 0..<14 { _ = command("scroll by 53"); settle(0.15) }
            settle(1.5)
            let shot = XCUIScreen.main.screenshot()
            let a = XCTAttachment(screenshot: shot)
            a.name = "rest-\(i)-\(arm)"
            a.lifetime = .keepAlways
            add(a)
            print("[scrollenergy] arm \(i) \(arm) after steps: \(command("scrollwork"))")
            if let dir = env["SCROLL_SHOTS"] {
                try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                try? shot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appending(path: "rest-\(i)-\(arm).png"))
            }
            if rest[arm] == nil, let img = shot.image.cgImage { rest[arm] = img }
            app.terminate()
        }
        // The scroll's ink frames: the old code draws every visible page on every scroll step; the new one only when
        // the visible part leaves what was drawn.
        if let o = frames["old"], let n = frames["new"], !o.isEmpty, !n.isEmpty {
            let oldMean = Double(o.reduce(0, +)) / Double(o.count), newMean = Double(n.reduce(0, +)) / Double(n.count)
            print("[scrollenergy] camera frames per arm: old \(o), new \(n)")
            XCTAssertLessThan(newMean, oldMean * 0.5, "the new code should draw well under half the scroll frames: old \(o), new \(n)")
        }
        if let old = rest["old"], let new = rest["new"] {
            let d = Self.difference(old, new)
            print("[scrollenergy] rest old vs new: \(d.summary)")
            XCTAssertEqual(d.size, true, "screenshot sizes differ")
            // Same vectors on the same pixel grid: identical but for float rounding at a few antialiased edges (first
            // run: 247 pixels of 2.8 million differ by one level).
            XCTAssertLessThanOrEqual(d.maxDiff, 2, d.summary)
            XCTAssertLessThan(d.changedShare, 0.001, d.summary)
        }
    }

    static func value(_ key: String, in line: String) -> Int? {
        guard let r = line.range(of: key + "=") else { return nil }
        return Int(line[r.upperBound...].prefix { $0.isNumber })
    }

    /// Two fingers 80 pt apart moving `dy` over `d` seconds after a 50 ms touch-down pause (the device run's drag).
    private func drag(from p: CGPoint, dy: Double, over d: Double, in w: CGRect) throws {
        func path(_ x: Double) -> MultiTouch.Path {
            var steps: [MultiTouch.Step] = [.init(point: CGPoint(x: p.x + x, y: p.y), time: 0)]
            for i in 1...30 {
                let t = Double(i) / 30
                steps.append(.init(point: CGPoint(x: p.x + x, y: p.y + dy * t), time: 0.05 + d * t))
            }
            return .init(steps: steps, liftAt: 0.05 + d + 0.001)
        }
        PathGesture.window = w
        try MultiTouch.perform([path(-40), path(40)], orientation: w.width > w.height ? .landscapeRight : .portrait)
    }

    /// Pixel difference of two screenshots over the pages.
    struct Difference {
        var size: Bool
        var maxDiff: Int
        var changed: Int
        var total: Int
        var changedShare: Double { total > 0 ? Double(changed) / Double(total) : 1 }
        var summary: String { "size \(size) max channel diff \(maxDiff), \(changed) of \(total) pixels differ" }
    }

    static func difference(_ a: CGImage, _ b: CGImage) -> Difference {
        guard a.width == b.width, a.height == b.height else { return Difference(size: false, maxDiff: 255, changed: 0, total: 0) }
        func pixels(_ img: CGImage) -> [UInt8] {
            var buf = [UInt8](repeating: 0, count: img.width * img.height * 4)
            let ctx = CGContext(data: &buf, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: img.width * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            ctx?.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
            return buf
        }
        let pa = pixels(a), pb = pixels(b)
        // The pages under the bars, left of the test hooks' status text (which differs between runs).
        let x0 = a.width / 25, x1 = a.width * 4 / 5, y0 = a.height * 12 / 100, y1 = a.height * 99 / 100
        var maxDiff = 0, changed = 0, total = 0
        for y in y0..<y1 {
            for x in x0..<x1 {
                let o = (y * a.width + x) * 4
                var m = 0
                for c in 0..<3 { m = max(m, abs(Int(pa[o + c]) - Int(pb[o + c]))) }
                total += 1
                if m > 0 { changed += 1 }
                maxDiff = max(maxDiff, m)
            }
        }
        return Difference(size: true, maxDiff: maxDiff, changed: changed, total: total)
    }

    private func launch(_ arm: String) {
        app = XCUIApplication()
        app.launchArguments += ["-NibTestHooks", "-NibCoaches", "off", "-NibNoPalmFilter", "-editorPreferences", "<7b7d>",
                                "-editorToolState", "<7b7d>", "-NibPencilOnly", "-NibInjectEngine", "300",
                                "-NibStorageRoot", "scrollenergy-\(UUID().uuidString.prefix(8))"]
        if arm == "old" { app.launchArguments += ["-NibScrollInkOld", "YES"] }
        if let extra = env["SCROLL_ARGS"] { app.launchArguments += extra.split(separator: " ").map(String.init) }
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 30))
        for _ in 0..<3 {
            app.element("library.new").tap()
            if app.element("library.new.notebook").waitForExistence(timeout: 3) || app.buttons["Notebook"].exists { break }
        }
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let name = app.element("newNotebook.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Scroll Energy")
        app.element("newNotebook.template.grid").tap()
        app.setNewNotebookCover(false)
        app.element("newNotebook.create").tap()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 30))
        XCTAssertTrue(app.element("canvas.0").waitForExistence(timeout: 15))
        PathGesture.window = app.windows.firstMatch.frame
        settle(1)
    }

    private func settle(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(max(0, seconds))) }

    private func command(_ text: String) -> String {
        let field = app.element("debug.cmd")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let answer = app.element("debug.answer")
        let before = (answer.value as? String) ?? ""
        field.tap()
        field.typeText(text + "\n")
        let end = Date().addingTimeInterval(5)
        while ((answer.value as? String) ?? "") == before, Date() < end { settle(0.1) }
        return (answer.value as? String) ?? ""
    }
}
