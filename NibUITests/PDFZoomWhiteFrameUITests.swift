import XCTest

/// One white frame on a PDF page when zooming out to fit (seen on a device; not reproduced then).
///
/// Repro loop, not a gate: pinches in and out past the fit (so the zoom settles back) on generated PDFs, at several
/// speeds and waits, right after a page turn and with two PDF tabs open, while the runner's caller records the
/// simulator screen (`simctl io recordVideo`); the frames are checked afterwards for a paper area that is blank where
/// its neighbours have content. Also prints the app's `paperGap` events (`probe gap?`).
///
/// Generated PDFs (no private content): `TEST_RUNNER_PDFZOOM_PDF` (text) and
/// `TEST_RUNNER_PDFZOOM_IMAGES`, defaults `/tmp/nib-pdfzoom/text.pdf` and `/tmp/nib-pdfzoom/images.pdf`.
@MainActor
final class PDFZoomWhiteFrameUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testPinchLoopText() throws { try loop(env("PDFZOOM_PDF", "/tmp/nib-pdfzoom/text.pdf"), tag: "text") }

    func testPinchLoopImages() throws { try loop(env("PDFZOOM_IMAGES", "/tmp/nib-pdfzoom/images.pdf"), tag: "images") }

    /// The `paperGap` event fires in a forced case: tiles slowed to 0.5 s each and the watch counting only the tiles
    /// (`probe gap force`), so the bake of a pinch in leaves the visible paper with no drawn tile for several frames.
    /// Without the force the same pinch keeps the old tiles' snapshot and sends nothing.
    func testGapEventFiresWhenPaperGoes() throws {
        let path = env("PDFZOOM_PDF", "/tmp/nib-pdfzoom/text.pdf")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: path), "no PDF at \(path) (tools/bench/makepdf.swift)")
        launch(pdf: path, extra: ["-NibSlowTiles", "0.5"])
        let ready = Date().addingTimeInterval(40)
        while !command("probe paper?").contains("fresh=1.00"), Date() < ready { settle(1) }
        let w = app.windows.firstMatch.frame
        let c = CGPoint(x: w.midX, y: w.midY + 40)
        try pinch(at: c, from: 120, to: 300, over: 0.5)
        settle(3)
        let plain = command("probe gap?")
        _ = command("probe gap force")
        try pinch(at: c, from: 300, to: 120, over: 0.5)
        settle(3)
        let forced = command("probe gap?")
        print("[whiteframe] forced: plain \(plain) | forced \(forced)")
        XCTAssertTrue(plain.contains("events=none"), "a gap without the force: \(plain)")
        XCTAssertTrue(forced.contains("kind=pdf"), "no paperGap event in the forced case: \(forced)")
        XCTAssertTrue(forced.contains("gapFrames="), "no gap frames counted in the forced case: \(forced)")
    }

    /// In a screen recording both white frames were at the bake that ends Nib's own animated zoom (the width snap after a
    /// pinch in, the fit snap after a pinch out). Device logs: the visible page's fresh tiles then had no old tiles' snapshot
    /// and no picture under them. Here a double tap runs that animated zoom (to 2x, then back to the fit) with tiles slowed
    /// to 3 s each, so whatever shows 0.6 s after the bake is the old paper kept for the wait: it must still show the text.
    func testAnimatedZoomBakeKeepsPaper() throws {
        let path = env("PDFZOOM_PDF", "/tmp/nib-pdfzoom/text.pdf")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: path), "no PDF at \(path) (tools/bench/makepdf.swift)")
        launch(pdf: path, extra: ["-NibSlowTiles", "3"])
        _ = command("scroll place 2 0.15")
        func waitCovered() {
            let end = Date().addingTimeInterval(60)
            while !command("probe paper?").contains("fresh=1.00"), Date() < end { settle(1) }
        }
        waitCovered()
        let w = app.windows.firstMatch.frame
        let c = CGPoint(x: w.midX, y: w.midY + 40)
        let band = CGRect(x: w.midX - 200, y: w.minY + w.height * 0.35, width: 400, height: w.height * 0.4)
        let tap = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: c.x, dy: c.y))
        var rows: [String] = []
        for step in ["in", "out"] {
            let before = contentPixels(in: band, save: "\(step)-before")
            tap.doubleTap()
            settle(0.8)
            let kept = contentPixels(in: band, save: "\(step)-kept")
            let probe = command("probe paper?")
            waitCovered()
            let final = contentPixels(in: band, save: "\(step)-final")
            rows.append("\(step): before \(before) kept \(kept) final \(final) | \(probe)")
            XCTAssertGreaterThan(final, 500, "\(step): no text measured once the tiles landed: \(final)")
            XCTAssertGreaterThan(Double(kept), Double(final) * 0.3, "\(step): the paper went blank after the animated zoom's bake: \(probe)")
        }
        print("[whiteframe] animated bake: " + rows.joined(separator: " || "))
    }

    /// Pixels in `rect` (window points) that stand out from the band's median brightness (text on paper).
    private func contentPixels(in rect: CGRect, save: String) -> Int {
        let shot = XCUIScreen.main.screenshot()
        let dir = URL(filePath: "/tmp/whiteframe-shots")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: dir.appending(path: "\(save).png"))
        guard let cg = shot.image.cgImage else { return -1 }
        let w = app.windows.firstMatch.frame
        let k = CGFloat(cg.width) / w.width
        let r = CGRect(x: rect.minX * k, y: rect.minY * k, width: rect.width * k, height: rect.height * k).integral
        guard let crop = cg.cropping(to: r) else { return -1 }
        let cw = crop.width, ch = crop.height
        var px = [UInt8](repeating: 0, count: cw * ch * 4)
        guard let ctx = CGContext(data: &px, width: cw, height: ch, bitsPerComponent: 8, bytesPerRow: cw * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return -1 }
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: cw, height: ch))
        var lum: [Int] = []
        lum.reserveCapacity(cw * ch)
        for i in stride(from: 0, to: px.count, by: 4) { lum.append((Int(px[i]) * 3 + Int(px[i + 1]) * 6 + Int(px[i + 2])) / 10) }
        let median = lum.sorted()[lum.count / 2]
        return lum.filter { abs($0 - median) > 40 }.count
    }

    private func env(_ key: String, _ fallback: String) -> String { ProcessInfo.processInfo.environment[key] ?? fallback }

    private func loop(_ path: String, tag: String) throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: path), "no PDF at \(path) (tools/bench/makepdf.swift)")
        launch(pdf: path)
        _ = command("scroll place 2 0.15")
        settle(2)
        let w = app.windows.firstMatch.frame
        let c = CGPoint(x: w.midX, y: w.midY + 40)
        var cycles = 0
        // In, wait, out past the fit (the pinch goes below the fit and settles back): speeds and waits varied.
        let plan: [(inD: Double, wait: Double, outD: Double)] = [
            (0.6, 1.5, 0.6), (0.3, 0.6, 0.3), (1.0, 0.2, 0.25), (0.25, 1.0, 1.0), (0.45, 0.1, 0.45), (0.6, 2.5, 0.2),
        ]
        for p in plan {
            try pinch(at: c, from: 120, to: 440, over: p.inD)
            settle(p.wait)
            try pinch(at: c, from: 440, to: 70, over: p.outD)
            settle(1.2)
            cycles += 1
        }
        // In twice (to the maximum), then straight out past the fit.
        for _ in 0..<2 {
            try pinch(at: c, from: 120, to: 440, over: 0.4)
            settle(0.5)
            try pinch(at: c, from: 150, to: 330, over: 0.5)
            settle(0.3)
            try pinch(at: c, from: 440, to: 60, over: 0.35)
            settle(1.2)
            cycles += 1
        }
        // Right after a page turn: the next page placed (no animation), then in and out at once.
        for (i, page) in [3, 5, 4, 7].enumerated() {
            _ = command("scroll place \(page) \(i % 2 == 0 ? 0.1 : 0.35)")
            try pinch(at: c, from: 120, to: 440, over: 0.35)
            settle(i % 2 == 0 ? 0.15 : 0.8)
            try pinch(at: c, from: 440, to: 70, over: 0.3)
            settle(1.2)
            cycles += 1
        }
        // Out from a small zoom straight past the fit (the settle back is the whole motion).
        for _ in 0..<3 {
            try pinch(at: c, from: 200, to: 260, over: 0.3)
            settle(0.4)
            try pinch(at: c, from: 300, to: 80, over: 0.3)
            settle(1.2)
            cycles += 1
        }
        // Double tap: Nib's own animated zoom to 2x and back to the fit, baked in the animation's completion (the path
        // of the snap after a pinch, where both white frames in the recording were).
        let tap = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: c.x, dy: c.y))
        for i in 0..<4 {
            tap.doubleTap()
            settle(i % 2 == 0 ? 0.9 : 0.35)
            tap.doubleTap()
            settle(1.2)
            cycles += 1
        }
        print("[whiteframe] \(tag) cycles=\(cycles) gap: \(command("probe gap?"))")
        print("[whiteframe] \(tag) zoom events: \(command("zoomperf?"))")
    }

    // MARK: Helpers

    /// Two fingers on the diagonal around `c`, `from` to `to` points apart, over `d` seconds.
    private func pinch(at c: CGPoint, from: Double, to: Double, over d: Double) throws {
        func path(_ s: Double) -> MultiTouch.Path {
            let k = 0.7071 / 2
            var steps: [MultiTouch.Step] = [.init(point: CGPoint(x: c.x + s * from * k, y: c.y + s * from * k), time: 0)]
            for i in 1...30 {
                let t = Double(i) / 30
                let r = (from + (to - from) * t) * k
                steps.append(.init(point: CGPoint(x: c.x + s * r, y: c.y + s * r), time: 0.05 + d * t))
            }
            return .init(steps: steps, liftAt: d + 0.06)
        }
        PathGesture.window = app.windows.firstMatch.frame
        try MultiTouch.perform([path(-1), path(1)])
    }

    private func launch(pdf: String, extra: [String] = []) {
        app = XCUIApplication()
        app.launchArguments += ["-NibTestHooks", "-NibCoaches", "off", "-NibNoPalmFilter", "-editorPreferences", "<7b7d>",
                                "-editorToolState", "<7b7d>", "-NibPencilOnly",
                                "-NibStorageRoot", "whiteframe-\(UUID().uuidString.prefix(8))", "-NibImportPDF", pdf] + extra
        // Paired runs in one build: `TEST_RUNNER_PDFZOOM_BAKEOLD=1` updates the slots inside the bake, the older way.
        if ProcessInfo.processInfo.environment["PDFZOOM_BAKEOLD"] == "1" { app.launchArguments += ["-NibBakeVisibleOld", "YES"] }
        app.launch()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 60))
        XCTAssertTrue(app.element("canvas.0").waitForExistence(timeout: 30))
        PathGesture.window = app.windows.firstMatch.frame
        settle(2)
    }

    private func settle(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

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
