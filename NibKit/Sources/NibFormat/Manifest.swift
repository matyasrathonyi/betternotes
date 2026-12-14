import CoreGraphics
import Foundation

/// `manifest.json`: notebook metadata and the ordered page list. Format `nib.notebook`.
/// Written only on page operations, the first ink of a page, and metadata edits;
/// stroke edits never touch it.
public struct Manifest: Codable, Sendable, Hashable {
    public var format: String
    /// Version of the writer.
    public var formatVersion: Int
    /// Oldest reader that may write this file back. Newer than this build means read-only.
    public var minReaderFormatVersion: Int
    /// Stable notebook id (UUID string). Identity across renames and moves.
    public var id: String
    public var title: String
    public var createdAt: Date
    /// Updated on metadata saves only. The library sorts by file dates instead.
    public var modifiedAt: Date
    public var createdBy: CreatedBy?
    public var cover: Cover?
    public var defaults: NotebookDefaults
    public var pages: [Page]
    /// Custom outline (table of contents). Optional in the file; omitted when empty.
    public var outline: [OutlineEntry]
    public var extra: JSONObject

    public init(id: String = UUID().uuidString, title: String, createdAt: Date = .nibNow(),
                modifiedAt: Date? = nil, createdBy: CreatedBy? = nil, cover: Cover? = nil,
                defaults: NotebookDefaults = NotebookDefaults(), pages: [Page] = [],
                outline: [OutlineEntry] = [], extra: JSONObject = [:]) {
        format = NibFormat.formatName
        formatVersion = NibFormat.currentVersion
        minReaderFormatVersion = NibFormat.minReaderVersion
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt ?? createdAt
        self.createdBy = createdBy
        self.cover = cover
        self.defaults = defaults
        self.pages = pages
        self.outline = outline
        self.extra = extra
    }

    /// Whether this build may write the notebook back.
    public func access(readerVersion: Int = NibFormat.currentVersion) -> FormatAccess {
        FormatGate.access(format: format, expected: NibFormat.formatName,
                          minReader: minReaderFormatVersion, supported: readerVersion)
    }

    public func page(_ id: PageID) -> Page? { pages.first { $0.id == id } }
    public func index(of id: PageID) -> Int? { pages.firstIndex { $0.id == id } }

    /// A new page with the notebook defaults.
    public func makePage(id: PageID = PageID(), paper: Paper? = nil, size: Size? = nil) -> Page {
        Page(id: id, size: size ?? defaults.pageSize, paper: paper ?? defaults.paper)
    }

    enum CodingKeys: String, KnownKeys {
        case format, formatVersion, minReaderFormatVersion, id, title, createdAt, modifiedAt
        case createdBy, cover, defaults, pages, outline
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decode(String.self, forKey: .format)
        // From format version 3 page ink is Nib's own ink file, and `Page.init(from:)` reads an older `.pkdrawing`
        // entry as a blank page: a manifest read by this build is a version 3 manifest from here on, in memory as
        // when written (a newer manifest keeps its own, higher numbers, so `access()` still refuses it).
        formatVersion = max(try c.decodeIfPresent(Int.self, forKey: .formatVersion) ?? 0, NibFormat.currentVersion)
        minReaderFormatVersion = max(try c.decodeIfPresent(Int.self, forKey: .minReaderFormatVersion) ?? 0,
                                     NibFormat.minReaderVersion)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        modifiedAt = try c.decodeIfPresent(Date.self, forKey: .modifiedAt) ?? createdAt
        createdBy = try c.decodeIfPresent(CreatedBy.self, forKey: .createdBy)
        cover = try c.decodeIfPresent(Cover.self, forKey: .cover)
        defaults = try c.decodeIfPresent(NotebookDefaults.self, forKey: .defaults) ?? NotebookDefaults()
        // A page whose paths lead out of the package is left out (`Page.init(from:)`); its files stay where they are.
        pages = try c.decode([ContainedPath.Entry<Page>].self, forKey: .pages).compactMap(\.value)
        outline = try c.decodeIfPresent([OutlineEntry].self, forKey: .outline) ?? []
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(format, forKey: .format)
        // Every manifest this build writes lists `.nibink` page ink (version 3), whatever version it was read as:
        // a version 2 reader must open it read-only (FORMAT.md section 2, version history).
        try c.encode(max(formatVersion, NibFormat.currentVersion), forKey: .formatVersion)
        try c.encode(max(minReaderFormatVersion, NibFormat.minReaderVersion), forKey: .minReaderFormatVersion)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(modifiedAt, forKey: .modifiedAt)
        try c.encodeIfPresent(createdBy, forKey: .createdBy)
        try c.encodeIfPresent(cover, forKey: .cover)
        try c.encode(defaults, forKey: .defaults)
        try c.encode(pages, forKey: .pages)
        if !outline.isEmpty { try c.encode(outline, forKey: .outline) }
        try encoder.encodeUnknownFields(extra)
    }
}

/// Where a page came from, shown as a badge in the UI. Absent for normal pages.
public enum PageOrigin: OpenStringEnum {
    /// An ink file the manifest did not list (crash, lost manifest conflict) brought back as a page.
    case recovered
    /// Our version of a page that someone else changed at the same time.
    case conflict
    case other(String)

    public init(rawValue: String) {
        switch rawValue {
        case "recovered": self = .recovered
        case "conflict": self = .conflict
        default: self = .other(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .recovered: "recovered"
        case .conflict: "conflict"
        case .other(let s): s
        }
    }
}

/// One page entry in the manifest.
public struct Page: Codable, Sendable, Hashable, Identifiable {
    public var id: PageID
    /// Page size in points.
    public var size: Size
    public var paper: Paper
    /// Package-relative path of the page's ink file. Present even before the file exists.
    public var ink: String
    /// True once the ink file has been written. `false` with no file: blank, writable page.
    /// `true` with a missing or placeholder file: still downloading, read-only.
    public var inked: Bool
    /// The ink file's `minReaderVersion` at the last save (`NibInkFile`, FORMAT.md section 2). Before format
    /// version 3 it was `PKDrawing.requiredContentVersion`; such entries are read as blank pages (`init(from:)`).
    public var inkContentVersion: Int?
    /// Package-relative path of the page's object file, written only when that file exists.
    public var objects: String?
    public var origin: PageOrigin?
    /// The user bookmarked the page. Optional in the file; written only when true.
    public var bookmarked: Bool
    /// Quarter turns clockwise (0 to 3) of the paper only (FORMAT.md section 2). `size`, ink and
    /// objects are stored already rotated. Optional in the file; written only when not 0.
    public var rotation: Int
    /// Lowercase hex SHA-256 of the ink file as of this manifest write (FORMAT.md section 2).
    /// Optional; it can lag behind the file when the app stopped before its next manifest write, so a
    /// mismatch is a warning, never damage.
    public var inkSHA256: String?
    /// The page's label (FORMAT.md section 2, version 2): shown in place of its number in the page list and
    /// next to it in the page indicator, like a PDF page label ("iv", "A-3"). Optional; written only when
    /// not empty.
    public var label: String?
    public var extra: JSONObject

    public init(id: PageID = PageID(), size: Size = .letter, paper: Paper = .blank, ink: String? = nil,
                inked: Bool = false, inkContentVersion: Int? = nil, objects: String? = nil,
                origin: PageOrigin? = nil, bookmarked: Bool = false, rotation: Int = 0, inkSHA256: String? = nil,
                label: String? = nil, extra: JSONObject = [:]) {
        self.id = id
        self.size = size
        self.paper = paper
        self.ink = ink ?? Page.inkPath(for: id)
        self.inked = inked
        self.inkContentVersion = inkContentVersion
        self.objects = objects
        self.origin = origin
        self.bookmarked = bookmarked
        self.rotation = PageRotation.normalized(rotation)
        self.inkSHA256 = inkSHA256
        self.label = Page.normalizedLabel(label)
        self.extra = extra
    }

    /// Longest label kept, in characters (PDF labels are short; a hostile file cannot grow the page list).
    public static let maxLabelLength = 64

    /// A label as stored: trimmed, one line, at most `maxLabelLength` characters; nil when empty.
    public static func normalizedLabel(_ label: String?) -> String? {
        guard let label else { return nil }
        let line = label.components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return nil }
        return String(line.prefix(maxLabelLength))
    }

    /// `ink/<pageID>.nibink`
    public static func inkPath(for id: PageID) -> String {
        "\(NibFormat.inkFolder)/\(id.rawValue).\(NibFormat.inkExtension)"
    }

    /// For a page ink path in the pre-version 3 form (`<folder>/<stem>.pkdrawing`), the same path ending in
    /// `.nibink`; nil for any other path.
    public static func nibInkPath(forLegacy path: String) -> String? {
        let legacy = "." + NibFormat.legacyInkExtension
        guard path.hasSuffix(legacy) else { return nil }
        return String(path.dropLast(legacy.count)) + "." + NibFormat.inkExtension
    }

    /// `thumbs/<pageID>.png`, a regenerable cache.
    public static func thumbnailPath(for id: PageID) -> String {
        "\(NibFormat.thumbsFolder)/\(id.rawValue).png"
    }

    /// `objects/<pageID>.json`
    public static func objectsPath(for id: PageID) -> String {
        "\(NibFormat.objectsFolder)/\(id.rawValue).json"
    }

    enum CodingKeys: String, KnownKeys {
        case id, size, paper, ink, inked, inkContentVersion, objects, origin, bookmarked, rotation, inkSHA256, label
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(PageID.self, forKey: .id)
        size = try c.decodeIfPresent(Size.self, forKey: .size) ?? .letter
        paper = try c.decodeIfPresent(Paper.self, forKey: .paper) ?? .blank
        ink = try c.decodeIfPresent(String.self, forKey: .ink) ?? Page.inkPath(for: id)
        inked = try c.decodeIfPresent(Bool.self, forKey: .inked) ?? false
        inkContentVersion = try c.decodeIfPresent(Int.self, forKey: .inkContentVersion)
        objects = try c.decodeIfPresent(String.self, forKey: .objects)
        origin = try c.decodeIfPresent(PageOrigin.self, forKey: .origin)
        bookmarked = try c.decodeIfPresent(Bool.self, forKey: .bookmarked) ?? false
        rotation = PageRotation.normalized((try? c.decodeIfPresent(Int.self, forKey: .rotation)) ?? 0)
        inkSHA256 = (try? c.decodeIfPresent(String.self, forKey: .inkSHA256)).flatMap { $0 }
        if let legacy = Page.nibInkPath(forLegacy: ink) {
            // Page ink written before format version 3 (PencilKit). No converter: the entry
            // now names the page's `.nibink` file, which does not exist yet, so the page reads as blank and
            // writable; its first ink creates the `.nibink` file and the old `.pkdrawing` stays where it is,
            // never read, moved or written. `inked`, the PencilKit content version and the old file's checksum
            // describe the old file, so they go (a `.nibink` another device wrote in the meantime is still found
            // and read, and its placeholder still reads as downloading).
            ink = legacy
            inked = false
            inkContentVersion = nil
            inkSHA256 = nil
        }
        label = Page.normalizedLabel((try? c.decodeIfPresent(String.self, forKey: .label)).flatMap { $0 })
        // The id names the page's thumbnail and default files, and `ink` and `objects` are joined to the package
        // folder: a page whose path leads out of it (`..`, absolute) is left out of the manifest
        // (`ContainedPath.Outside`), never names a file elsewhere. Symlinks are checked where files are touched.
        for path in [id.rawValue, ink] + (objects.map { [$0] } ?? []) where !ContainedPath.isRelative(path) {
            throw ContainedPath.Outside(path)
        }
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(size, forKey: .size)
        try c.encode(paper, forKey: .paper)
        try c.encode(ink, forKey: .ink)
        try c.encode(inked, forKey: .inked)
        try c.encodeIfPresent(inkContentVersion, forKey: .inkContentVersion)
        try c.encodeIfPresent(objects, forKey: .objects)
        try c.encodeIfPresent(origin, forKey: .origin)
        if bookmarked { try c.encode(bookmarked, forKey: .bookmarked) }
        if rotation != 0 { try c.encode(rotation, forKey: .rotation) }
        try c.encodeIfPresent(inkSHA256, forKey: .inkSHA256)
        try c.encodeIfPresent(Page.normalizedLabel(label), forKey: .label)
        try encoder.encodeUnknownFields(extra)
    }
}

/// Which app and OS created the notebook. Informational only.
public struct CreatedBy: Codable, Sendable, Hashable {
    public var app: String
    public var appVersion: String?
    public var os: String?
    public var extra: JSONObject

    public init(app: String = "Nib", appVersion: String? = nil, os: String? = nil, extra: JSONObject = [:]) {
        self.app = app
        self.appVersion = appVersion
        self.os = os
        self.extra = extra
    }

    enum CodingKeys: String, KnownKeys { case app, appVersion, os }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        app = try c.decodeIfPresent(String.self, forKey: .app) ?? ""
        appVersion = try c.decodeIfPresent(String.self, forKey: .appVersion)
        os = try c.decodeIfPresent(String.self, forKey: .os)
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(app, forKey: .app)
        try c.encodeIfPresent(appVersion, forKey: .appVersion)
        try c.encodeIfPresent(os, forKey: .os)
        try encoder.encodeUnknownFields(extra)
    }
}

/// Size and paper used for new pages of this notebook.
public struct NotebookDefaults: Codable, Sendable, Hashable {
    public var pageSize: Size
    public var paper: Paper
    public var extra: JSONObject

    public init(pageSize: Size = .letter, paper: Paper = .template(.lined, margin: 72), extra: JSONObject = [:]) {
        self.pageSize = pageSize
        self.paper = paper
        self.extra = extra
    }

    enum CodingKeys: String, KnownKeys { case pageSize, paper }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pageSize = try c.decodeIfPresent(Size.self, forKey: .pageSize) ?? .letter
        paper = try c.decodeIfPresent(Paper.self, forKey: .paper) ?? .blank
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(pageSize, forKey: .pageSize)
        try c.encode(paper, forKey: .paper)
        try encoder.encodeUnknownFields(extra)
    }
}

/// Quarter turns of a page (Rotate Page). Pure geometry, shared by the store, the editor and export.
public enum PageRotation {
    /// `turns` in 0...3 (negative turns count counter-clockwise).
    public static func normalized(_ turns: Int) -> Int { ((turns % 4) + 4) % 4 }

    /// The page size after `turns` quarter turns.
    public static func rotatedSize(_ size: Size, turns: Int) -> Size {
        normalized(turns) % 2 == 1 ? Size(w: size.h, h: size.w) : size
    }

    /// Maps a point on a page of `pageSize` (y down) to the same point after `turns` quarter turns.
    public static func transform(turns: Int, pageSize: Size) -> CGAffineTransform {
        let w = CGFloat(pageSize.w), h = CGFloat(pageSize.h)
        switch normalized(turns) {
        // (x, y) -> (h - y, x)
        case 1: return CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0)
        // (x, y) -> (w - x, h - y)
        case 2: return CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h)
        // (x, y) -> (y, w - x)
        case 3: return CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w)
        default: return .identity
        }
    }

    /// For drawing the paper of a turned page: the transform from the unturned paper (drawn for
    /// `rotatedSize(size, turns: -turns)`) to the turned page of `size`.
    public static func paperTransform(turns: Int, turnedSize size: Size) -> CGAffineTransform {
        transform(turns: turns, pageSize: rotatedSize(size, turns: turns))
    }
}
