import CoreGraphics
import Foundation

/// The Pencil seen in this session, for tip 1.
public enum PencilKind: Sendable {
    case none
    /// Apple Pencil 2 (double tap).
    case doubleTap
    /// Apple Pencil Pro (squeeze).
    case squeeze
}

/// A stroke that ended on a notebook page (page coordinates).
public struct StrokeFacts: Equatable, Sendable {
    public var bounds: CGRect
    /// The page the stroke landed on, and whether it is the notebook's last page.
    public var pageIndex: Int
    public var isLastPage: Bool
    /// The stroke's lowest point as a share of the page height (0 top, 1 bottom).
    public var bottomFraction: Double
    /// The page zoom when the stroke ended (1 = 100 percent).
    public var zoom: Double

    public init(bounds: CGRect, pageIndex: Int, isLastPage: Bool, bottomFraction: Double, zoom: Double) {
        self.bounds = bounds
        self.pageIndex = pageIndex
        self.isLastPage = isLastPage
        self.bottomFraction = bottomFraction
        self.zoom = zoom
    }
}

/// What happened in the app. Only situations that need counting are here; a tip whose trigger is one moment
/// (tabs, tape, convert, present, the moved tips) is asked for with `TipCenter.request(_:)` directly.
public enum TipEvent: Sendable {
    /// A tool was picked by tapping the toolbar (not by squeeze or double tap), with the Pencil seen so far.
    case toolTapped(pencil: PencilKind)
    /// A stroke that would have snapped to a shape with a hold was lifted at once (tip 2).
    case shapeLiftedWithoutHold
    /// The eraser removed `count` strokes inside `bounds` (page coordinates) on `pageIndex`.
    case strokesErased(count: Int, bounds: CGRect, pageIndex: Int)
    /// A pen stroke ended.
    case strokeEnded(StrokeFacts)
    /// A lasso selection that holds handwriting was made (tip 4).
    case lassoSelectedHandwriting
    /// A page came into view; `handwritingRead` says the notebook's handwriting is already recognised (tip 8).
    case pageShown(index: Int, handwritingRead: Bool)
}

/// Counts events with times: fires when `count` of them fall within `window`, then starts over.
public struct WindowCounter: Equatable, Sendable {
    public let count: Int
    public let window: TimeInterval
    public private(set) var times: [Date] = []

    public init(count: Int, within window: TimeInterval) {
        self.count = count
        self.window = window
    }

    /// Adds an event at `now`; true when it completes the count.
    public mutating func record(at now: Date) -> Bool {
        times.removeAll { now.timeIntervalSince($0) > window }
        times.append(now)
        guard times.count >= count else { return false }
        times.removeAll()
        return true
    }

    public mutating func reset() { times.removeAll() }
}

/// Fires on the `count`th event, once.
public struct TallyCounter: Equatable, Sendable {
    public let count: Int
    public private(set) var seen = 0

    public init(count: Int) { self.count = count }

    public mutating func record() -> Bool {
        seen += 1
        return seen == count
    }

    public mutating func reset() { seen = 0 }
}

/// Tip 3, moving by rewriting: at least `count` strokes erased and `count` strokes written close by (within
/// `reach` points of an erased area, on the same page) within `window`.
public struct RewriteCounter: Equatable, Sendable {
    public let count: Int
    public let window: TimeInterval
    public let reach: CGFloat
    private var erasures: [Erasure] = []
    private var rewrites: WindowCounter

    private struct Erasure: Equatable, Sendable {
        var at: Date
        var bounds: CGRect
        var page: Int
        var strokes: Int
    }

    public init(count: Int = 3, within window: TimeInterval = 20, reach: CGFloat = 60) {
        self.count = count
        self.window = window
        self.reach = reach
        rewrites = WindowCounter(count: count, within: window)
    }

    public mutating func erased(count: Int, bounds: CGRect, page: Int, at now: Date) {
        prune(now)
        erasures.append(Erasure(at: now, bounds: bounds, page: page, strokes: count))
    }

    /// A stroke ended; true when it completes the rewrite count.
    public mutating func stroke(bounds: CGRect, page: Int, at now: Date) -> Bool {
        prune(now)
        let erased = erasures.reduce(0) { $0 + $1.strokes }
        guard erased >= count else { return false }
        let near = erasures.contains { $0.page == page && $0.bounds.insetBy(dx: -reach, dy: -reach).intersects(bounds) }
        guard near, rewrites.record(at: now) else { return false }
        erasures.removeAll()
        return true
    }

    public mutating func reset() {
        erasures.removeAll()
        rewrites.reset()
    }

    private mutating func prune(_ now: Date) {
        erasures.removeAll { now.timeIntervalSince($0.at) > window }
    }
}

/// Tip 8, looking for something: pages shown back and forth, at least `pages` different pages within `window`,
/// with at least one change of direction.
public struct PagingCounter: Sendable {
    public let pages: Int
    public let window: TimeInterval
    private var visits: [(at: Date, page: Int)] = []

    public init(pages: Int = 6, within window: TimeInterval = 20) {
        self.pages = pages
        self.window = window
    }

    public mutating func shown(page: Int, at now: Date) -> Bool {
        visits.removeAll { now.timeIntervalSince($0.at) > window }
        if visits.last?.page == page { return false }
        visits.append((now, page))
        guard Set(visits.map(\.page)).count >= pages else { return false }
        var reversed = false
        var direction = 0
        for (a, b) in zip(visits, visits.dropFirst()) {
            let d = b.page > a.page ? 1 : -1
            if direction != 0, d != direction { reversed = true }
            direction = d
        }
        guard reversed else { return false }
        visits.removeAll()
        return true
    }

    public mutating func reset() { visits.removeAll() }
}

/// The trigger moments of the plan's table that need counting. `TipCenter` owns one and feeds it; it is a value
/// type with times passed in, so each rule is tested on its own.
public struct TipTriggers: Sendable {
    /// Tip 1: the third tool switch by tapping within two minutes.
    public var toolTaps = WindowCounter(count: 3, within: 120)
    /// Tip 2: the second stroke in a session that would have snapped with a hold.
    public var shapeLifts = TallyCounter(count: 2)
    /// Tip 3: three strokes erased and rewritten close by within 20 s.
    public var rewrites = RewriteCounter()
    /// Tip 4: the second lasso selection of handwriting after tip 3 was seen.
    public var handwritingSelections = TallyCounter(count: 2)
    /// Tip 5: five strokes at 250 percent zoom or more in a session.
    public var zoomedStrokes = TallyCounter(count: 5)
    public static let zoomWindowZoom = 2.5
    /// Tip 7: a stroke in the last 15 percent of the last page.
    public static let pageEndFraction = 0.85
    /// Tip 8: six pages back and forth within 20 s.
    public var paging = PagingCounter()
    /// Tip 9: 40 strokes in 5 minutes on one page.
    public var lectureStrokes = WindowCounter(count: 40, within: 300)
    private var lecturePage: Int?

    public init() {}

    /// Forgets every count (a new app session).
    public mutating func reset() { self = TipTriggers() }

    /// The tips `event` triggers at `now`. `isDone` says whether a tip was already shown or learned (tip 4 waits
    /// for tip 3).
    public mutating func handle(_ event: TipEvent, at now: Date, isDone: (TipID) -> Bool) -> [TipID] {
        switch event {
        case .toolTapped(let pencil):
            guard toolTaps.record(at: now) else { return [] }
            switch pencil {
            case .squeeze: return [.pencilSqueeze]
            case .doubleTap: return [.pencilDoubleTap]
            case .none: return []
            }
        case .shapeLiftedWithoutHold:
            return shapeLifts.record() ? [.shapeHold] : []
        case .strokesErased(let count, let bounds, let page):
            rewrites.erased(count: count, bounds: bounds, page: page, at: now)
            return []
        case .strokeEnded(let s):
            var tips: [TipID] = []
            if rewrites.stroke(bounds: s.bounds, page: s.pageIndex, at: now) { tips.append(.lasso) }
            if s.zoom >= Self.zoomWindowZoom, zoomedStrokes.record() { tips.append(.zoomWindow) }
            if s.isLastPage, s.bottomFraction >= Self.pageEndFraction { tips.append(.pullToAdd) }
            if lecturePage != s.pageIndex {
                lecturePage = s.pageIndex
                lectureStrokes.reset()
            }
            if lectureStrokes.record(at: now) { tips.append(.record) }
            return tips
        case .lassoSelectedHandwriting:
            guard isDone(.lasso) else { return [] }
            return handwritingSelections.record() ? [.studyCard] : []
        case .pageShown(let index, let read):
            return paging.shown(page: index, at: now) && read ? [.searchInk] : []
        }
    }

}

/// The first writing pause: after the first `strokes` strokes of a session and a pen rest of `rest`
/// seconds, while no tip has shown this session, the first tip of `tips` that every other rule allows shows (not done,
/// not skipped for the import path, its anchor on screen, no overlay, keyboard or scrolling). At most once per
/// session. `pencilSqueeze` needs an Apple Pencil Pro seen (`TipCenter.pencil`). An empty `tips` turns it off.
public enum FirstPause {
    public static let tips: [TipID] = [.pencilSqueeze, .record, .searchInk]
    public static let strokes = 5
    public static let rest: TimeInterval = 3
    /// The `trigger` field of its `tip.shown` field event.
    public static let trigger = "firstPause"
}
