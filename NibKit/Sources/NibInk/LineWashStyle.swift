import Foundation
import NibStroke

/// "Line and wash", Nib's illustration style: dark writing ink for the line, then one
/// highlighter pass of colour per object, slightly off register. Every drawing in the app made with the authoring tool
/// takes its pens and colours from here, and the app recolours the drawings with
/// `palette(for:)`, so all drawings match and a change here changes every one of them.
///
/// Pure values, no UIKit.
public enum LineWashStyle {
    // MARK: Line (the writing ink)

    /// The line pen: Nib's brush pen, a round nib whose width follows force and speed.
    public static let lineTool = EngineTool.brushPen
    /// Its width at the reference force, page points (drawings are about 600 pt wide and are shown at about 0.6 to 1x).
    public static let lineWidth = 3.0
    /// Its feel: soft tapers at both ends, a clear pressure swing, thinner when fast.
    public static let lineFeel = InkFeel(tipSharpness: 0.45, pressureSensitivity: 0.7, tipFlatness: 0,
                                         adjustBySpeed: true)
    /// Detail lines (labels, squiggles, small marks) are this share of `lineWidth`.
    public static let detailShare = 0.72

    // MARK: Wash (the colour)

    /// The wash: Nib's highlighter (constant width, multiplies what is under it, drawn under the line).
    public static let washTool = EngineTool.highlighter
    /// Width of one wash pass, page points.
    public static let washWidth = 24.0
    /// Distance between the passes of a scrubbed fill (less than the width, so the passes merge and only the ends
    /// show as a scalloped edge).
    public static let washGap = 15.0
    /// The off-register shift of a wash against its outline, page points (down and to the left, as a right hand
    /// colouring fast lands).
    public static let washOffset = (dx: -5.0, dy: 4.0)

    // MARK: Colours

    /// The style's colours by role (black line, fills only in shades of Nib's purple).
    /// `light` is what a drawing stores (and shows on a light background); `dark` is its twin for a dark background. A
    /// wash colour is the highlighter colour picked, which `LineWashRender` draws at the highlighter's opacity 0.5: on
    /// white it shows as `0.5 + 0.5 c` per channel, on black as `0.5 c`, so the stored colour is stronger than the one
    /// seen. The three wash steps are one hue, 10 to 14 OKLab units apart as seen on white and on black (pale and deep
    /// about 25), so any two read as different fills at a glance; the light steps (pale lightest) stay the light steps
    /// in dark appearance.
    public enum Role: String, CaseIterable, Sendable {
        /// The line.
        case ink
        /// A solid line in Nib's accent drawn with the pen, not the highlighter (an underline, a tick, a ribbon).
        case accent
        /// The pale wash: a fill beside or behind the main one, paper, a quiet second object.
        case washPale
        /// The main wash, Nib's purple (the accent picked as the highlighter colour; a little deeper in dark): the
        /// drawing's main object.
        case wash
        /// The deep wash: a third fill, or the one thing that must stand out against a pale neighbour.
        case washDeep
    }

    public static func light(_ role: Role) -> InkColor {
        switch role {
        case .ink: hex(0x1E1B1B)
        case .accent: hex(0x8E51F2)
        // On white these show as about #E6DAFA, #C6A8F8, #9C84C0.
        case .washPale: hex(0xCDB4F4)
        case .wash: hex(0x8E51F2)
        case .washDeep: hex(0x3A0A80)
        }
    }

    public static func dark(_ role: Role) -> InkColor {
        switch role {
        case .ink: hex(0xECE8E1)
        case .accent: hex(0xA67AFF)
        // On black these show as about #6C5B80, #4D337A, #331A5A (the main step a little under the accent, so the
        // pale step can stay purple and still stand apart).
        case .washPale: hex(0xD8B6FF)
        case .wash: hex(0x9A66F4)
        case .washDeep: hex(0x6634B4)
        }
    }

    /// The role a stored colour stands for (nil: not a Line and wash colour).
    public static func role(of color: InkColor) -> Role? {
        Role.allCases.first { close(light($0), color) }
    }

    /// The palette (slot `k` = the drawing's `k`-th distinct colour, `InkTimeline.recolor`) for a drawing whose
    /// distinct stored colours in order of first use are `colors`: each Line and wash colour in its light and dark
    /// form; any other colour kept as stored in both.
    public static func palette(for colors: [InkColor]) -> (light: [InkColor], dark: [InkColor]) {
        (colors.map { c in role(of: c).map(light) ?? c }, colors.map { c in role(of: c).map(dark) ?? c })
    }

    /// Distinct colours of `strokes` in order of first use (the palette slots).
    public static func distinctColors(_ strokes: [EngineStroke]) -> [InkColor] {
        var out: [InkColor] = []
        for s in strokes where !s.points.isEmpty && !out.contains(s.color) { out.append(s.color) }
        return out
    }

    public static func hex(_ v: UInt32) -> InkColor {
        InkColor(r: Double((v >> 16) & 0xFF) / 255, g: Double((v >> 8) & 0xFF) / 255, b: Double(v & 0xFF) / 255)
    }

    private static func close(_ a: InkColor, _ b: InkColor) -> Bool {
        abs(a.r - b.r) < 0.003 && abs(a.g - b.g) < 0.003 && abs(a.b - b.b) < 0.003
    }
}
