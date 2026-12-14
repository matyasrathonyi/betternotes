import Foundation
import CoreGraphics
import ImageIO
import NibStroke

/// The drawable ring's PNG frames (`frames/run-*/index.jsonl` or an anomaly folder): coverage images
/// of Nib's own layers keyed by ledger layer and present content.
public final class FrameSet {
    public struct Entry: Sendable {
        public var layer: UInt32
        public var content: UInt64
        public var file: URL
        public var width: Int
        public var height: Int
        public var downsample: Int
        /// `drawable` (a Metal frame) or `cpu-render` (the wet shape tree drawn by Core Graphics).
        public var source: String
        /// For cpu renders: the page rect the image covers and its pixels per page point.
        public var pageRect: CGRect?
        public var pixelsPerPoint: Double?
    }

    public private(set) var entries: [InkRun.Key: Entry] = [:]
    private var cache: [InkRun.Key: Coverage] = [:]

    public init(directories: [URL]) {
        for d in directories {
            guard let text = try? String(contentsOf: d.appending(path: "index.jsonl"), encoding: .utf8) else { continue }
            for line in text.split(separator: "\n") {
                guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                      let file = o["file"] as? String else { continue }
                let layer = UInt32((o["layer"] as? Int) ?? 0)
                let content = UInt64((o["content"] as? Int) ?? 0)
                var e = Entry(layer: layer, content: content, file: d.appending(path: file),
                              width: (o["width"] as? Int) ?? 0, height: (o["height"] as? Int) ?? 0,
                              downsample: (o["downsample"] as? Int) ?? 1, source: (o["source"] as? String) ?? "drawable")
                if let r = o["pageRect"] as? [Double], r.count == 4 { e.pageRect = CGRect(x: r[0], y: r[1], width: r[2], height: r[3]) }
                e.pixelsPerPoint = o["pixelsPerPoint"] as? Double
                entries[InkRun.Key(layer: layer, value: content)] = e
            }
        }
    }

    public var count: Int { entries.count }

    public func coverage(_ layer: UInt32, _ content: UInt64) -> Coverage? {
        let k = InkRun.Key(layer: layer, value: content)
        if let c = cache[k] { return c }
        guard let e = entries[k], let c = Coverage(png: e.file) else { return nil }
        if cache.count > 64 { cache.removeAll() }
        cache[k] = c
        return c
    }
}

/// A coverage image (alpha of a premultiplied frame, 0...1), row 0 at the top.
public struct Coverage: Sendable {
    public var width: Int
    public var height: Int
    public var alpha: [Float]

    public init(width: Int, height: Int, alpha: [Float]) { self.width = width; self.height = height; self.alpha = alpha }

    public init?(png url: URL) {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        self.init(image: img)
    }

    public init?(image img: CGImage) {
        let w = img.width, h = img.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let ok = buf.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        width = w; height = h
        alpha = (0..<(w * h)).map { Float(buf[$0 * 4 + 3]) / 255 }
    }

    @inline(__always) public func at(_ x: Int, _ y: Int) -> Float {
        guard x >= 0, y >= 0, x < width, y < height else { return 0 }
        return alpha[y * width + x]
    }

    public var inkPixels: Int { alpha.reduce(0) { $0 + ($1 > 0.5 ? 1 : 0) } }
}

/// Where a frame's pixels are on the page: page point of pixel (0, 0)'s corner and pixels per point,
/// plus the placement transform (content page point to shown page point).
public struct FrameGeometry: Sendable {
    public var origin: CGPoint
    public var pixelsPerPoint: Double
    public var transform: [Double]

    /// The coverage at shown page point `q` (nearest pixel).
    public func sample(_ c: Coverage, at q: CGPoint) -> Float {
        var p = q
        let t = transform
        if t.count == 6, t != [1, 0, 0, 1, 0, 0] {
            // Invert the affine map.
            let det = t[0] * t[3] - t[1] * t[2]
            guard abs(det) > 1e-9 else { return 0 }
            let x = q.x - t[4], y = q.y - t[5]
            p = CGPoint(x: (t[3] * x - t[2] * y) / det, y: (-t[1] * x + t[0] * y) / det)
        }
        let u = Int(floor((p.x - origin.x) * pixelsPerPoint)), v = Int(floor((p.y - origin.y) * pixelsPerPoint))
        return c.at(u, v)
    }
}

extension InkRun {
    /// The geometry of a frame of `layer` showing `content`.
    public func geometry(_ layer: UInt32, _ content: UInt64) -> FrameGeometry? {
        guard let e = frames?.entries[Key(layer: layer, value: content)] else { return nil }
        if e.source == "cpu-render", let r = e.pageRect, let k = e.pixelsPerPoint {
            return FrameGeometry(origin: r.origin, pixelsPerPoint: k, transform: [1, 0, 0, 1, 0, 0])
        }
        guard let p = presents[Key(layer: layer, value: content)], !p.placement.pageRect.isNull else { return nil }
        return FrameGeometry(origin: p.placement.pageRect.origin, pixelsPerPoint: p.placement.pixelsPerPoint / Double(e.downsample),
                             transform: p.placement.transform)
    }

    /// The composite coverage of the given layers' current frames over `box` (page points) at `density`
    /// pixels per point; nil when a layer that shows something has no frame.
    public func composite(_ layers: [(UInt32, UInt64)], box: CGRect, density: Double) -> Coverage? {
        let w = max(1, Int(ceil(box.width * density))), h = max(1, Int(ceil(box.height * density)))
        guard w * h <= 4_000_000 else { return nil }
        var out = [Float](repeating: 0, count: w * h)
        for (l, content) in layers {
            guard let c = frames?.coverage(l, content), let g = geometry(l, content) else { return nil }
            for y in 0..<h {
                for x in 0..<w {
                    let q = CGPoint(x: box.minX + (Double(x) + 0.5) / density, y: box.minY + (Double(y) + 0.5) / density)
                    let a = g.sample(c, at: q)
                    if a > 0 { out[y * w + x] = 1 - (1 - out[y * w + x]) * (1 - a) }
                }
            }
        }
        return Coverage(width: w, height: h, alpha: out)
    }
}

/// The reference renderer (harness piece H4): what should be on screen, from the CPU twin of Nib's
/// distance shader (`SDFRasterizer`), as coverage.
public enum ReferenceRenderer {
    /// `size` fixes the pixel size (a frame's own width and height); without it the box rounds up,
    /// and `width / density * density` can round up one pixel past the frame it is compared with.
    public static func coverage(_ strokes: [EngineStroke], box: CGRect, density: Double, size: (Int, Int)? = nil) -> Coverage {
        let w = max(1, size?.0 ?? Int(ceil(box.width * density))), h = max(1, size?.1 ?? Int(ceil(box.height * density)))
        var bmp = InkBitmap(width: w, height: h)
        // A pencil stroke is graphite (its CPU twin, `GraphiteRasterizer`), not a line.
        let black = strokes.filter { $0.tool != .pencil }.map { s -> EngineStroke in
            var b = s
            b.color = InkColor(r: 0, g: 0, b: 0, a: s.color.a)
            return b
        }
        SDFRasterizer.draw(black, into: &bmp, origin: box.origin, scale: density)
        var a = [Float](repeating: 0, count: w * h)
        for i in 0..<(w * h) { a[i] = 1 - Float(bmp.rgba[i * 4]) / 255 }
        for s in strokes where s.tool == .pencil {
            let p = GraphiteRasterizer.alpha([GraphiteEntry(stroke: s).stamps], width: w, height: h, origin: box.origin, scale: density)
            for i in 0..<(w * h) where p[i] > 0 { a[i] = 1 - (1 - a[i]) * (1 - Float(p[i] * s.color.a)) }
        }
        return Coverage(width: w, height: h, alpha: a)
    }

    /// PNG of a coverage image (ink black on white), for evidence files.
    public static func png(_ c: Coverage, to url: URL) {
        var bytes = [UInt8](repeating: 255, count: c.width * c.height * 4)
        for i in 0..<(c.width * c.height) {
            let v = UInt8(max(0, min(255, (1 - c.alpha[i]) * 255)))
            bytes[i * 4] = v; bytes[i * 4 + 1] = v; bytes[i * 4 + 2] = v
        }
        let bmp = InkBitmap(width: c.width, height: c.height, rgba: bytes)
        guard let img = bmp.cgImage(),
              let d = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(d, img, nil)
        CGImageDestinationFinalize(d)
    }
}
