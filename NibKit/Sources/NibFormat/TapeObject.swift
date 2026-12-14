import Foundation

/// A tape strip: an opaque band over the page that hides what is under it
/// until it is tapped. Type `tape` (FORMAT.md section 4). Older builds wrote it as a reserved
/// item; it is now read as its own item so the lasso can select, move and delete it.
///
/// ```json
/// { "id": "...", "type": "tape", "z": "a1",
///   "frame": { "x": 60, "y": 400, "w": 320, "h": 20 }, "rotation": 0, "opacity": 1, "locked": false,
///   "createdAt": "...", "modifiedAt": "...",
///   "points": [[0, 0.5], [1, 0.5]], "width": 20, "rgba": "#FF5E67FF" }
/// ```
public struct TapeObject: Codable, Sendable, Hashable {
    public var header: ObjectHeader
    /// The strip's centre line normalised to `frame` (0...1 on each axis), two or more points.
    public var points: [[Double]]
    /// Strip width in page points.
    public var width: Double
    public var rgba: RGBA
    /// Format version 3: a pattern image tiled along the strip over `rgba` (washi tape).
    public var pattern: TapePattern?
    public var extra: JSONObject

    public init(header: ObjectHeader, points: [[Double]], width: Double, rgba: RGBA, pattern: TapePattern? = nil,
                extra: JSONObject = [:]) {
        self.header = header
        self.points = points
        self.width = width
        self.rgba = rgba
        self.pattern = pattern
        self.extra = extra
    }

    enum CodingKeys: String, KnownKeys { case points, width, rgba, pattern }

    struct Invalid: Error {}

    public init(from decoder: any Decoder) throws {
        header = try ObjectHeader(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        points = try c.decode([[Double]].self, forKey: .points)
        width = try c.decode(Double.self, forKey: .width)
        rgba = try c.decode(RGBA.self, forKey: .rgba)
        // A pattern this build cannot read stays in `extra`; the strip draws in its colour.
        pattern = (try? c.decodeIfPresent(TapePattern.self, forKey: .pattern)) ?? nil
        guard points.count >= 2, points.allSatisfy({ $0.count >= 2 && $0[0].isFinite && $0[1].isFinite }),
              width > 0, width.isFinite else { throw Invalid() }
        var known = CodingKeys.names.union(ObjectHeader.CodingKeys.names)
        if pattern == nil { known.remove("pattern") }
        extra = try decoder.unknownFields(known: known)
    }

    public func encode(to encoder: any Encoder) throws {
        try header.encode(to: encoder, type: "tape")
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(points, forKey: .points)
        try c.encode(width, forKey: .width)
        try c.encode(rgba, forKey: .rgba)
        try c.encodeIfPresent(pattern, forKey: .pattern)
        try encoder.encodeUnknownFields(extra)
    }

    /// The centre line in page points.
    public var pagePoints: [(x: Double, y: Double)] {
        let f = header.frame
        return points.map { (f.x + $0[0] * f.w, f.y + $0[1] * f.h) }
    }
}

/// Format version 3: the picture of a patterned strip. The image (`assets/<sha256>.<ext>`, a PNG or JPEG
/// the notebook holds) is tiled along the strip's centre line, one tile across the strip's width: a tile
/// is `width * scale` page points tall and as wide as the image's aspect gives, turned by `rotation`
/// (radians) within the strip. Tiles repeat along each straight piece from its start. The strip's
/// `rgba` shows where the image is transparent and is what readers without patterns draw.
public struct TapePattern: Codable, Sendable, Hashable {
    public var asset: String
    /// Nil means 1.
    public var scale: Double?
    /// Nil means 0.
    public var rotation: Double?
    public var extra: JSONObject

    public init(asset: String, scale: Double? = nil, rotation: Double? = nil, extra: JSONObject = [:]) {
        self.asset = asset
        self.scale = scale
        self.rotation = rotation
        self.extra = extra
    }

    /// The scale used for drawing (0.05...20).
    public var tileScale: Double { min(max(scale.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 1, 0.05), 20) }
    public var angle: Double { rotation.flatMap { $0.isFinite ? $0 : nil } ?? 0 }

    enum CodingKeys: String, KnownKeys { case asset, scale, rotation }

    struct Invalid: Error {}

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        asset = try c.decode(String.self, forKey: .asset)
        guard asset.hasPrefix("assets/"), !asset.contains("..") else { throw Invalid() }
        scale = try c.decodeIfPresent(Double.self, forKey: .scale)
        rotation = try c.decodeIfPresent(Double.self, forKey: .rotation)
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(asset, forKey: .asset)
        try c.encodeIfPresent(scale, forKey: .scale)
        try c.encodeIfPresent(rotation, forKey: .rotation)
        try encoder.encodeUnknownFields(extra)
    }
}
