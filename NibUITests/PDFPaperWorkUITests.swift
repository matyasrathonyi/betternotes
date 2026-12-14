import XCTest
import QuartzCore
import CoreGraphics

/// Battery use, PDF paper. Counts how often a PDF page's paper is rasterised while reading: the
/// low-resolution preview, the whole-page picture (`PaperPicture`) and the tiles (`PaperTiledLayer`), with their pixels
/// and thread CPU (debug command `paperwork`), while scrolling 40 pages down a seeded bench PDF and back, at reading
/// speed (two-finger drags under the fast-scroll threshold). Arms run in one job, a fresh launch each, and the page at
/// rest is compared between arms.
///
/// Environment (passed with the TEST_RUNNER_ prefix):
/// - `PAPERWORK_ARMS`: comma-separated arms `<old|new>-<images|text>-<p|l>`, for example
///   `old-images-p,new-images-p,new-images-p,old-images-p`. `new` launches with `-NibPaperPictureStandsIn YES`. Skipped when unset.
/// - `PAPERWORK_PAGES`: pages to scroll down before turning back (default 40).
/// - `PAPERWORK_MARK`: a file written while an arm scrolls (for a profiler), removed after.
/// - `PAPERWORK_SHOTS`: a folder for the rest screenshots.
/// - `PAPERWORK_GRID=1`: runs `testTiledLayerGrid` (which whole points a tiled layer draws for fractional bounds).
@MainActor
final class PDFPaperWorkUITests: XCTestCase {
    var app: XCUIApplication!
    private var root = ""
    private var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() async throws {
        continueAfterFailure = true
        // Measuring runs, not gates (not in regular runs): only when asked for.
        if name.contains("Grid") {
            guard env["PAPERWORK_GRID"] != nil else { throw XCTSkip("set TEST_RUNNER_PAPERWORK_GRID=1 to run") }
        } else {
            guard env["PAPERWORK_ARMS"] != nil else { throw XCTSkip("set TEST_RUNNER_PAPERWORK_ARMS to run") }
        }
    }

    override func tearDown() async throws {
        guard let app else { return }   // skipped: nothing launched, nothing to put back
        app.terminate()
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    func testPaperWorkWhileReading() throws {
        let arms = (env["PAPERWORK_ARMS"] ?? "").split(separator: ",").map(String.init)
        let pages = Int(env["PAPERWORK_PAGES"] ?? "") ?? 40
        var rest: [String: CGImage] = [:]
        var rasters: [String: [Int]] = [:]
        // One test library for the job, seeded once: writing the bench PDFs keeps the app too busy to answer UI queries
        // for a minute or more, so the arms launch into the seeded library afterwards.
        root = "paperwork-\(UUID().uuidString.prefix(8))"
        let seed = XCUIApplication()
        seed.launchArguments = ["-NibCoaches", "off", "-NibBenchSeed", "-NibStorageRoot", root]
        seed.launch()
        settle(Double(env["PAPERWORK_SEED_WAIT"] ?? "") ?? 150)
        seed.terminate()
        for (i, arm) in arms.enumerated() {
            let parts = arm.split(separator: "-").map(String.init)
            guard parts.count == 3 else { XCTFail("bad arm \(arm)"); continue }
            let old = parts[0] == "old", doc = parts[1] == "text" ? "Nib bench text" : "Nib bench images"
            let portrait = parts[2] == "p"
            XCUIDevice.shared.orientation = portrait ? .portrait : .landscapeLeft
            launch(old: old, doc: doc)
            // Previews of every page are drawn once per notebook in the background: let them finish first.
            let warmEnd = Date().addingTimeInterval(180)
            var previews = command("previews?")
            while !previews.contains("toDraw=0;"), Date() < warmEnd { settle(2); previews = command("previews?") }
            print("[paperwork] arm \(i) \(arm) warm: \(previews)")
            _ = command("scroll top")
            settle(3)
            _ = command("paperwork reset")
            _ = command("scrollwork reset")
            if let mark = env["PAPERWORK_MARK"] { FileManager.default.createFile(atPath: mark, contents: Data("\(arm)\n".utf8)) }
            let t0 = Date()
            let w = app.windows.firstMatch.frame
            var drags = 0
            // Down until the current page is `pages`, then back to the first.
            while Self.value("page", in: command("paperwork")) ?? 0 < pages, drags < 200 {
                try drag(dy: -600, in: w)
                drags += 1
            }
            settle(2)
            let down = command("paperwork")
            print("[paperwork] arm \(i) \(arm) down drags=\(drags) seconds=\(String(format: "%.1f", Date().timeIntervalSince(t0))) \(down)")
            let t1 = Date()
            var back = 0
            while Self.value("page", in: command("paperwork")) ?? 0 > 0, back < 200 {
                try drag(dy: 600, in: w)
                back += 1
            }
            settle(2)
            if let mark = env["PAPERWORK_MARK"] { try? FileManager.default.removeItem(atPath: mark) }
            let total = command("paperwork")
            print("[paperwork] arm \(i) \(arm) total drags=\(drags + back) seconds=\(String(format: "%.1f", Date().timeIntervalSince(t0))) back=\(String(format: "%.1f", Date().timeIntervalSince(t1))) \(total)")
            // Sharp rasterisations of the paper while reading: whole-page pictures plus tiles.
            rasters[parts[0], default: []].append((Self.value("pictures", in: total) ?? 0) + (Self.value("tiles", in: total) ?? 0))
            print("[paperwork] arm \(i) \(arm) scrollwork: \(command("scrollwork"))")
            print("[paperwork] arm \(i) \(arm) scrollblank: \(command("scrollblank?"))")
            // At rest on a fixed spot: the same pixels in every arm.
            _ = command("scroll place 3 0.2")
            settle(4)
            let shot = XCUIScreen.main.screenshot()
            let a = XCTAttachment(screenshot: shot)
            a.name = "rest-\(i)-\(arm)"
            a.lifetime = .keepAlways
            add(a)
            if let dir = env["PAPERWORK_SHOTS"] {
                try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                try? shot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appending(path: "rest-\(i)-\(arm).png"))
            }
            let restKey = parts[1] + "-" + parts[2]
            if let img = shot.image.cgImage {
                if let first = rest[restKey] {
                    let d = Self.seamDifference(first, img)
                    print("[paperwork] rest \(arm) against the first \(restKey) arm: \(d)")
                    // Old against new: the picture has no tile seams, so the page differs from the tiles along the
                    // seams (first runs: about 0.05 percent of page pixels over 1 level, nearly all on two
                    // seam columns and rows); elsewhere at most 1 level but for a few pixels.
                    XCTAssertLessThan(d.over1Share, 0.001, "\(arm): \(d)")
                    XCTAssertLessThan(d.offSeamOver2, 100, "\(arm): \(d)")
                } else {
                    rest[restKey] = img
                }
            }
            print("[paperwork] arm \(i) \(arm) at rest: \(command("paperwork")) paper: \(command("probe paper?"))")
            // A pinch in, a rest (the bake: fresh tiles at the new scale over the old paper), a pinch back out: the
            // paper gap watch must stay quiet both ways (`probe gap?`).
            let w2 = app.windows.firstMatch.frame
            try pinch(spread: true, in: w2)
            settle(2.5)
            print("[paperwork] arm \(i) \(arm) zoomed: \(command("probe paper?"))")
            try pinch(spread: false, in: w2)
            settle(2.5)
            print("[paperwork] arm \(i) \(arm) gap: \(command("probe gap?"))")
            app.terminate()
        }
        // The picture stands in for the tiles: the new path rasterises each page's paper about once, the old one about
        // twice (picture plus tiles), so the new arms must be well under the old ones.
        if let o = rasters["old"], let n = rasters["new"], !o.isEmpty, !n.isEmpty {
            let oldMean = Double(o.reduce(0, +)) / Double(o.count), newMean = Double(n.reduce(0, +)) / Double(n.count)
            print("[paperwork] sharp rasterisations per arm: old \(o), new \(n)")
            XCTAssertLessThan(newMean, oldMean * 0.7, "new should rasterise well under the old: old \(o), new \(n)")
        }
    }

    /// Which whole points a tiled layer draws for fractional bounds (`paperwork grid`), for the picture's size rule.
    func testTiledLayerGrid() throws {
        root = "paperwork-grid-\(UUID().uuidString.prefix(8))"
        XCUIDevice.shared.orientation = .portrait
        launch(old: false, doc: "Grid probe")
        _ = command("paperwork grid")
        settle(1.5)
        print("[paperwork] \(command("paperwork grid?"))")
    }

    struct SeamDifference: CustomStringConvertible {
        var over1 = 0, total = 0, maxDiff = 0, offSeamOver2 = 0, seamColumns: [Int] = [], seamRows: [Int] = []
        var over1Share: Double { total > 0 ? Double(over1) / Double(total) : 1 }
        var description: String {
            String(format: "max %d, %d of %d pixels over 1 level (%.3f%%), seam columns %@, rows %@, %d over 2 levels elsewhere", maxDiff, over1, total,
                   over1Share * 100, seamColumns.map(String.init).joined(separator: " "),
                   seamRows.map(String.init).joined(separator: " "), offSeamOver2)
        }
    }

    /// Pixel difference over the pages (the region `ScrollEnergyUITests.difference` uses): pixels over 1 level, and the
    /// pixels over 2 levels outside the columns and rows that hold most of the larger ones (tile seams).
    static func seamDifference(_ a: CGImage, _ b: CGImage) -> SeamDifference {
        guard a.width == b.width, a.height == b.height else { return SeamDifference(over1: 1, total: 1, maxDiff: 255, offSeamOver2: 1) }
        func pixels(_ img: CGImage) -> [UInt8] {
            var buf = [UInt8](repeating: 0, count: img.width * img.height * 4)
            let ctx = CGContext(data: &buf, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: img.width * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            ctx?.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
            return buf
        }
        let pa = pixels(a), pb = pixels(b), w = a.width
        let x0 = w / 25, x1 = w * 4 / 5, y0 = a.height * 12 / 100, y1 = a.height * 99 / 100
        var r = SeamDifference()
        var diffs = [Int](repeating: 0, count: (y1 - y0) * (x1 - x0))
        var columns: [Int: Int] = [:], rows: [Int: Int] = [:]
        for y in y0..<y1 {
            for x in x0..<x1 {
                let o = (y * w + x) * 4
                var m = 0
                for c in 0..<3 { m = max(m, abs(Int(pa[o + c]) - Int(pb[o + c]))) }
                diffs[(y - y0) * (x1 - x0) + x - x0] = m
                r.total += 1
                if m > 1 { r.over1 += 1 }
                if m > 2 { columns[x, default: 0] += 1; rows[y, default: 0] += 1 }
                r.maxDiff = max(r.maxDiff, m)
            }
        }
        // Columns and rows (with their neighbours) holding at least 20 of the larger differences: tile seams.
        r.seamColumns = columns.filter { $0.value >= 20 }.map(\.key).sorted()
        r.seamRows = rows.filter { $0.value >= 20 }.map(\.key).sorted()
        let nearX = Set(r.seamColumns.flatMap { [$0 - 1, $0, $0 + 1] }), nearY = Set(r.seamRows.flatMap { [$0 - 1, $0, $0 + 1] })
        for y in y0..<y1 where !nearY.contains(y) {
            for x in x0..<x1 where !nearX.contains(x) && diffs[(y - y0) * (x1 - x0) + x - x0] > 2 { r.offSeamOver2 += 1 }
        }
        return r
    }

    static func value(_ key: String, in line: String) -> Int? {
        guard let r = line.range(of: ";" + key + "=") ?? (line.hasPrefix(key + "=") ? line.range(of: key + "=") : nil) else { return nil }
        return Int(line[r.upperBound...].prefix { $0.isNumber })
    }

    /// Two fingers 80 pt apart moving `dy` over 0.8 s (about 750 pt/s, under the fast-scroll threshold of one visible
    /// height a second in either orientation), lifted while moving, then 0.4 s for the scroll to coast.
    private func drag(dy: Double, in w: CGRect) throws {
        let p = CGPoint(x: w.midX, y: w.midY - dy / 2)
        func path(_ x: Double) -> MultiTouch.Path {
            var steps: [MultiTouch.Step] = [.init(point: CGPoint(x: p.x + x, y: p.y), time: 0)]
            for i in 1...40 {
                let t = Double(i) / 40
                steps.append(.init(point: CGPoint(x: p.x + x, y: p.y + dy * t), time: 0.05 + 0.8 * t))
            }
            return .init(steps: steps, liftAt: 0.851)
        }
        PathGesture.window = w
        try MultiTouch.perform([path(-40), path(40)], orientation: w.width > w.height ? .landscapeRight : .portrait)
        settle(0.4)
    }

    /// Two fingers moving apart (in) or together (out) by 300 pt each over 0.5 s around the window's middle.
    private func pinch(spread: Bool, in w: CGRect) throws {
        func path(_ side: Double) -> MultiTouch.Path {
            let near = 60.0, far = 360.0
            let a = spread ? near : far, b = spread ? far : near
            var steps: [MultiTouch.Step] = [.init(point: CGPoint(x: w.midX, y: w.midY + side * a), time: 0)]
            for i in 1...30 {
                let t = Double(i) / 30
                steps.append(.init(point: CGPoint(x: w.midX, y: w.midY + side * (a + (b - a) * t)), time: 0.05 + 0.5 * t))
            }
            return .init(steps: steps, liftAt: 0.7)
        }
        PathGesture.window = w
        try MultiTouch.perform([path(-1), path(1)], orientation: w.width > w.height ? .landscapeRight : .portrait)
    }

    private func launch(old: Bool, doc: String) {
        app = XCUIApplication()
        app.launchArguments += ["-NibTestHooks", "-NibCoaches", "off", "-NibNoPalmFilter", "-editorPreferences", "<7b7d>",
                                "-editorToolState", "<7b7d>", "-NibPencilOnly",
                                "-NibStorageRoot", root, "-NibOpenNotebook", doc]
        if !old { app.launchArguments += ["-NibPaperPictureStandsIn", "YES"] }
        if let extra = env["PAPERWORK_ARGS"] { app.launchArguments += extra.split(separator: " ").map(String.init) }
        app.launch()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 180), "editor open")
        settle(2)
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
