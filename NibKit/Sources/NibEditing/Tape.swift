import CoreGraphics
import Foundation
import ImageIO
import NibFormat

/// Tape: an opaque strip laid over the page that hides what is under it until a
/// finger taps it.
///
/// Stored as a page item of the reserved type `tape` in `objects/<pageID>.json` (FORMAT.md section 4
/// lists `tape` as reserved). Readers that do not know it keep it as an unknown item, so a strip
/// survives an older Nib. Until the format gives `tape` its own `PageItem` case, this file reads and
/// writes it through `UnknownItem`:
///
/// ```json
/// { "id": "...", "type": "tape", "z": "a1",
///   "frame": { "x": 60, "y": 400, "w": 320, "h": 20 }, "rotation": 0, "opacity": 1, "locked": false,
///   "createdAt": "2026-11-06T21:20:00Z", "modifiedAt": "2026-11-06T21:20:00Z",
///   "points": [[0, 0.5], [1, 0.5]], "width": 20, "rgba": "#FF5E67FF" }
/// ```
///
/// `points` is the strip's centre line normalised to `frame` (as for shapes), `width` the strip's
/// width in page points, `rgba` its colour. The ends are square. Whether a strip is revealed is a
/// view state of the open notebook, never saved: tape covers again when the notebook reopens, which
/// is what self-testing needs, and a tap never writes a file.
public struct TapeStrip: Sendable, Equatable, Identifiable {
    public static let type = "tape"
    /// A tap within this many page points of a strip's edge still hits it.
    public static let tapSlop = 6.0

    public var id: String
    public var z: String
    /// Centre line in page points, two or more points.
    public var points: [CGPoint]
    public var width: Double
    public var rgba: RGBA
    /// Format version 3: the strip's pattern image (washi tape), kept through every rewrite.
    public var pattern: TapePattern?
    public var createdAt: Date
    public var modifiedAt: Date
    /// Fields this build does not write (kept when a strip is rewritten).
    public var extra: JSONObject

    public init(id: String = UUID().uuidString, z: String = "a0", points: [CGPoint], width: Double, rgba: RGBA,
                createdAt: Date = .nibNow()) {
        self.id = id
        self.z = z
        self.points = points
        self.width = width
        self.rgba = rgba
        self.createdAt = createdAt
        self.modifiedAt = createdAt
        self.extra = [:]
    }

    /// The strip's bounds: the centre line grown by half the width (page points).
    public var frame: CGRect {
        guard let first = points.first else { return .zero }
        var r = CGRect(origin: first, size: .zero)
        for p in points.dropFirst() { r = r.union(CGRect(origin: p, size: .zero)) }
        let h = CGFloat(width / 2)
        return r.insetBy(dx: -h, dy: -h)
    }

    // MARK: Item

    /// The item's header and fields this build does not write, when the strip was read from a `tape`
    /// item: kept when the strip is written back (lock, group, comment).
    public var header: ObjectHeader?

    /// Reads a `tape` item; nil for anything else or a strip without two points.
    public init?(_ item: PageItem) {
        if case .tape(let t) = item {
            let pts = t.pagePoints.map { CGPoint(x: $0.x, y: $0.y) }
            guard pts.count >= 2 else { return nil }
            id = t.header.id
            z = t.header.z
            points = pts
            width = t.width
            rgba = t.rgba
            pattern = t.pattern
            createdAt = t.header.createdAt
            modifiedAt = t.header.modifiedAt
            extra = t.extra
            header = t.header
            return
        }
        guard case .unknown(let u) = item, u.type == Self.type else { return nil }
        let raw = u.raw
        func number(_ v: JSONValue?) -> Double? { if case .number(let n)? = v { n } else { nil } }
        func string(_ v: JSONValue?) -> String? { if case .string(let s)? = v { s } else { nil } }
        guard case .object(let f)? = raw["frame"], let x = number(f["x"]), let y = number(f["y"]),
              let w = number(f["w"]), let h = number(f["h"]),
              case .array(let list)? = raw["points"], let width = number(raw["width"]), width > 0,
              let rgba = string(raw["rgba"]).flatMap(RGBA.init(hex:)) else { return nil }
        let pts: [CGPoint] = list.compactMap { v in
            guard case .array(let xy) = v, xy.count >= 2, let px = number(xy[0]), let py = number(xy[1]) else { return nil }
            return CGPoint(x: x + px * w, y: y + py * h)
        }
        guard pts.count >= 2, pts.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
        id = u.id
        z = u.z
        points = pts
        self.width = width
        self.rgba = rgba
        let iso = Date.ISO8601FormatStyle()
        createdAt = string(raw["createdAt"]).flatMap { try? iso.parse($0) } ?? .nibNow()
        modifiedAt = string(raw["modifiedAt"]).flatMap { try? iso.parse($0) } ?? createdAt
        var rest = raw
        for k in Self.knownKeys { rest[k] = nil }
        extra = rest
    }

    static let knownKeys = ["id", "type", "z", "frame", "rotation", "opacity", "locked", "createdAt", "modifiedAt",
                            "points", "width", "rgba"]

    /// The strip as a `tape` page item (FORMAT.md section 4).
    public var item: PageItem {
        let f = frame
        func round(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
        func fine(_ v: Double) -> Double { (v * 100_000).rounded() / 100_000 }
        let frame = Rect(x: round(f.minX), y: round(f.minY), w: round(f.width), h: round(f.height))
        var h = header ?? ObjectHeader(id: id, z: z, frame: frame, createdAt: createdAt)
        h.id = id
        h.z = z
        h.frame = frame
        h.createdAt = createdAt
        h.modifiedAt = modifiedAt
        let pts = points.map { p in
            [fine(f.width > 0 ? (p.x - f.minX) / f.width : 0), fine(f.height > 0 ? (p.y - f.minY) / f.height : 0)]
        }
        return .tape(TapeObject(header: h, points: pts, width: round(width), rgba: rgba, pattern: pattern, extra: extra))
    }

    /// The strip as the reserved `UnknownItem` older builds wrote before `tape` had its own case.
    public var legacyItem: PageItem {
        let f = frame
        func round(_ v: Double) -> JSONValue { .number((v * 1000).rounded() / 1000) }
        var raw = extra
        raw["id"] = .string(id)
        raw["type"] = .string(Self.type)
        raw["z"] = .string(z)
        raw["frame"] = .object(["x": round(f.minX), "y": round(f.minY), "w": round(f.width), "h": round(f.height)])
        raw["rotation"] = .number(0)
        raw["opacity"] = .number(1)
        raw["locked"] = .bool(false)
        raw["createdAt"] = .string(createdAt.formatted(.iso8601))
        raw["modifiedAt"] = .string(modifiedAt.formatted(.iso8601))
        func fine(_ v: Double) -> JSONValue { .number((v * 100_000).rounded() / 100_000) }
        raw["points"] = .array(points.map { p in
            .array([fine(f.width > 0 ? (p.x - f.minX) / f.width : 0), fine(f.height > 0 ? (p.y - f.minY) / f.height : 0)])
        })
        raw["width"] = round(width)
        raw["rgba"] = .string(rgba.hex)
        return .unknown(UnknownItem(raw: raw))
    }

    // MARK: Hit testing

    /// Whether `p` (page points) is on the strip, allowing `slop` points around it.
    public func contains(_ p: CGPoint, slop: Double = 0) -> Bool {
        let r = width / 2 + slop
        guard frame.insetBy(dx: -slop, dy: -slop).contains(p) else { return false }
        for i in 1..<points.count where Self.distance(p, points[i - 1], points[i]) <= r { return true }
        return false
    }

    /// Whether the segment `a`-`b` (an eraser's path, page points) comes within `radius` of the strip.
    public func touches(from a: CGPoint, to b: CGPoint, radius: Double) -> Bool {
        let samples = max(1, Int((hypot(b.x - a.x, b.y - a.y) / 4).rounded(.up)))
        for k in 0...samples {
            let t = CGFloat(k) / CGFloat(samples)
            if contains(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), slop: radius) { return true }
        }
        return false
    }

    static func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> Double {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        guard len2 > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / len2, 0), 1)
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }
}

/// Tape edits as pure value changes on a page's objects (host tested).
public enum TapeEditing {
    /// The page's strips, back to front.
    public static func strips(in o: PageObjects?) -> [TapeStrip] {
        guard let o else { return [] }
        var out: [TapeStrip] = []
        for layer in o.layers where layer.visible {
            for item in layer.sortedItems { if let t = TapeStrip(item) { out.append(t) } }
        }
        return out
    }

    /// Adds a strip on top of everything on the page (tape covers ink and objects).
    public static func add(_ strip: TapeStrip, to o: inout PageObjects) throws {
        if o.layers.isEmpty { o = .empty(pageId: o.pageId) }
        let l = o.layers.firstIndex { $0.id == PageObjects.defaultLayerID } ?? 0
        var s = strip
        s.z = try o.layers[l].zForNewObject(.aboveInk)
        o.layers[l].items.append(s.item)
    }

    /// `tape` moved, scaled or turned by `t` (page points): the centre line is mapped point by point
    /// and the width scaled by the transform's uniform factor, so a strip never carries a rotation.
    public static func transformed(_ tape: TapeObject, by t: CGAffineTransform, now: Date? = nil) -> TapeObject {
        guard var strip = TapeStrip(.tape(tape)) else { return tape }
        strip.points = strip.points.map { $0.applying(t) }
        let k = sqrt(abs(t.a * t.d - t.b * t.c))
        if k > 0, abs(k - 1) > 0.0001 { strip.width = max(1, strip.width * Double(k)) }
        if let now { strip.modifiedAt = now }
        guard case .tape(var out) = strip.item else { return tape }
        out.header.rotation = 0
        return out
    }

    /// Removes strips by id; returns how many went.
    @discardableResult
    public static func remove(_ ids: Set<String>, from o: inout PageObjects) -> Int {
        var n = 0
        for l in o.layers.indices {
            let before = o.layers[l].items.count
            o.layers[l].items.removeAll { TapeStrip($0).map { ids.contains($0.id) } ?? false }
            n += before - o.layers[l].items.count
        }
        return n
    }

    /// `Remove All Tape`: every strip on the page. Returns how many went.
    @discardableResult
    public static func removeAll(from o: inout PageObjects) -> Int {
        remove(Set(strips(in: o).map(\.id)), from: &o)
    }

    /// The front-most strip under `p` (a finger tap), allowing `TapeStrip.tapSlop`.
    public static func strip(at p: CGPoint, in strips: [TapeStrip]) -> TapeStrip? {
        strips.last { $0.contains(p, slop: TapeStrip.tapSlop) }
    }

    /// The centre line of a strip drawn along `points` (page points): straight from the first to the last
    /// point with Straight Tape, else the drawn line with the small wobbles of a hand-drawn line removed
    /// and its corners rounded (`TapeLine`, the live strip's own line). Nil when the strip would be
    /// shorter than `minimumLength`.
    public static func centerLine(_ points: [CGPoint], straight: Bool, width: Double = 21,
                                  minimumLength: Double = 4) -> [CGPoint]? {
        var line = TapeLine(width: width)
        line.append(contentsOf: points)
        return line.strip(straight: straight, minimumLength: minimumLength)
    }
}

// MARK: Drawing (format version 3 patterns)

/// A tape strip's look in CoreGraphics, shared by the editor's views, thumbnails, PDF export and the import
/// check tool: the band (square ends, corners rounded at 7% of the width) in the strip's colour, and a
/// pattern image tiled along each straight piece over it (FORMAT.md section 4, `tape.pattern`).
public enum TapePatternDrawing {
    /// A pattern image decoded for drawing: at most `maxPixels` on its longer side (a tile never needs more; a
    /// giant pattern is not decoded whole), first frame, orientation applied.
    public static func decodePattern(_ src: CGImageSource, maxPixels: Int = 1024) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
    }

    /// The band around `points` (drawing units) at `width`: square ends, full width.
    public static func band(_ points: [CGPoint], width: CGFloat) -> CGPath? {
        guard points.count >= 2, width > 0 else { return nil }
        let line = CGMutablePath()
        line.addLines(between: points)
        return line.copy(strokingWithWidth: width, lineCap: .butt, lineJoin: .round, miterLimit: 10)
    }

    /// Draws the strip into a y-down context. `points` and `width` are in the context's units; `pattern` is the
    /// decoded pattern image (nil: colour only).
    public static func draw(points: [CGPoint], width: CGFloat, color: CGColor, pattern: CGImage?, tile: TapePattern?,
                            in ctx: CGContext) {
        guard points.count >= 2, width > 0, let clip = band(points, width: width) else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        // The colour as the editor's strip draws it: the outline inset by the corner radius, filled, and
        // stroked at twice the radius with round joins (square ends, corners rounded at 7% of the width).
        let line = CGMutablePath()
        line.addLines(between: points)
        let radius = min(width * 0.07, width / 4)
        ctx.addPath(line.copy(strokingWithWidth: max(width - 2 * radius, 0.1), lineCap: .butt, lineJoin: .round, miterLimit: 10))
        ctx.setFillColor(color)
        ctx.setStrokeColor(color)
        ctx.setLineWidth(2 * radius)
        ctx.setLineJoin(.round)
        ctx.drawPath(using: radius > 0 ? .fillStroke : .fill)
        guard let pattern, let tile, pattern.width > 0, pattern.height > 0 else { return }
        ctx.addPath(clip)
        ctx.clip()
        let h = width * CGFloat(tile.tileScale)
        let w = h * CGFloat(pattern.width) / CGFloat(pattern.height)
        guard w > 0.05, h > 0.05 else { return }
        for i in 0..<(points.count - 1) {
            let a = points[i], b = points[i + 1]
            let len = hypot(b.x - a.x, b.y - a.y)
            guard len > 0.001 else { continue }
            ctx.saveGState()
            // The piece's own band: tiles start at its first point and run along it.
            let band = CGMutablePath()
            band.addLines(between: [a, b])
            ctx.addPath(band.copy(strokingWithWidth: width + 2, lineCap: .butt, lineJoin: .miter, miterLimit: 10))
            ctx.clip()
            ctx.translateBy(x: a.x, y: a.y)
            ctx.rotate(by: atan2(b.y - a.y, b.x - a.x) + CGFloat(tile.angle))
            // Images draw y up: flip so each tile stands upright on the y-down page.
            ctx.scaleBy(x: 1, y: -1)
            ctx.interpolationQuality = .high
            ctx.draw(pattern, in: CGRect(x: 0, y: -h / 2, width: w, height: h), byTiling: true)
            ctx.restoreGState()
        }
    }

    /// Draws `tape` (page points) into a y-down context whose units are page points times `scale`, with page
    /// point `offset` at the origin.
    public static func draw(_ tape: TapeObject, pattern: CGImage?, in ctx: CGContext, scale: CGFloat, offset: CGPoint = .zero) {
        let pts = tape.pagePoints.map { CGPoint(x: ($0.x - offset.x) * scale, y: ($0.y - offset.y) * scale) }
        let c = tape.rgba.components
        let color = CGColor(srgbRed: c?.red ?? 1, green: c?.green ?? 0.37, blue: c?.blue ?? 0.4, alpha: c?.alpha ?? 1)
        draw(points: pts, width: CGFloat(tape.width) * scale, color: color, pattern: pattern, tile: tape.pattern, in: ctx)
    }
}
