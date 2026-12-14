import CoreGraphics
import Foundation
import Testing
import NibEditing

/// The progress clock shared by the snap zoom, the page landing and the board zoom, and the board's
/// frame-by-frame zoom path.
@Suite struct FrameClockTests {
    @Test func targetClockStepsEvenlyWhateverTheCallbackJitter() {
        // 120 Hz frames, 0.2 s: on the target clock each frame moves by period / duration, from the first frame on.
        var clock = FrameClock(duration: 0.2)
        let period = 1.0 / 120
        var last = 0.0
        for i in 0..<24 {
            let p = clock.progress(at: 10 + Double(i) * period, lead: period)
            #expect(abs((p - last) - period / 0.2) < 1e-9)
            last = p
        }
        #expect(last == 1)
    }

    @Test func callbackClockStartsAtZero() {
        var clock = FrameClock(duration: 0.2)
        #expect(clock.progress(at: 5, lead: 0) == 0)
        #expect(abs(clock.progress(at: 5.1, lead: 0) - 0.5) < 1e-9)
        #expect(clock.progress(at: 6, lead: 0) == 1)
    }

    @Test func zeroDurationEndsAtOnce() {
        var clock = FrameClock(duration: 0)
        #expect(clock.progress(at: 1, lead: 0.008) == 1)
    }
}

@Suite struct BoardZoomPathTests {
    let view = CGSize(width: 1180, height: 820)
    let side: CGFloat = 20000

    func centreZoom(from z0: CGFloat, to z1: CGFloat, centre c: CGPoint) -> BoardZoomPath {
        let o0 = CGPoint(x: c.x * z0 - view.width / 2, y: c.y * z0 - view.height / 2)
        let o1 = CGPoint(x: c.x * z1 - view.width / 2, y: c.y * z1 - view.height / 2)
        return BoardZoomPath(fromZoom: z0, fromOffset: o0, toZoom: z1, toOffset: o1, side: side, viewSize: view)
    }

    @Test func zoomStepKeepsTheCentreOnEveryFrame() {
        let c = CGPoint(x: 10000, y: 10000)
        let path = centreZoom(from: 1, to: 1.25, centre: c)
        for i in 0...20 {
            let p = Double(i) / 20
            let k = path.zoom(at: p), o = path.offset(at: p)
            let at = BoardZoomPath.centre(of: o, zoom: k, viewSize: view)
            #expect(abs(at.x - c.x) < 1e-6 && abs(at.y - c.y) < 1e-6)
        }
    }

    @Test func zoomIsGeometricAndEndsExactly() {
        let path = centreZoom(from: 0.5, to: 2, centre: CGPoint(x: 9000, y: 11000))
        #expect(abs(path.zoom(at: 0.5) - 1) < 1e-9)
        #expect(path.zoom(at: 0) == 0.5)
        #expect(path.zoom(at: 1) == 2)
        #expect(path.offset(at: 1) == path.toOffset)
    }

    @Test func startsWhereTheViewIs() {
        let o0 = CGPoint(x: 9400, y: 9600)
        let path = BoardZoomPath(fromZoom: 1, fromOffset: o0, toZoom: 0.4, toOffset: CGPoint(x: 3000, y: 3500),
                                 side: side, viewSize: view)
        let o = path.offset(at: 0)
        #expect(abs(o.x - o0.x) < 1e-6 && abs(o.y - o0.y) < 1e-6)
    }

    @Test func everyFrameStaysInItsRange() {
        // Fit near the board's corner: the free path would leave the range on the way out.
        let path = BoardZoomPath(fromZoom: 2, fromOffset: CGPoint(x: 10, y: 20), toZoom: 0.1,
                                 toOffset: CGPoint(x: -500, y: -500), side: side, viewSize: view)
        var last = path.offset(at: 0)
        for i in 0...40 {
            let p = Double(i) / 40
            let k = path.zoom(at: p), o = path.offset(at: p)
            #expect(o.x >= 0 && o.y >= 0)
            #expect(o.x <= max(0, side * k - view.width) + 1e-6 && o.y <= max(0, side * k - view.height) + 1e-6)
            last = o
        }
        #expect(last == .zero)
    }
}
