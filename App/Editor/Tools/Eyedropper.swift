import UIKit
import NibFormat
import NibEditing

/// The eyedropper samples any colour in the document. The picker closes, a loupe
/// follows the finger or Pencil over the page and shows the colour under it; lifting picks it for the
/// selected colour slot. Escape or a tap outside the pages cancels.
final class EyedropperOverlay: UIView {
    var onPick: ((RGBA) -> Void)?
    var onCancel: (() -> Void)?
    /// What is sampled: the page area (not the chrome or this overlay).
    private weak var source: UIView?
    private let loupe = UIView()
    private let swatch = UIView()
    private var snapshot: UIImage?

    init(source: UIView) {
        self.source = source
        super.init(frame: .zero)
        backgroundColor = UIColor(white: 0, alpha: 0.001)
        accessibilityIdentifier = "editor.eyedropper"
        accessibilityLabel = "Eyedropper. Touch a colour on the page."
        loupe.frame = CGRect(x: 0, y: 0, width: 64, height: 64)
        loupe.layer.cornerRadius = 32
        loupe.layer.borderWidth = 3
        loupe.layer.borderColor = UIColor.white.cgColor
        loupe.layer.shadowColor = UIColor.black.cgColor
        loupe.layer.shadowOpacity = 0.35
        loupe.layer.shadowRadius = 6
        loupe.isHidden = true
        loupe.isUserInteractionEnabled = false
        swatch.frame = loupe.bounds.insetBy(dx: 3, dy: 3)
        swatch.layer.cornerRadius = swatch.bounds.width / 2
        loupe.addSubview(swatch)
        addSubview(loupe)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// One picture of the page area, taken when the touch starts: sampling a picture is cheap and
    /// never asks PencilKit or the paper tiles to draw while the finger moves.
    private func takeSnapshot() {
        guard let source else { return }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        snapshot = UIGraphicsImageRenderer(bounds: source.bounds, format: format).image { _ in
            source.drawHierarchy(in: source.bounds, afterScreenUpdates: false)
        }
    }

    private func color(at p: CGPoint) -> RGBA? {
        guard let source, let cg = snapshot?.cgImage else { return nil }
        let q = convert(p, to: source)
        let x = Int(q.x), y = Int(q.y)
        guard x >= 0, y >= 0, x < cg.width, y < cg.height, let crop = cg.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)) else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let a = Double(px[3]) / 255
        guard a > 0 else { return nil }
        return RGBA(red: Double(px[0]) / 255 / a, green: Double(px[1]) / 255 / a, blue: Double(px[2]) / 255 / a)
    }

    private func track(_ p: CGPoint) {
        loupe.isHidden = false
        // Above the touch, so the finger does not cover it.
        loupe.center = CGPoint(x: p.x, y: max(40, p.y - 70))
        swatch.backgroundColor = color(at: p)?.uiColor ?? .clear
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first else { return }
        takeSnapshot()
        track(t.location(in: self))
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first else { return }
        track(t.location(in: self))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first else { return }
        if let c = color(at: t.location(in: self)) { onPick?(c) } else { onCancel?() }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        onCancel?()
    }
}

extension EditorViewController {
    /// Samples a colour on the page into the selected colour slot.
    func startEyedropper() {
        guard tools.tool.isInking else { return }
        let overlay = EyedropperOverlay(source: stack)
        overlay.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(overlay)
        NSLayoutConstraint.activate([
            overlay.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            overlay.topAnchor.constraint(equalTo: stack.topAnchor),
            overlay.bottomAnchor.constraint(equalTo: stack.bottomAnchor),
        ])
        overlay.onPick = { [weak self, weak overlay] color in
            overlay?.removeFromSuperview()
            guard let self else { return }
            var t = tools
            t.setSelectedColor(color)
            apply(t)
        }
        overlay.onCancel = { [weak overlay] in overlay?.removeFromSuperview() }
        UIAccessibility.post(notification: .screenChanged, argument: overlay)
    }
}
