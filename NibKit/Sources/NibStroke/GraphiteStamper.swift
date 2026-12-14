import CoreGraphics
import Foundation

/// The graphite pencil (the only pencil look): a realistic look.
///
/// A stroke is a row of smooth elliptical stamps. Each stamp writes two quantities into a per-stroke deposit:
/// depth L (how far into the paper's tooth the lead reaches, blended by MAX) and amount k (graphite per area,
/// blended by ADD). One resolve per stroke turns them into alpha = C(L + fill k / (1 + k)) x (1 - e^-k), where C is
/// the share of the pixel's paper above that depth (`GraphitePaper`), and composites it with headroom against what
/// is already drawn: out = d + max(darkCap - d, 0) x T, so graphite saturates at 0.88 and never goes black.
///
/// Tilt is continuous (no bins). Above `tiltOn` (52 deg) the footprint never changes, so a typical writing posture (56
/// to 67 deg) does not widen; below it the footprint widens across (the side of the lead) and stretches along the
/// azimuth up to 5 x. Pressure is force over contact area: a wide side contact reaches only the paper's peaks
/// (depth falls with area) while graphite per length follows force (Archard), so tilted marks are lighter per area.
public struct GraphiteModel: Sendable, Equatable {
    // Footprint (2.1), lengths x the slot width w.
    public var uprightMinor = 0.92
    public var tiltOn = 52.0
    public var tiltFull = 28.0
    public var sideMinor = 2.2
    public var elongPower = 1.6
    public var elongMax = 5.0
    public var altitudeMin = 12.0
    public var tipShift = 0.85
    public var tipSkew = 0.35
    // Force (2.2).
    public var forceFloorSin = 0.5
    public var forceRef = 1.0
    public var fingerForce = 1.0
    /// Gain 1.1 and force power 0.8 (were 0.95 and 0.6) keep one and two passes near their earlier tone with the
    /// paper's softer 0.35 ramp and keep light lines grainy (the paper's two reads halve its contrast; light force now
    /// reaches less deep). The cap stays 1.0, below full coverage (1.35), so hard shading keeps the paper's deepest
    /// valleys lighter (cap 1.2 filled them: 2 percent of a hard patch under 0.6 alpha, against 25 at 1.0).
    public var depthGain = 1.1
    public var depthForcePow = 0.8
    public var depthAreaPow = 0.4
    public var depthCap = 1.0
    public var ink = 1.2
    public var amountForcePow = 0.4
    public var amountAreaComp = 0.0
    // Resolve (2.4).
    public var fill = 0.3
    public var darkCap = 0.88
    public var sheen = 0.0
    // Speed (light, optional): depth x (1 - speedK smoothstep(v0, v1, v)), v a causal EMA of speed (pt/s).
    public var speedK = 0.10
    public var speedV0 = 150.0
    public var speedV1 = 800.0
    public var speedTau = 0.03
    // Spacing: step = spacing x 2b, rising to spacingTilted with the tilt amount.
    public var spacing = 0.15
    public var spacingTilted = 0.30
    /// The deposit is rendered at least this fine (2 x 2 supersampling below 1x zoom).
    public var minDepositPixelsPerPoint = 2.0
    /// Zoom-out widening, pixels: axes become sqrt(axis^2 + (widen px)^2) with the depth lowered to keep the
    /// footprint's mean coverage.
    public var pixelWiden = 0.5

    public init() {}
    public static let standard = GraphiteModel()

    @inline(__always) static func smoothstep(_ e0: Double, _ e1: Double, _ x: Double) -> Double {
        let t = min(max((x - e0) / (e1 - e0), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// Tilt amount 0 (at or above `tiltOn`) to 1 (at or below `tiltFull`), continuous.
    public func tilt(altitude: Double) -> Double { Self.smoothstep(tiltOn, tiltFull, altitude * 180 / .pi) }

    /// Farthest any graphite of a centre-line point can lie from it for slot width `w` (pt): the most tilted stamp's
    /// shift along the azimuth plus its long semi-axis (`footprint`, `GraphiteStamper.walk`), before zoom-out widening.
    public func reach(width w: Double) -> Double {
        let b = 0.5 * w * uprightMinor * max(1, sideMinor)
        let a = b * max(1, elongMax)
        return tipShift * (a - b) + a
    }

    /// Semi-axes (a along the azimuth, b across) and tilt amount for an altitude (radians), slot width `w` (pt).
    public func footprint(altitude: Double, width w: Double) -> (a: Double, b: Double, s: Double) {
        let s = tilt(altitude: altitude)
        let b = 0.5 * w * uprightMinor * (1 + s * (sideMinor - 1))
        guard s > 0 else { return (b, b, 0) }
        let sa = sin(max(altitude, altitudeMin * .pi / 180))
        let eRaw = pow(1 / sa, elongPower)
        let eCap = 1 + (elongMax - 1) * tanh((eRaw - 1) / (elongMax - 1))
        let e = 1 + s * (eCap - 1)
        return (b * e, b, s)
    }
}

/// One graphite stamp, page points. Values are stored at the GPU's precision (`GraphiteStamp.quantised`), so the
/// CPU twin draws exactly what the GPU is given: centre as Float32, semi-axes in 1/1024 pt (UInt16, up to 64 pt),
/// angle in 2 pi / 65536, depth in 1/43690 (up to 1.5), amount in 1/16384 (up to 4), skew in 1/255.
public struct GraphiteStamp: Sendable, Equatable {
    public var x: Double
    public var y: Double
    /// Semi-axis along `angle` (a) and across (b).
    public var a: Double
    public var b: Double
    /// Direction of the a axis (the azimuth, tip toward barrel), radians in [0, 2 pi).
    public var angle: Double
    /// Depth L0 at the centre (the MAX channel).
    public var depth: Double
    /// Amount coefficient m (the ADD channel: m x 2 (1 - r^2) at radius r).
    public var amount: Double
    /// Tip skew: depth and amount x (1 - skew x u), u = -1 at the tip end ... 1 at the far end.
    public var skew: Double

    public init(x: Double, y: Double, a: Double, b: Double, angle: Double, depth: Double, amount: Double, skew: Double) {
        self.x = x; self.y = y; self.a = a; self.b = b; self.angle = angle
        self.depth = depth; self.amount = amount; self.skew = skew
    }

    public static let axisQuantum = 1024.0
    public static let angleQuantum = 65536.0 / (2 * Double.pi)
    public static let depthQuantum = 43690.0
    public static let amountQuantum = 16384.0
    public static let skewQuantum = 255.0

    /// The stamp rounded to the GPU's stamp format (24 bytes, InkGraphitePass).
    public static func quantised(x: Double, y: Double, a: Double, b: Double, angle: Double, depth: Double, amount: Double,
                                 skew: Double) -> GraphiteStamp {
        func q(_ v: Double, _ k: Double, _ hi: Double = 65535) -> Double { min(max((v * k).rounded(), 0), hi) / k }
        var ang = angle.truncatingRemainder(dividingBy: 2 * .pi)
        if ang < 0 { ang += 2 * .pi }
        var ai = (ang * angleQuantum).rounded()
        if ai >= 65536 { ai -= 65536 }
        return GraphiteStamp(x: Double(Float(x)), y: Double(Float(y)), a: max(q(a, axisQuantum), 1 / axisQuantum),
                             b: max(q(b, axisQuantum), 1 / axisQuantum), angle: ai / angleQuantum,
                             depth: q(depth, depthQuantum), amount: q(amount, amountQuantum), skew: q(skew, skewQuantum, 255))
    }

    /// Bounds of the ellipse, page points.
    public var bounds: CGRect {
        let c = cos(angle), s = sin(angle)
        let hx = ((a * c) * (a * c) + (b * s) * (b * s)).squareRoot()
        let hy = ((a * s) * (a * s) + (b * c) * (b * c)).squareRoot()
        return CGRect(x: x - hx, y: y - hy, width: 2 * hx, height: 2 * hy)
    }
}

/// Walks a graphite stroke's centre line and emits its stamps. `add` emits only stamps whose step
/// ends inside the known line (a prefix of the points gives a prefix of the stamps), `finish` emits the rest up to
/// the end, `preview(tail:)` the stamps a tail of unsettled points would add. Every input is read as the stroke container stores it (positions and time as Float32, force floored to
/// thousandths, altitude and azimuth on PencilKit's grids), so a reloaded stroke draws the same stamps.
public struct GraphiteStamper: Sendable {
    /// Slot width, page points: twice its radius on the ink file's 0.01 pt grid (InkGrid), the width a stroke read back
    /// from storage has (`EngineInk.decode`: twice the median radius), rounded to 1e-4 page units. So the live
    /// stroke (`GraphiteLive`, the style's width) and the stored one draw the same stamps.
    public let width: Double
    public let model: GraphiteModel
    public private(set) var stamps: [GraphiteStamp] = []

    struct Node { var x, y, t, force, altitude, ux, uy, arc, speed: Double }
    struct Walker {
        var nodes: [Node] = []
        var pos = 0.0
        var segment = 0
        var finger = false
        var done = false
    }
    private var w = Walker()

    public init(width: Double, pageWidth: Double = 612, model: GraphiteModel = .standard) {
        let unit = TunedPens.scale(pageWidth: pageWidth)
        let stored = 2 * InkGrid.snappedRadius(width / 2)
        self.width = max((stored / unit * 1e4).rounded() / 1e4, 0.5) * unit
        self.model = model
    }

    public mutating func add<C: Collection>(_ points: C) where C.Element == StrokePoint {
        for p in points {
            if w.nodes.isEmpty { w.finger = PencilGrain.isFinger(p) }
            Self.append(p, to: &w.nodes, model: model)
        }
        Self.walk(&w, finishing: false, width: width, model: model) { s, _ in stamps.append(s) }
    }

    public mutating func finish() {
        Self.walk(&w, finishing: true, width: width, model: model) { s, _ in stamps.append(s) }
    }

    public func preview<C: Collection>(tail: C) -> [GraphiteStamp] where C.Element == StrokePoint {
        var c = w
        for p in tail {
            if c.nodes.isEmpty { c.finger = PencilGrain.isFinger(p) }
            Self.append(p, to: &c.nodes, model: model)
        }
        var out: [GraphiteStamp] = []
        Self.walk(&c, finishing: true, width: width, model: model) { s, _ in out.append(s) }
        return out
    }

    public static func stamps(for points: [StrokePoint], width: Double, pageWidth: Double = 612,
                              model: GraphiteModel = .standard) -> [GraphiteStamp] {
        var s = GraphiteStamper(width: width, pageWidth: pageWidth, model: model)
        s.add(points)
        s.finish()
        return s.stamps
    }

    private static func append(_ p: StrokePoint, to nodes: inout [Node], model m: GraphiteModel) {
        let g = PencilGrain.self
        let x = g.stored(p.x), y = g.stored(p.y), t = g.stored(p.t)
        let az = g.storedAzimuth(p.azimuth)
        var n = Node(x: x, y: y, t: t, force: g.force(g.storedForce(p.force)), altitude: g.storedAltitude(p.altitude),
                     ux: cos(az), uy: sin(az), arc: 0, speed: 0)
        if let l = nodes.last {
            let d = hypot(x - l.x, y - l.y)
            guard d > 1e-9 else { return }
            n.arc = l.arc + d
            // Causal EMA of the speed (prefix-stable).
            let dt = max(t - l.t, 1e-4)
            let k = 1 - exp(-dt / m.speedTau)
            n.speed = l.speed + k * (d / dt - l.speed)
        }
        nodes.append(n)
    }

    /// Where along the centre line `stamps(for:)` lays each stamp: arc length (stroke points, as stored) from the
    /// first point to the stamp's walk position (before the tip shift), in order.
    static func stampArcs(for points: [StrokePoint], width: Double, pageWidth: Double = 612,
                                 model: GraphiteModel = .standard) -> [Double] {
        var s = GraphiteStamper(width: width, pageWidth: pageWidth, model: model)
        for p in points {
            if s.w.nodes.isEmpty { s.w.finger = PencilGrain.isFinger(p) }
            append(p, to: &s.w.nodes, model: model)
        }
        var out: [Double] = []
        walk(&s.w, finishing: true, width: s.width, model: model) { _, pos in out.append(pos) }
        return out
    }

    private static func walk(_ w: inout Walker, finishing: Bool, width: Double, model m: GraphiteModel,
                             emit: (GraphiteStamp, Double) -> Void) {
        guard !w.done, let first = w.nodes.first else { return }
        let total = w.nodes[w.nodes.count - 1].arc
        let aUp = pow(0.5 * width * m.uprightMinor, 2) * .pi
        while true {
            while w.segment < w.nodes.count - 2, w.nodes[w.segment + 1].arc < w.pos { w.segment += 1 }
            var px = first.x, py = first.y, f = first.force, alt = first.altitude, v = first.speed
            var ux = first.ux, uy = first.uy
            if w.nodes.count > 1 {
                let n0 = w.nodes[w.segment], n1 = w.nodes[w.segment + 1]
                let len = n1.arc - n0.arc
                let u = len < 1e-9 ? 0 : min(max((w.pos - n0.arc) / len, 0), 1)
                px = n0.x + (n1.x - n0.x) * u
                py = n0.y + (n1.y - n0.y) * u
                f = n0.force + (n1.force - n0.force) * u
                alt = n0.altitude + (n1.altitude - n0.altitude) * u
                v = n0.speed + (n1.speed - n0.speed) * u
                let vx = n0.ux + (n1.ux - n0.ux) * u, vy = n0.uy + (n1.uy - n0.uy) * u
                let l = (vx * vx + vy * vy).squareRoot()
                if l > 1e-9 { ux = vx / l; uy = vy / l } else { ux = n0.ux; uy = n0.uy }
            }
            if w.finger { f = m.fingerForce; alt = .pi / 2 }
            let (a, b, s) = m.footprint(altitude: alt, width: width)
            let spc = m.spacing + s * (m.spacingTilted - m.spacing)
            var ds = spc * 2 * b
            let last = w.pos + ds >= total
            // Live: a stamp whose step reaches past the known line waits (it may be the last one).
            if last && !finishing { return }
            if last { ds = max(total - w.pos, 0) + spc * 2 * b * 0.5 }
            let fn = min(max(f, 0) / max(sin(alt), m.forceFloorSin), 4.17)
            let area = Double.pi * a * b
            var L0 = min(m.depthGain * pow(fn / m.forceRef, m.depthForcePow) * pow(aUp / area, m.depthAreaPow), m.depthCap)
            L0 *= 1 - m.speedK * GraphiteModel.smoothstep(m.speedV0, m.speedV1, v)
            let amount = m.ink * pow(fn, m.amountForcePow) * ds / area * pow(area / aUp, m.amountAreaComp)
            let shift = m.tipShift * (a - b)
            emit(.quantised(x: px + ux * shift, y: py + uy * shift, a: a, b: b, angle: atan2(uy, ux), depth: L0,
                            amount: amount, skew: m.tipSkew * s), w.pos)
            if last { w.done = true; return }
            w.pos += ds
        }
    }
}

extension GraphiteStamper {
    /// The pieces the Standard eraser left of a pencil stroke (`StrokeErasing.removeSegments`), each made to start on
    /// a stamp of the stroke as it was, so what is left keeps its stamps where they were (otherwise
    /// the pencil's texture moves when erasing). A stroke's stamps are laid every step along its centre line
    /// from its first point (`walk`), so a piece that started at the cut laid all of them up to one step off (the
    /// paper itself is page-anchored and never moved). The tag has no room for an offset (as with dashes,
    /// `QuadDash.keepPlaces`): a piece's new first point is the stroke's centre line at its first stamp past the cut,
    /// interpolated between its stored points as the walk interpolates them, so the piece gets at most one step
    /// shorter at its start and never reaches into what was erased. A piece cut again later is anchored to its own
    /// stamps, which are the original's. The speed term still starts again at each piece (`GraphiteModel.speedK`: up
    /// to 10 % less depth over the first 0.1 s of a fast stroke). A step is 0.15 to 0.3 of the footprint's minor axis:
    /// about 0.1 pt on a thin upright stroke, up to 4.6 pt on the widest pencil laid flat (slot 8.6, altitude 28 degrees
    /// or lower). Pieces that already start where the stroke starts, that are shorter than a step, or whose first point
    /// is not one of the stroke's points are left as they are.
    public static func keepPlaces(of stroke: EngineStroke, _ pieces: [EngineStroke], pageWidth: Double = 612,
                                  model: GraphiteModel = .standard) -> [EngineStroke] {
        guard stroke.tool == .pencil, !pieces.isEmpty, stroke.points.count > 1 else { return pieces }
        let g = PencilGrain.self
        // The stroke's centre line as the walk sees it: stored positions, repeated points dropped (`entry`: each
        // stroke point's place on it).
        var line: [(p: StrokePoint, x: Double, y: Double, arc: Double)] = []
        var entry = [Int](repeating: 0, count: stroke.points.count)
        for (i, p) in stroke.points.enumerated() {
            let x = g.stored(p.x), y = g.stored(p.y)
            if let l = line.last {
                let d = hypot(x - l.x, y - l.y)
                if d > 1e-9 { line.append((p, x, y, l.arc + d)) }
            } else {
                line.append((p, x, y, 0))
            }
            entry[i] = line.count - 1
        }
        guard line.count > 1 else { return pieces }
        let arcs = stampArcs(for: stroke.points, width: stroke.width, pageWidth: pageWidth, model: model)
        var from = 0
        return pieces.map { piece in
            // Where the piece starts on the stroke: its first point is one of the stroke's own, found exactly
            // (matching by distance could take a stroke that retraces itself for an earlier pass). Pieces come
            // in order, so the search goes forward.
            guard let first = piece.points.first, let i = stroke.points[from...].firstIndex(of: first) else { return piece }
            from = i
            let at = entry[i]
            guard at < line.count - 1 else { return piece }
            let fx = line[at].x, fy = line[at].y
            let start = line[at].arc
            guard start > 1e-9, let k = arcs.firstIndex(where: { $0 >= start - 1e-9 }), arcs[k] - start > 1e-9 else { return piece }
            let target = arcs[k]
            // The piece's points past the target, measured along the piece from its start.
            var rest: [StrokePoint] = []
            var along = start, prev = (x: fx, y: fy)
            for p in piece.points.dropFirst() {
                let x = g.stored(p.x), y = g.stored(p.y)
                along += hypot(x - prev.x, y - prev.y)
                prev = (x, y)
                if along > target + 1e-9 { rest.append(p) }
            }
            guard !rest.isEmpty else { return piece }
            // The centre line at the target, between stored points as the walk interpolates.
            var j = at
            while j < line.count - 2, line[j + 1].arc < target { j += 1 }
            let a = line[j], b = line[j + 1]
            let u = min(max((target - a.arc) / (b.arc - a.arc), 0), 1)
            func lerp(_ v0: Double, _ v1: Double) -> Double { v0 + (v1 - v0) * u }
            let za = g.storedAzimuth(a.p.azimuth), zb = g.storedAzimuth(b.p.azimuth)
            let head = StrokePoint(x: lerp(a.x, b.x), y: lerp(a.y, b.y), t: lerp(g.stored(a.p.t), g.stored(b.p.t)),
                                   r: lerp(a.p.r, b.p.r), force: lerp(a.p.force, b.p.force),
                                   altitude: lerp(g.storedAltitude(a.p.altitude), g.storedAltitude(b.p.altitude)),
                                   azimuth: atan2(lerp(sin(za), sin(zb)), lerp(cos(za), cos(zb))))
            var out = piece
            out.points = [head] + rest
            return out
        }
    }
}

/// Consecutive graphite stamps in groups with bounds.
public struct GraphiteChunk: Sendable, Equatable {
    public var range: Range<Int>
    public var bounds: CGRect

    public static let size = 256

    public static func chunks(_ stamps: [GraphiteStamp], from start: Int = 0, size: Int = GraphiteChunk.size) -> [GraphiteChunk] {
        var out: [GraphiteChunk] = []
        var i = start
        while i < stamps.count {
            let j = min(stamps.count, i + size)
            var b = CGRect.null
            for s in stamps[i..<j] { b = b.union(s.bounds) }
            out.append(GraphiteChunk(range: i..<j, bounds: b))
            i = j
        }
        return out
    }
}

/// The resolve's quads: one per `group` consecutive stamps (8 to a `GraphiteChunk`, aligned to it),
/// so a stroke's resolve covers its stamps' neighbourhood instead of its whole bounding box. Quads may overlap: the
/// first resolve of a pixel clears its deposit and later ones skip it.
public enum GraphiteResolve {
    public static let group = 32

    /// Bounds of stamps `start...` in groups of `group` (page points, before the resolve's pixel margin). When the
    /// groups' quads would cover more than the stroke's bounding box (dense back-and-forth shading, where they overlap
    /// many times), one quad over the box instead (`collapse`).
    public static func rects(_ stamps: [GraphiteStamp], from start: Int = 0, group: Int = GraphiteResolve.group,
                             collapse: Bool = true) -> [CGRect] {
        var out: [CGRect] = []
        out.reserveCapacity((stamps.count - start + group - 1) / max(group, 1))
        var i = start
        var box = CGRect.null
        while i < stamps.count {
            let j = min(stamps.count, i + group)
            var b = CGRect.null
            for s in stamps[i..<j] { b = b.union(s.bounds) }
            out.append(b)
            box = box.union(b)
            i = j
        }
        return collapse && out.count > 1 && area(out) >= area([box]) ? [box] : out
    }

    /// Area of quads with a 1 pt pad (the resolve's margin at 2 px/pt), page points squared.
    public static func area(_ rects: [CGRect]) -> Double {
        rects.reduce(0) { $0 + (Double($1.width) + 2) * (Double($1.height) + 2) }
    }

    /// Whether `rects` for `count` stamps are one per group (so chunk c has quads 8c ..< 8c + 8), not one box.
    public static func perGroup(_ rects: Range<Int>, stamps count: Int) -> Bool { rects.count == (count + group - 1) / group }

    /// Pixels the resolve quads cover at `scale` px/pt with `margin` px around each (overlaps counted twice, as the
    /// GPU shades them).
    public static func fragments(_ rects: [CGRect], scale: Double, margin: Double = 2) -> Int {
        rects.reduce(0) { n, r in
            n + Int(((Double(r.width) * scale + 2 * margin).rounded(.up)) * ((Double(r.height) * scale + 2 * margin).rounded(.up)))
        }
    }
}

/// One finished graphite stroke: its stamps (moved by the stroke's transform), chunks and bounds.
public struct GraphiteEntry: Sendable, Equatable {
    public var stamps: [GraphiteStamp]
    public var chunks: [GraphiteChunk]
    public var bounds: CGRect
    public var color: InkColor

    public init(stamps: [GraphiteStamp], color: InkColor) {
        self.stamps = stamps
        self.color = color
        chunks = GraphiteChunk.chunks(stamps)
        bounds = chunks.reduce(CGRect.null) { $0.union($1.bounds) }
    }

    public init(stroke: EngineStroke, pageWidth: Double = 612, model: GraphiteModel = .standard) {
        let local = GraphiteStamper.stamps(for: stroke.points, width: stroke.width, pageWidth: pageWidth, model: model)
        self.init(stamps: Self.transformed(local, stroke.transform), color: stroke.color)
    }

    /// Stamps moved by `t`: centres through it, axes by its area scale, the angle turned by its rotation. The
    /// paper does not move (grain is page-anchored).
    public static func transformed(_ stamps: [GraphiteStamp], _ t: CGAffineTransform) -> [GraphiteStamp] {
        guard t != .identity else { return stamps }
        let k = abs(Double(t.a * t.d - t.b * t.c)).squareRoot()
        return stamps.map { s in
            let p = CGPoint(x: s.x, y: s.y).applying(t)
            let d = CGPoint(x: cos(s.angle), y: sin(s.angle)).applying(CGAffineTransform(a: t.a, b: t.b, c: t.c, d: t.d, tx: 0, ty: 0))
            return .quantised(x: Double(p.x), y: Double(p.y), a: s.a * k, b: s.b * k, angle: atan2(Double(d.y), Double(d.x)),
                              depth: s.depth, amount: s.amount, skew: s.skew)
        }
    }

    public func ranges(meeting region: CGRect) -> [Range<Int>] {
        var out: [Range<Int>] = []
        for c in chunks where c.bounds.intersects(region) {
            if let last = out.last, last.upperBound == c.range.lowerBound {
                out[out.count - 1] = last.lowerBound..<c.range.upperBound
            } else {
                out.append(c.range)
            }
        }
        return out
    }
}

/// The live graphite stroke: settled points are stamped once, the settle window and the
/// prediction are `preview`, recomputed each frame.
///
/// Late force: UIKit sends a sample's final force 24 to 39 ms after it (p10 to p90, see StrokeBuilder),
/// often after the builder's settle window (6 samples, 25 ms) has let the point go. Graphite depth follows
/// force^0.6 over max(sin altitude, 0.5), so a stamp laid from the estimated force differs from the stored stroke by
/// up to 60/255 on tilted strokes. So a point is stamped only once it is `lateForceWait` older than the newest one
/// (65 ms, past the builder's own 60 ms wait for late values); younger body points stay in the preview with
/// whatever force they have now. Prefix stability holds (settled stamps never change); a force that arrives later
/// still is a lift mismatch (`finish` reports it).
public struct GraphiteLive: Sendable {
    public let width: Double
    public let pageWidth: Double
    public let model: GraphiteModel
    public private(set) var stamper: GraphiteStamper?
    public private(set) var fed = 0
    public private(set) var preview: [GraphiteStamp] = []
    public private(set) var chunks: [GraphiteChunk] = []
    /// Body points past `fed` that the builder has settled but whose force may still change (newest first out).
    public private(set) var held: [StrokePoint] = []
    /// Seconds a point waits for its final force before it is stamped.
    public static let lateForceWait = 0.065
    public let holdBack: Double

    public init(width: Double, pageWidth: Double = 612, model: GraphiteModel = .standard,
                holdBack: Double = GraphiteLive.lateForceWait) {
        self.width = width
        self.pageWidth = pageWidth
        self.model = model
        self.holdBack = holdBack
    }

    public var stamps: [GraphiteStamp] { stamper?.stamps ?? [] }

    /// `body`: the builder's points (`settleCount` newest still moving); `tail`: the moving points as drawn now and
    /// the prediction. Returns the stamp count before this update.
    @discardableResult
    public mutating func update<C: Collection>(body: [StrokePoint], settleCount: Int, tail: C) -> Int
    where C.Element == StrokePoint {
        let window = max(0, body.count - settleCount)
        var settled = window
        if holdBack > 0, let newest = body.last?.t {
            let limit = PencilGrain.stored(newest) - holdBack
            while settled > fed, PencilGrain.stored(body[settled - 1].t) > limit { settled -= 1 }
        }
        settled = max(settled, fed)
        if stamper == nil, body.first ?? tail.first != nil {
            stamper = GraphiteStamper(width: width, pageWidth: pageWidth, model: model)
        }
        let before = stamps.count
        if settled > fed {
            stamper?.add(body[fed..<settled])
            fed = settled
        }
        held.removeAll(keepingCapacity: true)
        if window > fed { held.append(contentsOf: body[fed..<window]) }
        preview = stamper?.preview(tail: held + Array(tail)) ?? []
        rechunk(from: before)
        return before
    }

    public mutating func setPreview<C: Collection>(tail: C) where C.Element == StrokePoint {
        preview = stamper?.preview(tail: held + Array(tail)) ?? []
    }

    public var frameStamps: [GraphiteStamp] { stamps + preview }

    public func finish(_ stroke: EngineStroke) -> (entry: GraphiteEntry, liftMatches: Bool) {
        let entry = GraphiteEntry(stroke: stroke, pageWidth: pageWidth, model: model)
        let drawn = GraphiteEntry.transformed(frameStamps, stroke.transform)
        return (entry, entry.stamps == drawn)
    }

    private mutating func rechunk(from start: Int) {
        guard stamps.count > start || chunks.isEmpty else { return }
        var keep = chunks
        if let last = keep.last, last.range.count < GraphiteChunk.size { keep.removeLast() }
        let from = keep.last?.range.upperBound ?? 0
        chunks = keep + GraphiteChunk.chunks(stamps, from: from)
    }
}
