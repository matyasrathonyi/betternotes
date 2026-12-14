import Foundation
import CoreGraphics
import Synchronization

/// One raw stylus sample in page points (origin top-left, y down) as UIKit delivered it.
/// `t` is the touch timestamp in seconds (system uptime clock); force is UIKit's (1 is an average touch,
/// 0 when the device has no force); altitude and azimuth in radians (pi / 2 and 0 for a finger or mouse).
public struct InkSample: Codable, Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var t: Double
    public var force: Double
    public var altitude: Double
    public var azimuth: Double
    /// The Apple Pencil Pro's barrel roll (UITouch.rollAngle, radians); nil without roll (other pencils,
    /// fingers, mice, older recordings). It turns the fountain pen's flat nib.
    public var roll: Double?

    public init(x: Double, y: Double, t: Double, force: Double = 0, altitude: Double = .pi / 2, azimuth: Double = 0,
                roll: Double? = nil) {
        self.x = x; self.y = y; self.t = t
        self.force = force; self.altitude = altitude; self.azimuth = azimuth; self.roll = roll
    }

    public var point: CGPoint { CGPoint(x: x, y: y) }
}

/// A point of a shaped stroke: the centre line after filtering and stabilisation, with the radius the
/// stroke has there. These are the points a Nib stroke stores (FORMAT.md section 14).
public struct StrokePoint: Sendable, Equatable {
    public var x: Double
    public var y: Double
    /// Seconds since the stroke began.
    public var t: Double
    /// Half the stroke width at this point, page points.
    public var r: Double
    public var force: Double
    public var altitude: Double
    /// The Pencil's azimuth; for the fountain pen the nib angle instead (radians, page coordinates, y down:
    /// `FlatNib.angle`), stored per node.
    public var azimuth: Double

    public init(x: Double, y: Double, t: Double, r: Double, force: Double = 0, altitude: Double = .pi / 2,
                azimuth: Double = 0) {
        self.x = x; self.y = y; self.t = t; self.r = r
        self.force = force; self.altitude = altitude; self.azimuth = azimuth
    }

    public var point: CGPoint { CGPoint(x: x, y: y) }
}

/// The tools that draw through Nib's engine. Raw values are the tool code in the stroke tag
/// (FORMAT.md section 14); never reuse one.
public enum EngineTool: UInt8, Sendable, CaseIterable {
    case ballPen = 1
    /// Variable radius from force and speed, an elliptical nib (`EngineStroke.nibRatio`, the nib angle in
    /// each point's `azimuth`).
    case fountainPen = 2
    /// Variable radius from force and speed, a round nib.
    case brushPen = 3
    /// Constant width, multiply blending (its own pipeline).
    case highlighter = 4
    /// Grain stamps; keeps the raw force, azimuth and altitude per point (its own pipeline).
    case pencil = 5
}

/// Straight sRGB colour, 0...1, not premultiplied.
public struct InkColor: Sendable, Equatable {
    public var r: Double, g: Double, b: Double, a: Double
    public init(r: Double, g: Double, b: Double, a: Double = 1) { self.r = r; self.g = g; self.b = b; self.a = a }
    public static let inkBlack = InkColor(r: 0x1E / 255, g: 0x1B / 255, b: 0x1B / 255)
}

/// A stroke of Nib's engine: its tool, colour, nominal width and shaped points in page space.
///
/// Derived data is cached: `bounds` and the page-space
/// points are computed once when the stroke is made and again only when `points` or `transform`
/// change; `segments` are fitted on first use and kept until then (shared by copies of the stroke,
/// thread safe). Replace `points` as a whole: each change of it recomputes the bounds.
public struct EngineStroke: Sendable, Equatable {
    public var tool: EngineTool
    public var color: InkColor
    /// The width the user picked (the tool's width slot), page points.
    public var width: Double
    /// The nib's minor over major axis (the fountain pen's Tip Flatness, `FlatNib.ratio`); 1 is a round
    /// nib, every other tool's. Stored in each point's `secondaryScale` (FORMAT.md section 14).
    public var nibRatio: Double { didSet { derive(); cache = SegmentCache() } }
    public var points: [StrokePoint] { didSet { derive(); cache = SegmentCache() } }
    /// Affine transform from stroke space to page space (a lasso move or resize), `[a, b, c, d, tx, ty]`.
    public var transform: CGAffineTransform { didSet { derive(); cache = SegmentCache() } }
    /// Dashed or dotted ink: `segments` draw only the pattern's on parts; nil is solid.
    public var dash: StrokeDash.Pattern? { didSet { cache = SegmentCache() } }
    /// The part left visible (an eraser mask, FORMAT.md section 14), stroke space; nil shows all the ink. The pieces
    /// stay the whole stroke's; drawing multiplies their coverage by the mask's (`pageMask`).
    public var mask: InkMaskPath? { didSet { derive() } }
    /// A snapped ink shape's stroke (Draw Shape, Draw and Hold), kept in the tag's shape flag (FORMAT.md section 14):
    /// Settings > Pen Gestures > Erase Shapes and Highlighter off keeps it from the eraser and Scribble to Erase.
    public var shape: Bool
    /// `mask`'s region in page space (nil without a mask).
    public private(set) var pageMask: InkMask?

    /// Page-space bounds including the radius (null for a stroke without points).
    public private(set) var bounds: CGRect = .null
    /// Page-space points when `transform` is not the identity; empty otherwise (`points` are page space).
    private var transformed: [StrokePoint] = []
    private var cache = SegmentCache()

    public init(tool: EngineTool, color: InkColor, width: Double, points: [StrokePoint],
                transform: CGAffineTransform = .identity, nibRatio: Double = 1, dash: StrokeDash.Pattern? = nil,
                mask: InkMaskPath? = nil, shape: Bool = false) {
        self.tool = tool; self.color = color; self.width = width; self.points = points; self.transform = transform
        self.shape = shape
        self.nibRatio = nibRatio.isFinite ? min(max(nibRatio, 0.01), 1) : 1
        self.dash = dash
        self.mask = mask
        derive()
    }

    /// Points in page space (transform applied; radius scaled by the transform's mean scale; a flat nib's
    /// angle, held in `azimuth`, turned with the transform). The same storage as `points` when the transform
    /// is the identity; otherwise on the ink file's grid (`InkGrid.snapped(_:tool:nibRatio:)`), as the file stores
    /// a moved stroke (its transform baked into its points), so a moved, rotated or resized stroke draws the same
    /// before and after it is saved and read back.
    public var pagePoints: [StrokePoint] { transform == .identity ? points : transformed }

    /// `mask` in page space as the file stores it (nil without a mask): the stroke-space path when the transform is
    /// the identity, else the path through the transform on the 0.01 pt grid (`InkGrid.snapped(_: CGPath)`).
    /// `pageMask` is this region.
    public var pageMaskPath: CGPath? {
        guard let m = mask else { return nil }
        guard transform != .identity else { return m.path }
        var t = transform
        return InkGrid.snapped(m.path.copy(using: &t) ?? m.path)
    }

    /// The centre line as quadratic pieces in page space (`QuadFitter.segments(pagePoints, nibRatio:)`), fitted
    /// once: what is drawn, so a dashed stroke's pieces are only its dashes (`QuadDash`), its pattern scaled with
    /// the transform as the line is.
    public var segments: [QuadSegment] {
        cache.segments {
            let line = QuadFitter.segments(pagePoints, nibRatio: nibRatio)
            guard let dash else { return line }
            return QuadDash.cut(line, pattern: dash.scaled(transform == .identity ? 1 : transform.meanScale))
        }
    }

    /// Whether `segments` are fitted and held now (memory accounting, tests).
    public var holdsSegments: Bool { cache.isFilled }

    /// Lets go of the fitted segments (memory warning, a page leaving the screen); they are fitted again
    /// on the next use. Copies of this stroke share them and let go too.
    public func discardSegments() { cache.clear() }

    private mutating func derive() {
        if transform == .identity {
            transformed = []
        } else {
            let t = transform, k = t.meanScale
            let nib = nibRatio < 1
            let keep = InkGrid.pose(for: tool, nibRatio: nibRatio)
            transformed = points.map { p in
                var q = p
                q.x = Double(t.a) * p.x + Double(t.c) * p.y + Double(t.tx)
                q.y = Double(t.b) * p.x + Double(t.d) * p.y + Double(t.ty)
                q.r = p.r * k
                if nib {
                    // The nib's minor axis (cos a, sin a) through the transform's linear part. Exact for moves,
                    // rotations, uniform scales and mirrors. A non-uniform scale is approximated: the nib keeps
                    // its stored ratio (and the radius the mean scale), its minor axis turned this way.
                    let u = (x: cos(p.azimuth), y: sin(p.azimuth))
                    q.azimuth = atan2(Double(t.b) * u.x + Double(t.d) * u.y, Double(t.a) * u.x + Double(t.c) * u.y)
                }
                return InkGrid.snapped(q, keep: keep)
            }
        }
        bounds = Self.bounds(of: pagePoints)
        if let m = mask {
            pageMask = transform == .identity ? m.region : pageMaskPath.map { InkMask(path: $0) }
        } else {
            pageMask = nil
        }
    }

    private static func bounds(of pts: [StrokePoint]) -> CGRect {
        guard !pts.isEmpty else { return .null }
        var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
        pts.withUnsafeBufferPointer { b in
            for p in b {
                minX = min(minX, p.x - p.r); maxX = max(maxX, p.x + p.r)
                minY = min(minY, p.y - p.r); maxY = max(maxY, p.y + p.r)
            }
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Same tool, colour, width, nib, points, transform, mask and shape flag (derived caches are not compared). Strokes that
    /// share their points storage compare without walking the points.
    public static func == (a: EngineStroke, b: EngineStroke) -> Bool {
        guard a.tool == b.tool, a.color == b.color, a.width == b.width, a.nibRatio == b.nibRatio, a.dash == b.dash,
              a.transform == b.transform, a.mask == b.mask, a.shape == b.shape,
              a.points.count == b.points.count else { return false }
        let same = a.points.withUnsafeBufferPointer { pa in
            b.points.withUnsafeBufferPointer { pb in pa.baseAddress == pb.baseAddress }
        }
        return same || a.points == b.points
    }
}

/// The lazily fitted segments of one stroke, shared by its copies until the stroke changes.
final class SegmentCache: Sendable {
    private let state = Mutex<[QuadSegment]?>(nil)

    func segments(_ make: () -> [QuadSegment]) -> [QuadSegment] {
        if let s = state.withLock({ $0 }) { return s }
        var s = make()
        // Held for the stroke's life: no spare capacity from the fitter's growth.
        if s.capacity > s.count + s.count / 8 + 4 { s = s.withUnsafeBufferPointer { Array($0) } }
        state.withLock { if $0 == nil { $0 = s } }
        return s
    }

    var isFilled: Bool { state.withLock { $0 != nil } }

    func clear() { state.withLock { $0 = nil } }
}

extension CGAffineTransform {
    /// Square root of the absolute determinant: the factor a uniform scale would have.
    public var meanScale: Double { sqrt(abs(Double(a * d - b * c))) }
}

/// Nib's ball pen width slots (the toolbar's nominal PencilKit tool widths, kept so presets stay as they
/// are) mapped to engine line widths in page points, so the engine draws what PencilKit's ball pen
/// (`.monoline`) draws at the same slot.
///
/// Measured on the iPad (iPad Pro 11 M4, iPadOS 27):
/// PencilKit's canvas stores point size = tool width + 2 and renders a monoline point of size s as
/// 2s - 4 pt, so its line is twice the tool width on screen (coverage width 0.974 / 1.980 / 3.578 / 5.431 /
/// 8.011 page pt at 0.5 / 1.0 / 1.8 / 2.7 / 4.0). An earlier engine drew the slot value itself: half as thick.
/// The slot is first clamped to PencilKit's monoline range like `ToolState.pkTool` does, then mapped
/// piecewise linearly through the measured points.
public enum BallPenSlots {
    /// `PKInkingTool.InkType.monoline.validWidthRange` on iPadOS 26 and 27.
    public static let slotRange: ClosedRange<Double> = 0.5...4.0
    /// (tool width, PencilKit's on-screen coverage width in page points), measured on the device.
    public static let measured: [(slot: Double, width: Double)] = [
        (0.5, 0.974), (1.0, 1.980), (1.8, 3.578), (2.7, 5.431), (4.0, 8.011),
    ]

    public static func lineWidth(slot: Double) -> Double {
        guard slot.isFinite else { return measured[0].width }
        let s = min(max(slot, slotRange.lowerBound), slotRange.upperBound)
        for (a, b) in zip(measured, measured.dropFirst()) where s <= b.slot {
            return a.width + (b.width - a.width) * (s - a.slot) / (b.slot - a.slot)
        }
        return measured[measured.count - 1].width
    }
}

/// The engine's edge. PencilKit's ball pen on the iPad falls off over about 2 to 2.6 device
/// pixels; a smoothstep ramp fits its cross-sections best (least squares over every slot: smoothstep
/// 2.1 to 2.6 px, error a third to a half of the best linear fit).
/// An earlier engine used a 1-pixel linear ramp, a visible difference in the blind A/B. The ramp is
/// centred on the edge, so the coverage width does not change. DEBUG `-inkEdgeRamp <pixels>` overrides
/// the width for experiments.
public enum InkEdge {
    public static let rampPixels: Double = {
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "-inkEdgeRamp"), i + 1 < a.count, let v = Double(a[i + 1]), v >= 0.5, v <= 4 { return v }
        return 2.3
    }()

    /// Coverage of a pixel centre `s` pixels outside the edge (negative inside): smoothstep over
    /// `rampPixels`.
    @inlinable
    public static func coverage(pixelsOutside s: Double, ramp: Double = rampPixels) -> Double {
        let u = min(max(0.5 - s / ramp, 0), 1)
        return u * u * (3 - 2 * u)
    }
}
