import XCTest

/// With Scrolling Direction = Vertical, a drag that starts mostly vertical stays on
/// the vertical axis (through its deceleration) on a page zoomed wider than the screen; a drag that
/// starts sideways moves freely in both axes, like Preview on a PDF.
/// Pencil Only is on (`-NibPencilOnly`), so one finger scrolls (XCUITest cannot drag two fingers).
@MainActor
final class ScrollAxisLockUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    /// Opens Biology zoomed to 3 times fit (wider than the screen); `preferences` is the editor
    /// preferences JSON (`{}` keeps Scrolling Direction = Vertical).
    private func launch(preferences: String = "{}", zoom: String = "3") {
        app = XCUIApplication()
        let hex = preferences.utf8.map { String(format: "%02x", $0) }.joined()
        app.launchArguments = ["-NibStorageRoot", "w12a-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                               "-NibAppearance", "dark", "-NibOpenNotebook", "Biology", "-NibTestHooks",
                               "-NibPencilOnly", "-NibStartZoom", zoom, "-editorPreferences", "<\(hex)>",
                               "-NibCoaches", "off"]
        app.launch()
        XCTAssertTrue(app.element("canvas.0").waitForExistence(timeout: 25), "the notebook did not open")
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 10))
        settle(1.5)
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private var status: String {
        app.element("debug.refresh").tap()
        return (app.element("debug.status").value as? String) ?? ""
    }

    private func value(_ key: String, in s: String) -> String {
        guard let r = s.range(of: "\(key)=") else { return "" }
        return String(s[r.upperBound...].prefix { $0 != ";" })
    }

    /// The page stack's content offset and the last drag's axis, after any deceleration settles.
    private func offset() -> (x: CGFloat, y: CGFloat, axis: String) {
        settle(2.5)
        let s = status
        let v = value("off", in: s).split(separator: ",").compactMap { Double($0) }
        XCTAssertEqual(v.count, 2, "no offset in the status: \(s)")
        return (CGFloat(v.first ?? 0), CGFloat(v.last ?? 0), value("axis", in: s))
    }

    /// A one-finger drag between two normalized window points, released while moving (it decelerates).
    private func drag(from a: CGVector, to b: CGVector, velocity: XCUIGestureVelocity) {
        let window = app.windows.firstMatch
        window.coordinate(withNormalizedOffset: a)
            .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: b),
                   withVelocity: velocity, thenHoldForDuration: 0)
    }

    func testVerticalStartStaysVerticalAndSidewaysStartIsFree() {
        launch()
        let s = status
        let zoom = CGFloat(Double(value("zoom", in: s)) ?? 0)
        let fitw = CGFloat(Double(value("fitw", in: s)) ?? 0)
        XCTAssertGreaterThan(zoom, fitw * 1.2, "the page should be zoomed wider than the screen: \(s)")
        let window = app.windows.firstMatch.frame
        XCTAssertGreaterThan(app.element("canvas.0").frame.width, window.width + 200)

        // 1. Up the page with a 14 degree sideways drift, released fast: x must not move at all,
        //    neither while the finger moves nor while it decelerates.
        let start = offset()
        drag(from: CGVector(dx: 0.45, dy: 0.8), to: CGVector(dx: 0.53, dy: 0.35), velocity: .fast)
        let held = offset()
        XCTAssertEqual(held.axis, "v", "a vertical start was not held vertical")
        XCTAssertEqual(held.x, start.x, accuracy: 0.5, "a vertical-start drag drifted sideways")
        XCTAssertGreaterThan(held.y - start.y, 150, "the vertical drag did not scroll down the page")

        // The same drift the other way, scrolling back up, slowly.
        drag(from: CGVector(dx: 0.55, dy: 0.3), to: CGVector(dx: 0.47, dy: 0.7), velocity: .slow)
        let back = offset()
        XCTAssertEqual(back.axis, "v")
        XCTAssertEqual(back.x, start.x, accuracy: 0.5, "a slow vertical-start drag drifted sideways")
        XCTAssertLessThan(back.y, held.y - 100, "the vertical drag did not scroll up")

        // 2. A sideways start (70 degrees off vertical) follows the finger on both axes.
        drag(from: CGVector(dx: 0.65, dy: 0.6), to: CGVector(dx: 0.35, dy: 0.45), velocity: .slow)
        let free = offset()
        XCTAssertEqual(free.axis, "free", "a sideways start was held")
        XCTAssertGreaterThan(abs(free.x - back.x), 80, "a sideways-start drag did not move sideways")
        XCTAssertGreaterThan(abs(free.y - back.y), 40, "a sideways-start drag did not move vertically")

        // 3. The lock is per drag: the next vertical start is held at the new x.
        drag(from: CGVector(dx: 0.5, dy: 0.75), to: CGVector(dx: 0.56, dy: 0.4), velocity: .fast)
        let again = offset()
        XCTAssertEqual(again.axis, "v")
        XCTAssertEqual(again.x, free.x, accuracy: 0.5, "the second vertical-start drag drifted sideways")
        XCTAssertGreaterThan(again.y - free.y, 100)
    }

    private func command(_ text: String) -> String {
        let field = app.element("debug.cmd")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let answer = app.element("debug.answer")
        let before = (answer.value as? String) ?? ""
        field.tap()
        field.typeText(text + "\n")
        let end = Date().addingTimeInterval(3)
        while ((answer.value as? String) ?? "") == before, Date() < end { settle(0.1) }
        return (answer.value as? String) ?? ""
    }

    /// Side by side, a page landing (Add Page) runs on Nib's landing curve frame by frame, as in vertical
    /// scrolling, not UIKit's fixed 0.3 s `setContentOffset(animated:)` (blank pages on the way).
    func testHorizontalLandingRunsFrameByFrame() {
        launch(preferences: #"{"scrollDirection":"horizontal"}"#, zoom: "1")
        XCTAssertEqual(value("page", in: status), "0")
        _ = command("probe landlog")
        _ = command("addpage")
        settle(1.5)
        let frames = command("probe landlog?").components(separatedBy: " | ").compactMap { line -> (t: Double, x: Double)? in
            let p = line.split(separator: " ")
            guard p.count == 2, let t = Double(p[0]), let x = p[1].split(separator: ",").first.flatMap({ Double($0) }) else { return nil }
            return (t, x)
        }
        let s = status
        print("[land] horizontal frames \(frames.count) x \(frames.map { String(format: "%.0f", $0.x) }.joined(separator: " ")) span \(String(format: "%.3f", (frames.last?.t ?? 0) - (frames.first?.t ?? 0))) s; page \(value("page", in: s))")
        XCTAssertEqual(value("page", in: s), "1", "the landing did not reach the new page")
        XCTAssertGreaterThanOrEqual(frames.count, 5, "the landing did not run frame by frame")
        XCTAssertTrue(zip(frames, frames.dropFirst()).allSatisfy { $1.x >= $0.x - 0.5 }, "the landing went back on the way")
        XCTAssertLessThan((frames.last?.t ?? 9) - (frames.first?.t ?? 0), 0.25, "the landing took longer than its 0.15 s")
    }

    /// Horizontal Scrolling Direction is untouched: no axis decision is made, a swipe at the fit
    /// zoom still turns one page, and a zoomed vertical-start drag still drifts with the finger.
    func testHorizontalScrollingDirectionUnchanged() {
        launch(preferences: #"{"scrollDirection":"horizontal"}"#, zoom: "1")
        XCTAssertGreaterThan(Int(value("pages", in: status)) ?? 0, 1, "Biology needs two pages")
        XCTAssertEqual(value("page", in: status), "0")
        // A short flick (about 240 pt, under half a page): one page on, as before. (A long
        // fast swipe turns one page too: PageSwipeAndCoachFlagsUITests.testLongFastSwipeTurnsOnePage.)
        drag(from: CGVector(dx: 0.62, dy: 0.5), to: CGVector(dx: 0.42, dy: 0.51), velocity: .fast)
        let turned = offset()
        XCTAssertEqual(value("page", in: status), "1", "a swipe did not turn the page")
        XCTAssertEqual(turned.axis, "-", "horizontal scrolling made an axis decision")
        // Zoomed in, a vertical-start drag with a sideways drift still moves sideways (no lock here).
        app.terminate()
        launch(preferences: #"{"scrollDirection":"horizontal"}"#, zoom: "3")
        let start = offset()
        drag(from: CGVector(dx: 0.45, dy: 0.8), to: CGVector(dx: 0.55, dy: 0.35), velocity: .slow)
        let moved = offset()
        XCTAssertEqual(moved.axis, "-")
        XCTAssertGreaterThan(abs(moved.x - start.x), 40, "horizontal mode lost its free pan")
        XCTAssertGreaterThan(abs(moved.y - start.y), 150)
    }
}
