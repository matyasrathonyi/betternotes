import UIKit
import NibFormat
import NibEditing

/// The colour wheel mode: a thin hue ring with a white handle, and inside it a
/// disc of saturation (left to right) and brightness (top to bottom) for that hue, with a ringed
/// handle on the current colour. Drawn with Core Animation gradients (no bitmaps, nothing redrawn
/// per frame on the CPU); dragging either handle reports a colour.
final class ColorWheelView: UIView {
    /// Live while dragging; `ended` is true on the last call of a drag.
    var onChange: ((_ color: RGBA, _ ended: Bool) -> Void)?

    private(set) var hue: Double = 0
    private(set) var saturation: Double = 0
    private(set) var brightness: Double = 0

    private let ring = CAGradientLayer()
    private let ringMask = CAShapeLayer()
    private let disc = CALayer()
    private let whiteRamp = CAGradientLayer()
    private let blackRamp = CAGradientLayer()
    private let hueHandle = UIView()
    private let colorHandle = UIView()
    private enum Drag { case ring, disc }
    private var drag: Drag?
    var isTracking: Bool { drag != nil }

    static let ringWidth: CGFloat = 7
    static let side: CGFloat = 200

    override init(frame: CGRect) {
        super.init(frame: frame)
        ring.type = .conic
        ring.startPoint = CGPoint(x: 0.5, y: 0.5)
        ring.endPoint = CGPoint(x: 1, y: 0.5)
        // Conic gradients run clockwise on screen; the hues run anticlockwise from red at
        // three o'clock (yellow top right, cyan left, magenta bottom right).
        ring.colors = stride(from: 12, through: 0, by: -1).map {
            ColorPalette.hsb(hue: Double($0) / 12, saturation: 1, brightness: 1).uiColor.cgColor
        }
        ringMask.fillRule = .evenOdd
        ring.mask = ringMask
        layer.addSublayer(ring)
        whiteRamp.colors = [UIColor.white.cgColor, UIColor.white.withAlphaComponent(0).cgColor]
        whiteRamp.startPoint = CGPoint(x: 0, y: 0.5)
        whiteRamp.endPoint = CGPoint(x: 1, y: 0.5)
        blackRamp.colors = [UIColor.black.withAlphaComponent(0).cgColor, UIColor.black.cgColor]
        disc.addSublayer(whiteRamp)
        disc.addSublayer(blackRamp)
        disc.masksToBounds = true
        layer.addSublayer(disc)
        for (handle, size) in [(hueHandle, CGFloat(26)), (colorHandle, CGFloat(26))] {
            handle.bounds = CGRect(x: 0, y: 0, width: size, height: size)
            handle.layer.cornerRadius = size / 2
            handle.isUserInteractionEnabled = false
            handle.layer.shadowColor = UIColor.black.cgColor
            handle.layer.shadowOpacity = 0.3
            handle.layer.shadowRadius = 2
            handle.layer.shadowOffset = CGSize(width: 0, height: 1)
            addSubview(handle)
        }
        hueHandle.backgroundColor = .white
        colorHandle.layer.borderColor = UIColor.white.cgColor
        colorHandle.layer.borderWidth = 2.5
        isAccessibilityElement = true
        accessibilityLabel = "Color wheel"
        accessibilityTraits = .adjustable
        accessibilityIdentifier = "color.wheel"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var intrinsicContentSize: CGSize { CGSize(width: Self.side, height: Self.side) }

    func set(_ color: RGBA) {
        let hsb = ColorPalette.hsbComponents(of: color)
        // A grey keeps the hue the ring already shows.
        if hsb.saturation > 0.001 { hue = hsb.hue }
        saturation = hsb.saturation
        brightness = hsb.brightness
        updateLayers()
    }

    private var center_: CGPoint { CGPoint(x: bounds.midX, y: bounds.midY) }
    private var outerRadius: CGFloat { min(bounds.width, bounds.height) / 2 - 13 }
    private var discRect: CGRect {
        let r = outerRadius - Self.ringWidth - 20
        return CGRect(x: center_.x - r, y: center_.y - r, width: r * 2, height: r * 2)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ring.frame = bounds
        let path = UIBezierPath(arcCenter: center_, radius: outerRadius, startAngle: 0, endAngle: .pi * 2, clockwise: true)
        path.append(UIBezierPath(arcCenter: center_, radius: outerRadius - Self.ringWidth, startAngle: 0,
                                 endAngle: .pi * 2, clockwise: true))
        ringMask.path = path.cgPath
        disc.frame = discRect
        disc.cornerRadius = discRect.width / 2
        whiteRamp.frame = disc.bounds
        blackRamp.frame = disc.bounds
        CATransaction.commit()
        updateLayers()
    }

    private func updateLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        disc.backgroundColor = ColorPalette.hsb(hue: hue, saturation: 1, brightness: 1).uiColor.cgColor
        CATransaction.commit()
        let angle = hue * .pi * 2
        let mid = outerRadius - Self.ringWidth / 2
        hueHandle.center = CGPoint(x: center_.x + CGFloat(cos(angle)) * mid, y: center_.y - CGFloat(sin(angle)) * mid)
        let d = discRect
        var p = CGPoint(x: d.minX + CGFloat(saturation) * d.width, y: d.minY + CGFloat(1 - brightness) * d.height)
        p = Self.clamp(p, toCircle: CGPoint(x: d.midX, y: d.midY), radius: d.width / 2)
        colorHandle.center = p
        colorHandle.backgroundColor = current.uiColor
        accessibilityValue = ColorPalette.name(of: current)
    }

    var current: RGBA { ColorPalette.hsb(hue: hue, saturation: saturation, brightness: brightness) }

    static func clamp(_ p: CGPoint, toCircle c: CGPoint, radius r: CGFloat) -> CGPoint {
        let dx = p.x - c.x, dy = p.y - c.y
        let len = (dx * dx + dy * dy).squareRoot()
        guard len > r, len > 0 else { return p }
        return CGPoint(x: c.x + dx / len * r, y: c.y + dy / len * r)
    }

    // MARK: Touch

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let p = touches.first?.location(in: self) else { return }
        let dx = p.x - center_.x, dy = p.y - center_.y
        let distance = (dx * dx + dy * dy).squareRoot()
        drag = distance > discRect.width / 2 + 8 ? .ring : .disc
        track(p, ended: false)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let p = touches.first?.location(in: self) else { return }
        track(p, ended: false)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let p = touches.first?.location(in: self) { track(p, ended: true) }
        drag = nil
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        if drag != nil { onChange?(current, true) }
        drag = nil
    }

    private func track(_ p: CGPoint, ended: Bool) {
        switch drag {
        case .ring:
            var a = atan2(Double(center_.y - p.y), Double(p.x - center_.x))
            if a < 0 { a += .pi * 2 }
            hue = a / (.pi * 2)
            // A grey picked on the ring gets colour, the handle jumping into the disc.
            if saturation < 0.05 { saturation = 1; brightness = max(brightness, 0.6) }
        case .disc:
            let d = discRect
            let q = Self.clamp(p, toCircle: CGPoint(x: d.midX, y: d.midY), radius: d.width / 2)
            saturation = Double(min(max((q.x - d.minX) / d.width, 0), 1))
            brightness = Double(1 - min(max((q.y - d.minY) / d.height, 0), 1))
        case nil:
            return
        }
        updateLayers()
        onChange?(current, ended)
    }

    override func accessibilityIncrement() { nudge(0.1) }
    override func accessibilityDecrement() { nudge(-0.1) }
    private func nudge(_ by: Double) {
        brightness = min(max(brightness + by, 0), 1)
        updateLayers()
        onChange?(current, true)
    }
}
