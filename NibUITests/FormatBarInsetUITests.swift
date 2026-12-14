import XCTest

/// The text document's format bar never covers the document (a fixed strip, the document starts under it):
/// the text view starts below the bar in pageless and page view, portrait and landscape, with the find bar open
/// and with the keyboard up, so text at the top, a find match or the caret is never under it. With a caret in a
/// paragraph or a table cell the bar's controls are enabled (white; in a cell the paragraph-only ones stay disabled);
/// with no focus or the find field they are disabled.
/// With `NIB_SHOT_DIR=<folder>` the screenshots are written there.
@MainActor
final class FormatBarInsetUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
    }

    private var shotDirectory: URL? {
        ProcessInfo.processInfo.environment["NIB_SHOT_DIR"].map { URL(filePath: $0, directoryHint: .isDirectory) }
    }

    private func open(_ title: String, sample: String? = nil, pageView: Bool = false, appearance: String = "light") {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibAnyInput", "-NibAppearance", appearance, "-NibNewTextDoc", title]
        if let sample { app.launchArguments += ["-NibTextSample", sample] }
        app.launchArguments += ["-NibTextPageView", pageView ? "YES" : "NO"]
        app.launch()
        XCTAssertTrue(app.element("textdoc.text").waitForExistence(timeout: 30), "text document did not open")
        XCTAssertTrue(app.element("textdoc.formatbar").waitForExistence(timeout: 10), "no format bar")
        Thread.sleep(forTimeInterval: 1.5)
    }

    /// The brightest pixel inside `rect` (points) of a portrait screenshot, 0 to 255: the bar's icons draw white
    /// (255) when enabled and white at 30 % on the dark bar (about 105) when disabled.
    private func brightest(_ shot: XCUIScreenshot, in rect: CGRect) -> Int {
        guard let cg = shot.image.cgImage else { return -1 }
        let scale = CGFloat(cg.width) / shot.image.size.width
        let r = CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale)
            .insetBy(dx: 24 * scale, dy: 8 * scale).integral
        guard let crop = cg.cropping(to: r) else { return -1 }
        let w = crop.width, h = crop.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return -1 }
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: h))
        var best = 0
        for i in stride(from: 0, to: px.count, by: 4) { best = max(best, min(Int(px[i]), Int(px[i + 1]), Int(px[i + 2]))) }
        return best
    }

    /// Saves the screen and checks the bar sits above the text view; `enabled` is what the bar's controls should be
    /// (read from the pixels in portrait).
    private func check(_ name: String, enabled: Bool) {
        let bar = app.element("textdoc.formatbar").frame
        let text = app.element("textdoc.text").frame
        let shot = XCUIScreen.main.screenshot()
        let portrait = XCUIDevice.shared.orientation == .portrait
        let ink = portrait ? brightest(shot, in: bar) : -1
        let a = XCTAttachment(screenshot: shot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        let line = "\(name): bar \(Int(bar.minY))-\(Int(bar.maxY)) text top \(Int(text.minY)) brightest \(ink)"
        print("NIB-FORMATBAR \(line)")
        if let dir = shotDirectory {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? shot.pngRepresentation.write(to: dir.appending(path: "\(name).png"))
            try? Data((line + "\n").utf8).write(to: dir.appending(path: "\(name).txt"))
        }
        XCTAssertGreaterThanOrEqual(text.minY, bar.maxY - 0.5, "\(name): the bar covers the text view")
        if portrait {
            if enabled { XCTAssertGreaterThan(ink, 230, "\(name): the bar's controls are dim") }
            else { XCTAssertLessThan(ink, 160, "\(name): the bar's controls are not disabled") }
        }
    }

    /// Pageless, portrait: a caret in a paragraph and the text scrolled under where the bar is.
    func testPagelessScrolledWithCaret() {
        open("Formatting sample", sample: "formatting")
        check("pageless-top-nofocus", enabled: false)
        let body = app.element("textdoc.text")
        body.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: 260)).tap()
        Thread.sleep(forTimeInterval: 1)
        body.swipeUp(velocity: .slow)
        Thread.sleep(forTimeInterval: 1)
        check("pageless-scrolled-caret", enabled: true)
    }

    /// The same in dark appearance (the bar's contrast in dark).
    func testPagelessDarkWithCaret() {
        open("Formatting sample", sample: "formatting", appearance: "dark")
        let body = app.element("textdoc.text")
        body.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: 260)).tap()
        Thread.sleep(forTimeInterval: 1)
        body.swipeUp(velocity: .slow)
        Thread.sleep(forTimeInterval: 1)
        check("pageless-dark-scrolled-caret", enabled: true)
    }

    /// Page view, portrait: the top of the first sheet, then a caret in a table cell with the keyboard up.
    func testPageViewTopAndTableCell() {
        open("Cell Biology", pageView: true)
        check("pageview-top-nofocus", enabled: false)
        let body = app.element("textdoc.text")
        body.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: 200)).tap()
        Thread.sleep(forTimeInterval: 1)
        body.swipeUp(velocity: .slow)
        Thread.sleep(forTimeInterval: 1)
        check("pageview-scrolled-caret", enabled: true)
        let cell = app.element("textdoc.table.cell.1.1")
        XCTAssertTrue(cell.waitForExistence(timeout: 10))
        cell.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).tap()
        Thread.sleep(forTimeInterval: 1)
        app.typeText(" and more")
        Thread.sleep(forTimeInterval: 1)
        // Cell formatting: in a cell the bar formats the cell's text, so it is enabled; the controls that
        // only act on paragraphs (paragraph style, spacing, indents, lists, columns, Justify) stay disabled.
        check("pageview-table-cell", enabled: true)
        let bar = app.element("textdoc.formatbar")
        // Bold, italic and underline are on the keyboard's row, not in the bar.
        for id in ["textdoc.font", "textdoc.size.up", "textdoc.align.center"] {
            let b = bar.descendants(matching: .any).matching(identifier: id).firstMatch
            XCTAssertTrue(b.waitForExistence(timeout: 5), "no \(id) in the bar")
            XCTAssertTrue(b.isEnabled, "\(id) is disabled in a table cell")
        }
        for id in ["textdoc.style", "textdoc.spacing", "textdoc.indent.increase", "textdoc.align.justified"] {
            let b = bar.descendants(matching: .any).matching(identifier: id).firstMatch
            XCTAssertTrue(b.waitForExistence(timeout: 5), "no \(id) in the bar")
            XCTAssertFalse(b.isEnabled, "\(id) is enabled in a table cell, where it does nothing")
        }
    }

    /// Landscape: the find bar open on a match in the table, then the caret back in a paragraph.
    func testLandscapeFindMatch() {
        XCUIDevice.shared.orientation = .landscapeLeft
        open("Find Doc")
        let body = app.element("textdoc.text")
        body.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
        Thread.sleep(forTimeInterval: 0.5)
        check("landscape-caret", enabled: true)
        app.typeKey("f", modifierFlags: .command)
        let field = app.searchFields.firstMatch
        if !field.waitForExistence(timeout: 4) {
            app.buttons.matching(identifier: "more").firstMatch.tap()
            let row = app.element("textdoc.more.find")
            XCTAssertTrue(row.waitForExistence(timeout: 5), "no Find and Replace in More")
            row.tap()
        }
        XCTAssertTrue(field.waitForExistence(timeout: 5), "no find bar")
        field.tap()
        field.typeText("organelle")
        Thread.sleep(forTimeInterval: 0.6)
        check("landscape-find-first", enabled: false)
        app.element("find.nextButton").tap()
        app.element("find.nextButton").tap()
        Thread.sleep(forTimeInterval: 0.8)
        check("landscape-find-cell", enabled: false)
        XCUIDevice.shared.orientation = .portrait
    }
}
