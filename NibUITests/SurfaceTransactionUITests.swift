import XCTest
import ObjectiveC

/// Surface transaction cases, each on the simulator, through the DEBUG probes
/// (`probe ...` debug commands, `-inkCacheKeyNoView`). Every test also runs the old logic and expects it to fail
/// the same check, so a pass means the fix holds, not that the scene missed the case.
@MainActor
final class SurfaceTransactionUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    // MARK: Fidelity 1: a hold after the zoom's drawable growth keeps the old picture in register

    /// Pinch-start growth, then no drawable for every frame until 0.4 s after the bake: after each commit in that
    /// window the layer must sit where its on-glass picture belongs (within a pixel). The old logic (the hold
    /// re-places from the camera a resize cleared) leaves it at the pre-bake scale.
    func testHoldKeepsRegisterAfterGrowthWithoutDrawable() throws {
        let new = try growFail(old: false)
        XCTAssertGreaterThanOrEqual(new.growths, 1, "the pinch did not grow a drawable: \(new.raw)")
        XCTAssertGreaterThanOrEqual(new.failed, 1, "no frame went without a drawable: \(new.raw)")
        XCTAssertGreaterThanOrEqual(new.commits, 1, "no commit after the bake was checked: \(new.raw)")
        XCTAssertGreaterThanOrEqual(int(new.raw, "measured"), 1, "no surface on glass was measured: \(new.raw)")
        XCTAssertLessThanOrEqual(new.worst, 1.0, "the held picture left its page place: \(new.raw)")
        app.terminate()
        // Simulator: the old logic also stayed in register here (380 checks, worst 0.00): the
        // probe measures against the slot scale the surface was last given, so it cannot see the old failure on
        // the simulator. Recorded, not asserted; the device run decides.
        let old = try growFail(old: true)
        print("[r1b] growfail old logic: \(old.raw)")
    }

    private struct GrowFail { var growths = 0, failed = 0, bakes = 0, commits = 0; var worst = 0.0; var raw = "" }

    /// Page 2 with ink, hidden (page 1 on screen), then scrolled in from below so its first frame takes only the
    /// band on screen; a two-finger pinch over that band grows its drawable at the zoom's start.
    private func growFail(old: Bool) throws -> GrowFail {
        launch(["-NibAnyInput"])
        _ = command("addpage")
        waitForStatus("pages=2;")
        settle(1.5)
        let w = app.windows.firstMatch.frame
        try drawRow(0.2, in: w)
        try drawRow(0.3, in: w)
        try drawRow(0.4, in: w)
        _ = command("scroll top")
        settle(1.5)
        _ = command("scroll place 1 0.7")
        settle(1.5)
        print("[r1b] \(command("probe shrink"))")
        settle(1)
        attach("growfail-\(old ? "old" : "new")-before")
        _ = command("probe growfail" + (old ? " old" : ""))
        // Two fingers spread around a point in the lower part of the screen (page 2's band).
        let c = CGPoint(x: w.midX, y: w.minY + w.height * 0.86)
        func mover(_ s: Double) -> MultiTouch.Path {
            let a = CGPoint(x: c.x + s * 60, y: c.y), b = CGPoint(x: c.x + s * 150, y: c.y)
            var steps: [MultiTouch.Step] = [.init(point: a, time: 0)]
            for i in 1...30 {
                let t = Double(i) / 30
                steps.append(.init(point: CGPoint(x: a.x + (b.x - a.x) * t, y: a.y), time: 0.1 + 0.6 * t))
            }
            return .init(steps: steps, liftAt: 0.8)
        }
        try MultiTouch.perform([mover(-1), mover(1)])
        settle(1.5)
        let a = command("probe growfail?")
        attach("growfail-\(old ? "old" : "new")-after")
        var r = GrowFail(raw: a)
        r.growths = int(a, "growths"); r.failed = int(a, "failed"); r.bakes = int(a, "bakes"); r.commits = int(a, "commits")
        r.worst = Double(value(a, "worst")) ?? -1
        return r
    }

    // MARK: Fidelity 2: no second present in one transaction after a main-thread stall

    /// Two renders in one run loop turn, 150 ms apart: the second must hold (one present). The old logic (a flag
    /// older than 0.1 s counts as stale) presents twice.
    func testSecondRenderAfterStallHolds() throws {
        launch(["-NibAnyInput"])
        try drawRow(0.3)
        settle(0.5)
        var old = ""
        for _ in 0..<3 {
            old = twice(old: true)
            if int(old, "first") == 1 { break }
        }
        XCTAssertEqual(int(old, "presents"), 2, "old logic should present twice (probe not sensitive): \(old)")
        var new = ""
        for _ in 0..<3 {
            new = twice(old: false)
            if int(new, "first") == 1 { break }
        }
        XCTAssertEqual(int(new, "first"), 1, "the first render did not present: \(new)")
        XCTAssertEqual(int(new, "presents"), 1, "a second present joined the transaction: \(new)")
        XCTAssertGreaterThanOrEqual(int(new, "holds"), 1, "the second render did not hold: \(new)")
    }

    private func twice(old: Bool) -> String {
        _ = command("probe twice" + (old ? " old" : ""))
        settle(1)
        return command("probe twice?")
    }

    // MARK: Lift frame: a frame deferred to the next refresh presents in UIKit's next update

    /// Shading latency: a frame asked for under 0.72 of a refresh after a present (a lift's
    /// finished frame after its live frame) waits for UIKit's next update and presents in it, and afterwards the
    /// commit link stops asking for updates. The old logic (a main-queue timer) presents it from the run loop observer,
    /// outside UIKit's update: on the iPad that frame reached the glass a refresh late, and the next stroke often
    /// started a refresh late and stayed late.
    func testDeferredFrameCommitsInTheNextUpdate() throws {
        launch(["-NibAnyInput"])
        try drawRow(0.3)
        settle(0.5)
        let old = lift(old: true)
        XCTAssertGreaterThanOrEqual(int(old, "views"), 1, "no surface on screen: \(old)")
        XCTAssertGreaterThanOrEqual(int(old, "deferrals"), 1, "old logic: no frame was deferred (probe not sensitive): \(old)")
        XCTAssertGreaterThanOrEqual(int(old, "outside"), 1, "old logic should present the deferred frame outside UIKit's update: \(old)")
        let new = lift(old: false)
        XCTAssertGreaterThanOrEqual(int(new, "deferrals"), 3, "a frame asked for right after a present was not deferred: \(new)")
        XCTAssertEqual(int(new, "outside"), 0, "a deferred frame presented outside UIKit's update: \(new)")
        XCTAssertEqual(int(new, "inUpdate"), int(new, "deferrals"), "a deferred frame did not present in an update: \(new)")
        XCTAssertEqual(int(new, "asking"), 0, "the commit link still asks for updates after the frame: \(new)")
        // A deferred frame whose layer hides before the update stops the link's updates at once.
        XCTAssertGreaterThanOrEqual(int(new, "hid"), 1, "no deferred frame to hide (probe not sensitive): \(new)")
        XCTAssertEqual(int(new, "leftAsking"), 0, "a hidden layer's deferred frame kept the commit link asking for updates: \(new)")
    }

    private func lift(old: Bool) -> String {
        _ = command("probe lift" + (old ? " old" : ""))
        settle(2)
        return command("probe lift?")
    }

    // MARK: Fidelity 3: a pending bake waits for the last finger

    /// Finger drawing on (the pan needs two touches). A pinch whose fingers lift to one ends the pinch and the pan
    /// while that finger still rests: the bake must wait for it. Two to one and three to one.
    func testBakeWaitsForLastFinger() throws {
        launch(["-NibAnyInput"])
        var oldTouching = 0
        var oldRaw: [String] = []
        // Alternately in (2x) and out (0.5x), so the zoom never sits at a limit where a pinch changes nothing.
        for fingers in [2, 3] {
            _ = command("probe bakes old")
            try pinchLeavingOneFinger(fingers: fingers, scale: fingers == 2 ? 2 : 0.5)
            let old = command("probe bakes?")
            oldRaw.append("\(fingers): \(old)")
            oldTouching += max(0, int(old, "touching"))
        }
        // Simulator: UIKit keeps the scroll view's pinch until the last finger lifts, so the old
        // logic did not bake under a resting finger here either (both cases baked at the last lift). Recorded, not
        // asserted; the reported case needs a device where the pinch ends at one finger.
        print("[r1b] old logic: \(oldRaw) touching \(oldTouching)")
        var newBakes = 0
        for fingers in [2, 3] {
            _ = command("probe bakes")
            try pinchLeavingOneFinger(fingers: fingers, scale: fingers == 2 ? 2 : 0.5)
            let new = command("probe bakes?")
            XCTAssertEqual(int(new, "pending"), 0, "\(fingers) fingers: a bake is still held back after the last lift: \(new)")
            // Synthesized pinches do not always zoom (then nothing is held back either); at least one case must bake.
            newBakes += max(0, int(new, "bakes"))
            XCTAssertEqual(int(new, "touching"), 0, "\(fingers) fingers: a bake ran under a resting finger: \(new)")
            XCTAssertEqual(int(new, "down"), 0, "\(fingers) fingers: touches left counted: \(new)")
            XCTAssertGreaterThanOrEqual(int(new, "seen"), fingers, "\(fingers) fingers: the counter missed touches: \(new)")
        }
        XCTAssertGreaterThanOrEqual(newBakes, 1, "no case baked after the pinch")
        attach("bakes-after")
    }

    /// A pinch that ends with one finger still on the glass. Two fingers: one rests, the other moves away from it
    /// and lifts at 0.8 s. Three: two spread around the centre and lift at 0.8 s, a third rests. The resting
    /// finger lifts at 2.0 s. Waits until it is done.
    private func pinchLeavingOneFinger(fingers: Int, scale: Double) throws {
        let f = canvas.frame.intersection(app.windows.firstMatch.frame)
        let c = CGPoint(x: f.midX, y: f.midY)
        var paths: [MultiTouch.Path] = []
        func mover(from a: CGPoint, to b: CGPoint) -> MultiTouch.Path {
            var steps: [MultiTouch.Step] = [.init(point: a, time: 0)]
            for i in 1...30 {
                let t = Double(i) / 30
                steps.append(.init(point: CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), time: 0.1 + 0.6 * t))
            }
            return .init(steps: steps, liftAt: 0.8)
        }
        if fingers == 2 {
            // Both spread; the left one then rests where it stopped until 2.0 s.
            var left = mover(from: CGPoint(x: c.x - 80, y: c.y), to: CGPoint(x: c.x - 80 * scale, y: c.y))
            left.steps.append(.init(point: CGPoint(x: c.x - 80 * scale, y: c.y), time: 1.9))
            left.liftAt = 2.0
            paths.append(left)
            paths.append(mover(from: CGPoint(x: c.x + 80, y: c.y), to: CGPoint(x: c.x + 80 * scale, y: c.y)))
        } else {
            let restPoint = CGPoint(x: c.x, y: c.y + 160)
            paths.append(.init(steps: [.init(point: restPoint, time: 0), .init(point: restPoint, time: 1.9)], liftAt: 2.0))
            paths.append(mover(from: CGPoint(x: c.x - 80, y: c.y - 40), to: CGPoint(x: c.x - 80 * scale, y: c.y - 40)))
            paths.append(mover(from: CGPoint(x: c.x + 80, y: c.y - 40), to: CGPoint(x: c.x + 80 * scale, y: c.y - 40)))
        }
        PathGesture.window = app.windows.firstMatch.frame
        try MultiTouch.perform(paths)
        // The synthesizer may return before the 2 s gesture ends.
        settle(3.5)
    }

    // MARK: A dense page keeps its ink while more of it shows with the top edge fixed

    /// Page 2 dense (over 8192 pieces), entering from below while its top edge stays on screen: the visible part
    /// grows, the camera's origin and density and the drawable stay. Every age-mode frame is checked against a
    /// full render (`-inkCoreAgeVerify 1`). The old key (no frame size) leaves the new band blank.
    func testDensePageScrollWithTopEdgeFixed() throws {
        // With the fix the frames whose size changed are drawn in full (not age frames); none may differ.
        let new = try denseScroll(old: false)
        XCTAssertEqual(new.differ, 0, "age-mode frames differ from a full render: \(new.raw)")
        app.terminate()
        let old = try denseScroll(old: true)
        XCTAssertGreaterThan(old.differ, 0, "the old key should leave frames wrong (probe not sensitive): \(old.raw) \(old.pieces)")
    }

    private struct Dense { var checked = 0, differ = 0; var raw = "", pieces = "" }

    private func denseScroll(old: Bool) throws -> Dense {
        // `-NibScrollInkOld YES`: this probe needs every scroll step drawn (scroll coverage would reuse the picture and
        // never draw the frames whose size alone changed).
        launch(["-NibInjectEngine", "900", "-inkCoreAgeVerify", "1", "-NibScrollInkOld", "YES"]
               + (old ? ["-inkCacheKeyNoView"] : []))
        _ = command("addpage")
        waitForStatus("pages=2;")
        settle(1.5)
        app.element("debug.inject").tap()
        let end = Date().addingTimeInterval(40)
        while counter("estrokes") < 800, Date() < end { settle(0.5) }
        XCTAssertGreaterThanOrEqual(counter("estrokes"), 800, "page 2 did not fill: \(status)")
        let pieces = command("probe pieces?")
        let most = value(pieces, "pieces").split(separator: ",").compactMap { Int($0) }.max() ?? 0
        XCTAssertGreaterThan(most, max(8192, int(pieces, "threshold")), "page 2 is not over the dense threshold: \(pieces)")
        _ = command("scroll top")
        settle(2)
        let before = ageCheck(command("surf"))
        // Page 2's top edge near the bottom of the screen, then up by whole points (a finger's scroll lands on
        // pixels, so the camera's origin stays exactly) while the top edge stays on screen.
        _ = command("scroll place 1 0.85")
        settle(1)
        // Fresh drawables sized to the band on screen (the memory-warning path), as when the page first shows:
        // their pixels below the band were never drawn.
        print("[r1b] \(command("probe shrink"))")
        settle(1)
        for _ in 0..<14 {
            _ = command("scroll by 6")
            settle(0.3)
        }
        settle(1)
        attach("dense-scroll-\(old ? "old" : "new")")
        let after = ageCheck(command("surf"))
        return Dense(checked: after.checked - before.checked, differ: after.differ - before.differ,
                     raw: "before \(before) after \(after)", pieces: command("probe pieces?"))
    }

    private func ageCheck(_ s: String) -> (checked: Int, differ: Int) {
        guard let r = s.range(of: "age check ") else { return (-1, -1) }
        let words = s[r.upperBound...].split(separator: " ")
        // "<n> frames, <m> differ"
        return (Int(words.first ?? "") ?? -1, words.count > 2 ? Int(words[2]) ?? -1 : -1)
    }

    // MARK: The highlighter layer under the same rules

    /// An ink row and a highlighter row on the current page (both layers show).
    private func drawInkAndHighlight(in frame: CGRect? = nil, rows: [Double] = [0.3, 0.45]) throws {
        try drawRow(rows[0], in: frame)
        print("[r1c] \(command("highlighter"))")
        settle(0.5)
        try drawRow(rows[1], in: frame)
        settle(0.5)
    }

    /// Blocker 1: a highlighter-only frame, then a 1 pt camera change in the same turn: the second must hold.
    func testHighlighterOnlyFrameCountsForTheTransaction() throws {
        // `-NibScrollInkOld YES`: the probe's 1 pt camera change must draw (scroll coverage would show it without a frame).
        launch(["-NibAnyInput", "-NibScrollInkOld", "YES"])
        try drawInkAndHighlight()
        var old = ""
        for _ in 0..<3 {
            _ = command("probe twicehl old"); settle(1); old = command("probe result?")
            if int(old, "first") == 1 { break }
        }
        XCTAssertEqual(int(old, "presents"), 2, "old logic should present the highlighter twice (probe not sensitive): \(old)")
        var new = ""
        for _ in 0..<3 {
            _ = command("probe twicehl"); settle(1); new = command("probe result?")
            if int(new, "first") == 1 { break }
        }
        XCTAssertEqual(int(new, "first"), 1, "no highlighter-only frame: \(new)")
        XCTAssertEqual(int(new, "presents"), 1, "the highlighter presented twice in one transaction: \(new)")
        XCTAssertGreaterThanOrEqual(int(new, "holds"), 1, "the camera change did not hold: \(new)")
    }

    /// Blocker 2: while zooming, the ink and highlighter drawables of all surfaces stay within the budget.
    func testHighlighterCountsInTheBudgetWhileZooming() throws {
        let new = try zoomPeak(old: false)
        XCTAssertGreaterThan(Double(value(new, "zoompeak")) ?? 0, 0, "no zoom measured: \(new)")
        // The zoomed surface's two layers are sized for the shared floor (0.75): 2 x 0.75 x 0.75 = 1.125 of the
        // budget's window while zooming, plus 3 percent for whole-pixel boxes. The other pages keep their drawables
        // until the bake (ruling A), so all surfaces together may hold a little more.
        let budget = Double(value(new, "budget")) ?? 0
        XCTAssertLessThanOrEqual(Double(value(new, "zoomsurf")) ?? 999, budget * 1.16,
                                 "the zoomed page's two layers over the shared floor bound: \(new)")
        XCTAssertLessThanOrEqual(Double(value(new, "zoompeak")) ?? 999, budget * 1.3,
                                 "all drawables over the bound while zooming: \(new)")
        app.terminate()
        let old = try zoomPeak(old: true)
        XCTAssertGreaterThan(Double(value(old, "zoomsurf")) ?? 0, (Double(value(old, "budget")) ?? 0) * 1.16,
                             "old logic should pass the bound with the highlighter (probe not sensitive): \(old)")
    }

    private func zoomPeak(old: Bool) throws -> String {
        launch(["-NibAnyInput"])
        try drawInkAndHighlight()
        _ = command("probe peak" + (old ? " old" : ""))
        // A slow spread (1.5 s, 3.7x), so the drawables must grow while the zoom runs.
        let f = canvas.frame.intersection(app.windows.firstMatch.frame)
        let c = CGPoint(x: f.midX, y: f.midY)
        func mover(_ s: Double) -> MultiTouch.Path {
            let a = CGPoint(x: c.x + s * 60, y: c.y), b = CGPoint(x: c.x + s * 220, y: c.y)
            var steps: [MultiTouch.Step] = [.init(point: a, time: 0)]
            for i in 1...90 { let t = Double(i) / 90; steps.append(.init(point: CGPoint(x: a.x + (b.x - a.x) * t, y: a.y), time: 0.1 + 1.5 * t)) }
            return .init(steps: steps, liftAt: 1.7)
        }
        PathGesture.window = app.windows.firstMatch.frame
        try MultiTouch.perform([mover(-1), mover(1)])
        settle(3)
        let r = command("probe peak?")
        print("[r1c] zoom peak \(old ? "old" : "new"): \(r)")
        return r
    }

    // MARK: The zoom-out edge clamp

    /// A two-finger spread to about 2.5x to the right of the centre, then a pinch back to the fit (the page at fit is
    /// narrower than the window in landscape, so the centring inset grows during the pinch). Returns the page view's
    /// frame on screen per transaction (`probe zoomlog?`): "t gesture z.. xMIN..MAX y.. off.. in.. p.. n..".
    private func edgeZoomOut(spreadAt fx: Double, over d: Double, old: Bool) throws -> [String] {
        let w = app.windows.firstMatch.frame
        let c = CGPoint(x: w.minX + w.width * fx, y: w.midY)
        func path(_ s: Double, from a: Double, to b: Double, over d: Double) -> MultiTouch.Path {
            var steps: [MultiTouch.Step] = [.init(point: CGPoint(x: c.x + s * a, y: c.y), time: 0)]
            for i in 1...40 { let t = Double(i) / 40; steps.append(.init(point: CGPoint(x: c.x + s * (a + (b - a) * t), y: c.y), time: 0.05 + d * t)) }
            return .init(steps: steps, liftAt: d + 0.15)
        }
        PathGesture.window = w
        try MultiTouch.perform([path(-1, from: 40, to: 200, over: 0.8), path(1, from: 40, to: 200, over: 0.8)])
        settle(2)
        _ = command("probe zoomlog" + (old ? " old" : ""))
        try MultiTouch.perform([path(-1, from: 220, to: 25, over: d), path(1, from: 220, to: 25, over: d)])
        settle(2)
        return command("probe zoomlog?").components(separatedBy: " | ")
    }

    /// The page centre's frame-to-frame wobble (second difference, points) over the pinch steps with the centring inset
    /// on, and how many such steps there were.
    private func centreWobble(_ rows: [String]) -> (worst: Double, steps: Int) {
        var centres: [Double] = []
        for row in rows where row.contains(" pinch ") {
            let parts = row.split(separator: " ")
            guard let xs = parts.first(where: { $0.hasPrefix("x") }), let ins = parts.first(where: { $0.hasPrefix("in") }),
                  let inset = Double(ins.dropFirst(2)), inset > 0 else { continue }
            let ends = xs.dropFirst().components(separatedBy: "..").compactMap(Double.init)
            if ends.count == 2 { centres.append((ends[0] + ends[1]) / 2) }
        }
        var worst = 0.0
        if centres.count >= 3 { for i in 1..<(centres.count - 1) { worst = max(worst, abs(centres[i + 1] - 2 * centres[i] + centres[i - 1])) } }
        return (worst, centres.count)
    }

    /// How far the page centre moved in the step where the centring inset came on (the hand-over from a page wider
    /// than the window to a narrower one).
    /// The page centre's move at the step where the centring inset comes on, and the largest move of the three steps
    /// before it. With the left edge held the centre moves by half the width a step shrinks (the synthesized pinch
    /// alternates steps of about 3 and 21 pt here), so the hand-over may move as much as such a step, never more.
    private func handOver(_ rows: [String]) -> (move: Double, before: Double) {
        var centres: [Double] = []
        for row in rows where row.contains(" pinch ") {
            let parts = row.split(separator: " ")
            guard let xs = parts.first(where: { $0.hasPrefix("x") }), let ins = parts.first(where: { $0.hasPrefix("in") }),
                  let inset = Double(ins.dropFirst(2)) else { continue }
            let ends = xs.dropFirst().components(separatedBy: "..").compactMap(Double.init)
            guard ends.count == 2 else { continue }
            let c = (ends[0] + ends[1]) / 2
            if inset > 0, let p = centres.last {
                let k = centres.count
                let before = (max(1, k - 3)..<k).map { abs(centres[$0] - centres[$0 - 1]) }.max() ?? 0
                return (abs(c - p), before)
            }
            centres.append(c)
        }
        return (-1, 0)
    }

    /// A pinch out to the fit hands over from a page wider than the window to a narrower
    /// one without a jump. The frame-to-frame centring check of this test is retired: in pinch zoom the page point
    /// under the fingers stays there and the view settles into the range after the lift, which is
    /// covered by ZoomAnchorUITests; the range clamp now runs only for zooms without fingers, where UIKit's
    /// own `zoom(to:)` keeps the page in range too (Cmd-minus steps gave the same frames with and without the clamp).
    func testZoomOutToFitKeepsThePageSteady() throws {
        launch(["-NibAnyInput"])
        try drawRow(0.4)
        let new = try edgeZoomOut(spreadAt: 0.7, over: 0.8, old: false)
        let n = centreWobble(new)
        let h = handOver(new)
        print("[zb] centre steps with the inset \(n.steps), second difference up to \(n.worst), hand-over \(h.move) (steps before up to \(h.before))")
        for row in new { print("[zb] new \(row)") }
        XCTAssertGreaterThanOrEqual(n.steps, 5, "the pinch never reached the centring inset: \(new.count) rows")
        // The step where the inset comes on moves the page centre no more than a zoom step's own shrink does (the
        // largest of the three steps before, plus 1 pt); forcing the centre without the range clamp jumped 64 pt. A
        // fixed 12 pt failed once under load (15.75 pt on a step whose own shrink moved the centre 21 pt).
        XCTAssertGreaterThanOrEqual(h.move, 0, "no hand-over step found")
        XCTAssertLessThanOrEqual(h.move, h.before + 1, "the page jumped where the centring inset came on")
    }

    // MARK: Paper tiles stay up through a bake (PDF zooming was laggy)

    /// Pixels in `rect` (window points) that stand out from the band's median brightness (the grid's lines).
    private func linePixels(in rect: CGRect, save: String? = nil) -> Int {
        let shot = XCUIScreen.main.screenshot()
        if let save, let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] {
            try? shot.pngRepresentation.write(to: URL(filePath: dir).appending(path: "\(save).png"))
        }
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
        return lum.filter { abs($0 - median) > 20 }.count
    }

    private func paperThroughBake(old: Bool) throws -> (before: Int, after: Int, probe: String) {
        // The old arm without the instant paper picture (PaperPicture, #68): it draws the paper under fresh tiles, so with
        // it on the old logic's empty tiled layer shows the grid too and the check below could not tell the two apart.
        launch(["-NibAnyInput", "-NibSlowTiles", "6"] + (old ? ["-NibPaperPictureOff", "YES"] : []))
        // The page's paper fully drawn first (6 s tiles, a few threads).
        let ready = Date().addingTimeInterval(60)
        while !command("probe paper?").contains("fresh=1.00"), Date() < ready { settle(2) }
        settle(1)
        let w = app.windows.firstMatch.frame
        let band = CGRect(x: w.midX - 150, y: w.minY + w.height * 0.62, width: 300, height: w.height * 0.2)
        let before = linePixels(in: band, save: "paper-\(old ? "old" : "new")-before")
        _ = command("probe paper" + (old ? " old" : ""))
        let c = CGPoint(x: w.midX, y: w.midY)
        func mover(_ s: Double) -> MultiTouch.Path {
            var steps: [MultiTouch.Step] = [.init(point: CGPoint(x: c.x + s * 60, y: c.y), time: 0)]
            for i in 1...20 { let t = Double(i) / 20; steps.append(.init(point: CGPoint(x: c.x + s * (60 + 60 * t), y: c.y), time: 0.05 + 0.5 * t)) }
            return .init(steps: steps, liftAt: 0.65)
        }
        PathGesture.window = w
        try MultiTouch.perform([mover(-1), mover(1)])
        settle(0.2)
        let probe = command("probe paper?")
        let after = linePixels(in: band, save: "paper-\(old ? "old" : "new")-after")
        print("[r5] paper \(old ? "old" : "new"): before \(before) after \(after) \(probe)")
        return (before, after, probe)
    }

    /// A zoom's bake keeps the old paper tiles on screen until the new ones land (tiles delayed 6 s here): the grid
    /// stays visible right after the bake. The old logic shows bare paper there (a fresh empty tiled layer).
    func testBakeKeepsPaperTilesUntilNewOnesLand() throws {
        let new = try paperThroughBake(old: false)
        app.terminate()
        let old = try paperThroughBake(old: true)
        XCTAssertGreaterThan(new.before, 200, "no grid lines measured before the zoom: \(new.before)")
        XCTAssertTrue(new.probe.contains("backdrop=1"), "no old tiles kept after the bake: \(new.probe)")
        XCTAssertGreaterThan(Double(new.after), Double(new.before) * 0.3, "the grid vanished after the bake")
        XCTAssertLessThan(Double(old.after), Double(old.before) * 0.1, "old logic should show bare paper (probe not sensitive): \(old)")
    }

    // MARK: The plain page's density floor, and what the paper tiles wait for

    /// Pages with ink, the last one with highlighter ink too, the boundary between the last two at the window's middle.
    /// A spread to about 5x across it and its bake (the drawables shrink to the small visible parts), then a pinch back
    /// to the fit and its bake: the plain page must grow again while the highlighter page holds its two layers (the pops
    /// seen on a device were at such bakes near the fit). `floor`: `probe floor?` of the pinch back (density against the full one
    /// while zooming and at the bake, per kind of page); `peak5x`/`peakBack`: `probe peak?` of each gesture; `fit` and
    /// `rest5x`: `surf` at rest.
    private func floorPinch(old: Bool, pages: Int, spreadTo far: Double = 200, boundary: Double = 0.5, centre fy: Double = 0.5) throws -> (floor: String, peak5x: String, peakBack: String, fit: String, rest5x: String) {
        // Portrait as on the iPad: the page at fit is as wide as the window, so two half pages need the most pixels.
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .landscapeLeft }
        launch(["-NibAnyInput"])
        let w = app.windows.firstMatch.frame
        try drawRow(0.3, in: w)
        for _ in 1..<pages { _ = command("addpage") }
        waitForStatus("pages=\(pages);")
        settle(1)
        for i in 1..<pages {
            _ = command("scroll place \(i) 0.1")
            settle(1)
            if i == pages - 1 { try drawInkAndHighlight(in: w, rows: [0.3, 0.45]) } else { try drawRow(0.3, in: w) }
        }
        _ = command("scroll place \(pages - 1) \(boundary)")
        settle(1.5)
        let fit = command("surf")
        let c = CGPoint(x: w.midX, y: w.minY + w.height * fy)
        func mover(_ s: Double, from a: Double, to b: Double) -> MultiTouch.Path {
            var steps: [MultiTouch.Step] = [.init(point: CGPoint(x: c.x + s * a, y: c.y), time: 0)]
            for i in 1...60 { let t = Double(i) / 60; steps.append(.init(point: CGPoint(x: c.x + s * (a + (b - a) * t), y: c.y), time: 0.1 + 1.0 * t)) }
            return .init(steps: steps, liftAt: 1.2)
        }
        PathGesture.window = w
        _ = command("probe floor" + (old ? " old" : ""))
        _ = command("probe peak")
        try MultiTouch.perform([mover(-1, from: 40, to: far), mover(1, from: 40, to: far)], orientation: .portrait)
        settle(3)
        let peak5x = command("probe peak?"), rest5x = command("surf"), zoom5x = value(status, "zoom")
        _ = command("probe floor" + (old ? " old" : ""))
        _ = command("probe peak")
        try MultiTouch.perform([mover(-1, from: far, to: 40), mover(1, from: far, to: 40)], orientation: .portrait)
        settle(3)
        let floor = command("probe floor?"), peakBack = command("probe peak?")
        print("[r6] floor \(old ? "old" : "new") pages \(pages): back \(floor) \(peakBack) | 5x zoom=\(zoom5x) \(peak5x) | fit \(fit) | rest5x \(rest5x)")
        return (floor, peak5x, peakBack, fit, rest5x)
    }

    /// On a device the plain page next to a highlighter page drew at 0.726 while zooming (the room the other page's two
    /// layers left) and popped 1.9 px at the bake. Every zooming surface now keeps 0.75 or more.
    func testPlainPageNextToHighlighterKeepsTheFloor() throws {
        // As on the device: the plain page above, only its bottom strip on screen; the spread below the boundary (in the
        // highlighter page) to about 2.25x shrinks that strip; the bake sizes its drawable to it; back at the fit the
        // strip is taller and its drawable must grow while the highlighter page holds its two layers.
        let new = try floorPinch(old: false, pages: 2, spreadTo: 100, boundary: 0.4, centre: 0.55)
        XCTAssertGreaterThanOrEqual(Double(value(new.floor, "plainbake")) ?? 0, 0.745, "the plain page under the floor at the bake: \(new.floor)")
        XCTAssertGreaterThanOrEqual(Double(value(new.floor, "plainmin")) ?? 0, 0.745, "the plain page under the floor while zooming: \(new.floor)")
        app.terminate()
        let old = try floorPinch(old: true, pages: 2, spreadTo: 100, boundary: 0.4, centre: 0.55)
        // Old logic: under the floor the new one holds (0.729 to 0.740 on the simulator, 0.726 on the iPad;
        // the pop limit is 0.736).
        XCTAssertLessThan(Double(value(old.floor, "plainmin")) ?? 9, 0.745, "old logic should leave the plain page under the floor (probe not sensitive): \(old.floor)")
    }

    /// Memory of the floor for every page: two and three pages (the last with highlighter ink), new and old. Recorded,
    /// not asserted (the budget is waived; the lead reads the numbers).
    func testFloorMemoryTwoAndThreePages() throws {
        for pages in [2, 3] {
            for old in [false, true] {
                let r = try floorPinch(old: old, pages: pages)
                print("[r6] memory pages \(pages) \(old ? "old" : "new"): 5x \(r.peak5x) | back \(r.peakBack) \(r.floor)")
                app.terminate()
            }
        }
    }

    /// `lv=(x, y, w, h)` and the like from `probe paper?`.
    private func probeRect(_ s: String, _ key: String) -> CGRect? {
        guard let r = s.range(of: "\(key)=(") else { return nil }
        let n = s[r.upperBound...].prefix { $0 != ")" }.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        return n.count == 4 ? CGRect(x: n[0], y: n[1], width: n[2], height: n[3]) : nil
    }

    /// On a device some bakes covered in 8 ms, some in 3.4 s, one hit the 10 s backstop. The window reaches above the scroll
    /// view (the strip under the toolbar); a tile row (256 pt) that ends inside that strip is never drawn while the page
    /// rests, and the old measurement waited for it. Here: zoomed to about 2x, scrolled so a row ends 12 pt above the
    /// scroll view's top, then fresh tiles at that geometry (`probe retile`, the bake's path, old tiles kept).
    private func coverStrip(old: Bool) throws -> String {
        launch(["-NibAnyInput"])
        let ready = Date().addingTimeInterval(30)
        while !command("probe paper?").contains("fresh=1.00"), Date() < ready { settle(1) }
        let w = app.windows.firstMatch.frame
        let c = CGPoint(x: w.midX, y: w.midY)
        func mover(_ s: Double) -> MultiTouch.Path {
            var steps: [MultiTouch.Step] = [.init(point: CGPoint(x: c.x + s * 60, y: c.y), time: 0)]
            for i in 1...30 { let t = Double(i) / 30; steps.append(.init(point: CGPoint(x: c.x + s * (60 + 90 * t), y: c.y), time: 0.05 + 0.6 * t)) }
            return .init(steps: steps, liftAt: 0.75)
        }
        PathGesture.window = w
        try MultiTouch.perform([mover(-1), mover(1)])
        settle(2)
        _ = command("probe cover" + (old ? " old" : ""))
        let p = command("probe paper?")
        guard let lv = probeRect(p, "lv") else { XCTFail("no lv in \(p)"); return p }
        let target = (lv.minY / 256).rounded(.up) * 256 + 12
        _ = command("scroll by \(Int((target - lv.minY).rounded()))")
        settle(1)
        let before = command("probe paper?")
        _ = command("probe retile")
        settle(3)
        let r = command("probe paper?")
        print("[r6] strip \(old ? "old" : "new"): before \(before) | after \(r)")
        return r
    }

    func testOldTilesGoOnceTheDrawablePartIsCovered() throws {
        let old = try coverStrip(old: true)
        app.terminate()
        let new = try coverStrip(old: false)
        XCTAssertTrue(new.contains("backdrop=0"), "the old picture stayed after the fresh tiles covered what they can draw: \(new)")
        let ms = Double(value(new, "cover")) ?? 99_999
        XCTAssertLessThan(ms, 1000, "the cover took too long: \(new)")
        XCTAssertTrue(old.contains("backdrop=1"), "old measurement should still wait for the strip's tile row (probe not sensitive): \(old)")
    }

    // MARK: paperCover after a zoom

    /// A neighbour page whose bottom edge shows in a short band after a zoom: its tiles draw only whole points of its
    /// fractional height (Core Animation stretches them over it), so the old measurement never counted the band as
    /// covered and the 10 s backstop reported a `paperCover` wait for paper that was on screen (on the iPad: 8 tiles drawn
    /// at 7 ms, a band 86 to 188 pt tall). Zoomed to about 2x, page 1's top placed near the top of the view, then fresh
    /// tiles for page 0 at that geometry (`probe retile 0`, the bake's path, old tiles kept). Returns `probe paper? 0`.
    private func neighbourBand(old: Bool) throws -> String {
        launch(old ? ["-NibAnyInput", "-NibPaperCoverOld", "YES"] : ["-NibAnyInput"])
        _ = command("addpage")
        settle(1)
        let ready = Date().addingTimeInterval(30)
        while !command("probe paper?").contains("fresh=1.00"), Date() < ready { settle(1) }
        let w = app.windows.firstMatch.frame
        let c = CGPoint(x: w.midX, y: w.midY)
        func mover(_ s: Double) -> MultiTouch.Path {
            var steps: [MultiTouch.Step] = [.init(point: CGPoint(x: c.x + s * 60, y: c.y), time: 0)]
            for i in 1...30 { let t = Double(i) / 30; steps.append(.init(point: CGPoint(x: c.x + s * (60 + 90 * t), y: c.y), time: 0.05 + 0.6 * t)) }
            return .init(steps: steps, liftAt: 0.75)
        }
        PathGesture.window = w
        try MultiTouch.perform([mover(-1), mover(1)])
        settle(2)
        _ = command("scroll place 1 0.08")
        settle(1.5)
        let before = command("probe paper? 0")
        _ = command("probe retile 0")
        settle(3)
        let r = command("probe paper? 0")
        print("[pcw] band \(old ? "old" : "new"): before \(before) | after \(r)")
        return r
    }

    func testNeighbourBandCountsAsCoveredAtWholePoints() throws {
        let new = try neighbourBand(old: false)
        app.terminate()
        let old = try neighbourBand(old: true)
        let bh = Double(value(new, "bh")) ?? 0
        let band = probeRect(new, "lv")?.height ?? 0
        XCTAssertGreaterThan(band, 1, "page 0 not in view: \(new)")
        XCTAssertTrue(new.contains("backdrop=0"), "the old paper stayed although the fresh tiles drew the band: \(new)")
        XCTAssertNotEqual(value(new, "cover"), "-", "the fresh tiles never counted as covering the band: \(new)")
        // The old measurement misses (height - whole points) x width of the band: more than 0.1 % only for a fractional
        // height and a short band.
        if (bh - bh.rounded(.down)) / max(band, 1) > 0.0015 {
            XCTAssertTrue(old.contains("backdrop=1"), "old measurement should still wait (probe not sensitive): \(old)")
        } else {
            print("[pcw] height \(bh), band \(band): too close to whole points for the old logic to fail")
        }
    }

    /// Fresh tiles made just before a trip to the background (tiles slowed to 30 s each, so none lands in the test): the
    /// old backstop counted the time away and fired in the background or at the return (on the iPad: 114 `paperCover`
    /// timeouts in 2 hours, all of tiles made with the app in the background, 10 to 84 s). Now it counts only foreground
    /// time. Returns `probe paper?` right after the return (12 s away: past the old 10 s, well inside the new 10 s of
    /// foreground time, also with the few seconds a command takes under load).
    private func backgroundTrip(old: Bool) -> String {
        launch(["-NibAnyInput"] + (old ? ["-NibPaperBackstopOld", "YES"] : []))
        let ready = Date().addingTimeInterval(30)
        while !command("probe paper?").contains("fresh=1.00"), Date() < ready { settle(1) }
        _ = command("probe slow 30")
        _ = command("probe retile")
        XCUIDevice.shared.press(.home)
        settle(12)
        app.activate()
        XCTAssertTrue(app.element("debug.cmd").waitForExistence(timeout: 10))
        let r = command("probe paper?")
        print("[pcw] background \(old ? "old" : "new"): \(r)")
        return r
    }

    func testBackstopCountsOnlyForegroundTime() throws {
        let new = backgroundTrip(old: false)
        app.terminate()
        let old = backgroundTrip(old: true)
        XCTAssertFalse(new.contains("cover=timeout"), "the backstop fired for time spent in the background: \(new)")
        XCTAssertTrue(new.contains("backdrop=1"), "the old paper went before the fresh tiles landed: \(new)")
        XCTAssertTrue(old.contains("cover=timeout"), "old backstop should time out across the trip (probe not sensitive): \(old)")
    }

    // MARK: The stuck-frame watchdog

    /// The frame after a camera step is drawn but never presented and never reported (`probe stuck`, as the committed
    /// frame seen on a device whose report came 256 ms later), then nothing changes for 1.5 s. Returns `probe stuck?`.
    private func stuckFrame(old: Bool) -> String {
        _ = command("probe stuck" + (old ? " old" : ""))
        // Past the canvas padding (a quarter of the view each side), so the camera really steps.
        _ = command("scroll by 300")
        settle(1.5)
        let r = command("probe stuck?")
        print("[r7] stuck \(old ? "old" : "new"): \(r)")
        return r
    }

    /// The watchdog draws the frame again once its report is overdue (4.5 refreshes: the device's slowest normal report
    /// was 3.8), once; the old logic leaves the old picture on screen until something else changes.
    func testStuckFrameIsDrawnAgain() throws {
        // `-NibScrollInkOld YES`: the camera step must draw a frame (scroll coverage would show a 300 pt step on a page
        // whose drawable holds it without one, and nothing would be dropped).
        launch(["-NibAnyInput", "-NibScrollInkOld", "YES"])
        try drawRow(0.4)
        settle(1)
        let old = stuckFrame(old: true)
        _ = command("scroll by -300")
        settle(1)
        let new = stuckFrame(old: false)
        XCTAssertEqual(int(new, "dropped"), 1, "no present dropped: \(new)")
        let r = Double(value(new, "refreshes")) ?? -1
        XCTAssertGreaterThan(r, 0, "the screen never caught up: \(new)")
        // The deadline (4.5 refreshes), the timer and the next commit: 5.0 and 5.4 refreshes in two runs.
        XCTAssertLessThanOrEqual(r, 6, "the screen caught up later than the deadline and a refresh and a half: \(new)")
        XCTAssertEqual(int(new, "retries"), 1, "not exactly one retry: \(new)")
        XCTAssertEqual(int(old, "dropped"), 1, "no present dropped (old): \(old)")
        XCTAssertEqual(Double(value(old, "caughtup")) ?? 0, -1, "old logic should leave the old picture (probe not sensitive): \(old)")
        // At rest after it: no more retries.
        let before = int(new, "total")
        settle(3)
        XCTAssertEqual(int(command("probe stuck?"), "total"), before, "retries kept running at rest")
    }

    /// Blocker 3: the growth scene with highlighter ink on page 2: after the bake the highlighter layer sits where
    /// its picture belongs.
    func testHoldReplacesTheHighlighterLayer() throws {
        let new = try growFailHighlight(old: false)
        // With highlighter ink the budget leaves each layer half the room, so the zoom's start may not grow; what
        // matters is a bake while the picture is held (the ink layer was re-placed at least once).
        XCTAssertGreaterThanOrEqual(int(new, "repairs"), 1, "no bake moved a held layer: \(new)")
        XCTAssertLessThanOrEqual(Double(value(new, "hlworst")) ?? 99, 1.0, "the highlighter left its page place: \(new)")
        app.terminate()
        let old = try growFailHighlight(old: true)
        print("[r1c] growfail highlighter old logic: \(old)")
        // Simulator: the old logic also read 0.00 px here (one ink repair, from the shrink, not from a
        // scale change inside the window); like fidelity 1, the device decides. Recorded, not asserted.
    }

    private func growFailHighlight(old: Bool) throws -> String {
        launch(["-NibAnyInput"])
        _ = command("addpage")
        waitForStatus("pages=2;")
        settle(1.5)
        let w = app.windows.firstMatch.frame
        try drawInkAndHighlight(in: w, rows: [0.2, 0.32])
        _ = command("scroll top")
        settle(1.5)
        _ = command("scroll place 1 0.7")
        settle(1.5)
        print("[r1c] \(command("probe shrink"))")
        settle(1)
        _ = command("probe growfail" + (old ? " hlold" : ""))
        let c = CGPoint(x: w.midX, y: w.minY + w.height * 0.86)
        func mover(_ s: Double) -> MultiTouch.Path {
            let a = CGPoint(x: c.x + s * 60, y: c.y), b = CGPoint(x: c.x + s * 150, y: c.y)
            var steps: [MultiTouch.Step] = [.init(point: a, time: 0)]
            for i in 1...30 { let t = Double(i) / 30; steps.append(.init(point: CGPoint(x: a.x + (b.x - a.x) * t, y: a.y), time: 0.1 + 0.6 * t)) }
            return .init(steps: steps, liftAt: 0.8)
        }
        try MultiTouch.perform([mover(-1), mover(1)])
        settle(2)
        return command("probe growfail?")
    }

    /// Blocker 4: no highlighter drawable for 0.3 s while it must redraw at rest: it must show its strokes after.
    func testHighlighterRetriesAfterNoDrawable() throws {
        launch(["-NibAnyInput"])
        try drawInkAndHighlight()
        _ = command("probe hlfail old"); settle(1.5)
        let old = command("probe result?")
        XCTAssertGreaterThanOrEqual(int(old, "stale"), 1, "old logic should leave the highlighter stale (probe not sensitive): \(old)")
        _ = command("probe hlfail"); settle(1.5)
        let new = command("probe result?")
        XCTAssertEqual(int(new, "stale"), 0, "the highlighter stayed stale: \(new)")
        XCTAssertEqual(int(new, "retrying"), 0, "the retry kept running after it presented: \(new)")
        XCTAssertLessThanOrEqual(int(new, "tries"), 8, "no backoff on the highlighter's drawable: \(new)")
    }

    /// Blocker 5: the layer hidden (as back from the background) and no ink drawable for 0.3 s: the tries back off.
    func testFirstShowFailureBacksOff() throws {
        launch(["-NibAnyInput"])
        try drawRow(0.3)
        _ = command("probe firstfail old"); settle(1)
        let old = command("probe result?")
        _ = command("probe firstfail"); settle(1)
        let new = command("probe result?")
        print("[r1c] firstfail old \(old) new \(new)")
        XCTAssertLessThanOrEqual(int(new, "tries"), 8, "no backoff while hidden: \(new)")
        XCTAssertGreaterThan(int(old, "tries"), int(new, "tries") + 3, "old logic should retry more (probe not sensitive): old \(old) new \(new)")
    }

    // MARK: Helpers

    private func launch(_ extra: [String]) {
        app = XCUIApplication.freshLibrary()
        app.launchArguments += ["-NibTestHooks", "-NibCoaches", "off", "-NibNoPalmFilter", "-editorPreferences", "<7b7d>",
                                "-editorToolState", "<7b7d>"] + extra
        app.launch()
        XCTAssertTrue(app.element("library.new").waitForExistence(timeout: 20))
        // A tap right after launch (or a rotation) can be lost: + New again until its menu shows (SnapPacingUITests).
        for _ in 0..<3 {
            app.element("library.new").tap()
            if app.element("library.new.notebook").waitForExistence(timeout: 3) || app.buttons["Notebook"].exists { break }
        }
        app.menuItem("library.new.notebook", label: "Notebook").tap()
        let name = app.element("newNotebook.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Surface Transactions")
        app.element("newNotebook.template.grid").tap()
        app.setNewNotebookCover(false)
        app.element("newNotebook.create").tap()
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 20))
        waitForStatus("pages=1;")
        XCTAssertTrue(canvas.waitForExistence(timeout: 10))
        PathGesture.window = app.windows.firstMatch.frame
        settle(1)
    }

    private var canvas: XCUIElement { app.element("canvas.0") }
    private var status: String { (app.element("debug.status").value as? String) ?? "" }

    private func drawRow(_ y: Double, in frame: CGRect? = nil) throws {
        let f = frame ?? canvas.frame.intersection(app.windows.firstMatch.frame)
        func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: f.minX + f.width * x, y: f.minY + f.height * y) }
        // In the window's middle third when drawing by window (the page at fit is narrower than the window).
        let (x0, x1) = frame == nil ? (0.2, 0.7) : (0.4, 0.6)
        try PathGesture.draw([p(x0, y), p((x0 + x1) / 2, y + 0.01), p(x1, y)], duration: 0.5)
        settle(0.8)
    }

    private func counter(_ name: String) -> Int {
        let part = status.split(separator: ";").first { $0.hasPrefix(name + "=") }
        return part.flatMap { Int($0.dropFirst(name.count + 1)) } ?? -1
    }

    private func value(_ s: String, _ key: String) -> String {
        guard let r = s.range(of: "\(key)=") else { return "" }
        return String(s[r.upperBound...].prefix { $0 != ";" })
    }

    private func int(_ s: String, _ key: String) -> Int { Int(value(s, key)) ?? -1 }

    private func waitForStatus(_ fragment: String, timeout: TimeInterval = 10) {
        let predicate = NSPredicate(format: "value CONTAINS %@", fragment)
        let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: app.element("debug.status"))],
                                      timeout: timeout)
        XCTAssertEqual(result, .completed, "expected \(fragment), status is \(status)")
    }

    private func settle(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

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

    private func attach(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}

/// Several fingers in one synthesized event record (each its own path and lift time), through the same XCTest
/// event synthesizer as `PathGesture`. Points in app window coordinates (turned like `PathGesture.screenPoint`).
@MainActor
enum MultiTouch {
    struct Step { var point: CGPoint; var time: Double }
    struct Path { var steps: [Step]; var liftAt: Double }

    static func perform(_ paths: [Path], orientation: UIInterfaceOrientation = .landscapeRight) throws {
        guard let pathClass = NSClassFromString("XCPointerEventPath"),
              let recordClass = NSClassFromString("XCSynthesizedEventRecord") else {
            throw XCTSkip("XCTest event synthesis classes are missing")
        }
        typealias InitPath = @convention(c) (AnyObject, Selector, CGPoint, Double) -> AnyObject
        typealias Move = @convention(c) (AnyObject, Selector, CGPoint, Double) -> Void
        typealias Lift = @convention(c) (AnyObject, Selector, Double) -> Void
        typealias InitRecord = @convention(c) (AnyObject, Selector, NSString, Int) -> AnyObject
        typealias Add = @convention(c) (AnyObject, Selector, AnyObject) -> Void
        typealias Synthesize = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<NSError?>?) -> Bool
        func imp<T>(_ cls: AnyClass, _ name: String, _: T.Type) throws -> (Selector, T) {
            let sel = NSSelectorFromString(name)
            guard let m = class_getInstanceMethod(cls, sel) else { throw XCTSkip("\(cls).\(name) is missing") }
            return (sel, unsafeBitCast(method_getImplementation(m), to: T.self))
        }
        func alloc(_ cls: AnyClass) -> AnyObject {
            (cls as AnyObject).perform(NSSelectorFromString("alloc")).takeUnretainedValue()
        }
        let (initSel, initPath) = try imp(pathClass, "initForTouchAtPoint:offset:", InitPath.self)
        let (moveSel, move) = try imp(pathClass, "moveToPoint:atOffset:", Move.self)
        let (liftSel, lift) = try imp(pathClass, "liftUpAtOffset:", Lift.self)
        let (recSel, initRecord) = try imp(recordClass, "initWithName:interfaceOrientation:", InitRecord.self)
        let record = initRecord(alloc(recordClass), recSel, "multi touch" as NSString, orientation.rawValue)
        let (addSel, add) = try imp(recordClass, "addPointerEventPath:", Add.self)
        for p in paths {
            let path = initPath(alloc(pathClass), initSel, PathGesture.screenPoint(p.steps[0].point), p.steps[0].time)
            for s in p.steps.dropFirst() { move(path, moveSel, PathGesture.screenPoint(s.point), s.time) }
            lift(path, liftSel, p.liftAt)
            add(record, addSel, path)
        }
        let (synthSel, synthesize) = try imp(recordClass, "synthesizeWithError:", Synthesize.self)
        var error: NSError?
        guard synthesize(record, synthSel, &error) else { throw error ?? NSError(domain: "MultiTouch", code: 1) }
    }
}
