import UIKit
import NibEditing

/// Pointer first (`InputStyleMode`, the Mac): what a control needs that touch never did. A fill under the pointer, as
/// macOS toolbar buttons light up when hovered, in the control's own shape (`HoverShape`, the hover rule set); a
/// tooltip with the control's name (panels: `PointerPanel`). On the iPad and the iPhone every call here does nothing.
@MainActor enum PointerChrome {
    /// The hover fill of small controls: a light veil on dark chrome, a dark one on light chrome (macOS toolbar
    /// buttons). Dark is 7 %, not 11 %: hover stays below the nearest selected fill.
    nonisolated static let hoverFill = UIColor { @Sendable in $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.07) : UIColor(white: 0, alpha: 0.07) }
    /// The hover fill of large areas (a tab's pill, rows, tiles): softer, so hover never reads as selection. In dark
    /// the open tab's pill is only 7 levels over the bar (58 on 51); this tints to about 55.
    nonisolated static let hoverFillSoft = UIColor { @Sendable in $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.02) : UIColor(white: 0, alpha: 0.045) }
    /// The hover fill of rows and tile plates: their selection is far stronger than a tab's (an accent or grey fill), so
    /// in dark they take more than `hoverFillSoft` (2 % read as 4 levels on the dark sidebar, too faint to see).
    nonisolated static let hoverFillRow = UIColor { @Sendable in $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.05) : UIColor(white: 0, alpha: 0.045) }
    /// The hover fill of a control that already shows a translucent fill at rest (the open tab's close circle): strong
    /// enough to read over it at a glance.
    nonisolated static let hoverFillOverRest = UIColor { @Sendable in $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.16) : UIColor(white: 0, alpha: 0.09) }

    /// Hover for `view`: a fill `inset` inside its bounds with `corner` corners, under the view's own content, and
    /// `tooltip` as its tooltip when it is a control without one. Pointer-first devices only; once per view.
    /// `outset`: how far the fill reaches past the view's sides (a list row's text button, so the fill does not start at
    /// its text).
    static func install(on view: UIView, tooltip: String? = nil, corner: CGFloat = 8, inset: CGFloat = 0, outset: CGFloat = 0) {
        install(on: view, tooltip: tooltip, shape: .bounds(corner: corner, inset: inset, outset: outset))
    }

    /// Hover for `view` in `shape` (the rule set in `HoverShape`): the highlight follows what the control shows, not
    /// its hit target. Pointer-first devices only; once per view (`setShape` changes it later).
    /// `deepen`: a filled button (Done, Add Page, a black value pill) deepens its own fill instead (one highlight per
    /// control); a fill under an opaque one would never show.
    static func install(on view: UIView, tooltip: String? = nil, shape: HoverShape, deepen: Bool = false) {
        guard InputStyleMode.isPointerFirst else { return installSystemHover(on: view, shape: shape) }
        if let tooltip, let control = view as? UIControl, control.toolTip == nil { control.toolTip = tooltip }
        guard fill(of: view) == nil else { return }
        let fill = HoverFill(shape: shape)
        fill.deepens = deepen
        view.insertSubview(fill, at: 0)
        fill.place(in: view)
        view.addGestureRecognizer(UIHoverGestureRecognizer(target: HoverTarget.shared, action: #selector(HoverTarget.hover(_:))))
    }

    /// A stronger or softer hover colour for `view` (the open tab's close circle, which has a fill at rest).
    static func setColor(_ color: UIColor, on view: UIView) {
        fill(of: view)?.backgroundColor = color
    }

    /// A new hover shape for `view` (a `ChromeButton` whose default, its bounds, is larger than what it shows).
    static func setShape(_ shape: HoverShape, on view: UIView) {
        if view.hoverStyle != nil { installSystemHover(on: view, shape: shape) }
        guard let fill = fill(of: view) else { return }
        fill.shape = shape
        fill.place(in: view)
    }

    /// The iPad (a trackpad or mouse pointer, and a hovering Apple Pencil): the system's own highlight
    /// (`UIHoverStyle`, iPadOS 26's highlight under an arrow pointer) in the same shape as the Mac's fill, never our
    /// fill under a system effect (rule 10). The iPhone has no hover; the Mac draws its own (`HoverFill`).
    static func installSystemHover(on view: UIView, shape: HoverShape) {
        guard UIDevice.current.userInterfaceIdiom == .pad, !ProcessInfo.processInfo.isMacCatalystApp,
              !ProcessInfo.processInfo.isiOSAppOnMac else { return }
        view.hoverStyle = UIHoverStyle(effect: .highlight, shape: UIShape(HoverShapeProvider(shape: shape, view: view)))
    }

    /// A `HoverShape` for the system's hover effect, resolved against the view's bounds and its glyph when shown.
    struct HoverShapeProvider: UIShapeProvider {
        let shape: HoverShape
        weak var view: UIView?

        func resolve(in context: UIShape.ResolutionContext) -> UIShape.Resolved {
            let bounds = context.contentShape.boundingRect
            let glyph: CGPoint? = MainActor.assumeIsolated {
                guard let view, let image = (view as? UIButton)?.imageView, image.superview != nil, !image.isHidden,
                      !image.bounds.isEmpty else { return nil }
                return image.convert(CGPoint(x: image.bounds.midX, y: image.bounds.midY), to: view)
            }
            let frame = shape.frame(in: bounds, glyphCenter: glyph)
            return UIShape.fixedRect(frame, cornerRadius: shape.corner(for: frame), cornerCurve: .continuous)
                .resolve(in: context)
        }

        static func == (a: Self, b: Self) -> Bool { a.shape == b.shape && a.view === b.view }
    }

    private static func fill(of view: UIView) -> HoverFill? {
        view.subviews.first { $0 is HoverFill } as? HoverFill
    }

    /// Whether the pointer is over `view` (a control with hover installed).
    static func isHovered(_ view: UIView) -> Bool { fill(of: view)?.isOn ?? false }

    /// `color` as a hovered fill: a dark fill lifts 12 % toward white, any other deepens 8 % toward black.
    /// Not isolated: SwiftUI resolves colours off the main thread (a main-actor closure here crashed the Mac copy).
    nonisolated static func deepened(_ color: UIColor) -> UIColor {
        UIColor { @Sendable traits in
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            guard color.resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a) else { return color }
            let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
            let (to, k): (CGFloat, CGFloat) = lum < 0.15 ? (1, 0.12) : (0, 0.08)
            return UIColor(red: r + (to - r) * k, green: g + (to - g) * k, blue: b + (to - b) * k, alpha: a)
        }
    }

    /// Applies hover to a deepening button: its configuration's background turns `deepened` while hovered.
    private static func applyDeepen(_ on: Bool, to button: UIButton) {
        guard var c = button.configuration else { return }
        c.background.backgroundColorTransformer = on ? UIConfigurationColorTransformer { PointerChrome.deepened($0) } : nil
        UIView.transition(with: button, duration: on ? HoverShape.fadeIn : HoverShape.fadeOut,
                          options: [.transitionCrossDissolve, .allowUserInteraction, .beginFromCurrentState]) {
            button.configuration = c
        }
    }

    /// Tooltips for the icon-only buttons under `root` that have none: their spoken name (a panel's close, back and
    /// tile buttons). Pointer-first devices only.
    /// `renaming`: a tooltip other than the spoken name, by spoken name.
    static func nameIconButtons(in root: UIView, renaming: [String: String] = [:]) {
        guard InputStyleMode.isPointerFirst else { return }
        func walk(_ v: UIView) {
            if let b = v as? UIButton, b.toolTip == nil, b.currentImage != nil || b.configuration?.image != nil,
               (b.configuration?.title ?? b.currentTitle ?? "").isEmpty, b.configuration?.attributedTitle == nil,
               let label = b.accessibilityLabel, !label.isEmpty {
                b.toolTip = renaming[label] ?? label
            }
            v.subviews.forEach(walk)
        }
        walk(root)
    }

    /// The Mac's cursor (`NSCursor` through the runtime; Catalyst has no pointing hand among its pointer shapes):
    /// `pointingHandCursor` while a click would follow a link, `IBeamCursor` to give text its cursor back.
    static func setMacCursor(_ name: String) {
        guard ProcessInfo.processInfo.isMacCatalystApp, let cls = NSClassFromString("NSCursor") as? NSObject.Type,
              let cursor = cls.perform(NSSelectorFromString(name))?.takeUnretainedValue() as? NSObject else { return }
        cursor.perform(NSSelectorFromString("set"))
    }

    /// How a panel lines up with its button (`PointerPanel`).
    enum Edge { case leading, center, trailing }

    /// Hides `view`'s hover fill: a menu or popover from it took the pointer, so no hover end arrives.
    static func endHover(on view: UIView) {
        fill(of: view)?.show(false, animated: false)
    }

    /// Fades `view` (a hover highlight drawn by its owner, such as a tab's pill) in or out on the rule set's timing.
    static func fade(_ view: UIView, in on: Bool) {
        UIView.animate(withDuration: on ? HoverShape.fadeIn : HoverShape.fadeOut, delay: 0,
                       options: [.beginFromCurrentState, .allowUserInteraction, on ? .curveEaseOut : .curveEaseInOut]) {
            view.alpha = on ? 1 : 0
        }
    }

    private final class HoverFill: UIView {
        var shape: HoverShape
        var deepens = false
        private(set) var isOn = false

        init(shape: HoverShape) {
            self.shape = shape
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
            backgroundColor = PointerChrome.hoverFill
            layer.cornerCurve = .continuous
            alpha = 0
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        /// Its frame in `host`: the shape around the host's glyph (a button's image), else around its centre.
        func place(in host: UIView) {
            var glyph: CGPoint?
            if let image = (host as? UIButton)?.imageView, image.superview != nil, !image.isHidden, !image.bounds.isEmpty {
                glyph = image.convert(CGPoint(x: image.bounds.midX, y: image.bounds.midY), to: host)
            }
            let f = shape.frame(in: host.bounds, glyphCenter: glyph)
            if frame != f { frame = f }
            let corner = shape.corner(for: f)
            if layer.cornerRadius != corner { layer.cornerRadius = corner }
        }

        func show(_ on: Bool, animated: Bool = true) {
            guard on != isOn else { return }
            isOn = on
            if deepens {
                if let button = superview as? UIButton { PointerChrome.applyDeepen(on, to: button) }
                return
            }
            if let host = superview, on {
                place(in: host)
                host.sendSubviewToBack(self)
            }
            if animated { PointerChrome.fade(self, in: on) } else {
                layer.removeAllAnimations()
                alpha = on ? 1 : 0
            }
        }
    }

    private final class HoverTarget: NSObject {
        static let shared = HoverTarget()

        @objc func hover(_ g: UIHoverGestureRecognizer) {
            guard let view = g.view, let fill = PointerChrome.fill(of: view) else { return }
            let enabled = (view as? UIControl)?.isEnabled ?? true
            fill.show(enabled && (g.state == .began || g.state == .changed))
        }
    }
}
