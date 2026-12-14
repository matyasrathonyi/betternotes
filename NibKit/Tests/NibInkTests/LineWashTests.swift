import CoreGraphics
import Foundation
import Testing
import NibInk
import NibStroke

/// Line and wash: the style's palette and the renderer the app, the still view and the authoring tool share.
struct LineWashTests {
    @Test func paletteMapsStyleColoursAndKeepsOthers() {
        let other = InkColor(r: 0.1, g: 0.6, b: 0.3)
        let p = LineWashStyle.palette(for: [LineWashStyle.light(.ink), LineWashStyle.light(.washDeep), other])
        #expect(p.light == [LineWashStyle.light(.ink), LineWashStyle.light(.washDeep), other])
        #expect(p.dark == [LineWashStyle.dark(.ink), LineWashStyle.dark(.washDeep), other])
        #expect(LineWashStyle.role(of: LineWashStyle.light(.washPale)) == .washPale)
        #expect(LineWashStyle.role(of: other) == nil)
    }

    /// Fills are shades of Nib's purple only: the main wash is the accent, and the steps stay apart
    /// as seen (highlighter at 0.5 over white and over black), light to deep in both appearances.
    @Test func washStepsArePurpleAndApart() {
        #expect(LineWashStyle.light(.wash) == LineWashStyle.light(.accent))
        let steps: [LineWashStyle.Role] = [.washPale, .wash, .washDeep]
        for (form, seen) in [(LineWashStyle.light, { (c: Double) in 0.5 + 0.5 * c }),
                             (LineWashStyle.dark, { (c: Double) in 0.5 * c })] {
            let shown = steps.map { r -> (r: Double, g: Double, b: Double) in
                let c = form(r)
                return (seen(c.r), seen(c.g), seen(c.b))
            }
            for c in shown { #expect(c.b > c.r && c.r > c.g, "purple: blue over red over green") }
            let luma = shown.map { 0.2126 * $0.r + 0.7152 * $0.g + 0.0722 * $0.b }
            #expect(luma[0] - luma[1] > 0.08 && luma[1] - luma[2] > 0.08, "\(luma)")
        }
    }

    /// A wash scrubbed back and forth over itself (one highlighter stroke) is one even colour: no holes where its
    /// passes overlap (a single stroked path leaves thin unpainted lenses there), and no darker overlap.
    @Test func scrubbedWashIsEvenAndUnderTheLine() throws {
        var pts: [StrokePoint] = []
        var t = 0.0
        for row in 0..<6 {
            let y = 20 + Double(row) * 14
            let xs = row.isMultiple(of: 2) ? stride(from: 20.0, through: 180, by: 2) : stride(from: 180.0, through: 20, by: -2)
            for x in xs {
                // A slight bow, as a hand draws: smooth passes bowed against each other once left lenses.
                pts.append(StrokePoint(x: x, y: y + 2.5 * sin((x - 20) / 160 * .pi) * (row.isMultiple(of: 2) ? 1 : -1),
                                       t: t, r: 12))
                t += 0.001
            }
        }
        let wash = EngineStroke(tool: .highlighter, color: LineWashStyle.light(.wash), width: 24, points: pts)
        let line = EngineStroke(tool: .brushPen, color: LineWashStyle.light(.ink), width: 3,
                                points: (0...40).map { StrokePoint(x: 100, y: Double($0) * 2.5 + 10, t: Double($0) * 0.01, r: 1.5) })
        let img = try #require(LineWashRender.image(of: [line, wash], rect: CGRect(x: 0, y: 0, width: 200, height: 120),
                                                    scale: 2, background: InkColor(r: 1, g: 1, b: 1)))
        let px = try pixels(img)
        // Inside the wash, away from the line: every pixel the same colour within 2 levels.
        var seen: Set<[Int]> = []
        for y in stride(from: 50, to: 170, by: 3) {
            for x in stride(from: 90, to: 330, by: 3) where abs(x - 200) > 8 {
                seen.insert(px(x, y).map { $0 / 3 })
            }
        }
        #expect(seen.count <= 2, "wash colours: \(seen)")
        // The line stays dark where the wash crosses it (washes go under lines).
        #expect(px(200, 100)[0] < 70)
    }

    private func pixels(_ img: CGImage) throws -> (Int, Int) -> [Int] {
        let w = img.width, h = img.height
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = try #require(CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        let copy = data
        return { x, y in
            let i = (y * w + x) * 4
            return [Int(copy[i]), Int(copy[i + 1]), Int(copy[i + 2])]
        }
    }
}
