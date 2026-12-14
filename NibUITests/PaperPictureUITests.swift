import XCTest

/// Instant paper (`PaperPicture`): the picture shown before the tiles must be the tiles'
/// own pixels, so nothing moves or changes when they take over.
/// - Tiles only (`-NibPaperPictureOff`) against picture only (`-NibPaperPictureOnly`), the same notebook at the fit,
///   light and dark: no pixel below the status bar differs by more than 1 level of 255. Exactly 0 is not reachable:
///   Core Animation stretches the tiled layer's whole-point content over fractional bounds, tile texture by tile
///   texture, and rounds a few ruling rows 1 level differently from one stretched picture (simulator:
///   9220 pixels at 1 level on 6 rows, none above).
/// - Takeover: tiles held 3 s (`-NibSlowTiles 3`), a shot while only the picture shows and one after the tiles
///   landed: none above 1 level. The old logic in the same build shows the paper colour without ruling in the first
///   shot (the check must see the difference it is meant to catch).
/// PNGs go to `TEST_RUNNER_NIB_PAPER_OUT` when set.
@MainActor
final class PaperPictureUITests: XCTestCase {
    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
    }

    func testPictureEqualsTilesLight() { pictureEqualsTiles("light") }
    func testPictureEqualsTilesDark() { pictureEqualsTiles("dark") }

    func testSlowTilesTakeOverUnchanged() {
        let new = takeover(old: false)
        XCTAssertEqual(new.diff, 0, "the picture differs from the tiles that replaced it in \(new.diff) pixels")
        let old = takeover(old: true)
        XCTAssertGreaterThan(old.diff, 500, "old logic: the first shot should miss the ruling (\(old.diff) pixels)")
    }

    private func pictureEqualsTiles(_ appearance: String) {
        let tiles = shot(appearance, ["-NibPaperPictureOff", "YES"], wait: 4, name: "tiles-\(appearance)")
        let picture = shot(appearance, ["-NibPaperPictureOnly", "YES"], wait: 4, name: "picture-\(appearance)")
        let d = Self.diff(tiles, picture)
        XCTAssertEqual(d, 0, "\(appearance): picture only and tiles only differ in \(d) pixels")
    }

    private func takeover(old: Bool) -> (diff: Int, first: XCUIScreenshot) {
        let app = launch("light", ["-NibSlowTiles", "3"] + (old ? ["-NibPaperPictureOff", "YES"] : []))
        Thread.sleep(forTimeInterval: 1.0)
        let first = XCUIScreen.main.screenshot()
        // Six tiles at 3 s each on CATiledLayer's few threads: all landed well before 13 s.
        Thread.sleep(forTimeInterval: 12)
        let last = XCUIScreen.main.screenshot()
        save(first, "takeover-\(old ? "old" : "new")-1s")
        save(last, "takeover-\(old ? "old" : "new")-13s")
        app.terminate()
        return (Self.diff(first, last), first)
    }

    private func launch(_ appearance: String, _ extra: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "paperpic-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                               "-NibAppearance", appearance, "-AppleLocale", "en_US", "-AppleLanguages", "(en)",
                               "-editorPreferences", "<7b7d>", "-NibCoaches", "off",
                               "-NibOpenNotebook", "Biology"] + extra
        app.launch()
        XCTAssertTrue(app.buttons["tool.writing"].waitForExistence(timeout: 30), "editor did not open")
        // The page itself (slots built), not only the bar: under load the open takes seconds.
        XCTAssertTrue(app.descendants(matching: .any)["canvas.0"].waitForExistence(timeout: 60), "page did not show")
        return app
    }

    private func shot(_ appearance: String, _ extra: [String], wait: TimeInterval, name: String) -> XCUIScreenshot {
        let app = launch(appearance, extra)
        Thread.sleep(forTimeInterval: wait)
        let s = XCUIScreen.main.screenshot()
        save(s, name)
        app.terminate()
        return s
    }

    private func save(_ s: XCUIScreenshot, _ name: String) {
        let a = XCTAttachment(screenshot: s)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        if let dir = ProcessInfo.processInfo.environment["NIB_PAPER_OUT"], !dir.isEmpty {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? s.pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
        }
    }

    /// Pixels that differ by more than `tolerance` levels in any channel, below the status bar (its clock changes).
    static func diff(_ a: XCUIScreenshot, _ b: XCUIScreenshot, tolerance: Int = 1) -> Int {
        guard let x = rgba(a), let y = rgba(b), x.w == y.w, x.h == y.h else { return Int.max }
        let skipRows = Int(Double(x.h) * 0.035)
        var n = 0
        for row in skipRows..<x.h {
            let o = row * x.w * 4
            for i in stride(from: o, to: o + x.w * 4, by: 4)
            where abs(Int(x.p[i]) - Int(y.p[i])) > tolerance || abs(Int(x.p[i + 1]) - Int(y.p[i + 1])) > tolerance
                || abs(Int(x.p[i + 2]) - Int(y.p[i + 2])) > tolerance { n += 1 }
        }
        return n
    }

    private static func rgba(_ s: XCUIScreenshot) -> (p: [UInt8], w: Int, h: Int)? {
        guard let image = s.image.cgImage else { return nil }
        let w = image.width, h = image.height
        var p = [UInt8](repeating: 0, count: w * h * 4)
        let ok = p.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? (p, w, h) : nil
    }
}
