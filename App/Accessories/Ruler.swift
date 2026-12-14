import UIKit
import UIKit.UIGestureRecognizerSubclass
import NibFormat
import NibEditing
import NibInk
import NibStroke

/// Ruler: a translucent band across
/// the screen with tick marks on both edges, counting out from 0 at its centre in centimetres of
/// the page at the current zoom. A stroke that starts on or near it becomes a straight line along
/// the nearer edge, drawn live as the Pencil moves. One finger moves the ruler, two rotate it, a
/// tap shows `Set angle`, `Set position`, `Hide`, `Options`. PencilKit's own ruler is not used: it
/// would be per canvas (one per page) and looks different.
final class RulerController: NSObject {
    /// A notebook editor or a whiteboard (`AccessoryHost`).
    private weak var host: AccessoryHost?
    private lazy var view = RulerView()
    private var observations: [NSKeyValueObservation] = []
    private(set) var isShown = false

    init(host: AccessoryHost?) {
        self.host = host
        super.init()
    }

    func show() {
        guard let host else { return }
        let surface = host.rulerSurface
        if view.superview == nil {
            view.translatesAutoresizingMaskIntoConstraints = false
            host.accessoryRootView.insertSubview(view, aboveSubview: surface)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
                view.topAnchor.constraint(equalTo: surface.topAnchor),
                view.bottomAnchor.constraint(equalTo: surface.bottomAnchor),
            ])
            view.host = self
        }
        view.isHidden = false
        isShown = true
        host.accessoryRootView.layoutIfNeeded()
        view.restore()
        updateZoom()
        let scroll = host.rulerScrollView
        observations = [
            scroll.observe(\.zoomScale, options: []) { [weak self] _, _ in MainActor.assumeIsolated { self?.updateZoom() } },
            scroll.observe(\.contentSize, options: []) { [weak self] _, _ in MainActor.assumeIsolated { self?.updateZoom() } },
        ]
    }

    func hide() {
        isShown = false
        view.isHidden = true
        view.cancelPlacing()
        observations.forEach { $0.invalidate() }
        observations = []
    }

    private func updateZoom() {
        guard let host else { return }
        view.zoom = host.rulerScale
    }

    /// DEBUG scenes: the ruler's menu without a tap, as for a tap on the ruler's middle.
    /// The menu is centred (it used to open 120 pt right of the middle).
    func showMenuForScene() {
        view.showMenu(at: view.geometry.center)
    }

    // MARK: Drawing along the ruler

    struct InkStyle {
        /// The tool's Nib Ink style, sized for the page: the line is a Nib Ink stroke at this style's width.
        var engine: StrokeStyle

        /// The line's width in page points, live and after the lift.
        var lineWidth: CGFloat { CGFloat(engine.width) }
    }

    /// The current inking tool, or nil when a stroke on the ruler should not draw (eraser, lasso,
    /// text, laser, read only, a page that cannot be written on).
    func inkStyle() -> InkStyle? { host?.rulerInkStyle() }

    var screenScale: CGFloat { max(0.01, host?.rulerScale ?? 1) }

    var fingerDraws: Bool {
        #if targetEnvironment(macCatalyst)
        true
        #else
        host?.rulerFingerDraws ?? true
        #endif
    }

    /// Adds a straight stroke from `a` to `b` (ruler view points) under `a`.
    func commitLine(from a: CGPoint, to b: CGPoint, style: InkStyle) {
        guard hypot(b.x - a.x, b.y - a.y) > 1 else { return }
        host?.rulerCommitLine(from: a, to: b, in: view, style: style)
    }

    func present(_ controller: UIViewController) {
        host?.accessoryPresent(controller)
    }
}

/// Saved ruler state (the angle is kept between uses).
private enum RulerSettings {
    static var defaults: UserDefaults { .standard }
    static var angle: Double {
        get { defaults.double(forKey: "ruler.angle") }
        set { defaults.set(newValue, forKey: "ruler.angle") }
    }
    static var center: CGPoint? {
        get {
            guard let a = defaults.array(forKey: "ruler.center") as? [Double], a.count == 2 else { return nil }
            return CGPoint(x: a[0], y: a[1])
        }
        set { defaults.set(newValue.map { [Double($0.x), Double($0.y)] }, forKey: "ruler.center") }
    }
    static var units: RulerGeometry.Units {
        get { RulerGeometry.Units(rawValue: defaults.string(forKey: "ruler.units") ?? "") ?? .centimeters }
        set { defaults.set(newValue.rawValue, forKey: "ruler.units") }
    }
    static var hideDigits: Bool {
        get { defaults.bool(forKey: "ruler.hideDigits") }
        set { defaults.set(newValue, forKey: "ruler.hideDigits") }
    }
}

final class RulerView: UIView, UIGestureRecognizerDelegate, UIEditMenuInteractionDelegate {
    weak var host: RulerController?
    private(set) var geometry = RulerGeometry(center: .zero)
    var zoom: CGFloat = 1 {
        didSet { if abs(zoom - oldValue) > 0.0005 { rebuildMarks() } }
    }
    private var units = RulerSettings.units
    private var hideDigits = RulerSettings.hideDigits

    /// Grey 0.9 at 60 % (149 over the 26 surround, 237 over the 249 paper).
    static let bandColor = UIColor(white: 229 / 255, alpha: 0.605)
    static let tickColor = UIColor(white: 0.2, alpha: 0.9)
    private static let length: CGFloat = 6000

    private let band = CALayer()
    /// The band's fill is a vector path, not the layer's background, so its long
    /// edges are cleanly antialiased at any angle (a rotated layer background is drawn aliased).
    private let fill = CAShapeLayer()
    private let ticks = CAShapeLayer()
    private let zeroTicks = CAShapeLayer()
    private var labels: [CATextLayer] = []
    private let preview = CAShapeLayer()
    private let dial = RulerDialView()
    private let placingHint = UILabel()
    private var isPlacing = false

    // Drawing state
    private var drawEdge: RulerGeometry.Edge?
    private var drawStart: CGPoint = .zero
    private var drawStyle: RulerController.InkStyle?
    private lazy var drawGesture = RulerDrawGesture(target: self, action: #selector(drawn(_:)))
    private lazy var moveGesture = UIPanGestureRecognizer(target: self, action: #selector(moved(_:)))
    private lazy var rotateGesture = UIRotationGestureRecognizer(target: self, action: #selector(rotated(_:)))
    private lazy var tapGesture = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
    private lazy var editMenu = UIEditMenuInteraction(delegate: self)
    /// The ruler when the current move or turn began, and the turn's pivot (the fingers' midpoint).
    private var gestureStart: RulerGeometry?
    private var pivot: CGPoint = .zero
    private var dialHide: DispatchWorkItem?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        accessibilityIdentifier = "ruler"
        isAccessibilityElement = true
        accessibilityLabel = "Ruler"
        fill.fillColor = Self.bandColor.cgColor
        fill.strokeColor = nil
        band.addSublayer(fill)
        band.addSublayer(ticks)
        band.addSublayer(zeroTicks)
        ticks.strokeColor = Self.tickColor.cgColor
        ticks.lineWidth = 1
        zeroTicks.strokeColor = UIColor.black.cgColor
        zeroTicks.lineWidth = 1
        layer.addSublayer(band)
        preview.fillColor = nil
        preview.lineCap = .round
        layer.addSublayer(preview)

        dial.alpha = 0
        dial.isUserInteractionEnabled = false
        dial.accessibilityIdentifier = "ruler.angle"
        addSubview(dial)
        placingHint.text = "\(InputStyleMode.isPointerFirst ? "Click" : "Tap") where the ruler should go"
        placingHint.font = .preferredFont(forTextStyle: .subheadline)
        placingHint.textColor = .white
        placingHint.textAlignment = .center
        placingHint.backgroundColor = UIColor(white: 0.15, alpha: 0.9)
        placingHint.layer.cornerRadius = 18
        placingHint.layer.masksToBounds = true
        placingHint.isHidden = true
        addSubview(placingHint)

        let fingers = [UITouch.TouchType.direct, .indirectPointer].map { NSNumber(value: $0.rawValue) }
        drawGesture.delegate = self
        moveGesture.allowedTouchTypes = fingers
        moveGesture.delegate = self
        rotateGesture.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        rotateGesture.delegate = self
        tapGesture.allowedTouchTypes = fingers
        tapGesture.delegate = self
        for g in [drawGesture, moveGesture, rotateGesture, tapGesture] as [UIGestureRecognizer] { addGestureRecognizer(g) }
        addInteraction(editMenu)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Back where it was last time (centre kept as a fraction of the view), or across the middle.
    func restore() {
        let c = RulerSettings.center.map { CGPoint(x: $0.x * bounds.width, y: $0.y * bounds.height) }
            ?? CGPoint(x: bounds.midX, y: bounds.midY)
        geometry = RulerGeometry(center: c, angle: RulerSettings.angle)
        units = RulerSettings.units
        hideDigits = RulerSettings.hideDigits
        rebuildMarks()
        placeBand()
    }

    private func save() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        RulerSettings.center = CGPoint(x: geometry.center.x / bounds.width, y: geometry.center.y / bounds.height)
        RulerSettings.angle = geometry.angle
    }

    private var lastBounds: CGSize = .zero

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != lastBounds, lastBounds != .zero {
            // Rotation or a new window size: keep the ruler at the same place relative to the view.
            let f = CGPoint(x: geometry.center.x / lastBounds.width, y: geometry.center.y / lastBounds.height)
            geometry.center = CGPoint(x: f.x * bounds.width, y: f.y * bounds.height)
            placeBand()
        }
        lastBounds = bounds.size
        placingHint.frame = CGRect(x: (bounds.width - 300) / 2, y: 70, width: 300, height: 36)
    }

    /// Moves and turns the band without rebuilding its marks.
    private func placeBand() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let r = CGRect(x: 0, y: 0, width: Self.length, height: geometry.thickness)
        if band.bounds != r {
            band.bounds = r
            fill.frame = r
            fill.path = CGPath(rect: r, transform: nil)
        }
        band.position = geometry.center
        band.setAffineTransform(CGAffineTransform(rotationAngle: -geometry.angle * .pi / 180))
        CATransaction.commit()
        // The dial sits under the 0 label (about 8 pt past the centre line), upright.
        let n = geometry.normal
        dial.bounds = CGRect(x: 0, y: 0, width: RulerDialView.size, height: RulerDialView.size)
        dial.center = CGPoint(x: geometry.center.x + n.dx * 10, y: geometry.center.y + n.dy * 10)
        dial.set(angle: geometry.angle, display: geometry.displayAngle)
        accessibilityValue = "\(Int(geometry.angle.rounded())) degrees"
    }

    /// Ticks on both edges and the numbers under the top ticks. At 2x:
    /// band 256 px, half-unit ticks 30 px, whole units and the zero 48 px (the zero black, the rest
    /// grey 60 over the 149 band), numerals 15 pt regular with their cap top 62 px under the edge.
    private func rebuildMarks() {
        let ppu = RulerGeometry.pointsPerUnit(units, zoom: zoom)
        let per = RulerGeometry.ticksPerUnit(units)
        let step = ppu / CGFloat(per)
        let t = geometry.thickness
        let mid = Self.length / 2
        let count = Int(mid / max(step, 1))
        let path = CGMutablePath(), zero = CGMutablePath()
        for i in -count...count {
            let x = mid + CGFloat(i) * step
            let cls = RulerGeometry.tickClass(i, units: units)
            let len: CGFloat = [24, 24, 15, 9][cls]
            let p = cls == 0 ? zero : path
            p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: len))
            p.move(to: CGPoint(x: x, y: t)); p.addLine(to: CGPoint(x: x, y: t - len))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ticks.frame = CGRect(x: 0, y: 0, width: Self.length, height: t)
        zeroTicks.frame = ticks.frame
        ticks.path = path
        zeroTicks.path = zero
        labels.forEach { $0.removeFromSuperlayer() }
        labels = []
        if !hideDigits {
            let every = RulerGeometry.labelEvery(units)
            let unitsEachSide = Int(mid / max(ppu, 1))
            let scale = window?.screen.scale ?? 2
            let first = -(unitsEachSide / every) * every
            for u in stride(from: first, through: -first, by: every) {
                let l = CATextLayer()
                l.string = "\(abs(u))"
                l.font = UIFont.systemFont(ofSize: 15)
                l.fontSize = 15
                l.foregroundColor = UIColor.black.cgColor
                l.alignmentMode = .center
                l.contentsScale = scale
                l.frame = CGRect(x: mid + CGFloat(u) * ppu - 30, y: 27, width: 60, height: 20)
                band.addSublayer(l)
                labels.append(l)
            }
        }
        CATransaction.commit()
    }

    // MARK: Touches

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard !isHidden else { return false }
        if isPlacing { return true }
        return geometry.contains(point, margin: RulerGeometry.snapMargin)
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        let p = touch.location(in: self)
        let onBand = geometry.contains(p)
        let finger = touch.type != .pencil
        if isPlacing { return g === tapGesture }
        switch g {
        case drawGesture:
            // The Pencil draws from anywhere on or near the ruler; a finger only from just outside it
            // (on the band a finger moves the ruler), and only when fingers draw.
            if !finger { return host?.inkStyle() != nil }
            return !onBand && (host?.fingerDraws ?? false) && host?.inkStyle() != nil
        case moveGesture, rotateGesture, tapGesture:
            return finger && onBand
        default:
            return true
        }
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        (g === moveGesture && other === rotateGesture) || (g === rotateGesture && other === moveGesture)
    }

    @objc private func drawn(_ g: RulerDrawGesture) {
        let p = g.location(in: self)
        switch g.state {
        case .began:
            // `shouldReceive` already checked both; nothing is drawn if they changed since.
            guard let style = host?.inkStyle(), let edge = geometry.snapEdge(for: p) else { return }
            drawEdge = edge
            drawStyle = style
            let w = style.lineWidth * (host?.screenScale ?? 1)
            drawStart = geometry.project(p, onto: edge, inset: w / 2)
            let c = style.engine.color
            preview.strokeColor = CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a)
            preview.opacity = style.engine.tool == .highlighter ? 0.5 : 1
            preview.lineWidth = max(1, w)
            updatePreview(to: p)
        case .changed:
            updatePreview(to: p)
        case .ended:
            if let edge = drawEdge, let style = drawStyle {
                let w = style.lineWidth * (host?.screenScale ?? 1)
                let end = geometry.project(p, onto: edge, inset: w / 2)
                PerfLog.measure("ruler.strokeEnd") { host?.commitLine(from: drawStart, to: end, style: style) }
            }
            fallthrough
        default:
            preview.path = nil
            drawEdge = nil
            drawStyle = nil
        }
    }

    private func updatePreview(to p: CGPoint) {
        guard let edge = drawEdge, let style = drawStyle else { return }
        let w = style.lineWidth * (host?.screenScale ?? 1)
        let end = geometry.project(p, onto: edge, inset: w / 2)
        let path = CGMutablePath()
        path.move(to: drawStart)
        path.addLine(to: end)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        preview.path = path
        CATransaction.commit()
    }

    @objc private func moved(_ g: UIPanGestureRecognizer) {
        gestureChanged(g)
    }

    /// Two fingers turn the ruler 1:1 around their midpoint, the
    /// live dial shows the angle while they turn and stays a moment after they lift. No inertia.
    @objc private func rotated(_ g: UIRotationGestureRecognizer) {
        switch g.state {
        case .began:
            showDial(true)
        case .ended, .cancelled, .failed:
            showDial(false)
        default: break
        }
        gestureChanged(g)
    }

    /// Move and turn are one transform from where the ruler was when the current set of fingers
    /// began; a gesture starting or ending while the other runs re-bases it, so nothing jumps.
    private func gestureChanged(_ g: UIGestureRecognizer) {
        let moving = Self.isLive(moveGesture), turning = Self.isLive(rotateGesture)
        switch g.state {
        case .began:
            rebase(turning: turning)
        case .ended, .cancelled, .failed:
            if moving || turning { rebase(turning: turning) } else {
                gestureStart = nil
                save()
            }
            return
        default:
            if gestureStart == nil { rebase(turning: turning) }
        }
        guard let start = gestureStart else { return }
        let t = moving ? moveGesture.translation(in: self) : .zero
        // Screen rotation is clockwise for a positive value; the ruler's angle counts the other way.
        var degrees = turning ? -Double(rotateGesture.rotation) * 180 / .pi : 0
        degrees = RulerGeometry.snappedRotation(start.angle + degrees) - start.angle
        geometry = RulerGeometry.turned(start, by: degrees, around: pivot, translation: CGVector(dx: t.x, dy: t.y))
        placeBand()
    }

    private static func isLive(_ g: UIGestureRecognizer) -> Bool { g.state == .began || g.state == .changed }

    private func rebase(turning: Bool) {
        gestureStart = geometry
        moveGesture.setTranslation(.zero, in: self)
        rotateGesture.rotation = 0
        pivot = turning ? rotateGesture.location(in: self) : geometry.center
    }

    private func showDial(_ on: Bool) {
        dialHide?.cancel()
        dialHide = nil
        if on {
            dial.alpha = 1
            return
        }
        // Stays a moment after the fingers lift, then fades quickly (shown while turning, gone at rest
        // between 0.3 and 2.6 s after the angle settled).
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            NibMotion.animate(NibMotion.fadeAway) { self.dial.alpha = 0 }
        }
        dialHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        let p = g.location(in: self)
        if isPlacing {
            geometry.center = p
            placeBand()
            save()
            cancelPlacing()
            return
        }
        showMenu(at: p)
    }

    /// The menu centred on the press point, under it (its top about 12 pt below the
    /// ruler's middle line); UIKit flips it when there is no room.
    func showMenu(at p: CGPoint) {
        let config = UIEditMenuConfiguration(identifier: nil, sourcePoint: p)
        config.preferredArrowDirection = .up
        editMenu.presentEditMenu(with: config)
    }

    func cancelPlacing() {
        isPlacing = false
        placingHint.isHidden = true
    }

    // MARK: Menu

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
        let options = UIMenu(title: "Options", children: [
            UIAction(title: hideDigits ? "Show digits" : "Hide digits") { [weak self] _ in
                guard let self else { return }
                hideDigits.toggle()
                RulerSettings.hideDigits = hideDigits
                rebuildMarks()
            },
            UIAction(title: units == .centimeters ? "Change to inches" : "Change to centimeters") { [weak self] _ in
                guard let self else { return }
                units = units == .centimeters ? .inches : .centimeters
                RulerSettings.units = units
                rebuildMarks()
            },
        ])
        return UIMenu(children: [
            UIAction(title: "Set angle") { [weak self] _ in self?.askAngle() },
            UIAction(title: "Set position") { [weak self] _ in
                guard let self else { return }
                isPlacing = true
                placingHint.isHidden = false
            },
            UIAction(title: "Hide") { [weak self] _ in self?.host?.hide() },
            options,
        ])
    }

    /// `Set a new angle`, `Input angle value below`, field `Angle`, one `Confirm` button.
    private func askAngle() {
        let alert = UIAlertController(title: "Set a new angle", message: "Input angle value below", preferredStyle: .alert)
        alert.addTextField { f in
            // Lowercase `angle`, the letters keyboard.
            f.placeholder = "angle"
            f.accessibilityIdentifier = "ruler.angleField"
            // No shortcut or prediction row, so the keyboard sits lower and
            // the alert UIKit centres above it moves down off the toolbar's edge.
            f.autocorrectionType = .no
            f.spellCheckingType = .no
            f.inputAssistantItem.leadingBarButtonGroups = []
            f.inputAssistantItem.trailingBarButtonGroups = []
        }
        // The alert lands on the live pen sub-bar; the sub-bar fades out while it is up.
        let restore = SubBarClearance.fadeOut(near: self)
        alert.addAction(UIAlertAction(title: "Confirm", style: .default) { [weak self, weak alert] _ in
            restore()
            guard let self, let text = alert?.textFields?.first?.text,
                  let a = RulerGeometry.parseAngle(text) else { return }
            geometry.angle = a
            placeBand()
            save()
            showDial(true)
            showDial(false)
        })
        host?.present(alert)
    }
}

/// Begins at the first touch (no movement threshold), so the snapped line starts where the
/// Pencil lands. One touch only.
final class RulerDrawGesture: UIGestureRecognizer {
    private weak var tracked: UITouch?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard tracked == nil, touches.count == 1, let t = touches.first else {
            if state == .possible { state = .failed }
            return
        }
        tracked = t
        state = .began
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = tracked, touches.contains(t) else { return }
        state = .changed
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = tracked, touches.contains(t) else { return }
        state = .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = .cancelled
    }

    override func reset() {
        super.reset()
        tracked = nil
    }

    override func location(in view: UIView?) -> CGPoint {
        tracked?.preciseLocation(in: view) ?? super.location(in: view)
    }
}

/// The ruler's angle dial: a ring of
/// short grey ticks that stays upright, two red marks on the ruler's own axis that turn with it, and
/// the angle (0 to 179) in the middle. Drawn with paths at display scale.
final class RulerDialView: UIView {
    /// A screen-fixed ring 38 pt across, a tick every 7.5 degrees, the eight at multiples of 45 degrees 4 pt long,
    /// the rest about 1.5 pt; digits with a 7.5 pt cap height (about a 10.5 pt system font), no degree sign.
    /// Was a 42 pt ring, a tick every 10 degrees (every 30 degrees long) and 13 pt digits.
    static let size: CGFloat = 40
    private let ring = CAShapeLayer()
    private let axis = CAShapeLayer()
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isAccessibilityElement = true
        ring.strokeColor = UIColor(white: 0.45, alpha: 0.9).cgColor
        ring.fillColor = nil
        ring.lineCap = .round
        axis.strokeColor = UIColor(red: 0.89, green: 0.2, blue: 0.24, alpha: 1).cgColor
        axis.fillColor = nil
        axis.lineWidth = 1.5
        axis.lineCap = .round
        layer.addSublayer(ring)
        layer.addSublayer(axis)
        label.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        label.textColor = UIColor(white: 0.22, alpha: 1)
        label.textAlignment = .center
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds
        let c = CGPoint(x: bounds.midX, y: bounds.midY)
        let r = bounds.width / 2 - 1
        // Every 7.5 degrees a short tick, every 45 a long one (the ring is screen-fixed).
        let p = CGMutablePath()
        for i in 0..<48 {
            let a = CGFloat(i) * .pi / 24
            let len: CGFloat = i % 6 == 0 ? 4 : 1.5
            p.move(to: CGPoint(x: c.x + cos(a) * r, y: c.y + sin(a) * r))
            p.addLine(to: CGPoint(x: c.x + cos(a) * (r - len), y: c.y + sin(a) * (r - len)))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ring.frame = bounds
        ring.lineWidth = 1
        ring.path = p
        axis.frame = bounds
        CATransaction.commit()
        setNeedsAxis()
    }

    private var angle: Double = 0

    func set(angle: Double, display: Int) {
        self.angle = angle
        label.text = "\(display)"
        accessibilityValue = "\(display)"
        setNeedsAxis()
    }

    private func setNeedsAxis() {
        let c = CGPoint(x: bounds.midX, y: bounds.midY)
        let r = bounds.width / 2 - 1
        let a = -angle * .pi / 180
        let p = CGMutablePath()
        for side in [0.0, Double.pi] {
            let t = CGFloat(a + side)
            p.move(to: CGPoint(x: c.x + cos(t) * r, y: c.y + sin(t) * r))
            p.addLine(to: CGPoint(x: c.x + cos(t) * (r - 5), y: c.y + sin(t) * (r - 5)))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        axis.path = p
        CATransaction.commit()
    }
}
