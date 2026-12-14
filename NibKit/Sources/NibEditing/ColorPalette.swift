import Foundation
import NibFormat

/// Colours offered by the colour popover, independent of UIKit so they test on the host.
public enum ColorPalette {
    /// The 21 preset colours: eight bright hues, their dark variants,
    /// then a grey ramp from white to near-black.
    public static let presets: [RGBA] = [
        "F33F3F", "F6852B", "F7CA1D", "4CC64E", "46B9D3", "53AAFF", "B989EA", "EE6AAF",
        "9B2421", "9C3F19", "925C00", "07711C", "006781", "305BB0", "6F44A3", "95356F",
        "FFFFFF", "E4E2DC", "A8A6A1", "5D5C59", "1E1B1B",
    ].map { RGBA(hex: "#" + $0)! }

    public static let presetColumns = 8

    /// The Custom tab grid: 12 columns by 10 rows. The
    /// first column is a grey ramp from black to white; the other 11 are hues at 30 degree steps
    /// (red first, with pink last), each from dark to light.
    public static let customColumns = 12
    public static let customRows = 10

    public static func customColor(column: Int, row: Int) -> RGBA {
        let r = Double(min(max(row, 0), customRows - 1))
        let t = r / Double(customRows - 1)
        if column <= 0 { return RGBA(red: t, green: t, blue: t) }
        let hue = Double((column - 1) % (customColumns - 1)) / Double(customColumns - 1)
        // Dark rows are fully saturated and dim, light rows are bright and washed out.
        let brightness = 0.35 + 0.65 * min(1, t * 1.6)
        let saturation = t < 0.6 ? 1 : 1 - (t - 0.6) / 0.4 * 0.8
        return hsb(hue: hue, saturation: saturation, brightness: brightness)
    }

    public static var customGrid: [[RGBA]] {
        (0..<customRows).map { row in (0..<customColumns).map { customColor(column: $0, row: row) } }
    }

    /// Standard HSB to RGB, all components in 0...1.
    public static func hsb(hue: Double, saturation: Double, brightness: Double) -> RGBA {
        let h = (hue - floor(hue)) * 6
        let s = min(max(saturation, 0), 1), v = min(max(brightness, 0), 1)
        let i = Int(floor(h)) % 6
        let f = h - floor(h)
        let p = v * (1 - s), q = v * (1 - s * f), u = v * (1 - s * (1 - f))
        let (r, g, b): (Double, Double, Double) = switch i {
        case 0: (v, u, p)
        case 1: (q, v, p)
        case 2: (p, v, u)
        case 3: (p, q, v)
        case 4: (u, p, v)
        default: (v, p, q)
        }
        return RGBA(red: r, green: g, blue: b)
    }

    /// RGB to HSB, all components in 0...1 (hue 0 for greys), for the colour wheel's handles.
    public static func hsbComponents(of color: RGBA) -> (hue: Double, saturation: Double, brightness: Double) {
        guard let c = color.components else { return (0, 0, 0) }
        let maxC = max(c.red, c.green, c.blue), minC = min(c.red, c.green, c.blue)
        let delta = maxC - minC
        let saturation = maxC == 0 ? 0 : delta / maxC
        guard delta > 0 else { return (0, saturation, maxC) }
        var hue: Double
        if maxC == c.red {
            hue = (c.green - c.blue) / delta
        } else if maxC == c.green {
            hue = 2 + (c.blue - c.red) / delta
        } else {
            hue = 4 + (c.red - c.green) / delta
        }
        hue /= 6
        if hue < 0 { hue += 1 }
        return (hue, saturation, maxC)
    }

    /// Parses what someone typed in the hex field: `1E1B1B`, `#1e1b1b`, with or without alpha.
    /// Colours from the field are always opaque.
    public static func parseHexField(_ text: String) -> RGBA? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("#") { t.removeFirst() }
        guard t.count == 6 || t.count == 8 else { return nil }
        guard let c = RGBA(hex: "#" + t.prefix(6))?.components else { return nil }
        return RGBA(red: c.red, green: c.green, blue: c.blue)
    }

    /// Names for `presets`, in the same order.
    static let presetNames = [
        "Red", "Orange", "Yellow", "Green", "Teal", "Blue", "Purple", "Pink",
        "Dark Red", "Brown", "Ochre", "Dark Green", "Dark Teal", "Dark Blue", "Dark Purple", "Plum",
        "White", "Light Grey", "Grey", "Dark Grey", "Black",
    ]

    /// A short human name for menus and accessibility: the preset's name, otherwise a hue name with
    /// Dark or Light (or a grey level) worked out from the colour. Alpha is ignored.
    /// What VoiceOver reads for a colour: its name, then red, green and blue
    /// in percent ("Red, red 95%, green 25%, blue 25%").
    public static func spoken(_ color: RGBA) -> String {
        guard let c = color.components else { return name(of: color) }
        func pct(_ v: Double) -> Int { Int((v * 100).rounded()) }
        return "\(name(of: color)), red \(pct(c.red))%, green \(pct(c.green))%, blue \(pct(c.blue))%"
    }

    public static func name(of color: RGBA) -> String {
        let opaque = String(color.hex.prefix(7))
        if let i = presets.firstIndex(where: { $0.hex.hasPrefix(opaque) }) { return presetNames[i] }
        guard let c = color.components else { return color.hex }
        let maxC = max(c.red, c.green, c.blue), minC = min(c.red, c.green, c.blue)
        let delta = maxC - minC
        let saturation = maxC == 0 ? 0 : delta / maxC
        if saturation < 0.15 || delta < 0.06 {
            switch maxC {
            case ..<0.15: return "Black"
            case ..<0.45: return "Dark Grey"
            case ..<0.75: return "Grey"
            case ..<0.95: return "Light Grey"
            default: return "White"
            }
        }
        var hue: Double
        if maxC == c.red { hue = (c.green - c.blue) / delta }
        else if maxC == c.green { hue = 2 + (c.blue - c.red) / delta }
        else { hue = 4 + (c.red - c.green) / delta }
        hue = (hue * 60).truncatingRemainder(dividingBy: 360)
        if hue < 0 { hue += 360 }
        let base = switch hue {
        case ..<15: "Red"
        case ..<45: "Orange"
        case ..<70: "Yellow"
        case ..<160: "Green"
        case ..<200: "Teal"
        case ..<250: "Blue"
        case ..<290: "Purple"
        case ..<335: "Pink"
        default: "Red"
        }
        if maxC < 0.6 { return "Dark " + base }
        if saturation < 0.5 { return "Light " + base }
        return base
    }

    /// The six hex digits shown in the hex field.
    public static func hexField(_ color: RGBA) -> String {
        String(color.hex.dropFirst().prefix(6))
    }
}
