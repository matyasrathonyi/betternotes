import Foundation
import CoreGraphics

// Accessories: the pure rules behind the zoom window, the ruler, the time keeper and
// presentation mode. The views live in App/Accessories; everything here is host-tested.

// MARK: Zoom window

/// Where the zoom window's box sits on a page and how it moves.
/// All values are page points. The box keeps the aspect of the pane's writing area.
public struct ZoomBox: Equatable, Sendable {
    public var pageSize: CGSize
    public var frame: CGRect
    /// Left margin: where `newLine` puts the box, moved by indent and outdent.
    public var leftMargin: CGFloat
    /// Right margin, measured from the right edge of the page: auto advance and the right arrow
    /// start a new line instead of passing it.
    public var rightMargin: CGFloat
    /// `Zoom Window Return Height`: how far a new line moves down. Nil moves by the box height.
    public var returnHeight: CGFloat?

    /// The right part of the box (a fraction of its width) where a finished stroke advances it.
    public static let advanceZone: CGFloat = 0.25
    /// After an advance, the last ink sits this far into the box (a fraction of its width).
    public static let advanceLead: CGFloat = 0.12
    /// The arrows move the box by this fraction of its width.
    public static let arrowStep: CGFloat = 0.75
    /// Indent and outdent move the left margin by this fraction of the box width.
    public static let indentStep: CGFloat = 0.25
    public static let minWidth: CGFloat = 40
    public static let defaultMargin: CGFloat = 24
    /// The box is a share of the PAGE, 36.0 % of its width, whatever the zoom. Sized in
    /// screen points, on a zoomed-in page the pane magnified less than one ruled line into an empty dark band.
    public static let defaultWidthFraction: CGFloat = 0.360

    /// The opening width in page points: the page share, at most `maxShare` of what is on screen.
    public static func defaultWidth(pageWidth: CGFloat, visibleWidth: CGFloat? = nil, maxShare: CGFloat = 0.6) -> CGFloat {
        var w = pageWidth * defaultWidthFraction
        if let v = visibleWidth, v > 0 { w = min(w, v * maxShare) }
        return min(max(w, minWidth), max(minWidth, pageWidth))
    }

    public init(pageSize: CGSize, frame: CGRect, leftMargin: CGFloat? = nil, rightMargin: CGFloat? = nil,
                returnHeight: CGFloat? = nil) {
        self.pageSize = pageSize
        self.frame = frame
        let m = min(Self.defaultMargin, pageSize.width / 10)
        self.leftMargin = leftMargin ?? m
        self.rightMargin = rightMargin ?? m
        self.returnHeight = returnHeight
        clamp()
    }

    /// A box of `width` (page points) with the pane's aspect (height / width), its left side a
    /// little before `point`, vertically centred on it (long press > Zoom).
    public static func around(_ point: CGPoint, pageSize: CGSize, width: CGFloat, aspect: CGFloat,
                              returnHeight: CGFloat? = nil) -> ZoomBox {
        let w = min(max(width, minWidth), pageSize.width)
        let h = w * aspect
        let frame = CGRect(x: point.x - w * advanceLead, y: point.y - h / 2, width: w, height: h)
        return ZoomBox(pageSize: pageSize, frame: frame, returnHeight: returnHeight)
    }

    /// The right limit for the box's right side.
    public var rightLimit: CGFloat { max(leftMargin + frame.width, pageSize.width - rightMargin) }

    /// Keeps the box on the page and between the margins where it fits.
    public mutating func clamp() {
        frame.size.width = min(max(frame.width, Self.minWidth), pageSize.width)
        frame.size.height = min(frame.height, pageSize.height)
        leftMargin = min(max(0, leftMargin), max(0, pageSize.width - frame.width))
        rightMargin = min(max(0, rightMargin), max(0, pageSize.width - leftMargin - frame.width))
        frame.origin.x = min(max(frame.minX, 0), pageSize.width - frame.width)
        frame.origin.y = min(max(frame.minY, 0), max(0, pageSize.height - frame.height))
    }

    public mutating func move(to origin: CGPoint) {
        frame.origin = origin
        clamp()
    }

    /// Resizes from the bottom right handle, keeping the top left corner and the aspect.
    public mutating func resize(width: CGFloat, aspect: CGFloat) {
        frame.size = CGSize(width: width, height: width * aspect)
        clamp()
    }

    /// The pane's writing area changed shape: the box keeps its width and takes the new aspect.
    public mutating func setAspect(_ aspect: CGFloat) {
        frame.size.height = frame.width * aspect
        clamp()
    }

    /// `arrow square right`: on along the line; past the right margin it starts a new line.
    public mutating func moveRight() {
        if frame.maxX >= rightLimit - 0.5 { return newLine() }
        frame.origin.x = min(frame.minX + frame.width * Self.arrowStep, rightLimit - frame.width)
        clamp()
    }

    /// `arrow square left`: back along the line, not past the left margin; at the margin it goes
    /// to the end of the previous line.
    public mutating func moveLeft() {
        if frame.minX <= leftMargin + 0.5 {
            frame.origin.y -= lineHeight
            frame.origin.x = rightLimit - frame.width
        } else {
            frame.origin.x = max(frame.minX - frame.width * Self.arrowStep, leftMargin)
        }
        clamp()
    }

    /// `arrow square enter`: to the left margin, one line down.
    public mutating func newLine() {
        frame.origin.x = leftMargin
        frame.origin.y += lineHeight
        clamp()
    }

    public var lineHeight: CGFloat { returnHeight.map { max(1, $0) } ?? frame.height }

    /// `reposition textbox right` (indent): the left margin and the box move right.
    public mutating func indent() {
        leftMargin += frame.width * Self.indentStep
        clamp()
        frame.origin.x = max(frame.minX, leftMargin)
        clamp()
    }

    /// `reposition textbox left` (outdent): the left margin and the box move left.
    public mutating func outdent() {
        let wasAtMargin = frame.minX <= leftMargin + 0.5
        leftMargin -= frame.width * Self.indentStep
        clamp()
        if wasAtMargin { frame.origin.x = leftMargin }
        clamp()
    }

    /// Auto Advance: a stroke that ended with its right side at `strokeMaxX` (page points) in the
    /// right part of the box moves the box on, so the ink sits near its left side. Returns true when
    /// the box moved.
    @discardableResult
    public mutating func advance(afterStrokeEndingAt strokeMaxX: CGFloat) -> Bool {
        guard strokeMaxX > frame.maxX - frame.width * Self.advanceZone else { return false }
        let target = strokeMaxX - frame.width * Self.advanceLead
        if target + frame.width > rightLimit + 0.5 {
            newLine()
        } else {
            frame.origin.x = target
            clamp()
        }
        return true
    }
}

// MARK: Ruler

/// The ruler across the screen: a 128 pt band with ticks on both
/// edges, counting out from 0 at its centre in page centimetres (or inches) at the current zoom.
public struct RulerGeometry: Equatable, Sendable {
    public enum Units: String, Codable, Sendable { case centimeters, inches }
    public enum Edge: Sendable, Equatable { case top, bottom }

    /// Centre of the band in screen (view) points.
    public var center: CGPoint
    /// Rotation, degrees, counterclockwise on screen (30 rises to the right).
    public var angle: Double
    public var thickness: CGFloat

    public static let defaultThickness: CGFloat = 128
    /// Strokes that start this far outside an edge still snap to it.
    public static let snapMargin: CGFloat = 28

    public init(center: CGPoint, angle: Double = 0, thickness: CGFloat = RulerGeometry.defaultThickness) {
        self.center = center
        self.angle = angle
        self.thickness = thickness
    }

    /// Unit vector along the ruler (screen y grows downwards, so a positive angle rises to the right).
    public var direction: CGVector {
        let r = angle * .pi / 180
        return CGVector(dx: cos(r), dy: -sin(r))
    }

    /// Unit normal pointing to the bottom edge.
    public var normal: CGVector {
        let d = direction
        return CGVector(dx: -d.dy, dy: d.dx)
    }

    /// Signed distance of `p` from the centre line (positive towards the bottom edge).
    public func offset(of p: CGPoint) -> CGFloat {
        let n = normal
        return (p.x - center.x) * n.dx + (p.y - center.y) * n.dy
    }

    /// Distance of `p` along the ruler from the centre (positive to the right).
    public func along(_ p: CGPoint) -> CGFloat {
        let d = direction
        return (p.x - center.x) * d.dx + (p.y - center.y) * d.dy
    }

    public func contains(_ p: CGPoint, margin: CGFloat = 0) -> Bool {
        abs(offset(of: p)) <= thickness / 2 + margin
    }

    /// The edge a stroke starting at `p` snaps to (the nearer one), or nil when it starts too far away.
    public func snapEdge(for p: CGPoint, margin: CGFloat = RulerGeometry.snapMargin) -> Edge? {
        guard contains(p, margin: margin) else { return nil }
        return offset(of: p) >= 0 ? .bottom : .top
    }

    /// `p` moved onto `edge`, keeping its position along the ruler. `inset` keeps the ink just
    /// outside the band (half the line width).
    public func project(_ p: CGPoint, onto edge: Edge, inset: CGFloat = 0) -> CGPoint {
        let s = along(p)
        let o = (thickness / 2 + inset) * (edge == .bottom ? 1 : -1)
        let d = direction, n = normal
        return CGPoint(x: center.x + d.dx * s + n.dx * o, y: center.y + d.dy * s + n.dy * o)
    }

    /// Page points per inch on the ruler: 72 x 1.347, not 72.
    public static let pagePointsPerInch: CGFloat = 72 * 1.347

    /// Screen points per unit (one centimetre or inch of page at `zoom` screen points per page point).
    public static func pointsPerUnit(_ units: Units, zoom: CGFloat) -> CGFloat {
        (units == .centimeters ? pagePointsPerInch / 2.54 : pagePointsPerInch) * zoom
    }

    /// Ticks per unit: half centimetres, or eighths of an inch.
    public static func ticksPerUnit(_ units: Units) -> Int { units == .centimeters ? 2 : 8 }

    /// Every `labelEvery` units carries a number (5 cm, 1 in).
    public static func labelEvery(_ units: Units) -> Int { units == .centimeters ? 5 : 1 }

    /// Tick length class for tick `i` (counted from 0 at the centre): 0 the zero mark, 1 a whole
    /// unit, 2 a half unit (inches: half inch), 3 the rest.
    public static func tickClass(_ i: Int, units: Units) -> Int {
        if i == 0 { return 0 }
        let per = ticksPerUnit(units)
        if i % per == 0 { return 1 }
        if i % (per / 2) == 0 { return 2 }
        return 3
    }

    /// An angle typed in `Set a new angle`: degrees, wrapped into -180 ... 180. Nil if not a number.
    public static func parseAngle(_ text: String) -> Double? {
        let t = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "°", with: "")
            .replacingOccurrences(of: ",", with: ".")
        guard let v = Double(t), v.isFinite else { return nil }
        var a = v.truncatingRemainder(dividingBy: 360)
        if a > 180 { a -= 360 }
        if a <= -180 { a += 360 }
        return a
    }

    /// While rotating with two fingers, angles within 2 degrees of a multiple of 15 snap to it.
    /// The angle dial shows the line's angle in 0 to 179 (a ruler tilted 25 degrees clockwise reads 155,
    /// a flat one 0).
    public var displayAngle: Int {
        let a = Int(angle.rounded()) % 180
        return (a + 180) % 180
    }

    /// Two fingers turn the ruler 1:1 around their midpoint, not around its own
    /// centre. `start` is the ruler when the fingers landed, `pivot` their midpoint then, `degrees`
    /// the turn since (counterclockwise positive, as `angle`), `translation` how far the midpoint moved.
    public static func turned(_ start: RulerGeometry, by degrees: Double, around pivot: CGPoint,
                              translation: CGVector = .zero) -> RulerGeometry {
        var g = start
        let r = -degrees * .pi / 180 // screen y grows downwards
        let dx = start.center.x - pivot.x, dy = start.center.y - pivot.y
        g.center = CGPoint(x: pivot.x + dx * cos(r) - dy * sin(r) + translation.dx,
                           y: pivot.y + dx * sin(r) + dy * cos(r) + translation.dy)
        g.angle = start.angle + degrees
        return g
    }

    public static func snappedRotation(_ degrees: Double) -> Double {
        let nearest = (degrees / 15).rounded() * 15
        return abs(nearest - degrees) <= 2 ? nearest : degrees
    }
}

// MARK: Time keeper

/// The time keeper's clock (green play, `+1 min`, `Timer 05:00`, close). Times are
/// seconds; `now` comes from the caller so it tests without waiting.
public struct TimeKeeperClock: Equatable, Sendable {
    public enum Mode: String, Codable, Sendable, CaseIterable { case timer, stopwatch }
    public enum Phase: String, Codable, Sendable { case focus, rest }

    public var mode: Mode
    /// Timer length (My Modes > Duration) and break length (Break Time); 0 means no break.
    public var duration: TimeInterval
    public var breakDuration: TimeInterval
    public var skipBreak: Bool
    public private(set) var phase: Phase = .focus
    /// Seconds counted before the current run started.
    public private(set) var banked: TimeInterval = 0
    /// Extra seconds `+1 min` added to this countdown.
    public private(set) var added: TimeInterval = 0
    /// Start of the current run; nil while paused or stopped.
    public private(set) var runningSince: TimeInterval?
    public private(set) var laps: [TimeInterval] = []

    public init(mode: Mode = .timer, duration: TimeInterval = 5 * 60, breakDuration: TimeInterval = 0,
                skipBreak: Bool = false) {
        self.mode = mode
        self.duration = duration
        self.breakDuration = breakDuration
        self.skipBreak = skipBreak
    }

    public var isRunning: Bool { runningSince != nil }

    public func elapsed(at now: TimeInterval) -> TimeInterval {
        banked + (runningSince.map { max(0, now - $0) } ?? 0)
    }

    /// Length of the countdown in progress (focus or break), with the added minutes.
    public var countdownLength: TimeInterval { (phase == .focus ? duration : breakDuration) + added }

    /// What the tile shows: time left for the timer, time counted for the stopwatch.
    public func display(at now: TimeInterval) -> TimeInterval {
        switch mode {
        case .timer: max(0, countdownLength - elapsed(at: now))
        case .stopwatch: elapsed(at: now)
        }
    }

    public func isFinished(at now: TimeInterval) -> Bool {
        mode == .timer && elapsed(at: now) >= countdownLength
    }

    public mutating func start(at now: TimeInterval) {
        guard runningSince == nil else { return }
        if isFinished(at: now) { reset() }
        runningSince = now
    }

    public mutating func pause(at now: TimeInterval) {
        guard let since = runningSince else { return }
        banked += max(0, now - since)
        runningSince = nil
    }

    public mutating func toggle(at now: TimeInterval) {
        if isRunning { pause(at: now) } else { start(at: now) }
    }

    /// `+1 min`: one more minute on the countdown (the stopwatch ignores it).
    public mutating func addMinute() {
        guard mode == .timer else { return }
        added += 60
    }

    public mutating func lap(at now: TimeInterval) {
        guard mode == .stopwatch, isRunning else { return }
        let total = elapsed(at: now)
        laps.append(total - laps.reduce(0, +))
    }

    public mutating func reset() {
        banked = 0
        added = 0
        runningSince = nil
        laps = []
        phase = .focus
    }

    /// One mode's count: what `setMode` puts aside and brings back.
    private struct Run: Equatable, Sendable {
        var phase: Phase
        var banked: TimeInterval
        var added: TimeInterval
        var runningSince: TimeInterval?
        var laps: [TimeInterval]
    }

    /// The other mode's count, kept while this one shows. A running timer keeps
    /// running while the Stopwatch is viewed (it was thrown away before).
    private var parked: [Mode: Run] = [:]

    private var run: Run {
        get { Run(phase: phase, banked: banked, added: added, runningSince: runningSince, laps: laps) }
        set {
            phase = newValue.phase
            banked = newValue.banked
            added = newValue.added
            runningSince = newValue.runningSince
            laps = newValue.laps
        }
    }

    public mutating func setMode(_ m: Mode) {
        guard m != mode else { return }
        parked[mode] = run
        mode = m
        if let r = parked.removeValue(forKey: m) { run = r } else { reset() }
    }

    /// The timer counts on while the Stopwatch shows.
    public var isParkedTimerRunning: Bool { mode != .timer && parked[.timer]?.runningSince != nil }

    /// Closing the Time Keeper or leaving the app pauses the timer kept aside too.
    public mutating func pauseParkedTimer(at now: TimeInterval) {
        guard var r = parked[.timer], let since = r.runningSince else { return }
        r.banked += max(0, now - since)
        r.runningSince = nil
        parked[.timer] = r
    }

    /// The timer kept aside reached zero while the Stopwatch shows: it finishes as it would on screen
    /// (into its break, or stopped). Returns the phase that finished.
    @discardableResult
    public mutating func finishParkedTimer(at now: TimeInterval) -> Phase? {
        guard mode != .timer, let r = parked[.timer], r.runningSince != nil else { return nil }
        var timer = self
        timer.parked = [:]
        timer.mode = .timer
        timer.run = r
        guard let done = timer.finish(at: now) else { return nil }
        parked[.timer] = timer.run
        return done
    }

    /// The countdown reached zero: a focus phase rolls into its break (unless Skip Break or no
    /// break time), a break rolls back to a stopped focus timer. Returns the phase that finished.
    @discardableResult
    public mutating func finish(at now: TimeInterval) -> Phase? {
        guard isFinished(at: now) else { return nil }
        let done = phase
        banked = 0
        added = 0
        if phase == .focus, breakDuration > 0, !skipBreak {
            phase = .rest
            runningSince = now
        } else {
            phase = .focus
            runningSince = nil
        }
        return done
    }

    /// `05:00`, `59:59`, `1:05:00`.
    public static func format(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded(.up))
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%02d:%02d", m, sec)
    }

    /// Stopwatch laps: `00:12.34`.
    public static func formatLap(_ seconds: TimeInterval) -> String {
        let cs = Int((seconds * 100).rounded(.down))
        return String(format: "%02d:%02d.%02d", cs / 6000, (cs / 100) % 60, cs % 100)
    }
}

// MARK: Presentation mode

/// Share > Present on a Display: what an external display shows. The raw values are stored
/// (`presentation.mode`) and keep their first names.
public enum PresentationMode: String, Codable, Sendable, CaseIterable {
    case mirrorEntireScreen, mirrorPresenterPage, mirrorFullPage

    public static let `default` = PresentationMode.mirrorPresenterPage

    public var title: String {
        switch self {
        case .mirrorEntireScreen: "Whole Screen"
        case .mirrorPresenterPage: "Your View"
        case .mirrorFullPage: "Full Page"
        }
    }

    public var subtitle: String {
        switch self {
        case .mirrorEntireScreen: "Everything, tools too"
        case .mirrorPresenterPage: "Your page and zoom, no tools"
        case .mirrorFullPage: "The whole page, no tools or zoom"
        }
    }

    /// The app draws the audience view itself (otherwise the system mirrors the screen).
    public var drawsOwnView: Bool { self != .mirrorEntireScreen }
    /// The audience follows the presenter's zoom and scroll.
    public var followsZoom: Bool { self == .mirrorPresenterPage }
}

/// Fits `visible` (presenter content rect) into `target` (audience bounds), centred, keeping the
/// aspect. Returns the scale and the offset to apply to content coordinates.
public func presentationFit(visible: CGRect, into target: CGSize) -> (scale: CGFloat, offset: CGPoint) {
    guard visible.width > 0, visible.height > 0, target.width > 0, target.height > 0 else { return (1, .zero) }
    let s = min(target.width / visible.width, target.height / visible.height)
    let x = (target.width - visible.width * s) / 2 - visible.minX * s
    let y = (target.height - visible.height * s) / 2 - visible.minY * s
    return (s, CGPoint(x: x, y: y))
}
