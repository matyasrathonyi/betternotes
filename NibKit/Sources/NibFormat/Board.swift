import Foundation

/// A whiteboard's background (FORMAT.md section 10): a pattern and a colour.
public struct BoardBackground: Codable, Sendable, Hashable {
    public enum Pattern: OpenStringEnum {
        case blank, dots, grid
        case other(String)

        public init(rawValue: String) {
            switch rawValue {
            case "blank": self = .blank
            case "dots": self = .dots
            case "grid": self = .grid
            default: self = .other(rawValue)
            }
        }

        public var rawValue: String {
            switch self {
            case .blank: "blank"
            case .dots: "dots"
            case .grid: "grid"
            case .other(let s): s
            }
        }

        /// Menu titles.
        public var title: String {
            switch self {
            case .blank, .other: "Blank"
            case .dots: "Dot Grid"
            case .grid: "Square Grid"
            }
        }

        public static let menuOrder: [Pattern] = [.blank, .dots, .grid]
    }

    /// `white`, `yellow`, `black`, or a `#RRGGBBAA` string.
    public struct Color: RawRepresentable, Codable, Sendable, Hashable {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        public static let white = Color(rawValue: "white")
        public static let yellow = Color(rawValue: "yellow")
        public static let black = Color(rawValue: "black")
        /// Menu order.
        public static let menuOrder: [Color] = [.white, .yellow, .black]

        public var title: String {
            switch rawValue {
            case "white": "White"
            case "yellow": "Yellow"
            case "black": "Black"
            default: "Custom"
            }
        }

        /// The fill colour. Yellow is a soft paper yellow.
        public var rgba: RGBA {
            switch rawValue {
            case "white": .white
            case "yellow": RGBA(hex: "#FFF6CCFF")!
            case "black": RGBA(hex: "#1C1C1EFF")!
            default: RGBA(hex: rawValue) ?? .white
            }
        }

        /// Dots and grid lines: dark on light backgrounds, light on black.
        public var patternRGBA: RGBA {
            rawValue == "black" ? RGBA(hex: "#FFFFFF33")! : RGBA(hex: "#00000029")!
        }

        public var isDark: Bool { rawValue == "black" }
    }

    public var pattern: Pattern
    public var color: Color
    public var extra: JSONObject

    public init(pattern: Pattern = .dots, color: Color = .white, extra: JSONObject = [:]) {
        self.pattern = pattern
        self.color = color
        self.extra = extra
    }

    /// Spacing of dots and grid lines in board points at 100%.
    public static let spacing: Double = 24

    /// The preview page's paper: an older reader draws the same background.
    public var paper: Paper {
        switch pattern {
        case .dots: .template(.dotted, spacing: Self.spacing, rgba: color.rgba, lineRGBA: color.patternRGBA)
        case .grid: .template(.grid, spacing: Self.spacing, rgba: color.rgba, lineRGBA: color.patternRGBA)
        case .blank, .other: Paper(kind: .blank, rgba: color.rgba)
        }
    }

    enum CodingKeys: String, KnownKeys { case pattern, color }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pattern = try c.decodeIfPresent(Pattern.self, forKey: .pattern) ?? .dots
        color = Color(rawValue: try c.decodeIfPresent(String.self, forKey: .color) ?? "white")
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(pattern, forKey: .pattern)
        try c.encode(color.rawValue, forKey: .color)
        try encoder.encodeUnknownFields(extra)
    }
}

/// Where the screen was on a board: the board point at the top-left and the zoom (1 = 100%).
public struct BoardViewport: Codable, Sendable, Hashable {
    public var x: Double
    public var y: Double
    public var zoom: Double
    public init(x: Double, y: Double, zoom: Double) { self.x = x; self.y = y; self.zoom = zoom }
}

/// `boards/<id>/board.json` (format `nib.board`).
public struct BoardMeta: Codable, Sendable, Hashable, Identifiable {
    public static let formatName = "nib.board"
    public static let currentVersion = 0
    public static let defaultTileSize: Double = 2048
    public static let defaultExtent: Double = 40_000
    public static let fileName = "board.json"

    public var format: String
    public var formatVersion: Int
    public var minReaderFormatVersion: Int
    public var id: String
    public var title: String
    public var background: BoardBackground
    public var tileSize: Double
    public var extent: Double
    public var viewport: BoardViewport?
    public var createdAt: Date
    public var extra: JSONObject

    public init(id: String = UUID().uuidString, title: String, background: BoardBackground = BoardBackground(),
                tileSize: Double = BoardMeta.defaultTileSize, extent: Double = BoardMeta.defaultExtent,
                viewport: BoardViewport? = nil, createdAt: Date = .nibNow(), extra: JSONObject = [:]) {
        format = Self.formatName
        formatVersion = Self.currentVersion
        minReaderFormatVersion = 0
        self.id = id
        self.title = title
        self.background = background
        self.tileSize = tileSize
        self.extent = extent
        self.viewport = viewport
        self.createdAt = createdAt
        self.extra = extra
    }

    public func access(readerVersion: Int = BoardMeta.currentVersion) -> FormatAccess {
        FormatGate.access(format: format, expected: Self.formatName, minReader: minReaderFormatVersion,
                          supported: readerVersion)
    }

    enum CodingKeys: String, KnownKeys {
        case format, formatVersion, minReaderFormatVersion, id, title, background, tileSize, extent, viewport, createdAt
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decodeIfPresent(String.self, forKey: .format) ?? Self.formatName
        formatVersion = try c.decodeIfPresent(Int.self, forKey: .formatVersion) ?? 0
        minReaderFormatVersion = try c.decodeIfPresent(Int.self, forKey: .minReaderFormatVersion) ?? 0
        id = try c.decode(String.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        background = try c.decodeIfPresent(BoardBackground.self, forKey: .background) ?? BoardBackground()
        let tile = try c.decodeIfPresent(Double.self, forKey: .tileSize) ?? Self.defaultTileSize
        // A tile size or extent this build never writes (not finite, a tile under 16 pt or over a million, an extent
        // past 100 million pt) reads as the default, as zero always has: tile numbers come from `point / tileSize`
        // and must fit an `Int`.
        tileSize = tile.isFinite && (16...1_000_000).contains(tile) ? tile : Self.defaultTileSize
        let ext = try c.decodeIfPresent(Double.self, forKey: .extent) ?? Self.defaultExtent
        extent = ext.isFinite && ext > 0 && ext <= 100_000_000 ? ext : Self.defaultExtent
        viewport = try? c.decodeIfPresent(BoardViewport.self, forKey: .viewport)
        createdAt = (try? c.decodeIfPresent(Date.self, forKey: .createdAt)) ?? Date(timeIntervalSince1970: 0)
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(format, forKey: .format)
        try c.encode(formatVersion, forKey: .formatVersion)
        try c.encode(minReaderFormatVersion, forKey: .minReaderFormatVersion)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(background, forKey: .background)
        try c.encode(tileSize, forKey: .tileSize)
        try c.encode(extent, forKey: .extent)
        try c.encodeIfPresent(viewport, forKey: .viewport)
        try c.encode(createdAt, forKey: .createdAt)
        try encoder.encodeUnknownFields(extra)
    }
}

/// One square of a board's tiling (FORMAT.md section 10). Names are `<tx>_<ty>`.
public struct BoardTile: Hashable, Sendable, Comparable, CustomStringConvertible {
    public var x: Int
    public var y: Int
    public init(x: Int, y: Int) { self.x = x; self.y = y }

    /// The tile holding board point (px, py). Points come from files (an object's frame), so a coordinate that is not
    /// finite counts as 0 and one past a billion tiles is held there, never past what an `Int` holds.
    public init(containing px: Double, _ py: Double, tileSize: Double) {
        x = Self.index(px / tileSize)
        y = Self.index(py / tileSize)
    }

    /// `value` rounded down to a tile number: 0 when it is not finite, held within a billion either way.
    public static func index(_ value: Double) -> Int {
        guard value.isFinite else { return 0 }
        return Int(min(max(value.rounded(.down), -1e9), 1e9))
    }

    public var name: String { "\(x)_\(y)" }
    public var description: String { name }

    /// Parses `<tx>_<ty>` (the stem of a tile file, without a conflict suffix).
    public init?(name: String) {
        let parts = name.split(separator: "_", omittingEmptySubsequences: false)
        guard parts.count == 2, let x = Int(parts[0]), let y = Int(parts[1]) else { return nil }
        self.x = x
        self.y = y
    }

    /// Reading order: rows top to bottom, left to right.
    public static func < (a: BoardTile, b: BoardTile) -> Bool { (a.y, a.x) < (b.y, b.x) }

    /// The tile's rectangle in board points.
    public func rect(tileSize: Double) -> Rect {
        Rect(x: Double(x) * tileSize, y: Double(y) * tileSize, w: tileSize, h: tileSize)
    }

    /// Tiles ordered by distance of their centre from a board point: the order a reader loads them in.
    public static func nearestFirst(_ tiles: [BoardTile], to px: Double, _ py: Double, tileSize: Double) -> [BoardTile] {
        func d(_ t: BoardTile) -> Double {
            let cx = (Double(t.x) + 0.5) * tileSize - px, cy = (Double(t.y) + 0.5) * tileSize - py
            return cx * cx + cy * cy
        }
        return tiles.sorted { (d($0), $0) < (d($1), $1) }
    }
}

/// Paths inside a whiteboard package.
public enum BoardPaths {
    public static let inkFolder = "ink"
    public static let objectsFolder = "objects"

    public static func folder(_ board: String) -> String { "\(DocumentKind.whiteboardFolder)/\(board)" }
    public static func meta(_ board: String) -> String { "\(folder(board))/\(BoardMeta.fileName)" }
    public static func ink(_ board: String, _ tile: BoardTile) -> String {
        "\(folder(board))/\(inkFolder)/\(tile.name).\(NibFormat.boardInkExtension)"
    }
    public static func objects(_ board: String, _ tile: BoardTile) -> String {
        "\(folder(board))/\(objectsFolder)/\(tile.name).json"
    }
    /// A tile file name's tile, also for a conflict copy (`<tx>_<ty>.conflict-<8hex>.<ext>`).
    public static func tile(ofFile name: String) -> (tile: BoardTile, isConflict: Bool)? {
        let stem = name.split(separator: ".").first.map(String.init) ?? name
        guard let tile = BoardTile(name: stem) else { return nil }
        return (tile, name.contains(".conflict-"))
    }
    /// Where a deleted board goes (inside the package's `removed/`).
    public static func removed(_ board: String) -> String {
        "\(NibFormat.removedFolder)/\(DocumentKind.whiteboardFolder)/\(board)"
    }
}

extension Size {
    /// Size of a whiteboard's preview page (the library card's 4:3).
    public static let boardPreview = Size(w: 1024, h: 768)
}
