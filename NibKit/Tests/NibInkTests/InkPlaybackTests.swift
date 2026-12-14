import CoreGraphics
import Foundation
import Testing
import NibInkFile
import NibStroke
@testable import NibInk

/// `InkPlayback`, the playhead of `InkAnimationView`. Resting pictures are whole groups, a draw-in is
/// never skipped or cut, progress falls snap, display time drives the clock.
struct InkPlaybackTests {
    /// Screen C's drawing: a shelf and ten notebooks, eleven groups.
    static func shelf() throws -> InkTimeline {
        try InkTimeline(nibInk: Data(contentsOf: InkTimelineTests.visualsDir.appending(path: "onboarding-arriving.nibink")))
    }

    /// Whether `p` rests on a whole group: no stroke under way, and the strokes shown end on a group's last stroke.
    static func restsOnWholeGroup(_ p: InkPlayback) -> Bool {
        let f = p.frame()
        guard f.partial == nil else { return false }
        let e = p.timeline.entries
        return f.finished == 0 || f.finished == e.count || e[f.finished].group != e[f.finished - 1].group
    }

    @Test func playsOnceToTheEnd() throws {
        var p = InkPlayback(timeline: try Self.shelf())
        #expect(p.target == p.timeline.duration && p.isRunning)
        var ticks = 0
        while p.advance(1.0 / 60) { ticks += 1 }
        #expect(abs(Double(ticks) / 60 - p.timeline.duration) < 0.05)
        #expect(p.frame().finished == p.timeline.entries.count && p.frame().partial == nil)
        p.start()
        #expect(p.clock == 0 && p.isRunning)
        p.finish()
        #expect(!p.isRunning && p.frame().finished == p.timeline.entries.count)
    }

    @Test func speedScalesTheClock() throws {
        var p = InkPlayback(timeline: try Self.shelf(), speed: 2)
        p.advance(0.5)
        #expect(abs(p.clock - 1) < 1e-9)
        p.speed = 0
        #expect(p.speed == 1)
        p.speed = .nan
        p.start()
        #expect(p.rate == 1)
    }

    /// Screen C's case: progress rising a tenth every 0.8 s (with the float drift of repeated `+ 0.1`), the display
    /// at 60 Hz. Between steps, once the draw-in is done, the picture is whole groups; the clock never jumps.
    @Test func autoProgressRestsOnWholeGroupsAndNeverJumps() throws {
        let t = try Self.shelf()
        var p = InkPlayback(timeline: t, progress: 0)
        var progress = 0.0
        var lastFinished = 0, rests = 0
        for step in 0...12 {
            for _ in 0..<48 {
                let before = p.clock
                p.advance(1.0 / 60)
                #expect(p.clock - before <= p.rate / 60 + 1e-9)
                let f = p.frame().finished
                #expect(f >= lastFinished)
                lastFinished = f
            }
            // The first step can arrive while the shelf is still drawing at the writer's pace; a rest is always whole.
            let running = p.isRunning, whole = Self.restsOnWholeGroup(p)
            if !running { rests += 1 }
            #expect(running || whole, "step \(step): resting on a part of a group")
            progress = progress >= 1 ? 1 : min(progress + 0.1, 1)
            _ = p.setProgress(progress)
        }
        while p.advance(1.0 / 60) {}
        #expect(p.frame().finished == t.entries.count && Self.restsOnWholeGroup(p))
        #expect(rests >= 10, "rests: \(rests)")
    }

    @Test func aRiseDuringADrawInExtendsItWithoutSkipping() throws {
        let t = try Self.shelf()
        var p = InkPlayback(timeline: t, progress: 0)
        while p.advance(1.0 / 60) {}
        #expect(p.setProgress(0.1) == .drawIn)
        // The pause before the new notebook is skipped: the draw-in starts at its first stroke.
        #expect(p.clock == t.startClock(stroke: t.strokeCount(groups: 1)))
        for _ in 0..<10 { p.advance(1.0 / 60) }
        let mid = p.clock
        let under = p.frame()
        let drawing = under.partial != nil
        #expect(drawing)
        #expect(p.setProgress(0.5) == .drawIn)
        #expect(p.clock == mid, "a rise mid draw-in must not move the clock")
        #expect(p.frame().finished == under.finished)
        var seconds = 0.0
        while p.advance(1.0 / 60) { seconds += 1.0 / 60 }
        #expect(seconds <= InkPlayback.drawInLimit + 0.05)
        #expect(p.frame().finished == t.strokeCount(groups: 6))
        #expect(Self.restsOnWholeGroup(p))
    }

    @Test func aFallSnapsToFewerGroups() throws {
        let t = try Self.shelf()
        var p = InkPlayback(timeline: t, progress: 0.5)
        while p.advance(1.0 / 60) {}
        #expect(p.setProgress(0.2) == .snap)
        #expect(!p.isRunning && p.frame().finished == t.strokeCount(groups: 3))
        #expect(p.setProgress(0.21) == .none)
        #expect(p.setProgress(nil) == .restart)
        #expect(p.clock == 0 && p.target == t.duration)
    }

    @Test func catchUpOnAppearanceIsShort() throws {
        let t = try Self.shelf()
        let p = InkPlayback(timeline: t, progress: 0.8)
        #expect(p.target / p.rate <= InkPlayback.catchUpLimit + 1e-9)
        #expect(p.targetStrokes == t.strokeCount(groups: 9))
    }

    /// Screen C's head start (`ArrivingWords.headStart`) on a slow import: at 0 percent the shelf and the first three
    /// books are on the first frame, not drawn in one at a time from a bare shelf (seen on the iPad).
    @Test func atOnceGroupsShowOnTheFirstFrame() throws {
        let t = try Self.shelf()
        var p = InkPlayback(timeline: t, progress: 0.3, atOnce: 0.3)
        #expect(!p.isRunning && p.frame().finished == t.strokeCount(groups: 4) && Self.restsOnWholeGroup(p))
        // Without it the same appearance starts from nothing: the device's bare shelf.
        let before = InkPlayback(timeline: t, progress: 0.3)
        #expect(before.clock == 0 && before.frame().finished == 0)
        // A relaunch further on: the head start shows at once, the rest draws in within the catch-up limit.
        p = InkPlayback(timeline: t, progress: 0.8, atOnce: 0.3)
        #expect(p.frame().finished == t.strokeCount(groups: 4) && p.isRunning)
        #expect((p.target - p.clock) / p.rate <= InkPlayback.catchUpLimit + 1e-9)
        while p.advance(1.0 / 60) {}
        #expect(p.frame().finished == t.strokeCount(groups: 9))
        // Less earned than the head start (an ended run with nothing): only what is earned, the shelf.
        p = InkPlayback(timeline: t, progress: 0, atOnce: 0.3)
        #expect(!p.isRunning && p.frame().finished == t.strokeCount(groups: 1))
        // Rises after the appearance draw in as before.
        p = InkPlayback(timeline: t, progress: 0.3, atOnce: 0.3)
        #expect(p.setProgress(0.4) == .drawIn && p.isRunning)
        #expect(p.frame().finished == t.strokeCount(groups: 4))
    }

    @Test func nonFiniteTimeDoesNothing() throws {
        var p = InkPlayback(timeline: try Self.shelf())
        p.advance(.nan)
        p.advance(-1)
        #expect(p.clock == 0)
    }
}
