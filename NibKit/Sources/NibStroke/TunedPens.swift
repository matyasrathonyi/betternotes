import Foundation

/// Fitted centre-line shaping.
///
/// Off by default. A `StrokeBuilder` uses it only when its `FilterTuning.tuningPageWidth` is set, for example
/// `StrokeBuilder(style: style, tuning: .tunedBallPen(pageWidth: page.width))`.
///
/// Stages, each fitted on recorded finger strokes whose touches Nib's recorder captured (FACT unless marked):
/// 1. a one-pole low-pass on position run on every sample from the first, whose cutoff rises with the
///    sample's speed: tau = 1 / (1 / `timeConstant` + 2 pi `speedCoefficient` v) (18 ms at rest; the end gaps
///    at 200 / 600 / 2,000 pt/s need it: a single 15 ms tau ends 13.9 units short at 2,000 pt/s where
///    the fitted end is 8.5 short, the speed term 8.4);
/// 2. a lazy brush of radius `lazyRadius` on the filtered point (Stroke Stabilization only);
/// 3. thinning: a filtered point becomes a control point when `minInterval` has passed since the last kept
///    one or it is `minDistance` from it (about one point per 16.5 ms, every sample at 2,000 pt/s);
/// 4. the curve: the open quadratic B-spline of the control points with clamped ends (every interior quad
///    ends at the midpoint of two controls: FACT);
/// 5. the end: the last filtered point, not the nib, so fast strokes end short of the lift (1.7 / 5.8 /
///    10.7 screen points at 200 / 600 / 2,000 pt/s on the iPad).
/// Fit error over the 31 recorded finger strokes: 0.18 page units from the recorded line on average, the end
/// gap within 0.34 units (max 1.2) of the recorded one; the host test replays 15
/// of the strokes: 0.17 units, against 0.30 for `FilterTuning.standard`.
///
/// Distances are fitted in page units (834.24 across the page) and scale with the page: a profile
/// is made for one page width in page points.
public struct TunedPens: Sendable, Equatable {
    /// One-pole low-pass time constant at rest, seconds.
    public var timeConstant: Double
    /// Cutoff rise per unit of speed, hertz per (page point per second); 0: a fixed time constant.
    public var speedCoefficient: Double
    /// Lazy brush radius, page points (0: off).
    public var lazyRadius: Double
    /// Thinning: seconds since the last control point.
    public var minInterval: Double
    /// Thinning: distance from the last control point, page points.
    public var minDistance: Double

    public init(timeConstant: Double, speedCoefficient: Double = 0, lazyRadius: Double, minInterval: Double,
                minDistance: Double) {
        func c(_ v: Double) -> Double { v.isFinite ? max(v, 0) : 0 }
        self.timeConstant = c(timeConstant); self.speedCoefficient = c(speedCoefficient); self.lazyRadius = c(lazyRadius)
        self.minInterval = c(minInterval); self.minDistance = minDistance.isFinite ? max(minDistance, 0) : .infinity
    }

    /// The page width in page units (the fitted PDF page is 455.04 pt = this x 6/11).
    public static let pageUnits = 834.24
    /// Page points per page unit on a page `pageWidth` points wide.
    public static func scale(pageWidth: Double) -> Double {
        pageWidth.isFinite && pageWidth > 0 ? pageWidth / pageUnits : 612 / pageUnits
    }

    /// The fit over Stroke Stabilization, in page units: (stabilization 0...1, time constant s,
    /// speed coefficient Hz per unit/s, lazy radius). 0%: tau 18 ms rising with speed, no lazy brush (FACT,
    /// fit). 48% and 100%: tau 41 and 46 ms with a lazy brush of 1.68 and 4.32 units, fitted with a fixed tau
    /// (INFERENCE: shape error 0.44 and 0.78 pt; the recorded strokes keep fewer controls than this model at
    /// those settings, and how thinning changes with stabilization is not identified). Linear in between.
    public static let stabilizationKnots: [(s: Double, tau: Double, beta: Double, lazy: Double)] = [
        (0, 0.018, 0.005, 0), (0.48, 0.041, 0, 2.1 / iPadScreenPerUnit), (1, 0.046, 0, 5.4 / iPadScreenPerUnit),
    ]
    /// Thinning (stabilization 0; used at every setting): 16.5 ms or 6.5 screen points at the iPad's drawing
    /// zoom (FACT on the time rule; the distance rule is only identifiable between sample spacings).
    public static let thinningInterval = 0.0165
    public static let thinningDistanceUnits = 6.5 / iPadScreenPerUnit
    /// Thinning for Apple Pencil input (240 Hz): a control every second sample, not every 16.5 ms. INFERENCE (from
    /// recorded handwriting): the measured controls on Pencil handwriting are 1.61 units
    /// apart at p50 (ball; fountain 1.57 and 1.70), 0.108 of the letter height, where the 16.5 ms rule gives 2.18
    /// units on Nib strokes (0.186: 1.7 times sparser, so round bowls drew as polygons with corners too
    /// sharp). The writing speed scaled to the letter size puts the measured interval at about 8.6 ms: every
    /// second 240 Hz sample, which is also 16.5 ms for the 120 Hz finger strokes the time rule was fitted on. The
    /// distance rule stays (the measured p95 of 5.1 to 5.8 units sits on its 5.2 cap).
    /// 8.0 ms so the second sample passes with timestamp jitter, the first (4.2 ms) does not.
    public static let pencilThinningInterval = 0.0080
    /// Screen points per page unit where the recorded iPad strokes were drawn (fit).
    public static let iPadScreenPerUnit = 1.2509

    /// The ball pen (and highlighter: the same model fits its centre line, 0.27 pt) at `stabilization`.
    public static func ballPen(stabilization s: Double, pageWidth: Double = 612) -> TunedPens {
        let k = scale(pageWidth: pageWidth)
        let v = min(max(s.isFinite ? s : 0, 0), 1)
        let knots = stabilizationKnots
        var tau = knots[0].tau, beta = knots[0].beta, lazy = knots[0].lazy
        for (a, b) in zip(knots, knots.dropFirst()) where v >= a.s && v <= b.s {
            let u = b.s > a.s ? (v - a.s) / (b.s - a.s) : 0
            tau = a.tau + u * (b.tau - a.tau)
            beta = a.beta + u * (b.beta - a.beta)
            lazy = a.lazy + u * (b.lazy - a.lazy)
        }
        // 2 pi beta v is the same in any unit: beta per page point/s = beta per unit/s / k
        return TunedPens(timeConstant: tau, speedCoefficient: beta / k, lazyRadius: lazy * k,
                                minInterval: thinningInterval, minDistance: thinningDistanceUnits * k)
    }

    // MARK: The stages, usable on their own (the builder runs them incrementally)

    /// Control points for samples `(t, x, y)` (page points), stages 1 to 3 and the end rule.
    public func controls(_ samples: [(t: Double, x: Double, y: Double)]) -> [(x: Double, y: Double)] {
        var state = State()
        var out: [(x: Double, y: Double)] = []
        for s in samples {
            if let c = state.add(t: s.t, x: s.x, y: s.y, profile: self) { out.append(c) }
        }
        if let f = state.endPoint, let l = out.last, f != l { out.append(f) }
        return out
    }

    /// The running state of stages 1 to 3.
    struct State: Sendable {
        var filtered: (x: Double, y: Double)?
        var rawLast: (x: Double, y: Double)?
        var brush: (x: Double, y: Double)?
        var lastT = 0.0
        var kept: (x: Double, y: Double)?
        var keptT = 0.0
        /// The newest filtered (and lazy) point: where the stroke ends if the pen lifts now.
        var endPoint: (x: Double, y: Double)?

        /// Filters one sample; returns the new control point when the sample is kept (the first always is).
        mutating func add(t: Double, x: Double, y: Double, profile p: TunedPens) -> (x: Double, y: Double)? {
            guard var f = filtered else {
                filtered = (x, y); rawLast = (x, y); brush = (x, y); lastT = t; kept = (x, y); keptT = t; endPoint = (x, y)
                return (x, y)
            }
            let dt = max(t - lastT, 1e-4)
            let speed = rawLast.map { hypot(x - $0.x, y - $0.y) / dt } ?? 0
            rawLast = (x, y)
            let tau = p.timeConstant > 0 ? 1 / (1 / p.timeConstant + 2 * .pi * p.speedCoefficient * speed) : 0
            let a = tau > 0 ? 1 - exp(-dt / tau) : 1
            f.x += a * (x - f.x); f.y += a * (y - f.y)
            lastT = t
            filtered = f
            var q = f
            if p.lazyRadius > 0, let b = brush {
                let dx = f.x - b.x, dy = f.y - b.y, d = hypot(dx, dy)
                if d > p.lazyRadius {
                    let k = (d - p.lazyRadius) / d
                    brush = (b.x + k * dx, b.y + k * dy)
                }
                q = brush!
            }
            endPoint = q
            guard let kp = kept else { return nil }
            if t - keptT >= p.minInterval - 1e-6 || hypot(q.x - kp.x, q.y - kp.y) >= p.minDistance {
                kept = q; keptT = t
                return q
            }
            return nil
        }
    }

    /// The open quadratic B-spline with clamped ends through `c`: quads (p0, control, p2).
    public static func bspline<P>(_ c: [P], point: (P) -> (x: Double, y: Double)) -> [(p0: (x: Double, y: Double), p1: (x: Double, y: Double), p2: (x: Double, y: Double))] {
        let n = c.count
        guard n >= 3 else {
            if n == 2 {
                let a = point(c[0]), b = point(c[1])
                return [(a, ((a.x + b.x) / 2, (a.y + b.y) / 2), b)]
            }
            return []
        }
        var out: [(p0: (x: Double, y: Double), p1: (x: Double, y: Double), p2: (x: Double, y: Double))] = []
        out.reserveCapacity(n - 2)
        var p0 = point(c[0])
        for k in 1..<(n - 1) {
            let p1 = point(c[k])
            let next = point(c[k + 1])
            let p2 = k == n - 2 ? next : ((p1.x + next.x) / 2, (p1.y + next.y) / 2)
            out.append((p0, p1, p2))
            p0 = p2
        }
        return out
    }
}

/// Pen width tables in millimetres and page units (FACT; the middle ball pen, 4.677 units, is
/// 0.90 mm).
public enum SlotWidths {
    /// Millimetres per page unit (the page is 455.04 PDF points = 160.53 mm across 834.24 units).
    public static let millimetresPerUnit = 455.04 * 25.4 / 72 / TunedPens.pageUnits
    /// Ball pen width slots (thin, middle, thick), millimetres.
    public static let ballPenSlots: [Double] = [0.30, 0.90, 1.50]
    /// The width slider's range (every pen's thickness popover), millimetres; 0.01 mm steps.
    public static let sliderRange: ClosedRange<Double> = 0.10...2.00
    /// The highlighter's default width (FACT: 24 units).
    public static let highlighterDefaultUnits = 24.0

    /// A width in millimetres as page points on a page `pageWidth` points wide (the 834.24 unit page scaled
    /// to it; on a 612 pt page the middle ball pen is 3.43 pt).
    public static func pagePoints(millimetres mm: Double, pageWidth: Double = 612) -> Double {
        mm / millimetresPerUnit * TunedPens.scale(pageWidth: pageWidth)
    }

    /// The ball pen's width for a slot of Nib's toolbar (page points, as stored) on a page `pageWidth` points
    /// wide: the slot's millimetres (`millimetres(slotPoints:)`).
    public static func ballPenWidth(slotPoints: Double, pageWidth: Double = 612) -> Double {
        pagePoints(millimetres: millimetres(slotPoints: slotPoints), pageWidth: pageWidth)
    }

    /// How Nib's pen width slots (page points, stored for PencilKit too) map to millimetres when a Nib Ink pen
    /// draws them: the three default slots 1.8 / 2.7 / 4.5 pt (`ToolState.defaultPen`) are 0.30 /
    /// 0.90 / 1.50 mm, the slider's ends (`slotSliderPoints`) 0.10 and 2.00 mm, linear between the knots.
    /// PencilKit pens keep their own widths.
    public static let slotKnots: [(points: Double, millimetres: Double)] = [
        (0.5, 0.10), (1.8, 0.30), (2.7, 0.90), (4.5, 1.50), (6.0, 2.00)]
    /// The thickness slider's range (page points) for a Nib Ink pen: 0.10 to 2.00 mm.
    public static let slotSliderPoints: ClosedRange<Double> = 0.5...6.0

    /// A slot's millimetres (`slotKnots`), clamped to the millimetre slider (`sliderRange`).
    public static func millimetres(slotPoints: Double) -> Double {
        guard slotPoints.isFinite else { return 0.9 }
        let k = slotKnots
        guard slotPoints > k[0].points else { return k[0].millimetres }
        for (a, b) in zip(k, k.dropFirst()) where slotPoints <= b.points {
            return a.millimetres + (slotPoints - a.points) / (b.points - a.points) * (b.millimetres - a.millimetres)
        }
        return k[k.count - 1].millimetres
    }

    /// A pressure pen's width at pressure 0.5 (`StrokeStyle.width` for `PressurePen`) for a slot, on a page
    /// `pageWidth` points wide: the slot's millimetres x `pressurePenScale`.
    public static func pressurePenWidth(_ pen: PressurePen, slotPoints: Double, pageWidth: Double = 612) -> Double {
        pagePoints(millimetres: millimetres(slotPoints: slotPoints), pageWidth: pageWidth) * pressurePenScale(pen)
    }

    /// w(0.5) over the ball pen's width at the same millimetres.
    /// - Fountain (anchored on the iPad, FACT, measured sheet): the 1.5 mm slot's radius ceiling is 6.630
    ///   units; with the ceiling at pressure 1 (force 1.6, `PenForce`) the curve there is 1.55, so
    ///   w(0.5) = 2 x 6.630 / 1.55 = 8.555 units at 1.5 mm. (The pressure fit's default fountain slot is not
    ///   known; if that slot is 0.90 mm the cap is force 1.8 instead.)
    /// - Brush (INFERENCE): the pressure fit's w(0.5) = 6.0 units at its default slot, taken as 0.90 mm like
    ///   the ball pen and pencil defaults; to be replaced by an iPad finger sheet.
    public static func pressurePenScale(_ pen: PressurePen) -> Double {
        switch pen {
        case .fountain:
            2 * fountainCeilingUnits / PressurePen.fountain.width.curve(pressure: 1) / (1.5 / millimetresPerUnit)
        case .brush:
            brushUnitsAtWebSlot / (brushWebSlotMillimetres / millimetresPerUnit)
        }
    }

    /// The fountain's radius ceiling at the 1.5 mm slot, units (FACT).
    public static let fountainCeilingUnits = 6.630
    /// The pressure fit's brush w(0.5) at its default slot, units (FACT), and that slot's millimetres (INFERENCE).
    public static let brushUnitsAtWebSlot = 6.0
    public static let brushWebSlotMillimetres = 0.90
}

extension StrokeBuilder.FilterTuning {
    /// The fitted ball pen shaping for strokes on a page `pageWidth` points wide (stabilization from the
    /// stroke's style). The `standard` tuning stays the default.
    /// The line ends at the newest real sample every frame and at the lift (`PredictionAnchor.rawTip`), and events
    /// without UIKit predicted touches get one extrapolated sample (`fillsPrediction`). On recorded field strokes
    /// (237 Pencil strokes replayed) UIKit predicted in only 42% of events and the shaping draws
    /// about 3 screen points behind the real samples, so the tip went back and forth every other frame: previous tip
    /// off the next frame's line p95 2.6 to 3.1 pt (max 10), lift pull-back up to 8.4 pt. Now p95 0.4 to 1.4 (max 2.8),
    /// pull-back at most 1.7, frame-to-frame lead change p95 0.3 to 1.2 pt.
    /// The pressure pens' end taper waits for the lift (`liveEndTaper` false): tapered live, the fountain's line
    /// reached 90% of its final width 5.3 screen pt behind the pen at p50 (1.2 before the tip reached the pen);
    /// at the lift only, -0.9 p50 and 2.2 p95, brush 4.9 to 4.0 p95, and the width change at the lift no larger.
    public static func tunedBallPen(pageWidth: Double = 612) -> StrokeBuilder.FilterTuning {
        var t = StrokeBuilder.FilterTuning.standard
        t.tuningPageWidth = pageWidth
        t.predictionAnchor = .rawTip
        t.fillsPrediction = true
        t.tipTail = .arc
        t.liveEndTaper = false
        return t
    }
}

/// The fountain and brush pen width, fitted on recorded PDF strokes. Off by default: nothing in StrokeBuilder
/// applies it. A caller gives it a stroke's samples (arc length, pressure 0...1 as the fit takes it, speed) and
/// gets each sample's width over the width at pressure 0.5.
///
/// width / w(0.5) = max(floor, offset + (1 - offset) (q / 0.5)^exponent) x speed(v) x start(s) x end(e)
/// - q: the pressure lagged over arc length (`lag` page units), starting at `startPressure` x the first
///   pressure;
/// - speed(v) = max(0.2, 1 + speedSlope x max(0, v - speedKnee)): the fountain thins and the brush widens
///   above the knee;
/// - start(s) = startWidth + (1 - startWidth) min(1, s / startLength), end(e) likewise from the stroke's end.
///
/// Lengths and speeds are in page units (834.24 across the page); `scaled(pageWidth:)` converts them to a page
/// `pageWidth` points wide. Fitted at the sliders' defaults (Tip Sharpness 50, Pressure Sensitivity 50); the
/// fountain at Stroke Stabilization 50 (the recordings at 0 show a slower, blob-ended mode, an artefact of
/// that recording and not modelled).
public struct PressureWidthCurve: Sendable, Equatable {
    public var floor: Double
    public var offset: Double
    public var exponent: Double
    public var lag: Double
    public var startPressure: Double
    public var speedKnee: Double
    public var speedSlope: Double
    public var startWidth: Double
    public var startLength: Double
    public var endWidth: Double
    public var endLength: Double
    /// Largest width over w(0.5) that pressure and speed together give (before the end tapers): the top of
    /// the widths the fit saw. Unbounded for the fountain, whose pressure clamps at 1 and which thins with speed.
    public var ceiling: Double
    /// The speed lagged over arc length (page units; 0: the speed of each step as is), from 0 at the start.
    public var speedLag: Double
    /// The speed lagged over time instead (seconds; 0: off; used by `StrokeBuilder`, not `relativeWidths`), from 0
    /// at the start. A lag over arc length cannot smooth fast Pencil strokes: at 1,000 page pt/s one 240 Hz step is
    /// about 8 units long.
    public var speedLagTime: Double = 0
    /// The body width (pressure and speed after their lags and the ceiling and floor) lagged once more over arc
    /// length (page units; 0: off; used by `StrokeBuilder`): the clamps give the width hard corners where a fast
    /// pressure switch leaves the ceiling or reaches the floor.
    public var bodyLag: Double = 0
    /// Pressure Sensitivity: how far the pressure curve swings from w(0.5), 1 at the fitted 50%, 0 at
    /// Min (no swing: constant width), 2 at Max. Applied after the floor; exactly the fitted curve at 1.
    public var pressureGain: Double = 1
    /// Tip Sharpness above 50%: `u`, its distance from 50% (0 at 50% and below, 1 at
    /// 100%). It draws a sharp nib's entry and exit on top of the fitted model (`tipStart`, `tipEnd`).
    public var tipSharp: Double = 0
    /// The Sharp entry: from `tipStartWidth` of the width over `tipStartLength` page units (1 and 0: none).
    public var tipStartWidth: Double = 1
    public var tipStartLength: Double = 0
    /// The Sharp exit's length (page units; 0: none).
    public var tipEndLength: Double = 0
    /// Tip Sharpness below 50%: how blunt the start is (0: the fitted start, 1: the full width from the first point).
    /// The first lagged pressure starts at least at `tipBlunt` x `bluntStartPressure`, and the finger brush's start
    /// in time moves toward 1 by it.
    public var tipBlunt: Double = 0
    /// The first lagged pressure at Blunt (`tipBlunt` 1): about a steady handwriting pressure (Pencil force 1.1).
    public static let bluntStartPressure = 0.7
    /// Tip Sharpness 100 (Sharp; MODELLED): a sharp nib's thin entry and exit along the stroke, 8 units each (about
    /// 1.5 widths at the default slot), from 0.2 of the width at the first point and to 0.15 at the last. Both
    /// widen on a quarter sine, steep at the tip and level where they meet the body (no corner in the outline; a
    /// straight ramp left a notch there with the flat nib that looked wrong). The
    /// first version's entry (0.1 over 16 units, linear) drew a pen's landing hook as a hairline flag and an "i"
    /// stem as a needle.
    public static let sharpStartWidth = 0.2
    public static let sharpEndWidth = 0.15
    public static let sharpTipLength = 10.0

    public init(floor: Double, offset: Double, exponent: Double, lag: Double, startPressure: Double,
                speedKnee: Double, speedSlope: Double, startWidth: Double, startLength: Double,
                endWidth: Double, endLength: Double, ceiling: Double = .infinity, speedLag: Double = 0) {
        self.floor = floor; self.offset = offset; self.exponent = exponent; self.lag = lag
        self.startPressure = startPressure; self.speedKnee = speedKnee; self.speedSlope = speedSlope
        self.startWidth = startWidth; self.startLength = startLength; self.endWidth = endWidth; self.endLength = endLength
        self.ceiling = ceiling; self.speedLag = speedLag
    }

    /// Fountain pen, slider defaults, Stroke Stabilization 50 (fit rms 0.094 of w(0.5) over 11 strokes).
    /// w(0.5) at the default slot: 4.75 units.
    public static let fountainPen = PressureWidthCurve(
        floor: 0.575, offset: 0.45, exponent: 1.0, lag: 5, startPressure: 0.9, speedKnee: 450, speedSlope: -0.00055,
        startWidth: 0.65, startLength: 5, endWidth: 0.5, endLength: 10)
    /// Brush pen, slider defaults (fit rms 0.17 of w(0.5); the width range is 0.56 to 3.0 of w(0.5)).
    /// w(0.5) at the default slot: 6.0 units. Ceiling 3.0, the widest the fit saw: without it a fast finger
    /// stroke (pressure 0.9, curve 2.48) times the speed factor drew blobs of 6 or more times w(0.5).
    public static let brushPen = PressureWidthCurve(
        floor: 0.6, offset: -0.85, exponent: 1.0, lag: 6, startPressure: 1.0, speedKnee: 550, speedSlope: 0.00085,
        startWidth: 0.85, startLength: 3, endWidth: 0.65, endLength: 10, ceiling: 3.0)

    /// Brush pen drawn with a finger (force 0) on the iPad (FACT, measured sheet, page 3): slowly, every
    /// slot draws 0.700 x the slot's width (1.559 / 4.677 / 7.795 units at
    /// 0.3 / 0.9 / 1.5 mm), the same along the whole line; fast, 2.85 times that at most; the last node drops to
    /// about 0.6. Here as width over the brush's w(0.5) (`pressurePenScale`), fed pressure 0: floor and offset are
    /// the slow width, the ceiling the fast one, and the end taper. The builder takes the speed and the start from
    /// `FingerBrush` (screen speed, lags in time, the second sheet); the speed and start fields here are
    /// the first sheet's page-speed reading at 3.7 screen points per unit, kept for `relativeWidths`.
    public static var brushFinger: PressureWidthCurve {
        let slow = 0.70 / SlotWidths.pressurePenScale(.brush)
        return PressureWidthCurve(floor: slow, offset: slow, exponent: 1, lag: 6, startPressure: 1, speedKnee: 54,
                                      speedSlope: (2.85 - 1) / (270 - 54), startWidth: 0.65, startLength: 3.7,
                                      endWidth: 0.62, endLength: 1.5, ceiling: 2.85 * slow, speedLag: 8)
    }

    /// The same model on a page `pageWidth` points wide.
    public func scaled(pageWidth: Double) -> PressureWidthCurve {
        let k = TunedPens.scale(pageWidth: pageWidth)
        var m = self
        m.lag *= k; m.startLength *= k; m.endLength *= k; m.speedKnee *= k; m.speedSlope /= k; m.speedLag *= k
        m.bodyLag *= k; m.tipStartLength *= k; m.tipEndLength *= k
        return m
    }

    /// Steady width over w(0.5) at pressure `p` (no lag, speed or ends).
    public func curve(pressure p: Double) -> Double {
        let c = max(floor, offset + (1 - offset) * pow(max(p, 0) / 0.5, exponent))
        return pressureGain == 1 ? c : max(0.1, 1 + pressureGain * (c - 1))
    }

    /// The model with Tip Sharpness and Pressure Sensitivity (0...1; 0.5, the default the fit was made at,
    /// returns the model unchanged). Pressure Sensitivity scales the curve's swing (`pressureGain`, 0 to 2).
    ///
    /// Tip Sharpness (MODELLED, not measured: no recorded strokes at 0 or 100 exist). The
    /// first version only scaled the fitted tapers: the fountain's start has none (`startWidth` 1) and the brush's
    /// ends are 1.5 to 3 units long, so on Pencil handwriting it changed the last 2 to 4 points and nothing at the
    /// start, so the slider seemed to do nothing. Now, by `u`, the distance from 50%:
    /// - Sharp (above 50%): the fitted model stays as it is, and a sharp nib's entry and exit go on top of it, `u`
    ///   (`reach` of the slider's distance from 50%) of the way from none to Sharp's (`tipStart`, `tipEnd`). The builder opens the stroke's end again at the
    ///   lift so the exit reaches its whole length, and keeps a dot or a tick from vanishing (its dot rule).
    /// - Blunt (below 50%): the fitted tapers fade out (start and end at full width) and the start's pressure is
    ///   at least `u` x 0.7, so a light first touch draws the stroke's width at once.
    /// Every piece grows from exactly the fitted model at 50% and only thins the ends as the value rises.
    /// Lengths are page units: call it before `scaled(pageWidth:)`.
    public func adjusted(tipSharpness t: Double, pressureSensitivity s: Double) -> PressureWidthCurve {
        var m = self
        let t = t.isFinite ? min(max(t, 0), 1) : 0.5, s = s.isFinite ? min(max(s, 0), 1) : 0.5
        if s != 0.5 { m.pressureGain = s / 0.5 }
        if t > 0.5 {
            let u = Self.reach((t - 0.5) / 0.5)
            m.tipSharp = u
            m.tipStartWidth = 1 - (1 - Self.sharpStartWidth) * u
            m.tipStartLength = Self.sharpTipLength
            m.tipEndLength = Self.sharpTipLength
        } else if t < 0.5 {
            let u = Self.reach((0.5 - t) / 0.5)
            m.startWidth = startWidth + (1 - startWidth) * u
            m.endWidth = endWidth + (1 - endWidth) * u
            m.tipBlunt = u
        }
        return m
    }

    /// How far toward Sharp or Blunt a slider distance `x` (0 at 50%, 1 at either end) goes: `1 - (1 - x)^2`, so 25%
    /// and 75% are three quarters of the way and the slider shows its effect early (with a straight mapping 25
    /// and 75 looked like 50 in the pen options sample). 0 at 50%, 1 at the ends, rising all the way.
    static func reach(_ x: Double) -> Double { 1 - (1 - x) * (1 - x) }

    /// A quarter sine from 0 to 1 over 0...1: steep at 0, level at 1.
    static func ease(_ x: Double) -> Double { sin(min(1, max(0, x)) * .pi / 2) }

    /// The Sharp entry's factor at arc length `s` from the start (page units); 1 at 50% and below.
    public func tipStart(arc s: Double) -> Double {
        guard tipStartWidth < 1, tipStartLength > 0 else { return 1 }
        return tipStartWidth + (1 - tipStartWidth) * Self.ease(s / tipStartLength)
    }

    /// The Sharp exit's factor at arc length `d` before the end (page units), `share` of it (the builder's dot
    /// rule); 1 at 50% and below. The builder takes the smaller of this and the fitted end.
    public func tipEnd(distance d: Double, share: Double = 1) -> Double {
        guard tipSharp > 0, tipEndLength > 0, share > 0 else { return 1 }
        return 1 - tipSharp * share * (1 - Self.sharpEndWidth) * (1 - Self.ease(d / tipEndLength))
    }

    public func speedFactor(_ v: Double) -> Double {
        max(0.2, 1 + speedSlope * max(0, v - speedKnee))
    }

    /// Width over w(0.5) at lagged pressure `q` and speed `v`, before the start and end tapers.
    public func body(pressure q: Double, speed v: Double) -> Double {
        min(ceiling, curve(pressure: q) * speedFactor(v))
    }

    /// Width over w(0.5) at every sample of one stroke: `arc` (cumulative length from the start), `pressure`
    /// and `speed`, all the same count.
    public func relativeWidths(arc: [Double], pressure: [Double], speed: [Double]) -> [Double] {
        guard let first = pressure.first, arc.count == pressure.count, speed.count == pressure.count else { return [] }
        let length = arc.last ?? 0
        var q = max(startPressure * first, tipBlunt * Self.bluntStartPressure)
        var v = speedLag > 0 ? 0 : speed[0]
        var out: [Double] = []
        out.reserveCapacity(arc.count)
        for i in arc.indices {
            if i > 0 {
                let step = arc[i] - arc[i - 1]
                let a = lag <= 0 ? 1 : 1 - exp(-step / lag)
                q += a * (pressure[i] - q)
                v = speedLag > 0 ? v + (1 - exp(-step / speedLag)) * (speed[i] - v) : speed[i]
            }
            let s = startWidth + (1 - startWidth) * min(1, arc[i] / startLength)
            let left = max(length - arc[i], 0)
            let e = min(endWidth + (1 - endWidth) * min(1, left / endLength), tipEnd(distance: left))
            out.append(body(pressure: q, speed: v) * s * e * tipStart(arc: arc[i]))
        }
        return out
    }
}

/// The brush drawn with a finger on the iPad, by screen speed (FACT, measured sheets: page 3
/// at 3.65 screen points per unit, page 4 at 0.94 and, after a pinch, 1.67; 400 screen point lines at 200 to 1200
/// screen points per second).
/// The same screen speed draws the same width at every zoom (600 pt/s: r 3.933 at 638 units/s and 3.935 at
/// 360; 1000 pt/s: 7.756 and 7.760), so the speed is the finger's speed on the screen, not on the page.
/// The width rises from 0.65 x the steady width over about 55 ms and follows the speed with a lag of about
/// 20 ms (both in time; fit rms 0.017 of the slow width over 457 nodes of 8 lines).
public enum FingerBrush {
    /// Steady width over the slow width by screen speed (screen points per second), linear between knots,
    /// flat outside them. Below 200 nothing was measured (INFERENCE: flat).
    public static let speedKnots: [(speed: Double, factor: Double)] = [(200, 1), (400, 1.171), (600, 1.442), (1000, 2.845),
                                                                       (1200, 2.85)]
    /// Time constant of the speed lag, seconds (the speed starts at 0).
    public static let speedLag = 0.020
    /// The width at the first node over the steady width, and the time it takes to reach it, seconds.
    public static let startWidth = 0.65
    public static let startTime = 0.055

    public static func factor(screenSpeed v: Double) -> Double {
        guard let first = speedKnots.first, let last = speedKnots.last else { return 1 }
        if v <= first.speed { return first.factor }
        if v >= last.speed { return last.factor }
        for (a, b) in zip(speedKnots, speedKnots.dropFirst()) where v <= b.speed {
            return a.factor + (b.factor - a.factor) * (v - a.speed) / (b.speed - a.speed)
        }
        return last.factor
    }
}

/// A pencil measured from recorded PDF strokes (FACT: one raster image per stroke at about 3 px per page unit,
/// the grain baked in). Constant-pressure lines at the default width; widths in page units. Not the iPad look:
/// at the same 0.90 mm width and force the iPad pencil sheet is about 1.5 times as wide and 2 to 4 times as
/// opaque.
public enum PencilPresets {
    /// Pressure, ink width (alpha integrated across the line), visible width (alpha over 10%), mean opacity.
    public static let constantPressure: [(pressure: Double, ink: Double, visible: Double, opacity: Double)] = [
        (0.1, 0.24, 2.67, 0.115), (0.5, 0.46, 2.67, 0.156), (1.0, 0.74, 3.00, 0.218)]
    /// Column-to-column spread of the ink width (standard deviation over mean) along a steady line.
    public static let grainVariation = 0.39
}

// MARK: Pressure pens in the builder

/// The fitted pressure pens as `StrokeBuilder` profiles. Off by default: only
/// `FilterTuning.tunedFountainPen(pageWidth:)` and `.tunedBrushPen(pageWidth:)` switch them on.
public enum PressurePen: Sendable, Equatable {
    case fountain
    case brush

    /// The width model in page units. The fountain is the pressure fit with the end measured on recorded
    /// Pencil strokes (default settings): the last node is 0.57 to 0.65 of the body and the drop takes about
    /// the last 4 units (FACT); the fit's slow, blob-ended mode is not modelled. The brush: the pressure fit
    /// with the end from the finger sheet.
    public var width: PressureWidthCurve {
        switch self {
        case .fountain:
            var m = PressureWidthCurve.fountainPen
            m.endWidth = 0.6
            m.endLength = 4
            // The start (FACT, measured sheet): the light stroke holds its radius from its first node, no
            // creep; the pressure fit's start (0.65 of the width over 5 units, pressure from 0.9 of the first
            // force) is its slow mode. With UIKit's late force taken (`StrokeBuilder.gnLateForceSamples`) the
            // first node has the real pressure.
            m.startWidth = 1
            m.startPressure = 1
            // The speed term lagged over 30 ms (INFERENCE: no fountain measurement; the finger brush lags its speed
            // about 20 ms). Each step's own speed made the width jump 1.3 times or more between
            // neighbouring samples 58 times in 8 of 9 recorded fast fountain strokes; 20 ms left 4
            // (one speed burst), 30 ms none, and the body's width varies as much (max over min p50 1.89).
            m.speedLagTime = 0.030
            return m
        case .brush:
            // The end (FACT, finger sheet: the last node drops to about 0.62 over about 1.5 units), not the
            // pressure fit's 0.65 over 10: the live open tail tapers too, and over 10 units recorded brush strokes
            // reached 90% of their final width 13.4 screen points (49.5 ms) behind the pen at p95; 7.1 (19.6 ms)
            // with this end and the raw tip (field replay, 26 strokes).
            var m = PressureWidthCurve.brushPen
            m.endWidth = 0.62
            m.endLength = 1.5
            // The body lagged over 6 units (INFERENCE, from recorded handwriting): a fast
            // thick-to-thin brush switch left the ceiling and reached the floor with hard corners, a drop of 14.5
            // units with slope breaks (a kink at a quick pressure switch); the measured drops on fast strokes
            // are S-curves over 22 to 24 units with max slope 0.09 to 0.10 of the drop per unit. With the
            // radius drawn along each quad's B-spline (`sampleQuad`) and this lag: 19.7 to 22.3 units, max slope 0.06
            // to 0.10 (2, 4 and 6 tried: 13.4, 17.3, 19.7 units on the circled stroke).
            m.bodyLag = 6
            return m
        }
    }
}

/// How a UITouch force meets the pressure (0...1) the width models were fitted on (FACT unless marked):
/// - pressure p is force 1.6 p (taps at 0.1 / 0.5 / 1 measured 0.16 / 0.80 / 1.60);
/// - the Pencil's UITouch force runs from 0 to 4.1667 (its maximumPossibleForce);
/// - the fountain's radius stops rising at a ceiling: on recorded hard strokes it sits there for 91% of
///   the nodes where the Pencil force is at its maximum for 76%; by quantile matching the ceiling is reached
///   at force 1.6 to 2.0 (INFERENCE), pressure 1.0 at the low end.
/// So the fitted width models take p = min(force / 1.6, 1).
public enum PenForce {
    public static let forcePerWebPressure = 1.6
    /// UITouch.maximumPossibleForce of the Apple Pencil (FACT: the largest recorded force, 4.1666665).
    public static let maximumPencilForce = 25.0 / 6
    /// Pressure used for input without force (finger, mouse): recorded finger strokes draw at 6.0 units
    /// against the fountain's 6.63 ceiling at the 1.5 mm slot (FACT), about pressure 0.9 (INFERENCE, 0.85...1).
    public static let noForcePressure = 0.9

    /// The fitted pressure (0...1) that a UITouch force corresponds to; force 0 or less: `noForcePressure`.
    public static func pressure(force: Double) -> Double {
        guard force.isFinite, force > 0 else { return noForcePressure }
        return min(force / forcePerWebPressure, 1)
    }
}

/// The fountain pen's flat nib (Tip Flatness). A node has a round radius r plus, unless the tip is Round, a
/// nib angle a and an axis ratio k, and draws an ellipse with semi-axis r along a + pi/2 and
/// k r along a: a stroke moving along a draws the full width, one moving along a + pi/2 draws k of it. The
/// drawn half-width across a stroke moving in direction theta is
/// r sqrt(sin^2(theta - a - pi/2) + k^2 cos^2(theta - a - pi/2)) (FACT: within 0.02 of the recorded outline on
/// lines, 0.06 on rolled strokes). The angle is the Pencil's roll with "React to Pen Rotation" on (it sweeps
/// 2 pi when the Pencil Pro is rolled); input without roll stores pi/6.
public struct FlatNib: Sendable, Equatable {
    /// Minor over major axis.
    public var ratio: Double
    /// Nib angle a, radians (page coordinates, y down).
    public var angle: Double

    public init(flatness: Double, angle: Double = Self.defaultAngle) {
        ratio = Self.ratio(flatness: flatness)
        self.angle = angle.isFinite ? angle : Self.defaultAngle
    }

    /// The nib angle for strokes without roll (finger: 0.5236 rad, FACT).
    public static let defaultAngle = Double.pi / 6

    /// Axis ratio for Tip Flatness 0...1: Round (0) stores no nib (1), 33% stores 0.6, 66% stores 0.3 (measured
    /// sheet), Flat (100%) stores 0.1 (FACT); linear between those knots.
    public static func ratio(flatness f: Double) -> Double {
        let v = f.isFinite ? min(max(f, 0), 1) : 0
        let knots: [(f: Double, k: Double)] = [(0, 1), (1.0 / 3, 0.6), (2.0 / 3, 0.3), (1, 0.1)]
        for (a, b) in zip(knots, knots.dropFirst()) where v <= b.f {
            return a.k + (v - a.f) / (b.f - a.f) * (b.k - a.k)
        }
        return 0.1
    }

    /// Half-width over r for a stroke moving in `direction` (radians); nil: unknown direction, the mean
    /// over directions of the two axes.
    public func widthFactor(direction: Double?) -> Double {
        guard ratio < 1 else { return 1 }
        guard let d = direction, d.isFinite else { return (1 + ratio) / 2 }
        let u = d - angle - .pi / 2
        let s = sin(u), c = cos(u)
        return (s * s + ratio * ratio * c * c).squareRoot()
    }
}

extension StrokeBuilder.FilterTuning {
    /// The fitted fountain pen: the ball pen's centre-line shaping plus the fountain's width (force through
    /// `PenForce`, the flat nib from `style.feel?.tipFlatness`, default 33%). `style.width` is the width
    /// at pressure 0.5 in page points. The `standard` tuning stays the default.
    /// The fountain and the brush end at the filtered point (`PredictionAnchor.line`): the raw tip's last
    /// control moved up to 10 page pt toward the pen at the lift and drew a stretched tapered tail (p50 3.3 to
    /// 8.0 screen pt, max 11, on recorded strokes).
    public static func tunedFountainPen(pageWidth: Double = 612) -> StrokeBuilder.FilterTuning {
        var t = tunedBallPen(pageWidth: pageWidth)
        t.tunedPen = .fountain
        t.predictionAnchor = .line
        t.tipTail = .arc
        return t
    }

    /// The fitted brush pen (the pressure fit; a round nib).
    /// `screenScale`: screen points per page point while the stroke is drawn (a finger brush stroke's width
    /// follows its screen speed, `FingerBrush`); nil reads as 1.
    public static func tunedBrushPen(pageWidth: Double = 612, screenScale: Double? = nil) -> StrokeBuilder.FilterTuning {
        var t = tunedBallPen(pageWidth: pageWidth)
        t.tunedPen = .brush
        t.screenScale = screenScale
        t.predictionAnchor = .line
        t.tipTail = .arc
        return t
    }
}
