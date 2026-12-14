import Foundation

/// `text/document.json` (format `nib.text`, FORMAT.md section 11): a pageless document as blocks.
public struct TextDocument: Codable, Sendable, Hashable {
    public static let formatName = "nib.text"
    /// The format this build reads and writes (FORMAT.md section 11 "Versions"). 1 since 1.1.0: it reads 0 and 1.
    public static let currentVersion = 1
    /// The `minReaderFormatVersion` this build writes. 1.0.0 (build 5) reads version 0 only, so it opens a document
    /// 1.1.0 saved read-only: its saves would drop run `font` and `size`, and its Return and style changes erase comment
    /// and suggestion marks.
    public static let writtenMinReader = 1
    public static let path = "\(DocumentKind.textFolder)/document.json"
    public static let previousPath = "\(DocumentKind.textFolder)/document.prev.json"

    public var format: String
    public var formatVersion: Int
    public var minReaderFormatVersion: Int
    public var blocks: [TextBlock]
    /// Page setup (`page`): paper, orientation, margins. Empty when absent: the defaults (A4 portrait, 1 inch margins).
    public var page: TextPageFormat
    /// Write lineage (`writes`, FORMAT.md section 11 "Merging"): ids of the saves this version includes, newest first.
    /// Each save adds one; a merge keeps both sides'. Empty in files written before it existed.
    public var writes: [String] = []
    public static let writesLimit = 256
    /// Comment threads by id (`comments`, TextReview.swift); their anchors are the blocks' run field `comments`.
    public var comments: [String: TextComment]
    /// Suggested edits by id (`suggestions`, TextSuggestions.swift); their marks are the run fields `suggestInsert` and
    /// `suggestDelete`.
    public var suggestions: [String: TextSuggestion]
    /// Markdown typing in this document (`markdownTyping`): true is a Hybrid document (Markdown typed formats as it is
    /// typed), false a plain Word-style document. Absent (nil): the app-wide Settings switch decides, as before this
    /// key existed. Older builds keep it as an unknown field; it merges per key like every document field.
    public var markdownTyping: Bool?
    /// The font family new text takes in this document (`defaultFont`), set once when the document is made from the
    /// Settings choice. Text typed into an empty paragraph gets it as its run `font`, so pages and export draw it as any
    /// run font. 1.0.0 drops run fonts when it saves, which is one reason it opens what 1.1.0 wrote read-only
    /// (`writtenMinReader`). Absent (nil): the system font, as before this key existed. Changing the setting later
    /// never touches a document that exists.
    public var defaultFont: String?
    public var extra: JSONObject

    public init(blocks: [TextBlock], page: TextPageFormat = TextPageFormat(), comments: [String: TextComment] = [:],
                suggestions: [String: TextSuggestion] = [:], extra: JSONObject = [:]) {
        format = Self.formatName
        // 0 until a write stamps it (`stampedForWrite`), so a document made in memory (a merge's empty fallback) never
        // claims this build's version without its reader version.
        formatVersion = 0
        minReaderFormatVersion = 0
        self.blocks = blocks
        self.page = page
        self.comments = comments
        self.suggestions = suggestions
        self.extra = extra
    }

    /// The document as this build writes it: `formatVersion` and `minReaderFormatVersion` raised to this build's
    /// (never lowered). Only a write of new or changed content takes it (`TextDocumentPackage.create`, a save that
    /// changes the document, the merge such a save writes). Opening, reading, indexing, a merge that changes nothing and
    /// a merge of iCloud conflict versions keep the file's own versions, so a document 1.0.0 wrote and 1.1.0 only
    /// looked at stays editable on 1.0.0.
    public var stampedForWrite: TextDocument {
        var d = self
        d.formatVersion = max(d.formatVersion, Self.currentVersion)
        d.minReaderFormatVersion = max(d.minReaderFormatVersion, Self.writtenMinReader)
        return d
    }

    /// A new document: an empty title and one empty paragraph (the title shows an `Untitled` placeholder).
    public static func empty(defaultFont: String? = nil) -> TextDocument {
        var doc = TextDocument(blocks: [TextBlock(type: .title), TextBlock(type: .paragraph)])
        doc.defaultFont = defaultFont
        return doc
    }

    /// The default font if it is one of `families` (the format bar's), else nil (the system font): a family this build
    /// does not offer is kept in the file but not used, as a run's font is.
    public func defaultFamily(in families: [String]) -> String? {
        defaultFont.flatMap { families.contains($0) ? $0 : nil }
    }

    public func access(readerVersion: Int = TextDocument.currentVersion) -> FormatAccess {
        FormatGate.access(format: format, expected: Self.formatName, minReader: minReaderFormatVersion,
                          supported: readerVersion)
    }

    /// The title block's text, trimmed (the manifest title follows it).
    public var title: String {
        guard let first = blocks.first, first.type == .title else { return "" }
        return first.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Plain text for search, export and older readers: blocks joined with newlines, cells with tabs.
    public var plainText: String {
        blocks.map(\.plainText).joined(separator: "\n")
    }

    /// The headings for a table of contents: (block id, level 1...3, text).
    public var headings: [(id: String, level: Int, text: String)] {
        blocks.compactMap { b in
            guard let level = b.type.headingLevel, !b.text.isEmpty else { return nil }
            return (b.id, level, b.text)
        }
    }

    enum CodingKeys: String, KnownKeys { case format, formatVersion, minReaderFormatVersion, blocks, page, comments, suggestions, writes, markdownTyping, defaultFont }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decode(String.self, forKey: .format)
        formatVersion = try c.decodeIfPresent(Int.self, forKey: .formatVersion) ?? 0
        minReaderFormatVersion = try c.decodeIfPresent(Int.self, forKey: .minReaderFormatVersion) ?? 0
        blocks = try c.decodeIfPresent([TextBlock].self, forKey: .blocks) ?? []
        // A page object of the wrong type reads as absent (the defaults), like the paragraph fields.
        page = ((try? c.decodeIfPresent(TextPageFormat.self, forKey: .page)) ?? nil) ?? TextPageFormat()
        writes = ((try? c.decodeIfPresent([String].self, forKey: .writes)) ?? nil) ?? []
        // A record that is not an object reads as absent; a `comments` value that is not an object reads as none.
        comments = (((try? c.decodeIfPresent([String: LenientObject<TextComment>].self, forKey: .comments)) ?? nil) ?? [:])
            .compactMapValues(\.value)
        suggestions = (((try? c.decodeIfPresent([String: LenientObject<TextSuggestion>].self, forKey: .suggestions)) ?? nil) ?? [:])
            .compactMapValues(\.value)
        // A value that is not a boolean reads as absent (the Settings switch decides).
        markdownTyping = (try? c.decodeIfPresent(Bool.self, forKey: .markdownTyping)) ?? nil
        // A value that is not a string reads as absent (the system font).
        defaultFont = (try? c.decodeIfPresent(String.self, forKey: .defaultFont)) ?? nil
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(format, forKey: .format)
        try c.encode(formatVersion, forKey: .formatVersion)
        try c.encode(minReaderFormatVersion, forKey: .minReaderFormatVersion)
        try c.encode(blocks, forKey: .blocks)
        if !page.isEmpty { try c.encode(page, forKey: .page) }
        if !writes.isEmpty { try c.encode(writes, forKey: .writes) }
        if !comments.isEmpty { try c.encode(comments, forKey: .comments) }
        if !suggestions.isEmpty { try c.encode(suggestions, forKey: .suggestions) }
        try c.encodeIfPresent(markdownTyping, forKey: .markdownTyping)
        try c.encodeIfPresent(defaultFont, forKey: .defaultFont)
        try encoder.encodeUnknownFields(extra)
    }
}

public enum TextBlockType: OpenStringEnum {
    case title, subtitle, paragraph, heading1, heading2, heading3, quote
    case bullet, number, check, toggle
    case code, equation, divider, table, image, toc, columns
    /// A manual page break: the block after it starts a new page (page view, PDF). Pageless it shows as a marked line.
    case pageBreak
    case other(String)

    public init(rawValue: String) {
        switch rawValue {
        case "title": self = .title
        case "subtitle": self = .subtitle
        case "paragraph": self = .paragraph
        case "heading1": self = .heading1
        case "heading2": self = .heading2
        case "heading3": self = .heading3
        case "quote": self = .quote
        case "bullet": self = .bullet
        case "number": self = .number
        case "check": self = .check
        case "toggle": self = .toggle
        case "code": self = .code
        case "equation": self = .equation
        case "divider": self = .divider
        case "table": self = .table
        case "image": self = .image
        case "toc": self = .toc
        case "columns": self = .columns
        case "pageBreak": self = .pageBreak
        default: self = .other(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .title: "title"
        case .subtitle: "subtitle"
        case .paragraph: "paragraph"
        case .heading1: "heading1"
        case .heading2: "heading2"
        case .heading3: "heading3"
        case .quote: "quote"
        case .bullet: "bullet"
        case .number: "number"
        case .check: "check"
        case .toggle: "toggle"
        case .code: "code"
        case .equation: "equation"
        case .divider: "divider"
        case .table: "table"
        case .image: "image"
        case .toc: "toc"
        case .columns: "columns"
        case .pageBreak: "pageBreak"
        case .other(let s): s
        }
    }

    public var headingLevel: Int? {
        switch self {
        case .heading1: 1
        case .heading2: 2
        case .heading3: 3
        default: nil
        }
    }

    /// List items: they nest with `indent` and continue on Return.
    public var isListItem: Bool { [.bullet, .number, .check, .toggle].contains(self) }

    /// Blocks whose content is not editable text (shown as an attachment).
    public var isAtomic: Bool { [.divider, .table, .image, .toc, .columns, .pageBreak].contains(self) }
}

public struct TextBlock: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var type: TextBlockType
    public var text: String
    /// Inline formatting, UTF-16 offsets into `text` (the runs of FORMAT.md section 4).
    public var runs: [TextRun]
    public var indent: Int
    public var checked: Bool?
    public var collapsed: Bool?
    public var rows: [[String]]?
    public var asset: String?
    public var pixelSize: Size?
    public var alt: String?
    public var language: String?
    public var columns: [[TextBlock]]?
    /// `table` only: each cell's character runs and alignment, row-major like `rows` (`cellFormats`). Nil when no cell
    /// has any; a cell past the end, or an empty object, is a plain cell.
    public var cellFormats: [[TextCellFormat]]?
    /// `table` only: the columns' widths relative to each other (`columnWidths`), one positive number per column; the
    /// table's width is shared in proportion. Nil: equal columns.
    public var columnWidths: [Double]?
    /// `table` only: whether the first row repeats at the top of each page a split table continues on
    /// (`repeatHeader`). Nil: yes.
    public var repeatHeader: Bool?
    /// Paragraph formatting (alignment, line spacing, space around, first-line and hanging indent). Each field is
    /// absent unless the user set it; absent fields take the block type's look.
    public var paragraphFormat: TextParagraphFormat
    /// Merge lineage (`sync`, FORMAT.md section 11 "Merging"): written by the package on save, read by `TextMerge`.
    public var sync: TextBlockSync?
    /// Set on a block a merge kept beside the block of the same id because both devices edited it (`conflict`).
    public var conflict: TextConflictMark?
    public var extra: JSONObject

    public init(id: String = UUID().uuidString, type: TextBlockType, text: String = "", runs: [TextRun] = [],
                indent: Int = 0, checked: Bool? = nil, collapsed: Bool? = nil, rows: [[String]]? = nil,
                asset: String? = nil, pixelSize: Size? = nil, alt: String? = nil, language: String? = nil,
                columns: [[TextBlock]]? = nil, cellFormats: [[TextCellFormat]]? = nil,
                paragraphFormat: TextParagraphFormat = TextParagraphFormat(),
                sync: TextBlockSync? = nil, conflict: TextConflictMark? = nil, extra: JSONObject = [:]) {
        self.id = id
        self.type = type
        self.text = text
        self.runs = runs
        self.indent = indent
        self.checked = checked
        self.collapsed = collapsed
        self.rows = rows
        self.asset = asset
        self.pixelSize = pixelSize
        self.alt = alt
        self.language = language
        self.columns = columns
        self.cellFormats = TextCellFormat.normalized(cellFormats)
        self.paragraphFormat = paragraphFormat
        self.sync = sync
        self.conflict = conflict
        self.extra = extra
    }

    /// A table cell's formatting; plain when it has none.
    public func cellFormat(row: Int, column: Int) -> TextCellFormat {
        guard let f = cellFormats, row >= 0, column >= 0, row < f.count, column < f[row].count else { return TextCellFormat() }
        return f[row][column]
    }

    /// Sets one cell's formatting, growing the grid as needed; `cellFormats` goes back to nil when no cell has any.
    public mutating func setCellFormat(_ format: TextCellFormat, row: Int, column: Int) {
        guard row >= 0, column >= 0 else { return }
        var f = cellFormats ?? []
        if f.count <= row { f += Array(repeating: [], count: row + 1 - f.count) }
        if f[row].count <= column { f[row] += Array(repeating: TextCellFormat(), count: column + 1 - f[row].count) }
        f[row][column] = format
        cellFormats = TextCellFormat.normalized(f)
    }

    /// The block's text for search and export (table cells joined with tabs, rows with newlines).
    public var plainText: String {
        switch type {
        case .table: (rows ?? []).map { $0.joined(separator: "\t") }.joined(separator: "\n")
        case .columns: (columns ?? []).flatMap { $0 }.map(\.plainText).joined(separator: "\n")
        case .image: alt ?? ""
        default: text
        }
    }

    enum CodingKeys: String, KnownKeys {
        case id, type, text, runs, indent, checked, collapsed, rows, asset, pixelSize, alt, language, columns, cellFormats
        case columnWidths, repeatHeader
        case align, lineSpacing, spaceBefore, spaceAfter, firstLineIndent, hangingIndent
        case sync, conflict
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        type = try c.decodeIfPresent(TextBlockType.self, forKey: .type) ?? .paragraph
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        runs = (try? c.decodeIfPresent([TextRun].self, forKey: .runs)) ?? []
        indent = max(0, (try? c.decodeIfPresent(Int.self, forKey: .indent)) ?? 0)
        checked = try? c.decodeIfPresent(Bool.self, forKey: .checked)
        collapsed = try? c.decodeIfPresent(Bool.self, forKey: .collapsed)
        rows = try? c.decodeIfPresent([[String]].self, forKey: .rows)
        // A picture path that leads out of the package (`..`, absolute) reads as no picture.
        asset = (try? c.decodeIfPresent(String.self, forKey: .asset)).flatMap { $0 }.flatMap { ContainedPath.isRelative($0) ? $0 : nil }
        pixelSize = try? c.decodeIfPresent(Size.self, forKey: .pixelSize)
        alt = try? c.decodeIfPresent(String.self, forKey: .alt)
        language = try? c.decodeIfPresent(String.self, forKey: .language)
        columns = try? c.decodeIfPresent([[TextBlock]].self, forKey: .columns)
        // A cell that is not a format object reads as plain, a row that is not an array as a row of plain cells; a
        // value that is not an array at all as absent.
        cellFormats = TextCellFormat.normalized((try? c.decodeIfPresent([LenientCellRow].self, forKey: .cellFormats))?.map(\.cells))
        // Widths that are not all positive finite numbers read as absent (equal columns).
        columnWidths = (try? c.decodeIfPresent([Double].self, forKey: .columnWidths)).flatMap {
            $0.isEmpty || $0.contains { !$0.isFinite || $0 <= 0 } ? nil : $0
        }
        repeatHeader = try? c.decodeIfPresent(Bool.self, forKey: .repeatHeader)
        // Like the other block fields: a value of the wrong type or out of range reads as absent (the type's look).
        func number(_ key: CodingKeys, _ range: ClosedRange<Double>) -> Double? {
            guard let v = try? c.decodeIfPresent(Double.self, forKey: key), v.isFinite, range.contains(v) else { return nil }
            return v
        }
        paragraphFormat = TextParagraphFormat(align: try? c.decodeIfPresent(TextAlign.self, forKey: .align),
                                     lineSpacing: number(.lineSpacing, TextParagraphFormat.lineSpacingRange),
                                     spaceBefore: number(.spaceBefore, TextParagraphFormat.spaceRange),
                                     spaceAfter: number(.spaceAfter, TextParagraphFormat.spaceRange),
                                     firstLineIndent: number(.firstLineIndent, TextParagraphFormat.indentRange),
                                     hangingIndent: number(.hangingIndent, TextParagraphFormat.indentRange))
        // A stamp or mark of the wrong shape reads as absent (the block then has no lineage).
        sync = (try? c.decodeIfPresent(TextBlockSync.self, forKey: .sync)) ?? nil
        conflict = (try? c.decodeIfPresent(TextConflictMark.self, forKey: .conflict)) ?? nil
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(type, forKey: .type)
        if !text.isEmpty || !type.isAtomic { try c.encode(text, forKey: .text) }
        if !runs.isEmpty { try c.encode(runs, forKey: .runs) }
        if indent != 0 { try c.encode(indent, forKey: .indent) }
        try c.encodeIfPresent(checked, forKey: .checked)
        try c.encodeIfPresent(collapsed, forKey: .collapsed)
        try c.encodeIfPresent(rows, forKey: .rows)
        try c.encodeIfPresent(asset, forKey: .asset)
        try c.encodeIfPresent(pixelSize, forKey: .pixelSize)
        try c.encodeIfPresent(alt, forKey: .alt)
        try c.encodeIfPresent(language, forKey: .language)
        try c.encodeIfPresent(columns, forKey: .columns)
        try c.encodeIfPresent(cellFormats, forKey: .cellFormats)
        try c.encodeIfPresent(columnWidths, forKey: .columnWidths)
        try c.encodeIfPresent(repeatHeader, forKey: .repeatHeader)
        try c.encodeIfPresent(paragraphFormat.align, forKey: .align)
        try c.encodeIfPresent(paragraphFormat.lineSpacing, forKey: .lineSpacing)
        try c.encodeIfPresent(paragraphFormat.spaceBefore, forKey: .spaceBefore)
        try c.encodeIfPresent(paragraphFormat.spaceAfter, forKey: .spaceAfter)
        try c.encodeIfPresent(paragraphFormat.firstLineIndent, forKey: .firstLineIndent)
        try c.encodeIfPresent(paragraphFormat.hangingIndent, forKey: .hangingIndent)
        try c.encodeIfPresent(sync, forKey: .sync)
        try c.encodeIfPresent(conflict, forKey: .conflict)
        try encoder.encodeUnknownFields(extra)
    }
}

/// A block's paragraph formatting (FORMAT.md section 11). Every field is optional: nil means the block type's own value
/// (`TextLayoutStyle.paragraphMetrics`), so a document written before these fields existed reads and draws as before.
public struct TextParagraphFormat: Sendable, Hashable {
    /// `left`, `center`, `right`, `justified`. Nil: the type's (left; centred for `equation`).
    public var align: TextAlign?
    /// Line height multiple (1, 1.15, 1.5, 2 or any value in `lineSpacingRange`). Nil: the type's (1.15 for body text,
    /// 1 for the title, headings and code).
    public var lineSpacing: Double?
    /// Points above and below the paragraph. Nil: the type's.
    public var spaceBefore: Double?
    public var spaceAfter: Double?
    /// Points the first line starts further in than the block's indent.
    public var firstLineIndent: Double?
    /// Points the lines after the first start further in than the block's indent (a hanging indent).
    public var hangingIndent: Double?

    public static let lineSpacingRange: ClosedRange<Double> = 0.5...5
    public static let spaceRange: ClosedRange<Double> = 0...400
    public static let indentRange: ClosedRange<Double> = 0...400

    public init(align: TextAlign? = nil, lineSpacing: Double? = nil, spaceBefore: Double? = nil, spaceAfter: Double? = nil,
                firstLineIndent: Double? = nil, hangingIndent: Double? = nil) {
        self.align = align
        self.lineSpacing = lineSpacing
        self.spaceBefore = spaceBefore
        self.spaceAfter = spaceAfter
        self.firstLineIndent = firstLineIndent
        self.hangingIndent = hangingIndent
    }

    public var isEmpty: Bool { self == TextParagraphFormat() }
}

/// One table cell's formatting (`cellFormats`, FORMAT.md section 11): character runs into the cell's text, as a text
/// block's `runs`, and the cell's alignment. Each field is optional; a cell without any is plain (the table's face, left).
public struct TextCellFormat: Codable, Sendable, Hashable {
    public var runs: [TextRun]
    /// `left`, `center`, `right`, `justified`. Nil: left.
    public var align: TextAlign?
    public var extra: JSONObject

    public init(runs: [TextRun] = [], align: TextAlign? = nil, extra: JSONObject = [:]) {
        self.runs = runs
        self.align = align
        self.extra = extra
    }

    public var isEmpty: Bool { runs.isEmpty && align == nil && extra.isEmpty }

    /// Nil when no cell has formatting, so a table that never had any is written as before.
    public static func normalized(_ formats: [[TextCellFormat]]?) -> [[TextCellFormat]]? {
        guard let formats, formats.contains(where: { $0.contains { !$0.isEmpty } }) else { return nil }
        return formats
    }

    enum CodingKeys: String, KnownKeys { case runs, align }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        runs = (try? c.decodeIfPresent([TextRun].self, forKey: .runs)) ?? []
        align = try? c.decodeIfPresent(TextAlign.self, forKey: .align)
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if !runs.isEmpty { try c.encode(runs, forKey: .runs) }
        try c.encodeIfPresent(align, forKey: .align)
        try encoder.encodeUnknownFields(extra)
    }
}


/// A row of `cellFormats` read leniently: cells that do not decode are plain, a row that is not an array is empty.
private struct LenientCellRow: Decodable {
    let cells: [TextCellFormat]

    private struct Cell: Decodable {
        let value: TextCellFormat
        init(from decoder: any Decoder) throws { value = (try? TextCellFormat(from: decoder)) ?? TextCellFormat() }
    }

    init(from decoder: any Decoder) throws {
        guard var c = try? decoder.unkeyedContainer() else { cells = []; return }
        var out: [TextCellFormat] = []
        while !c.isAtEnd {
            guard let cell = try? c.decode(Cell.self) else { break }
            out.append(cell.value)
        }
        cells = out
    }
}
