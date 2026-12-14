import CoreGraphics
import Foundation
import NibStroke
import NibInkFile

/// A drawing played back in time (onboarding's `InkAnimationView`): each stroke of a `.nibink` page gets a start and
/// a duration on one clock, so the picture at clock `c` is the strokes that ended by `c` plus the stroke under way
/// cut to its points with `t <= c - start` (`frame(at:)`).
///
/// Timing comes from the file: a stored stroke's `createdAt` is when it was committed (the editor stamps it at the
/// pen lift) and its points' `t` run from the pen-down, so a stroke began at `createdAt` minus its last `t`. The pen-up
/// pause before each stroke is kept but capped at `maxPause`, so a drawing written with long thinking pauses plays at
/// the writer's pace without dead air.
///
/// Groups (progress mode, screen C) are whole objects: a pen-up pause longer than `groupPause` starts a new group,
/// unless the stroke after it lies inside the group so far (at least `insideShare` of its box within the group's box
/// grown by `insideSlack`): a spine or a label added to a notebook after a thinking pause stays with that notebook,
/// while a notebook standing on a shelf line is its own group (its box is not inside the line's). Group 0 is the
/// strokes before the first new group. Touching or overlapping boxes alone do not join groups, since every notebook
/// touches the shelf it stands on.
///
/// Points are moved so the drawing's bounds start at (`margin`, `margin`) and `size` includes the margin on every
/// side: the view maps page point `p` to `p * scale`, and antialiased edges and round caps at the drawing's bounds
/// stay inside the picture.
///
/// Pure value code, no UIKit.
public struct InkTimeline: Sendable {
    public struct Entry: Sendable {
        /// The stroke, moved so the drawing's bounds start at (0, 0), in its original colour.
        public var stroke: EngineStroke
        /// Clock time the pen goes down and how long the stroke takes (seconds).
        public var start: Double
        public var duration: Double
        public var end: Double { start + duration }
        /// Group index (0 based, non-decreasing in stroke order).
        public var group: Int
        /// Index of the stroke's colour among the drawing's distinct colours, in order of first use (palette slot).
        public var colorSlot: Int
    }

    public static let defaultMaxPause = 0.3
    public static let defaultGroupPause = 0.5
    public static let insideShare = 0.8
    public static let insideSlack = 4.0
    /// Room around the drawing, page points.
    public static let defaultMargin = 4.0

    public private(set) var entries: [Entry]
    /// Size of the drawing's bounds plus the margin on each side (page points); the moved strokes lie inside
    /// (margin, margin, size - 2 margin).
    public let size: CGSize
    /// Clock time the last stroke ends (0 for an empty drawing).
    public var duration: Double { entries.last?.end ?? 0 }
    public let groupCount: Int
    /// Number of distinct colours (palette slots used).
    public let colorCount: Int

    /// `strokes` in drawing order with their commit dates (a `.nibink` file's records).
    public init(_ strokes: [(stroke: EngineStroke, createdAt: Date)], maxPause: Double = InkTimeline.defaultMaxPause,
                groupPause: Double = InkTimeline.defaultGroupPause, margin: Double = InkTimeline.defaultMargin) {
        let drawn = strokes.filter { !$0.stroke.points.isEmpty }
        let bounds = drawn.reduce(CGRect.null) { $0.union($1.stroke.bounds) }
        let m = CGFloat(max(margin, 0))
        let origin = bounds.isNull ? .zero : CGPoint(x: bounds.minX - m, y: bounds.minY - m)
        size = bounds.isNull ? .zero : CGSize(width: bounds.width + 2 * m, height: bounds.height + 2 * m)
        var groupBox = CGRect.null
        var colors: [InkColor] = []
        var out: [Entry] = []
        var clock = 0.0, group = 0
        var lastRawEnd: Double?
        for (stroke, created) in drawn {
            let pts = stroke.pagePoints
            let t0 = pts.first?.t ?? 0
            let span = Self.finite(max((pts.last?.t ?? t0) - t0, 0))
            let rawEnd = created.timeIntervalSinceReferenceDate
            let rawStart = rawEnd - span
            if let last = lastRawEnd {
                let pause = Self.finite(rawStart - last)
                if pause > groupPause, !Self.inside(stroke.bounds, groupBox) {
                    group += 1
                    groupBox = .null
                }
                clock += min(max(pause, 0), maxPause)
            }
            lastRawEnd = max(rawEnd, lastRawEnd ?? rawEnd)
            let slot: Int
            if let i = colors.firstIndex(of: stroke.color) { slot = i } else { colors.append(stroke.color); slot = colors.count - 1 }
            var moved = EngineStroke(tool: stroke.tool, color: stroke.color, width: stroke.width,
                                     points: pts.map { p in
                                         var q = p
                                         q.x -= Double(origin.x); q.y -= Double(origin.y); q.t -= t0
                                         return q
                                     },
                                     nibRatio: stroke.nibRatio, dash: stroke.dash, shape: stroke.shape)
            if let m = stroke.pageMaskPath {
                var t = CGAffineTransform(translationX: -origin.x, y: -origin.y)
                moved.mask = m.copy(using: &t).map { InkMaskPath($0) }
            }
            groupBox = groupBox.union(stroke.bounds)
            out.append(Entry(stroke: moved, start: clock, duration: span, group: group, colorSlot: slot))
            clock += span
        }
        entries = out
        groupCount = out.isEmpty ? 0 : group + 1
        colorCount = colors.count
    }

    /// The timeline of a `.nibink` file's bytes.
    public init(nibInk data: Data, maxPause: Double = InkTimeline.defaultMaxPause,
                groupPause: Double = InkTimeline.defaultGroupPause,
                margin: Double = InkTimeline.defaultMargin) throws(NibInkFile.Failure) {
        self.init(try NibInkFile.decode(data).map { ($0.stroke, $0.createdAt) }, maxPause: maxPause, groupPause: groupPause,
                  margin: margin)
    }

    private static func finite(_ v: Double) -> Double { v.isFinite ? v : 0 }

    /// Whether at least `insideShare` of `box` lies within `group` grown by `insideSlack`.
    static func inside(_ box: CGRect, _ group: CGRect) -> Bool {
        guard !box.isNull, !group.isNull else { return false }
        let grown = group.insetBy(dx: -insideSlack, dy: -insideSlack)
        let area = Double(box.width * box.height)
        guard area > 0 else { return grown.contains(CGPoint(x: box.midX, y: box.midY)) }
        let common = box.intersection(grown)
        guard !common.isNull else { return false }
        return Double(common.width * common.height) >= insideShare * area
    }

    // MARK: Playback

    /// What shows at clock `c`: how many strokes are finished (the first `finished` entries) and the stroke under way
    /// cut to its points with `t <= c - start` (nil between strokes, before the first and after the last).
    public func frame(at c: Double) -> (finished: Int, partial: EngineStroke?) {
        // Strokes are in clock order: the first not yet ended.
        var lo = 0, hi = entries.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if entries[mid].end <= c { lo = mid + 1 } else { hi = mid }
        }
        guard lo < entries.count, c >= entries[lo].start else { return (lo, nil) }
        return (lo, Self.prefix(entries[lo].stroke, upTo: c - entries[lo].start))
    }

    /// `stroke` cut to its points with `t <= elapsed` (at least its first point).
    public static func prefix(_ stroke: EngineStroke, upTo elapsed: Double) -> EngineStroke {
        let pts = stroke.points
        var lo = 1, hi = pts.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if pts[mid].t <= elapsed { lo = mid + 1 } else { hi = mid }
        }
        guard lo < pts.count else { return stroke }
        var s = stroke
        s.points = Array(pts[..<lo])
        return s
    }

    // MARK: Groups (progress mode)

    /// Groups shown for `progress` (0...1): the first `base` groups always (clamped to the drawing's), the rest in
    /// equal steps, all at 1. A non-finite progress shows the base.
    public func groupsShown(progress: Double, base: Int = 1) -> Int {
        let b = min(max(base, 0), groupCount)
        guard progress.isFinite else { return b }
        let p = min(max(progress, 0), 1)
        return b + Int((p * Double(groupCount - b)).rounded(.down))
    }

    /// Number of entries in the first `groups` groups.
    public func strokeCount(groups: Int) -> Int {
        entries.firstIndex { $0.group >= groups } ?? entries.count
    }

    /// Clock time the first `count` strokes are finished (the end of the last of them; 0 for none).
    public func endClock(strokes count: Int) -> Double {
        count <= 0 ? 0 : entries[min(count, entries.count) - 1].end
    }

    /// Clock time stroke `index` begins (the timeline's duration past the end).
    public func startClock(stroke index: Int) -> Double {
        index < entries.count ? entries[max(index, 0)].start : duration
    }

    // MARK: Colour

    /// The strokes recoloured: slot `k` takes `palette[k % palette.count]` (unchanged when the palette is empty).
    public mutating func recolor(_ palette: [InkColor]) {
        guard !palette.isEmpty else { return }
        for i in entries.indices {
            entries[i].stroke.color = palette[entries[i].colorSlot % palette.count]
        }
    }
}
