import XCTest
import CoreGraphics
@testable import NibInkLab

/// D15 (camera continuity) and the D10 extension for a layer moved without a frame. Each case is built from the
/// shapes found in field logs.
final class CameraContinuityTests: XCTestCase {
    static let page: UInt64 = 0xABCD
    let surf: UInt32 = 1
    let place = Placement(pageRect: CGRect(x: 0, y: 0, width: 600, height: 800), pixelsPerPoint: 2)
    let device: [String: Any] = ["format": "nib.field", "launch": "dev", "device": "iPad16,3", "screen": ["scale": 2, "maxFPS": 120]]

    func run(_ e: FieldEncoder) -> InkRun { InkRun(label: "t", chunks: [try! FieldDecoder.decode(e.chunk(header: device))]) }
    func cam(_ y: Double, scale: Double = 2, pinch: CGPoint? = nil) -> Camera {
        Camera(page: Self.page, visible: CGRect(x: 100, y: y, width: 300, height: 360), scale: scale, pinch: pinch, touches: pinch == nil ? 0 : 2)
    }

    /// A steady scroll (40 pt per frame) passes rule A; the same scroll with one 300 pt step fails it.
    func testScrollJumpFailsRuleA() {
        func make(jump: Bool) -> InkRun {
            var e = FieldEncoder()
            e.layer(surf, .surface, page: Self.page, time: 0)
            var y = 0.0
            for f in 0..<40 {
                y += 20 + (jump && f == 20 ? 150 : 0)
                let t = 1 + Double(f) / 120
                e.camera(cam(y), gesture: .scroll, time: t)
                e.commit(time: t + 0.001)
            }
            return run(e)
        }
        XCTAssertEqual(Detectors().d15(make(jump: false)).verdict, .pass)
        XCTAssertEqual(Detectors().d15(make(jump: true)).verdict, .fail)
    }

    /// A bounce at the zoom limit: the scale drops from 6.9 to 5.4 in one step (rule A, scale).
    func testScaleStepFailsRuleA() {
        var e = FieldEncoder()
        e.layer(surf, .surface, page: Self.page, time: 0)
        e.camera(cam(100, scale: 6.9), gesture: .pinch, time: 1)
        e.camera(cam(100, scale: 5.4), gesture: .pinch, time: 1.008)
        XCTAssertEqual(Detectors().d15(run(e)).verdict, .fail)
    }

    /// An intended move (navigation, rotation, opening: `jump`) is not judged; the same move as `layout` is,
    /// also after a pause (layout pairs and gaps used to be exempt).
    func testJumpIsNotJudgedButLayoutIs() {
        func make(_ g: Gesture, gap: Double) -> InkRun {
            var e = FieldEncoder()
            e.layer(surf, .surface, page: Self.page, time: 0)
            e.camera(cam(100), gesture: .layout, time: 1)
            e.camera(cam(500, scale: 3), gesture: g, time: 1 + gap)
            e.camera(cam(500, scale: 3), gesture: .scroll, time: 1.02 + gap)
            return run(e)
        }
        XCTAssertNotEqual(Detectors().d15(make(.jump, gap: 0.01)).verdict, .fail)
        XCTAssertEqual(Detectors().d15(make(.layout, gap: 0.01)).verdict, .fail)
        XCTAssertEqual(Detectors().d15(make(.layout, gap: 2)).verdict, .fail)
        XCTAssertNotEqual(Detectors().d15(make(.jump, gap: 2)).verdict, .fail)
    }

    /// A page that left the screen (a record with no visible rect) starts over when it comes back.
    func testPageLeaveStartsOver() {
        var e = FieldEncoder()
        e.layer(surf, .surface, page: Self.page, time: 0)
        e.camera(cam(100), gesture: .scroll, time: 1)
        e.camera(Camera(page: Self.page, visible: .null, scale: 0), gesture: .scroll, time: 1.5)
        e.camera(cam(900), gesture: .scroll, time: 3)
        XCTAssertNotEqual(Detectors().d15(run(e)).verdict, .fail)
    }

    /// Rule B at a touch count change: lifting a finger must not move the view more than a few points.
    func testTouchChangeJumpFailsRuleB() {
        func make(move: Double) -> InkRun {
            var e = FieldEncoder()
            e.layer(surf, .surface, page: Self.page, time: 0)
            let p = CGPoint(x: 250, y: 280)
            e.camera(Camera(page: Self.page, visible: CGRect(x: 100, y: 100, width: 300, height: 360), scale: 2, pinch: p, touches: 2),
                     gesture: .pinch, time: 1)
            e.camera(Camera(page: Self.page, visible: CGRect(x: 100, y: 100 + move, width: 300, height: 360), scale: 2, pinch: p, touches: 1),
                     gesture: .pinch, time: 1.008)
            return run(e)
        }
        XCTAssertEqual(Detectors().d15(make(move: 5)).verdict, .pass)
        XCTAssertEqual(Detectors().d15(make(move: 40)).verdict, .fail)
    }

    /// Rule D: two transaction presents of one layer in one commit.
    func testTwoPresentsInOneCommitFailRuleD() {
        func make(two: Bool) -> InkRun {
            var e = FieldEncoder()
            e.layer(surf, .surface, page: Self.page, time: 0)
            e.camera(cam(100), gesture: .scroll, time: 1)
            e.present(surf, seq: 1, content: 1, strokes: [1], camera: cam(100), placement: place, flags: .transaction, time: 1.001)
            if two { e.present(surf, seq: 2, content: 2, strokes: [1], camera: cam(100), placement: place, flags: .transaction, time: 1.002) }
            e.commit(time: 1.003)
            return run(e)
        }
        XCTAssertEqual(Detectors().d15(make(two: false)).verdict, .pass)
        XCTAssertEqual(Detectors().d15(make(two: true)).verdict, .fail)
    }

    /// Rule C across commits: the camera moves, the frame on screen stays the old one. One held refresh
    /// passes; 100 ms of stale ink fails.
    func testStaleShownFrameFailsRuleC() {
        func make(redrawAfter: Double) -> InkRun {
            var e = FieldEncoder()
            e.layer(surf, .surface, page: Self.page, time: 0)
            e.camera(cam(100), gesture: .scroll, time: 1)
            e.present(surf, seq: 1, content: 1, strokes: [1], camera: cam(100), placement: place, flags: .transaction, time: 1.001)
            e.commit(time: 1.002)
            e.camera(cam(110), gesture: .scroll, time: 1.01)
            e.commit(time: 1.011)
            e.present(surf, seq: 2, content: 2, strokes: [1], camera: cam(110), placement: place, flags: .transaction, time: 1.011 + redrawAfter)
            e.commit(time: 1.012 + redrawAfter)
            return run(e)
        }
        XCTAssertEqual(Detectors().d15(make(redrawAfter: 0.008)).verdict, .pass)
        XCTAssertEqual(Detectors().d15(make(redrawAfter: 0.1)).verdict, .fail)
    }

    /// Rule C, scroll coverage: a frame flagged `covers` drew more of the page than the visible part. A
    /// scroll inside that placement at the same scale needs no new frame; a scroll out of it, another scale, or the
    /// same frame without the flag is stale ink.
    func testCoverageFrameShowsScrollInsideItsPlacement() {
        func make(to y: Double, scale: Double = 2, flagged: Bool = true) -> InkRun {
            var e = FieldEncoder()
            e.layer(surf, .surface, page: Self.page, time: 0)
            e.camera(cam(100), gesture: .scroll, time: 1)
            let drawn = Placement(pageRect: CGRect(x: 100, y: 50, width: 300, height: 600), pixelsPerPoint: 4)
            e.present(surf, seq: 1, content: 1, strokes: [1], camera: cam(100), placement: drawn,
                      flags: flagged ? [.transaction, .covers] : .transaction, time: 1.001)
            e.commit(time: 1.002)
            for f in 1...12 {
                let t = 1.002 + Double(f) / 120
                e.camera(cam(100 + (y - 100) * Double(f) / 12, scale: f == 12 ? scale : 2), gesture: .scroll, time: t)
                e.commit(time: t + 0.001)
            }
            e.commit(time: 1.5)
            return run(e)
        }
        func ruleC(_ r: InkRun) -> String { Detectors().d15(r).findings.first ?? "" }
        // 100 to 280: the visible part (360 tall) ends at 640, inside the drawn 50 to 650.
        XCTAssertTrue(ruleC(make(to: 280)).contains("rule C 0 stale"), ruleC(make(to: 280)))
        XCTAssertEqual(Detectors().d15(make(to: 280)).verdict, .pass)
        XCTAssertFalse(ruleC(make(to: 320)).contains("rule C 0 stale"), ruleC(make(to: 320)))
        XCTAssertFalse(ruleC(make(to: 280, flagged: false)).contains("rule C 0 stale"))
        XCTAssertFalse(ruleC(make(to: 280, scale: 2.2)).contains("rule C 0 stale"))
    }

    /// Rule B: the page point under the pinch centre drifts 10 pt on screen in one step.
    func testPinchAnchorDriftFailsRuleB() {
        func make(drift: Double) -> InkRun {
            var e = FieldEncoder()
            e.layer(surf, .surface, page: Self.page, time: 0)
            for f in 0..<10 {
                let p = CGPoint(x: 250 + (f == 5 ? drift : 0), y: 280)
                e.camera(cam(100, scale: 2 + Double(f) * 0.05, pinch: p), gesture: .pinch, time: 1 + Double(f) / 120)
            }
            return run(e)
        }
        XCTAssertEqual(Detectors().d15(make(drift: 0)).verdict, .pass)
        XCTAssertEqual(Detectors().d15(make(drift: 5)).verdict, .fail)
    }

    /// Rule C, the field case (afternoon-try seq 4244 and 4245): in one transaction a frame for a bake's middle
    /// camera reached the screen and the frame for the final camera never did.
    func testShownFrameForAnotherCameraFailsRuleC() {
        func make(firstShown: Bool) -> InkRun {
            var e = FieldEncoder()
            e.layer(surf, .surface, page: Self.page, time: 0)
            e.camera(cam(100), gesture: .pinch, time: 1)
            e.present(surf, seq: 1, content: 1, strokes: [1], camera: cam(100), placement: place, time: 1.001)
            e.commit(time: 1.002)
            e.presented(surf, seq: 1, at: 1.01, time: 1.011)
            e.camera(cam(20), gesture: .bake, time: 1.2)
            e.present(surf, seq: 2, content: 2, strokes: [1], camera: cam(20), placement: place, time: 1.201)
            e.camera(cam(100), gesture: .layout, time: 1.202)
            e.present(surf, seq: 3, content: 3, strokes: [1], camera: cam(100), placement: place, time: 1.203)
            e.commit(time: 1.204)
            e.presented(surf, seq: 2, at: firstShown ? 1.21 : 0, time: 1.211)
            e.presented(surf, seq: 3, at: firstShown ? 0 : 1.21, time: 1.212)
            e.commit(time: 1.95)
            return run(e)
        }
        XCTAssertEqual(Detectors().d15(make(firstShown: true)).verdict, .fail)
        // The middle step is still in the camera records (rule A), so judge rule C alone by its count.
        let ok = Detectors().d15(make(firstShown: false))
        XCTAssertTrue(ok.findings.first?.contains("rule C 0 stale") == true, ok.findings.first ?? "")
    }

    /// D10 on the device: a frame that moved the layer and never reached the screen, with no shown frame
    /// within one refresh.
    func testUnshownMovingFrameFailsD10() {
        func make(nextShownAfter: Double?) -> InkRun {
            var e = FieldEncoder()
            e.layer(surf, .surface, page: Self.page, time: 0)
            e.present(surf, seq: 1, content: 1, strokes: [1], camera: cam(100), placement: place, flags: .transaction, time: 1)
            e.commit(time: 1.001)
            e.presented(surf, seq: 1, at: 1.01, time: 1.011)
            e.present(surf, seq: 2, content: 2, strokes: [1], camera: cam(200), placement: place, flags: .transaction, time: 1.02)
            e.commit(time: 1.021)
            e.presented(surf, seq: 2, at: 0, time: 1.03)
            if let nextShownAfter {
                e.present(surf, seq: 3, content: 3, strokes: [1], camera: cam(200), placement: place, flags: .transaction, time: 1.02 + nextShownAfter)
                e.commit(time: 1.021 + nextShownAfter)
                e.presented(surf, seq: 3, at: 1.03 + nextShownAfter, time: 1.031 + nextShownAfter)
            }
            e.commit(time: 2)
            return run(e)
        }
        XCTAssertEqual(Detectors().d10(make(nextShownAfter: 0.008)).verdict, .pass)
        // Never replaced by a shown frame: the old picture stays in the new place.
        XCTAssertEqual(Detectors().d10(make(nextShownAfter: nil)).verdict, .fail)
    }

    /// Performance B: a moving frame that never showed because the next one replaced it before any refresh
    /// (display waking from idle: nothing reached the screen in between) is not judged; with a refresh in
    /// between (another frame on screen) it is.
    func testSupersededMoveIsNotJudged() {
        func make(refreshBetween: Bool) -> InkRun {
            var e = FieldEncoder()
            e.layer(surf, .surface, page: Self.page, time: 0)
            e.layer(2, .surface, page: 0xBEEF, time: 0)
            e.present(surf, seq: 1, content: 1, strokes: [1], camera: cam(100), placement: place, flags: .transaction, time: 1)
            e.commit(time: 1.001)
            e.presented(surf, seq: 1, at: 1.01, time: 1.011)
            e.present(surf, seq: 2, content: 2, strokes: [1], camera: cam(200), placement: place, flags: .transaction, time: 3)
            e.commit(time: 3.001)
            e.presented(surf, seq: 2, at: 0, time: 3.002)
            if refreshBetween {
                e.present(2, seq: 1, content: 1, strokes: [2], camera: Camera(page: 0xBEEF, visible: CGRect(x: 0, y: 0, width: 10, height: 10), scale: 2),
                          placement: place, flags: .transaction, time: 3.003)
                e.commit(time: 3.004)
                e.presented(2, seq: 1, at: 3.02, time: 3.021)
            }
            e.present(surf, seq: 3, content: 3, strokes: [1], camera: cam(200), placement: place, flags: .transaction, time: 3.03)
            e.commit(time: 3.031)
            e.presented(surf, seq: 3, at: 3.045, time: 3.046)
            return run(e)
        }
        XCTAssertEqual(Detectors().d10(make(refreshBetween: false)).verdict, .pass)
        XCTAssertEqual(Detectors().d10(make(refreshBetween: true)).verdict, .fail)
    }

    /// D10 extension: a commit that moves the ink layer with no frame of that layer.
    func testLayerMovedWithoutFrameFailsD10() {
        func make(stray: Bool) -> InkRun {
            var e = FieldEncoder()
            e.layer(surf, .surface, page: Self.page, time: 0)
            e.present(surf, seq: 1, content: 1, strokes: [1], camera: cam(100), placement: place, time: 1)
            e.change(surf, .placed, placement: place, time: 1.0005)
            e.commit(time: 1.001)
            if stray {
                e.change(surf, .placed, time: 1.01)
                e.commit(time: 1.011)
            }
            return run(e)
        }
        XCTAssertEqual(Detectors().d10(make(stray: false)).verdict, .pass)
        XCTAssertEqual(Detectors().d10(make(stray: true)).verdict, .fail)
    }
}
