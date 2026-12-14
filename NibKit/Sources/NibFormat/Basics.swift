import Foundation

/// A color stored as a hex RGBA string, `#RRGGBBAA`. Converted to platform colors at the UI edge.
/// A string that is not valid hex is kept as is, so a file from a newer writer is never damaged.
public struct RGBA: Codable, Sendable, Hashable, CustomStringConvertible {
    public let hex: String

    /// Parses `#RRGGBBAA` or `#RRGGBB` (alpha FF). Returns nil for anything else.
    public init?(hex: String) {
        guard RGBA.parse(hex) != nil else { return nil }
        let digits = hex.dropFirst()
        self.hex = "#" + digits.uppercased() + (digits.count == 6 ? "FF" : "")
    }

    /// Components in 0...1, rounded to the nearest 8-bit step.
    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        func byte(_ v: Double) -> String {
            let b = Int((min(max(v, 0), 1) * 255).rounded())
            let s = String(b, radix: 16, uppercase: true)
            return s.count == 1 ? "0" + s : s
        }
        hex = "#" + byte(red) + byte(green) + byte(blue) + byte(alpha)
    }

    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        hex = RGBA(hex: raw)?.hex ?? raw
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(hex)
    }

    /// Red, green, blue and alpha in 0...1, or nil when the stored string is not valid hex.
    public var components: (red: Double, green: Double, blue: Double, alpha: Double)? {
        guard let v = RGBA.parse(hex) else { return nil }
        return (Double(v[0]) / 255, Double(v[1]) / 255, Double(v[2]) / 255, Double(v[3]) / 255)
    }

    public var isValid: Bool { RGBA.parse(hex) != nil }
    public var description: String { hex }

    private static func parse(_ s: String) -> [UInt8]? {
        guard s.hasPrefix("#") else { return nil }
        let digits = Array(s.utf8.dropFirst())
        guard digits.count == 8 || digits.count == 6 else { return nil }
        var bytes: [UInt8] = []
        var i = 0
        while i < digits.count {
            guard let hi = hexValue(digits[i]), let lo = hexValue(digits[i + 1]) else { return nil }
            bytes.append(hi << 4 | lo)
            i += 2
        }
        if bytes.count == 3 { bytes.append(255) }
        return bytes
    }

    private static func hexValue(_ c: UInt8) -> UInt8? {
        switch c {
        case 48...57: return c - 48
        case 65...70: return c - 55
        case 97...102: return c - 87
        default: return nil
        }
    }

    public static let white = RGBA(hex: "#FFFFFFFF")!
    public static let black = RGBA(hex: "#000000FF")!
}

/// A width and height in points, encoded as `{ "w": ..., "h": ... }`.
public struct Size: Codable, Sendable, Hashable {
    public var w: Double
    public var h: Double
    public init(w: Double, h: Double) { self.w = w; self.h = h }

    /// US Letter, 8.5 x 11 inches.
    public static let letter = Size(w: 612, h: 792)
    /// ISO A4, 210 x 297 mm.
    public static let a4 = Size(w: 595.28, h: 841.89)

    /// Longest side, in pixels, of a picture made from a page size. Sizes come from files, which may be damaged or
    /// made by hand (`{"w": 1e-300, "h": 1}`), so a side worked out from them can be far past what a bitmap can
    /// hold, or past `Int`. A 14,400 pt page (the largest a PDF page usually is) drawn at 2 pixels per point is
    /// 28,800 pixels.
    public static let maximumPixelSide = 1 << 16

    /// Most pixels a picture made from a page size may have (about 1 GB at 4 bytes a pixel): a page of 8,192 by
    /// 8,192 pt at 2 pixels per point.
    public static let maximumPixelArea = 1 << 28

    /// `value` rounded to a whole pixel count (at least 1), or nil when it is negative, not finite or above `limit`.
    public static func pixelCount(_ value: Double, limit: Int = maximumPixelSide) -> Int? {
        guard value.isFinite, value >= 0, value <= Double(limit) else { return nil }
        return max(1, Int(value.rounded()))
    }

    /// `value` rounded to whole points for a label; 0 when it is not finite, and held to about a billion either way,
    /// so a damaged size never crashes the text that shows it.
    public static func wholePoints(_ value: Double) -> Int {
        guard value.isFinite else { return 0 }
        return Int(min(max(value, -1e9), 1e9).rounded())
    }

    /// The height in pixels of a picture of this size `pixelWidth` pixels wide, or nil when either side is not a
    /// positive finite number, the height is not a usable pixel count (`pixelCount`) or the picture would be larger
    /// than `maximumPixelArea`.
    public func pixelHeight(forWidth pixelWidth: Int, limit: Int = Size.maximumPixelSide) -> Int? {
        guard w.isFinite, h.isFinite, w > 0, h > 0, pixelWidth > 0,
              let height = Size.pixelCount(Double(pixelWidth) * h / w, limit: limit),
              pixelWidth <= Size.maximumPixelArea / height else { return nil }
        return height
    }
}

/// A rectangle, origin top-left, y down, encoded as `{ "x", "y", "w", "h" }`.
public struct Rect: Codable, Sendable, Hashable {
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double
    public init(x: Double, y: Double, w: Double, h: Double) { self.x = x; self.y = y; self.w = w; self.h = h }
}

/// A string enum that keeps values it does not know, so newer files survive a rewrite.
public protocol OpenStringEnum: RawRepresentable, Codable, Sendable, Hashable where RawValue == String {
    init(rawValue: String)
}

/// Stable identifier of a page. New ids are uppercase UUID strings; recovered conflict pages
/// use the stem of their ink file name, so every device derives the same id for the same file.
public struct PageID: RawRepresentable, Codable, Sendable, Hashable, Comparable, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    /// A new random id.
    public init() { rawValue = UUID().uuidString }
    public var description: String { rawValue }
    public static func < (a: PageID, b: PageID) -> Bool { a.rawValue < b.rawValue }
}

/// Whether a reader may write a file back.
public enum FormatAccess: Sendable, Equatable {
    case readWrite
    case readOnly(ReadOnlyReason)

    public var isReadOnly: Bool { self != .readWrite }
}

public enum ReadOnlyReason: Sendable, Equatable {
    /// The file needs a newer reader (`minReaderFormatVersion` above what this build supports).
    case newerFormat(required: Int, supported: Int)
    /// The `format` field names something this build does not know.
    case unknownFormat(String)
    /// The manifest could not be read and was rebuilt or taken from the backup copy.
    case recoveredManifest
}

enum FormatGate {
    static func access(format: String, expected: String, minReader: Int, supported: Int) -> FormatAccess {
        if format != expected { return .readOnly(.unknownFormat(format)) }
        if minReader > supported { return .readOnly(.newerFormat(required: minReader, supported: supported)) }
        return .readWrite
    }
}
