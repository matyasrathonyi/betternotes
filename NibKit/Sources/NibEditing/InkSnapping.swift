import CoreGraphics
import Foundation
import NibFormat
import NibShapes

/// "Draw and Hold" and the highlighter's "Draw in Straight Line", as pure decisions.
///
/// The editor feeds `StrokeTracker` with touch locations (page points) and times while an inking stroke is
/// drawn (a passive touch observer on the canvas), and asks it for the finished stroke when PencilKit reports the drawing changed. `InkSnapping.plan`
/// then says whether the new stroke stays as drawn or is replaced by clean points. The editor applies the
/// replacement before it records the change, so the stroke and its replacement are one undo step: undo
/// goes back to the page before the stroke, redo brings the clean shape.
public enum InkSnapping {
    /// What to do with a stroke that just ended.
    public enum Plan: Sendable, Equatable {
        /// Leave the stroke as drawn.
        case keep
        /// Replace the stroke with one along `points` (page space). `kind` is what was recognised.
        case replace(kind: ShapeKind, points: [CGPoint])
    }

    /// Spacing of the replacement outline's points, in page points.
    public static let outlineSpacing = 3.0
    /// A highlighter stroke shorter than this stays as drawn (a dot or a tap).
    public static let minimumStraightLength = 2.0

    /// - Parameters:
    ///   - samples: touch samples of the stroke in page space, times in seconds.
    ///   - liftTime: when the pen left the page, same clock as the samples. The hold keeps growing while
    ///     no samples arrive (a mouse or a very still Pencil), so it is measured to this time.
    ///   - strokeStart, strokeEnd: first and last point of the stroke PencilKit made, in page space. Used for
    ///     the straight highlighter line, so it starts and ends where the ink does.
    ///   - strokePoints: the points of the stroke PencilKit made (page space, times from the stroke's start),
    ///     used for the shape when given. Touch samples can miss the start of a stroke (the gesture begins
    ///     after the first movement, and mouse events are coalesced), the stroke itself cannot.
    public static func plan(tool: ToolState.Tool, samples: [ShapeSample], liftTime: Double,
                            strokeStart: CGPoint?, strokeEnd: CGPoint?, strokePoints: [ShapeSample]? = nil,
                            drawAndHold: Bool, highlighterStraightLine: Bool,
                            holdDuration: Double = HoldDetector.defaultDuration,
                            holdRadius: Double = HoldDetector.defaultRadius,
                            options: ShapeOptions = ShapeOptions()) -> Plan {
        switch tool {
        case .lasso, .eraser, .tape:
            return .keep
        case .drawShape:
            // Draw Shape plans through `snapShape` (it needs anchors and the fitted shape).
            return .keep
        case .highlighter where highlighterStraightLine:
            guard let a = strokeStart ?? samples.first?.point, let b = strokeEnd ?? samples.last?.point else {
                return .keep
            }
            return straightLine(from: a, to: b, axisSnapDegrees: options.axisSnapDegrees)
        case .pen, .pencil, .highlighter:
            guard drawAndHold, samples.count >= 3,
                  HoldDetector.isHolding(samples, duration: holdDuration, radius: holdRadius,
                                         now: max(liftTime, samples[samples.count - 1].t)) else { return .keep }
            var o = options
            o.holdRadius = holdRadius
            let geometry = strokePoints.flatMap { $0.count >= 3 ? $0 : nil } ?? samples
            let result = ShapeRecognizer.recognize(geometry, options: o)
            guard let shape = result.shape else { return .keep }
            return .replace(kind: result.kind, points: shape.outline(spacing: outlineSpacing).points)
        }
    }

    /// The highlighter's straight line from `a` to `b`, turned to horizontal or vertical when it is within
    /// `axisSnapDegrees` of either (about its middle, keeping its length), as recognised lines are.
    public static func straightLine(from a: CGPoint, to b: CGPoint, axisSnapDegrees: Double = 4) -> Plan {
        let dx = b.x - a.x, dy = b.y - a.y
        let length = (dx * dx + dy * dy).squareRoot()
        guard length >= minimumStraightLength else { return .keep }
        var start = a, end = b
        let angle = atan2(dy, dx)
        let quarter = Double.pi / 2
        let nearest = (angle / quarter).rounded() * quarter
        if abs(angle - nearest) <= axisSnapDegrees * .pi / 180 {
            let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            let ux = cos(nearest) * length / 2, uy = sin(nearest) * length / 2
            start = CGPoint(x: mid.x - ux, y: mid.y - uy)
            end = CGPoint(x: mid.x + ux, y: mid.y + uy)
            // cos and sin of multiples of pi/2 leave 1e-17 crumbs; keep axis lines exact.
            if abs(start.x - end.x) < 1e-9 { end.x = start.x }
            if abs(start.y - end.y) < 1e-9 { end.y = start.y }
        }
        let points = FittedShape.line(start: start, end: end).outline(spacing: outlineSpacing).points
        return .replace(kind: .line, points: points)
    }
}

// MARK: Draw Shape and Snap to Other Shapes

extension InkSnapping {
    /// A stroke recognised as a clean shape.
    public struct ShapeSnap: Sendable, Equatable {
        public var fitted: FittedShape
        /// Points of the replacement stroke (page space).
        public var points: [CGPoint]
        public var closed: Bool
        /// Corners and line ends other shapes on the page can snap to.
        public var anchors: [CGPoint]
        /// A one-stroke arrow (`fitted` is its shaft, `points` shaft and head).
        public var arrow: FittedArrow?
        public var kind: ShapeKind { fitted.kind }
        /// What the snap reports: the shape kind, or `arrow`.
        public var name: String { arrow != nil ? "arrow" : kind.rawValue }
    }

    /// Default distance in page points within which a corner joins one of another shape.
    public static let anchorRadius = 10.0

    /// The clean shape a pen stroke becomes, or nil to keep it as drawn.
    /// - Parameters:
    ///   - requireHold: Draw and Hold (and Draw Shape with `Require Hold to Snap`): only a stroke that
    ///     ends with the pen held still snaps. Draw Shape without it snaps every stroke it recognises.
    ///   - anchors: corners and line ends of shapes drawn before on the page (`Snap to Other Shapes`);
    ///     empty to leave the shape where it was drawn.
    public static func snapShape(samples: [ShapeSample], liftTime: Double, strokePoints: [ShapeSample]?,
                                 requireHold: Bool, anchors: [CGPoint] = [], anchorRadius: Double = anchorRadius,
                                 holdDuration: Double = HoldDetector.defaultDuration,
                                 holdRadius: Double = HoldDetector.defaultRadius,
                                 options: ShapeOptions = ShapeOptions()) -> ShapeSnap? {
        guard samples.count >= 3 || (strokePoints?.count ?? 0) >= 3 else { return nil }
        if requireHold {
            guard samples.count >= 3,
                  HoldDetector.isHolding(samples, duration: holdDuration, radius: holdRadius,
                                         now: max(liftTime, samples[samples.count - 1].t)) else { return nil }
        }
        var o = options
        o.holdRadius = holdRadius
        let geometry = strokePoints.flatMap { $0.count >= 3 ? $0 : nil } ?? samples
        let result = ShapeRecognizer.recognize(geometry, options: o)
        guard var fitted = result.shape else {
            // An arrow drawn in one stroke (shaft, then the head round its tip).
            guard result.kind == .openPolyline || result.kind == .none,
                  var arrow = ArrowRecognizer.recognize(geometry, options: o) else { return nil }
            if !anchors.isEmpty, case let .line(a, _) = snapped(.line(start: arrow.start, end: arrow.tip), to: anchors,
                                                                  radius: anchorRadius) {
                arrow.start = a
            }
            return ShapeSnap(fitted: .line(start: arrow.start, end: arrow.tip), points: arrow.outline(spacing: outlineSpacing),
                             closed: false, anchors: [arrow.start, arrow.tip], arrow: arrow)
        }
        if !anchors.isEmpty { fitted = snapped(fitted, to: anchors, radius: anchorRadius) }
        let outline = fitted.outline(spacing: outlineSpacing)
        return ShapeSnap(fitted: fitted, points: outline.points, closed: outline.closed, anchors: Self.anchors(of: fitted),
                         arrow: nil)
    }

    /// Corners of rectangles and triangles and the ends of lines; circles and ellipses have none.
    public static func anchors(of shape: FittedShape) -> [CGPoint] {
        switch shape {
        case let .line(a, b): [a, b]
        case let .rectangle(corners), let .triangle(corners): corners
        case .circle, .ellipse: []
        }
    }

    /// `shape` with its corners joined to `anchors` within `radius`: a line's ends and a triangle's
    /// corners each move to the nearest anchor; a rectangle moves as a whole by its closest corner's
    /// offset, so it stays a rectangle; circles and ellipses stay.
    public static func snapped(_ shape: FittedShape, to anchors: [CGPoint], radius: Double) -> FittedShape {
        func nearest(_ p: CGPoint) -> CGPoint? {
            var best: (CGPoint, Double)?
            for a in anchors {
                let d = hypot(a.x - p.x, a.y - p.y)
                if d <= radius, d < (best?.1 ?? .infinity) { best = (a, d) }
            }
            return best?.0
        }
        switch shape {
        case let .line(a, b):
            let na = nearest(a) ?? a, nb = nearest(b) ?? b
            return na == nb ? shape : .line(start: na, end: nb)
        case let .triangle(corners):
            let moved = corners.map { nearest($0) ?? $0 }
            return Set(moved.map { "\($0.x),\($0.y)" }).count == 3 ? .triangle(corners: moved) : shape
        case let .rectangle(corners):
            var best: (CGVector, Double)?
            for c in corners {
                if let n = nearest(c) {
                    let d = hypot(n.x - c.x, n.y - c.y)
                    if d < (best?.1 ?? .infinity) { best = (CGVector(dx: n.x - c.x, dy: n.y - c.y), d) }
                }
            }
            guard let v = best?.0 else { return shape }
            return .rectangle(corners: corners.map { CGPoint(x: $0.x + v.dx, y: $0.y + v.dy) })
        case .circle, .ellipse:
            return shape
        }
    }
}

/// Follows one touch on one canvas and hands over its samples when PencilKit has added exactly one stroke
/// for it. Events can come in either order: the touch's end and the canvas's drawing-changed callback are
/// separate channels.
public struct StrokeTracker: Sendable, Equatable {
    public struct Finished: Sendable, Equatable {
        public var samples: [ShapeSample]
        /// When the pen left the page (gesture end), or the time of the drawing change when that came first.
        public var liftTime: Double

        public init(samples: [ShapeSample], liftTime: Double) {
            self.samples = samples
            self.liftTime = liftTime
        }
    }

    private var active = false
    private var strokeCountAtStart = 0
    public private(set) var samples: [ShapeSample] = []
    private var endTime: Double?

    public init() {}

    public var isTracking: Bool { active }

    /// For debug output: active, stroke count at the start, samples, ended.
    public var summary: String {
        "\(active ? "on" : "off"),c\(strokeCountAtStart),n\(samples.count),\(endTime == nil ? "open" : "ended")"
    }

    /// The drawing gesture began; `strokeCount` is the page's stroke count before it.
    public mutating func began(strokeCount: Int, at sample: ShapeSample) {
        active = true
        strokeCountAtStart = strokeCount
        samples = [sample]
        endTime = nil
    }

    public mutating func moved(to sample: ShapeSample) {
        guard active, endTime == nil else { return }
        if let last = samples.last, sample.t < last.t { return }
        samples.append(sample)
    }

    /// The gesture ended normally (the pen lifted at `sample`).
    public mutating func ended(at sample: ShapeSample) {
        guard active, endTime == nil else { return }
        moved(to: sample)
        endTime = sample.t
    }

    /// The gesture was cancelled or failed: nothing to snap.
    public mutating func cancel() {
        self = StrokeTracker()
    }

    /// PencilKit reported a drawing change. Returns the stroke's samples when this change is the one
    /// stroke the tracked gesture made; anything else (an erase, a programmatic change, a second change)
    /// returns nil. Tracking stops either way.
    public mutating func drawingChanged(strokeCount: Int, now: Double) -> Finished? {
        guard active else { return nil }
        defer { self = StrokeTracker() }
        guard strokeCount == strokeCountAtStart + 1, !samples.isEmpty else { return nil }
        return Finished(samples: samples, liftTime: endTime ?? max(now, samples[samples.count - 1].t))
    }
}

// MARK: Dashed and dotted shapes

extension InkSnapping {
    /// The patterns on a 1 pt stroke: 4 pt dashes
    /// with 3 pt gaps; 1 pt dots 1 pt apart. Both scale with the stroke width.
    public static func dashPattern(_ dash: ShapeDash, width: Double) -> (on: Double, off: Double)? {
        let w = max(width, 0.5)
        switch dash {
        // Dash-dot is a pen style; a shape never offers it and draws it dashed.
        case .dashed, .dashDotted: return (4 * w, 3 * w)
        // A dot is a stroke this short; its round caps make it as wide as it is thick.
        case .dotted: return (0.05, 2 * w - 0.05)
        default: return nil
        }
    }

    /// The pieces of the outline through `points` (closed back to its first point when `closed`) that
    /// a dashed or dotted stroke of `width` draws, each as its own short polyline; nil for solid. A
    /// dash that runs round a corner keeps the corner. Closed outlines end on a whole gap, so the
    /// pattern meets itself evenly where it started.
    public static func dashes(_ points: [CGPoint], closed: Bool, dash: ShapeDash, width: Double) -> [[CGPoint]]? {
        guard let (on, off) = dashPattern(dash, width: width), points.count >= 2 else { return nil }
        var path = points
        if closed, let first = path.first, path.last != first { path.append(first) }
        var length = 0.0
        for i in 1..<path.count { length += hypot(path[i].x - path[i - 1].x, path[i].y - path[i - 1].y) }
        guard length > 0 else { return nil }
        var cumulative = [0.0]
        for i in 1..<path.count { cumulative.append(cumulative[i - 1] + hypot(path[i].x - path[i - 1].x, path[i].y - path[i - 1].y)) }
        // A closed outline stretches the period a little so a whole number of periods fits.
        var period = on + off
        let count = max(1, Int((length / period).rounded()))
        if closed { period = length / Double(count) }
        let dashLength = closed ? on * period / (on + off) : on
        func point(at d: Double) -> CGPoint {
            var i = 1
            while i < path.count - 1, cumulative[i] < d { i += 1 }
            let seg = cumulative[i] - cumulative[i - 1]
            let t = seg > 0 ? min(max((d - cumulative[i - 1]) / seg, 0), 1) : 0
            return CGPoint(x: path[i - 1].x + (path[i].x - path[i - 1].x) * t, y: path[i - 1].y + (path[i].y - path[i - 1].y) * t)
        }
        var out: [[CGPoint]] = []
        var k = 0
        while Double(k) * period < length {
            let s0 = Double(k) * period, s1 = min(s0 + dashLength, length)
            k += 1
            guard s1 > s0 else { continue }
            var piece = [point(at: s0)]
            for i in path.indices where cumulative[i] > s0 && cumulative[i] < s1 { piece.append(path[i]) }
            piece.append(point(at: s1))
            out.append(piece)
        }
        // A dot needs two points for PencilKit.
        return out.map { piece in
            guard piece.count == 1, let p = piece.first else { return piece }
            return [p, CGPoint(x: p.x + 0.05, y: p.y)]
        }
    }
}
