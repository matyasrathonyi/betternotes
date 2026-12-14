import CoreGraphics
import Foundation
import NibFormat

// MARK: Connectors

/// Elbow and curved connectors between shapes (the Shapes sub-bar). A connector is a
/// `line` shape with a `route` and optional end attachments (FORMAT.md section 4, version 2). The
/// ends follow the objects they are attached to: every move of an object rewrites its connectors.
public enum Connectors {
    /// The four connection points of an object (edge midpoints), normalised to its frame.
    public static let anchors: [[Double]] = [[0.5, 0], [1, 0.5], [0.5, 1], [0, 0.5]]

    /// A point normalised to an object's unrotated frame, in page points (rotation applied).
    public static func point(_ at: [Double], frame: Rect, rotation: Double) -> CGPoint {
        let f = CGRect(frame)
        let x = at.count > 0 ? at[0] : 0.5, y = at.count > 1 ? at[1] : 0.5
        let p = CGPoint(x: f.minX + f.width * x, y: f.minY + f.height * y)
        guard rotation != 0 else { return p }
        let c = CGPoint(x: f.midX, y: f.midY)
        return p.applying(CGAffineTransform(translationX: c.x, y: c.y).rotated(by: rotation).translatedBy(x: -c.x, y: -c.y))
    }

    public struct Target: Sendable {
        public var id: String
        public var frame: Rect
        public var rotation: Double
        public init(id: String, frame: Rect, rotation: Double) {
            self.id = id
            self.frame = frame
            self.rotation = rotation
        }
    }

    /// The connection point nearest to `p` within `tolerance`, or the nearest one of an object `p`
    /// is inside. Topmost target first.
    public static func attachment(near p: CGPoint, targets: [Target], tolerance: CGFloat) -> (ShapeAttachment, CGPoint)? {
        var best: (ShapeAttachment, CGPoint, CGFloat)?
        for t in targets.reversed() {
            let inside = LassoGeometry.bounds(of: CGRect(t.frame), rotation: t.rotation).contains(p)
            for a in anchors {
                let q = point(a, frame: t.frame, rotation: t.rotation)
                let d = hypot(q.x - p.x, q.y - p.y)
                guard d <= tolerance || inside else { continue }
                if best == nil || d < best!.2 { best = (ShapeAttachment(objectId: t.id, at: a), q, d) }
            }
            if inside, best != nil { break }
        }
        return best.map { ($0.0, $0.1) }
    }

    /// A connector from `a` to `b` in page points: frame is their bounding box, `points` the two ends.
    public static func shape(from a: CGPoint, to b: CGPoint, route: ConnectorRoute, start: ShapeAttachment?,
                             end: ShapeAttachment?, stroke: ShapeStroke, now: Date = .nibNow()) -> ShapeObject {
        var s = ShapeObject(header: ObjectHeader(z: "a0", frame: Rect(x: 0, y: 0, w: 1, h: 1), createdAt: now), shape: .line,
                            stroke: stroke, fill: nil, route: route, start: start, end: end, arrowEnd: true)
        setEnds(&s, a, b)
        return s
    }

    /// Puts a line's ends at `a` and `b` (page points); the frame becomes the bounding box of its points.
    /// A curved connector's middle points (version 3) move with the ends: the turn, scale and shift that
    /// takes the old ends to the new ones, so the curve keeps its shape.
    public static func setEnds(_ s: inout ShapeObject, _ a: CGPoint, _ b: CGPoint) {
        var middle: [CGPoint] = []
        if let pts = s.points, pts.count > 2, let (a0, b0) = ends(s) {
            let inner = pts[1..<(pts.count - 1)].map { point($0, frame: s.header.frame, rotation: s.header.rotation) }
            let v0 = CGVector(dx: b0.x - a0.x, dy: b0.y - a0.y), v1 = CGVector(dx: b.x - a.x, dy: b.y - a.y)
            let l0 = v0.dx * v0.dx + v0.dy * v0.dy
            middle = inner.map { p in
                guard l0 > 1e-9 else { return CGPoint(x: p.x + a.x - a0.x, y: p.y + a.y - a0.y) }
                // k = v1 / v0 as complex numbers; p' = a + k (p - a0).
                let kr = (v1.dx * v0.dx + v1.dy * v0.dy) / l0, ki = (v1.dy * v0.dx - v1.dx * v0.dy) / l0
                let qx = p.x - a0.x, qy = p.y - a0.y
                return CGPoint(x: a.x + kr * qx - ki * qy, y: a.y + ki * qx + kr * qy)
            }
        }
        setPoints(&s, [a] + middle + [b])
    }

    /// Puts a line through `points` (page points, ends first and last): unrotated, the frame their
    /// bounding box (at least 1 point on each side).
    public static func setPoints(_ s: inout ShapeObject, _ points: [CGPoint]) {
        guard let first = points.first else { return }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in points { minX = min(minX, p.x); maxX = max(maxX, p.x); minY = min(minY, p.y); maxY = max(maxY, p.y) }
        let f = CGRect(x: minX, y: minY, width: max(maxX - minX, 1), height: max(maxY - minY, 1))
        s.header.frame = Rect(f)
        s.header.rotation = 0
        func n(_ p: CGPoint) -> [Double] { [Double((p.x - f.minX) / f.width), Double((p.y - f.minY) / f.height)] }
        s.points = points.map(n)
    }

    /// Points a curved connector is solved through (ends included); past it the connector draws as Nib's
    /// plain curve between its ends.
    public static let maxCurvePoints = 66

    /// A curved connector with middle points (version 3): a Hobby curve through all its points, in `rect`. The
    /// solve is in the unit square and cached by the normalised points (views draw the same connector again on
    /// every bake and zoom), then mapped into `rect`.
    static func throughCurve(_ s: ShapeObject, in r: CGRect) -> [HobbyCurve.Cubic]? {
        guard s.route == .curved, let pts = s.points, pts.count > 2, pts.count <= maxCurvePoints else { return nil }
        let unit: [HobbyCurve.Cubic]
        // Hobby's curve keeps its shape under a uniform scale but not a stretch: solved at the frame's aspect.
        let w = max(Double(r.width), 1e-6), h = max(Double(r.height), 1e-6)
        let key = CurveCache.Key(points: pts, aspect: (w / h * 1_000_000).rounded() / 1_000_000)
        if let hit = CurveCache.shared.get(key) {
            unit = hit
        } else {
            let valid = pts.filter { $0.count >= 2 && $0[0].isFinite && $0[1].isFinite }
            guard valid.count > 2 else { return nil }
            let solved = HobbyCurve.cubics(valid.map { HobbyCurve.Point($0[0] * w, $0[1] * h) }, closed: false)
            func n(_ p: HobbyCurve.Point) -> HobbyCurve.Point { HobbyCurve.Point(p.x / w, p.y / h) }
            unit = solved.map { HobbyCurve.Cubic(n($0.p0), n($0.c1), n($0.c2), n($0.p1)) }
            CurveCache.shared.set(key, unit)
        }
        guard !unit.isEmpty else { return nil }
        func m(_ p: HobbyCurve.Point) -> HobbyCurve.Point {
            HobbyCurve.Point(Double(r.minX) + Double(r.width) * p.x, Double(r.minY) + Double(r.height) * p.y)
        }
        return unit.map { HobbyCurve.Cubic(m($0.p0), m($0.c1), m($0.c2), m($0.p1)) }
    }

    /// Solved connector curves by their normalised points and aspect (64 at most, oldest out).
    final class CurveCache: @unchecked Sendable {
        static let shared = CurveCache()
        private let lock = NSLock()
        struct Key: Hashable {
            var points: [[Double]]
            var aspect: Double
        }
        private var entries: [Key: [HobbyCurve.Cubic]] = [:]
        private var order: [Key] = []
        private(set) var solves = 0
        static let capacity = 64

        func get(_ key: Key) -> [HobbyCurve.Cubic]? {
            lock.lock(); defer { lock.unlock() }
            return entries[key]
        }

        func set(_ key: Key, _ value: [HobbyCurve.Cubic]) {
            lock.lock(); defer { lock.unlock() }
            solves += 1
            if entries[key] == nil { order.append(key) }
            entries[key] = value
            while order.count > Self.capacity { entries[order.removeFirst()] = nil }
        }
    }

    /// A line's two ends in page points (rotation applied).
    public static func ends(_ s: ShapeObject) -> (CGPoint, CGPoint)? {
        guard let pts = s.points, let first = pts.first, let last = pts.last, pts.count >= 2 else { return nil }
        return (point(first, frame: s.header.frame, rotation: s.header.rotation),
                point(last, frame: s.header.frame, rotation: s.header.rotation))
    }

    /// The connector's path between its ends inside `rect` (the frame, or the frame drawn elsewhere).
    public static func path(_ s: ShapeObject, in rect: CGRect) -> CGPath? {
        guard let route = s.route, route != .straight, let pts = s.points, pts.count >= 2,
              let p0 = pts.first, let p1 = pts.last, p0.count >= 2, p1.count >= 2 else { return nil }
        let r = rect.standardized
        let a = CGPoint(x: r.minX + r.width * p0[0], y: r.minY + r.height * p0[1])
        let b = CGPoint(x: r.minX + r.width * p1[0], y: r.minY + r.height * p1[1])
        let p = CGMutablePath()
        if let cubics = throughCurve(s, in: r) {
            func cg(_ q: HobbyCurve.Point) -> CGPoint { CGPoint(x: q.x, y: q.y) }
            p.move(to: cg(cubics[0].p0))
            for c in cubics { p.addCurve(to: cg(c.p1), control1: cg(c.c1), control2: cg(c.c2)) }
            return p
        }
        p.move(to: a)
        switch route {
        case .elbow:
            for q in elbowCorners(s, a, b) { p.addLine(to: q) }
            p.addLine(to: b)
        default:
            let (c1, c2) = curveControls(s, a, b, in: r)
            p.addCurve(to: b, control1: c1, control2: c2)
        }
        return p
    }

    /// The bends of an elbow connector between `a` and `b`. Each end leaves or arrives along its
    /// attached edge's normal (before, an elbow from a box's right side ran down along that side);
    /// a loose end follows the dominant axis.
    static func elbowCorners(_ s: ShapeObject, _ a: CGPoint, _ b: CGPoint) -> [CGPoint] {
        let horizontal = abs(b.x - a.x) >= abs(b.y - a.y)
        let ha = edgeNormal(s.start).map { $0.dx != 0 } ?? horizontal
        let hb = edgeNormal(s.end).map { $0.dx != 0 } ?? horizontal
        switch (ha, hb) {
        case (true, true):
            let mx = (a.x + b.x) / 2
            return [CGPoint(x: mx, y: a.y), CGPoint(x: mx, y: b.y)]
        case (false, false):
            let my = (a.y + b.y) / 2
            return [CGPoint(x: a.x, y: my), CGPoint(x: b.x, y: my)]
        case (true, false):
            return [CGPoint(x: b.x, y: a.y)]
        case (false, true):
            return [CGPoint(x: a.x, y: b.y)]
        }
    }

    /// The outward normal of the edge an end is attached to (`anchors` are edge midpoints).
    static func edgeNormal(_ at: ShapeAttachment?) -> CGVector? {
        guard let at, at.at.count >= 2 else { return nil }
        let u = at.at[0], v = at.at[1]
        if v <= 0.01 { return CGVector(dx: 0, dy: -1) }
        if v >= 0.99 { return CGVector(dx: 0, dy: 1) }
        if u <= 0.01 { return CGVector(dx: -1, dy: 0) }
        if u >= 0.99 { return CGVector(dx: 1, dy: 0) }
        return nil
    }

    /// A curved connector used to leave and arrive horizontally whatever the edges, so
    /// a connector from a box's side down to an image arrived sideways in its last few points and the
    /// head drew as a blob with a tail. The curve now leaves and arrives along the attached edges'
    /// normals (the dominant axis for a loose end); the controls stay inside the frame, which the
    /// selection and hit testing use.
    static func curveControls(_ s: ShapeObject, _ a: CGPoint, _ b: CGPoint, in r: CGRect) -> (CGPoint, CGPoint) {
        let dx = b.x - a.x, dy = b.y - a.y
        let horizontal = abs(dx) >= abs(dy)
        let along = horizontal ? CGVector(dx: dx >= 0 ? 1 : -1, dy: 0) : CGVector(dx: 0, dy: dy >= 0 ? 1 : -1)
        let na = edgeNormal(s.start) ?? along
        let nb = edgeNormal(s.end) ?? CGVector(dx: -along.dx, dy: -along.dy)
        let k = max(20, hypot(dx, dy) * 0.45)
        func clamp(_ p: CGPoint) -> CGPoint {
            CGPoint(x: min(max(p.x, r.minX), r.maxX), y: min(max(p.y, r.minY), r.maxY))
        }
        return (clamp(CGPoint(x: a.x + na.dx * k, y: a.y + na.dy * k)),
                clamp(CGPoint(x: b.x + nb.dx * k, y: b.y + nb.dy * k)))
    }

    /// The direction the line arrives at its end with (for the arrow head), unit vector. With `back`,
    /// the direction of the chord over the last `back` units of the line, so a head of that length
    /// lies along the part of the curve it covers.
    public static func arrival(_ s: ShapeObject, in rect: CGRect, back: CGFloat = 0) -> (tip: CGPoint, direction: CGVector)? {
        guard let pts = s.points, pts.count >= 2, let p1 = pts.last, p1.count >= 2 else { return nil }
        let r = rect.standardized
        if let last = throughCurve(s, in: r)?.last {
            // Walk back along the last piece of the curve through the middle points.
            let b = CGPoint(x: last.p1.x, y: last.p1.y)
            var from = CGPoint(x: last.c2.x, y: last.c2.y)
            if back > 0 {
                var t = 1.0
                while t > 0 {
                    t -= 0.01
                    let q = last.at(max(t, 0))
                    from = CGPoint(x: q.x, y: q.y)
                    if hypot(b.x - from.x, b.y - from.y) >= back { break }
                }
            }
            var d = CGVector(dx: b.x - from.x, dy: b.y - from.y)
            if hypot(d.dx, d.dy) < 0.001 { d = CGVector(dx: b.x - last.p0.x, dy: b.y - last.p0.y) }
            let len = hypot(d.dx, d.dy)
            guard len > 0.001 else { return nil }
            return (b, CGVector(dx: d.dx / len, dy: d.dy / len))
        }
        let b = CGPoint(x: r.minX + r.width * p1[0], y: r.minY + r.height * p1[1])
        let p0 = pts[pts.count - 2]
        let a = CGPoint(x: r.minX + r.width * p0[0], y: r.minY + r.height * p0[1])
        var from = a
        switch s.route {
        case .elbow?:
            from = elbowCorners(s, a, b).last ?? a
        case .curved?:
            let (c1, c2) = curveControls(s, a, b, in: r)
            from = c2
            if back > 0 {
                // Walk back along the cubic to the point `back` away from the tip.
                func at(_ t: CGFloat) -> CGPoint {
                    let m = 1 - t
                    let x = m * m * m * a.x + 3 * m * m * t * c1.x + 3 * m * t * t * c2.x + t * t * t * b.x
                    let y = m * m * m * a.y + 3 * m * m * t * c1.y + 3 * m * t * t * c2.y + t * t * t * b.y
                    return CGPoint(x: x, y: y)
                }
                var t: CGFloat = 1
                while t > 0 {
                    t -= 0.01
                    let q = at(max(t, 0))
                    if hypot(b.x - q.x, b.y - q.y) >= back { from = q; break }
                    from = q
                }
            }
        default: break
        }
        var d = CGVector(dx: b.x - from.x, dy: b.y - from.y)
        if hypot(d.dx, d.dy) < 0.001 { d = CGVector(dx: b.x - a.x, dy: b.y - a.y) }
        let len = hypot(d.dx, d.dy)
        guard len > 0.001 else { return nil }
        return (b, CGVector(dx: d.dx / len, dy: d.dy / len))
    }

    /// The arrow head's length for a stroke `width` drawn at `scale` (both in drawing units): at
    /// least 12 page points, so a hairline still gets a readable head.
    public static func headLength(width: CGFloat, scale: CGFloat = 1) -> CGFloat {
        max(12 * scale, width * 4)
    }

    /// The start of a line, as `arrival` gives its end: the tip at the first point, pointing away from
    /// the line (start arrowheads).
    public static func departure(_ s: ShapeObject, in rect: CGRect, back: CGFloat = 0) -> (tip: CGPoint, direction: CGVector)? {
        guard let pts = s.points, pts.count >= 2 else { return nil }
        var r = s
        r.points = Array(pts.reversed())
        r.start = s.end
        r.end = s.start
        return arrival(r, in: rect, back: back)
    }

    /// The open arrowhead: two barbs from `tip`, stroked with the line.
    public static func openHead(tip: CGPoint, direction d: CGVector, length: CGFloat) -> CGPath {
        let half = length * 0.5
        let base = CGPoint(x: tip.x - d.dx * length * 0.85, y: tip.y - d.dy * length * 0.85)
        let p = CGMutablePath()
        p.move(to: CGPoint(x: base.x - d.dy * half, y: base.y + d.dx * half))
        p.addLine(to: tip)
        p.addLine(to: CGPoint(x: base.x + d.dy * half, y: base.y - d.dx * half))
        return p
    }

    /// An arrow head at `tip` pointing along `direction`, sized for a stroke `width` (same units).
    public static func arrowHead(tip: CGPoint, direction d: CGVector, width: CGFloat, length: CGFloat? = nil) -> CGPath {
        let len = length ?? headLength(width: width), half = len * 0.42
        let base = CGPoint(x: tip.x - d.dx * len, y: tip.y - d.dy * len)
        let p = CGMutablePath()
        p.move(to: tip)
        p.addLine(to: CGPoint(x: base.x - d.dy * half, y: base.y + d.dx * half))
        p.addLine(to: CGPoint(x: base.x + d.dy * half, y: base.y - d.dx * half))
        p.closeSubpath()
        return p
    }

    /// The area the line must not draw into at its head: from the head's base forward past the tip,
    /// a little wider than the head, so the line ends square at the base and never pokes out beside
    /// the point.
    public static func headClearance(tip: CGPoint, direction d: CGVector, length len: CGFloat, width: CGFloat) -> CGPath {
        let half = len * 0.42 + width
        let base = CGPoint(x: tip.x - d.dx * len * 0.85, y: tip.y - d.dy * len * 0.85)
        let front = CGPoint(x: tip.x + d.dx * width * 2, y: tip.y + d.dy * width * 2)
        let p = CGMutablePath()
        p.move(to: CGPoint(x: base.x - d.dy * half, y: base.y + d.dx * half))
        p.addLine(to: CGPoint(x: front.x - d.dy * half, y: front.y + d.dx * half))
        p.addLine(to: CGPoint(x: front.x + d.dy * half, y: front.y - d.dx * half))
        p.addLine(to: CGPoint(x: base.x + d.dy * half, y: base.y - d.dx * half))
        p.closeSubpath()
        return p
    }

    /// Connectors on the page that are attached to any of `ids`, with their ends moved to where those
    /// objects are now. Ends attached to objects that are gone stay where they are.
    public static func follow(_ ids: Set<String>, in o: PageObjects, now: Date = .nibNow()) -> [PageItem] {
        let all = PageObjectEditing.drawable(o).map(\.item)
        var byID: [String: ObjectHeader] = [:]
        for item in all { if let h = PageObjectEditing.header(of: item) { byID[h.id] = h } }
        var out: [PageItem] = []
        for case .shape(var s) in all where s.shape == .line {
            let startHit = s.start.map { ids.contains($0.objectId) } ?? false
            let endHit = s.end.map { ids.contains($0.objectId) } ?? false
            guard (startHit || endHit) && !ids.contains(s.header.id), var (a, b) = ends(s) else { continue }
            if let at = s.start, let h = byID[at.objectId] { a = point(at.at, frame: h.frame, rotation: h.rotation) }
            if let at = s.end, let h = byID[at.objectId] { b = point(at.at, frame: h.frame, rotation: h.rotation) }
            setEnds(&s, a, b)
            s.header.modifiedAt = now
            out.append(.shape(s))
        }
        return out
    }
}

// MARK: Alignment guides

/// Alignment guides while an object is dragged (`Align Objects`): the moving box's
/// edges and centre snap to other objects' edges and centres and to the page's centre; a dashed
/// guide shows a centre match, a solid one an edge match.
public enum AlignmentGuides {
    public struct Guide: Equatable, Sendable {
        public enum Axis: Sendable { case vertical, horizontal }
        public var axis: Axis
        /// x for a vertical guide, y for a horizontal one (page points).
        public var position: CGFloat
        /// Extent along the guide.
        public var from: CGFloat
        public var to: CGFloat
        public var isCenter: Bool
    }

    public struct Result: Equatable, Sendable {
        public var offset: CGVector
        public var guides: [Guide]
    }

    /// Snaps `moving` (already moved by the drag) to `others` and the page within `tolerance`
    /// (page points). Returns the extra offset to apply and the guides to draw.
    public static func snap(_ moving: CGRect, to others: [CGRect], page: CGSize, tolerance: CGFloat) -> Result {
        struct Line { var value: CGFloat; var isCenter: Bool; var extent: (CGFloat, CGFloat) }
        var xs: [Line] = [Line(value: page.width / 2, isCenter: true, extent: (0, page.height))]
        var ys: [Line] = [Line(value: page.height / 2, isCenter: true, extent: (0, page.width))]
        for r in others {
            xs += [Line(value: r.minX, isCenter: false, extent: (r.minY, r.maxY)),
                   Line(value: r.midX, isCenter: true, extent: (r.minY, r.maxY)),
                   Line(value: r.maxX, isCenter: false, extent: (r.minY, r.maxY))]
            ys += [Line(value: r.minY, isCenter: false, extent: (r.minX, r.maxX)),
                   Line(value: r.midY, isCenter: true, extent: (r.minX, r.maxX)),
                   Line(value: r.maxY, isCenter: false, extent: (r.minX, r.maxX))]
        }
        func best(_ own: [(CGFloat, Bool)], _ lines: [Line]) -> (delta: CGFloat, line: Line)? {
            var found: (CGFloat, Line)?
            for (v, center) in own {
                // Centre to centre and edge to edge (an edge never lines up with a centre).
                for l in lines where l.isCenter == center {
                    let d = l.value - v
                    if abs(d) <= tolerance, found == nil || abs(d) < abs(found!.0) { found = (d, l) }
                }
            }
            return found.map { ($0.0, $0.1) }
        }
        let bx = best([(moving.minX, false), (moving.midX, true), (moving.maxX, false)], xs)
        let by = best([(moving.minY, false), (moving.midY, true), (moving.maxY, false)], ys)
        let dx = bx?.delta ?? 0, dy = by?.delta ?? 0
        let r = moving.offsetBy(dx: dx, dy: dy)
        var guides: [Guide] = []
        if let (_, l) = bx {
            guides.append(Guide(axis: .vertical, position: l.value, from: min(l.extent.0, r.minY), to: max(l.extent.1, r.maxY),
                                isCenter: l.isCenter))
        }
        if let (_, l) = by {
            guides.append(Guide(axis: .horizontal, position: l.value, from: min(l.extent.0, r.minX), to: max(l.extent.1, r.maxX),
                                isCenter: l.isCenter))
        }
        return Result(offset: CGVector(dx: dx, dy: dy), guides: guides)
    }
}

/// `Align Objects` on or off (the switch under the lasso's options). Saved per user.
/// Off until the user turns it on (Object Alignment is off by default).
public enum AlignObjectsSetting {
    public static let key = "editorAlignObjects"
    public static let defaultValue = false
    public static func load(from defaults: some ToolStateStorage = UserDefaults.standard) -> Bool {
        guard let data = defaults.data(forKey: key), let v = try? JSONDecoder().decode(Bool.self, from: data) else {
            return defaultValue
        }
        return v
    }
    public static func save(_ on: Bool, to defaults: some ToolStateStorage = UserDefaults.standard) {
        if let data = try? JSONEncoder().encode(on) { defaults.set(data, forKey: key) }
    }
}
