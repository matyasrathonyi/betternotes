import CoreGraphics
import Foundation

/// The width slider's knob while a finger holds it: it grows upward into a tall pill whose bottom stays on the track,
/// with a dot near its top that shows the stroke's size.
///
/// Sizes in pixels at 2x: the resting knob is 56 px across, the pill
/// 104 x 176 px with fully round ends, its top 132 px and its bottom 44 px from the track's centre line, the dot's
/// centre 50 px under the pill's top. The dot is 16 px at 0.8 mm and 28 px at 1.45 mm.
public enum WidthPill {
    /// The resting knob's diameter.
    public static let restDiameter: CGFloat = 28
    public static let width: CGFloat = 52
    public static let height: CGFloat = 88
    /// Fully round ends.
    public static var cornerRadius: CGFloat { width / 2 }
    /// The pill's bottom under the track's centre line (the resting knob's is 14 pt).
    public static let bottomBelowTrack: CGFloat = 22
    /// The dot's centre under the pill's top.
    public static let dotBelowTop: CGFloat = 25
    /// The largest dot (a highlighter's widest line still fits the pill's round top).
    public static let maxDot: CGFloat = 40

    /// The knob's frame at `progress` from rest (0) to the full pill (1), for a knob centred at `knobCenter` (on the
    /// track's centre line). Its corners are always `frame.width / 2`.
    public static func frame(knobCenter c: CGPoint, progress: CGFloat = 1) -> CGRect {
        let t = min(max(progress, 0), 1)
        let w = lerp(restDiameter, width, t)
        let bottom = c.y + lerp(restDiameter / 2, bottomBelowTrack, t)
        let h = lerp(restDiameter, height, t)
        return CGRect(x: c.x - w / 2, y: bottom - h, width: w, height: h)
    }

    /// The dot's centre in a knob frame from `frame(knobCenter:progress:)`: the knob's centre at rest, `dotBelowTop`
    /// under the pill's top when grown.
    public static func dotCenter(knobCenter c: CGPoint, progress: CGFloat = 1) -> CGPoint {
        let t = min(max(progress, 0), 1)
        let pill = frame(knobCenter: c, progress: 1)
        return CGPoint(x: c.x, y: lerp(c.y, pill.minY + dotBelowTop, t))
    }

    /// The pill's dot for a width shown as `millimetres`: 10 pt per millimetre (8 pt at 0.8 mm, 14 pt at
    /// 1.45 mm), on half points, between 1 pt and `maxDot`.
    public static func dotDiameter(millimetres mm: Double) -> CGFloat {
        min(maxDot, max(1, (CGFloat(mm) * 20).rounded() / 2))
    }

    /// Whether a tool colour reads as a dot on the white pill: at least 3:1 against white (WCAG's contrast for
    /// graphics). Lighter colours (yellow highlighters, white ink) draw the dot dark.
    public static func readsOnWhite(red: Double, green: Double, blue: Double) -> Bool {
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let l = 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        return 1.05 / (l + 0.05) >= 3
    }

    private static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
}
