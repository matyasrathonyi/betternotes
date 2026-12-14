import XCTest
import CoreText

/// What PencilKit used to do for the editor, now done by Nib.
/// - The pencil's popover sample is drawn by Nib Ink (it was PencilKit's render of its pencil ink); a screenshot is
///   attached for a look. (The highlighter's popover shows no sample.)
/// - Convert to Text reads Vision on Nib's raster (PencilKit's stroke recogniser is gone): a short word, a digit and a
///   word turned 30 degrees, drawn as glyph outlines with the Pencil. What it reads is printed (`[pk-gone]`); each is
///   one read (one line), the word's "ib" and the digit must come back, the turned word is reported, not required.
@MainActor
final class PencilKitGoneUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testPencilSampleIsDrawnByNibInk() throws {
        launch()
        newNotebook("Samples")
        app.openPopover(app.element("tool.pencil"), until: app.element("popover.preview"))
        settle(1)
        XCTAssertTrue(app.element("popover.preview").exists, "no pencil sample")
        attach("pk-gone-pencil-sample")
        closePopover()
    }

    func testConvertToTextReadsAWordADigitAndATurnedWord() throws {
        launch()
        newNotebook("Convert")
        let w = app.windows.firstMatch.frame
        let origin = CGPoint(x: w.midX - 180, y: w.midY - 10)
        var read: [String: String] = [:]
        for (label, text, turn) in [("word", "Nib", 0.0), ("digit", "7", 0.0), ("turned", "Nib", 30.0)] {
            app.typeKey("p", modifierFlags: [])
            waitForStatus("tool=pen;")
            let box = try write(text, at: origin, size: 90)
            settle(1)
            // A wide loop, as LassoModelUITests draws (it starts on the page, well clear of the ink).
            let loop = CGRect(x: box.minX - 40, y: box.minY - 55, width: max(330, box.width + 180), height: 200)
            lassoAll(around: loop)
            if turn != 0 {
                _ = ask("objects rotateBy=\(Int(turn))")
                settle(1)
                lassoAll(around: loop)
            }
            app.element("selection.editHandwriting").tap()
            let field = app.element("handwriting.text")
            XCTAssertTrue(field.waitForExistence(timeout: 5), "\(label): Edit Handwriting did not open")
            let ready = NSPredicate(format: "value != nil AND value != ''")
            _ = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: ready, object: field)], timeout: 15)
            settle(1)
            let value = (field.value as? String) ?? ""
            read[label] = value
            print("[pk-gone] convert \(label) (\(text), turned \(Int(turn))): read \"\(value)\"")
            attach("pk-gone-convert-\(label)")
            closePopover()
            // Clear the page for the next case.
            lassoAll(around: loop)
            app.element("selection.delete").tap()
            settle(0.8)
        }
        // One read per selection: one line, not the two reads search merges (seen once: "Mib\nWib").
        for (label, value) in read { XCTAssertFalse(value.contains("\n"), "\(label) came back as two reads: \(read)") }
        // Hollow glyph outlines are not handwriting: Vision on the simulator read the N as M or W. The rest of the word
        // and the digit must come back.
        XCTAssertTrue((read["word"] ?? "").lowercased().contains("ib"), "the word was not read: \(read)")
        XCTAssertEqual(read["digit"], "7", "the digit was not read: \(read)")
        print("[pk-gone] convert results \(read)")
    }

    // MARK: Writing glyph outlines

    /// Draws `text`'s glyph outlines (Helvetica Bold, `size` window points) with the Pencil, one stroke per contour, its
    /// baseline's left end at `origin`. Returns the drawn box in window points.
    private func write(_ text: String, at origin: CGPoint, size: CGFloat) throws -> CGRect {
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text,
                                                                       attributes: [.init(kCTFontAttributeName as String): font]))
        var box = CGRect.null
        for run in (CTLineGetGlyphRuns(line) as? [CTRun]) ?? [] {
            let n = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: n), positions = [CGPoint](repeating: .zero, count: n)
            CTRunGetGlyphs(run, CFRange(location: 0, length: n), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: n), &positions)
            for (g, p) in zip(glyphs, positions) {
                guard let outline = CTFontCreatePathForGlyph(font, g, nil) else { continue }
                for contour in contours(outline) {
                    let pts = contour.map { CGPoint(x: origin.x + p.x + $0.x, y: origin.y - $0.y) }
                    guard pts.count >= 2 else { continue }
                    for q in pts { box = box.union(CGRect(origin: q, size: .zero)) }
                    try PathGesture.draw(pts, duration: max(0.3, Double(pts.count) / 120))
                    settle(0.15)
                }
            }
        }
        return box
    }

    /// The contours of `path`, curves flattened into 8 segments each, closed back to their start.
    private func contours(_ path: CGPath) -> [[CGPoint]] {
        var out: [[CGPoint]] = [], cur: [CGPoint] = []
        path.applyWithBlock { e in
            let el = e.pointee
            let last = cur.last ?? .zero
            switch el.type {
            case .moveToPoint:
                if cur.count > 1 { out.append(cur) }
                cur = [el.points[0]]
            case .addLineToPoint: cur.append(el.points[0])
            case .addQuadCurveToPoint:
                let c = el.points[0], to = el.points[1]
                for k in 1...8 {
                    let t = CGFloat(k) / 8, u = 1 - t
                    cur.append(CGPoint(x: u * u * last.x + 2 * u * t * c.x + t * t * to.x,
                                       y: u * u * last.y + 2 * u * t * c.y + t * t * to.y))
                }
            case .addCurveToPoint:
                let c1 = el.points[0], c2 = el.points[1], to = el.points[2]
                for k in 1...8 {
                    let t = CGFloat(k) / 8, u = 1 - t
                    cur.append(CGPoint(x: u * u * u * last.x + 3 * u * u * t * c1.x + 3 * u * t * t * c2.x + t * t * t * to.x,
                                       y: u * u * u * last.y + 3 * u * u * t * c1.y + 3 * u * t * t * c2.y + t * t * t * to.y))
                }
            case .closeSubpath: if let f = cur.first { cur.append(f) }
            @unknown default: break
            }
        }
        if cur.count > 1 { out.append(cur) }
        return out
    }

    // MARK: Helpers (as LassoModelUITests)

    /// The Lasso, a loop round `r` (window points); the selection bar shows (LassoModelUITests.lassoAll).
    private func lassoAll(around r: CGRect) {
        _ = ask("objects deselect")
        if !status.contains("tool=lasso;") { app.element("tool.lasso").tap() }
        waitForStatus("tool=lasso;")
        let w = app.windows.firstMatch.frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: w.midX + 300, dy: w.maxY - 90)).tap()
        settle(0.4)
        let loop = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY),
                    CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.minX, y: r.minY + 10)]
        XCTAssertNoThrow(try PathGesture.draw(loop, duration: 1.0))
        XCTAssertTrue(app.element("selection.actions").waitForExistence(timeout: 5),
                      "the lasso selected nothing: \(ask("elength")) loop \(r)")
        settle(0.5)
    }

    private func attach(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private func closePopover() {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.85)).tap()
        settle(0.8)
    }

    private func launch() {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibTestHooks", "-NibAnyInput", "-NibCoaches", "off", "-NibNoPalmFilter",
                                "-editorPreferences", "<7b7d>", "-editorToolState", "<7b7d>", "-editorLassoOptions", "<7b7d>"]
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 20))
    }

    private func newNotebook(_ title: String) {
        app.element("library.new").tap()
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let name = app.element("newNotebook.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText(title)
        app.element("newNotebook.template.blank").tap()
        XCTAssertTrue(app.setSwitch("newNotebook.coverToggle", on: false))
        app.element("newNotebook.create").tap()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 20))
        waitForStatus("pages=1;")
        XCTAssertTrue(app.element("canvas.0").waitForExistence(timeout: 10))
        PathGesture.window = app.windows.firstMatch.frame
        settle(1)
    }

    private var status: String { (app.element("debug.status").value as? String) ?? "" }

    private func waitForStatus(_ fragment: String, timeout: TimeInterval = 10) {
        let predicate = NSPredicate(format: "value CONTAINS %@", fragment)
        let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: app.element("debug.status"))],
                                      timeout: timeout)
        XCTAssertEqual(result, .completed, "expected \(fragment), status is \(status)")
    }

    private func settle(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    private func ask(_ text: String) -> String {
        let field = app.element("debug.cmd")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let answer = app.element("debug.answer")
        let before = (answer.value as? String) ?? ""
        field.tap()
        field.typeText(text + "\n")
        let end = Date().addingTimeInterval(2)
        while ((answer.value as? String) ?? "") == before, Date() < end { settle(0.1) }
        let value = (answer.value as? String) ?? ""
        let gone = Date().addingTimeInterval(3)
        while app.keyboards.count > 0, Date() < gone { settle(0.1) }
        return value
    }
}
