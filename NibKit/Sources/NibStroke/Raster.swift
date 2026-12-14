import Foundation
import CoreGraphics

/// A greyscale-or-colour bitmap for measurement: 8-bit RGBA, straight alpha, row 0 at the top.
public struct InkBitmap: Sendable {
    public let width: Int
    public let height: Int
    public var rgba: [UInt8]

    public init(width: Int, height: Int, fill: (UInt8, UInt8, UInt8) = (255, 255, 255)) {
        self.width = width; self.height = height
        rgba = [UInt8](repeating: 255, count: width * height * 4)
        for i in 0..<(width * height) {
            rgba[i * 4] = fill.0; rgba[i * 4 + 1] = fill.1; rgba[i * 4 + 2] = fill.2
        }
    }

    public init(width: Int, height: Int, rgba: [UInt8]) {
        self.width = width; self.height = height; self.rgba = rgba
    }

    /// Reads any CGImage (PNG captures) into RGBA8 on a white background.
    public init?(_ image: CGImage) {
        let width = image.width, height = image.height
        self.width = width; self.height = height
        var buf = [UInt8](repeating: 255, count: width * height * 4)
        let ok = buf.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard ok else { return nil }
        rgba = buf
    }

    public func pixel(_ x: Int, _ y: Int) -> (r: UInt8, g: UInt8, b: UInt8) {
        let i = (y * width + x) * 4
        return (rgba[i], rgba[i + 1], rgba[i + 2])
    }

    /// Luminance 0...1 (Rec. 709 weights on the stored sRGB values).
    public func luminance(_ x: Int, _ y: Int) -> Double {
        let p = pixel(x, y)
        return (0.2126 * Double(p.r) + 0.7152 * Double(p.g) + 0.0722 * Double(p.b)) / 255
    }

    public func cgImage() -> CGImage? {
        let data = Data(rgba) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

/// The CPU twin of the Metal renderer (App/Ink): the same distance, radius, one-pixel coverage ramp and
/// neighbour rule, so host tests measure what the screen shows. Slow; for tests and tools only.
public enum SDFRasterizer {
    /// Coverage of a pixel whose centre is `s` page points outside the edge, with `px` page points per
    /// pixel: a ramp centred on the edge. An earlier engine used a one-pixel linear ramp; this one uses
    /// `InkEdge.coverage`, PencilKit's measured edge.
    @inlinable
    public static func coverage(signedDistance s: Double, pixel px: Double, ramp: Double? = nil) -> Double {
        // `ramp` given: a linear ramp that many pixels wide (the earlier engine's: 1). Default: InkEdge's smoothstep.
        if let ramp { return min(max(0.5 - s / (px * ramp), 0), 1) }
        return InkEdge.coverage(pixelsOutside: s / px)
    }

    /// Whether segment `i` of `segs` draws the fragment at `p` whose signed distance to segment `i` is
    /// `d`: only when `d` is less than the previous segment's and not greater than the next one's, so a
    /// join is blended once.
    @inlinable
    public static func owns(_ segs: [QuadSegment], _ i: Int, _ p: CGPoint, _ d: Double) -> Bool {
        if i > 0, !(d < segs[i - 1].signedDistance(to: p)) { return false }
        if i + 1 < segs.count, !(d <= segs[i + 1].signedDistance(to: p)) { return false }
        return true
    }

    /// Draws `strokes` over `bitmap`, back to front. `origin` is the page point at the bitmap's top-left
    /// corner and `scale` pixels per page point. Pixel centres are sampled. Each segment's fragment that
    /// passes the neighbour rule blends source-over with the stroke's colour times coverage times alpha
    /// (straight sRGB values blended as stored, like the bgra8Unorm drawable and CoreGraphics). Fragments
    /// of one stroke share a colour, so they compose as one coverage per pixel, 1 - product(1 - a c).
    public static func draw(_ strokes: [EngineStroke], into bitmap: inout InkBitmap, origin: CGPoint, scale: Double) {
        let px = 1 / scale
        for stroke in strokes {
            let segs = stroke.segments
            guard !segs.isEmpty else { continue }
            let a = min(max(stroke.color.a, 0), 1)
            // Transmittance per pixel of this stroke; 1 where it draws nothing.
            var keep = [Double](repeating: 1, count: bitmap.width * bitmap.height)
            var touched = false
            for (si, seg) in segs.enumerated() {
                // Every pixel of the GPU's box (`drawBoxContains`): turned along the chord, its corners reach up to
                // sqrt 2 x its margin past the control points.
                let grow = seg.maxRadius + max(2, 0.5 * InkEdge.rampPixels + 1) * px
                let m = grow * 2.squareRoot() - seg.maxRadius
                let b = seg.bounds.insetBy(dx: -m, dy: -m)
                let x0 = max(0, Int(floor((b.minX - origin.x) * scale)))
                let x1 = min(bitmap.width - 1, Int(ceil((b.maxX - origin.x) * scale)))
                let y0 = max(0, Int(floor((b.minY - origin.y) * scale)))
                let y1 = min(bitmap.height - 1, Int(ceil((b.maxY - origin.y) * scale)))
                guard x0 <= x1, y0 <= y1 else { continue }
                for y in y0...y1 {
                    for x in x0...x1 {
                        let p = CGPoint(x: origin.x + (Double(x) + 0.5) * px, y: origin.y + (Double(y) + 0.5) * px)
                        // The GPU draws a piece only inside its box (vertex stage).
                        guard seg.drawBoxContains(p, pixel: px) else { continue }
                        let d = seg.signedDistance(to: p)
                        var c = coverage(signedDistance: d, pixel: px)
                        // A masked stroke: ink coverage times the mask's (NibInk.metal, `InkMask.coverage`).
                        if c > 0, let m = stroke.pageMask { c *= m.coverage(at: p, pixel: px) }
                        guard c > 0, owns(segs, si, p, d) else { continue }
                        keep[y * bitmap.width + x] *= 1 - a * c
                        touched = true
                    }
                }
            }
            guard touched else { continue }
            let col = [stroke.color.r, stroke.color.g, stroke.color.b].map { min(max($0, 0), 1) * 255 }
            for i in 0..<keep.count where keep[i] < 1 {
                let k = 1 - keep[i]
                for ch in 0..<3 {
                    let dst = Double(bitmap.rgba[i * 4 + ch])
                    bitmap.rgba[i * 4 + ch] = UInt8(min(max((col[ch] * k + dst * (1 - k)).rounded(), 0), 255))
                }
            }
        }
    }
}

/// Measurement tools for the test protocol: width profiles across a stroke
/// and the anti-aliasing edge ramp of a rendered bitmap.
public enum InkMeasure {
    /// Coverage of a pixel: how far its luminance went from the paper towards the ink core.
    public static func coverage(_ lum: Double, paper: Double, ink: Double) -> Double {
        guard abs(paper - ink) > 1e-6 else { return 0 }
        return min(max((paper - lum) / (paper - ink), 0), 1)
    }

    /// Coverage-weighted width (pixels) of a mostly horizontal stroke in column `x`, rows `y0..<y1`
    /// (sum of coverage across the section).
    public static func verticalSectionWidth(_ b: InkBitmap, x: Int, rows: Range<Int>, paper: Double, ink: Double) -> Double {
        rows.reduce(0) { $0 + coverage(b.luminance(x, $1), paper: paper, ink: ink) }
    }

    /// Same for a mostly vertical stroke in row `y`.
    public static func horizontalSectionWidth(_ b: InkBitmap, y: Int, columns: Range<Int>, paper: Double, ink: Double) -> Double {
        columns.reduce(0) { $0 + coverage(b.luminance($1, y), paper: paper, ink: ink) }
    }

    /// The anti-aliasing ramp at one edge: pixels between 10% and 90% coverage along a run of samples
    /// (interpolated), so a perfect one-pixel ramp measures 0.8 px.
    public static func edgeRamp(_ coverages: [Double]) -> Double? {
        func crossing(_ level: Double) -> Double? {
            for i in 1..<coverages.count {
                let a = coverages[i - 1], b = coverages[i]
                if (a - level) * (b - level) <= 0, a != b {
                    return Double(i - 1) + (level - a) / (b - a)
                }
            }
            return nil
        }
        guard coverages.count >= 2, let lo = crossing(0.1), let hi = crossing(0.9) else { return nil }
        return abs(hi - lo)
    }

    /// Width profile along a horizontal stroke: one width per column in `columns`, NaN-free (0 where no ink).
    public static func profile(_ b: InkBitmap, columns: Range<Int>, rows: Range<Int>, paper: Double, ink: Double) -> [Double] {
        columns.map { verticalSectionWidth(b, x: $0, rows: rows, paper: paper, ink: ink) }
    }

    public struct Summary: Sendable, CustomStringConvertible {
        public var mean: Double, min: Double, max: Double, count: Int
        public var description: String { String(format: "mean %.2f min %.2f max %.2f (n %d)", mean, min, max, count) }
    }

    public static func summary(_ v: [Double]) -> Summary {
        let xs = v.filter { $0 > 0 }
        guard !xs.isEmpty else { return Summary(mean: 0, min: 0, max: 0, count: 0) }
        return Summary(mean: xs.reduce(0, +) / Double(xs.count), min: xs.min()!, max: xs.max()!, count: xs.count)
    }
}
