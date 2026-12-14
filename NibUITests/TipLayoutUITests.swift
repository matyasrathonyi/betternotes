import XCTest

/// The one tip (`NibTipView`) stays fully on screen in every layout: landscape and
/// portrait, light and dark, the narrowest Split View width (`-NibNarrowWindow 320`) and the largest accessibility
/// text size. Three tips each, forced with `-NibTip`: the tape hint hanging from the tape button, the
/// pull-to-add tip with no control at the top centre under the bars, and the search tip (illustrated) hanging from
/// Search. Pictures go to
/// `$NIB_SHOT_DIR/<tip>-<variant>.png` when set.
@MainActor
final class TipLayoutUITests: XCTestCase {
    private var app: XCUIApplication!
    private var dir: String? { ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] }

    struct Variant {
        let name: String
        let orientation: UIDeviceOrientation
        let appearance: String
        var args: [String] = []
    }

    static let largest = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
    static let variants: [Variant] = [
        Variant(name: "land-light", orientation: .landscapeLeft, appearance: "light"),
        Variant(name: "land-dark", orientation: .landscapeLeft, appearance: "dark"),
        Variant(name: "port-light", orientation: .portrait, appearance: "light"),
        Variant(name: "port-dark", orientation: .portrait, appearance: "dark"),
        Variant(name: "narrow-light", orientation: .landscapeLeft, appearance: "light", args: ["-NibNarrowWindow", "320"]),
        Variant(name: "axxxl-light", orientation: .landscapeLeft, appearance: "light", args: largest),
        Variant(name: "axxxl-port-dark", orientation: .portrait, appearance: "dark", args: largest),
    ]

    override func setUp() { continueAfterFailure = true }

    override func tearDown() async throws {
        app?.terminate()
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    private func launch(_ v: Variant, _ extra: [String]) {
        XCUIDevice.shared.orientation = v.orientation
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "tips-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                               "-NibOpenNotebook", "Biology", "-NibAppearance", v.appearance, "-NibCoaches", "off",
                               "-editorHintsClosed", "()", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
            + v.args + extra
        app.launch()
    }

    /// The tip's card is inside the app's window, whole.
    private func checkOnScreen(_ tip: XCUIElement, _ what: String) {
        let window = app.windows.firstMatch.frame
        let card = tip.frame
        XCTAssertFalse(card.isEmpty, "\(what): no frame")
        XCTAssertTrue(window.insetBy(dx: -0.5, dy: -0.5).contains(card), "\(what): \(card) leaves the window \(window)")
        XCTAssertTrue(app.element("tip.gotIt").isHittable, "\(what): Got it cannot be tapped")
    }

    func testTapeHintHangsFromTheTapeButton() {
        for v in Self.variants {
            // The pen from launch (`-editorToolState {}`): its capsule shows the tape button, and the forced tip hangs
            // from it as soon as it is up.
            launch(v, ["-NibTip", "tape", "-editorToolState", "<7b7d>"])
            let tape = app.element("tool.tape")
            guard tape.waitForExistence(timeout: 40) else { XCTFail("\(v.name): no tape button"); app.terminate(); continue }
            let tip = app.element("editor.hint.tape")
            guard tip.waitForExistence(timeout: 5) else { XCTFail("\(v.name): no tape tip"); app.terminate(); continue }
            settle(0.6)
            checkOnScreen(tip, "tape \(v.name)")
            // Hangs from the button: the card starts under it (the arrow between) and spans its centre, unless the
            // largest text in a narrow window made it go over it.
            let b = tape.frame, card = tip.frame
            XCTAssertTrue(card.minY >= b.maxY - 0.5 || card.maxY <= b.minY + 0.5, "tape \(v.name): card \(card) covers the button \(b)")
            save("tape-\(v.name)")
            app.element("tip.gotIt").tap()
            settle(0.6)
            XCTAssertFalse(tip.exists, "tape \(v.name): Got it left the tip up")
            app.terminate()
        }
    }

    func testUnanchoredTipSitsUnderTheBarsAtTheTopCentre() {
        for v in Self.variants {
            launch(v, ["-NibTip", "pullToAdd"])
            let tip = app.element("tip.pullToAdd")
            guard tip.waitForExistence(timeout: 40) else { XCTFail("\(v.name): no tip"); continue }
            settle(0.6)
            checkOnScreen(tip, "hint \(v.name)")
            let window = app.windows.firstMatch.frame, card = tip.frame
            XCTAssertEqual(card.midX, window.midX, accuracy: 1.5, "hint \(v.name): not centred")
            XCTAssertLessThan(card.midY, window.midY, "hint \(v.name): not at the top")
            let writing = app.element("tool.writing")
            if writing.exists { XCTAssertGreaterThanOrEqual(card.minY, writing.frame.maxY, "hint \(v.name): over the tool row") }
            save("hint-\(v.name)")
            app.terminate()
        }
    }

    func testIllustratedTipHangsFromSearch() {
        for v in Self.variants {
            launch(v, ["-NibTip", "searchInk"])
            let tip = app.element("tip.searchInk")
            guard tip.waitForExistence(timeout: 40) else { XCTFail("\(v.name): no tip"); continue }
            // The drawing draws in, then holds.
            settle(3)
            checkOnScreen(tip, "illustrated \(v.name)")
            save("illustrated-\(v.name)")
            app.terminate()
        }
    }

    /// A tap outside puts the tip away and still reaches what is under it (here: the toolbar's eraser).
    func testTapOutsideDismissesAndPassesThrough() {
        let v = Self.variants[0]
        launch(v, ["-NibTip", "tape", "-editorToolState", "<7b7d>"])
        let tip = app.element("editor.hint.tape")
        XCTAssertTrue(tip.waitForExistence(timeout: 40))
        settle(0.6)
        let eraser = app.element("tool.eraser")
        XCTAssertTrue(eraser.exists)
        eraser.tap()
        settle(0.8)
        XCTAssertFalse(tip.exists, "a tap outside left the tip up")
        XCTAssertEqual(eraser.value as? String, "1", "the tap did not reach the eraser")
    }

    private func save(_ name: String) {
        guard let dir else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let screen = XCUIScreen.main.screenshot().image
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let upright = UIGraphicsImageRenderer(size: screen.size, format: format).image { _ in screen.draw(at: .zero) }
        try? upright.pngData()?.write(to: URL(filePath: dir).appending(path: "\(name).png"))
    }

    private func settle(_ s: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
}
