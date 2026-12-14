import XCTest

/// The engine's live paths driven like a user and the
/// Xcode 27 HID record and playback probe.
///
/// - `testLivePathsDrawUndoAndIdle`: a finger stroke on the display core (the only live path;
///   the earlier shape and Metal paths are gone) lands as one engine stroke, undoes, and the page goes idle.
/// - `testHIDRecordingProbe`: whether the private `XCUIDevice` HID event recording works on this
///   device and whether a recorded synthesized drag plays back into Nib as a stroke. Automation only.
/// - `testHIDRecordPencilManual` (skipped unless `NIB_HID_MANUAL_SECONDS` is set in the scheme or
///   the `TEST_RUNNER_NIB_HID_MANUAL_SECONDS` environment): records the real Apple Pencil for that
///   many seconds while a person writes in Nib, then plays the recording back into a fresh page with the
///   input recorder on, so the two input recordings (the original and the replay) can be compared for force,
///   altitude, azimuth and roll.
@MainActor
final class InkLivePathUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibTestHooks", "-editorPreferences", "<7b7d>", "-NibNoPalmFilter"]
    }

    private func launch(_ extra: [String]) {
        app.launchArguments += extra
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 15))
    }

    // MARK: Live paths

    func testLivePathsDrawUndoAndIdle() throws {
        for path in ["core"] {
            app = XCUIApplication.freshLibrary()
            app.launchArguments += ["-NibTestHooks", "-editorPreferences", "<7b7d>", "-NibNoPalmFilter"]
            launch(["-NibAnyInput"])
            openNewNotebook("R2 \(path)")
            selectBallPen()
            // Where the device has no engine renderer (some simulators), no tool draws (`engine=none`).
            let onEngine = XCTWaiter().wait(for: [XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "value CONTAINS %@", "engine=nib;"), object: app.element("debug.status"))],
                timeout: 5) == .completed
            if !onEngine {
                app.element("debug.refresh").tap()
                if status.contains("engine=none") { throw XCTSkip("no engine renderer here: \(status)") }
                waitForStatus("engine=nib;", "\(path): the ball pen is not on Nib's engine")
            }
            let canvas = app.element("canvas.0")
            XCTAssertTrue(canvas.waitForExistence(timeout: 10))
            canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.3))
                .press(forDuration: 0.05, thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.35)),
                       withVelocity: 300, thenHoldForDuration: 0)
            // The stroke reaches the model on the run loop turn after the lift.
            waitForStatus("estrokes=1;", "\(path): the drag made no engine stroke", timeout: 5)
            attachScreenshot("r2-\(path)-stroke")
            app.element("debug.refresh").tap()
            let frames = counter("eframes")
            Thread.sleep(forTimeInterval: 2)
            app.element("debug.refresh").tap()
            XCTAssertEqual(counter("eframes"), frames, "\(path): ink frames while idle, status \(status)")
            app.element("editor.undo").tap()
            waitForStatus("estrokes=0;", "\(path): undo did not remove the stroke")
            app.terminate()
        }
    }

    /// The on-device replay (`-NibInkReplay synthetic`) runs the corpus through the live path and the
    /// editor's commit, then writes a run report. On the simulator latency is unsupported
    /// (no presented handlers); on the iPad the report has the numbers.
    func testReplaySyntheticThroughLivePath() {
        let path = "core"
        launch(["-NibAnyInput", "-NibInkTiming",
                "-NibInkLatencyProbe", "-NibInkReplay", "synthetic", "-NibInkReplayRepeat", "2"])
        openNewNotebook("Replay \(path)")
        // The status label refreshes on demand: tap refresh while the replay runs.
        let deadline = Date().addingTimeInterval(90)
        while !status.contains("replay=done"), Date() < deadline {
            Thread.sleep(forTimeInterval: 3)
            app.element("debug.refresh").tap()
        }
        XCTAssertTrue(status.contains("replay=done"), "the replay did not finish, status is \(status)")
        // 11 corpus strokes (`SyntheticInk.corpus`: 9 plus the two handwriting-speed strokes) x 2 passes.
        waitForStatus("estrokes=22;", "the replayed strokes did not all land in the model", timeout: 5)
        attachScreenshot("r2-replay-\(path)")
    }

    /// Relative check with finger drags (they under-report latency; same session, same strokes): the
    /// display core and the core with immediate presentation, 12 rows each (PencilKit's ball pen, the third
    /// run, went with PencilKit). Numbers are in the attachment and on stdout (`[ink-r2] finger`).
    func testFingerLatencyCoreAndImmediate() {
        var results: [String] = []
        for extra in [["-inkLiveImmediate", "NO"], ["-inkLiveImmediate", "YES"]] {
            let engine = "nib"
            app = XCUIApplication.freshLibrary()
            app.launchArguments += ["-NibTestHooks", "-editorPreferences", "<7b7d>", "-NibNoPalmFilter",
                                    "-NibInkTiming", "-NibInkLatencyProbe"] + extra
            launch(["-NibAnyInput"])
            openNewNotebook("Finger \(extra[1])")
            selectBallPen()
            let canvas = app.element("canvas.0")
            XCTAssertTrue(canvas.waitForExistence(timeout: 10))
            for row in 0..<12 {
                let y = 0.12 + Double(row) * 0.06
                canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: y))
                    .press(forDuration: 0.05, thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: y + 0.03)),
                           withVelocity: 400, thenHoldForDuration: 0)
            }
            Thread.sleep(forTimeInterval: 1.5)
            app.element("debug.refresh").tap()
            let line = "engine=\(engine) \(extra.joined(separator: " ")) \(status)"
            print("[ink-r2] finger \(line)")
            results.append(line)
            app.terminate()
        }
        let a = XCTAttachment(string: results.joined(separator: "\n"))
        a.name = "finger-latency"
        a.lifetime = .keepAlways
        add(a)
    }

    /// The Ink Lab section shows in Debug Mode settings (the blind A/B panel this test also ran went in PencilKit
    /// removal stage 4).
    func testInkLabSection() {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibSceneSteps", "wait:1.5;present:settings"]
        app.launch()
        let troubleshooting = app.element("settings.troubleshooting")
        XCTAssertTrue(troubleshooting.waitForExistence(timeout: 15))
        troubleshooting.tap()
        let debugMode = app.element("troubleshooting.debugMode")
        XCTAssertTrue(debugMode.waitForExistence(timeout: 5))
        debugMode.tap()
        XCTAssertTrue(app.element("inklab.record").waitForExistence(timeout: 5), "no Ink Lab section")
        attachScreenshot("inklab-settings")
    }

    // MARK: HID record and playback (private XCUIDevice API, Xcode 27)

    private typealias StartFn = @convention(c) (AnyObject, Selector, AutoreleasingUnsafeMutablePointer<NSError?>?) -> Bool
    private typealias URLFn = @convention(c) (AnyObject, Selector, NSURL, AutoreleasingUnsafeMutablePointer<NSError?>?) -> Bool

    private func call(_ name: String) -> (Bool, NSError?) {
        let device = XCUIDevice.shared
        let sel = NSSelectorFromString(name)
        guard device.responds(to: sel) else { return (false, NSError(domain: "probe", code: 1, userInfo: [NSLocalizedDescriptionKey: "no \(name)"])) }
        let fn = unsafeBitCast(device.method(for: sel), to: StartFn.self)
        var error: NSError?
        let ok = fn(device, sel, &error)
        return (ok, error)
    }

    private func call(_ name: String, url: URL) -> (Bool, NSError?) {
        let device = XCUIDevice.shared
        let sel = NSSelectorFromString(name)
        guard device.responds(to: sel) else { return (false, NSError(domain: "probe", code: 1, userInfo: [NSLocalizedDescriptionKey: "no \(name)"])) }
        let fn = unsafeBitCast(device.method(for: sel), to: URLFn.self)
        var error: NSError?
        let ok = fn(device, sel, url as NSURL, &error)
        return (ok, error)
    }

    private func note(_ lines: inout [String], _ s: String) {
        print("[hid-probe] \(s)")
        lines.append(s)
    }

    private func describe(_ url: URL) -> String {
        guard let data = try? Data(contentsOf: url) else { return "no file" }
        var s = "\(data.count) bytes"
        if let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) {
            s += ", plist \(type(of: plist))"
            if let d = plist as? [String: Any] { s += " keys \(d.keys.sorted())" }
            if let a = plist as? [Any] { s += " \(a.count) items; first \(String(describing: a.first).prefix(600))" }
        } else {
            s += ", head \(data.prefix(48).map { String(format: "%02x", $0) }.joined())"
        }
        return s
    }

    func testHIDRecordingProbe() {
        var lines: [String] = []
        let device = XCUIDevice.shared
        for name in ["startHIDEventRecordingWithError:", "stopHIDEventRecordingAndSaveToURL:error:",
                     "playBackHIDEventRecordingFromURL:error:", "supportsHIDEventRecording"] {
            note(&lines, "XCUIDevice responds to \(name): \(device.responds(to: NSSelectorFromString(name)))")
        }
        launch(["-NibAnyInput", "-NibRecordInk"])
        openNewNotebook("HID Probe")
        let canvas = app.element("canvas.0")
        XCTAssertTrue(canvas.waitForExistence(timeout: 10))
        let file = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "hid-probe-\(UUID().uuidString).rec")
        let started = call("startHIDEventRecordingWithError:")
        note(&lines, "start: \(started.0) error \(started.1.map { "\($0.domain) \($0.code) \($0.localizedDescription)" } ?? "nil")")
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.3))
            .press(forDuration: 0.05, thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.35)),
                   withVelocity: 300, thenHoldForDuration: 0)
        Thread.sleep(forTimeInterval: 1)
        let stopped = call("stopHIDEventRecordingAndSaveToURL:error:", url: file)
        note(&lines, "stop+save: \(stopped.0) error \(stopped.1.map { "\($0.domain) \($0.code) \($0.localizedDescription)" } ?? "nil")")
        note(&lines, "file: \(describe(file))")
        note(&lines, "status after synthesized drag: \(status)")
        if stopped.0, FileManager.default.fileExists(atPath: file.path) {
            let played = call("playBackHIDEventRecordingFromURL:error:", url: file)
            note(&lines, "playback: \(played.0) error \(played.1.map { "\($0.domain) \($0.code) \($0.localizedDescription)" } ?? "nil")")
            Thread.sleep(forTimeInterval: 2)
            note(&lines, "status after playback: \(status)")
            let a = XCTAttachment(contentsOfFile: file)
            a.name = "hid-probe-recording"
            a.lifetime = .keepAlways
            add(a)
        }
        let a = XCTAttachment(string: lines.joined(separator: "\n"))
        a.name = "hid-probe"
        a.lifetime = .keepAlways
        add(a)
        attachScreenshot("hid-probe")
    }

    /// Needs a person with an Apple Pencil, about 2 minutes.
    func testHIDRecordPencilManual() throws {
        let env = ProcessInfo.processInfo.environment
        guard let s = env["NIB_HID_MANUAL_SECONDS"], let seconds = Double(s), seconds > 0 else {
            throw XCTSkip("set NIB_HID_MANUAL_SECONDS to record the Pencil")
        }
        var lines: [String] = []
        launch(["-NibRecordInk"])
        openNewNotebook("HID Pencil")
        let file = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "hid-pencil-\(UUID().uuidString).rec")
        let started = call("startHIDEventRecordingWithError:")
        note(&lines, "start: \(started.0) error \(String(describing: started.1))")
        // The person writes now (the screen shows the open page).
        Thread.sleep(forTimeInterval: seconds)
        let stopped = call("stopHIDEventRecordingAndSaveToURL:error:", url: file)
        note(&lines, "stop+save: \(stopped.0) error \(String(describing: stopped.1)); file \(describe(file))")
        note(&lines, "status after writing: \(status)")
        // A new page, then the same input played back: Nib's recorder stores both as strokes.
        app.element("editor.addPage").tap()
        let card = app.element("addPage.card.Current Template")
        if card.waitForExistence(timeout: 5) { card.tap() }
        Thread.sleep(forTimeInterval: 1)
        let played = call("playBackHIDEventRecordingFromURL:error:", url: file)
        note(&lines, "playback: \(played.0) error \(String(describing: played.1))")
        Thread.sleep(forTimeInterval: seconds + 3)
        note(&lines, "status after playback: \(status)")
        if FileManager.default.fileExists(atPath: file.path) {
            let a = XCTAttachment(contentsOfFile: file)
            a.name = "hid-pencil-recording"
            a.lifetime = .keepAlways
            add(a)
        }
        let a = XCTAttachment(string: lines.joined(separator: "\n"))
        a.name = "hid-pencil"
        a.lifetime = .keepAlways
        add(a)
    }

    // MARK: Width calibration

    /// Types a `debug.cmd` command and returns the editor's answer.
    @discardableResult
    func command(_ text: String) -> String {
        let field = app.element("debug.cmd")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let answer = app.element("debug.answer")
        let before = (answer.value as? String) ?? ""
        field.tap()
        field.typeText(text + "\n")
        // The answer can equal the previous one; wait briefly for a change, then read.
        let end = Date().addingTimeInterval(2)
        while ((answer.value as? String) ?? "") == before, Date() < end { Thread.sleep(forTimeInterval: 0.1) }
        return (answer.value as? String) ?? ""
    }

    // MARK: Helpers

    private func counter(_ name: String) -> Int {
        let part = status.split(separator: ";").first { $0.hasPrefix(name + "=") }
        return part.flatMap { Int($0.dropFirst(name.count + 1)) } ?? -1
    }

    func selectBallPen() {
        let pen = app.element("tool.pen")
        // Hittability is only asked once the button has a frame: asking while the sub-bar is collapsed
        // (zero frame) fails the test ("Activation point invalid").
        func penShows(_ timeout: TimeInterval) -> Bool {
            let end = Date().addingTimeInterval(timeout)
            repeat {
                if pen.exists, pen.frame.width > 1, pen.frame.height > 1, pen.isHittable { return true }
                Thread.sleep(forTimeInterval: 0.25)
            } while Date() < end
            return false
        }
        if !penShows(1) {
            app.element("tool.writing").tap()
            if !penShows(2) { app.element("tool.writing").tap() }
        }
        XCTAssertTrue(penShows(5), "the pen sub-bar did not show")
        if !status.contains("tool=pen;") { app.element("tool.pen").tap() }
        waitForStatus("tool=pen;")
    }

    func openNewNotebook(_ title: String, template: String = "grid") {
        // A tap right after launch can be lost (the New panel never opens); tap again then.
        for _ in 0..<3 {
            app.element("library.new").tap()
            if app.element("library.new.notebook").waitForExistence(timeout: 3) || app.buttons["Notebook"].exists { break }
        }
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let name = app.element("newNotebook.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText(title)
        app.element("newNotebook.template.\(template)").tap()
        // New notebooks get a cover as page 1 by default: these tests draw on a one-page notebook.
        app.setNewNotebookCover(false)
        app.element("newNotebook.create").tap()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 15))
        waitForStatus("pages=1;")
    }

    var status: String { (app.element("debug.status").value as? String) ?? "" }

    func waitForStatus(_ fragment: String, _ message: String = "", timeout: TimeInterval = 10) {
        let element = app.element("debug.status")
        let predicate = NSPredicate(format: "value CONTAINS %@", fragment)
        let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)],
                                      timeout: timeout)
        XCTAssertEqual(result, .completed, "\(message) expected \(fragment), status is \(status)")
    }

    func attachScreenshot(_ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
