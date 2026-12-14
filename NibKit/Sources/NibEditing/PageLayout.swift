import CoreGraphics

/// Where the pages of a notebook sit in the editor's vertical stack, in page points at scale 1.
/// Pages are centred on the widest page and separated by `gap`. The stack starts at y 0; screen
/// space above and below (for the floating chrome) is the scroll view's content inset, not layout.
///
/// Lookups by y are binary searches (pages are stacked top to bottom), so scrolling a 900-page
/// notebook costs the same per frame as a 3-page one.
public struct PageLayout: Sendable, Equatable {
    /// The gap between pages in page points.
    public static let standardGap: CGFloat = 5
    /// The gap follows the page's width, 1.13% of it, so a Letter page (612 wide) gets 6.9 page points,
    /// not 5.
    public static func standardGap(widestPage width: CGFloat) -> CGFloat { width > 0 ? width * 0.0113 : standardGap }

    public var sizes: [CGSize]
    public var gap: CGFloat
    public private(set) var rects: [CGRect]
    public private(set) var size: CGSize
    /// Settings > Scrolling Direction > Horizontal: pages side by side, centred on one row.
    public private(set) var isHorizontal = false

    public init(sizes: [CGSize], gap: CGFloat = PageLayout.standardGap, horizontal: Bool = false) {
        self.sizes = sizes
        self.gap = gap
        self.isHorizontal = horizontal
        let all = sizes
        var rects: [CGRect] = []
        rects.reserveCapacity(all.count)
        var along: CGFloat = 0
        if horizontal {
            let height = all.map(\.height).max() ?? 0
            for s in all {
                rects.append(CGRect(x: along, y: (height - s.height) / 2, width: s.width, height: s.height))
                along += s.width + gap
            }
            self.size = CGSize(width: max(0, along - (all.isEmpty ? 0 : gap)), height: height)
        } else {
            let width = all.map(\.width).max() ?? 0
            for s in all {
                rects.append(CGRect(x: (width - s.width) / 2, y: along, width: s.width, height: s.height))
                along += s.height + gap
            }
            self.size = CGSize(width: width, height: max(0, along - (all.isEmpty ? 0 : gap)))
        }
        self.rects = rects
    }

    public var count: Int { rects.count }

    /// The scale at which the first page fits inside `viewport` (both directions), as a page opens.
    public func fitScale(viewport: CGSize) -> CGFloat {
        guard let first = sizes.first, first.width > 0, first.height > 0,
              viewport.width > 0, viewport.height > 0 else { return 1 }
        if isHorizontal { return min(viewport.width / first.width, viewport.height / max(size.height, first.height)) }
        let widest = max(size.width, first.width)
        return min(viewport.width / widest, viewport.height / first.height)
    }

    /// Indices of pages that intersect the band `top...bottom` along the scroll axis (page points; x
    /// for a horizontal layout), widened by `extra` pages each side.
    public func visibleRange(top: CGFloat, bottom: CGFloat, extra: Int = 1) -> ClosedRange<Int>? {
        guard !rects.isEmpty, bottom >= top else { return nil }
        // First page whose end reaches the band.
        let first = firstIndex { maxAlong($0) >= top }
        guard first < rects.count else {
            return max(0, rects.count - 1 - extra)...(rects.count - 1)
        }
        // Last page whose top is above the band's bottom.
        let afterLast = firstIndex { minAlong($0) > bottom }
        let last = afterLast > 0 ? afterLast - 1 : first
        let lo = max(0, min(first, last) - extra)
        let hi = min(rects.count - 1, max(first, last) + extra)
        return lo...hi
    }

    /// The page whose band (page plus the gap after it) contains `y` (x for a horizontal layout);
    /// clamped to the first and last page.
    public func pageIndex(atY y: CGFloat) -> Int {
        guard !rects.isEmpty else { return 0 }
        return min(firstIndex { y < maxAlong($0) + gap }, rects.count - 1)
    }

    private func minAlong(_ r: CGRect) -> CGFloat { isHorizontal ? r.minX : r.minY }
    private func maxAlong(_ r: CGRect) -> CGFloat { isHorizontal ? r.maxX : r.maxY }

    /// The first index whose rect satisfies `predicate`, which must be false then true along the
    /// stack (monotonic in y); `rects.count` when none does.
    private func firstIndex(_ predicate: (CGRect) -> Bool) -> Int {
        var lo = 0, hi = rects.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if predicate(rects[mid]) { hi = mid } else { lo = mid + 1 }
        }
        return lo
    }
}
