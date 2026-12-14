import CoreGraphics
import Foundation

/// The highlighter.
///
/// FACT (measured):
/// - width 24 page units at the default slot, constant along the stroke, round ends;
/// - the PDF stores colour (1, 1, 0.212) at opacity 0.5;
/// - on screen it multiplies what is under it: white paper becomes (254, 255, 155), so blue x 0.608,
///   which is 1 - 0.5 x (1 - 0.212) = 0.606 within one level; paper (249, 247, 233) becomes (247, 247, 141)
///   and a grid line (218, 218, 216) becomes (219, 219, 131);
/// - two strokes over each other multiply again: (255, 255, 94), and 255 x 0.606^2 = 93.7;
/// - one stroke over itself does not darken (a small circle and the cursive loops stay at 155).
///
/// So a highlighter stroke turns every pixel it covers into `backdrop x factor`, with
/// `factor = 1 - opacity x coverage x (1 - colour)` per channel and the coverage taken once per pixel per
/// stroke (the largest coverage any of its pieces gives that pixel).
public enum HighlighterInk {
    /// Default width in page units (FACT).
    public static let defaultWidthUnits = SlotWidths.highlighterDefaultUnits
    /// The three swatches (FACT: yellow, green, blue), all at opacity 0.5; the PDF draws the same values.
    public static let yellow = InkColor(r: 1, g: 1, b: 54 / 255.0, a: 0.5)
    public static let green = InkColor(r: 92 / 255.0, g: 1, b: 42 / 255.0, a: 0.5)
    public static let blue = InkColor(r: 77 / 255.0, g: 225 / 255.0, b: 1, a: 0.5)

    /// The ink a highlighter stroke of colour `c` draws: Nib's three swatches (`ToolState.defaultHighlighter`:
    /// #F6E34F, #7EDC74, #6CCFF0) draw the three swatches above, any other colour draws as picked at opacity 0.5.
    /// The stored stroke keeps the preset's colour.
    public static func ink(_ c: InkColor) -> InkColor {
        let swatches: [(UInt32, InkColor)] = [(0xF6E34F, yellow), (0x7EDC74, green), (0x6CCFF0, blue)]
        for (hex, ink) in swatches {
            let r = Double(hex >> 16) / 255, g = Double((hex >> 8) & 0xFF) / 255, b = Double(hex & 0xFF) / 255
            if abs(c.r - r) < 0.003, abs(c.g - g) < 0.003, abs(c.b - b) < 0.003 { return ink }
        }
        return InkColor(r: c.r, g: c.g, b: c.b, a: 0.5)
    }

    /// Width knots: Nib's highlighter slot (page points, `ToolState.defaultHighlighter`) and the width it draws in
    /// page units. FACT: the three slots are 2.3, 4.6, 6.9 mm = 12, 24, 36 units at Nib's 10, 18, 28. The ends
    /// are 6.6 and 38.4 units, the thinnest and widest highlighter measured; the slider's true ends are not
    /// measured [I].
    public static let slots: [(slot: Double, units: Double)] = [(7.5, 6.6), (10, 12), (18, 24), (28, 36), (30, 38.4)]
    /// The thickness slider's range (page points) when the highlighter draws on Nib Ink: the knots' ends.
    public static let sliderPoints: ClosedRange<Double> = 7.5...30

    /// Page units for a Nib slot value (linear between the knots, clamped to the ends).
    public static func widthUnits(slot: Double) -> Double {
        SlotTable.interpolate(slots, min(max(slot, sliderPoints.lowerBound), sliderPoints.upperBound))
    }

    /// Line width in page points on a page `pageWidth` points wide for a Nib slot value.
    public static func lineWidth(slot: Double, pageWidth: Double = 612) -> Double {
        width(units: widthUnits(slot: slot), pageWidth: pageWidth)
    }

    /// Width in page points on a page `pageWidth` points wide.
    public static func width(units: Double = defaultWidthUnits, pageWidth: Double = 612) -> Double {
        units * TunedPens.scale(pageWidth: pageWidth)
    }

    /// Multiply factor per channel for `color` (straight, alpha = opacity) at `coverage`.
    @inlinable
    public static func factor(_ color: InkColor, coverage: Double) -> (r: Double, g: Double, b: Double) {
        let a = min(max(color.a, 0), 1) * min(max(coverage, 0), 1)
        func f(_ c: Double) -> Double { 1 - a * (1 - min(max(c, 0), 1)) }
        return (f(color.r), f(color.g), f(color.b))
    }
}

/// Piecewise linear lookup through measured slot pairs; beyond the ends, linear through the end pair; never
/// below a tenth of the first value.
enum SlotTable {
    static func interpolate(_ t: [(slot: Double, units: Double)], _ x: Double) -> Double {
        guard t.count > 1, x.isFinite else { return t.first?.units ?? 0 }
        var i = 0
        while i < t.count - 2, x > t[i + 1].slot { i += 1 }
        let a = t[i], b = t[i + 1]
        return max(a.units + (b.units - a.units) * (x - a.slot) / (b.slot - a.slot), t[0].units / 10)
    }
}

/// The CPU twin of the highlighter pass (App/Ink/Highlight): the same distance and coverage ramp as
/// `SDFRasterizer`, the largest coverage per pixel per stroke, multiply across strokes into a factor image
/// kept in 8 bits as the layer's drawable is, then the backdrop times the factor image (what Core
/// Animation's multiply filter does with an opaque layer).
public enum HighlightRasterizer {
    /// The factor image of `strokes` (8-bit RGB per pixel, 255 = no change), drawn in order. `origin` is the
    /// page point at the top-left pixel, `scale` pixels per page point; pixel centres are sampled.
    public static func factorImage(_ strokes: [EngineStroke], width: Int, height: Int, origin: CGPoint,
                                   scale: Double) -> InkBitmap {
        factorImage(masked: strokes.map { ($0.segments, $0.color, $0.pageMask) }, width: width, height: height, origin: origin,
                    scale: scale)
    }

    /// The same for strokes given as their pieces (as a frame drew them) and colours.
    public static func factorImage(segments strokes: [(segments: [QuadSegment], color: InkColor)], width: Int, height: Int,
                                   origin: CGPoint, scale: Double) -> InkBitmap {
        factorImage(masked: strokes.map { ($0.segments, $0.color, nil) }, width: width, height: height, origin: origin,
                    scale: scale)
    }

    /// The same with each stroke's page-space mask (nil: unmasked): a piece's coverage times the mask's.
    public static func factorImage(masked strokes: [(segments: [QuadSegment], color: InkColor, mask: InkMask?)], width: Int,
                                   height: Int, origin: CGPoint, scale: Double) -> InkBitmap {
        var out = InkBitmap(width: width, height: height, fill: (255, 255, 255))
        let px = 1 / scale
        for stroke in strokes {
            let segs = stroke.segments
            guard !segs.isEmpty else { continue }
            var cov = [Double](repeating: 0, count: width * height)
            var touched = false
            for seg in segs {
                let b = seg.bounds.insetBy(dx: -2 * px, dy: -2 * px)
                let x0 = max(0, Int(floor((b.minX - origin.x) * scale)))
                let x1 = min(width - 1, Int(ceil((b.maxX - origin.x) * scale)))
                let y0 = max(0, Int(floor((b.minY - origin.y) * scale)))
                let y1 = min(height - 1, Int(ceil((b.maxY - origin.y) * scale)))
                guard x0 <= x1, y0 <= y1 else { continue }
                for y in y0...y1 {
                    for x in x0...x1 {
                        let p = CGPoint(x: origin.x + (Double(x) + 0.5) * px, y: origin.y + (Double(y) + 0.5) * px)
                        var c = SDFRasterizer.coverage(signedDistance: seg.signedDistance(to: p), pixel: px)
                        if c > 0, let m = stroke.mask { c *= m.coverage(at: p, pixel: px) }
                        let i = y * width + x
                        if c > cov[i] { cov[i] = c; touched = true }
                    }
                }
            }
            guard touched else { continue }
            for i in 0..<cov.count where cov[i] > 0 {
                let f = HighlighterInk.factor(stroke.color, coverage: cov[i])
                for (ch, k) in [f.r, f.g, f.b].enumerated() {
                    let d = Double(out.rgba[i * 4 + ch])
                    out.rgba[i * 4 + ch] = UInt8(min(max((d * k).rounded(), 0), 255))
                }
            }
        }
        return out
    }

    /// `backdrop` times `factor` (same size), 8 bits, as the render server's multiply.
    public static func multiply(_ backdrop: InkBitmap, by factor: InkBitmap) -> InkBitmap {
        var out = backdrop
        for i in 0..<(backdrop.width * backdrop.height) {
            for ch in 0..<3 {
                let v = Double(backdrop.rgba[i * 4 + ch]) * Double(factor.rgba[i * 4 + ch]) / 255
                out.rgba[i * 4 + ch] = UInt8(min(max(v.rounded(), 0), 255))
            }
        }
        return out
    }
}
