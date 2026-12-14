import Foundation

/// The open stroke format `nib.ink`, version 1 (docs/FORMAT.md, "Open ink export").
///
/// A plain Codable model with no Apple framework types, so it can be read and written anywhere.
/// `NibInkExporter` fills it from a `PKDrawing`; `NibInkImporter` turns it back into one exactly.
/// Members this build does not know are kept in `unknown` and written back unchanged, at every level.
public struct NibInkDocument: Codable, Sendable, Equatable {
    public static let formatName = "nib.ink"
    public static let currentFormatVersion = 1
    public static let pagePoints = "page-points-top-left-y-down"

    public var format: String
    public var formatVersion: Int
    public var coordinateSpace: String
    public var strokes: [NibInkStroke]
    public var unknown: [String: NibInkJSON]

    public init(strokes: [NibInkStroke], coordinateSpace: String = NibInkDocument.pagePoints,
                unknown: [String: NibInkJSON] = [:]) {
        self.format = Self.formatName
        self.formatVersion = Self.currentFormatVersion
        self.coordinateSpace = coordinateSpace
        self.strokes = strokes
        self.unknown = unknown
    }

    static let known: Set<String> = ["format", "formatVersion", "coordinateSpace", "strokes"]

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: InkKey.self)
        format = try c.required(String.self, "format")
        guard format == Self.formatName else {
            throw NibInkError.notNibInk(format: format)
        }
        formatVersion = try c.required(Int.self, "formatVersion")
        coordinateSpace = try c.optional(String.self, "coordinateSpace") ?? Self.pagePoints
        strokes = try c.optional([NibInkStroke].self, "strokes") ?? []
        unknown = try c.unknownMembers(known: Self.known)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: InkKey.self)
        try c.put(format, "format")
        try c.put(formatVersion, "formatVersion")
        try c.put(coordinateSpace, "coordinateSpace")
        try c.put(strokes, "strokes")
        try c.putUnknown(unknown)
    }

    /// JSON bytes of the document. Doubles are written in their shortest exact form, so values round trip bit for bit.
    public func jsonData(pretty: Bool = false) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = pretty ? [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
        return try e.encode(self)
    }

    /// Reads a `nib.ink` document. Throws `NibInkError.notNibInk` when `format` is something else.
    /// A newer `formatVersion` is read on a best-effort basis: its additions are kept as unknown members.
    public init(jsonData: Data) throws {
        self = try JSONDecoder().decode(NibInkDocument.self, from: jsonData)
    }
}

public enum NibInkError: Error, Equatable, Sendable {
    case notNibInk(format: String)
    /// A stroke member has the wrong shape (for example `rgba` without 4 numbers, or a point row of the wrong length).
    case malformed(String)
}

/// One stroke. Field names match the JSON members.
public struct NibInkStroke: Codable, Sendable, Equatable {
    /// PencilKit 27 stroke id. Written only when present (27 and later); older importers ignore it.
    public var id: String?
    /// Raw PencilKit ink identifier, for example `com.apple.ink.pen`.
    public var ink: String
    /// Nib's class of the ink: `pen`, `pencil` or `highlighter`. Informational; importers derive the ink from `ink`.
    public var tool: String
    /// Colour components in `colorSpace`, red, green, blue, alpha. Extended sRGB values may leave 0...1.
    public var rgba: [Double]
    public var colorSpace: String
    /// Affine transform `[a, b, c, d, tx, ty]` from stroke space to page space.
    public var transform: [Double]
    public var randomSeed: UInt32
    /// Path creation date, seconds since 1970-01-01 UTC.
    public var createdAt: Double
    /// Bitmap eraser mask in stroke space; absent when nothing of the stroke was erased.
    public var mask: [NibInkPathElement]?
    public var renderGroupID: String?
    public var renderState: NibInkRenderState?
    public var points: NibInkPoints
    public var unknown: [String: NibInkJSON]

    public init(id: String? = nil, ink: String, tool: String? = nil, rgba: [Double], colorSpace: String = "extendedSRGB",
                transform: [Double] = [1, 0, 0, 1, 0, 0], randomSeed: UInt32, createdAt: Double,
                mask: [NibInkPathElement]? = nil, renderGroupID: String? = nil, renderState: NibInkRenderState? = nil,
                points: NibInkPoints, unknown: [String: NibInkJSON] = [:]) {
        self.id = id
        self.ink = ink
        self.tool = tool ?? NibInkStroke.tool(forInk: ink)
        self.rgba = rgba
        self.colorSpace = colorSpace
        self.transform = transform
        self.randomSeed = randomSeed
        self.createdAt = createdAt
        self.mask = mask
        self.renderGroupID = renderGroupID
        self.renderState = renderState
        self.points = points
        self.unknown = unknown
    }

    /// `marker` is a highlighter, `pencil` and `crayon` are pencils, every other ink is a pen.
    public static func tool(forInk ink: String) -> String {
        switch ink {
        case "com.apple.ink.marker": "highlighter"
        case "com.apple.ink.pencil", "com.apple.ink.crayon": "pencil"
        default: "pen"
        }
    }

    static let known: Set<String> = ["id", "ink", "tool", "rgba", "colorSpace", "transform", "randomSeed", "createdAt",
                                     "mask", "renderGroupID", "renderState", "points"]

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: InkKey.self)
        id = try c.optional(String.self, "id")
        ink = try c.required(String.self, "ink")
        tool = try c.optional(String.self, "tool") ?? Self.tool(forInk: ink)
        rgba = try c.required([Double].self, "rgba")
        guard rgba.count == 4 else { throw NibInkError.malformed("rgba needs 4 numbers, got \(rgba.count)") }
        colorSpace = try c.optional(String.self, "colorSpace") ?? "extendedSRGB"
        transform = try c.optional([Double].self, "transform") ?? [1, 0, 0, 1, 0, 0]
        guard transform.count == 6 else { throw NibInkError.malformed("transform needs 6 numbers, got \(transform.count)") }
        randomSeed = try c.optional(UInt32.self, "randomSeed") ?? 0
        createdAt = try c.optional(Double.self, "createdAt") ?? 0
        mask = try c.optional([NibInkPathElement].self, "mask")
        renderGroupID = try c.optional(String.self, "renderGroupID")
        renderState = try c.optional(NibInkRenderState.self, "renderState")
        points = try c.required(NibInkPoints.self, "points")
        unknown = try c.unknownMembers(known: Self.known)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: InkKey.self)
        try c.putIfPresent(id, "id")
        try c.put(ink, "ink")
        try c.put(tool, "tool")
        try c.put(rgba, "rgba")
        try c.put(colorSpace, "colorSpace")
        try c.put(transform, "transform")
        try c.put(randomSeed, "randomSeed")
        try c.put(createdAt, "createdAt")
        try c.putIfPresent(mask, "mask")
        try c.putIfPresent(renderGroupID, "renderGroupID")
        try c.putIfPresent(renderState, "renderState")
        try c.put(points, "points")
        try c.putUnknown(unknown)
    }
}

/// PencilKit 27 per-stroke render state. Written only when the stroke has one.
public struct NibInkRenderState: Codable, Sendable, Equatable {
    /// `[x, y]`, or absent.
    public var grainOffset: [Double]?
    public var unknown: [String: NibInkJSON]

    public init(grainOffset: [Double]? = nil, unknown: [String: NibInkJSON] = [:]) {
        self.grainOffset = grainOffset
        self.unknown = unknown
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: InkKey.self)
        grainOffset = try c.optional([Double].self, "grainOffset")
        unknown = try c.unknownMembers(known: ["grainOffset"])
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: InkKey.self)
        try c.putIfPresent(grainOffset, "grainOffset")
        try c.putUnknown(unknown)
    }
}

/// One element of a mask path: `["m", x, y]`, `["l", x, y]`, `["q", cx, cy, x, y]`,
/// `["c", c1x, c1y, c2x, c2y, x, y]` or `["z"]`.
public enum NibInkPathElement: Codable, Sendable, Equatable {
    case move(Double, Double)
    case line(Double, Double)
    case quad(Double, Double, Double, Double)
    case curve(Double, Double, Double, Double, Double, Double)
    case close

    public init(from decoder: any Decoder) throws {
        var c = try decoder.unkeyedContainer()
        let op = try c.decode(String.self)
        var n: [Double] = []
        while !c.isAtEnd { n.append(try c.decode(Double.self)) }
        switch (op, n.count) {
        case ("m", 2): self = .move(n[0], n[1])
        case ("l", 2): self = .line(n[0], n[1])
        case ("q", 4): self = .quad(n[0], n[1], n[2], n[3])
        case ("c", 6): self = .curve(n[0], n[1], n[2], n[3], n[4], n[5])
        case ("z", 0): self = .close
        default: throw NibInkError.malformed("mask element \(op) with \(n.count) numbers")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.unkeyedContainer()
        switch self {
        case let .move(x, y): try c.encode("m"); try c.encode(x); try c.encode(y)
        case let .line(x, y): try c.encode("l"); try c.encode(x); try c.encode(y)
        case let .quad(a, b, x, y): try c.encode("q"); for v in [a, b, x, y] { try c.encode(v) }
        case let .curve(a, b, cc, d, x, y): try c.encode("c"); for v in [a, b, cc, d, x, y] { try c.encode(v) }
        case .close: try c.encode("z")
        }
    }
}

/// Point data in a column layout: `fields` names the columns, each row of `values` is one point.
/// Columns this build does not know stay in place and are written back unchanged.
public struct NibInkPoints: Codable, Sendable, Equatable {
    public var fields: [String]
    public var values: [[Double]]
    public var unknown: [String: NibInkJSON]

    /// Columns the exporter writes, in this order. `lateralJitter` (PencilKit 27) is appended only when a point has a non-zero value.
    public static let standardFields = ["x", "y", "t", "w", "h", "opacity", "force", "azimuth", "altitude", "secondaryScale", "threshold"]

    public init(fields: [String] = NibInkPoints.standardFields, values: [[Double]] = [], unknown: [String: NibInkJSON] = [:]) {
        self.fields = fields
        self.values = values
        self.unknown = unknown
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: InkKey.self)
        fields = try c.required([String].self, "fields")
        values = try c.optional([[Double]].self, "values") ?? []
        unknown = try c.unknownMembers(known: ["fields", "values"])
        if let bad = values.firstIndex(where: { $0.count != fields.count }) {
            throw NibInkError.malformed("point \(bad) has \(values[bad].count) values for \(fields.count) fields")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: InkKey.self)
        try c.put(fields, "fields")
        try c.put(values, "values")
        try c.putUnknown(unknown)
    }

    public var count: Int { values.count }

    /// The known fields of every point, with documented defaults for missing columns.
    public var points: [NibInkPoint] {
        let col = Dictionary(fields.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        func at(_ row: [Double], _ name: String, _ fallback: Double) -> Double {
            col[name].map { row[$0] } ?? fallback
        }
        return values.enumerated().map { i, r in
            let w = at(r, "w", 1)
            return NibInkPoint(x: at(r, "x", 0), y: at(r, "y", 0), t: at(r, "t", Double(i) / 240),
                               w: w, h: at(r, "h", w), opacity: at(r, "opacity", 1), force: at(r, "force", 1),
                               azimuth: at(r, "azimuth", 0), altitude: at(r, "altitude", .pi / 2),
                               secondaryScale: at(r, "secondaryScale", 1), threshold: at(r, "threshold", 0),
                               lateralJitter: at(r, "lateralJitter", 0))
        }
    }
}

/// The known fields of one point. `t` is seconds since the stroke began; `w` and `h` are the brush size in points.
/// `azimuth` and `altitude` are radians; `opacity`, `force`, `secondaryScale` and `threshold` are PencilKit's values.
public struct NibInkPoint: Sendable, Equatable {
    public var x, y, t, w, h, opacity, force, azimuth, altitude, secondaryScale, threshold, lateralJitter: Double

    public init(x: Double, y: Double, t: Double, w: Double, h: Double, opacity: Double = 1, force: Double = 1,
                azimuth: Double = 0, altitude: Double = .pi / 2, secondaryScale: Double = 1, threshold: Double = 0,
                lateralJitter: Double = 0) {
        self.x = x; self.y = y; self.t = t; self.w = w; self.h = h
        self.opacity = opacity; self.force = force; self.azimuth = azimuth; self.altitude = altitude
        self.secondaryScale = secondaryScale; self.threshold = threshold; self.lateralJitter = lateralJitter
    }
}
