import CoreGraphics

/// The hover rule set: what a control shows while a
/// pointer (the Mac, an iPad trackpad or mouse) or a hovering Apple Pencil is over it.
///
/// - The highlight is the control's own visible shape, never its hit target: a circle for a round control, a rounded
///   square around an icon, the pill for a tab, the row's own inset shape for a list row.
/// - It never leaves the control's visible container (`fits(_:in:)`).
/// - One highlight per control: a control with a resting fill deepens that fill instead of adding a second shape.
/// - It fades in quickly and out a little slower, and nothing moves or scales on the Mac.
public enum HoverShape: Sendable, Equatable {
    /// The view's bounds, `inset` in on every side, `outset` out to the left and right (a list row's text button, so
    /// the fill does not start at its text), with `corner` corners.
    case bounds(corner: CGFloat, inset: CGFloat = 0, outset: CGFloat = 0)
    /// A `width` x `height` rounded rectangle centred on the control's glyph (an icon button whose hit target is
    /// larger than what it shows).
    case centered(width: CGFloat, height: CGFloat, corner: CGFloat)
    /// A circle of `diameter` centred on the control's glyph (a round button: a tab's close X).
    case circle(diameter: CGFloat)
    /// The view's bounds, `dx` in at the left and right and `dy` at the top and bottom (a tool's 36 pt tile inside its
    /// 46 x 44 button, a slot's selected fill).
    case inset(dx: CGFloat, dy: CGFloat, corner: CGFloat)
    /// The view's bounds, `inset` in on every side, with fully round ends (a capsule button).
    case capsule(inset: CGFloat = 0)

    /// The highlight's frame in the control's own coordinates: `bounds` is the control's, `glyphCenter` the centre of
    /// what it shows (its image), or nil for the bounds' centre.
    public func frame(in bounds: CGRect, glyphCenter: CGPoint? = nil) -> CGRect {
        let c = glyphCenter ?? CGPoint(x: bounds.midX, y: bounds.midY)
        switch self {
        case let .bounds(_, inset, outset):
            return bounds.insetBy(dx: inset - outset, dy: inset)
        case let .centered(width, height, _):
            return CGRect(x: c.x - width / 2, y: c.y - height / 2, width: width, height: height)
        case let .circle(d):
            return CGRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d)
        case let .inset(dx, dy, _):
            return bounds.insetBy(dx: dx, dy: dy)
        case let .capsule(inset):
            return bounds.insetBy(dx: inset, dy: inset)
        }
    }

    /// The corner radius of the highlight when its frame is `frame`.
    public func corner(for frame: CGRect) -> CGFloat {
        switch self {
        case let .bounds(corner, _, _), let .centered(_, _, corner), let .inset(_, _, corner): corner
        case let .circle(d): d / 2
        case .capsule: min(frame.width, frame.height) / 2
        }
    }

    /// Whether `frame` stays inside `container` (both in one coordinate space), allowing half a point for rounding.
    public static func fits(_ frame: CGRect, in container: CGRect) -> Bool {
        container.insetBy(dx: -0.5, dy: -0.5).contains(frame)
    }

    /// Fade in, in seconds: quick, so the highlight answers the pointer at once.
    public static let fadeIn: Double = 0.08
    /// Fade out, in seconds: a little slower, so sweeping across a row of buttons does not flicker.
    public static let fadeOut: Double = 0.16

    /// Shared sizes of the rule set, in app points (iPad points; the Mac draws them at 77 %).
    public enum Size {
        /// The tab row: an icon button's highlight is as tall as the open tab's pill (28 pt in the Mac title row).
        public static let tabRowIcon: CGFloat = 28
        /// Rounded squares around icons.
        public static let iconCorner: CGFloat = 8
        /// A tab's close X: the 18 pt circle the open tab already shows at rest.
        public static let closeCircle: CGFloat = 18
        /// An icon button with no selected fill of its own, outside the tab row: a 32 pt rounded square on its glyph.
        public static let icon: CGFloat = 32
        /// The toolbar's tools: the 36 pt tile the selected tool sits on.
        public static let toolTile: CGFloat = 36
    }
}
