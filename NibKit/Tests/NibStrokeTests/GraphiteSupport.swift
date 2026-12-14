import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import NibStroke

/// Synthetic strokes and measurements for the graphite pencil tests (ported from the graphite
/// prototype's scripts). Never anyone's handwriting. Page points, y down, 240 Hz; azimuth (cos az, sin az) points
/// from the tip toward the barrel on the page.
enum GraphiteSynth {
    static let hz = 240.0
    /// Nib's slot 1 (2.4 pt slider) in page points on a 612 pt page: 1.144 pt.
    static let width = PencilGrain.lineWidth(slot: 2.4)

    typealias XY = (x: Double, y: Double)

    /// Resamples a dense polyline at constant speed (pt/s) and 240 Hz; force, altitude and azimuth (degrees) are
    /// functions of the normalised arc 0...1.
    static func path(_ xy: [XY], speed: (Double) -> Double, force: (Double) -> Double, alt: (Double) -> Double,
                     az: (Double) -> Double) -> [StrokePoint] {
        var arc = [0.0]
        for i in 1..<xy.count { arc.append(arc[i - 1] + hypot(xy[i].x - xy[i - 1].x, xy[i].y - xy[i - 1].y)) }
        let L = arc[arc.count - 1]
        var s = [0.0], t = [0.0]
        while s[s.count - 1] < L {
            let v = speed(s[s.count - 1] / L)
            s.append(min(s[s.count - 1] + v / hz, L))
            t.append(t[t.count - 1] + 1 / hz)
        }
        var j = 0
        return zip(s, t).map { (si, ti) in
            while j < arc.count - 2, arc[j + 1] < si { j += 1 }
            let len = arc[j + 1] - arc[j]
            let u = len > 0 ? min(max((si - arc[j]) / len, 0), 1) : 0
            let x = xy[j].x + (xy[j + 1].x - xy[j].x) * u, y = xy[j].y + (xy[j + 1].y - xy[j].y) * u
            let q = si / L
            return StrokePoint(x: x, y: y, t: ti, r: width / 2, force: force(q), altitude: alt(q) * .pi / 180,
                               azimuth: az(q) * .pi / 180)
        }
    }

    static func path(_ xy: [XY], speed: Double, force: Double, alt: Double, az: Double) -> [StrokePoint] {
        path(xy, speed: { _ in speed }, force: { _ in force }, alt: { _ in alt }, az: { _ in az })
    }

    static func line(_ p0: XY, _ p1: XY, n: Int = 400) -> [XY] {
        (0..<n).map { i in let u = Double(i) / Double(n - 1); return (p0.x + (p1.x - p0.x) * u, p0.y + (p1.y - p0.y) * u) }
    }

    /// Back-and-forth legs across a w x h box (legs along y, advancing by `pitch`), rotated by `angle` degrees
    /// about (x0, y0).
    static func zigzag(_ x0: Double, _ y0: Double, _ w: Double, _ h: Double, pitch: Double, angle: Double = 0,
                       perLeg: Int = 60, reverse: Bool = false) -> [XY] {
        let legs = Int((w / pitch).rounded(.up)) + 1
        var pts: [XY] = []
        for i in 0..<legs {
            let xa = Double(i) * pitch
            for k in 0..<perLeg {
                let u = Double(k) / Double(perLeg - 1)
                let y = i % 2 == 0 ? h * u : h * (1 - u)
                pts.append((xa + pitch * 0.5 * pow(u, 6), y))
            }
        }
        if reverse { pts.reverse() }
        let a = angle * .pi / 180, c = cos(a), s = sin(a)
        return pts.map { (x0 + $0.x * c - $0.y * s, y0 + $0.x * s + $0.y * c) }
    }

    /// Back-and-forth shading: `passes` passes in one stroke (or one stroke per pass).
    static func shading(_ x0: Double, _ y0: Double, _ w: Double, _ h: Double, passes: Int, alt: Double = 30, az: Double = 15,
                        force: Double = 0.9, pitch: Double = 1.6, oneStroke: Bool = true, angle: Double = 0) -> [[StrokePoint]] {
        var out: [[StrokePoint]] = []
        var pts: [XY] = []
        for k in 0..<passes {
            let z = zigzag(x0, y0, w, h, pitch: pitch, angle: angle, reverse: k % 2 == 1)
            if oneStroke { pts += pts.isEmpty ? z : Array(z.dropFirst()) } else {
                out.append(path(z, speed: 200, force: force, alt: alt, az: az))
            }
        }
        if oneStroke { out.append(path(pts, speed: 200, force: force, alt: alt, az: az)) }
        return out
    }

    /// Cursive-like loops (a prolate trochoid) with a slight baseline wave.
    static func squiggle(_ x0: Double, _ y0: Double, length: Double = 150, height: Double = 7, loops: Double = 11,
                         n: Int = 4000) -> [XY] {
        (0..<n).map { i in
            let u = Double(i) / Double(n - 1)
            let w = 2 * .pi * loops * u
            return (x0 + length * u - 0.42 * height * sin(w), y0 - 0.5 * height * cos(w) + 0.6 * sin(2 * .pi * 1.3 * u))
        }
    }

    static func writing(_ x0: Double, _ y0: Double) -> [StrokePoint] {
        path(squiggle(x0, y0), speed: { 110 + 40 * sin(2 * .pi * 3 * $0) },
             force: { 0.75 + 0.45 * pow(sin(2 * .pi * 2.2 * $0 + 0.5), 2) },
             alt: { 61 + 4 * sin(2 * .pi * 1.1 * $0) }, az: { 40 + 5 * sin(2 * .pi * 0.7 * $0) })
    }
}

/// An alpha image (row-major) with its page box.
struct GraphiteShot {
    var w: Int
    var h: Int
    var ppp: Double
    var a: [Double]

    subscript(x: Int, y: Int) -> Double { a[y * w + x] }

    /// The sub-image of columns x0..<x1, rows y0..<y1.
    func crop(x0: Int, y0: Int, x1: Int, y1: Int) -> GraphiteShot {
        var out: [Double] = []
        for y in y0..<y1 { for x in x0..<x1 { out.append(a[y * w + x]) } }
        return GraphiteShot(w: x1 - x0, h: y1 - y0, ppp: ppp, a: out)
    }

    var mean: Double { a.reduce(0, +) / Double(Swift.max(a.count, 1)) }
    var maxAlpha: Double { a.max() ?? 0 }
    /// Ink per length along x: total alpha x pt^2 / width in pt.
    var inkPerLength: Double { a.reduce(0, +) / (ppp * ppp) / (Double(w) / ppp) }

    /// Width (pt) of the mean cross profile (mean of each row) above `frac` x its max.
    func swath(_ frac: Double = 0.1) -> Double {
        var prof = [Double](repeating: 0, count: h)
        for y in 0..<h { var s = 0.0; for x in 0..<w { s += a[y * w + x] }; prof[y] = s / Double(w) }
        let m = prof.max() ?? 0
        guard m > 0 else { return 0 }
        return Double(prof.filter { $0 > frac * m }.count) / ppp
    }

    /// FWHM (pt) of the mean cross profile.
    var fwhm: Double { swath(0.5) }
}

enum GraphiteLookRender {
    /// Graphite only: the particle look's twin was removed.
    enum Look: String { case graphite }

    /// The strokes drawn by a look's CPU twin over the page box (x, y, w, h in pt) at `ppp` pixels per point.
    static func render(_ strokes: [[StrokePoint]], _ look: Look, box: (Double, Double, Double, Double), ppp: Double,
                       model: GraphiteModel = .standard, width: Double = GraphiteSynth.width) -> GraphiteShot {
        let w = Int((box.2 * ppp).rounded()), h = Int((box.3 * ppp).rounded())
        let origin = CGPoint(x: box.0, y: box.1)
        let st = strokes.map { GraphiteStamper.stamps(for: $0, width: width, model: model) }
        return GraphiteShot(w: w, h: h, ppp: ppp, a: GraphiteRasterizer.alpha(st, width: w, height: h, origin: origin, scale: ppp, model: model))
    }

    static func correlation(_ a: [Double], _ b: [Double]) -> Double {
        let n = Double(a.count)
        let ma = a.reduce(0, +) / n, mb = b.reduce(0, +) / n
        var sab = 0.0, saa = 0.0, sbb = 0.0
        for i in a.indices { let x = a[i] - ma, y = b[i] - mb; sab += x * y; saa += x * x; sbb += y * y }
        return sab / max((saa * sbb).squareRoot(), 1e-12)
    }

    /// Darkness levels per alpha (pencil colour #1E1B1B over white: 255 - 27.67).
    static let levels = 255 - 27.67

    /// Writes a sheet (rows of labelled-free tiles, left to right, top to bottom) as an 8-bit grey PNG, ink
    /// #1E1B1B over white, tiles separated by light grey.
    static func writeSheet(_ rows: [[GraphiteShot]], to path: String, gap: Int = 6) throws {
        let W = (rows.map { $0.reduce(gap) { $0 + $1.w + gap } }.max() ?? 0)
        let H = rows.reduce(gap) { $0 + ($1.map(\.h).max() ?? 0) + gap }
        var px = [UInt8](repeating: 225, count: W * H)
        var y0 = gap
        for r in rows {
            var x0 = gap
            for s in r {
                for y in 0..<s.h {
                    for x in 0..<s.w {
                        let al = min(max(s[x, y], 0), 1)
                        px[(y0 + y) * W + x0 + x] = UInt8((255 * (1 - al) + 28 * al).rounded())
                    }
                }
                x0 += s.w + gap
            }
            y0 += (r.map(\.h).max() ?? 0) + gap
        }
        let cs = CGColorSpaceCreateDeviceGray()
        let data = CFDataCreate(nil, px, px.count)!
        let img = CGImage(width: W, height: H, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: W, space: cs,
                          bitmapInfo: CGBitmapInfo(rawValue: 0), provider: CGDataProvider(data: data)!, decode: nil,
                          shouldInterpolate: false, intent: .defaultIntent)!
        let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, img, nil)
        _ = CGImageDestinationFinalize(dest)
    }

    /// Nearest-neighbour upscale.
    static func up(_ s: GraphiteShot, _ f: Int) -> GraphiteShot {
        var out = [Double](repeating: 0, count: s.w * f * s.h * f)
        for y in 0..<(s.h * f) { for x in 0..<(s.w * f) { out[y * s.w * f + x] = s[x / f, y / f] } }
        return GraphiteShot(w: s.w * f, h: s.h * f, ppp: s.ppp * Double(f), a: out)
    }
}
