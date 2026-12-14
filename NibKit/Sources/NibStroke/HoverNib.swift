import Foundation

/// The nib a hover preview shows for a tool, customised for the tool in use: the shape the engine draws one
/// sample of that tool with, at the width a stroke gets. It is read from the same `StrokeStyle` the engine draws
/// with, so a change to a tool's model (its width rule, the fountain's flat nib, the pencil's nib) reaches the
/// preview too.
///
/// - Ball pen, brush, highlighter, pencil: a round dot `width` across (the engine's radius is `width / 2`
///   for all of them at rest; the highlighter's ends are round).
/// - Fountain pen: the flat nib (`FlatNib`), an ellipse `width` long along `angle` + pi/2 and
///   `ratio` x `width` along `angle`, where `angle` is the Pencil Pro's roll under React to Pen Rotation and
///   the no-roll angle (pi/6) otherwise.
/// - Eraser: a ring as wide as the eraser (Precision, Standard); the Stroke eraser a small x.
public struct HoverNib: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// A filled nib in the ink's colour.
        case ink
        /// The eraser's outline.
        case ring
        /// The Stroke eraser's small x (it takes whole strokes, not a circle of ink).
        case cross
    }

    public var kind: Kind
    /// Length of the major axis, page points.
    public var width: Double
    /// Minor over major axis (1: round).
    public var ratio: Double
    /// Direction of the major axis, radians (page coordinates, y down). Unused when round.
    public var angle: Double
    /// The angle follows the Pencil's roll while it hovers (the fountain with React to Pen Rotation).
    public var followsRoll: Bool

    public init(kind: Kind = .ink, width: Double, ratio: Double = 1, angle: Double = 0, followsRoll: Bool = false) {
        self.kind = kind
        self.width = width.isFinite ? max(width, 0) : 0
        self.ratio = ratio.isFinite ? min(max(ratio, 0.01), 1) : 1
        self.angle = angle.isFinite ? angle : 0
        self.followsRoll = followsRoll
    }

    public var isRound: Bool { ratio >= 1 }

    /// The nib of a stroke drawn with `style` (page points; `style` already sized for the page).
    public static func ink(_ style: StrokeStyle) -> HoverNib {
        let w = 2 * BallPen.radius(width: style.width)
        switch style.tool {
        case .fountainPen:
            let nib = FlatNib(flatness: style.feel?.tipFlatness ?? 1.0 / 3)
            return HoverNib(width: w, ratio: nib.ratio, angle: nib.angle + .pi / 2, followsRoll: style.followsRoll)
        case .brushPen where (style.feel?.tipFlatness ?? 0) > 0:
            // A flattened brush shows its nib as its strokes draw it.
            let nib = FlatNib(flatness: style.feel?.tipFlatness ?? 0)
            return HoverNib(width: w, ratio: nib.ratio, angle: nib.angle + .pi / 2, followsRoll: style.followsRoll)
        case .ballPen, .brushPen, .highlighter, .pencil:
            return HoverNib(width: w)
        }
    }

    /// The eraser: a ring `diameter` page points across.
    public static func eraser(diameter: Double) -> HoverNib {
        HoverNib(kind: .ring, width: diameter)
    }

    /// The Stroke eraser: a small x at the tip.
    public static let strokeEraser = HoverNib(kind: .cross, width: 9)

    /// The major axis direction for a Pencil at `roll` (radians; nil without roll): the fountain's nib turns
    /// with the roll as its strokes do (`StrokeBuilder` stores the roll itself as the nib angle).
    public func angle(roll: Double?) -> Double {
        guard followsRoll, let roll, roll.isFinite else { return angle }
        return remainder(roll, 2 * .pi) + .pi / 2
    }
}
