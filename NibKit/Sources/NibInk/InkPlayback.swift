import Foundation
import NibStroke

/// The playhead of `InkAnimationView` (onboarding): where the clock is on an `InkTimeline`, where it stops, and how
/// fast it runs. The view only feeds it display time (`advance`) and draws `frame()`; every rule about what may show
/// lives here, so it is tested without UIKit.
///
/// Rules:
/// - The clock only ever rests on the end of a group (the whole drawing, or in progress mode the last earned group), so
///   a resting picture is never a half-drawn object.
/// - Progress mode: newly earned groups draw in within `drawInPerGroup` seconds each (`drawInLimit` in all), starting
///   at the first new stroke (no dead pause). A further rise during a draw-in extends it: the strokes under way are never
///   skipped or cut, and the rest of them shares the new budget.
/// - The groups earned when the drawing appears draw in at the writer's pace, or faster when that would take more than
///   `catchUpLimit` (a relaunch at 80 percent does not take ten seconds). Those of them within `atOnce` progress (screen
///   C's head start) show whole on the first frame instead, and only the rest draw in.
/// - A fall in progress (a new run) shows the fewer groups at once.
public struct InkPlayback: Sendable {
    public static let drawInPerGroup = 0.6
    public static let drawInLimit = 1.5
    public static let catchUpLimit = 2.5

    public private(set) var timeline: InkTimeline
    /// 1 is the writer's pace; anything not positive and finite reads as 1.
    public var speed: Double { didSet { if !(speed.isFinite && speed > 0) { speed = 1 } } }
    public private(set) var progress: Double?
    public private(set) var clock = 0.0
    /// Where the clock stops (the end of the last stroke of `targetStrokes`).
    public private(set) var target = 0.0
    /// Strokes the picture shows when the clock rests: all, or the earned groups' strokes.
    public private(set) var targetStrokes = 0
    /// Clock seconds per display second for the run under way.
    public private(set) var rate = 1.0
    /// Progress mode: the groups earned within this much progress show whole when the drawing appears (each `start`),
    /// without a draw-in. nil: everything earned draws in.
    public let atOnce: Double?

    public init(timeline: InkTimeline, speed: Double = 1, progress: Double? = nil, atOnce: Double? = nil) {
        self.timeline = timeline
        self.speed = speed.isFinite && speed > 0 ? speed : 1
        self.progress = progress
        self.atOnce = atOnce
        start()
    }

    /// Whether the clock is short of where it stops.
    public var isRunning: Bool { clock < target }

    /// From the beginning (an appearance, a repeat): the clock at 0 (in progress mode at the end of the groups shown
    /// at once), stopping at the end of the drawing or of the earned groups.
    public mutating func start() {
        targetStrokes = earnedStrokes(progress)
        target = timeline.endClock(strokes: targetStrokes)
        if let p = progress, let a = atOnce, a.isFinite, a > 0 {
            clock = timeline.endClock(strokes: min(earnedStrokes(min(p, a)), targetStrokes))
        } else {
            clock = 0
        }
        rate = progress == nil ? speed : max(speed, (target - clock) / Self.catchUpLimit)
    }

    /// Straight to where the clock stops (Reduce Motion).
    public mutating func finish() {
        clock = target
    }

    /// Moves the clock by `seconds` of display time; true while it is short of the target afterwards.
    @discardableResult
    public mutating func advance(_ seconds: Double) -> Bool {
        guard seconds.isFinite, seconds > 0 else { return isRunning }
        clock = min(clock + seconds * rate, target)
        return isRunning
    }

    public enum Change: Equatable, Sendable {
        /// Nothing to show differently.
        case none
        /// The clock has new ground to cover: run the display clock.
        case drawIn
        /// The picture changed at once (fewer groups): draw it.
        case snap
        /// Progress mode switched on or off: start over.
        case restart
    }

    /// A new progress value (nil leaves progress mode).
    public mutating func setProgress(_ p: Double?) -> Change {
        let old = progress
        progress = p
        guard (old == nil) == (p == nil) else { start(); return .restart }
        guard p != nil else { return .none }
        let count = earnedStrokes(p)
        let from = targetStrokes
        guard count != from else { return .none }
        targetStrokes = count
        target = timeline.endClock(strokes: count)
        if count < from {
            clock = target
            return .snap
        }
        if clock >= timeline.endClock(strokes: from) {
            // At rest: skip the pause to the first new stroke.
            clock = max(clock, timeline.startClock(stroke: from))
        }
        // Everything still to draw (the rest of a draw-in under way included) gets `drawInPerGroup` per newly earned
        // group, so a run that rises every step keeps up instead of falling behind.
        let newGroups = timeline.entries[count - 1].group - (from > 0 ? timeline.entries[from - 1].group : -1)
        rate = max(speed, (target - clock) / min(Self.drawInPerGroup * Double(max(newGroups, 1)), Self.drawInLimit))
        return .drawIn
    }

    /// What shows now: the finished strokes (the first `finished` entries) and the stroke under way, cut at the clock.
    public func frame() -> (finished: Int, partial: EngineStroke?) {
        let f = timeline.frame(at: clock)
        let finished = min(f.finished, targetStrokes)
        return (finished, finished < targetStrokes ? f.partial : nil)
    }

    /// The strokes recoloured (`InkTimeline.recolor`); the playhead stays.
    public mutating func recolor(_ palette: [InkColor]) {
        timeline.recolor(palette)
    }

    private func earnedStrokes(_ p: Double?) -> Int {
        guard let p else { return timeline.entries.count }
        return timeline.strokeCount(groups: timeline.groupsShown(progress: p))
    }
}
