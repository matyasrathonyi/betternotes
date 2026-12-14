import UIKit
import NibEditing

/// Laser Pointer: a tool
/// in the tool row that points without writing. `Dot` shows a glowing red dot under the pen or
/// finger; `Line` draws a glowing red trail that fades after the pen lifts. Nothing is saved and
/// nothing goes on the undo stack. While it is on, ink, lasso and text input are off, the options
/// capsule goes (the empty navy strip shows), and two fingers still scroll and zoom.
/// A second tap on the selected button opens the `Laser Pointer` popover with the two types.
@MainActor
final class LaserController: NSObject {
    private weak var stack: PageStackView?
    private let overlay = LaserOverlayView()
    /// One touch, from the moment it lands (a tap still shows the dot for a moment) until it lifts.
    private lazy var press: UILongPressGestureRecognizer = {
        let g = UILongPressGestureRecognizer(target: self, action: #selector(pressed(_:)))
        g.minimumPressDuration = 0
        g.allowableMovement = .greatestFiniteMagnitude
        g.isEnabled = false
        return g
    }()

    private(set) var isActive = false
    var mode: ToolState.LaserMode = .dot
    /// One finger points only when one finger draws (Settings); otherwise only the Pencil does.
    var fingerPoints = true { didSet { applyTouchTypes() } }

    init(stack: PageStackView, in host: UIView) {
        self.stack = stack
        super.init()
        overlay.isUserInteractionEnabled = false
        overlay.accessibilityIdentifier = "editor.laser"
        overlay.translatesAutoresizingMaskIntoConstraints = false
        host.insertSubview(overlay, aboveSubview: stack)
        NSLayoutConstraint.activate([
            overlay.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            overlay.topAnchor.constraint(equalTo: stack.topAnchor),
            overlay.bottomAnchor.constraint(equalTo: stack.bottomAnchor),
        ])
        press.delegate = self
        stack.addGestureRecognizer(press)
        applyTouchTypes()
    }

    func setActive(_ on: Bool) {
        guard on != isActive else { return }
        isActive = on
        press.isEnabled = on
        if !on { overlay.clear() }
        overlay.accessibilityValue = on ? overlay.debugState : nil
    }

    private func applyTouchTypes() {
        let types: [NSNumber] = fingerPoints
            ? [UITouch.TouchType.direct, .pencil, .indirectPointer].map { NSNumber(value: $0.rawValue) }
            : [UITouch.TouchType.pencil, .indirectPointer].map { NSNumber(value: $0.rawValue) }
        press.allowedTouchTypes = types
    }

    @objc private func pressed(_ g: UILongPressGestureRecognizer) {
        let p = g.location(in: overlay)
        switch g.state {
        case .began:
            // Nothing under the laser may ink, whatever turned a canvas back on.
            stack?.cancelInkForLaser()
            overlay.begin(at: p, mode: mode)
        case .changed: overlay.move(to: p)
        case .ended, .cancelled, .failed: overlay.end()
        default: break
        }
    }

    #if DEBUG
    /// Test hook: the overlay's state ("dot", "line:<n>", "fading:<n>", "none").
    var debugState: String { overlay.debugState }

    #if DEBUG
    /// R9 test hook: a dot or a trail through `points` (editor view coordinates) held on screen until
    /// the next sample or a laser stroke, so a screenshot can be taken (WDA cannot shoot mid-drag).
    func showSample(_ mode: ToolState.LaserMode, points: [CGPoint]) {
        overlay.clear()
        guard let first = points.first, let host = overlay.superview else { return }
        overlay.begin(at: host.convert(first, to: overlay), mode: mode)
        for p in points.dropFirst() { overlay.move(to: host.convert(p, to: overlay)) }
    }
    #endif
    #endif
}

extension LaserController: UIGestureRecognizerDelegate {
    /// The trail never "gives up" because another recogniser (the page's drawing, the two
    /// finger scroll) took the touch; the laser runs alongside them.
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}

/// Draws the laser: Dot is a small red dot with a white-hot
/// centre and a soft glow, gone in the frame the pen lifts. Line keeps the whole trail at full
/// strength while the pen is down (no tail shrink, tested to 4.5 s), holds about 300 ms after lift,
/// then fades as one on an S-curve over about 370 ms. A new trail starts while the old one fades.
/// The trail: a white core about 4 pt, a solid red band about 5 pt each side, a short red glow.
final class LaserOverlayView: UIView {
    private static let red = UIColor(red: 1, green: 0.05, blue: 0.04, alpha: 1)
    /// Hold 300 ms, then fade 370 ms (they are short).
    static let lineHold: CFTimeInterval = 0.30
    static let lineFade: CFTimeInterval = 0.37
    private var dot: CALayer?
    private var trail: CALayer?
    private var trailParts: [CAShapeLayer] = []
    private var path = CGMutablePath()
    private var points = 0
    private var mode: ToolState.LaserMode = .dot
    private var fading = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isAccessibilityElement = true
        accessibilityLabel = "Laser pointer"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func begin(at p: CGPoint, mode: ToolState.LaserMode) {
        self.mode = mode
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        switch mode {
        case .dot:
            let d = dot ?? makeDot()
            d.removeAllAnimations()
            d.isHidden = false
            d.opacity = 1
            d.position = p
        case .line:
            makeTrail()
            path = CGMutablePath()
            path.move(to: p)
            path.addLine(to: p)
            points = 1
            trailParts.forEach { $0.path = path }
        }
        CATransaction.commit()
        updateAccessibility()
    }

    func move(to p: CGPoint) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        switch mode {
        case .dot: dot?.position = p
        case .line:
            path.addLine(to: p)
            points += 1
            trailParts.forEach { $0.path = path }
        }
        CATransaction.commit()
    }

    func end() {
        switch mode {
        case .dot:
            // R8: gone in this frame, no fade.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            dot?.isHidden = true
            CATransaction.commit()
        case .line:
            guard let trail else { break }
            self.trail = nil
            trailParts = []
            fadeOut(trail)
        }
        updateAccessibility()
    }

    func clear() {
        layer.sublayers?.forEach { $0.removeFromSuperlayer() }
        dot = nil
        trail = nil
        trailParts = []
        fading = 0
        updateAccessibility()
    }

    private func fadeOut(_ l: CALayer) {
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = 1
        a.toValue = 0
        a.beginTime = CACurrentMediaTime() + Self.lineHold
        a.duration = Self.lineFade
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        a.fillMode = .backwards
        fading += 1
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self, weak l] in
            l?.removeFromSuperlayer()
            guard let self else { return }
            fading = max(0, fading - 1)
            updateAccessibility()
        }
        l.opacity = 0
        l.add(a, forKey: "fade")
        CATransaction.commit()
    }

    private func makeDot() -> CALayer {
        // About 7 pt of solid red with a 1.5 pt white centre and a red glow out to about 16 pt.
        let d = CALayer()
        d.bounds = CGRect(x: 0, y: 0, width: 7, height: 7)
        d.cornerRadius = 3.5
        d.backgroundColor = Self.red.cgColor
        d.shadowColor = Self.red.cgColor
        d.shadowOpacity = 0.85
        d.shadowRadius = 4.5
        d.shadowOffset = .zero
        let core = CALayer()
        core.frame = CGRect(x: 2.75, y: 2.75, width: 1.5, height: 1.5)
        core.cornerRadius = 0.75
        core.backgroundColor = UIColor.white.cgColor
        d.addSublayer(core)
        d.isHidden = true
        layer.addSublayer(d)
        dot = d
        return d
    }

    private func makeTrail() {
        let t = CALayer()
        t.frame = bounds
        // R9 (keyframe 00241 at 2 px per pt, the trail's peak, half-intensity edges): red 14.5 pt
        // across with a 4 pt white core and a short pink glow (Nib measured 13.5 and 3.5 before).
        let glow = shape(width: 14, color: Self.red.withAlphaComponent(0.6))
        glow.shadowColor = Self.red.cgColor
        glow.shadowOpacity = 1
        glow.shadowRadius = 3.5
        glow.shadowOffset = .zero
        let band = shape(width: 13, color: Self.red)
        let core = shape(width: 4, color: .white)
        trailParts = [glow, band, core]
        trailParts.forEach(t.addSublayer)
        layer.addSublayer(t)
        trail = t
    }

    private func shape(width: CGFloat, color: UIColor) -> CAShapeLayer {
        let s = CAShapeLayer()
        s.frame = bounds
        s.fillColor = nil
        s.strokeColor = color.cgColor
        s.lineWidth = width
        s.lineCap = .round
        s.lineJoin = .round
        return s
    }

    var debugState: String {
        if let dot, !dot.isHidden { return "dot" }
        if trail != nil { return "line:\(points)" }
        if fading > 0 { return "fading:\(fading)" }
        return "none"
    }

    private func updateAccessibility() {
        accessibilityValue = debugState
    }
}

extension EditorViewController {
    /// The Laser Pointer button: the first tap turns the laser on; a tap on the selected button
    /// opens its popover (Dot or Line).
    func laserTapped() {
        if laser.isActive, let anchor = topBar.button(for: .laser) {
            showToolPopover(.laser, from: anchor)
            return
        }
        objects.leaveTextMode()
        if let popover = toolPopover, popover.isShowing { popover.dismiss(animated: false) }
        topBar.activeItem = .laser
    }

    /// The tool row's active item changed (another tool took over, or the laser was picked).
    func activeItemChanged(_ item: EditorToolbar.Item?) {
        let on = item == .laser
        guard on != laser.isActive else { return }
        laser.mode = tools.laserMode
        laser.fingerPoints = tools.fingerDraws
        laser.setActive(on)
        // A tool shadow on screen takes the laser's silhouette (or the tool's back) at once.
        HoverShadow.applyAll()
        topBar.button(for: .laser)?.accessibilityValue = on ? "1" : "0"
        // The lasso overlay would take the touches: off while pointing, back afterwards (Text and
        // Shapes set their own mode when they take over).
        if on, objects.mode == .lasso { objects.setMode(.off) }
        if !on, objects.mode == .off { objects.setMode(objects.restingMode) }
        updateInputState()
        updateOptionsVisibility()
    }
}

extension PageStackView {
    /// The laser's touch began. Every page's ink input is switched off again (turning a recogniser off mid
    /// stroke cancels the stroke without a commit), whatever turned it back on.
    func cancelInkForLaser() {
        for page in dataSource?.pages ?? [] {
            guard let canvas = slot(for: page.id)?.canvas else { continue }
            if canvas.inkInput.isEnabled { canvas.inkInput.isEnabled = false }
        }
    }
}
