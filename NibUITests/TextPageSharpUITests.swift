import XCTest

/// The page view's text drawn at the screen's pixels at every zoom (it was low resolution
/// and not sharp). Measures glyph edges in real screenshots: along each pixel row of the text, the grey pixels
/// between ink and paper per ink edge. A sharp edge has about one; the old drawing, a 100 % bitmap magnified twice,
/// had about two. The same document at 200 % is shot with the old drawing (`-NibPageRasterOld YES`) and the new one,
/// and the new one is checked against the 100 % page too. With `TEST_RUNNER_NIB_SHOT_DIR=<folder>` the shots are
/// written there.
@MainActor
final class TextPageSharpUITests: XCTestCase {
    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    private struct Edges { var grey = 0, edges = 0; var perEdge: Double { Double(grey) / Double(max(edges, 1)) } }

    /// Opens the mixed sample at `zoom` and measures the middle of the visible text.
    private func measure(zoom: Double, old: Bool, name: String) throws -> Edges {
        let app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", "light", "-NibNewTextDoc", "Sharp \(name)",
                                "-NibTextSample", "mixed", "-NibTextPageView", "YES", "-NibTextPageZoom", "\(zoom)",
                                "-NibPageRasterOld", old ? "YES" : "NO", "-NibCoaches", "off"]
        app.launch()
        let text = app.element("textdoc.text")
        XCTAssertTrue(text.waitForExistence(timeout: 30), "text document did not open")
        XCTAssertTrue(app.element("textdoc.pagecheck").waitForExistence(timeout: 60), "the page view never applied its pages")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let shot = XCUIScreen.main.screenshot()
        if let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] {
            let url = URL(filePath: dir, directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try? shot.pngRepresentation.write(to: url.appending(path: "sharp-\(name).png"))
        }
        let image = try XCTUnwrap(shot.image.cgImage)
        let scale = shot.image.scale
        // The text area's middle: the column of text on the first page, clear of the rows above.
        let f = text.frame
        let region = CGRect(x: f.midX - f.width * 0.25, y: f.minY + f.height * 0.15,
                            width: f.width * 0.5, height: f.height * 0.6)
        let px = CGRect(x: region.minX * scale, y: region.minY * scale, width: region.width * scale,
                        height: region.height * scale).integral
        let edges = Self.edges(image, in: px)
        print("NIB-SHARP \(name): grey \(edges.grey) edges \(edges.edges) per edge \(String(format: "%.3f", edges.perEdge))")
        app.terminate()
        return edges
    }

    /// Ink is dark (< 90), paper light (> 200); grey is between. Counts grey pixels that sit between ink and paper on
    /// a row (an edge's ramp) and the edges themselves.
    private static func edges(_ image: CGImage, in rect: CGRect) -> Edges {
        let w = Int(rect.width), h = Int(rect.height)
        var px = [UInt8](repeating: 0, count: w * h)
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
        ctx.draw(image, in: CGRect(x: -rect.minX, y: rect.maxY - CGFloat(image.height), width: CGFloat(image.width),
                                   height: CGFloat(image.height)))
        var out = Edges()
        for y in 0..<h {
            var x = 0
            while x < w {
                // A ramp: grey pixels between a paper pixel and an ink pixel (either way round).
                guard px[y * w + x] < 90 || px[y * w + x] > 200 else { x += 1; continue }
                let startInk = px[y * w + x] < 90
                var e = x + 1
                while e < w, px[y * w + e] >= 90, px[y * w + e] <= 200 { e += 1 }
                if e < w, (px[y * w + e] < 90) != startInk {
                    out.edges += 1
                    out.grey += e - x - 1
                }
                x = e
            }
        }
        return out
    }

    func testTextIsSharpWhenZoomedIn() throws {
        let reference = try measure(zoom: 1, old: false, name: "100-new")
        let before = try measure(zoom: 2, old: true, name: "200-old")
        let after = try measure(zoom: 2, old: false, name: "200-new")
        XCTAssertGreaterThan(reference.edges, 500, "too little text measured")
        // The old drawing: a magnified bitmap, edges at least half again as soft as the 100 % page.
        XCTAssertGreaterThan(before.perEdge, reference.perEdge * 1.5, "the measure does not see the old soft text")
        // The new one: close to the 100 % page. Glyphs twice as large have curves that cross a pixel row at a shallower
        // angle, so a sharp 200 % page still has somewhat longer ramps (measured: 0.91 at 100 %, 1.13 at
        // 200 %, 1.68 with the old drawing).
        XCTAssertLessThan(after.perEdge, reference.perEdge * 1.5, "zoomed text is much softer than at 100 %")
        XCTAssertLessThan(after.perEdge, before.perEdge * 0.75, "zoomed text is not sharper than before")
    }
}
