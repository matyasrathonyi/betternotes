import Foundation

/// `objects/<pageID>.json`: the layers and objects of one page. Format `nib.page.objects`.
/// Absent file means one default layer that holds only the page's ink file.
/// Object edits never touch the manifest.
public struct PageObjects: Codable, Sendable, Hashable {
    /// Value of the `format` field.
    public static let formatName = "nib.page.objects"

    /// Highest object format version this build writes and fully understands.
    ///
    /// Version history (one line per version, what was added):
    /// - 0: layers with one ink item each; `text` and `image` objects; reserved types kept as unknown.
    /// - 1: `shape` objects (additive: version 0 readers keep them as unknown items, so
    ///   `minReaderFormatVersion` stays 0).
    /// - 2: sticky notes (`text` + `sticky`), Full-Page Typing (`text` + `fullPage`), list markers and
    ///   paragraph `preset`, shape `label`, connectors (`route`, `start`, `end`, `arrowEnd`), `locked` in
    ///   use. Additive: older readers keep the members as unknown fields.
    /// - 3: `link` items (a link area with a `target`); shape kind `path`
    ///   (`contours` of line and curve segments), shape `shadow`, stroke `dashLengths`, curved connectors through
    ///   middle `points`, tape `pattern`, image `page` (a page of a multi-page PDF asset). Additive: older readers
    ///   keep the items as unknown items and the members as unknown fields.
    public static let currentVersion = 3

    /// Id of the one layer v0 writes.
    public static let defaultLayerID = "default"

    public var format: String
    public var formatVersion: Int
    public var minReaderFormatVersion: Int
    public var pageId: PageID
    /// Ordered back to front.
    public var layers: [Layer]
    public var extra: JSONObject

    public init(pageId: PageID, layers: [Layer], extra: JSONObject = [:]) {
        format = PageObjects.formatName
        formatVersion = PageObjects.currentVersion
        minReaderFormatVersion = 0
        self.pageId = pageId
        self.layers = layers
        self.extra = extra
    }

    /// One default layer holding only the page's ink item.
    public static func empty(pageId: PageID, inkPath: String? = nil) -> PageObjects {
        PageObjects(pageId: pageId, layers: [Layer(id: defaultLayerID, items: [
            .ink(InkItem(id: "ink-default", z: "a0", src: inkPath ?? Page.inkPath(for: pageId))),
        ])])
    }

    public func access(readerVersion: Int = PageObjects.currentVersion) -> FormatAccess {
        FormatGate.access(format: format, expected: PageObjects.formatName,
                          minReader: minReaderFormatVersion, supported: readerVersion)
    }

    enum CodingKeys: String, KnownKeys {
        case format, formatVersion, minReaderFormatVersion, pageId, layers
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decode(String.self, forKey: .format)
        formatVersion = try c.decodeIfPresent(Int.self, forKey: .formatVersion) ?? 0
        minReaderFormatVersion = try c.decodeIfPresent(Int.self, forKey: .minReaderFormatVersion) ?? 0
        pageId = try c.decode(PageID.self, forKey: .pageId)
        layers = try c.decodeIfPresent([Layer].self, forKey: .layers) ?? []
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(format, forKey: .format)
        try c.encode(formatVersion, forKey: .formatVersion)
        try c.encode(minReaderFormatVersion, forKey: .minReaderFormatVersion)
        try c.encode(pageId, forKey: .pageId)
        try c.encode(layers, forKey: .layers)
        try encoder.encodeUnknownFields(extra)
    }
}

/// One layer: exactly one ink item plus objects, ordered by `(z, id)`.
public struct Layer: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String?
    public var visible: Bool
    /// Reserved (Tier 3): a locked layer takes no edits.
    public var locked: Bool
    public var opacity: Double
    public var items: [PageItem]
    public var extra: JSONObject

    public init(id: String, name: String? = nil, visible: Bool = true, locked: Bool = false,
                opacity: Double = 1, items: [PageItem], extra: JSONObject = [:]) {
        self.id = id
        self.name = name
        self.visible = visible
        self.locked = locked
        self.opacity = opacity
        self.items = items
        self.extra = extra
    }

    /// Items in render order (back to front): by `z` in byte order, then by `id`.
    public var sortedItems: [PageItem] {
        items.sorted { a, b in
            a.z == b.z ? FractionalIndex.precedes(a.id, b.id) : FractionalIndex.precedes(a.z, b.z)
        }
    }

    /// The layer's ink item (the first one if a file has several).
    public var inkItem: InkItem? {
        for case .ink(let ink) in items { return ink }
        return nil
    }

    /// Items that render under the ink canvas.
    public var itemsBelowInk: [PageItem] {
        guard let ink = inkItem else { return [] }
        return sortedItems.prefix { $0.id != ink.id }.filter { !$0.isInk }
    }

    /// Items that render over the ink canvas.
    public var itemsAboveInk: [PageItem] {
        guard let ink = inkItem else { return sortedItems.filter { !$0.isInk } }
        let sorted = sortedItems
        guard let i = sorted.firstIndex(where: { $0.id == ink.id }) else { return [] }
        return Array(sorted[(i + 1)...]).filter { !$0.isInk }
    }

    public enum Placement: Sendable { case belowInk, aboveInk }

    /// A `z` key for a new object: directly under the ink (on top of the other objects below it),
    /// or on top of everything.
    public func zForNewObject(_ placement: Placement) throws -> String {
        let sorted = sortedItems.filter { FractionalIndex.isValid($0.z) }
        switch placement {
        case .aboveInk:
            return try FractionalIndex.keyBetween(sorted.last?.z, nil)
        case .belowInk:
            guard let ink = inkItem else { return try FractionalIndex.keyBetween(sorted.last?.z, nil) }
            let below = sorted.prefix { $0.id != ink.id }
            return try FractionalIndex.keyBetween(below.last?.z, ink.z)
        }
    }

    enum CodingKeys: String, KnownKeys { case id, name, visible, locked, opacity, items }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        visible = try c.decodeIfPresent(Bool.self, forKey: .visible) ?? true
        locked = try c.decodeIfPresent(Bool.self, forKey: .locked) ?? false
        opacity = try c.decodeIfPresent(Double.self, forKey: .opacity) ?? 1
        items = try c.decodeIfPresent([PageItem].self, forKey: .items) ?? []
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encode(visible, forKey: .visible)
        try c.encode(locked, forKey: .locked)
        try c.encode(opacity, forKey: .opacity)
        try c.encode(items, forKey: .items)
        try encoder.encodeUnknownFields(extra)
    }
}

/// One entry of a layer. Unknown types are kept byte for byte in meaning, not drawn, not selectable, and
/// survive saves.
public enum PageItem: Codable, Sendable, Hashable, Identifiable {
    case ink(InkItem)
    case text(TextObject)
    case image(ImageObject)
    case shape(ShapeObject)
    /// A tape strip (version 2): FORMAT.md section 4, `tape`.
    case tape(TapeObject)
    /// A link area (version 3): FORMAT.md section 4, `link`.
    case link(LinkObject)
    case unknown(UnknownItem)

    public var id: String {
        switch self {
        case .ink(let i): i.id
        case .text(let t): t.header.id
        case .image(let i): i.header.id
        case .shape(let s): s.header.id
        case .tape(let t): t.header.id
        case .link(let l): l.header.id
        case .unknown(let u): u.id
        }
    }

    public var z: String {
        switch self {
        case .ink(let i): i.z
        case .text(let t): t.header.z
        case .image(let i): i.header.z
        case .shape(let s): s.header.z
        case .tape(let t): t.header.z
        case .link(let l): l.header.z
        case .unknown(let u): u.z
        }
    }

    public var type: String {
        switch self {
        case .ink: "ink"
        case .text: "text"
        case .image: "image"
        case .shape: "shape"
        case .tape: "tape"
        case .link: "link"
        case .unknown(let u): u.type
        }
    }

    public var isInk: Bool { if case .ink = self { true } else { false } }

    private enum TypeKey: String, CodingKey { case type }

    public init(from decoder: any Decoder) throws {
        let type = try decoder.container(keyedBy: TypeKey.self).decodeIfPresent(String.self, forKey: .type)
        switch type {
        case "ink": self = .ink(try InkItem(from: decoder))
        case "text": self = .text(try TextObject(from: decoder))
        case "image":
            // A picture whose path leads out of the package stays as written and is never drawn or read.
            do { self = .image(try ImageObject(from: decoder)) } catch is ContainedPath.Outside {
                self = .unknown(try UnknownItem(from: decoder))
            }
        case "shape":
            // A shape this build cannot read (a field of another type) is kept as it is, never dropped.
            if let s = try? ShapeObject(from: decoder) { self = .shape(s) } else { self = .unknown(try UnknownItem(from: decoder)) }
        case "tape":
            // Same rule: a strip this build cannot read stays as written.
            if let t = try? TapeObject(from: decoder) { self = .tape(t) } else { self = .unknown(try UnknownItem(from: decoder)) }
        case "link":
            // A link this build cannot read (no target, a frame that is not a box) stays as written.
            if let l = try? LinkObject(from: decoder) { self = .link(l) } else { self = .unknown(try UnknownItem(from: decoder)) }
        default: self = .unknown(try UnknownItem(from: decoder))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        switch self {
        case .ink(let i): try i.encode(to: encoder)
        case .text(let t): try t.encode(to: encoder)
        case .image(let i): try i.encode(to: encoder)
        case .shape(let s): try s.encode(to: encoder)
        case .tape(let t): try t.encode(to: encoder)
        case .link(let l): try l.encode(to: encoder)
        case .unknown(let u): try u.encode(to: encoder)
        }
    }
}

/// An item whose type this build does not know. Every field is kept as read.
public struct UnknownItem: Codable, Sendable, Hashable {
    public var raw: JSONObject

    public init(raw: JSONObject) { self.raw = raw }

    public var id: String { if case .string(let s) = raw["id"] { s } else { "" } }
    public var z: String { if case .string(let s) = raw["z"] { s } else { "" } }
    public var type: String { if case .string(let s) = raw["type"] { s } else { "" } }

    public init(from decoder: any Decoder) throws {
        raw = try decoder.unknownFields(known: [])
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: AnyCodingKey.self)
        for (k, v) in raw { try c.encode(v, forKey: AnyCodingKey(k)) }
    }
}

/// Ink role inside a layer. v0 writes only `main`. `highlight` is reserved for highlighter
/// strokes kept under the writing.
public enum InkRole: OpenStringEnum {
    case main, highlight
    case other(String)

    public init(rawValue: String) {
        switch rawValue {
        case "main": self = .main
        case "highlight": self = .highlight
        default: self = .other(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .main: "main"
        case .highlight: "highlight"
        case .other(let s): s
        }
    }
}

/// The layer's ink drawing. For the default layer `src` equals the manifest page's `ink`.
public struct InkItem: Codable, Sendable, Hashable {
    public var id: String
    public var z: String
    public var src: String
    public var role: InkRole
    public var extra: JSONObject

    public init(id: String, z: String, src: String, role: InkRole = .main, extra: JSONObject = [:]) {
        self.id = id
        self.z = z
        self.src = src
        self.role = role
        self.extra = extra
    }

    enum CodingKeys: String, KnownKeys { case id, type, z, src, role }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        z = try c.decode(String.self, forKey: .z)
        src = try c.decode(String.self, forKey: .src)
        role = try c.decodeIfPresent(InkRole.self, forKey: .role) ?? .main
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode("ink", forKey: .type)
        try c.encode(z, forKey: .z)
        try c.encode(src, forKey: .src)
        try c.encode(role, forKey: .role)
        try encoder.encodeUnknownFields(extra)
    }
}

/// Explicit link from an object to a moment in an audio recording (Tier 2, reserved).
public struct AudioAnchor: Codable, Sendable, Hashable {
    public var recordingId: String
    public var t: Double
    public init(recordingId: String, t: Double) { self.recordingId = recordingId; self.t = t }
}

/// Fields every object type shares.
public struct ObjectHeader: Sendable, Hashable {
    /// UUID string, stable forever. Links and selection refer to it.
    public var id: String
    /// Fractional index key.
    public var z: String
    /// Unrotated box in page points, origin top-left.
    public var frame: Rect
    /// Radians about the frame center.
    public var rotation: Double
    public var opacity: Double
    /// Reserved (Tier 2): a locked object cannot be moved, resized or deleted, only duplicated.
    public var locked: Bool
    /// Reserved (Tier 2): objects with the same group id move together.
    public var groupId: String?
    public var createdAt: Date
    public var modifiedAt: Date
    public var audio: AudioAnchor?
    /// Free bag for extensions; preserved.
    public var meta: JSONObject?

    public init(id: String = UUID().uuidString, z: String, frame: Rect, rotation: Double = 0,
                opacity: Double = 1, locked: Bool = false, groupId: String? = nil,
                createdAt: Date = .nibNow(), modifiedAt: Date? = nil, audio: AudioAnchor? = nil,
                meta: JSONObject? = nil) {
        self.id = id
        self.z = z
        self.frame = frame
        self.rotation = rotation
        self.opacity = opacity
        self.locked = locked
        self.groupId = groupId
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt ?? createdAt
        self.audio = audio
        self.meta = meta
    }

    enum CodingKeys: String, KnownKeys {
        case id, type, z, frame, rotation, opacity, locked, groupId, createdAt, modifiedAt, audio, meta
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        z = try c.decode(String.self, forKey: .z)
        frame = try c.decode(Rect.self, forKey: .frame)
        rotation = try c.decodeIfPresent(Double.self, forKey: .rotation) ?? 0
        opacity = try c.decodeIfPresent(Double.self, forKey: .opacity) ?? 1
        locked = try c.decodeIfPresent(Bool.self, forKey: .locked) ?? false
        groupId = try c.decodeIfPresent(String.self, forKey: .groupId)
        let created = try c.decodeIfPresent(Date.self, forKey: .createdAt)
        createdAt = created ?? Date(timeIntervalSince1970: 0)
        modifiedAt = try c.decodeIfPresent(Date.self, forKey: .modifiedAt) ?? createdAt
        audio = try c.decodeIfPresent(AudioAnchor.self, forKey: .audio)
        meta = try c.decodeIfPresent(JSONObject.self, forKey: .meta)
    }

    func encode(to encoder: any Encoder, type: String) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(type, forKey: .type)
        try c.encode(z, forKey: .z)
        try c.encode(frame, forKey: .frame)
        try c.encode(rotation, forKey: .rotation)
        try c.encode(opacity, forKey: .opacity)
        try c.encode(locked, forKey: .locked)
        try c.encodeIfPresent(groupId, forKey: .groupId)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(modifiedAt, forKey: .modifiedAt)
        try c.encodeIfPresent(audio, forKey: .audio)
        try c.encodeIfPresent(meta, forKey: .meta)
    }
}

extension ObjectHeader {
    /// Add Comment (FORMAT.md section 4, `meta.comment`): a local note on the object. Nil when
    /// there is none; setting nil or an empty string removes it (and an empty `meta` with it).
    public var comment: String? {
        get {
            guard case .string(let s)? = meta?["comment"], !s.isEmpty else { return nil }
            return s
        }
        set {
            var m = meta ?? [:]
            if let newValue, !newValue.isEmpty { m["comment"] = .string(newValue) } else {
                m["comment"] = nil
                m["commentResolved"] = nil
            }
            meta = m.isEmpty ? nil : m
        }
    }

    /// Resolve (`meta.commentResolved`): the comment is kept but its mark hides unless Show
    /// Resolved Comments is on. False when absent; removing the comment removes it too.
    public var commentResolved: Bool {
        get { if case .bool(true)? = meta?["commentResolved"] { true } else { false } }
        set {
            var m = meta ?? [:]
            m["commentResolved"] = newValue && comment != nil ? .bool(true) : nil
            meta = m.isEmpty ? nil : m
        }
    }
}

/// An image placed on a page. The asset is content-addressed and never modified.
public struct ImageObject: Codable, Sendable, Hashable {
    public var header: ObjectHeader
    /// `assets/<sha256>.<ext>`
    public var asset: String
    /// Natural pixel size after EXIF orientation.
    public var pixelSize: Size
    /// Normalised crop rect (0...1) in the oriented image space. Nil means uncropped.
    public var crop: Rect?
    /// Optional freehand crop polygon in the same normalised space, `[[x, y], ...]`.
    public var cropPath: [[Double]]?
    public var flipX: Bool
    public var flipY: Bool
    /// Accessibility description.
    public var alt: String?
    /// Version 3: the page (1-based) of a PDF asset this image shows. Nil means page 1.
    public var page: Int?
    public var extra: JSONObject

    public init(header: ObjectHeader, asset: String, pixelSize: Size, crop: Rect? = nil,
                cropPath: [[Double]]? = nil, flipX: Bool = false, flipY: Bool = false,
                alt: String? = nil, page: Int? = nil, extra: JSONObject = [:]) {
        self.header = header
        self.asset = asset
        self.pixelSize = pixelSize
        self.crop = crop
        self.cropPath = cropPath
        self.flipX = flipX
        self.flipY = flipY
        self.alt = alt
        self.page = page
        self.extra = extra
    }

    /// The PDF page to draw (1-based, at least 1).
    public var pdfPage: Int { max(page ?? 1, 1) }

    enum CodingKeys: String, KnownKeys { case asset, pixelSize, crop, cropPath, flipX, flipY, alt, page }

    public init(from decoder: any Decoder) throws {
        header = try ObjectHeader(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        asset = try c.decode(String.self, forKey: .asset)
        // Joined to the package folder: a picture whose path leads out of it is kept as an unknown item.
        guard ContainedPath.isRelative(asset) else { throw ContainedPath.Outside(asset) }
        pixelSize = try c.decodeIfPresent(Size.self, forKey: .pixelSize) ?? Size(w: 0, h: 0)
        crop = try c.decodeIfPresent(Rect.self, forKey: .crop)
        cropPath = try c.decodeIfPresent([[Double]].self, forKey: .cropPath)
        flipX = try c.decodeIfPresent(Bool.self, forKey: .flipX) ?? false
        flipY = try c.decodeIfPresent(Bool.self, forKey: .flipY) ?? false
        alt = try c.decodeIfPresent(String.self, forKey: .alt)
        // A `page` this build cannot read stays in `extra` and is written back as it was.
        page = (try? c.decodeIfPresent(Int.self, forKey: .page)) ?? nil
        var known = CodingKeys.names.union(ObjectHeader.CodingKeys.names)
        if page == nil { known.remove("page") }
        extra = try decoder.unknownFields(known: known)
    }

    public func encode(to encoder: any Encoder) throws {
        try header.encode(to: encoder, type: "image")
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(asset, forKey: .asset)
        try c.encode(pixelSize, forKey: .pixelSize)
        try c.encodeIfPresent(crop, forKey: .crop)
        try c.encodeIfPresent(cropPath, forKey: .cropPath)
        try c.encode(flipX, forKey: .flipX)
        try c.encode(flipY, forKey: .flipY)
        try c.encodeIfPresent(alt, forKey: .alt)
        try c.encodeIfPresent(page, forKey: .page)
        try encoder.encodeUnknownFields(extra)
    }
}

/// A text box: plain text plus UTF-16 attribute runs and paragraph runs.
/// Mapped to `NSAttributedString` at the UI edge; never Apple's Codable or RTF output.
public struct TextObject: Codable, Sendable, Hashable {
    public var header: ObjectHeader
    /// The full plain string. Search, export and old readers work from this alone.
    public var text: String
    public var style: TextStyle
    /// Sorted, non-overlapping character runs. Offsets in UTF-16 code units (equal to `NSRange`).
    public var runs: [TextRun]
    /// Paragraph-level runs covering whole paragraphs.
    public var paragraphs: [ParagraphRun]
    /// Version 2: the item is a sticky note (colour in `style.background`).
    public var sticky: StickyNote?
    /// Version 2: the page's Full-Page Typing text.
    public var fullPage: Bool?
    public var extra: JSONObject

    public init(header: ObjectHeader, text: String, style: TextStyle = TextStyle(),
                runs: [TextRun] = [], paragraphs: [ParagraphRun] = [], sticky: StickyNote? = nil,
                fullPage: Bool? = nil, extra: JSONObject = [:]) {
        self.header = header
        self.text = text
        self.style = style
        self.runs = runs
        self.paragraphs = paragraphs
        self.sticky = sticky
        self.fullPage = fullPage
        self.extra = extra
    }

    public var isSticky: Bool { sticky != nil }
    public var isFullPage: Bool { fullPage == true }

    enum CodingKeys: String, KnownKeys { case text, style, runs, paragraphs, sticky, fullPage }

    public init(from decoder: any Decoder) throws {
        header = try ObjectHeader(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        style = try c.decodeIfPresent(TextStyle.self, forKey: .style) ?? TextStyle()
        runs = try c.decodeIfPresent([TextRun].self, forKey: .runs) ?? []
        paragraphs = try c.decodeIfPresent([ParagraphRun].self, forKey: .paragraphs) ?? []
        sticky = try? c.decodeIfPresent(StickyNote.self, forKey: .sticky)
        fullPage = try? c.decodeIfPresent(Bool.self, forKey: .fullPage)
        var known = CodingKeys.names.union(ObjectHeader.CodingKeys.names)
        // A member this build could not read stays in `extra`, written back unchanged.
        if sticky == nil { known.remove(CodingKeys.sticky.rawValue) }
        if fullPage == nil { known.remove(CodingKeys.fullPage.rawValue) }
        extra = try decoder.unknownFields(known: known)
    }

    public func encode(to encoder: any Encoder) throws {
        try header.encode(to: encoder, type: "text")
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(text, forKey: .text)
        try c.encode(style, forKey: .style)
        try c.encode(runs, forKey: .runs)
        try c.encode(paragraphs, forKey: .paragraphs)
        try c.encodeIfPresent(sticky, forKey: .sticky)
        try c.encodeIfPresent(fullPage, forKey: .fullPage)
        try encoder.encodeUnknownFields(extra)
    }
}

/// Version 2: what makes a text item a sticky note.
public struct StickyNote: Codable, Sendable, Hashable {
    public var collapsed: Bool
    public var extra: JSONObject

    public init(collapsed: Bool = false, extra: JSONObject = [:]) {
        self.collapsed = collapsed
        self.extra = extra
    }

    /// Side of a collapsed note's icon, page points.
    public static let iconSide = 24.0

    enum CodingKeys: String, KnownKeys { case collapsed }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        collapsed = try c.decodeIfPresent(Bool.self, forKey: .collapsed) ?? false
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if collapsed { try c.encode(collapsed, forKey: .collapsed) }
        try encoder.encodeUnknownFields(extra)
    }
}

public enum TextAlign: OpenStringEnum {
    case left, center, right, justified
    case other(String)

    public init(rawValue: String) {
        switch rawValue {
        case "left": self = .left
        case "center": self = .center
        case "right": self = .right
        case "justified": self = .justified
        default: self = .other(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .left: "left"
        case .center: "center"
        case .right: "right"
        case .justified: "justified"
        case .other(let s): s
        }
    }
}

/// `"auto"` or a line height multiple.
public enum LineSpacing: Codable, Sendable, Hashable {
    case auto
    case multiple(Double)

    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let n = try? c.decode(Double.self) { self = .multiple(n) } else { self = .auto }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .auto: try c.encode("auto")
        case .multiple(let n): try c.encode(n)
        }
    }
}

public struct TextBorder: Codable, Sendable, Hashable {
    public var rgba: RGBA
    public var width: Double
    public init(rgba: RGBA, width: Double) { self.rgba = rgba; self.width = width }
}

/// Box defaults for unstyled text and the look of the box.
public struct TextStyle: Codable, Sendable, Hashable {
    public var font: String
    public var size: Double
    public var rgba: RGBA
    public var align: TextAlign
    public var lineSpacing: LineSpacing
    public var autoHeight: Bool
    public var background: RGBA?
    public var border: TextBorder?
    public var padding: Double
    public var cornerRadius: Double
    public var shadow: Bool
    public var extra: JSONObject

    public init(font: String = "system", size: Double = 17, rgba: RGBA = RGBA(hex: "#1C1C1EFF")!,
                align: TextAlign = .left, lineSpacing: LineSpacing = .auto, autoHeight: Bool = true,
                background: RGBA? = nil, border: TextBorder? = nil, padding: Double = 6,
                cornerRadius: Double = 0, shadow: Bool = false, extra: JSONObject = [:]) {
        self.font = font
        self.size = size
        self.rgba = rgba
        self.align = align
        self.lineSpacing = lineSpacing
        self.autoHeight = autoHeight
        self.background = background
        self.border = border
        self.padding = padding
        self.cornerRadius = cornerRadius
        self.shadow = shadow
        self.extra = extra
    }

    enum CodingKeys: String, KnownKeys {
        case font, size, rgba, align, lineSpacing, autoHeight, background, border, padding, cornerRadius, shadow
    }

    public init(from decoder: any Decoder) throws {
        let d = TextStyle()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        font = try c.decodeIfPresent(String.self, forKey: .font) ?? d.font
        size = try c.decodeIfPresent(Double.self, forKey: .size) ?? d.size
        rgba = try c.decodeIfPresent(RGBA.self, forKey: .rgba) ?? d.rgba
        align = try c.decodeIfPresent(TextAlign.self, forKey: .align) ?? d.align
        lineSpacing = try c.decodeIfPresent(LineSpacing.self, forKey: .lineSpacing) ?? d.lineSpacing
        autoHeight = try c.decodeIfPresent(Bool.self, forKey: .autoHeight) ?? d.autoHeight
        background = try c.decodeIfPresent(RGBA.self, forKey: .background)
        border = try c.decodeIfPresent(TextBorder.self, forKey: .border)
        padding = try c.decodeIfPresent(Double.self, forKey: .padding) ?? d.padding
        cornerRadius = try c.decodeIfPresent(Double.self, forKey: .cornerRadius) ?? d.cornerRadius
        shadow = try c.decodeIfPresent(Bool.self, forKey: .shadow) ?? d.shadow
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(font, forKey: .font)
        try c.encode(size, forKey: .size)
        try c.encode(rgba, forKey: .rgba)
        try c.encode(align, forKey: .align)
        try c.encode(lineSpacing, forKey: .lineSpacing)
        try c.encode(autoHeight, forKey: .autoHeight)
        try c.encodeIfPresent(background, forKey: .background)
        try c.encodeIfPresent(border, forKey: .border)
        try c.encode(padding, forKey: .padding)
        try c.encode(cornerRadius, forKey: .cornerRadius)
        try c.encode(shadow, forKey: .shadow)
        try encoder.encodeUnknownFields(extra)
    }
}

/// Link target from text or an area. Stored flat so unknown kinds survive.
public struct TextLink: Codable, Sendable, Hashable {
    public enum Kind: OpenStringEnum {
        case page, notebook, url, audio
        case other(String)

        public init(rawValue: String) {
            switch rawValue {
            case "page": self = .page
            case "notebook": self = .notebook
            case "url": self = .url
            case "audio": self = .audio
            default: self = .other(rawValue)
            }
        }

        public var rawValue: String {
            switch self {
            case .page: "page"
            case .notebook: "notebook"
            case .url: "url"
            case .audio: "audio"
            case .other(let s): s
            }
        }
    }

    public var kind: Kind
    public var pageId: PageID?
    public var notebookId: String?
    public var url: String?
    public var recordingId: String?
    public var t: Double?
    public var extra: JSONObject

    public init(kind: Kind, pageId: PageID? = nil, notebookId: String? = nil, url: String? = nil,
                recordingId: String? = nil, t: Double? = nil, extra: JSONObject = [:]) {
        self.kind = kind
        self.pageId = pageId
        self.notebookId = notebookId
        self.url = url
        self.recordingId = recordingId
        self.t = t
        self.extra = extra
    }

    enum CodingKeys: String, KnownKeys { case kind, pageId, notebookId, url, recordingId, t }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(Kind.self, forKey: .kind)
        pageId = try c.decodeIfPresent(PageID.self, forKey: .pageId)
        notebookId = try c.decodeIfPresent(String.self, forKey: .notebookId)
        url = try c.decodeIfPresent(String.self, forKey: .url)
        recordingId = try c.decodeIfPresent(String.self, forKey: .recordingId)
        t = try c.decodeIfPresent(Double.self, forKey: .t)
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind, forKey: .kind)
        try c.encodeIfPresent(pageId, forKey: .pageId)
        try c.encodeIfPresent(notebookId, forKey: .notebookId)
        try c.encodeIfPresent(url, forKey: .url)
        try c.encodeIfPresent(recordingId, forKey: .recordingId)
        try c.encodeIfPresent(t, forKey: .t)
        try encoder.encodeUnknownFields(extra)
    }
}

/// Character attributes over `start ..< start + length` (UTF-16 code units). All keys optional.
public struct TextRun: Codable, Sendable, Hashable {
    public var start: Int
    public var length: Int
    public var bold: Bool?
    public var italic: Bool?
    public var underline: Bool?
    public var strike: Bool?
    public var rgba: RGBA?
    public var size: Double?
    public var font: String?
    public var highlight: RGBA?
    public var link: TextLink?
    public var extra: JSONObject

    public init(start: Int, length: Int, bold: Bool? = nil, italic: Bool? = nil, underline: Bool? = nil,
                strike: Bool? = nil, rgba: RGBA? = nil, size: Double? = nil, font: String? = nil,
                highlight: RGBA? = nil, link: TextLink? = nil, extra: JSONObject = [:]) {
        self.start = start
        self.length = length
        self.bold = bold
        self.italic = italic
        self.underline = underline
        self.strike = strike
        self.rgba = rgba
        self.size = size
        self.font = font
        self.highlight = highlight
        self.link = link
        self.extra = extra
    }

    enum CodingKeys: String, KnownKeys {
        case start, length, bold, italic, underline, strike, rgba, size, font, highlight, link
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        start = try c.decode(Int.self, forKey: .start)
        length = try c.decode(Int.self, forKey: .length)
        bold = try c.decodeIfPresent(Bool.self, forKey: .bold)
        italic = try c.decodeIfPresent(Bool.self, forKey: .italic)
        underline = try c.decodeIfPresent(Bool.self, forKey: .underline)
        strike = try c.decodeIfPresent(Bool.self, forKey: .strike)
        rgba = try c.decodeIfPresent(RGBA.self, forKey: .rgba)
        size = try c.decodeIfPresent(Double.self, forKey: .size)
        font = try c.decodeIfPresent(String.self, forKey: .font)
        highlight = try c.decodeIfPresent(RGBA.self, forKey: .highlight)
        link = try c.decodeIfPresent(TextLink.self, forKey: .link)
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(start, forKey: .start)
        try c.encode(length, forKey: .length)
        try c.encodeIfPresent(bold, forKey: .bold)
        try c.encodeIfPresent(italic, forKey: .italic)
        try c.encodeIfPresent(underline, forKey: .underline)
        try c.encodeIfPresent(strike, forKey: .strike)
        try c.encodeIfPresent(rgba, forKey: .rgba)
        try c.encodeIfPresent(size, forKey: .size)
        try c.encodeIfPresent(font, forKey: .font)
        try c.encodeIfPresent(highlight, forKey: .highlight)
        try c.encodeIfPresent(link, forKey: .link)
        try encoder.encodeUnknownFields(extra)
    }
}

public enum ListStyle: OpenStringEnum {
    case bullet, number, check
    case other(String)

    public init(rawValue: String) {
        switch rawValue {
        case "bullet": self = .bullet
        case "number": self = .number
        case "check": self = .check
        default: self = .other(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .bullet: "bullet"
        case .number: "number"
        case .check: "check"
        case .other(let s): s
        }
    }
}

/// Paragraph attributes over whole paragraphs (UTF-16 code units).
public struct ParagraphRun: Codable, Sendable, Hashable {
    public var start: Int
    public var length: Int
    public var align: TextAlign?
    public var list: ListStyle?
    public var checked: Bool?
    public var indent: Int?
    public var lineSpacing: LineSpacing?
    /// Version 2: the paragraph style picked (`heading1`, `body`...). Informational.
    public var preset: String?
    public var extra: JSONObject

    public init(start: Int, length: Int, align: TextAlign? = nil, list: ListStyle? = nil,
                checked: Bool? = nil, indent: Int? = nil, lineSpacing: LineSpacing? = nil,
                preset: String? = nil, extra: JSONObject = [:]) {
        self.start = start
        self.length = length
        self.align = align
        self.list = list
        self.checked = checked
        self.indent = indent
        self.lineSpacing = lineSpacing
        self.preset = preset
        self.extra = extra
    }

    enum CodingKeys: String, KnownKeys { case start, length, align, list, checked, indent, lineSpacing, preset }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        start = try c.decode(Int.self, forKey: .start)
        length = try c.decode(Int.self, forKey: .length)
        align = try c.decodeIfPresent(TextAlign.self, forKey: .align)
        list = try c.decodeIfPresent(ListStyle.self, forKey: .list)
        checked = try c.decodeIfPresent(Bool.self, forKey: .checked)
        indent = try c.decodeIfPresent(Int.self, forKey: .indent)
        lineSpacing = try c.decodeIfPresent(LineSpacing.self, forKey: .lineSpacing)
        preset = try c.decodeIfPresent(String.self, forKey: .preset)
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(start, forKey: .start)
        try c.encode(length, forKey: .length)
        try c.encodeIfPresent(align, forKey: .align)
        try c.encodeIfPresent(list, forKey: .list)
        try c.encodeIfPresent(checked, forKey: .checked)
        try c.encodeIfPresent(indent, forKey: .indent)
        try c.encodeIfPresent(lineSpacing, forKey: .lineSpacing)
        try c.encodeIfPresent(preset, forKey: .preset)
        try encoder.encodeUnknownFields(extra)
    }
}

/// How a shape's outline (or a pen's line, `ToolState.penDashes`) is drawn. `dashDotted` is a pen style only;
/// shapes draw it as dashed and never offer it.
public enum ShapeDash: OpenStringEnum {
    case solid, dashed, dotted, dashDotted
    case other(String)

    public init(rawValue: String) {
        switch rawValue {
        case "solid": self = .solid
        case "dashed": self = .dashed
        case "dotted": self = .dotted
        case "dashDotted": self = .dashDotted
        default: self = .other(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .solid: "solid"
        case .dashed: "dashed"
        case .dotted: "dotted"
        case .dashDotted: "dashDotted"
        case .other(let s): s
        }
    }
}

/// An arrow head at an end of a line: two open barbs or a filled triangle.
public enum ArrowHead: OpenStringEnum {
    case open, filled
    case other(String)

    public init(rawValue: String) {
        switch rawValue {
        case "open": self = .open
        case "filled": self = .filled
        default: self = .other(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .open: "open"
        case .filled: "filled"
        case .other(let s): s
        }
    }
}

public struct ShapeStroke: Codable, Sendable, Hashable {
    public var rgba: RGBA
    /// Page points.
    public var width: Double
    public var dash: ShapeDash
    /// Version 2: Stroke Settings > Corners > Rounded. Nil means rounded (round joins and caps);
    /// false draws sharp (mitred) corners and square line ends.
    public var rounded: Bool?
    /// Version 3: exact dash and gap lengths in page points (`[dash, gap, ...]`, an even count), used
    /// instead of `dash`'s fixed ratios when present. `dash` still says `dashed` or `dotted` for older
    /// readers. They do not scale with a resize, like the width.
    public var dashLengths: [Double]?
    public var extra: JSONObject

    public init(rgba: RGBA, width: Double, dash: ShapeDash = .solid, rounded: Bool? = nil, dashLengths: [Double]? = nil,
                extra: JSONObject = [:]) {
        self.rgba = rgba
        self.width = width
        self.dash = dash
        self.rounded = rounded
        self.dashLengths = dashLengths
        self.extra = extra
    }

    /// `dashLengths` when they draw (an even count, all finite and not negative, some above 0).
    public var validDashLengths: [Double]? {
        guard let d = dashLengths, !d.isEmpty, d.count % 2 == 0, d.count <= 16,
              d.allSatisfy({ $0.isFinite && $0 >= 0 }), d.contains(where: { $0 > 0 }) else { return nil }
        return d
    }

    /// Round corners unless turned off.
    public var isRounded: Bool { rounded ?? true }

    enum CodingKeys: String, KnownKeys { case rgba, width, dash, rounded, dashLengths }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rgba = try c.decode(RGBA.self, forKey: .rgba)
        width = try c.decodeIfPresent(Double.self, forKey: .width) ?? 1
        dash = try c.decodeIfPresent(ShapeDash.self, forKey: .dash) ?? .solid
        rounded = try c.decodeIfPresent(Bool.self, forKey: .rounded)
        dashLengths = try c.decodeIfPresent([Double].self, forKey: .dashLengths)
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(rgba, forKey: .rgba)
        try c.encode(width, forKey: .width)
        try c.encode(dash, forKey: .dash)
        try c.encodeIfPresent(rounded, forKey: .rounded)
        try c.encodeIfPresent(dashLengths, forKey: .dashLengths)
        try encoder.encodeUnknownFields(extra)
    }
}

/// A vector shape (format version 1). Geometry is the frame plus, for lines and polygons, points
/// normalised to the frame, so a resize only changes the frame.
public struct ShapeObject: Codable, Sendable, Hashable {
    public enum Kind: OpenStringEnum {
        case rectangle, roundedRectangle, ellipse, triangle, diamond, line, polygon
        /// Version 3: `contours` of line and cubic segments (smooth shapes).
        case path
        case other(String)

        public init(rawValue: String) {
            switch rawValue {
            case "rectangle": self = .rectangle
            case "roundedRectangle": self = .roundedRectangle
            case "ellipse": self = .ellipse
            case "triangle": self = .triangle
            case "diamond": self = .diamond
            case "line": self = .line
            case "polygon": self = .polygon
            case "path": self = .path
            default: self = .other(rawValue)
            }
        }

        public var rawValue: String {
            switch self {
            case .rectangle: "rectangle"
            case .roundedRectangle: "roundedRectangle"
            case .ellipse: "ellipse"
            case .triangle: "triangle"
            case .diamond: "diamond"
            case .line: "line"
            case .polygon: "polygon"
            case .path: "path"
            case .other(let s): s
            }
        }
    }

    public static let defaultCornerRadius = 12.0

    public var header: ObjectHeader
    public var shape: Kind
    /// `[[x, y], ...]` in 0...1 of the frame. Lines and polygons only.
    public var points: [[Double]]?
    /// Polygons only; nil means closed.
    public var closed: Bool?
    /// Rounded rectangles only, page points; nil means `defaultCornerRadius`.
    public var cornerRadius: Double?
    public var stroke: ShapeStroke?
    public var fill: RGBA?
    /// Version 2: text inside the shape.
    public var label: ShapeLabel?
    /// Version 2, lines only: how a connector runs between its ends.
    public var route: ConnectorRoute?
    /// Version 2, lines only: the objects the ends are attached to.
    public var start: ShapeAttachment?
    public var end: ShapeAttachment?
    /// Version 2, lines only: an arrow head at the end (connectors default to true).
    public var arrowEnd: Bool?
    /// Version 2, lines only: Stroke Settings > Arrowheads. `endHead` wins over `arrowEnd`.
    public var startHead: ArrowHead?
    public var endHead: ArrowHead?
    /// Version 3, `path` only: the outline, normalised to the frame.
    public var contours: [ShapeContour]?
    /// Version 3: a drop shadow under the shape.
    public var shadow: ShapeShadow?
    public var extra: JSONObject

    public init(header: ObjectHeader, shape: Kind, points: [[Double]]? = nil, closed: Bool? = nil,
                cornerRadius: Double? = nil, stroke: ShapeStroke?, fill: RGBA?, label: ShapeLabel? = nil,
                route: ConnectorRoute? = nil, start: ShapeAttachment? = nil, end: ShapeAttachment? = nil,
                arrowEnd: Bool? = nil, startHead: ArrowHead? = nil, endHead: ArrowHead? = nil,
                contours: [ShapeContour]? = nil, shadow: ShapeShadow? = nil, extra: JSONObject = [:]) {
        self.header = header
        self.shape = shape
        self.points = points
        self.closed = closed
        self.cornerRadius = cornerRadius
        self.stroke = stroke
        self.fill = fill
        self.label = label
        self.route = route
        self.start = start
        self.end = end
        self.arrowEnd = arrowEnd
        self.startHead = startHead
        self.endHead = endHead
        self.contours = contours
        self.shadow = shadow
        self.extra = extra
    }

    /// The head drawn at the line's start, if any.
    public var startArrow: ArrowHead? { shape == .line ? startHead : nil }
    /// The head drawn at the line's end: `endHead`, else a filled head when `arrowEnd` (connectors
    /// unless it is false).
    public var endArrow: ArrowHead? {
        guard shape == .line else { return nil }
        if let endHead { return endHead }
        return (arrowEnd ?? isConnector) ? .filled : nil
    }

    /// A line drawn with a connector route or attached at an end.
    public var isConnector: Bool { shape == .line && (route != nil || start != nil || end != nil) }

    /// A line that draws an arrow head (connectors draw one unless `arrowEnd` is false).
    public var isArrow: Bool { startArrow != nil || endArrow != nil }

    enum CodingKeys: String, KnownKeys {
        case shape, points, closed, cornerRadius, stroke, fill, label, route, start, end, arrowEnd, startHead, endHead
        case contours, shadow
    }

    public init(from decoder: any Decoder) throws {
        header = try ObjectHeader(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        shape = try c.decodeIfPresent(Kind.self, forKey: .shape) ?? .rectangle
        points = try c.decodeIfPresent([[Double]].self, forKey: .points)
        closed = try c.decodeIfPresent(Bool.self, forKey: .closed)
        cornerRadius = try c.decodeIfPresent(Double.self, forKey: .cornerRadius)
        stroke = try c.decodeIfPresent(ShapeStroke.self, forKey: .stroke)
        fill = try c.decodeIfPresent(RGBA.self, forKey: .fill)
        label = try c.decodeIfPresent(ShapeLabel.self, forKey: .label)
        route = try c.decodeIfPresent(ConnectorRoute.self, forKey: .route)
        start = try c.decodeIfPresent(ShapeAttachment.self, forKey: .start)
        end = try c.decodeIfPresent(ShapeAttachment.self, forKey: .end)
        arrowEnd = try c.decodeIfPresent(Bool.self, forKey: .arrowEnd)
        startHead = try c.decodeIfPresent(ArrowHead.self, forKey: .startHead)
        endHead = try c.decodeIfPresent(ArrowHead.self, forKey: .endHead)
        contours = try c.decodeIfPresent([ShapeContour].self, forKey: .contours)
        shadow = try c.decodeIfPresent(ShapeShadow.self, forKey: .shadow)
        extra = try decoder.unknownFields(known: CodingKeys.names.union(ObjectHeader.CodingKeys.names))
    }

    public func encode(to encoder: any Encoder) throws {
        try header.encode(to: encoder, type: "shape")
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(shape, forKey: .shape)
        try c.encodeIfPresent(points, forKey: .points)
        try c.encodeIfPresent(closed, forKey: .closed)
        try c.encodeIfPresent(cornerRadius, forKey: .cornerRadius)
        try c.encodeIfPresent(stroke, forKey: .stroke)
        try c.encodeIfPresent(fill, forKey: .fill)
        try c.encodeIfPresent(label, forKey: .label)
        try c.encodeIfPresent(route, forKey: .route)
        try c.encodeIfPresent(start, forKey: .start)
        try c.encodeIfPresent(end, forKey: .end)
        try c.encodeIfPresent(arrowEnd, forKey: .arrowEnd)
        try c.encodeIfPresent(startHead, forKey: .startHead)
        try c.encodeIfPresent(endHead, forKey: .endHead)
        try c.encodeIfPresent(contours, forKey: .contours)
        try c.encodeIfPresent(shadow, forKey: .shadow)
        try encoder.encodeUnknownFields(extra)
    }
}

/// Version 3: one outline of a `path` shape. `segments` are normalised to the shape's frame: the first
/// is `[x, y]`, where the outline starts; each next one ends at its last two numbers and is `[x, y]` a
/// straight line, `[cx, cy, x, y]` a quadratic or `[c1x, c1y, c2x, c2y, x, y]` a cubic. A closed outline
/// returns to its start with a straight line (none when the last segment already ends there).
public struct ShapeContour: Codable, Sendable, Hashable {
    public var closed: Bool
    public var segments: [[Double]]
    public var extra: JSONObject

    public init(closed: Bool, segments: [[Double]], extra: JSONObject = [:]) {
        self.closed = closed
        self.segments = segments
        self.extra = extra
    }

    enum CodingKeys: String, KnownKeys { case closed, segments }

    struct Invalid: Error {}

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        closed = try c.decodeIfPresent(Bool.self, forKey: .closed) ?? false
        segments = try c.decode([[Double]].self, forKey: .segments)
        guard let first = segments.first, first.count == 2,
              segments.dropFirst().allSatisfy({ [2, 4, 6].contains($0.count) }),
              segments.allSatisfy({ $0.allSatisfy(\.isFinite) }) else { throw Invalid() }
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(closed, forKey: .closed)
        try c.encode(segments, forKey: .segments)
        try encoder.encodeUnknownFields(extra)
    }
}

/// Version 3: a shape's drop shadow. `blur` and `offset` are page points (offset x right, y down); they
/// do not scale with a resize.
public struct ShapeShadow: Codable, Sendable, Hashable {
    public var rgba: RGBA
    public var blur: Double
    public var offset: [Double]
    public var extra: JSONObject

    public init(rgba: RGBA, blur: Double, offset: [Double], extra: JSONObject = [:]) {
        self.rgba = rgba
        self.blur = blur
        self.offset = offset
        self.extra = extra
    }

    /// Blur and offset are drawn at most this far (page points); larger values are kept in the file.
    public static let maxExtent = 50.0

    /// Blur and offset as drawn: finite and within `maxExtent`.
    public var drawnBlur: Double { blur.isFinite ? min(max(blur, 0), Self.maxExtent) : 0 }
    public var dx: Double { offset.count > 0 && offset[0].isFinite ? min(max(offset[0], -Self.maxExtent), Self.maxExtent) : 0 }
    public var dy: Double { offset.count > 1 && offset[1].isFinite ? min(max(offset[1], -Self.maxExtent), Self.maxExtent) : 0 }

    enum CodingKeys: String, KnownKeys { case rgba, blur, offset }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rgba = try c.decode(RGBA.self, forKey: .rgba)
        blur = max(0, try c.decodeIfPresent(Double.self, forKey: .blur) ?? 0)
        offset = try c.decodeIfPresent([Double].self, forKey: .offset) ?? [0, 0]
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(rgba, forKey: .rgba)
        try c.encode(blur, forKey: .blur)
        try c.encode(offset, forKey: .offset)
        try encoder.encodeUnknownFields(extra)
    }
}

/// Version 2: text inside a shape, with a text item's meaning.
public struct ShapeLabel: Codable, Sendable, Hashable {
    public var text: String
    public var style: TextStyle
    public var runs: [TextRun]
    public var paragraphs: [ParagraphRun]
    public var extra: JSONObject

    public init(text: String, style: TextStyle, runs: [TextRun] = [], paragraphs: [ParagraphRun] = [],
                extra: JSONObject = [:]) {
        self.text = text
        self.style = style
        self.runs = runs
        self.paragraphs = paragraphs
        self.extra = extra
    }

    enum CodingKeys: String, KnownKeys { case text, style, runs, paragraphs }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        style = try c.decodeIfPresent(TextStyle.self, forKey: .style) ?? TextStyle()
        runs = try c.decodeIfPresent([TextRun].self, forKey: .runs) ?? []
        paragraphs = try c.decodeIfPresent([ParagraphRun].self, forKey: .paragraphs) ?? []
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(text, forKey: .text)
        try c.encode(style, forKey: .style)
        try c.encode(runs, forKey: .runs)
        try c.encode(paragraphs, forKey: .paragraphs)
        try encoder.encodeUnknownFields(extra)
    }
}

/// Version 2: how a connector line runs.
public enum ConnectorRoute: OpenStringEnum {
    case straight, elbow, curved
    case other(String)

    public init(rawValue: String) {
        switch rawValue {
        case "straight": self = .straight
        case "elbow": self = .elbow
        case "curved": self = .curved
        default: self = .other(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .straight: "straight"
        case .elbow: "elbow"
        case .curved: "curved"
        case .other(let s): s
        }
    }
}

/// Version 2: a connector end attached to an object, at a point normalised to its unrotated frame.
public struct ShapeAttachment: Codable, Sendable, Hashable {
    public var objectId: String
    public var at: [Double]
    public var extra: JSONObject

    public init(objectId: String, at: [Double], extra: JSONObject = [:]) {
        self.objectId = objectId
        self.at = at
        self.extra = extra
    }

    enum CodingKeys: String, KnownKeys { case objectId, at }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        objectId = try c.decode(String.self, forKey: .objectId)
        at = try c.decodeIfPresent([Double].self, forKey: .at) ?? [0.5, 0.5]
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(objectId, forKey: .objectId)
        try c.encode(at, forKey: .at)
        try encoder.encodeUnknownFields(extra)
    }
}

// MARK: Export without comments

extension PageObjects {
    /// The page with every object's comment removed (`meta.comment` and `meta.commentResolved`), for
    /// the Nib-format export with Include Comments off. Items of unknown
    /// types lose the same two fields. Nil when the page has no comment, so callers leave it untouched.
    public func removingComments() -> PageObjects? {
        var copy = self
        var changed = false
        for l in copy.layers.indices {
            for i in copy.layers[l].items.indices {
                if let item = copy.layers[l].items[i].removingComment() {
                    copy.layers[l].items[i] = item
                    changed = true
                }
            }
        }
        return changed ? copy : nil
    }
}

extension PageItem {
    /// This item without its comment, or nil when it has none.
    func removingComment() -> PageItem? {
        func strip(_ header: inout ObjectHeader) -> Bool {
            guard let meta = header.meta, meta["comment"] != nil || meta["commentResolved"] != nil else { return false }
            var m = meta
            m["comment"] = nil
            m["commentResolved"] = nil
            header.meta = m.isEmpty ? nil : m
            return true
        }
        switch self {
        case .ink:
            return nil
        case .text(var t):
            return strip(&t.header) ? .text(t) : nil
        case .image(var i):
            return strip(&i.header) ? .image(i) : nil
        case .shape(var s):
            return strip(&s.header) ? .shape(s) : nil
        case .tape(var t):
            return strip(&t.header) ? .tape(t) : nil
        case .link(var l):
            return strip(&l.header) ? .link(l) : nil
        case .unknown(var u):
            guard case .object(var meta)? = u.raw["meta"],
                  meta["comment"] != nil || meta["commentResolved"] != nil else { return nil }
            meta["comment"] = nil
            meta["commentResolved"] = nil
            u.raw["meta"] = meta.isEmpty ? nil : .object(meta)
            return .unknown(u)
        }
    }
}
