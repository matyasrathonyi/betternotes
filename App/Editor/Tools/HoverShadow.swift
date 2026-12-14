import UIKit
import UIKit.UIGestureRecognizerSubclass
import NibEditing
import NibStroke

/// Nib's own hover shadow: while an Apple Pencil hovers over a page and the current tool
/// draws through Nib's engine, the tool's nib (`HoverNib`, its shape, size and colour: a round
/// dot for the ball pen, brush, highlighter and pencil, the fountain's flat ellipse at its angle, a ring as
/// wide as the eraser) sits under the tip and fades as the Pencil rises. It is a Core Animation layer in the page canvas, never part of the Metal surface, so hovering
/// presents no ink frame (detector D13).
///
/// Settings > Document Editing > Show Hover Shadow (`EditorPreferences.showsHoverPreview`, default on)
/// turns it off live: every hover event reads the setting. Tools that still draw with PencilKit get
/// PencilKit's own preview and tool shadow, which follow the system setting (Settings > Apple Pencil >
/// Show Hover Tool Preview). PencilKit has no API to turn them off, so `applySystemHover` switches PencilKit's hover recognisers on the canvas: off on
/// engine pages (Nib's shadow takes their place, never two at once) and everywhere while the setting is
/// off. Nib's own recognisers are told apart by their name prefix `nib.`. (Since stage 5f no canvas is without Nib's
/// shadow: the board and its Zoom Window pane have it too.)
///
/// Nib's dot also needs the system's Show Hover Tool Preview (`UIPencilInteraction.prefersHoverToolPreview`,
/// Apple's rule for hover previews; PencilKit's own preview follows it too).
@MainActor
protocol HoverShadowHost: AnyObject {
    /// The current tool's look while it draws through the engine; nil when it does not (no shadow).
    var hoverShadowLook: HoverShadow.Look? { get }
    /// The current tool's silhouette for its tool shadow (`ToolShadow.swift`); nil for none.
    var toolShadowSilhouette: ToolSilhouette? { get }
}

@MainActor
final class HoverShadow: NSObject {
    /// What the shadow shows: the tool's nib (shape and size in page points) and the colour it draws.
    struct Look: Equatable {
        var nib: HoverNib
        var color: UIColor
        var width: CGFloat { CGFloat(nib.width) }
    }

    /// The look of the editor this canvas is in (the first `HoverShadowHost` up the responder chain), so
    /// two windows with different tools each show their own.
    var look: Look? { host?.hoverShadowLook }

    /// The tool shadow's silhouette for the editor's tool.
    var silhouette: ToolSilhouette? { host?.toolShadowSilhouette }

    private var host: HoverShadowHost? {
        var r: UIResponder? = canvas
        while let x = r {
            if let host = x as? HoverShadowHost { return host }
            r = x.next
        }
        return nil
    }

    /// The setting or a tool changed, or a canvas changed hands: every canvas re-applies it. A shadow on
    /// screen takes the new tool's look at once (a tool, colour or size picked while the Pencil hovers).
    static func applyAll() {
        for h in all.allObjects {
            if !isOn { h.hide() } else { h.refresh() }
            h.applySystemHover()
        }
    }

    /// Shows the shadow when the setting is on (read live).
    static var isOn: Bool { EditorPreferences.current.showsHoverPreview }

    /// The system's Show Hover Tool Preview (Settings > Apple Pencil). DEBUG `-NibHoverSystemPreview YES`
    /// stands in for it on the simulator, which reports it off.
    static var systemAllows: Bool {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "NibHoverSystemPreview") { return true }
        #endif
        return UIPencilInteraction.prefersHoverToolPreview
    }

    /// Shown count for the test hooks (a hover is never sent by WDA or XCUITest; tests drive `show`).
    private(set) static var shownCount = 0
    private static let all = NSHashTable<HoverShadow>.weakObjects()

    /// Peak opacity at the glass; the shadow fades to `minAlpha` at the top of the hover range.
    static let maxAlpha: CGFloat = 0.6
    static let minAlpha: CGFloat = 0.2
    /// Smallest diameter on screen, so a fine pen still shows a point. At 2.5 pt the thin ball pen's dot
    /// was 5 px and faint, practically invisible on the iPad, so the dot is
    /// at least 5 pt and a little darker at the top.
    static let minDiameter: CGFloat = 5

    private weak var canvas: (any InkCanvasGeometry)?
    /// True while this canvas's engine input takes the pen (an engine tool on a writable page).
    var takesEngineInk: () -> Bool = { true }
    /// Keeps the observation of the canvas's engine input switch alive.
    var engineObservation: NSKeyValueObservation?
    let dot = CAShapeLayer()
    /// The tool's own shadow, under the dot (`ToolShadow.swift`).
    let toolShadow = ToolShadowLayer()
    private(set) lazy var recognizer: UIHoverGestureRecognizer = {
        let g = UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:)))
        g.name = "nib.hover.shadow"
        g.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        g.cancelsTouchesInView = false
        g.delaysTouchesEnded = false
        return g
    }()

    init(canvas: any InkCanvasGeometry) {
        self.canvas = canvas
        super.init()
        dot.isHidden = true
        dot.zPosition = 1000
        dot.lineWidth = 0.5
        dot.actions = ["position": NSNull(), "path": NSNull(), "opacity": NSNull(), "hidden": NSNull(),
                       "fillColor": NSNull(), "strokeColor": NSNull(), "bounds": NSNull()]
        canvas.layer.addSublayer(toolShadow.layer)
        canvas.layer.addSublayer(dot)
        canvas.addGestureRecognizer(recognizer)
        // Any touch on the canvas hides the dot at once, whatever takes it (Nib Ink's input, PencilKit,
        // the eraser, a finger): the hover recogniser sends nothing while the Pencil touches and no end at
        // contact, so the dot stayed parked at the pen-down point for the whole
        // stroke.
        wire(contact)
        canvas.addGestureRecognizer(contact)
        Self.all.add(self)
        Self.observeSettings()
    }

    /// Settings > Show Hover Shadow switched while a notebook is open: applied at once.
    private static var observing = false
    private static func observeSettings() {
        guard !observing else { return }
        observing = true
        var last = isOn
        #if NIB_INK
        InkFieldRecorder.event("hoverShadow", ["on": isOn, "system": systemAllows, "source": "launch"])
        #endif
        NotificationCenter.default.addObserver(forName: EditorPreferences.didChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                guard isOn != last else { return }
                last = isOn
                applyAll()
                #if NIB_INK
                InkFieldRecorder.event("hoverShadow", ["on": isOn, "source": "settings"])
                #endif
            }
        }
    }

    @objc private func hovered(_ g: UIHoverGestureRecognizer) {
        // A page that changed hands since the last hover (tool, read only, setting): PencilKit's preview
        // follows before anything shows.
        if g.state == .began {
            applySystemHover()
            hover = .init()
        }
        // While the Pencil (or a finger) touches the page nothing shows: hover may still report at the
        // glass during contact (the preview stayed while writing).
        if let canvas, g.state == .began || g.state == .changed {
            hoverSample(at: g.location(in: canvas), zOffset: g.zOffset, roll: Double(g.rollAngle),
                        azimuth: g.azimuthAngle(in: canvas), altitude: g.altitudeAngle)
        } else {
            hoverEnded()
        }
        switch g.state {
        case .began: log("began", g)
        case .ended, .cancelled, .failed: log("ended", g)
        default: break
        }
    }

    private let contact = HoverContactWatcher()
    private var otherWatchers: [HoverContactWatcher] = []

    private func wire(_ w: HoverContactWatcher) {
        w.onBegan = { [weak self] type in self?.contactBegan(type) }
        w.onEnded = { [weak self] in self?.contactEnded() }
        w.onMoved = { [weak self] p in self?.sampleDuringContact(p) }
        // The Pencil on the glass: its tool shadow stays and follows the tip, so it does not
        // disappear while writing.
        w.onPen = { [weak self] phase, sample in self?.penContact(phase, sample) }
    }

    /// Touches on `view` count as touches on this canvas too: the page's selection overlay takes them in the lasso,
    /// text, shape and sticky note modes and over a held selection, so the shadow follows a lasso or a dragged
    /// selection as it follows ink (points in the canvas's coordinates).
    func watchContacts(on view: UIView) {
        let w = HoverContactWatcher()
        w.space = canvas
        wire(w)
        view.addGestureRecognizer(w)
        otherWatchers.append(w)
    }

    /// One hover sample: the dot shows there unless a touch is down or the tool draws with PencilKit; the tool's
    /// shadow shows unless PencilKit casts its own (while the Pencil touches, its touch places the shadow instead).
    func hoverSample(at point: CGPoint, zOffset: CGFloat, roll: Double? = nil,
                     azimuth: CGFloat = PencilPose.restAzimuth, altitude: CGFloat = PencilPose.restAltitude) {
        guard let canvas else { return }
        let pose = PencilPose(point: point, z: zOffset, roll: roll, azimuth: azimuth, altitude: altitude)
        if inContact {
            // The dot hides while anything touches; the tool shadow follows the Pencil's touch (`penContact`), and
            // hides under a finger.
            hover.duringContact += 1
            hideDot()
            if !penDown { toolShadow.hide() }
            return
        }
        lastPose = pose
        #if DEBUG
        let handover = pendingHide && toolShadow.isShowing ? toolShadow.layer.position : nil
        #endif
        // A hover sample after the Pencil lifted takes the shadow over from the touch.
        cancelPendingHide()
        if showsNibLook() {
            show(at: point, zOffset: zOffset, zoom: canvas.zoomScale, roll: roll)
            if isShowing { hover.shown += 1 } else { hover.notShown += 1 }
        } else {
            hideDot()
        }
        placeToolShadow(pose)
        if toolShadow.isShowing { hover.toolShadowShown += 1 }
        #if DEBUG
        if let handover { Self.trace.liftJump = max(Self.trace.liftJump, Self.distance(handover, toolShadow.layer.position)); Self.trace.lifts += 1 }
        #endif
    }

    /// The hover ended. Near the glass this is usually the Pencil landing (the touch may come a moment later), so
    /// the tool shadow waits `landGrace` for it instead of blinking off; higher up (leaving the range) it goes.
    private func hoverEnded() {
        hideDot()
        if penDown { return }
        if toolShadow.isShowing, let z = lastPose?.z, z < Self.landHeight {
            scheduleShadowHide(after: Self.landGrace)
        } else {
            toolShadow.hide()
        }
    }

    // MARK: Contact (the Pencil on the glass)

    /// Seconds the tool shadow waits at a landing for the touch, and after a lift for the next hover sample (the
    /// Pencil still in range), before it hides. Within them the shadow hands over from hover to touch and back in
    /// place, with no gap; past them the Pencil left (lifted out of range, or a hover end that was no landing).
    static let landGrace = 0.12
    static var liftGrace: Double {
        #if DEBUG
        if let liftGraceOverride { return liftGraceOverride }
        #endif
        return 0.15
    }
    #if DEBUG
    /// UI tests (`hover grace <s>`): the next DEBUG hover command comes long after a real Pencil's next hover sample.
    static var liftGraceOverride: Double?
    #endif
    /// A hover ending below this zOffset counts as a landing.
    static let landHeight: CGFloat = 0.2

    /// Whether the tool shadow stays while the Pencil touches. `-NibToolShadowContact NO` (every build, the field
    /// install too) hides it at contact as before, for paired latency runs on the iPad in one build. The field log's
    /// `firstStroke` event and the `launch` perf event say which ran (`shadowContact`).
    nonisolated static let shadowAtContact: Bool = {
        guard UserDefaults.standard.object(forKey: "NibToolShadowContact") != nil else { return true }
        return UserDefaults.standard.bool(forKey: "NibToolShadowContact")
    }()

    /// The Pencil is on the glass on this canvas (its touch drives the tool shadow).
    private(set) var penDown = false
    private var hideToken = 0
    private var pendingHide = false

    private func scheduleShadowHide(after seconds: Double) {
        hideToken += 1
        pendingHide = true
        let token = hideToken
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.hideToken == token, !self.penDown else { return }
                self.pendingHide = false
                self.toolShadow.hide()
            }
        }
    }

    private func cancelPendingHide() {
        guard pendingHide else { return }
        hideToken += 1
        pendingHide = false
    }

    /// The Pencil's touch (`HoverContactWatcher`): the tool shadow continues from the same pose data at height zero
    /// (crispest, darkest, anchored at the contact point) and follows every touch event. After the lift it stays where
    /// the tip left the glass until the next hover sample takes over.
    ///
    /// Cheap on the ink path: a touch only moves and turns the shadow's cached bitmap (a new outline, needed every 1.5
    /// degrees of tilt, is built off the main thread: `ToolShadowLayer.show(contact:)`). The move commits with the same
    /// Core Animation transaction as the ink's frame for that touch (Nib's ink presents with the transaction).
    func penContact(_ phase: UITouch.Phase, _ s: HoverContactWatcher.PenSample) {
        switch phase {
        case .began:
            penDown = true
            cancelPendingHide()
            hideDot()
            guard Self.shadowAtContact else { return toolShadow.hide() }
            #if DEBUG
            let before = toolShadow.isShowing ? toolShadow.layer.position : nil
            #endif
            placeContact(s)
            #if DEBUG
            if let before { Self.trace.landJump = max(Self.trace.landJump, Self.distance(before, toolShadow.layer.position)); Self.trace.lands += 1 }
            #endif
        case .moved:
            guard penDown, Self.shadowAtContact else { return }
            placeContact(s)
        default:
            guard penDown else { return }
            penDown = false
            guard Self.shadowAtContact, toolShadow.isShowing else { return toolShadow.hide() }
            placeContact(s)
            scheduleShadowHide(after: Self.liftGrace)
        }
        #if NIB_INK
        if phase != .moved {
            InkFieldRecorder.event("toolShadow", ["phase": phase == .began ? "land" : phase == .ended ? "lift" : "cancel",
                                                  "showing": toolShadow.isShowing, "tool": silhouette?.rawValue ?? "none"])
        }
        #endif
    }

    private func placeContact(_ s: HoverContactWatcher.PenSample) {
        #if DEBUG
        let t0 = CACurrentMediaTime()
        #endif
        var azimuth = s.azimuth, altitude = s.altitude, roll = s.roll
        #if DEBUG
        // A finger standing in for the Pencil (simulator tests) has no tilt: the last hover's angles carry on.
        if s.standIn {
            let p = lastPose ?? PencilPose(point: s.point, z: 0, roll: nil, azimuth: PencilPose.restAzimuth, altitude: PencilPose.restAltitude)
            azimuth = p.azimuth; altitude = p.altitude; roll = p.roll
        }
        #endif
        let pose = PencilPose(point: s.point, z: 0, roll: roll, azimuth: azimuth, altitude: altitude)
        lastPose = pose
        placeToolShadow(pose, contact: true)
        #if DEBUG
        Self.contactTouch = s.touchTime
        var t = Self.trace
        t.samples += 1
        if toolShadow.isShowing { t.shown += 1 }
        let ms = (CACurrentMediaTime() - t0) * 1000
        t.totalMs += ms
        t.maxMs = max(t.maxMs, ms)
        Self.trace = t
        #endif
    }

    #if DEBUG
    /// Test hooks for the contact shadow: samples placed during contact and how many left it showing, main-thread time
    /// per sample, the largest move at a landing and at a lift handover (points), and input ink frames rendered with
    /// newer input than the shadow had placed (`behind`).
    struct ContactTrace {
        var samples = 0, shown = 0, totalMs = 0.0, maxMs = 0.0
        var lands = 0, landJump: CGFloat = 0, lifts = 0, liftJump: CGFloat = 0
        var inkFrames = 0, behind = 0
    }
    static var trace = ContactTrace()
    /// The newest touch time the contact shadow placed (0 when no Pencil is down).
    static var contactTouch: TimeInterval = 0
    static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

    /// An input ink frame is being rendered with input up to `newestTouch`: is the shadow placed for that input by the
    /// time this run loop turn's Core Animation transaction commits (where both go to the screen)? The lift's ink frame
    /// is drawn inside the ink recogniser's own touchesEnded, a moment before the watcher sees the same lift, so a frame
    /// ahead of the shadow is checked again at the ink's pre-commit flush.
    static func noteInkFrame(newestTouch: TimeInterval) {
        guard all.allObjects.contains(where: { $0.penDown && $0.toolShadow.isShowing }) else { return }
        trace.inkFrames += 1
        guard contactTouch + 1e-6 < newestTouch else { return }
        aheadTouch = max(aheadTouch, newestTouch)
        InkSurfaceCommit.beforeFlush(checkToken) {
            if contactTouch + 1e-6 < aheadTouch { trace.behind += 1 }
            aheadTouch = 0
        }
    }
    private static var aheadTouch: TimeInterval = 0
    private static let checkToken = NSObject()

    static let replayWobble = UserDefaults.standard.bool(forKey: "NibShadowReplayWobble")

    /// `-NibInkReplay`: a replayed sample stands in for the Pencil's touch (latency comparisons with and without the
    /// contact shadow). `point` in canvas coordinates.
    func replayContact(_ phase: UITouch.Phase, point: CGPoint, sample: InkSample) {
        let upright = sample.altitude >= 1.5
        var altitude = upright ? PencilPose.restAltitude : CGFloat(sample.altitude)
        // `-NibShadowReplayWobble YES`: the tilt swings 6 degrees each way, 1.5 times a second, as a hand turns the
        // Pencil while writing, so the outline rebuilds every few samples (the replay corpus holds the tilt still).
        if Self.replayWobble { altitude += 0.105 * CGFloat(sin(sample.t * 3 * .pi)) }
        let s = HoverContactWatcher.PenSample(point: point, touchTime: sample.t,
                                              azimuth: upright ? PencilPose.restAzimuth : CGFloat(sample.azimuth),
                                              altitude: altitude, roll: sample.roll, standIn: false)
        if phase == .began { contactBegan(.pencil) }
        penContact(phase, s)
        if phase == .ended || phase == .cancelled { contactEnded() }
    }
    #endif

    /// The last hover sample's pose (tool shadow, field log).
    private(set) var lastPose: PencilPose?

    /// Whether this canvas shows Nib's tool shadow: the setting on and a silhouette for the tool.
    func showsToolShadow() -> Bool {
        Self.isOn && Self.systemAllows && silhouette != nil
    }

    private func placeToolShadow(_ pose: PencilPose, contact: Bool = false) {
        if showsToolShadow(), let tool = silhouette {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            toolShadow.show(tool, pose: pose, contact: contact)
            CATransaction.commit()
        } else {
            toolShadow.hide()
        }
    }

    /// DEBUG `-NibHoverDuringContact YES` (UI tests): every touch move also arrives as a hover sample at the
    /// glass, as iPadOS may report hover at contact, so a test sees whether one could bring the dot back.
    #if DEBUG
    static let hoverDuringContact = UserDefaults.standard.bool(forKey: "NibHoverDuringContact")
    #endif

    /// A touch went down on the canvas (`HoverContactWatcher`): the dot hides at once and stays hidden until the
    /// touch ends; it shows again only with the next hover sample after the lift. The tool shadow stays with the
    /// Pencil's touch (`penContact`, which the watcher sends first) and hides under a finger.
    func contactBegan(_ type: UITouch.TouchType?) {
        contactsDown += 1
        inContact = true
        contactCount += 1
        let was = isShowing
        showingAtLastContact = was
        hideDot()
        if !penDown {
            cancelPendingHide()
            toolShadow.hide()
        }
        #if NIB_INK
        InkFieldRecorder.event("hover", ["phase": "touch", "wasShowing": was, "pencil": type == .pencil])
        #endif
    }

    func contactEnded() {
        contactsDown = max(0, contactsDown - 1)
        inContact = contactsDown > 0
    }
    /// Watchers (canvas, selection overlay) with a touch down.
    private var contactsDown = 0

    /// A touch is down on the canvas.
    private(set) var inContact = false
    /// Touches that went down on this canvas (test hooks).
    private(set) var contactCount = 0
    /// Touch moves seen while a touch was down, and how many of them found the dot on screen (test hooks:
    /// the dot must be hidden for the whole stroke, not only after it).
    private(set) var movesDuringContact = 0
    private(set) var visibleDuringContact = 0
    /// Whether the dot was on screen when the last contact began.
    private(set) var showingAtLastContact = false

    private func sampleDuringContact(_ point: CGPoint) {
        guard inContact else { return }
        #if DEBUG
        if Self.hoverDuringContact { hoverSample(at: point, zOffset: 0, roll: nil) }
        #endif
        movesDuringContact += 1
        if isShowing { visibleDuringContact += 1 }
    }

    /// Counts for the hover going on, logged when it begins and ends (`hover` events, NIB_INK builds).
    private struct HoverRun {
        var shown = 0
        var notShown = 0
        var duringContact = 0
        var toolShadowShown = 0
    }
    private var hover = HoverRun()

    /// Field log: what the shadow and PencilKit's preview did for this hover, so a try on the iPad
    /// shows where a visible preview came from.
    private func log(_ phase: String, _ g: UIHoverGestureRecognizer) {
        #if NIB_INK
        guard let canvas else { return }
        let pk = Self.systemHoverRecognizers(in: canvas)
        var f: [String: Any] = ["phase": phase, "engine": takesEngineInk(), "on": Self.isOn, "system": Self.systemAllows,
                                "look": look != nil, "shape": drawn.shape, "showing": isShowing, "shown": hover.shown, "notShown": hover.notShown,
                                "duringContact": hover.duringContact, "pkHover": pk.count,
                                "pkHoverOn": pk.filter(\.isEnabled).count, "z": Double(g.zOffset),
                                "toolShadow": silhouette?.rawValue ?? "none", "toolShadowOn": showsToolShadow(),
                                "toolShadowShown": hover.toolShadowShown,
                                "azimuth": Double(g.azimuthAngle(in: canvas)), "altitude": Double(g.altitudeAngle)]
        f["canvasTool"] = "none"
        InkFieldRecorder.event("hover", f)
        #endif
    }

    /// Whether this canvas shows Nib's shadow for the current tool: an engine tool on a page whose engine
    /// input takes the pen, or the eraser's ring (Nib erases engine ink itself on every page).
    func showsNibLook() -> Bool {
        takesEngineInk() || look?.nib.kind == .ring || look?.nib.kind == .cross
    }


    /// A tool, colour or size changed while the shadow shows: the new look at the same place, or nothing.
    func refresh() {
        guard isShowing || toolShadow.isShowing, let canvas, let pose = lastPose else { return }
        if showsNibLook() { show(at: pose.point, zOffset: pose.z, zoom: canvas.zoomScale, roll: pose.roll) } else { hideDot() }
        placeToolShadow(pose)
    }

    /// Ring outline width (canvas points) and its colours: border #9B9B9B and fill #D8D8D8 at 20%.
    static let ringLineWidth: CGFloat = 1
    /// The Stroke eraser's x: arms this long on screen, lines this thick.
    static let crossSize: CGFloat = 9
    static let crossLineWidth: CGFloat = 1.5
    static let ringStroke = UIColor(red: 0x9B / 255.0, green: 0x9B / 255.0, blue: 0x9B / 255.0, alpha: 1)
    static let ringFill = UIColor(red: 0xD8 / 255.0, green: 0xD8 / 255.0, blue: 0xD8 / 255.0, alpha: 0.2)

    /// What the shadow last drew, for the test hooks: `round`, `ellipse` or `ring`, its axes in canvas
    /// points (major across the nib's angle, minor along it) and the major axis angle in radians.
    private(set) var drawn = (shape: "none", major: CGFloat(0), minor: CGFloat(0), angle: 0.0)

    /// Places the shadow at `point` (canvas coordinates) for a Pencil at `zOffset` (0 at the glass, 1 at
    /// the top of the hover range) and `roll` (radians, nil without one). Hides it when the setting is off
    /// or the tool draws with PencilKit.
    func show(at point: CGPoint, zOffset: CGFloat, zoom: CGFloat, roll: Double? = nil) {
        guard Self.isOn, Self.systemAllows, let look else { return hideDot() }
        let nib = look.nib
        // The Stroke eraser's x keeps its size on screen.
        let major = nib.kind == .cross ? Self.crossSize : max(Self.minDiameter, CGFloat(nib.width) * max(zoom, 0.01))
        // A flat nib keeps its proportions; a very flat one stays at least 2 pt thin so it still shows.
        let minor = nib.isRound ? major : max(2, major * CGFloat(nib.ratio))
        let angle = nib.isRound ? 0 : nib.angle(roll: roll)
        let shape = nib.kind == .ring ? "ring" : nib.kind == .cross ? "cross" : nib.isRound ? "round" : "ellipse"
        let z = min(max(zOffset, 0), 1)
        let alpha = Self.maxAlpha + (Self.minAlpha - Self.maxAlpha) * z
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if drawn.shape != shape || drawn.major != major || drawn.minor != minor {
            // The ellipse's major axis lies along x before the rotation.
            dot.bounds = CGRect(x: 0, y: 0, width: major, height: minor)
            if nib.kind == .cross {
                // The Stroke eraser's mark: a small x, as it takes whole strokes rather than a circle of ink.
                let x = UIBezierPath()
                x.move(to: .zero); x.addLine(to: CGPoint(x: major, y: minor))
                x.move(to: CGPoint(x: major, y: 0)); x.addLine(to: CGPoint(x: 0, y: minor))
                dot.path = x.cgPath
            } else {
                dot.path = UIBezierPath(ovalIn: dot.bounds).cgPath
            }
        }
        if drawn.angle != angle { dot.setAffineTransform(CGAffineTransform(rotationAngle: CGFloat(angle))) }
        drawn = (shape, major, minor, angle)
        if nib.kind == .ring {
            // The eraser's outline: a grey ring that shows on light and dark paper, faintly filled.
            dot.fillColor = Self.ringFill.cgColor
            dot.strokeColor = Self.ringStroke.cgColor
            dot.lineWidth = Self.ringLineWidth
        } else if nib.kind == .cross {
            dot.fillColor = nil
            dot.strokeColor = Self.ringStroke.cgColor
            dot.lineWidth = Self.crossLineWidth
            dot.lineCap = .round
        } else {
            dot.fillColor = look.color.cgColor
            // A pale ink (white, yellow) on paper still shows its edge.
            dot.strokeColor = Self.isPale(look.color) ? UIColor(white: 0.45, alpha: 0.8).cgColor : nil
            dot.lineWidth = 0.5
        }
        dot.position = point
        // The ring stays at full strength near the glass, as the eraser's own size matters there.
        dot.opacity = Float(nib.kind == .ring || nib.kind == .cross ? min(1, alpha / Self.maxAlpha) : alpha)
        if dot.isHidden { dot.isHidden = false; Self.shownCount += 1 }
        CATransaction.commit()
    }

    /// Hides the hover preview and the tool shadow (the next hover sample or Pencil move places them again).
    func hide() {
        cancelPendingHide()
        hideDot()
        toolShadow.hide()
    }

    /// Hides the hover preview only.
    func hideDot() {
        guard !dot.isHidden else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dot.isHidden = true
        CATransaction.commit()
    }

    var isShowing: Bool { !dot.isHidden }

    /// PencilKit's hover recognisers on this canvas (its tool preview and tool shadow): on only for a
    /// PencilKit tool with the setting on (never under Nib's own shadow, so never two at once).
    func applySystemHover() {
        guard let canvas else { return }
        let on = Self.isOn && !showsNibLook()
        for g in Self.systemHoverRecognizers(in: canvas) where g.isEnabled != on { g.isEnabled = on }
        systemHoverOn = on
    }
    /// What `applySystemHover` last set (test hooks).
    private(set) var systemHoverOn = true

    /// Hover recognisers on the canvas and its subviews that are not Nib's.
    static func systemHoverRecognizers(in view: UIView) -> [UIHoverGestureRecognizer] {
        var out: [UIHoverGestureRecognizer] = []
        func walk(_ v: UIView) {
            for case let g as UIHoverGestureRecognizer in v.gestureRecognizers ?? [] where !(g.name ?? "").hasPrefix("nib.") {
                out.append(g)
            }
            v.subviews.forEach(walk)
        }
        walk(view)
        return out
    }

    /// Any shadow on screen now (test hooks).
    static var anyShowing: Bool { all.allObjects.contains { $0.isShowing || $0.toolShadow.isShowing } }

    private static func isPale(_ c: UIColor) -> Bool {
        var w: CGFloat = 0, a: CGFloat = 0
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        if c.getRed(&r, green: &g, blue: &b, alpha: &a) { return 0.299 * r + 0.587 * g + 0.114 * b > 0.8 }
        if c.getWhite(&w, alpha: &a) { return w > 0.8 }
        return false
    }

    #if DEBUG
    /// `-inkHoverAudit YES`: prints what PencilKit installs on a page canvas for its own hover preview
    /// (interactions, hover recognisers), once per process, to decide whether it can be turned off.
    static let auditRequested = UserDefaults.standard.bool(forKey: "inkHoverAudit")
    private static var audited = false
    static func audit(_ canvas: UIView) {
        guard auditRequested, !audited, canvas.window != nil else { return }
        audited = true
        var lines = ["[hover] audit canvas \(type(of: canvas)) engine \((canvas as? NibInputCanvas)?.inkInput.isEnabled ?? false) setting \(isOn)"]
        for i in canvas.interactions {
            let cls: AnyClass = type(of: i)
            lines.append("[hover] interaction \(NSStringFromClass(cls))")
            lines.append("[hover]   methods " + methodNames(cls).joined(separator: " "))
        }
        func walk(_ v: UIView, depth: Int) {
            for g in v.gestureRecognizers ?? [] where g is UIHoverGestureRecognizer {
                let mine = (g.name ?? "").hasPrefix("nib.")
                lines.append("[hover] hover recogniser \(NSStringFromClass(type(of: g))) on \(type(of: v)) depth \(depth) enabled \(g.isEnabled) nib \(mine) "
                             + "delegate \(g.delegate.map { String(describing: type(of: $0)) } ?? "-")")
            }
            for i in v.interactions where depth > 0 { lines.append("[hover] sub interaction \(type(of: i)) on \(type(of: v))") }
            for s in v.subviews { walk(s, depth: depth + 1) }
        }
        walk(canvas, depth: 0)
        lines.append("[hover] system hover recognisers \(systemHoverRecognizers(in: canvas).count), enabled "
                     + systemHoverRecognizers(in: canvas).map { "\($0.isEnabled)" }.joined(separator: ","))
        if let pc = canvas as? NibInputCanvas {
            // The off path on the device: switch them off, then read them back after a moment.
            let saved = pc.hoverShadow.takesEngineInk
            pc.hoverShadow.takesEngineInk = { true }
            pc.hoverShadow.applySystemHover()
            pc.hoverShadow.takesEngineInk = saved
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                print("[hover] after off: " + systemHoverRecognizers(in: canvas).map { "\($0.isEnabled)" }.joined(separator: ","))
                pc.hoverShadow.applySystemHover()
                print("[hover] after re-apply (engine \(pc.inkInput.isEnabled)): "
                      + systemHoverRecognizers(in: canvas).map { "\($0.isEnabled)" }.joined(separator: ","))
            }
        }
        if let cls = NSClassFromString("PKHoverInteraction") {
            lines.append("[hover] PKHoverInteraction methods " + methodNames(cls).joined(separator: " "))
        }
        if let cls = NSClassFromString("PKHoverSettings") {
            lines.append("[hover] PKHoverSettings methods " + methodNames(cls).joined(separator: " "))
            lines.append("[hover] PKHoverSettings class methods " + methodNames(object_getClass(cls)!).joined(separator: " "))
        }
        print(lines.joined(separator: "\n"))
    }

    private static func methodNames(_ cls: AnyClass) -> [String] {
        var n: UInt32 = 0
        guard let list = class_copyMethodList(cls, &n) else { return [] }
        defer { free(list) }
        return (0..<Int(n)).map { NSStringFromSelector(method_getName(list[$0])) }.sorted()
    }
    #endif
}

/// Sees every touch on a page canvas without ever recognising, delaying or cancelling one: the hover
/// shadow hides while anything touches the canvas. Other recognisers neither prevent it nor are prevented.
final class HoverContactWatcher: UIGestureRecognizer, UIGestureRecognizerDelegate {
    var onBegan: ((UITouch.TouchType?) -> Void)?
    var onEnded: (() -> Void)?
    /// Every move of a touch that is down (test hooks sample the dot during contact).
    var onMoved: ((CGPoint) -> Void)?
    /// The Pencil's touch: down (before `onBegan`), every move, and up or cancelled (before `onEnded`).
    var onPen: ((UITouch.Phase, PenSample) -> Void)?
    private var count = ContactCount()
    private weak var pen: UITouch?
    /// The view whose coordinates the samples are in (the canvas, for a watcher on the selection overlay).
    weak var space: UIView?
    /// The Pencil's last sample, for a contact cut off without an end.
    private var lastPen: PenSample?

    /// Where the Pencil's tip is and how it is held, from one touch event. The point is the newest predicted
    /// location when UIKit gives one, as the ink's own tail is, so the shadow is not behind the drawn tip.
    struct PenSample {
        var point: CGPoint
        /// The touch's own (newest coalesced) timestamp.
        var touchTime: TimeInterval
        var azimuth: CGFloat
        var altitude: CGFloat
        var roll: Double?
        /// A finger standing in for the Pencil (DEBUG `-NibShadowTouchAsPencil`): it has no tilt of its own.
        var standIn: Bool
    }

    /// DEBUG `-NibShadowTouchAsPencil YES`: a finger counts as the Pencil (the simulator has no Pencil touches).
    static let fingerIsPen: Bool = {
        #if DEBUG
        return UserDefaults.standard.bool(forKey: "NibShadowTouchAsPencil")
        #else
        return false
        #endif
    }()

    private func penSample(_ t: UITouch, _ event: UIEvent?, final: Bool) -> PenSample? {
        guard let v = space ?? view else { return nil }
        let tip = final ? t : event?.predictedTouches(for: t)?.last ?? t
        let finger = t.type != .pencil
        return PenSample(point: tip.preciseLocation(in: v), touchTime: t.timestamp,
                         azimuth: finger ? 0 : t.azimuthAngle(in: v), altitude: finger ? 0 : t.altitudeAngle,
                         roll: finger ? nil : Double(t.rollAngle), standIn: finger)
    }

    init() {
        super.init(target: nil, action: nil)
        name = "nib.hover.contact"
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        // Count finger and Pencil touches together: with the default (exclusive) a Pencil that lands while a
        // finger rests would be ignored, and the finger's lift would end the suppression mid-stroke.
        requiresExclusiveTouchType = false
        allowedTouchTypes = [UITouch.TouchType.direct.rawValue as NSNumber, UITouch.TouchType.pencil.rawValue as NSNumber]
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if pen == nil, let t = touches.first(where: { $0.type == .pencil || (Self.fingerIsPen && $0.type == .direct) }),
           let s = penSample(t, event, final: false) {
            pen = t
            lastPen = s
            onPen?(.began, s)
        }
        if count.began(touches.count) { onBegan?(touches.first?.type) }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if let t = touches.first, let v = space ?? view { onMoved?(t.location(in: v)) }
        if let p = pen, touches.contains(p), let s = penSample(p, event, final: false) {
            lastPen = s
            onPen?(.moved, s)
        }
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        penLifted(touches, event, .ended)
        lift(touches.count)
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        penLifted(touches, event, .cancelled)
        lift(touches.count)
    }

    private func penLifted(_ touches: Set<UITouch>, _ event: UIEvent, _ phase: UITouch.Phase) {
        guard let p = pen, touches.contains(p) else { return }
        pen = nil
        if let s = penSample(p, event, final: true) ?? lastPen { onPen?(phase, s) }
        lastPen = nil
    }

    private func lift(_ n: Int) {
        guard count.lifted(n) else { return }
        onEnded?()
        state = .failed
    }

    override func reset() {
        super.reset()
        if pen != nil || lastPen != nil {
            // Cut off without an end (the recogniser disabled): the shadow lets go where it was, as at a cancel.
            pen = nil
            if let s = lastPen { onPen?(.cancelled, s) }
            lastPen = nil
        }
        if count.reset() { onEnded?() }
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}
