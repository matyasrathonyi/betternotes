import Foundation

/// The background of a page: a drawn template, a PDF page, an image, or nothing.
/// Stored flat, so fields of kinds this build does not know are kept on rewrite.
public struct Paper: Codable, Sendable, Hashable {
    public enum Kind: OpenStringEnum {
        case blank, template, pdf, image
        /// The notebook's cover drawn as a page (FORMAT.md section 3, "Cover page").
        case cover
        case other(String)

        public init(rawValue: String) {
            switch rawValue {
            case "blank": self = .blank
            case "template": self = .template
            case "pdf": self = .pdf
            case "image": self = .image
            case "cover": self = .cover
            default: self = .other(rawValue)
            }
        }

        public var rawValue: String {
            switch self {
            case .blank: "blank"
            case .template: "template"
            case .pdf: "pdf"
            case .image: "image"
            case .cover: "cover"
            case .other(let s): s
            }
        }
    }

    public enum Template: OpenStringEnum {
        case blank, lined, grid, dotted, cornell
        /// Ruled paper with a vertical accent margin line (legal pad).
        case legal
        /// A header band over ruled lines inset from both edges.
        case singleColumn
        /// A header band, ruled lines on the upper part, a squared grid below.
        case singleColumnMix
        /// A header band over ruled lines split into three columns.
        case threeColumn
        /// A header band over ruled lines split into two columns.
        case twoColumn
        /// Ruled lines with a date column and two amount columns.
        case accounting
        /// A to-do list: ruled rows, each with a checkbox.
        case todos
        /// Seven day boxes and a notes box in two columns.
        case weeklyPlanner
        /// A weekday strip over a 7 x 5 grid of day boxes.
        case monthlyPlanner
        /// Five-line music staves (`spacing` is the gap between staff lines).
        case music
        /// Pairs of a music staff and a six-line guitar tablature.
        case guitarScore
        /// Six-line guitar tablature staves.
        case guitarTab
        /// Squared paper with a stronger line every fifth line.
        case engineering
        /// Dots on a triangular lattice, for isometric drawing.
        case isometric
        /// A header band over ruled lines with a narrow column on the left.
        case twoColumnLeft
        /// A header band over ruled lines with a narrow column on the right.
        case twoColumnRight
        /// A header band over a squared grid with a narrow problem-number column.
        case math
        /// Two framed cards on one page: a blank front over a ruled back.
        case flashcard
        /// Seven day rows down the page, each with a label column and rules.
        case weeklyPlannerB
        /// A list of 31 day rows with date and weekday columns.
        case monthlyPlannerB
        /// A frame with nothing inside.
        case enclosed1
        /// A frame with a title line and ruled lines inside.
        case enclosed2
        /// A frame with a title line and a squared grid inside.
        case enclosed3
        /// A frame with a title line and dots inside.
        case enclosed4
        /// A frame with a title line, a cue column and ruled lines inside.
        case enclosed5
        /// A frame with a title line and two ruled columns inside.
        case enclosed6
        case other(String)

        public init(rawValue: String) {
            switch rawValue {
            case "blank": self = .blank
            case "lined": self = .lined
            case "grid": self = .grid
            case "dotted": self = .dotted
            case "cornell": self = .cornell
            case "legal": self = .legal
            case "singleColumn": self = .singleColumn
            case "singleColumnMix": self = .singleColumnMix
            case "threeColumn": self = .threeColumn
            case "twoColumn": self = .twoColumn
            case "accounting": self = .accounting
            case "todos": self = .todos
            case "weeklyPlanner": self = .weeklyPlanner
            case "monthlyPlanner": self = .monthlyPlanner
            case "music": self = .music
            case "guitarScore": self = .guitarScore
            case "guitarTab": self = .guitarTab
            case "engineering": self = .engineering
            case "isometric": self = .isometric
            case "twoColumnLeft": self = .twoColumnLeft
            case "twoColumnRight": self = .twoColumnRight
            case "math": self = .math
            case "flashcard": self = .flashcard
            case "weeklyPlannerB": self = .weeklyPlannerB
            case "monthlyPlannerB": self = .monthlyPlannerB
            case "enclosed1": self = .enclosed1
            case "enclosed2": self = .enclosed2
            case "enclosed3": self = .enclosed3
            case "enclosed4": self = .enclosed4
            case "enclosed5": self = .enclosed5
            case "enclosed6": self = .enclosed6
            default: self = .other(rawValue)
            }
        }

        public var rawValue: String {
            switch self {
            case .blank: "blank"
            case .lined: "lined"
            case .grid: "grid"
            case .dotted: "dotted"
            case .cornell: "cornell"
            case .legal: "legal"
            case .singleColumn: "singleColumn"
            case .singleColumnMix: "singleColumnMix"
            case .threeColumn: "threeColumn"
            case .twoColumn: "twoColumn"
            case .accounting: "accounting"
            case .todos: "todos"
            case .weeklyPlanner: "weeklyPlanner"
            case .monthlyPlanner: "monthlyPlanner"
            case .music: "music"
            case .guitarScore: "guitarScore"
            case .guitarTab: "guitarTab"
            case .engineering: "engineering"
            case .isometric: "isometric"
            case .twoColumnLeft: "twoColumnLeft"
            case .twoColumnRight: "twoColumnRight"
            case .math: "math"
            case .flashcard: "flashcard"
            case .weeklyPlannerB: "weeklyPlannerB"
            case .monthlyPlannerB: "monthlyPlannerB"
            case .enclosed1: "enclosed1"
            case .enclosed2: "enclosed2"
            case .enclosed3: "enclosed3"
            case .enclosed4: "enclosed4"
            case .enclosed5: "enclosed5"
            case .enclosed6: "enclosed6"
            case .other(let s): s
            }
        }
    }

    public var kind: Kind
    /// Template name, for `kind == .template`.
    public var template: Template?
    /// Line or dot spacing in points, for templates.
    public var spacing: Double?
    /// Paper color.
    public var rgba: RGBA?
    /// Line or dot color, for templates.
    public var lineRGBA: RGBA?
    /// Margin in points (left margin of lined paper, cue column of Cornell paper, margin line of legal paper).
    public var margin: Double?
    /// Accent line color (the margin line of legal paper), for templates.
    public var accentRGBA: RGBA?
    /// Package-relative asset path, for `pdf` and `image`.
    public var asset: String?
    /// Zero-based page of the PDF asset, for `pdf`.
    public var pageIndex: Int?
    /// PDF box used for the page (`crop`, `media`), for `pdf`.
    public var box: String?
    /// Built-in cover design (`CoverCatalog`), for `cover`.
    public var design: String?
    /// The cover design's colour variant id, for `cover`.
    public var variant: String?
    public var extra: JSONObject

    public init(kind: Kind, template: Template? = nil, spacing: Double? = nil, rgba: RGBA? = nil,
                lineRGBA: RGBA? = nil, margin: Double? = nil, accentRGBA: RGBA? = nil, asset: String? = nil,
                pageIndex: Int? = nil, box: String? = nil, design: String? = nil, variant: String? = nil,
                extra: JSONObject = [:]) {
        self.kind = kind
        self.template = template
        self.spacing = spacing
        self.rgba = rgba
        self.lineRGBA = lineRGBA
        self.margin = margin
        self.accentRGBA = accentRGBA
        self.asset = asset
        self.pageIndex = pageIndex
        self.box = box
        self.design = design
        self.variant = variant
        self.extra = extra
    }

    /// Plain paper with no lines.
    public static let blank = Paper(kind: .blank, rgba: .white)

    /// A drawn template with Nib's default colors.
    public static func template(_ template: Template, spacing: Double = 24, margin: Double? = nil,
                                rgba: RGBA = .white,
                                lineRGBA: RGBA = RGBA(hex: "#C9D3E0FF")!, accentRGBA: RGBA? = nil) -> Paper {
        Paper(kind: .template, template: template, spacing: spacing, rgba: rgba, lineRGBA: lineRGBA, margin: margin,
              accentRGBA: accentRGBA)
    }

    /// One page of an imported PDF asset.
    public static func pdf(asset: String, pageIndex: Int, box: String = "crop") -> Paper {
        Paper(kind: .pdf, asset: asset, pageIndex: pageIndex, box: box)
    }

    /// An imported image used as the page background.
    public static func image(asset: String) -> Paper {
        Paper(kind: .image, asset: asset)
    }

    enum CodingKeys: String, KnownKeys {
        case kind, template, spacing, rgba, lineRGBA, margin, accentRGBA, asset, pageIndex, box, design, variant
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .blank
        template = try c.decodeIfPresent(Template.self, forKey: .template)
        spacing = try c.decodeIfPresent(Double.self, forKey: .spacing)
        rgba = try c.decodeIfPresent(RGBA.self, forKey: .rgba)
        lineRGBA = try c.decodeIfPresent(RGBA.self, forKey: .lineRGBA)
        margin = try c.decodeIfPresent(Double.self, forKey: .margin)
        accentRGBA = try c.decodeIfPresent(RGBA.self, forKey: .accentRGBA)
        asset = try c.decodeIfPresent(String.self, forKey: .asset)
        pageIndex = try c.decodeIfPresent(Int.self, forKey: .pageIndex)
        box = try c.decodeIfPresent(String.self, forKey: .box)
        design = try c.decodeIfPresent(String.self, forKey: .design)
        variant = try c.decodeIfPresent(String.self, forKey: .variant)
        // Joined to the package folder: a path that leads out of it (`..`, absolute) reads as no asset.
        if let asset, !ContainedPath.isRelative(asset) { self.asset = nil }
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind, forKey: .kind)
        try c.encodeIfPresent(template, forKey: .template)
        try c.encodeIfPresent(spacing, forKey: .spacing)
        try c.encodeIfPresent(rgba, forKey: .rgba)
        try c.encodeIfPresent(lineRGBA, forKey: .lineRGBA)
        try c.encodeIfPresent(margin, forKey: .margin)
        try c.encodeIfPresent(accentRGBA, forKey: .accentRGBA)
        try c.encodeIfPresent(asset, forKey: .asset)
        try c.encodeIfPresent(pageIndex, forKey: .pageIndex)
        try c.encodeIfPresent(box, forKey: .box)
        try c.encodeIfPresent(design, forKey: .design)
        try c.encodeIfPresent(variant, forKey: .variant)
        try encoder.encodeUnknownFields(extra)
    }
}

/// The cover of a notebook in the library.
public struct Cover: Codable, Sendable, Hashable {
    public enum Kind: OpenStringEnum {
        case color, image
        /// A page of a PDF asset (format version 2): `asset` and `pageIndex` (zero-based, 0 when absent).
        case pdf
        case other(String)

        public init(rawValue: String) {
            switch rawValue {
            case "color": self = .color
            case "image": self = .image
            case "pdf": self = .pdf
            default: self = .other(rawValue)
            }
        }

        public var rawValue: String {
            switch self {
            case .color: "color"
            case .image: "image"
            case .pdf: "pdf"
            case .other(let s): s
            }
        }
    }

    public var kind: Kind
    /// The cover's main color. For a designed cover it is the variant's base color, so readers that do
    /// not know the design still draw a flat cover in the right color.
    public var rgba: RGBA?
    /// Package-relative asset path, for `kind == .image` and `.pdf`.
    public var asset: String?
    /// Zero-based page of the PDF asset, for `kind == .pdf` (absent means 0).
    public var pageIndex: Int?
    /// Built-in cover design drawn over `rgba` (a Route design such as `junction`; older ids map to one), for `color`.
    public var design: String?
    /// The design's colourway id (`metro`, `midnight`, ...), for `color` with a `design`.
    public var variant: String?
    public var extra: JSONObject

    public init(kind: Kind, rgba: RGBA? = nil, asset: String? = nil, pageIndex: Int? = nil, design: String? = nil,
                variant: String? = nil, extra: JSONObject = [:]) {
        self.kind = kind
        self.rgba = rgba
        self.asset = asset
        self.pageIndex = pageIndex
        self.design = design
        self.variant = variant
        self.extra = extra
    }

    public static func color(_ rgba: RGBA) -> Cover { Cover(kind: .color, rgba: rgba) }
    public static func image(asset: String) -> Cover { Cover(kind: .image, asset: asset) }
    /// A page of a PDF asset as the cover (the covers of imported notebooks).
    public static func pdf(asset: String, pageIndex: Int = 0) -> Cover { Cover(kind: .pdf, asset: asset, pageIndex: pageIndex) }
    /// A built-in cover design in one of its color variants.
    public static func design(_ design: String, variant: String, rgba: RGBA) -> Cover {
        Cover(kind: .color, rgba: rgba, design: design, variant: variant)
    }

    enum CodingKeys: String, KnownKeys { case kind, rgba, asset, pageIndex, design, variant }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .color
        rgba = try c.decodeIfPresent(RGBA.self, forKey: .rgba)
        asset = try c.decodeIfPresent(String.self, forKey: .asset)
        pageIndex = (try? c.decodeIfPresent(Int.self, forKey: .pageIndex)).flatMap { $0 }
        design = try c.decodeIfPresent(String.self, forKey: .design)
        variant = try c.decodeIfPresent(String.self, forKey: .variant)
        // Joined to the package folder: a path that leads out of it (`..`, absolute) reads as no asset.
        if let asset, !ContainedPath.isRelative(asset) { self.asset = nil }
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind, forKey: .kind)
        try c.encodeIfPresent(rgba, forKey: .rgba)
        try c.encodeIfPresent(asset, forKey: .asset)
        try c.encodeIfPresent(pageIndex, forKey: .pageIndex)
        try c.encodeIfPresent(design, forKey: .design)
        try c.encodeIfPresent(variant, forKey: .variant)
        try encoder.encodeUnknownFields(extra)
    }
}
