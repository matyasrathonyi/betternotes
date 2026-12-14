/// Scroll blank time (fast scrolling through long imported PDFs could show white pages). One scroll (a drag and its
/// deceleration) is sampled once per display frame: which pages are visible, which of them show no paper picture at all
/// (only the paper colour), and how far apart the frames came.
///
/// A page's blank time runs only while it is visible and bare; a page that leaves the screen bare stops counting then.
public struct ScrollBlankTally: Sendable, Equatable {
    public private(set) var frames = 0
    /// Frames that came more than 1.5 target intervals after the one before.
    public private(set) var hitches = 0
    /// Frames with at least one visible page bare.
    public private(set) var blankFrames = 0
    public private(set) var pagesSeen: Set<Int> = []
    public private(set) var blankPages: Set<Int> = []
    /// Sum over pages of their visible bare time, and the longest single stretch (ms).
    public private(set) var blankMs = 0.0
    public private(set) var longestBlankMs = 0.0
    private var bareSince: [Int: Double] = [:]
    private var first: Double?
    private var last: Double?

    public init() {}

    /// One display frame at `time` (ms), with the display's target frame interval `interval` (ms), the visible pages
    /// and those of them that are bare.
    public mutating func frame(at time: Double, interval: Double, visible: [Int], bare: Set<Int>) {
        if first == nil { first = time }
        if let l = last, interval > 0, time - l > interval * 1.5 { hitches += 1 }
        last = time
        frames += 1
        pagesSeen.formUnion(visible)
        let bareVisible = bare.intersection(visible)
        if !bareVisible.isEmpty { blankFrames += 1 }
        for p in bareVisible where bareSince[p] == nil {
            bareSince[p] = time
            blankPages.insert(p)
        }
        for (p, since) in bareSince where !bareVisible.contains(p) { close(p, since: since, at: time) }
    }

    /// The scroll came to rest at `time` (ms): pages still bare count up to here.
    public mutating func finish(at time: Double) {
        for (p, since) in bareSince { close(p, since: since, at: time) }
        if first != nil { last = max(last ?? time, time) }
    }

    private mutating func close(_ page: Int, since: Double, at time: Double) {
        let d = max(0, time - since)
        blankMs += d
        longestBlankMs = max(longestBlankMs, d)
        bareSince[page] = nil
    }

    public var durationMs: Double { (last ?? 0) - (first ?? 0) }
    public var hitchesPerSecond: Double { durationMs > 0 ? Double(hitches) / (durationMs / 1000) : 0 }

    /// The field event's fields (`scrollBlank`), one decimal.
    public var fields: [String: Any] {
        func r(_ v: Double) -> Double { (v * 10).rounded() / 10 }
        return ["frames": frames, "hitches": hitches, "hitchesPerS": r(hitchesPerSecond), "durationMs": r(durationMs),
                "pages": pagesSeen.count, "blankPages": blankPages.count, "blankFrames": blankFrames,
                "blankMs": r(blankMs), "longestBlankMs": r(longestBlankMs)]
    }
}

/// The order low-resolution page previews are prepared in: the current page, then outward, the scroll direction's
/// side first at equal distance. With `behind`, only that many pages behind are interleaved; the rest of the pages
/// ahead come next and the remaining ones behind last (a fast scroll needs the pages it is heading for).
public enum PreviewOrder {
    public static func order(current: Int, count: Int, forward: Bool = true, behind limit: Int = .max) -> [Int] {
        guard count > 0 else { return [] }
        let c = min(max(current, 0), count - 1)
        var out = [c]
        out.reserveCapacity(count)
        var later: [Int] = []
        var d = 1
        while out.count + later.count < count {
            let ahead = forward ? c + d : c - d, behind = forward ? c - d : c + d
            if ahead >= 0, ahead < count { out.append(ahead) }
            if behind >= 0, behind < count { if d <= limit { out.append(behind) } else { later.append(behind) } }
            d += 1
        }
        return out + later
    }
}
