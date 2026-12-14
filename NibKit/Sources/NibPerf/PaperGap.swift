import CoreGraphics
import Foundation

/// Always-on `paperGap` field event: a page's paper on screen with nothing drawn over part of it for one or
/// more frames, during a zoom or in the second after its bake.
///
/// Why: one frame of a PDF page with no paper content (white) was seen on device as a zoom out to the fit came to
/// rest, and the simulator did not reproduce it. A page's paper view can show four things: the current paper
/// tiles, the old tiles' snapshot kept through a bake (`backdrop`), the instant paper picture and, for PDF paper during
/// a zoom, the live picture of the visible part. This counts the frames where none of them covers part of the visible
/// paper, and says which of them covered it just before.
///
/// Pure logic here (package tests); `PageStackView` samples each visible page once per frame while a zoom runs and for
/// a second after its bake, and sends one event per zoom with a gap.
public enum PaperGap {
    /// What can show a page's paper.
    public struct Layers: OptionSet, Sendable, Hashable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        /// The current paper tiles (drawn tiles only).
        public static let tiles = Layers(rawValue: 1)
        /// The old tiles' snapshot kept until fresh tiles cover the view.
        public static let backdrop = Layers(rawValue: 2)
        /// The instant paper picture.
        public static let picture = Layers(rawValue: 4)
        /// The PDF live picture of the visible part.
        public static let live = Layers(rawValue: 8)

        /// `tiles+picture`, or `none`.
        public var name: String {
            let names: [(Layers, String)] = [(.tiles, "tiles"), (.backdrop, "backdrop"), (.picture, "picture"), (.live, "live")]
            let on = names.filter { contains($0.0) }.map(\.1)
            return on.isEmpty ? "none" : on.joined(separator: "+")
        }
    }

    /// A rect (the paper view's points) one layer shows content over.
    public struct Cover: Sendable {
        public var rect: CGRect
        public var layer: Layers
        public init(_ rect: CGRect, _ layer: Layers) {
            self.rect = rect
            self.layer = layer
        }
    }

    /// A gap counts when more than this share of the visible paper shows nothing (rounding at tile and page edges stays
    /// under it).
    public static let threshold = 0.02

    /// The share (0 to 1) of `visible` no cover reaches, sampled at the centres of a `grid` by `grid` raster, and the
    /// layers that reach any sample. An empty `visible` has no gap.
    public static func blank(visible: CGRect, covers: [Cover], grid: Int = 12) -> (share: Double, covering: Layers) {
        guard !visible.isNull, visible.width >= 1, visible.height >= 1, grid > 0 else { return (0, []) }
        var empty = 0
        var covering: Layers = []
        let dx = visible.width / CGFloat(grid), dy = visible.height / CGFloat(grid)
        for j in 0..<grid {
            for i in 0..<grid {
                let p = CGPoint(x: visible.minX + (CGFloat(i) + 0.5) * dx, y: visible.minY + (CGFloat(j) + 0.5) * dy)
                var hit = false
                for c in covers where c.rect.contains(p) {
                    hit = true
                    covering.insert(c.layer)
                }
                if !hit { empty += 1 }
            }
        }
        return (Double(empty) / Double(grid * grid), covering)
    }

    /// One zoom's watch: every frame of every visible page, from the zoom's start to a second after its bake.
    public struct Run: Sendable {
        /// The zoom factor (times fit) when the zoom began.
        public let from: Double
        public private(set) var frames = 0
        public private(set) var gapFrames = 0
        public private(set) var longest = 0
        public private(set) var episodes = 0
        public private(set) var maxShare = 0.0
        /// Per page: the layers that covered its paper at its last frame without a gap, and its current gap streak.
        private var lastCovering: [Int: Layers] = [:]
        private var streak: [Int: Int] = [:]
        private var pagesWithGap: Set<Int> = []
        /// The first gap: what it was and when.
        public private(set) var first: [String: String] = [:]
        public private(set) var firstZoom = 0.0
        public private(set) var firstLiveBytes = 0

        public init(from: Double) { self.from = from }

        /// One page's sample in one frame. `phase`: `pinch`, `settle`, `snap`, `bake` (the first frame after the bake)
        /// or `after`; `zoom`: the factor shown; `liveBytes`: the PDF live pictures' bytes held then.
        public mutating func sample(page: Int, kind: String, share: Double, covering: Layers, phase: String, zoom: Double,
                                    liveBytes: Int) {
            frames += 1
            guard share > PaperGap.threshold else {
                lastCovering[page] = covering
                streak[page] = 0
                return
            }
            gapFrames += 1
            maxShare = max(maxShare, share)
            let s = (streak[page] ?? 0) + 1
            streak[page] = s
            if s == 1 { episodes += 1 }
            longest = max(longest, s)
            pagesWithGap.insert(page)
            if first.isEmpty {
                let before = lastCovering[page] ?? []
                first = ["kind": kind, "phase": phase, "went": before.subtracting(covering).name, "had": before.name,
                         "left": covering.name]
                firstZoom = zoom
                firstLiveBytes = liveBytes
            }
        }

        /// The event's fields, nil when no frame had a gap. `to`: the zoom factor at the end; `liveCapBytes`: the live
        /// pictures' byte cap.
        public func fields(to: Double, liveCapBytes: Int) -> [String: Any]? {
            guard gapFrames > 0 else { return nil }
            func r(_ x: Double, _ d: Double = 100) -> Double { (x * d).rounded() / d }
            var f: [String: Any] = first
            f["from"] = r(from)
            f["to"] = r(to)
            f["atZoom"] = r(firstZoom)
            f["dir"] = to < from - 0.01 ? "out" : to > from + 0.01 ? "in" : "none"
            f["gapFrames"] = gapFrames
            f["frames"] = frames
            f["longest"] = longest
            f["episodes"] = episodes
            f["pages"] = pagesWithGap.count
            f["maxPct"] = r(maxShare * 100, 10)
            f["liveMB"] = r(Double(firstLiveBytes) / 1_048_576, 10)
            f["liveCapMB"] = r(Double(liveCapBytes) / 1_048_576, 10)
            return f
        }
    }
}
