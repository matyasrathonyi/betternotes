import CoreGraphics
import Foundation
import NibFormat

/// A closed lasso in page points. Point-in-polygon goes through a raster mask built once (spec 2.3:
/// an O(1) byte lookup per sample), with even-odd ray casting as the exact reference.
public struct LassoPolygon: Sendable, Equatable {
    public let points: [CGPoint]
    public let bounds: CGRect
    private let mask: Mask?
    /// The loop's edges bucketed by grid cell (`edges(near:)`), for the stroke rule's edge test.
    private let grid: EdgeGrid?

    /// Edge indices per cell of a grid over `bounds` (edge i runs from point i to point i + 1).
    struct EdgeGrid: Sendable {
        var origin: CGPoint
        var cell: CGFloat
        var columns: Int
        var rows: Int
        var start: [Int32]
        var items: [Int32]
    }

    /// Even-odd fill of the polygon on a grid over `bounds`, sampled at cell centres.
    struct Mask: Sendable, Equatable {
        var width: Int
        var height: Int
        var scale: CGFloat
        var origin: CGPoint
        var cells: [UInt8]
    }

    public static func == (a: LassoPolygon, b: LassoPolygon) -> Bool { a.points == b.points }

    /// Closes the loop implicitly (the last point connects to the first).
    public init(points: [CGPoint]) {
        self.points = points
        guard let first = points.first else { bounds = .null; mask = nil; grid = nil; return }
        var minX = first.x, minY = first.y, maxX = first.x, maxY = first.y
        for p in points.dropFirst() {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        bounds = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        mask = Self.rasterize(points, bounds: bounds)
        grid = Self.edgeGrid(points, bounds: bounds)
    }

    static func edgeGrid(_ p: [CGPoint], bounds: CGRect) -> EdgeGrid? {
        guard p.count >= 3 else { return nil }
        let cell = max(4, max(bounds.width, bounds.height) / 32)
        let columns = Int(bounds.width / cell) + 1, rows = Int(bounds.height / cell) + 1
        var buckets = [[Int32]](repeating: [], count: columns * rows)
        for i in p.indices {
            let a = p[i], b = p[(i + 1) % p.count]
            let c0 = Int((min(a.x, b.x) - bounds.minX) / cell), c1 = Int((max(a.x, b.x) - bounds.minX) / cell)
            let r0 = Int((min(a.y, b.y) - bounds.minY) / cell), r1 = Int((max(a.y, b.y) - bounds.minY) / cell)
            for r in max(0, r0)...min(rows - 1, max(0, r1)) {
                for c in max(0, c0)...min(columns - 1, max(0, c1)) { buckets[r * columns + c].append(Int32(i)) }
            }
        }
        var start = [Int32](), items = [Int32]()
        start.reserveCapacity(buckets.count + 1)
        for b in buckets { start.append(Int32(items.count)); items += b }
        start.append(Int32(items.count))
        return EdgeGrid(origin: bounds.origin, cell: cell, columns: columns, rows: rows, start: start, items: items)
    }

    /// Calls `body` with the index of every edge whose cell meets `rect` (an edge may come more than
    /// once); stops when `body` returns true, and returns whether it did.
    func anyEdge(near rect: CGRect, _ body: (Int) -> Bool) -> Bool {
        guard let g = grid else {
            for i in points.indices where body(i) { return true }
            return false
        }
        let r = rect.intersection(bounds.insetBy(dx: -1, dy: -1))
        guard !r.isNull else { return false }
        let c0 = max(0, Int((r.minX - g.origin.x) / g.cell)), c1 = min(g.columns - 1, max(0, Int((r.maxX - g.origin.x) / g.cell)))
        let r0 = max(0, Int((r.minY - g.origin.y) / g.cell)), r1 = min(g.rows - 1, max(0, Int((r.maxY - g.origin.y) / g.cell)))
        guard c0 <= c1, r0 <= r1 else { return false }
        for row in r0...r1 {
            for col in c0...c1 {
                let k = row * g.columns + col
                for e in Int(g.start[k])..<Int(g.start[k + 1]) where body(Int(g.items[e])) { return true }
            }
        }
        return false
    }

    /// Rectangle mode: the same rules with a four-point polygon.
    public static func rectangle(_ r: CGRect) -> LassoPolygon {
        let r = r.standardized
        return LassoPolygon(points: [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                                     CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)])
    }

    /// A loop needs three points and some area to select anything.
    public var isUsable: Bool { points.count >= 3 && bounds.width > 0.5 && bounds.height > 0.5 }

    public func contains(_ p: CGPoint) -> Bool {
        guard points.count >= 3, p.x >= bounds.minX, p.x <= bounds.maxX, p.y >= bounds.minY, p.y <= bounds.maxY else {
            return false
        }
        guard let m = mask else { return containsExact(p) }
        let cx = Int((p.x - m.origin.x) * m.scale), cy = Int((p.y - m.origin.y) * m.scale)
        guard cx >= 0, cy >= 0, cx < m.width, cy < m.height else { return false }
        return m.cells[cy * m.width + cx] != 0
    }

    /// Even-odd ray casting against the polygon's edges.
    public func containsExact(_ p: CGPoint) -> Bool {
        guard points.count >= 3, p.x >= bounds.minX, p.x <= bounds.maxX, p.y >= bounds.minY, p.y <= bounds.maxY else {
            return false
        }
        var inside = false
        var j = points.count - 1
        for i in 0..<points.count {
            let a = points[i], b = points[j]
            if (a.y > p.y) != (b.y > p.y) {
                let x = (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x
                if p.x < x { inside.toggle() }
            }
            j = i
        }
        return inside
    }

    /// Up to 4 cells per point for small loops, at most 1024 cells on the long side for big ones.
    static func rasterize(_ points: [CGPoint], bounds: CGRect) -> Mask? {
        guard points.count >= 3, bounds.width > 0.5, bounds.height > 0.5 else { return nil }
        let longest = max(bounds.width, bounds.height)
        let scale = min(4, 1024 / longest)
        let w = Int((bounds.width * scale).rounded(.up)) + 1
        let h = Int((bounds.height * scale).rounded(.up)) + 1
        var cells = [UInt8](repeating: 0, count: w * h)
        var xs: [CGFloat] = []
        for row in 0..<h {
            let y = bounds.minY + (CGFloat(row) + 0.5) / scale
            xs.removeAll(keepingCapacity: true)
            var j = points.count - 1
            for i in 0..<points.count {
                let a = points[i], b = points[j]
                if (a.y > y) != (b.y > y) { xs.append((b.x - a.x) * (y - a.y) / (b.y - a.y) + a.x) }
                j = i
            }
            xs.sort()
            var k = 0
            while k + 1 < xs.count {
                // Cells whose centre lies inside [xs[k], xs[k + 1]).
                let from = max(0, Int(((xs[k] - bounds.minX) * scale - 0.5).rounded(.up)))
                let to = min(w - 1, Int(((xs[k + 1] - bounds.minX) * scale - 0.5).rounded(.up)) - 1)
                if from <= to {
                    let base = row * w
                    for c in from...to { cells[base + c] = 1 }
                }
                k += 2
            }
        }
        return Mask(width: w, height: h, scale: scale, origin: bounds.origin, cells: cells)
    }

    /// A coarse grid over the loop (cells of about 4 pt, each a block of whole mask cells) for
    /// deciding a stroke from its bounds alone. A block no edge of the loop touches is
    /// wholly inside or wholly outside, and so is every mask cell in it, so the answer matches
    /// sampling exactly. Built once per lasso, off the main thread.
    public struct Coverage: Sendable {
        let mask: Mask
        let bounds: CGRect
        let block: Int
        let cols: Int
        let rows: Int
        /// Summed-area tables (`cols + 1` wide) of edge blocks and of inside blocks.
        let edges: [Int32]
        let inside: [Int32]

        /// `true` when every point of `r` tests inside (`contains`), `false` when none does, `nil`
        /// when that is not known and the stroke needs sampling.
        public func uniform(over r: CGRect) -> Bool? {
            guard !r.isNull, !r.isInfinite else { return nil }
            let clip = r.intersection(bounds)
            guard !clip.isNull else { return false }
            let m = mask
            func col(_ x: CGFloat) -> Int { min(max(Int((x - m.origin.x) * m.scale), 0), m.width - 1) / block }
            func row(_ y: CGFloat) -> Int { min(max(Int((y - m.origin.y) * m.scale), 0), m.height - 1) / block }
            let x0 = col(clip.minX), x1 = col(clip.maxX), y0 = row(clip.minY), y1 = row(clip.maxY)
            let w = cols + 1
            func sum(_ t: [Int32]) -> Int32 {
                t[(y1 + 1) * w + x1 + 1] - t[y0 * w + x1 + 1] - t[(y1 + 1) * w + x0] + t[y0 * w + x0]
            }
            guard sum(edges) == 0 else { return nil }
            let n = sum(inside)
            if n == 0 { return false }
            let within = r.minX >= bounds.minX && r.maxX <= bounds.maxX && r.minY >= bounds.minY && r.maxY <= bounds.maxY
            return n == Int32((x1 - x0 + 1) * (y1 - y0 + 1)) && within ? true : nil
        }
    }

    /// The coverage grid, or nil when the polygon has no mask (too small to rasterise).
    public func coverage() -> Coverage? {
        guard let m = mask else { return nil }
        let block = max(1, Int((m.scale * 4).rounded()))
        let cols = (m.width + block - 1) / block, rows = (m.height + block - 1) / block
        var edge = [UInt8](repeating: 0, count: cols * rows)
        // Every block an edge's bounding box reaches counts as an edge block (conservative: such a
        // block is only sampled, never decided wrongly).
        func cell(_ v: CGFloat, _ o: CGFloat, _ limit: Int) -> Int { min(max(Int((v - o) * m.scale), 0), limit - 1) }
        var j = points.count - 1
        for i in 0..<points.count {
            let a = points[i], b = points[j]
            j = i
            let cx0 = cell(min(a.x, b.x), m.origin.x, m.width) / block, cx1 = cell(max(a.x, b.x), m.origin.x, m.width) / block
            let cy0 = cell(min(a.y, b.y), m.origin.y, m.height) / block, cy1 = cell(max(a.y, b.y), m.origin.y, m.height) / block
            for y in cy0...cy1 { for x in cx0...cx1 { edge[y * cols + x] = 1 } }
        }
        let w = cols + 1
        var edges = [Int32](repeating: 0, count: w * (rows + 1))
        var inside = [Int32](repeating: 0, count: w * (rows + 1))
        for y in 0..<rows {
            var re: Int32 = 0, ri: Int32 = 0
            let my = y * block
            for x in 0..<cols {
                let e = edge[y * cols + x]
                re += Int32(e)
                // A block with no edge is uniform: any of its mask cells tells which side it is on.
                if e == 0 { ri += Int32(m.cells[my * m.width + x * block]) }
                edges[(y + 1) * w + x + 1] = edges[y * w + x + 1] + re
                inside[(y + 1) * w + x + 1] = inside[y * w + x + 1] + ri
            }
        }
        return Coverage(mask: m, bounds: bounds, block: block, cols: cols, rows: rows, edges: edges, inside: inside)
    }
}

/// Which kinds of content the lasso picks up (the "Included in Selection" switches).
public struct LassoFilter: Sendable, Equatable, Codable {
    public var handwriting: Bool
    public var images: Bool
    public var shapes: Bool
    /// Lines and connectors with an arrow head (the "Arrows" row).
    public var arrows: Bool
    public var textBoxes: Bool
    /// The "Equations" and "Tape" rows. Nib has no equation objects yet; tape belongs to the
    /// Tape tool, which reads this switch.
    public var equations: Bool
    public var tape: Bool
    public var stickyNotes: Bool

    public init(handwriting: Bool = true, images: Bool = true, shapes: Bool = true, arrows: Bool = true,
                textBoxes: Bool = true, equations: Bool = true, tape: Bool = true, stickyNotes: Bool = true) {
        self.handwriting = handwriting
        self.images = images
        self.shapes = shapes
        self.arrows = arrows
        self.textBoxes = textBoxes
        self.equations = equations
        self.tape = tape
        self.stickyNotes = stickyNotes
    }

    public static let all = LassoFilter()

    enum CodingKeys: String, CodingKey { case handwriting, images, shapes, arrows, textBoxes, equations, tape, stickyNotes }

    /// Settings saved before a row existed turn that row on.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        handwriting = try c.decodeIfPresent(Bool.self, forKey: .handwriting) ?? true
        images = try c.decodeIfPresent(Bool.self, forKey: .images) ?? true
        shapes = try c.decodeIfPresent(Bool.self, forKey: .shapes) ?? true
        arrows = try c.decodeIfPresent(Bool.self, forKey: .arrows) ?? true
        textBoxes = try c.decodeIfPresent(Bool.self, forKey: .textBoxes) ?? true
        equations = try c.decodeIfPresent(Bool.self, forKey: .equations) ?? true
        tape = try c.decodeIfPresent(Bool.self, forKey: .tape) ?? true
        stickyNotes = try c.decodeIfPresent(Bool.self, forKey: .stickyNotes) ?? true
    }

    public func includes(_ kind: LassoObject.Kind) -> Bool {
        switch kind {
        case .text: textBoxes
        case .image: images
        case .shape: shapes
        case .arrow: arrows
        case .sticky: stickyNotes
        case .tape: tape
        // The filter has no row for links; they go with whatever the lasso takes.
        case .link: true
        }
    }
}

/// An object as the lasso sees it.
public struct LassoObject: Sendable, Equatable {
    public enum Kind: Sendable { case text, image, shape, arrow, sticky, tape, link }
    public var id: String
    public var kind: Kind
    public var frame: CGRect
    public var rotation: Double

    public init(id: String, kind: Kind, frame: CGRect, rotation: Double = 0) {
        self.id = id
        self.kind = kind
        self.frame = frame
        self.rotation = rotation
    }
}

/// Pure lasso geometry. No PencilKit: strokes come in as sample
/// points in page space (see `NibInk.StrokeSampling`), so everything here is host tested.
public enum LassoGeometry {

    /// Drops points closer than `minDistance` to the last kept one (lasso input while drawing).
    public static func simplify(_ points: [CGPoint], minDistance: CGFloat) -> [CGPoint] {
        guard var last = points.first else { return [] }
        var out = [last]
        let d2 = minDistance * minDistance
        for p in points.dropFirst() {
            let dx = p.x - last.x, dy = p.y - last.y
            if dx * dx + dy * dy >= d2 { out.append(p); last = p }
        }
        if out.count > 1, let end = points.last, end != out.last { out.append(end) }
        return out
    }

    /// Share of `samples` inside `polygon` (0 for no samples).
    public static func fractionInside(_ samples: [CGPoint], _ polygon: LassoPolygon) -> Double {
        guard !samples.isEmpty else { return 0 }
        var n = 0
        for p in samples where polygon.contains(p) { n += 1 }
        return Double(n) / Double(samples.count)
    }

    /// The stroke rule: any of the stroke's ink inside the loop selects the whole stroke. A sample
    /// inside, or the loop's edge within `radius` (half the ink width) of the centre line between
    /// samples, so a loop that only crosses the stroke or grazes its ink edge selects it too.
    ///
    /// A loop around 3%, 10% or 40% of a straight line, or around a middle slice with neither end inside,
    /// moves the whole line; a loop whose edge lies inside the ink but off the centre line selects it,
    /// one just outside the ink does not. Before, Nib needed half the samples inside (a guess).
    public static func selectsStroke(samples: [CGPoint], polygon: LassoPolygon, radius: Double = 0) -> Bool {
        guard !samples.isEmpty, polygon.points.count >= 3 else { return false }
        if samples.contains(where: polygon.contains) { return true }
        let edges = polygon.points
        let r = max(0, radius)
        let area = polygon.bounds.insetBy(dx: -r, dy: -r)
        for i in 0..<max(1, samples.count - 1) {
            let a = samples[i], b = samples.count == 1 ? a : samples[i + 1]
            let box = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
                .insetBy(dx: -r, dy: -r)
            guard box.intersects(area) else { continue }
            let hit = polygon.anyEdge(near: box) { j in
                segmentDistance(a, b, edges[j], edges[(j + 1) % edges.count]) <= r
            }
            if hit { return true }
        }
        return false
    }

    /// Distance between segments a-b and c-d (0 when they cross).
    static func segmentDistance(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> Double {
        func cross(_ o: CGPoint, _ p: CGPoint, _ q: CGPoint) -> Double {
            Double((p.x - o.x) * (q.y - o.y) - (p.y - o.y) * (q.x - o.x))
        }
        let d1 = cross(c, d, a), d2 = cross(c, d, b), d3 = cross(a, b, c), d4 = cross(a, b, d)
        if ((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0)) && ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0)) { return 0 }
        func point(_ p: CGPoint, _ u: CGPoint, _ v: CGPoint) -> Double {
            let dx = Double(v.x - u.x), dy = Double(v.y - u.y), l2 = dx * dx + dy * dy
            let t = l2 > 0 ? min(max((Double(p.x - u.x) * dx + Double(p.y - u.y) * dy) / l2, 0), 1) : 0
            return hypot(Double(p.x - u.x) - t * dx, Double(p.y - u.y) - t * dy)
        }
        return min(point(a, c, d), point(b, c, d), point(c, a, b), point(d, a, b))
    }

    /// The four corners of a frame rotated by `rotation` radians about its centre.
    public static func corners(of frame: CGRect, rotation: Double) -> [CGPoint] {
        let c = CGPoint(x: frame.midX, y: frame.midY)
        let pts = [CGPoint(x: frame.minX, y: frame.minY), CGPoint(x: frame.maxX, y: frame.minY),
                   CGPoint(x: frame.maxX, y: frame.maxY), CGPoint(x: frame.minX, y: frame.maxY)]
        guard rotation != 0 else { return pts }
        let t = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: rotation).translatedBy(x: -c.x, y: -c.y)
        return pts.map { $0.applying(t) }
    }

    /// Axis-aligned bounds of a rotated frame.
    public static func bounds(of frame: CGRect, rotation: Double) -> CGRect {
        guard rotation != 0 else { return frame }
        return LassoPolygon(points: corners(of: frame, rotation: rotation)).bounds
    }

    /// The object rule: the centre inside, or at least half of a 3 x 3 grid over the (rotated) frame.
    public static func selectsObject(frame: CGRect, rotation: Double = 0, polygon: LassoPolygon) -> Bool {
        guard polygon.bounds.intersects(bounds(of: frame, rotation: rotation)) else { return false }
        let c = CGPoint(x: frame.midX, y: frame.midY)
        if polygon.contains(c) { return true }
        let t = rotation == 0 ? CGAffineTransform.identity
            : CGAffineTransform(translationX: c.x, y: c.y).rotated(by: rotation).translatedBy(x: -c.x, y: -c.y)
        var inside = 0
        for fy in [0.0, 0.5, 1.0] {
            for fx in [0.0, 0.5, 1.0] {
                let p = CGPoint(x: frame.minX + frame.width * fx, y: frame.minY + frame.height * fy).applying(t)
                if polygon.contains(p) { inside += 1 }
            }
        }
        return inside >= 5
    }

    /// Runs the whole selection. Strokes are given by count and two closures so only strokes whose
    /// `renderBounds` meet the loop's bounds are ever sampled (the prefilter that keeps dense pages fast).
    /// `strokeRadius`: half a stroke's ink width (page points), so a loop grazing its ink selects it.
    public static func select(strokeCount: Int, strokeBounds: (Int) -> CGRect, strokeSamples: (Int) -> [CGPoint],
                              strokeRadius: (Int) -> Double = { _ in 0 },
                              objects: [LassoObject], polygon: LassoPolygon,
                              filter: LassoFilter = .all) -> (strokes: IndexSet, objects: [String]) {
        var strokes = IndexSet()
        guard polygon.isUsable else { return (strokes, []) }
        if filter.handwriting {
            // Strokes wholly inside or outside the loop are decided from their bounds; only the ones
            // crossing its edge are sampled. Every sample lies within the render bounds.
            let coverage = strokeCount > 32 ? polygon.coverage() : nil
            for i in 0..<strokeCount {
                let b = strokeBounds(i)
                guard polygon.bounds.intersects(b) else { continue }
                if let all = coverage?.uniform(over: b) {
                    if all { strokes.insert(i) }
                    continue
                }
                if selectsStroke(samples: strokeSamples(i), polygon: polygon, radius: strokeRadius(i)) { strokes.insert(i) }
            }
        }
        let ids = objects.filter { filter.includes($0.kind) }.filter { selectsObject(frame: $0.frame, rotation: $0.rotation, polygon: polygon) }.map(\.id)
        return (strokes, ids)
    }

    /// The topmost object under `point` (tap to select). `objects` is back to front.
    public static func hitObject(at point: CGPoint, in objects: [LassoObject], slop: CGFloat = 0) -> String? {
        for o in objects.reversed() {
            let poly = LassoPolygon(points: corners(of: o.frame.insetBy(dx: -slop, dy: -slop), rotation: o.rotation))
            if poly.contains(point) { return o.id }
        }
        return nil
    }

    /// The finished freehand lasso as drawn. The tails that run past
    /// the point where the loop closes are cut at that crossing (`trimmedLoop`), the rest is smoothed
    /// as an open curve that never overshoots (`smoothedOpen`), and the gap between its two ends is
    /// the straight line a closed path draws. The closed curve of `smoothed` bent both ends towards
    /// that closing line and drew small hooks there.
    public static func lassoOutline(_ points: [CGPoint], segments: Int = 6) -> [CGPoint] {
        smoothedOpen(trimmedLoop(points), segments: segments)
    }

    /// `points` without the tails beyond the place where the stroke's end crosses its start (an
    /// overshoot past the starting point): the loop then starts and ends at that crossing. Only the
    /// first and last third are searched, so a figure eight in the middle is kept. Unchanged when the
    /// ends do not cross.
    public static func trimmedLoop(_ points: [CGPoint]) -> [CGPoint] {
        let n = points.count
        guard n >= 6 else { return points }
        let reach = max(2, n / 3)
        // The crossing nearest the ends: end segments from the last one inwards, start segments from the first.
        for j in stride(from: n - 2, through: max(n - 1 - reach, 2), by: -1) {
            for i in 0..<min(reach, j - 1) {
                if let x = segmentIntersection(points[i], points[i + 1], points[j], points[j + 1]) {
                    return [x] + Array(points[(i + 1)...j])
                }
            }
        }
        return points
    }

    /// Where segments `a1 a2` and `b1 b2` cross, if they do.
    static func segmentIntersection(_ a1: CGPoint, _ a2: CGPoint, _ b1: CGPoint, _ b2: CGPoint) -> CGPoint? {
        let r = CGPoint(x: a2.x - a1.x, y: a2.y - a1.y), s = CGPoint(x: b2.x - b1.x, y: b2.y - b1.y)
        let denom = r.x * s.y - r.y * s.x
        guard abs(denom) > 1e-9 else { return nil }
        let q = CGPoint(x: b1.x - a1.x, y: b1.y - a1.y)
        let t = (q.x * s.y - q.y * s.x) / denom
        let u = (q.x * r.y - q.y * r.x) / denom
        guard (0...1).contains(t), (0...1).contains(u) else { return nil }
        return CGPoint(x: a1.x + t * r.x, y: a1.y + t * r.y)
    }

    /// Open centripetal Catmull-Rom curve through `points` (first and last included): unlike the
    /// uniform kind it makes no loops or overshoots where the spacing of the points changes.
    public static func smoothedOpen(_ points: [CGPoint], segments: Int = 6) -> [CGPoint] {
        let n = points.count
        guard n >= 3, segments > 0 else { return points }
        func at(_ k: Int) -> CGPoint {
            if k < 0 { return CGPoint(x: 2 * points[0].x - points[1].x, y: 2 * points[0].y - points[1].y) }
            if k >= n { return CGPoint(x: 2 * points[n - 1].x - points[n - 2].x, y: 2 * points[n - 1].y - points[n - 2].y) }
            return points[k]
        }
        func lerp(_ a: CGPoint, _ b: CGPoint, _ ta: CGFloat, _ tb: CGFloat, _ t: CGFloat) -> CGPoint {
            let d = tb - ta
            return CGPoint(x: (tb - t) / d * a.x + (t - ta) / d * b.x, y: (tb - t) / d * a.y + (t - ta) / d * b.y)
        }
        func knot(_ a: CGPoint, _ b: CGPoint) -> CGFloat { max(sqrt(hypot(b.x - a.x, b.y - a.y)), 1e-4) }
        var out: [CGPoint] = []
        out.reserveCapacity((n - 1) * segments + 1)
        for i in 0..<(n - 1) {
            let p0 = at(i - 1), p1 = points[i], p2 = points[i + 1], p3 = at(i + 2)
            let t0: CGFloat = 0, t1 = t0 + knot(p0, p1), t2 = t1 + knot(p1, p2), t3 = t2 + knot(p2, p3)
            for s in 0..<segments {
                let t = t1 + (t2 - t1) * CGFloat(s) / CGFloat(segments)
                let a1 = lerp(p0, p1, t0, t1, t), a2 = lerp(p1, p2, t1, t2, t), a3 = lerp(p2, p3, t2, t3, t)
                let b1 = lerp(a1, a2, t0, t2, t), b2 = lerp(a2, a3, t1, t3, t)
                out.append(lerp(b1, b2, t1, t2, t))
            }
        }
        out.append(points[n - 1])
        return out
    }

    /// Closed Catmull-Rom curve through `points`, for drawing the finished lasso smoothly.
    public static func smoothed(_ points: [CGPoint], segments: Int = 6) -> [CGPoint] {
        let n = points.count
        guard n >= 4, segments > 0 else { return points }
        var out: [CGPoint] = []
        out.reserveCapacity(n * segments)
        for i in 0..<n {
            let p0 = points[(i - 1 + n) % n], p1 = points[i], p2 = points[(i + 1) % n], p3 = points[(i + 2) % n]
            for s in 0..<segments {
                let t = CGFloat(s) / CGFloat(segments)
                let t2 = t * t, t3 = t2 * t
                let x = 0.5 * ((2 * p1.x) + (-p0.x + p2.x) * t + (2 * p0.x - 5 * p1.x + 4 * p2.x - p3.x) * t2
                               + (-p0.x + 3 * p1.x - 3 * p2.x + p3.x) * t3)
                let y = 0.5 * ((2 * p1.y) + (-p0.y + p2.y) * t + (2 * p0.y - 5 * p1.y + 4 * p2.y - p3.y) * t2
                               + (-p0.y + 3 * p1.y - 3 * p2.y + p3.y) * t3)
                out.append(CGPoint(x: x, y: y))
            }
        }
        return out
    }
}

/// Move and resize of a selection, as page-space affine transforms (spec 2.5). Strokes get
/// `stroke.transform.concatenating(t)`; objects get their frames mapped here.
public enum SelectionTransform {
    public enum Corner: Sendable, CaseIterable { case topLeft, topRight, bottomRight, bottomLeft }

    public static func point(_ corner: Corner, of r: CGRect) -> CGPoint {
        switch corner {
        case .topLeft: CGPoint(x: r.minX, y: r.minY)
        case .topRight: CGPoint(x: r.maxX, y: r.minY)
        case .bottomRight: CGPoint(x: r.maxX, y: r.maxY)
        case .bottomLeft: CGPoint(x: r.minX, y: r.maxY)
        }
    }

    public static func opposite(_ corner: Corner) -> Corner {
        switch corner {
        case .topLeft: .bottomRight
        case .topRight: .bottomLeft
        case .bottomRight: .topLeft
        case .bottomLeft: .topRight
        }
    }

    /// Uniform scale about `anchor`.
    public static func scale(_ s: CGFloat, about anchor: CGPoint) -> CGAffineTransform {
        CGAffineTransform(translationX: anchor.x, y: anchor.y).scaledBy(x: s, y: s).translatedBy(x: -anchor.x, y: -anchor.y)
    }

    /// Smallest text size a resize may make (points).
    public static let minTextSize: Double = 1
    /// Smallest width a resize may give the widest selected stroke (points).
    public static let minStrokeWidth: CGFloat = 0.25

    /// The smallest scale that keeps the selection's smallest text at `minTextSize` and its widest
    /// stroke at `minStrokeWidth`. At most 1; 0 when there is nothing to keep.
    public static func minimumScale(textSizes: [Double], strokeWidths: [CGFloat]) -> CGFloat {
        var m: CGFloat = 0
        if let t = textSizes.filter({ $0 > 0 }).min() { m = max(m, CGFloat(minTextSize / t)) }
        if let w = strokeWidths.filter({ $0 > 0 }).max() { m = max(m, minStrokeWidth / w) }
        return min(m, 1)
    }

    /// Dragging `corner` of `bounds` to `location`: uniform scale from the opposite corner, kept
    /// between `minSide` (on the longer side), `minScale` (see `minimumScale`) and `maxScale`.
    /// Returns the scale and its anchor.
    public static func resize(_ bounds: CGRect, corner: Corner, to location: CGPoint, minSide: CGFloat = 12,
                              minScale contentMin: CGFloat = 0,
                              maxScale: CGFloat = 20) -> (scale: CGFloat, anchor: CGPoint) {
        let anchor = point(opposite(corner), of: bounds)
        let start = point(corner, of: bounds)
        let d0 = hypot(start.x - anchor.x, start.y - anchor.y)
        guard d0 > 0.001 else { return (1, anchor) }
        // Project the pointer onto the diagonal so the corner follows the pointer along it.
        let ux = (start.x - anchor.x) / d0, uy = (start.y - anchor.y) / d0
        let along = (location.x - anchor.x) * ux + (location.y - anchor.y) * uy
        let longest = max(bounds.width, bounds.height)
        let minScale = max(longest > 0 ? min(1, minSide / longest) : 1, min(contentMin, 1))
        let s = min(max(along / d0, minScale), maxScale)
        return (s, anchor)
    }

    /// A frame under a translate and uniform scale transform (no rotation or shear).
    public static func apply(_ t: CGAffineTransform, to frame: CGRect) -> CGRect {
        frame.applying(t).standardized
    }

    /// The uniform scale factor of a translate-and-scale transform.
    public static func scaleFactor(of t: CGAffineTransform) -> CGFloat {
        sqrt(abs(t.a * t.d - t.b * t.c))
    }

    /// The four edge handles, at the middle of each side.
    public enum Edge: Sendable, CaseIterable { case top, right, bottom, left }

    public static func point(_ edge: Edge, of r: CGRect) -> CGPoint {
        switch edge {
        case .top: CGPoint(x: r.midX, y: r.minY)
        case .right: CGPoint(x: r.maxX, y: r.midY)
        case .bottom: CGPoint(x: r.midX, y: r.maxY)
        case .left: CGPoint(x: r.minX, y: r.midY)
        }
    }

    /// Dragging `edge` of `bounds` to `location`: a scale along one axis from the opposite edge
    /// (from the centre with `fromCenter`, Option), or uniform with `proportional` (Shift), never
    /// below `minSide` on that axis and never flipped.
    public static func resize(_ bounds: CGRect, edge: Edge, to location: CGPoint, minSide: CGFloat = 12,
                              proportional: Bool = false, fromCenter: Bool = false,
                              maxScale: CGFloat = 20) -> CGAffineTransform {
        let horizontal = edge == .left || edge == .right
        let length = horizontal ? bounds.width : bounds.height
        guard length > 0.001 else { return .identity }
        let anchor: CGPoint = fromCenter ? CGPoint(x: bounds.midX, y: bounds.midY) : point(opposite(edge), of: bounds)
        let start = point(edge, of: bounds)
        let d0 = horizontal ? start.x - anchor.x : start.y - anchor.y
        let d1 = horizontal ? location.x - anchor.x : location.y - anchor.y
        guard abs(d0) > 0.001 else { return .identity }
        let minScale = min(1, minSide / length)
        let k = min(max(d1 / d0, minScale), maxScale)
        let sx = horizontal || proportional ? k : 1
        let sy = !horizontal || proportional ? k : 1
        return CGAffineTransform(translationX: anchor.x, y: anchor.y).scaledBy(x: sx, y: sy)
            .translatedBy(x: -anchor.x, y: -anchor.y)
    }

    public static func opposite(_ edge: Edge) -> Edge {
        switch edge {
        case .top: .bottom
        case .right: .left
        case .bottom: .top
        case .left: .right
        }
    }

    /// Dragging `corner` of a shape's box to `location` resizes it freely: width and height
    /// follow the pointer apart, from the opposite corner (from the centre with `fromCenter`), never
    /// below `minSide` and never flipped. Shift keeps
    /// proportions (`resize(_:corner:...)`).
    public static func resizeFree(_ bounds: CGRect, corner: Corner, to location: CGPoint, minSide: CGFloat = 12,
                                  fromCenter: Bool = false, maxScale: CGFloat = 20) -> CGAffineTransform {
        let anchor = fromCenter ? CGPoint(x: bounds.midX, y: bounds.midY) : point(opposite(corner), of: bounds)
        let start = point(corner, of: bounds)
        func axis(_ s0: CGFloat, _ s1: CGFloat, _ length: CGFloat) -> CGFloat {
            guard abs(s0) > 0.001, length > 0.001 else { return 1 }
            return min(max(s1 / s0, min(1, minSide / length)), maxScale)
        }
        let sx = axis(start.x - anchor.x, location.x - anchor.x, bounds.width)
        let sy = axis(start.y - anchor.y, location.y - anchor.y, bounds.height)
        return CGAffineTransform(translationX: anchor.x, y: anchor.y).scaledBy(x: sx, y: sy)
            .translatedBy(x: -anchor.x, y: -anchor.y)
    }

    /// Corner drag scaled from the centre (Option): the corner follows the pointer along the diagonal.
    public static func resizeFromCenter(_ bounds: CGRect, corner: Corner, to location: CGPoint,
                                        minSide: CGFloat = 12, minScale contentMin: CGFloat = 0,
                                        maxScale: CGFloat = 20) -> CGAffineTransform {
        let c = CGPoint(x: bounds.midX, y: bounds.midY)
        let start = point(corner, of: bounds)
        let d0 = hypot(start.x - c.x, start.y - c.y)
        guard d0 > 0.001 else { return .identity }
        let along = ((location.x - c.x) * (start.x - c.x) + (location.y - c.y) * (start.y - c.y)) / d0
        let longest = max(bounds.width, bounds.height)
        let minScale = max(longest > 0 ? min(1, minSide / longest) : 1, min(contentMin, 1))
        return scale(min(max(along / d0, minScale), maxScale), about: c)
    }

    /// Angles the rotate handle snaps to (0, 90, 180, 270 degrees) and how close it must come.
    public static let rotationSnap = 3.0 * Double.pi / 180

    /// The rotation of a drag on the rotate handle from `start` to `location` about `center`,
    /// snapped to a right angle when within `rotationSnap`.
    public static func rotation(about center: CGPoint, from start: CGPoint, to location: CGPoint) -> CGFloat {
        let a0 = atan2(start.y - center.y, start.x - center.x)
        let a1 = atan2(location.y - center.y, location.x - center.x)
        var a = Double(a1 - a0)
        while a > .pi { a -= 2 * .pi }
        while a <= -.pi { a += 2 * .pi }
        let quarter = Double.pi / 2
        let nearest = (a / quarter).rounded() * quarter
        if abs(a - nearest) < rotationSnap { a = nearest }
        return CGFloat(a)
    }

    public static func rotate(_ angle: CGFloat, about c: CGPoint) -> CGAffineTransform {
        CGAffineTransform(translationX: c.x, y: c.y).rotated(by: angle).translatedBy(x: -c.x, y: -c.y)
    }

    /// `t` split into rotation (radians) and the scales along its own axes (no shear: a move, a
    /// rotation, a uniform scale or a scale along the page axes, which is all a selection makes).
    public static func decompose(_ t: CGAffineTransform) -> (rotation: CGFloat, sx: CGFloat, sy: CGFloat) {
        let sx = hypot(t.a, t.b)
        guard sx > 0 else { return (0, 0, 0) }
        return (atan2(t.b, t.a), sx, (t.a * t.d - t.b * t.c) / sx)
    }

    /// An object moved, resized or rotated by `t`. Its centre follows `t`; a rotation adds to the
    /// object's own; a scale scales its frame. Text scales its font sizes and padding with a uniform
    /// scale; a one-axis resize changes only its box.
    /// Images keep their aspect ratio (a one-axis scale becomes the mean of the two). A one-axis
    /// scale of an object turned off the page axes scales it by the mean too, so nothing shears.
    public static func apply(_ t: CGAffineTransform, to item: PageItem, now: Date = .nibNow()) -> PageItem {
        let (angle, sx, sy) = decompose(t)
        let uniform = abs(sx - sy) < 0.0001
        func move(_ h: inout ObjectHeader, keepAspect: Bool) {
            let f = CGRect(h.frame)
            let c = CGPoint(x: f.midX, y: f.midY).applying(t)
            var kx = abs(sx), ky = abs(sy)
            let turned = abs(sin(2 * h.rotation)) > 0.0001
            if !uniform && (keepAspect || turned) { kx = sqrt(kx * ky); ky = kx }
            // A quarter turn of the object swaps which page axis its width lies along.
            if !uniform && !keepAspect && !turned && abs(sin(h.rotation)) > 0.5 { swap(&kx, &ky) }
            let w = f.width * kx, hh = f.height * ky
            h.frame = Rect(CGRect(x: c.x - w / 2, y: c.y - hh / 2, width: w, height: hh))
            if abs(angle) > 0.00001 { h.rotation = normalized(h.rotation + Double(angle)) }
            h.modifiedAt = now
        }
        switch item {
        case .text(var o):
            move(&o.header, keepAspect: false)
            let s = sqrt(abs(sx * sy))
            if uniform && abs(s - 1) > 0.0001 {
                // Never down to 0: a size of 0 cannot be scaled back up.
                o.style.size = max(round2(o.style.size * s), minTextSize)
                o.style.padding *= s
                for i in o.runs.indices {
                    if let size = o.runs[i].size { o.runs[i].size = max(round2(size * s), minTextSize) }
                }
            }
            return .text(o)
        case .image(var o):
            move(&o.header, keepAspect: true)
            return .image(o)
        case .shape(var o):
            move(&o.header, keepAspect: false)
            return .shape(o)
        case .tape(let o):
            // Tape has no rotation of its own: the centre line takes the whole transform.
            return .tape(TapeEditing.transformed(o, by: t, now: now))
        case .link(var o):
            // An upright box (a PDF link rect), never a rotation of its own: its centre follows `t`, its sides
            // scale, and a turn nearest an odd number of quarter turns swaps them. Not the bounds of the turned
            // box, which grew with every rotation.
            let f = CGRect(o.header.frame)
            let c = CGPoint(x: f.midX, y: f.midY).applying(t)
            var w = f.width * abs(sx), h = f.height * abs(sy)
            if Int((Double(angle) / (.pi / 2)).rounded()) % 2 != 0 { swap(&w, &h) }
            o.header.frame = LinkEditing.box(CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h))
            o.header.modifiedAt = now
            return .link(o)
        case .ink, .unknown:
            return item
        }
    }

    /// An angle in (-pi, pi], with values within a millionth of zero stored as 0.
    static func normalized(_ a: Double) -> Double {
        var a = a.truncatingRemainder(dividingBy: 2 * .pi)
        if a > .pi { a -= 2 * .pi }
        if a <= -.pi { a += 2 * .pi }
        return abs(a) < 0.000001 ? 0 : a
    }

    static func round2(_ v: Double) -> Double { (v * 2).rounded() / 2 }
}

public extension CGRect {
    init(_ r: Rect) { self.init(x: r.x, y: r.y, width: r.w, height: r.h) }
}

public extension Rect {
    init(_ r: CGRect) { self.init(x: r.origin.x, y: r.origin.y, w: r.width, h: r.height) }
}
