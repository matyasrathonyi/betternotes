import Foundation

/// The One Euro filter (Casiez, Roussel and Vogel, CHI 2012): a low-pass filter whose cutoff rises with
/// speed, so slow strokes lose their jitter and fast ones keep their shape with little lag.
public struct OneEuroFilter: Sendable {
    public var minCutoff: Double
    public var beta: Double
    public var derivativeCutoff: Double
    private var last: (x: Double, y: Double, t: Double)?
    private var dx = 0.0, dy = 0.0

    public init(minCutoff: Double, beta: Double, derivativeCutoff: Double = 1) {
        self.minCutoff = minCutoff; self.beta = beta; self.derivativeCutoff = derivativeCutoff
    }

    /// Time constant of the filter at rest, seconds.
    public var restTimeConstant: Double { 1 / (2 * .pi * minCutoff) }

    private static func alpha(_ cutoff: Double, _ dt: Double) -> Double {
        let tau = 1 / (2 * .pi * cutoff)
        return 1 / (1 + tau / dt)
    }

    public mutating func filter(x: Double, y: Double, t: Double) -> (x: Double, y: Double) {
        guard let l = last else {
            last = (x, y, t)
            return (x, y)
        }
        // Samples share timestamps now and then (coalesced touches of one frame); treat as 480 Hz.
        let dt = max(t - l.t, 1.0 / 480)
        let ad = Self.alpha(derivativeCutoff, dt)
        dx = ad * ((x - l.x) / dt) + (1 - ad) * dx
        dy = ad * ((y - l.y) / dt) + (1 - ad) * dy
        let speed = (dx * dx + dy * dy).squareRoot()
        let a = Self.alpha(minCutoff + beta * speed, dt)
        let fx = a * x + (1 - a) * l.x, fy = a * y + (1 - a) * l.y
        last = (fx, fy, max(t, l.t))
        return (fx, fy)
    }
}

/// Settings of a stroke while it is drawn.
public struct StrokeStyle: Sendable, Equatable {
    public var tool: EngineTool
    public var color: InkColor
    /// The width slot's value, page points.
    public var width: Double
    /// Stroke Stabilization, 0...1 (the slider's 0 to 100%; the default is 0).
    public var stabilization: Double
    /// The width model: nil draws a constant radius (the ball pen: a constant width that does not
    /// follow pressure).
    public var feel: InkFeel?
    /// How far ahead of the nib predicted samples are drawn (seconds); 0 draws none. UIKit predicts up
    /// to about 17 ms; the far part is the inaccurate part on turns.
    public var predictionHorizon: Double
    /// The fountain pen's nib turns with the Pencil Pro's roll (the React to Pen Rotation setting).
    public var followsRoll: Bool
    /// Dashed or dotted ink; nil draws solid. The pattern's size is `StrokeDash.unit(width:)`.
    public var dash: StrokeDash? = nil

    /// Default prediction horizon with Reduce Latency on: one 240 Hz sample. On a recorded session the
    /// drawn prediction's error p95 (median over a row's strokes) is 1.49 / 0.57 / 1.06 pt on fast lines,
    /// fast circles and the zigzag with one sample, 2.55 / 1.01 / 1.81 with two, 2.75 / 1.71 / 2.55 with
    /// all; scaling the predicted offset down only adds error.
    public static let defaultPredictionHorizon = 0.0042

    public init(tool: EngineTool, color: InkColor, width: Double, stabilization: Double = 0, feel: InkFeel? = nil,
                predictionHorizon: Double = StrokeStyle.defaultPredictionHorizon, followsRoll: Bool = false) {
        self.tool = tool; self.color = color; self.width = width; self.stabilization = stabilization
        self.feel = feel; self.predictionHorizon = predictionHorizon; self.followsRoll = followsRoll
    }
}

/// The pen sliders as the engine reads them, 0...1 each: Tip Sharpness turns the stroke ends from round to sharp;
/// Pressure Sensitivity sets how much force changes the width ("Min" reduces it but does not remove
/// it); Tip Flatness makes the nib blunt and flat, so the width depends on the stroke's direction;
/// Adjust Thickness by Speed thins fast strokes. Stroke Stabilization stays on `StrokeStyle`.
public struct InkFeel: Sendable, Equatable {
    public var tipSharpness: Double
    public var pressureSensitivity: Double
    public var tipFlatness: Double
    public var adjustBySpeed: Bool

    public init(tipSharpness: Double = 0.5, pressureSensitivity: Double = 0.5, tipFlatness: Double = 1.0 / 3,
                adjustBySpeed: Bool = true) {
        func c(_ v: Double) -> Double { v.isFinite ? min(max(v, 0), 1) : 0 }
        self.tipSharpness = c(tipSharpness); self.pressureSensitivity = c(pressureSensitivity)
        self.tipFlatness = c(tipFlatness); self.adjustBySpeed = adjustBySpeed
    }

    /// The Pencil's force where the width equals the slot (a measured median writing force, 0.65 of
    /// 4.17).
    public static let referenceForce = 0.65
    public static let maximumForce = 4.17
    /// Nib angle of a flat tip (radians from the x axis): strokes along it are thinnest.
    public static let nibAngle = Double.pi / 4

    /// Width factor for force `f` (0: no force reported, finger or mouse: factor 1).
    public func pressureFactor(_ f: Double) -> Double {
        guard f > 0, f.isFinite else { return 1 }
        let s = 0.15 + 0.85 * pressureSensitivity
        let gain = min(0.4 + 0.6 * pow(min(f, Self.maximumForce) / Self.referenceForce, 0.6), 2.2)
        return 1 + s * (gain - 1)
    }

    /// Width factor for moving at `speed` (page points per second) in direction `angle` (radians).
    public func motionFactor(speed: Double, angle: Double?) -> Double {
        var k = 1.0
        if adjustBySpeed, speed.isFinite {
            let u = min(max((speed - 200) / 1300, 0), 1)
            k *= 1 - 0.3 * u * u * (3 - 2 * u)
        }
        if let angle, tipFlatness > 0 {
            // A flat nib draws thin along its edge and full across it.
            k *= 1 - 0.75 * tipFlatness * abs(cos(angle - Self.nibAngle))
        }
        return max(k, 0.2)
    }

    /// Taper at distance `d` from a stroke end, for a stroke of `width`: 1 beyond the taper length;
    /// at the end itself 1 - 0.85 sharpness (round ends at sharpness 0).
    public func taper(distance d: Double, width: Double) -> Double {
        guard tipSharpness > 0 else { return 1 }
        let length = max((1 + 5 * tipSharpness) * width, 0.5)
        let u = min(max(d / length, 0), 1)
        let floor = 1 - 0.85 * tipSharpness
        return floor + (1 - floor) * u * u * (3 - 2 * u)
    }
}

/// Builds one stroke from stylus samples as they arrive: drops repeats, filters and stabilises the
/// centre line, ends the line at the newest raw sample (so the ink always reaches the nib), takes late
/// force and angle updates, and shows predicted samples as a tail that the next real samples replace.
/// The app's live layer and the replayer both use it, so a replayed recording gives exactly the stroke
/// the app drew.
///
/// No jump at pen lift: `finish()` returns exactly `committedPoints`, which is what every live frame
/// shows before the predicted tail. The newest `settleCount` points blend from the filtered position
/// (oldest of them) to the raw sample (the newest, the nib), so the line reaches the nib without the
/// hook a lone raw head point would leave; a point that leaves that window keeps its filtered place
/// and never moves again.
///
/// Incremental: `body` and `raw` only grow; a new sample re-blends only the
/// newest `settleCount` points; points that leave the settle window go into `fit`, the incremental
/// quadratic fit, whose frozen pieces never change. The live layer takes the new frozen pieces and the
/// open tail (`liveTail(into:)`, bounded size) per event, so the cost per sample does not grow with the
/// stroke. `frozenSegments` plus the tail's fit at lift are exactly `QuadFitter.segments(finish().points)`.
public struct StrokeBuilder: Sendable {
    public let style: StrokeStyle
    public private(set) var startTime: Double?
    /// Filtered centre line, one point per accepted sample (filtered position; raw time and properties).
    public private(set) var body: [StrokePoint] = []
    public private(set) var predicted: [StrokePoint] = []
    /// Raw accepted samples (for recordings and late updates), parallel to `body`.
    public private(set) var raw: [InkSample] = []
    /// Pencil: samples this long after the first take UIKit's late force (seconds).
    public static let pencilEarlyWindow = 0.05
    /// How many of the newest points blend from the filtered line to the raw samples.
    public let settleCount: Int
    private var filter: OneEuroFilter
    /// Lazy brush radius (page points; 0: off) and the brush's place.
    private let lazyRadius: Double
    private var brush: (x: Double, y: Double)?
    /// Accepted samples by UIKit's estimation update index, for late force and angle values.
    private var byEstimationIndex: [Int: Int] = [:]
    /// Width model (`style.feel`): per accepted sample its speed and direction factor, and its arc
    /// length from the start (for the start taper). Parallel to `raw`.
    private var motion: [Double] = []
    private var arc: [Double] = []
    /// The incremental fit of the settled points (`body[..<settled]`).
    public private(set) var fit: QuadFitter.Incremental
    /// How many points of `body` have left the settle window and went into `fit`.
    public private(set) var settled = 0
    /// The fitted shaping (`FilterTuning.tuningPageWidth`), nil for the standard shaping. With it `body` holds
    /// the filtered points, the curve is the B-spline of the thinned control points, and `fit` takes the
    /// points of its quads that can no longer change.
    public private(set) var tunedPens: TunedPens?
    private var gnState = TunedPens.State()
    private var gnControls: [StrokePoint] = []
    /// Points of the B-spline quads that can no longer change (all in `fit`), and how many quads they are.
    private var gnFinal: [StrokePoint] = []
    private var gnFinalQuads = 0
    /// The fitted pressure pen (`FilterTuning.tunedPen`, with `tuningPageWidth`), nil otherwise: its
    /// width model scaled to the page, its nib, and the running state (lagged pressure, arc length, the last
    /// filtered point and direction).
    public let tunedPen: PressurePen?
    private var gnWidth: PressureWidthCurve?
    /// The dot rule's share of Tip Sharpness's start and end (1: as drawn live; less for a stroke shorter than two
    /// widths at the lift).
    private var gnDot = 1.0
    /// How far from the end the fitted (50%) end taper reached before the final quads were opened again by the dot
    /// rule or `gnReopenEnd` (the open points' length then; nil: it reaches over the whole stroke): the fitted end
    /// stays exactly as it was drawn at 50%.
    private var gnEndCut: Double?
    /// How many quads were final before `gnReopenEnd` opened the end again (a late force never changes them).
    private var gnReopened = 0
    /// The page width the fitted models are scaled for (the brush switches to its finger model at pen-down).
    private let gnPageWidth: Double?
    /// Whether this is a finger brush stroke.
    private var gnFinger = false
    /// The pressure pen's running state after each accepted sample (parallel to `raw`): a late force update
    /// re-runs the model from its sample on.
    private struct GNChain {
        /// Lagged pressure (nil before the first sample), lagged speed, arc length, time since the first sample.
        var q: Double?
        var v = 0.0
        var arc = 0.0
        var time = 0.0
        /// The force the model used: a sample without force (the lift) takes the one before it.
        var force = 0.0
        /// The lagged body width (nil before the first sample; `PressureWidthCurve.bodyLag`).
        var body: Double?
    }
    private var gnChain: [GNChain] = []
    /// The body index each control point was kept at (parallel to `gnControls`).
    private var gnControlSource: [Int] = []
    /// Accepted samples at the start whose late force (UIKit's estimated properties) has not come yet: the quads
    /// through them stay open until it does (or `gnLateForceWait` passes).
    private var gnAwaiting: [Int] = []
    /// Screen points per page point (`FilterTuning.screenScale`), and the finger brush's time since its first sample.
    private let gnScreenScale: Double
    private let predictionAnchor: PredictionAnchor
    private let fillsPrediction: Bool
    private let tipTail: TipTail
    private let liveEndTaper: Bool
    /// Set by `dropPrediction()` at the lift: the open tail takes its finished end taper.
    private var lifted = false
    private let gnNib: FlatNib?
    /// The stroke's nib ratio on the ink file's grid (`InkGrid.snappedNibRatio`; 1 for a round nib), and the pose
    /// channels its points keep (`InkGrid.pose(for:nibRatio:)`). Every point the builder hands out (to the fit, the
    /// live tail, `committedPoints`, `livePoints`, `predicted`, and in the standard shaping `body`) is on the grid
    /// (`snap`): the stroke drawn while writing is fitted from the Doubles the file stores, so it and the stroke read
    /// back are identical ("quantise once").
    private let nibRatio: Double
    private let keep: InkGrid.Pose

    /// Samples closer than this to the previous one (page points) only update its force and angles.
    public static let minimumStep = 0.05

    /// Fitted pressure pens: the first accepted samples whose late force the stroke waits for, and how long
    /// (seconds of sample time). UIKit delivers a Pencil sample's force at 46 to 79% (p50) of what it reports 22 to
    /// 42 ms later (p10 to p99, measured on device), so the start was drawn thinner than the
    /// pen pressed; 15 samples is 62 ms at 240 Hz, as the standard tuning's settle window.
    public static let gnLateForceSamples = 15
    public static let gnLateForceWait = 0.060

    /// The One Euro filter's settings over Stroke Stabilization (0...1): cutoff at rest and speed
    /// coefficient at 0% and 100%, interpolated geometrically.
    /// The predicted tail's shape. `.straight`: UIKit's predicted points as they are (the earlier behaviour), one
    /// straight piece from the pen's last sample. `.arc`: as long as that (the same lead, so the same latency) but
    /// laid along the pen's current curvature (`StrokeBuilder.shapeTail`), shortened where it would turn more than
    /// `tailMaxTurn`.
    public enum TipTail: Sendable, Equatable {
        case straight
        case arc
    }

    /// Where predicted samples are drawn. The shaping draws the line behind the raw samples; a predicted tail at
    /// the raw positions is off the line by that lag and jumps when the next frame replaces it.
    public enum PredictionAnchor: Sendable, Equatable {
        /// At UIKit's predicted positions.
        case raw
        /// Moved by the drawn end minus the newest raw sample, so the tail continues from the drawn end.
        case line
        /// Moved by that offset's component across the direction of motion only: on the line sideways, the
        /// raw lead along it.
        case lineAcross
        /// At UIKit's predicted positions after the newest raw sample: the fitted shaping's open B-spline ends at
        /// the newest raw sample (its last control moves there, live and finished), so the drawn tip reaches the pen
        /// every frame and nothing pulls back at the lift; predicted points take the tapered end's radius.
        case rawTip
    }

    public struct FilterTuning: Sendable, Equatable {
        public var minCutoff0: Double
        public var minCutoff1: Double
        public var beta0: Double
        public var beta1: Double
        /// Lazy brush radius at 100% (page points; 0 at 0%, linear in between): the line's point follows
        /// the pen only once the pen is this far from it, then is pulled along at that distance. Removes
        /// wobble smaller than the radius, which a low-pass filter cannot do without lagging everywhere.
        public var lazyRadius1: Double
        /// The fitted shaping (`TunedPens`) for a page this many points wide; nil (the default):
        /// the standard One Euro shaping. When set, the One Euro and lazy brush settings above are not used.
        public var tuningPageWidth: Double?
        /// With `tuningPageWidth`: the fitted pressure pen's width (`PressurePen`); nil (the default): the
        /// radius as before (the ball pen's constant one, or `style.feel`'s model).
        public var tunedPen: PressurePen?
        /// Screen points per page point while the stroke is drawn (the zoom; nil reads as 1). The finger brush's
        /// width follows its screen speed (`FingerBrush`).
        public var screenScale: Double?
        /// With `tunedPen`: its width model instead of the pen's own (`PressurePen.width`, page units: 834.24
        /// across the page).
        public var slotPenWidth: PressureWidthCurve?
        /// Where the predicted tail is drawn relative to the line (`PredictionAnchor`).
        public var predictionAnchor = PredictionAnchor.raw
        /// Events without UIKit predicted touches get one predicted sample by linear extrapolation.
        public var fillsPrediction = false
        /// How the predicted tail is laid (`TipTail`).
        public var tipTail = TipTail.straight
        /// The pressure pens' end taper also on the live open tail (true), or only once the pen lifts
        /// (`dropPrediction()`) and in `finish()`.
        public var liveEndTaper = true
        public init(minCutoff0: Double, minCutoff1: Double, beta0: Double, beta1: Double, lazyRadius1: Double = 0,
                    tuningPageWidth: Double? = nil, tunedPen: PressurePen? = nil, screenScale: Double? = nil) {
            self.minCutoff0 = minCutoff0; self.minCutoff1 = minCutoff1; self.beta0 = beta0; self.beta1 = beta1
            self.lazyRadius1 = lazyRadius1; self.tuningPageWidth = tuningPageWidth; self.tunedPen = tunedPen
            self.screenScale = screenScale
        }

        /// At 0 a light filter that hides Pencil jitter (time constant about 8 ms at rest); at 100% a
        /// strong one (about 80 ms). Beta lets fast strokes through with little lag at any setting. On
        /// a recorded session the filter alone hardly changed the line at 100% (slow lines' wobble 0.188
        /// to 0.177 pt RMS), so Stroke Stabilization also drives a lazy brush up to 2 pt
        /// (slow lines 0.157, the slow roll line 0.056 of 0.085, handwriting 0.884 of 1.055; corners cut
        /// up to 2.1 pt on the zigzag at 100%). At 0% the line is unchanged (shape error p95 0.04 to 0.14 pt
        /// on the fast rows). The radius is provisional.
        public static let standard = FilterTuning(minCutoff0: 20, minCutoff1: 2, beta0: 0.3, beta1: 0.03, lazyRadius1: 2)

        public func filter(stabilization s: Double) -> OneEuroFilter {
            OneEuroFilter(minCutoff: minCutoff0 * pow(minCutoff1 / minCutoff0, s), beta: beta0 * pow(beta1 / beta0, s))
        }
    }

    public init(style: StrokeStyle, tuning: FilterTuning = .standard) {
        self.style = style
        let s = min(max(style.stabilization.isFinite ? style.stabilization : 0, 0), 1)
        filter = tuning.filter(stabilization: s)
        lazyRadius = tuning.lazyRadius1 * s
        tunedPens = tuning.tuningPageWidth.map { TunedPens.ballPen(stabilization: s, pageWidth: $0) }
        predictionAnchor = tuning.predictionAnchor
        fillsPrediction = tuning.fillsPrediction
        tipTail = tuning.tipTail
        liveEndTaper = tuning.liveEndTaper
        gnScreenScale = tuning.screenScale.map { $0.isFinite && $0 > 0 ? $0 : 1 } ?? 1
        if let pen = tuning.tunedPen, let w = tuning.tuningPageWidth {
            tunedPen = pen
            var width = tuning.slotPenWidth ?? pen.width
            // The pen's Tip Sharpness and Pressure Sensitivity (unchanged at their 50% defaults). In page
            // units, then scaled to this page (Sharp's lengths were page points).
            if let f = style.feel { width = width.adjusted(tipSharpness: f.tipSharpness, pressureSensitivity: f.pressureSensitivity) }
            gnWidth = width.scaled(pageWidth: w)
            gnPageWidth = w
            // The fountain's flat nib at its Tip Flatness (33% by default); the brush's from its own (Round, no
            // nib, by default: the brush stays round unless flattened).
            let flatness = style.feel?.tipFlatness ?? (pen == .fountain ? 1.0 / 3 : 0)
            gnNib = pen == .fountain || flatness > 0 ? FlatNib(flatness: flatness) : nil
        } else {
            tunedPen = nil; gnWidth = nil; gnNib = nil; gnPageWidth = nil
        }
        nibRatio = gnNib.map { $0.ratio < 1 ? InkGrid.snappedNibRatio($0.ratio) : 1 } ?? 1
        keep = InkGrid.pose(for: style.tool, nibRatio: nibRatio)
        // About three rest time constants of 240 Hz samples: 6 at 0%, 48 (capped) at 100%. With a width
        // model that reads force, at least 15 (62 ms): UIKit's late force arrives 24 to 39 ms after its
        // sample (p10 to p90), and with 6 samples 89% of it would come after the point settled.
        let base = min(max(Int((3 * filter.restTimeConstant * 240).rounded()), 2), 48)
        // The fitted shaping ends at the filtered point: nothing blends to the nib.
        settleCount = tunedPens != nil ? 0 : (style.feel != nil ? max(base, 15) : base)
        // A few seconds of 240 Hz samples: a usual stroke never regrows these.
        fit = QuadFitter.Incremental(capacity: 1024)
        fit.nibRatio = Float(nibRatio)
        body.reserveCapacity(1024)
        raw.reserveCapacity(1024)
        predicted.reserveCapacity(16)
        if style.feel != nil { motion.reserveCapacity(1024); arc.reserveCapacity(1024) }
    }

    /// Whether late force and angle updates change the stroke's shape (its radius). False for the ball
    /// pen, whose radius ignores them: the live layer need not redraw for them.
    public var lateUpdatesChangeShape: Bool { style.feel != nil || gnWidth != nil }

    /// Radius of the stroke for a sample before any width model: constant, half the width (the ball pen's
    /// width is constant and ignores pressure; the pressure pens scale it per sample).
    public func radius(for sample: InkSample) -> Double {
        BallPen.radius(width: style.width)
    }

    /// Radius of accepted sample `i` with the width model: base x pressure x motion x start taper.
    private func modelRadius(_ i: Int) -> Double {
        let base = radius(for: raw[i])
        guard let feel = style.feel else { return base }
        return max(0.05, base * feel.pressureFactor(raw[i].force) * motion[i] * feel.taper(distance: arc[i], width: style.width))
    }

    /// `p` on the ink file's grid for this stroke (`InkGrid.snapped(_:keep:)`).
    @inline(__always) private func snap(_ p: StrokePoint) -> StrokePoint { InkGrid.snapped(p, keep: keep) }

    @inline(__always) private func snap(_ pts: inout [StrokePoint], from start: Int) {
        var i = start
        while i < pts.count { pts[i] = snap(pts[i]); i += 1 }
    }

    private func point(_ s: InkSample, x: Double, y: Double) -> StrokePoint {
        StrokePoint(x: x, y: y, t: s.t - (startTime ?? s.t), r: radius(for: s), force: s.force,
                    altitude: s.altitude, azimuth: gnNib != nil ? nibAngle(s) : s.azimuth)
    }

    /// The fountain pen's nib angle for a sample (stored in the point's `azimuth`): with `style.followsRoll`
    /// the Pencil's roll itself (absolute, so the nib keeps its orientation from stroke to stroke), else
    /// the fitted no-roll angle pi/6. INFERENCE: the fitted angles on unrolled Pencil strokes are 0.0 to
    /// 0.5 rad, and the roll at pen-down in Nib's field logs is 0.00 / 0.22 / 1.74 rad (p10 / p50 / p90,
    /// 76 strokes), so the angle is the roll with no offset.
    private func nibAngle(_ s: InkSample) -> Double {
        guard style.followsRoll, let roll = s.roll, roll.isFinite else { return FlatNib.defaultAngle }
        return remainder(roll, 2 * .pi)
    }

    /// End taper (Tip Sharpness) for the points from `start` on (the settle window): a factor per point
    /// from its arc length to the nib. Only the settle window tapers, so frozen pieces never change.
    private func endTaper(_ pts: [StrokePoint], from start: Int) -> [Double] {
        guard let feel = style.feel, feel.tipSharpness > 0, pts.count - start > 1 else { return [] }
        var dist = [Double](repeating: 0, count: pts.count - start)
        var k = pts.count - 2
        while k >= start {
            dist[k - start] = dist[k - start + 1] + hypot(pts[k + 1].x - pts[k].x, pts[k + 1].y - pts[k].y)
            k -= 1
        }
        // The taper ends inside the window (its oldest point has factor 1), so a point leaving the
        // window keeps the radius it had.
        let total = dist[0]
        guard total > 0 else { return [] }
        let full = max((1 + 5 * feel.tipSharpness) * style.width, 0.5)
        let scale = full > total ? full / total : 1
        return dist.map { feel.taper(distance: $0 * scale, width: style.width) }
    }

    /// The accepted samples as shaped so far (filtered positions, each sample's own radius before the end taper and
    /// the curve through the controls; force as last updated). For field replays and tests.
    public var acceptedPoints: [StrokePoint] { body }

    /// The newest accepted raw sample as a stroke point (the nib), nil before the first sample.
    public var head: StrokePoint? { raw.last.map { point($0, x: $0.x, y: $0.y) } }

    /// Adds real samples in order. `estimationIndex` (parallel to `samples`, optional) lets later
    /// property updates find their sample. Clears the predicted tail.
    public mutating func add(_ samples: [InkSample], estimationIndex: [Int?] = []) {
        for (k, s) in samples.enumerated() {
            guard s.x.isFinite, s.y.isFinite, s.t.isFinite else { continue }
            let e = k < estimationIndex.count ? estimationIndex[k] : nil
            if startTime == nil {
                startTime = s.t
                // A Pencil stroke (force from its first sample) thins at the fitted Pencil interval.
                if s.force > 0, tunedPens != nil { tunedPens!.minInterval = TunedPens.pencilThinningInterval }
            }
            if let last = raw.last {
                let dx = s.x - last.x, dy = s.y - last.y
                if dx * dx + dy * dy < Self.minimumStep * Self.minimumStep {
                    // Same place: keep the place and time, take the newest force and angles.
                    let i = raw.count - 1
                    raw[i].force = s.force; raw[i].altitude = s.altitude; raw[i].azimuth = s.azimuth; raw[i].roll = s.roll
                    body[i].force = s.force; body[i].altitude = s.altitude
                    body[i].azimuth = gnNib != nil ? nibAngle(s) : s.azimuth
                    if gnWidth != nil {
                        gnRerun(from: i)
                    } else if i >= settled {
                        body[i].r = modelRadius(i)
                    }
                    if tunedPens == nil { body[i] = snap(body[i]) }
                    if let e { byEstimationIndex[e] = i }
                    continue
                }
            }
            if style.feel != nil {
                if let last = raw.last {
                    let dx = s.x - last.x, dy = s.y - last.y, d = hypot(dx, dy)
                    let dt = max(s.t - last.t, 1.0 / 480)
                    motion.append(style.feel!.motionFactor(speed: d / dt, angle: atan2(dy, dx)))
                    arc.append((arc.last ?? 0) + d)
                } else {
                    // First sample: direction unknown; the flat nib's average width.
                    motion.append(style.feel!.motionFactor(speed: 0, angle: nil) * (1 - 0.75 * style.feel!.tipFlatness * 2 / .pi))
                    arc.append(0)
                }
            }
            raw.append(s)
            if let e {
                byEstimationIndex[e] = raw.count - 1
                if gnWidth != nil, raw.count <= Self.gnLateForceSamples, s.force > 0 { gnAwaiting.append(raw.count - 1) }
            }
            if let g = tunedPens {
                let kept = gnState.add(t: s.t, x: s.x, y: s.y, profile: g)
                let end = gnState.endPoint ?? (s.x, s.y)
                var p = point(s, x: end.x, y: end.y)
                if gnWidth != nil {
                    p.r = gnRadius(at: raw.count - 1)
                } else if style.feel != nil {
                    p.r = modelRadius(raw.count - 1)
                }
                body.append(p)
                if let kept {
                    var c = p
                    c.x = kept.x; c.y = kept.y
                    gnControls.append(c)
                    gnControlSource.append(body.count - 1)
                }
                continue
            }
            var f = filter.filter(x: s.x, y: s.y, t: s.t)
            if lazyRadius > 0 {
                if let b = brush {
                    let dx = f.x - b.x, dy = f.y - b.y, d = hypot(dx, dy)
                    if d > lazyRadius {
                        let k = (d - lazyRadius) / d
                        brush = (b.x + k * dx, b.y + k * dy)
                    }
                } else {
                    brush = f
                }
                f = brush!
            }
            var p = point(s, x: f.x, y: f.y)
            if style.feel != nil { p.r = modelRadius(raw.count - 1) }
            body.append(snap(p))
        }
        predicted.removeAll(keepingCapacity: true)
        if fillsPrediction { fillPrediction() }
        settle()
    }

    /// No predicted tail, and the finished end taper: at the lift, so the last live frame is the finished stroke.
    public mutating func dropPrediction() {
        predicted.removeAll(keepingCapacity: true)
        lifted = true
        gnApplyDotRule()
        gnReopenEnd()
    }

    /// With `FilterTuning.fillsPrediction`: one predicted sample `predictionHorizon` ahead of the newest raw sample
    /// along its last step's velocity, for events where UIKit predicted nothing (the tip then has the same small
    /// lead every frame instead of every other one).
    /// The last step's time counts as at least one 480 Hz sample interval (two samples 0.1 ms apart would
    /// otherwise scale the step 40 times), and the predicted step is at most `maxFilledStep`.
    private mutating func fillPrediction() {
        guard raw.count >= 2, style.predictionHorizon > 0 else { return }
        let a = raw[raw.count - 2], b = raw[raw.count - 1]
        let dt = b.t - a.t
        guard dt > 0 else { return }
        var dx = (b.x - a.x) * style.predictionHorizon / max(dt, 1.0 / 480)
        var dy = (b.y - a.y) * style.predictionHorizon / max(dt, 1.0 / 480)
        let d = hypot(dx, dy)
        if d > Self.maxFilledStep { dx *= Self.maxFilledStep / d; dy *= Self.maxFilledStep / d }
        var s = b
        s.x += dx; s.y += dy; s.t += style.predictionHorizon
        setPredicted([s])
    }

    /// The longest extrapolated predicted step (page points): 1500 pt/s, fast handwriting, over the 4.2 ms horizon
    /// is 6.3 pt; more is a timing glitch, not motion.
    public static let maxFilledStep = 6.0

    /// The farthest `PredictionAnchor.rawTip` moves the open curve's last control toward the newest real sample
    /// (page points). At Stroke Stabilization 0 the shaping lags under 10 pt even at 1500 pt/s (9.2 measured), so
    /// the end reaches the pen there; stabilized fast strokes end short of it instead of with a long straight chord.
    public static let maxRawTipShift = 10.0

    /// The predicted tail as drawn after `end` (the drawn line's last point): with `PredictionAnchor.rawTip` at the
    /// end's radius, so a tapered end is not followed by a full-width blob.
    private func appendPredicted(after end: StrokePoint?, to append: (StrokePoint) -> Void) {
        for var p in predicted {
            if predictionAnchor == .rawTip, let end { p.r = InkGrid.snappedRadius(end.r) }
            append(p)
        }
    }

    /// Hands the points that left the settle window to the fit: from now on they never change.
    private mutating func settle() {
        if tunedPens != nil {
            // Quads 1 ... controls - 3 end at the midpoint of two kept controls: they never change. A pressure pen
            // keeps the quads through samples still awaiting their late force open (and every later one: the
            // pressure is lagged).
            let final = max(gnControls.count - 3, 0)
            if let newest = raw.last?.t { gnAwaiting.removeAll { raw[$0].t < newest - Self.gnLateForceWait } }
            let limit = gnAwaiting.first ?? Int.max
            while gnFinalQuads < final, gnControlSource[gnFinalQuads + 2] < limit {
                let k = gnFinalQuads + 1
                let p0 = k == 1 ? gnControls[0] : Self.midpoint(gnControls[k - 1], gnControls[k])
                let p2 = Self.midpoint(gnControls[k], gnControls[k + 1])
                let start = gnFinal.count
                Self.sampleQuad(p0, gnControls[k], p2, includeStart: k == 1, into: &gnFinal)
                snap(&gnFinal, from: start)
                for p in gnFinal[start...] { fit.append(p) }
                gnFinalQuads += 1
            }
            settled = body.count
            return
        }
        let n = body.count
        let end = n - min(settleCount, n)
        while settled < end {
            fit.append(body[settled])
            settled += 1
        }
    }

    /// Late force, altitude and azimuth for a sample delivered earlier (UIKit estimated properties).
    /// Late locations are not taken: moving a sample would move ink already on screen.
    public mutating func update(estimationIndex: Int, force: Double?, altitude: Double?, azimuth: Double?) {
        guard let i = byEstimationIndex[estimationIndex], raw.indices.contains(i) else { return }
        // The pencil keeps the force and angles each sample had when it was first
        // drawn. Its stamps take alpha and footprint from them and every sample is drawn the frame it arrives, while
        // UIKit's final values come 24 to 39 ms later. Taken, they re-toned the tip at the lift (the last stamps,
        // up to 2553 px lighter by 12+ grey levels at the test zoom) and no finished stroke matched what was drawn once
        // the file redrew it (0 of 28 field strokes; kept: 28 of 28, ink 0.998 x either way).
        // Except a stroke's first `pencilEarlyWindow`: UIKit's first force estimates there are
        // low (median 0.74 x the final value on 28 field strokes, p10 0.52; 1.00 after 50 ms), so kept they drew every
        // start and dot light for good. Their final force is taken while the stroke is drawn.
        if style.tool == .pencil {
            guard let force, let t0 = raw.first?.t, raw[i].t - t0 <= Self.pencilEarlyWindow,
                  raw[i].force != force else { return }
            raw[i].force = force; body[i].force = force
            body[i] = snap(body[i])
            return
        }
        if let force { raw[i].force = force; body[i].force = force }
        if gnWidth != nil {
            gnAwaiting.removeAll { $0 == i }
            if force != nil { gnRerun(from: i) }
        }
        if let altitude { raw[i].altitude = altitude; body[i].altitude = altitude }
        // The fountain's point azimuth is its nib angle: a late Pencil azimuth does not change it.
        if let azimuth { raw[i].azimuth = azimuth; if gnNib == nil { body[i].azimuth = azimuth } }
        // A settled point is in the fit already: its radius stays, so the stroke at lift is exactly
        // what was drawn live. (The ball pen's radius ignores force and angles anyway; a force tool
        // needs a settle window longer than UIKit's update delay.)
        if i >= settled { body[i].r = modelRadius(i) }
        if tunedPens == nil { body[i] = snap(body[i]) }
    }

    /// Predicted samples beyond the nib (replaced by the next `add` or `setPredicted`). Samples closer
    /// than `minimumStep` to the point before them are skipped.
    public mutating func setPredicted(_ samples: [InkSample]) {
        guard startTime != nil, var last = raw.last else { return }
        predicted.removeAll(keepingCapacity: true)
        let horizon = raw.last!.t + style.predictionHorizon + 0.0005
        let r = body.last?.r
        let raw0 = last
        var shift = (x: 0.0, y: 0.0)
        if predictionAnchor == .line || predictionAnchor == .lineAcross, let end = body.last {
            shift = (end.x - raw0.x, end.y - raw0.y)
            if predictionAnchor == .lineAcross, raw.count >= 2 {
                let a = raw[max(0, raw.count - 4)]
                let dx = raw0.x - a.x, dy = raw0.y - a.y, d = hypot(dx, dy)
                if d > 1e-6 {
                    let along = (shift.x * dx + shift.y * dy) / d
                    shift = (shift.x - along * dx / d, shift.y - along * dy / d)
                }
            }
        }
        for s in samples where s.x.isFinite && s.y.isFinite && s.t <= horizon {
            let dx = s.x - last.x, dy = s.y - last.y
            guard dx * dx + dy * dy >= Self.minimumStep * Self.minimumStep else { continue }
            var p = point(s, x: s.x + shift.x, y: s.y + shift.y)
            if style.feel != nil || gnWidth != nil, let r { p.r = r }
            predicted.append(p)
            last = s
        }
        if tipTail == .arc { shapeTail(fromX: raw0.x + shift.x, y: raw0.y + shift.y) }
        snap(&predicted, from: 0)
    }

    /// Lays the predicted tail (`TipTail.arc`) from where it starts along the pen's current curvature: as long as
    /// UIKit's (or the filled) prediction, with the pen's direction and turn rate over its last `tailWindow` of real
    /// samples, as `tailPoints` points (so the tail's fit is a curve, not one chord), shortened so it turns at most
    /// `tailMaxTurn`. UIKit's predicted points continue the pen in a nearly straight line; replayed over 6,994
    /// recorded frames that tail was a straight piece p90 8.8 screen pt long, and on bends (the line turning
    /// 15 degrees or more within it) it pointed 52 degrees off the line then drawn at p50, 146 at p90: a
    /// straight bit at the tip of every curve while writing, which felt jagged. Laid as an
    /// arc: 42 degrees off at p50 (143 at p90), straight bits over 3 screen pt on bends 246 to 180, the tip 0.34 pt
    /// from the pen at p50 (0.42 before). The rest is a turn after the newest sample, which no history shows (a turn
    /// rate over 40 ms, a shorter window or a lower turn cap changed nothing; a length cap or a shorter lead traded
    /// latency: 0.8 of the lead, 124 bits at 0.48 pt p50 and 2.07 p90).
    private mutating func shapeTail(fromX sx: Double, y sy: Double) {
        guard let tip = predicted.last, let c = raw.last, raw.count >= 3 else { return }
        let lead = hypot(tip.x - sx, tip.y - sy)
        guard lead > Self.minimumStep else { return }
        var i = raw.count - 1
        while i > 0, c.t - raw[i - 1].t <= Self.tailWindow { i -= 1 }
        i = min(i, raw.count - 3)
        let a = raw[i], m = raw[(i + raw.count - 1) / 2]
        let l1 = hypot(m.x - a.x, m.y - a.y), l2 = hypot(c.x - m.x, c.y - m.y)
        guard l1 > Self.tailMinChord, l2 > Self.tailMinChord else { return }
        let h1 = atan2(m.y - a.y, m.x - a.x), h2 = atan2(c.y - m.y, c.x - m.x)
        var turn = h2 - h1
        if turn > .pi { turn -= 2 * .pi } else if turn < -.pi { turn += 2 * .pi }
        let k = turn / ((l1 + l2) / 2)                       // radians per page point
        let heading = h2 + k * l2 / 2                        // at the newest sample
        let len = abs(k) * lead > Self.tailMaxTurn ? Self.tailMaxTurn / abs(k) : lead
        let n = max(1, min(Self.tailPoints, Int(len / (2 * Self.minimumStep))))
        var out: [StrokePoint] = []
        var x = sx, y = sy
        for j in 1...n {
            let s0 = len * Double(j - 1) / Double(n), s1 = len * Double(j) / Double(n)
            let h = heading + k * (s0 + s1) / 2
            x += cos(h) * (s1 - s0); y += sin(h) * (s1 - s0)
            var p = tip
            p.x = x; p.y = y; p.t = c.t + (tip.t - c.t) * Double(j) / Double(n)
            out.append(p)
        }
        predicted = out
    }

    /// See `shapeTail`.
    public static let tailWindow = 0.012
    public static let tailMaxTurn = 45.0 * .pi / 180
    public static let tailPoints = 3
    /// Shorter chords give no direction to trust (page points).
    public static let tailMinChord = 0.15

    /// Pieces of the stroke that can no longer change (they grow, never change). With the open tail's
    /// fit (`liveTail(into:)`) they are the stroke as drawn now.
    public var frozenSegments: [QuadSegment] { fit.frozen }

    /// The input of the open tail's fit: the open run's settled points, the points still settling
    /// (blended as `committedPoints` blends them) and, optionally, the predicted tail. Bounded size (the
    /// open run, the settle window and the prediction), whatever the stroke's length; `tail.fit(into:)`
    /// gives the pieces after `frozenSegments`.
    public func liveTail(into tail: inout QuadFitter.Tail, includePrediction: Bool = true) {
        if tunedPens != nil {
            fit.beginTail(&tail)
            tail.scratch.removeAll(keepingCapacity: true)
            gnOpenPoints(into: &tail.scratch, finished: lifted)
            snap(&tail.scratch, from: 0)
            for p in tail.scratch { tail.append(p) }
            if includePrediction { appendPredicted(after: tail.scratch.last ?? gnFinal.last) { tail.append($0) } }
            return
        }
        fit.beginTail(&tail)
        let n = body.count
        let m = min(settleCount, n)
        var window: [StrokePoint] = []
        window.reserveCapacity(n - settled)
        for i in settled..<n {
            var p = body[i]
            if n > 1, i >= n - m {
                let w = Double(i - (n - m) + 1) / Double(m)
                p.x += w * (raw[i].x - p.x)
                p.y += w * (raw[i].y - p.y)
            }
            window.append(p)
        }
        Self.applyEndTaper(endTaper(window, from: max(window.count - m, 0)), to: &window)
        for p in window { tail.append(snap(p)) }
        if includePrediction { for p in predicted { tail.append(p) } }
    }

    /// Points to draw now: the committed line and, optionally, the predicted tail.
    /// Same as `livePoints(includePrediction:)` into a buffer kept between frames (no allocation once
    /// it has grown). O(points): for replays and tests; the live layer uses `liveTail(into:)`.
    public func livePoints(into pts: inout [StrokePoint], includePrediction: Bool = true) {
        pts.removeAll(keepingCapacity: true)
        if tunedPens != nil {
            pts.append(contentsOf: gnFinal)
            gnOpenPoints(into: &pts, finished: lifted)
            snap(&pts, from: gnFinal.count)
            if includePrediction { appendPredicted(after: pts.last) { pts.append($0) } }
            return
        }
        pts.append(contentsOf: body)
        let n = pts.count
        if n > 1 {
            let m = min(settleCount, n)
            for i in (n - m)..<n {
                let w = Double(i - (n - m) + 1) / Double(m)
                pts[i].x += w * (raw[i].x - pts[i].x)
                pts[i].y += w * (raw[i].y - pts[i].y)
            }
            Self.applyEndTaper(endTaper(pts, from: n - m), to: &pts)
            snap(&pts, from: n - m)
        }
        if includePrediction { pts.append(contentsOf: predicted) }
    }

    /// Multiplies the newest points' radii by `factors` (the last `factors.count` points).
    private static func applyEndTaper(_ factors: [Double], to pts: inout [StrokePoint]) {
        guard !factors.isEmpty else { return }
        let start = pts.count - factors.count
        for (k, f) in factors.enumerated() { pts[start + k].r = max(0.05, pts[start + k].r * f) }
    }

    public func livePoints(includePrediction: Bool = true) -> [StrokePoint] {
        var pts = committedPoints
        if includePrediction { appendPredicted(after: pts.last) { pts.append($0) } }
        return pts
    }

    /// The stroke if the pen lifted now: the filtered line, settling onto the raw samples over the
    /// newest `settleCount` points, ending exactly at the nib. No prediction.
    public var committedPoints: [StrokePoint] { committed(finished: lifted) }

    private func committed(finished: Bool) -> [StrokePoint] {
        if tunedPens != nil {
            var pts = gnFinal
            gnOpenPoints(into: &pts, finished: finished)
            snap(&pts, from: gnFinal.count)
            return pts
        }
        var pts = body
        let n = pts.count
        guard n > 1 else { return pts }
        let m = min(settleCount, n)
        for i in (n - m)..<n {
            let w = Double(i - (n - m) + 1) / Double(m)
            pts[i].x += w * (raw[i].x - pts[i].x)
            pts[i].y += w * (raw[i].y - pts[i].y)
        }
        Self.applyEndTaper(endTaper(pts, from: n - m), to: &pts)
        snap(&pts, from: n - m)
        return pts
    }

    // MARK: Fitted shaping helpers

    /// Fitted pressure pen radius for the newest accepted sample `s` (already in `raw`) whose filtered
    /// point is `end`: half the slot width x the lagged pressure curve x speed x start taper x the flat nib
    /// across the filtered direction. Causal, so frozen pieces never change; the end taper is applied to
    /// the open tail only (`gnOpenPoints`).
    private mutating func gnRadius(at j: Int) -> Double {
        let s = raw[j]
        if j == 0, tunedPen == .brush, !(s.force > 0), let pw = gnPageWidth {
            // A finger brush stroke (no force): the fitted finger model, not a pressure.
            // A finger has no pressure: only Tip Sharpness applies (in page units, then scaled).
            let finger = PressureWidthCurve.brushFinger
            gnWidth = (style.feel.map { finger.adjusted(tipSharpness: $0.tipSharpness, pressureSensitivity: 0.5) } ?? finger)
                .scaled(pageWidth: pw)
            gnFinger = true
        } else if j == 0, tunedPen == .fountain, !(s.force > 0) {
            // A finger fountain stroke (no force) is drawn at a fixed pressure: Pressure Sensitivity would only make
            // it thicker or thinner. As on the finger brush, only Tip Sharpness applies.
            gnWidth?.pressureGain = 1
        }
        guard let w = gnWidth else { return radius(for: s) }
        var c = j > 0 ? gnChain[j - 1] : GNChain()
        // The lift sample has force 0 ("no force" would read as the finger's pressure 0.9 and swell the tip):
        // a Pencil sample without force keeps the force and the speed before it (it often barely moves, and its
        // own speed would widen the fountain's tip).
        let lift = !(s.force > 0) && j > 0
        if !lift { c.force = s.force }
        let p = gnFinger ? 0 : PenForce.pressure(force: c.force)
        var speed = 0.0, step = 0.0, dt = 0.0
        if j >= 1 {
            let a = raw[j - 1]
            step = hypot(s.x - a.x, s.y - a.y)
            speed = step / max(s.t - a.t, 1.0 / 480)
            dt = max(s.t - a.t, 0)
        }
        c.arc += step
        let r: Double
        if gnFinger {
            // The fitted finger brush (two measured sheets): screen speed, lagged in time, a start in time.
            c.time += dt
            if dt > 0 { c.v += (1 - exp(-dt / FingerBrush.speedLag)) * (speed * gnScreenScale - c.v) }
            let fitted = FingerBrush.startWidth
                + (1 - FingerBrush.startWidth) * min(1, c.time / FingerBrush.startTime)
            // Tip Sharpness: Blunt moves the start in time toward the full width, Sharp
            // adds its start taper over arc length.
            let start = (fitted + (1 - fitted) * w.tipBlunt) * gnTip(w, arc: c.arc)
            let steady = min(w.ceiling, w.curve(pressure: 0) * FingerBrush.factor(screenSpeed: c.v))
            r = max(0.05, style.width / 2 * steady * start)
        } else {
            if lift {
                speed = c.v
            } else if w.speedLagTime > 0 {
                c.v += (1 - exp(-dt / w.speedLagTime)) * (speed - c.v)
                speed = c.v
            } else if w.speedLag > 0 {
                c.v += (1 - exp(-step / w.speedLag)) * (speed - c.v)
                speed = c.v
            } else {
                c.v = speed
            }
            if let q = c.q {
                let a = w.lag <= 0 ? 1 : 1 - exp(-step / w.lag)
                c.q = q + a * (p - q)
            } else {
                // Tip Sharpness below 50%: a light first touch starts at least at this pressure.
                c.q = max(w.startPressure * p, w.tipBlunt * PressureWidthCurve.bluntStartPressure)
            }
            let start = (w.startWidth + (1 - w.startWidth) * min(1, c.arc / max(w.startLength, 1e-9)))
                * gnTip(w, arc: c.arc)
            // The radius is the nib's major semi-axis; the flat nib itself (`nibRatio`, the angle in each point's
            // azimuth) is drawn by the renderer as an ellipse (QuadSegment.signedDistance, NibInk.metal).
            let body = w.body(pressure: c.q!, speed: speed)
            if let b = c.body, w.bodyLag > 0 {
                c.body = b + (1 - exp(-step / w.bodyLag)) * (body - b)
            } else {
                c.body = body
            }
            r = max(0.05, style.width / 2 * c.body! * start)
        }
        if j < gnChain.count { gnChain[j] = c } else { gnChain.append(c) }
        return r
    }

    /// A fitted pressure pen's sample `i` got a new force: the model runs again from it on, and every point
    /// and control not yet in a final quad takes its new radius (final quads never change).
    private mutating func gnRerun(from i: Int) {
        guard gnWidth != nil, !gnFinger, i < gnChain.count else { return }
        for j in i..<raw.count { body[j].r = gnRadius(at: j) }
        let quads = max(gnFinalQuads, gnReopened)
        let frozen = quads > 0 ? quads + 1 : -1
        for k in gnControls.indices where k > frozen && gnControlSource[k] >= i {
            gnControls[k].r = body[gnControlSource[k]].r
            gnControls[k].force = body[gnControlSource[k]].force
        }
    }

    /// Tip Sharpness's extra start factor at arc `arc`, as far as the dot rule lets it (`gnDot`).
    private func gnTip(_ w: PressureWidthCurve, arc: Double) -> Double {
        let f = w.tipStart(arc: arc)
        return gnDot == 1 ? f : 1 + (f - 1) * gnDot
    }

    /// The dot rule: at Sharp a stroke starts at 0.1 of its width, so a dot or a short tick (an i's dot,
    /// a full stop) nearly vanished. At the lift a Sharp stroke under one width long (`style.width`, raw arc) draws
    /// its start and end as at 50%, one of one to two widths part way (`gnDot`); live frames before the lift draw it
    /// as Sharp. Every radius is the 50% radius times Tip Sharpness's start factor (above the 0.05 floor), so each
    /// is rescaled by its own sample's factor. The final quads are sampled again from their controls, which never
    /// change once a quad is final (so this is exact), and the fit restarts empty: the renderer drops the frozen
    /// pieces it drew (fewer than it had) and draws the short stroke whole from the tail at the lift.
    private mutating func gnApplyDotRule() {
        guard let w = gnWidth, w.tipSharp > 0, let arc = gnChain.last?.arc, gnChain.count == body.count else { return }
        let width = max(style.width, 1e-9)
        let b = min(1, max(0, (arc - width) / width))
        guard b < gnDot else { return }
        let was = gnDot
        gnDot = b
        func scale(_ j: Int) -> Double {
            let f = w.tipStart(arc: gnChain[j].arc)
            let before = 1 + (f - 1) * was
            return before > 0 ? (1 + (f - 1) * b) / before : 1
        }
        for j in body.indices { body[j].r *= scale(j) }
        for k in gnControls.indices { gnControls[k].r *= scale(gnControlSource[k]) }
        if gnFinalQuads > 0 {
            // The end taper reached over the open points only (the points' positions do not depend on the radii).
            var open: [StrokePoint] = []
            gnOpenPoints(into: &open, finished: false)
            gnEndCut = zip(open, open.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
        }
        gnFinal.removeAll(keepingCapacity: true)
        gnFinalQuads = 0
        let nib = fit.nibRatio
        fit = QuadFitter.Incremental(capacity: 1024)
        fit.nibRatio = nib
    }

    /// Tip Sharpness above 50% at the lift: the end taper
    /// reaches over the open points only, which on a slow stroke are a fraction of a point long, so a Sharp exit
    /// looked as blunt as 50% or stepped where the final points began. Here the last final quads are opened again
    /// until the open points are as long as the Sharp exit: their controls never change once final, so they are
    /// sampled again exactly as they were drawn and only the exit's radii change (the fitted end keeps its reach,
    /// `gnEndCut`). The fit restarts on the final quads still kept (the same points, so the same pieces up to where
    /// it stops): the renderer drops the frozen pieces it drew (fewer than it had) and draws them again with the
    /// tail. At 50% and below nothing opens.
    private mutating func gnReopenEnd() {
        guard let w = gnWidth, w.tipSharp > 0, w.tipEndLength > 0, gnFinalQuads > 0, gnControls.count >= 3 else { return }
        var open: [StrokePoint] = []
        gnOpenPoints(into: &open, finished: false)
        var arc = Self.length(open)
        guard arc < w.tipEndLength else { return }
        if gnEndCut == nil { gnEndCut = arc }
        func quad(_ k: Int) -> (StrokePoint, StrokePoint, StrokePoint) {
            (k == 1 ? gnControls[0] : Self.midpoint(gnControls[k - 1], gnControls[k]), gnControls[k],
             Self.midpoint(gnControls[k], gnControls[k + 1]))
        }
        var keep = gnFinalQuads
        while keep > 0, arc < w.tipEndLength {
            var pts: [StrokePoint] = []
            let q = quad(keep)
            Self.sampleQuad(q.0, q.1, q.2, includeStart: true, into: &pts)
            arc += Self.length(pts)
            keep -= 1
        }
        gnReopened = gnFinalQuads
        gnFinal.removeAll(keepingCapacity: true)
        let nib = fit.nibRatio
        fit = QuadFitter.Incremental(capacity: 1024)
        fit.nibRatio = nib
        for k in stride(from: 1, through: keep, by: 1) {
            let start = gnFinal.count
            let q = quad(k)
            Self.sampleQuad(q.0, q.1, q.2, includeStart: k == 1, into: &gnFinal)
            snap(&gnFinal, from: start)
            for p in gnFinal[start...] { fit.append(p) }
        }
        gnFinalQuads = keep
    }

    private static func length(_ pts: [StrokePoint]) -> Double {
        zip(pts, pts.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
    }

    /// The pressure pen's end taper on the open points (by arc length to their last point): the fitted end as far as
    /// it reached at 50% (`gnEndCut`), and Tip Sharpness's exit (`PressureWidthCurve.tipEnd`, as far as the dot
    /// rule lets it), whichever is thinner.
    private func gnEndTaper(_ pts: inout [StrokePoint], from start: Int = 0) {
        guard let w = gnWidth, pts.count - start > 1 else { return }
        let endWidth = w.endWidth, length = w.endLength
        guard endWidth < 1 || w.tipSharp > 0 else { return }
        var d = 0.0
        var k = pts.count - 1
        while k >= start {
            if k < pts.count - 1 { d += hypot(pts[k + 1].x - pts[k].x, pts[k + 1].y - pts[k].y) }
            var f = endWidth >= 1 || gnEndCut.map({ d > $0 }) == true ? 1 : endWidth + (1 - endWidth) * min(1, d / max(length, 1e-9))
            if w.tipSharp > 0 { f = min(f, w.tipEnd(distance: d, share: gnDot)) }
            pts[k].r = max(0.05, pts[k].r * f)
            k -= 1
        }
    }

    /// The curve after the final quads: the open quads of the B-spline through the control points plus the
    /// newest filtered point (the fitted end rule), starting where the final quads stop, appended to `out`
    /// (the end taper on those points only). Reads the controls in place: no copy per frame.
    private func gnOpenPoints(into out: inout [StrokePoint], finished: Bool) {
        guard !gnControls.isEmpty else { return }
        let n0 = gnControls.count
        let extra: StrokePoint? = body.last.flatMap { b in
            b.x != gnControls[n0 - 1].x || b.y != gnControls[n0 - 1].y ? b : nil
        }
        let count = n0 + (extra == nil ? 0 : 1)
        // `PredictionAnchor.rawTip`: the open B-spline's last control is the newest real sample, so the curve bends
        // into the pen (every frame and the finished stroke end there: no tip that comes and goes, no pull-back at
        // the lift, no corner). Frozen quads never use the last control.
        // At most `maxRawTipShift` toward it: with high Stroke Stabilization the line lags far behind a fast pen,
        // and moving the last control all the way drew a straight chord to the lift (36 pt at 1500 pt/s at 100%).
        let anchor = predictionAnchor == .rawTip ? raw.last : nil
        func at(_ i: Int) -> StrokePoint {
            var p = i < n0 ? gnControls[i] : extra!
            if i == count - 1, let a = anchor {
                let dx = a.x - p.x, dy = a.y - p.y, d = hypot(dx, dy)
                let k = d > Self.maxRawTipShift ? Self.maxRawTipShift / d : 1
                p.x += dx * k; p.y += dy * k
            }
            return p
        }
        let start = out.count
        if count == 1 {
            out.append(at(0))
        } else if count == 2 {
            Self.sampleQuad(at(0), Self.midpoint(at(0), at(1)), at(1), includeStart: true, into: &out)
        } else {
            // quads k = 1 ... count - 2; the first gnFinalQuads are final already
            var k = gnFinalQuads + 1
            while k <= count - 2 {
                let p0 = k == 1 ? at(0) : Self.midpoint(at(k - 1), at(k))
                let p2 = k == count - 2 ? at(k + 1) : Self.midpoint(at(k), at(k + 1))
                Self.sampleQuad(p0, at(k), p2, includeStart: k == 1, into: &out)
                k += 1
            }
        }
        if count > 1, finished || liveEndTaper { gnEndTaper(&out, from: start) }
    }

    private static func midpoint(_ a: StrokePoint, _ b: StrokePoint) -> StrokePoint {
        var m = b
        m.x = (a.x + b.x) / 2; m.y = (a.y + b.y) / 2; m.t = (a.t + b.t) / 2; m.r = (a.r + b.r) / 2
        m.force = (a.force + b.force) / 2
        return m
    }

    /// Points along the quadratic (p0, p1, p2) about every 0.75 page points (the fit merges them back into
    /// pieces within `QuadFitter.tolerance`); time runs linearly from p0 to p2, the radius is the same quadratic
    /// B-spline of the controls' radii as the centre line (a radius per control, drawn so that the width changes
    /// smoothly; linear from p0 to p2 it broke at every quad join, a faceted width
    /// change).
    private static func sampleQuad(_ p0: StrokePoint, _ p1: StrokePoint, _ p2: StrokePoint, includeStart: Bool,
                                   into out: inout [StrokePoint]) {
        let len = hypot(p1.x - p0.x, p1.y - p0.y) + hypot(p2.x - p1.x, p2.y - p1.y)
        let n = max(2, min(64, Int((len / 0.75).rounded(.up))))
        for i in (includeStart ? 0 : 1)...n {
            let u = Double(i) / Double(n), v = 1 - u
            var p = i == n ? p2 : p1
            p.x = v * v * p0.x + 2 * v * u * p1.x + u * u * p2.x
            p.y = v * v * p0.y + 2 * v * u * p1.y + u * u * p2.y
            p.t = p0.t + u * (p2.t - p0.t)
            p.r = v * v * p0.r + 2 * v * u * p1.r + u * u * p2.r
            out.append(p)
        }
    }

    /// The finished stroke: exactly `committedPoints`. Nil when nothing was drawn.
    public func finish() -> EngineStroke? {
        var me = self
        me.gnApplyDotRule()
        me.gnReopenEnd()
        let pts = me.committed(finished: true)
        guard !pts.isEmpty else { return nil }
        return EngineStroke(tool: style.tool, color: style.color, width: style.width, points: pts,
                            nibRatio: nibRatio, dash: style.dash.map { StrokeDash.Pattern($0, width: style.width) })
    }
}

/// The ball pen's look (measured on Nib).
public enum BallPen {
    /// Rendered width over the width slot's value. 1: the slot value is the line width in points.
    public static let widthFactor = 1.0

    public static func radius(width: Double) -> Double { max(0.05, width * widthFactor / 2) }
}
