import UIKit
import NibFormat
import NibEditing
import NibStroke
import NibInk

/// The picture and name of a saved pen style, shared by the pen popover's tiles, the Edit Saved
/// Styles list and the squeeze palette: the pen popover's sample curve (`PenOptionsSample`) drawn by Nib Ink as the
/// pen draws it, in the style's own colour, width, pen type and line style, on a small white card so dark and light
/// inks both show. Cached per style look.
enum SavedStylePreview {
    /// The image's size in points (the pen sample's 220 x 100 curve).
    static let size = CGSize(width: PenOptionsSample.imageWidth, height: PenOptionsSample.imageHeight)

    /// The state the pen draws `style` with: `state` with the style applied (its feel sliders and settings stay).
    static func penState(_ style: SavedPenStyle, in state: ToolState) -> ToolState {
        state.applying(style)
    }

    static func image(_ style: SavedPenStyle, in state: ToolState) -> UIImage? {
        let pen = penState(style, in: state)
        guard var stroke = InkEngine.style(for: pen) else { return nil }
        stroke.dash = EditorViewController.penDash(style.dash)
        let key = "\(style.penType.rawValue).\(style.color.hex).\(stroke.width).\(String(describing: stroke.dash)).\(String(describing: stroke.feel)).\(stroke.stabilization)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let tuning = InkEngine.tuning(for: stroke, pageWidth: InkEngine.referencePageWidth)
        guard let sample = PenOptionsSample.stroke(stroke, tuning: tuning) else { return nil }
        let k = PenOptionsSample.scale(stroke.tool)
        let format = UIGraphicsImageRendererFormat.preferred()
        format.scale = 2
        let made = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            ctx.cgContext.scaleBy(x: k, y: k)
            EngineInk.drawVector([sample], in: ctx.cgContext)
        }
        cache.setObject(made, forKey: key)
        return made
    }

    private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 48
        return c
    }()

    /// "Ball Pen, 0.9 mm, Dashed": the pen, the width as the thickness slots name it, the line style.
    static func label(_ style: SavedPenStyle, in state: ToolState) -> String {
        let pen = penState(style, in: state)
        let width = ToolOptionsBar.millimetres(pen.pen.width, for: pen)
        return "\(style.penType.title), \(width), \(dashTitle(style.dash))"
    }

    static func dashTitle(_ dash: ShapeDash) -> String {
        switch dash {
        case .solid: "Solid"
        case .dashed: "Dashed"
        case .dotted: "Dotted"
        case .dashDotted: "Dash-Dot"
        default: dash.rawValue.capitalized
        }
    }

    /// The style's picture on a small white card with a hairline edge (white ink still shows against it).
    final class Swatch: UIView {
        private let imageView = UIImageView()
        /// A wider edge (the chosen style's ring); nil: one device pixel of the display the swatch is on.
        var edgeWidth: CGFloat? {
            didSet { layer.borderWidth = edgeWidth ?? DisplayPixel.width(of: self) }
        }

        init() {
            super.init(frame: .zero)
            backgroundColor = .white
            layer.cornerRadius = 12
            layer.cornerCurve = .continuous
            DisplayPixel.follow(self) { [weak self] scale in
                guard let self else { return }
                layer.borderWidth = edgeWidth ?? 1 / max(scale, 1)
            }
            layer.borderColor = UIColor(white: 0, alpha: 0.15).cgColor
            clipsToBounds = true
            isUserInteractionEnabled = false
            imageView.contentMode = .scaleAspectFit
            imageView.translatesAutoresizingMaskIntoConstraints = false
            addSubview(imageView)
            NSLayoutConstraint.activate([
                imageView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
                imageView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
                imageView.topAnchor.constraint(equalTo: topAnchor, constant: 2),
                imageView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            ])
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        func show(_ style: SavedPenStyle, in state: ToolState) {
            imageView.image = SavedStylePreview.image(style, in: state)
        }
    }
}

extension SavedStylePreview {
    /// The style's picture on a white rounded card, as one image of `size` (list rows, palette items).
    static func cardImage(_ style: SavedPenStyle, in state: ToolState, size: CGSize) -> UIImage? {
        guard let picture = image(style, in: state) else { return nil }
        let format = UIGraphicsImageRendererFormat.preferred()
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let card = UIBezierPath(roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: 0.5, dy: 0.5),
                                    cornerRadius: min(size.height / 2.5, 12))
            UIColor.white.setFill()
            card.fill()
            UIColor(white: 0, alpha: 0.15).setStroke()
            card.lineWidth = 1 / max(format.scale, 1)
            card.stroke()
            let inner = CGRect(origin: .zero, size: size).insetBy(dx: 3, dy: 1.5)
            let k = min(inner.width / picture.size.width, inner.height / picture.size.height)
            let w = picture.size.width * k, h = picture.size.height * k
            picture.draw(in: CGRect(x: inner.midX - w / 2, y: inner.midY - h / 2, width: w, height: h))
        }.withRenderingMode(.alwaysOriginal)
    }
}
