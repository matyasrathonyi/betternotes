import Foundation
import CoreGraphics

/// The integer grid Nib's ink file stores every stroke value on (the
/// `.nibink` file). Values are quantised once: live strokes are snapped when the builder makes their points, before
/// the fit, and the file stores the same integers, so the stroke drawn while writing, after a reload
/// and on another device is fitted from identical Doubles.
///
/// Each channel has an integer form (`*Units`) and its value (`*Value`); `snapped` is the value of the integer form.
/// A value is the correctly rounded quotient of its integer (`Double(q) / 100` and the like), so snapping a snapped
/// value changes nothing, and so does encoding a decoded value again.
///
/// - position and radius: 0.01 pt;
/// - time: 0.1 ms;
/// - force: PencilKit's thousandths (`PencilGrain.storedForce`, floored);
/// - altitude: PencilKit's (pi / 2) / 65535 steps (`PencilGrain.storedAltitude`);
/// - azimuth: PencilKit's 2 pi / 65535 steps from -pi (`PencilGrain.storedAzimuth`), wrapped into -pi...pi;
/// - nib ratio: 1 / 65535.
public enum InkGrid {
    /// Position and radius units per page point (0.01 pt).
    public static let unitsPerPoint: Double = 100
    /// Time units per second (0.1 ms).
    public static let ticksPerSecond: Double = 10_000
    /// Force units per force step (PencilKit's thousandths).
    public static let forceUnits: Double = 1000
    public static let altitudeStep = PencilGrain.altitudeStep
    public static let azimuthStep = PencilGrain.azimuthStep
    /// Nib ratio units (u16).
    public static let nibRatioUnits: Double = 65535

    /// Largest magnitude a position, radius or time integer may have (2^40): far outside any page, and small
    /// enough that `Double(q) / 100` is exact to the grid. Non-finite input reads as 0.
    public static let limit: Int64 = 1 << 40

    @usableFromInline static func clamp(_ v: Double) -> Int64 {
        guard v.isFinite else { return 0 }
        let r = v.rounded()
        if r >= Double(limit) { return limit }
        if r <= -Double(limit) { return -limit }
        return Int64(r)
    }

    // MARK: Position and radius (0.01 pt)

    @inlinable public static func positionUnits(_ v: Double) -> Int64 { clamp(v * unitsPerPoint) }
    @inlinable public static func positionValue(_ q: Int64) -> Double { Double(q) / unitsPerPoint }
    @inlinable public static func snappedPosition(_ v: Double) -> Double { positionValue(positionUnits(v)) }

    /// A radius is never below 0.
    @inlinable public static func radiusUnits(_ r: Double) -> Int64 { max(positionUnits(r), 0) }
    @inlinable public static func snappedRadius(_ r: Double) -> Double { positionValue(radiusUnits(r)) }

    // MARK: Time (0.1 ms)

    @inlinable public static func timeUnits(_ t: Double) -> Int64 { clamp(t * ticksPerSecond) }
    @inlinable public static func timeValue(_ q: Int64) -> Double { Double(q) / ticksPerSecond }
    @inlinable public static func snappedTime(_ t: Double) -> Double { timeValue(timeUnits(t)) }

    // MARK: Pose (PencilKit's steps)

    /// Force in thousandths, floored as PencilKit keeps it; 0 for no force.
    @inlinable public static func forceUnits(_ f: Double) -> Int64 {
        guard f.isFinite, f > 0 else { return 0 }
        return clamp(PencilGrain.storedForce(min(f, 1_000_000)) * forceUnits)
    }
    @inlinable public static func forceValue(_ q: Int64) -> Double { Double(max(q, 0)) / forceUnits }
    @inlinable public static func snappedForce(_ f: Double) -> Double { forceValue(forceUnits(f)) }

    /// Altitude step index, 0...65535.
    @inlinable public static func altitudeUnits(_ a: Double) -> Int64 {
        Int64((PencilGrain.storedAltitude(a) / altitudeStep).rounded())
    }
    @inlinable public static func altitudeValue(_ q: Int64) -> Double { Double(min(max(q, 0), 65535)) * altitudeStep }
    @inlinable public static func snappedAltitude(_ a: Double) -> Double { altitudeValue(altitudeUnits(a)) }

    /// Azimuth step index from -pi, 0...65534.
    @inlinable public static func azimuthUnits(_ z: Double) -> Int64 {
        Int64(((PencilGrain.storedAzimuth(z) + .pi) / azimuthStep).rounded()) % 65535
    }
    @inlinable public static func azimuthValue(_ q: Int64) -> Double {
        var j = q % 65535
        if j < 0 { j += 65535 }
        return -.pi + Double(j) * azimuthStep
    }
    @inlinable public static func snappedAzimuth(_ z: Double) -> Double { azimuthValue(azimuthUnits(z)) }

    // MARK: Nib ratio (1 / 65535)

    /// The nib ratio's integer, 1...65535 (a ratio is in 0.01...1, `EngineStroke.nibRatio`).
    @inlinable public static func nibRatioUnits(_ r: Double) -> UInt16 {
        guard r.isFinite else { return 65535 }
        return UInt16(min(max((r * nibRatioUnits).rounded(), 1), 65535))
    }
    @inlinable public static func nibRatioValue(_ q: UInt16) -> Double { Double(max(q, 1)) / nibRatioUnits }
    @inlinable public static func snappedNibRatio(_ r: Double) -> Double { nibRatioValue(nibRatioUnits(r)) }

    // MARK: Which tools keep pose

    /// What a tool's stroke keeps of the pen's pose: the pencil keeps force, altitude and azimuth (its grain reads
    /// them); the fountain pen keeps only azimuth, which holds its nib angle; the ball pen, brush and highlighter
    /// keep none (their radius is baked into each point by `StrokeBuilder`).
    public struct Pose: Sendable, Equatable {
        public var force: Bool
        public var altitude: Bool
        public var azimuth: Bool
        public static let none = Pose(force: false, altitude: false, azimuth: false)
        public static let all = Pose(force: true, altitude: true, azimuth: true)
    }

    public static func pose(for tool: EngineTool) -> Pose {
        switch tool {
        case .pencil: return .all
        case .fountainPen: return Pose(force: false, altitude: false, azimuth: true)
        case .ballPen, .brushPen, .highlighter: return .none
        }
    }

    /// What a stroke of `tool` with nib ratio `nibRatio` keeps: `pose(for:)`, and the azimuth of any stroke with a
    /// flat nib (`nibRatio` < 1), whose nib angle it holds (`QuadFitter` reads it as each piece's `nibAngle`): a brush
    /// stroke with Tip Flatness above 0 (`StrokeBuilder`'s `FlatNib`) or converted from PencilKit's elliptical
    /// brush ink (`PencilKitConversion`). Without it such a brush stroke would lose its nib angle.
    public static func pose(for tool: EngineTool, nibRatio: Double) -> Pose {
        var keep = pose(for: tool)
        if nibRatio < 1 { keep.azimuth = true }
        return keep
    }

    /// The pose a stroke reads for a channel its tool does not keep.
    public static let defaultForce: Double = 0
    public static let defaultAltitude: Double = .pi / 2
    public static let defaultAzimuth: Double = 0

    // MARK: Points

    /// `p` on the grid, with the pose channels `tool` does not keep set to their defaults: what the file stores and
    /// reads back for it.
    @inlinable public static func snapped(_ p: StrokePoint, tool: EngineTool) -> StrokePoint {
        snapped(p, keep: pose(for: tool))
    }

    /// `p` on the grid for a stroke of `tool` with nib ratio `nibRatio` (`pose(for:nibRatio:)`): use this one for
    /// a stroke that may have a flat nib.
    @inlinable public static func snapped(_ p: StrokePoint, tool: EngineTool, nibRatio: Double) -> StrokePoint {
        snapped(p, keep: pose(for: tool, nibRatio: nibRatio))
    }

    @inlinable public static func snapped(_ p: StrokePoint, keep: Pose) -> StrokePoint {
        StrokePoint(x: snappedPosition(p.x), y: snappedPosition(p.y), t: snappedTime(p.t), r: snappedRadius(p.r),
                    force: keep.force ? snappedForce(p.force) : defaultForce,
                    altitude: keep.altitude ? snappedAltitude(p.altitude) : defaultAltitude,
                    azimuth: keep.azimuth ? snappedAzimuth(p.azimuth) : defaultAzimuth)
    }

    public static func snapped(_ points: [StrokePoint], tool: EngineTool) -> [StrokePoint] {
        let keep = pose(for: tool)
        return points.map { snapped($0, keep: keep) }
    }

    public static func snapped(_ points: [StrokePoint], tool: EngineTool, nibRatio: Double) -> [StrokePoint] {
        let keep = pose(for: tool, nibRatio: nibRatio)
        return points.map { snapped($0, keep: keep) }
    }

    // MARK: Strokes

    /// Whether every point of `points` is on the grid for `keep` already (snapping would change nothing).
    static func isSnapped(_ points: [StrokePoint], keep: Pose) -> Bool {
        points.allSatisfy { snapped($0, keep: keep) == $0 }
    }

    /// `s` as the file stores it and reads it back, in its own space: its points on the grid
    /// (`snapped(_:tool:nibRatio:)`), its nib ratio on its u16 steps and its mask on the 0.01 pt grid. Tool, colour,
    /// width, transform, dash and shape flag stay. A stroke already on the grid comes back equal (its points keep
    /// their storage). Every stroke maker whose output is drawn without being read back from storage (the builder,
    /// the erasers, the ruler) gives strokes on the grid, so the stroke drawn now and the one read back later are
    /// fitted from identical Doubles.
    public static func snapped(_ s: EngineStroke) -> EngineStroke {
        var out = s
        let ratio = s.nibRatio < 1 ? snappedNibRatio(s.nibRatio) : 1
        if ratio != s.nibRatio { out.nibRatio = ratio }
        let keep = pose(for: s.tool, nibRatio: ratio)
        if !isSnapped(s.points, keep: keep) { out.points = s.points.map { snapped($0, keep: keep) } }
        if let m = s.mask {
            let g = snapped(m.path)
            if g != m.path { out.mask = InkMaskPath(g) }
        }
        return out
    }

    /// `p` on the 0.01 pt grid (mask coordinates).
    @inlinable public static func snapped(_ p: CGPoint) -> CGPoint {
        CGPoint(x: snappedPosition(Double(p.x)), y: snappedPosition(Double(p.y)))
    }

    /// `path` with every coordinate on the 0.01 pt grid (a mask as the file stores it).
    public static func snapped(_ path: CGPath) -> CGPath {
        let out = CGMutablePath()
        path.applyWithBlock { e in
            let el = e.pointee
            switch el.type {
            case .moveToPoint: out.move(to: snapped(el.points[0]))
            case .addLineToPoint: out.addLine(to: snapped(el.points[0]))
            case .addQuadCurveToPoint: out.addQuadCurve(to: snapped(el.points[1]), control: snapped(el.points[0]))
            case .addCurveToPoint:
                out.addCurve(to: snapped(el.points[2]), control1: snapped(el.points[0]), control2: snapped(el.points[1]))
            case .closeSubpath: out.closeSubpath()
            @unknown default: break
            }
        }
        return out
    }
}
