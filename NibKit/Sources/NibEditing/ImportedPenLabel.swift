import Foundation
import NibFormat
import NibStroke

/// The words of a "Pens you wrote with" row (onboarding summary): "Black Ball Pen, 0.45 mm, Solid".
///
/// Pens found in imported notes are grouped by colour and width (`PensFromNotes`), so several rows can share a pen
/// type, width and line style and differ only in colour: the colour's name leads the label, and VoiceOver (which
/// reads only the label and the share) tells the rows apart. The width is the pen's real imported width to a
/// hundredth of a millimetre: the import fixture's pens are all 0.45 mm, which a tenth rounds to 0.5.
public enum ImportedPenLabel {
    /// One label per style, in order. Two styles whose words would be the same (two blues the colour names
    /// cannot tell apart) are numbered: "Blue Ball Pen", "Blue Ball Pen (2)".
    public static func labels(_ styles: [SavedPenStyle]) -> [String] {
        var seen: [String: Int] = [:]
        return styles.map { style in
            let name = "\(colorName(style.color)) \(style.penType.title)"
            let tail = "\(millimetresText(SlotWidths.millimetres(slotPoints: style.width))), \(dashTitle(style.dash))"
            let key = name + ", " + tail
            seen[key, default: 0] += 1
            let n = seen[key]!
            return n == 1 ? key : "\(name) (\(n)), \(tail)"
        }
    }

    /// "0.45 mm", "0.9 mm", "1.5 mm": two decimals, a trailing zero dropped.
    public static func millimetresText(_ mm: Double) -> String {
        guard mm.isFinite else { return "0.9 mm" }
        var text = String(format: "%.2f", mm)
        if text.hasSuffix("0") { text.removeLast() }
        return text + " mm"
    }

    /// The pen popover's words for a line style.
    public static func dashTitle(_ dash: ShapeDash) -> String {
        switch dash {
        case .solid: "Solid"
        case .dashed: "Dashed"
        case .dotted: "Dotted"
        case .dashDotted: "Dash-Dot"
        default: dash.rawValue.capitalized
        }
    }

    /// A plain colour name from hue, saturation and brightness: "Black", "Red", "Orange", "Blue", "Dark Green",
    /// "Light Blue", "Brown". The same words as the paper colour picker's spoken names.
    public static func colorName(_ c: RGBA) -> String {
        guard let p = c.components else { return "Custom" }
        let maxC = max(p.red, p.green, p.blue), minC = min(p.red, p.green, p.blue)
        let brightness = maxC
        let saturation = maxC > 0 ? (maxC - minC) / maxC : 0
        if saturation < 0.12 {
            switch brightness {
            case 0.97...: return "White"
            case 0.8...: return "Light Grey"
            case 0.45...: return "Grey"
            case 0.15...: return "Dark Grey"
            default: return "Black"
            }
        }
        let delta = maxC - minC
        var hue: Double
        if maxC == p.red {
            hue = (p.green - p.blue) / delta
        } else if maxC == p.green {
            hue = 2 + (p.blue - p.red) / delta
        } else {
            hue = 4 + (p.red - p.green) / delta
        }
        hue /= 6
        if hue < 0 { hue += 1 }
        let hues = ["Red", "Orange", "Yellow", "Green", "Green", "Teal", "Blue", "Blue", "Purple", "Pink", "Red"]
        var word = hues[min(hues.count - 1, Int(hue * Double(hues.count - 1) + 0.5))]
        if (word == "Yellow" || word == "Orange") && saturation < 0.3 && brightness > 0.8 { return "Cream" }
        if word == "Orange" && brightness < 0.75 { word = "Brown" }
        let shade = brightness < 0.45 ? "Dark " : (saturation < 0.35 ? "Light " : "")
        return shade + word
    }
}
