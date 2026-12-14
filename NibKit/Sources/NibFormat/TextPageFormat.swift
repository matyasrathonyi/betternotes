import Foundation

/// A text document's page setup: the `page` object of `text/document.json` (FORMAT.md section 11).
///
/// Every field is optional and absent means the default, so a document written before page setup existed reads as
/// A4 portrait with 1 inch margins, the page view's paper until then. Values of the wrong type or out of range read as
/// absent; unknown fields are kept.
public struct TextPageFormat: Codable, Sendable, Hashable {
    /// Paper name. Nil: A4. Unknown names are kept and drawn as A4.
    public var paper: TextPaper?
    /// Nil: portrait.
    public var orientation: TextPageOrientation?
    /// Points from each paper edge to the body. Nil: 72 (one inch) on every side.
    public var margins: TextPageMargins?
    /// Text at the top and bottom of every page (the first page's own when `differentFirstPage`). Nil: none.
    public var header: TextPageBand?
    public var footer: TextPageBand?
    /// The first page shows `firstHeader` and `firstFooter` (nil: nothing) instead of `header` and `footer`.
    public var differentFirstPage: Bool?
    public var firstHeader: TextPageBand?
    public var firstFooter: TextPageBand?
    /// The document is shown pageless: one column that fills the window, without
    /// sheets, headers or footers; page breaks show as their marked line. Nil: page view. Only `true` is written. The
    /// rest of the page setup is kept and PDF export still uses it. Phones show every document pageless whatever this
    /// says, and leave it as it is.
    public var pageless: Bool?
    public var extra: JSONObject

    public init(paper: TextPaper? = nil, orientation: TextPageOrientation? = nil, margins: TextPageMargins? = nil,
                header: TextPageBand? = nil, footer: TextPageBand? = nil, differentFirstPage: Bool? = nil,
                firstHeader: TextPageBand? = nil, firstFooter: TextPageBand? = nil, pageless: Bool? = nil,
                extra: JSONObject = [:]) {
        self.paper = paper
        self.orientation = orientation
        self.margins = margins
        self.header = header
        self.footer = footer
        self.differentFirstPage = differentFirstPage
        self.firstHeader = firstHeader
        self.firstFooter = firstFooter
        self.pageless = pageless
        self.extra = extra
    }

    public enum BandKind: Sendable, Hashable { case header, footer }

    /// The header or footer page `index` (from 0) shows, nil when it shows none.
    public func band(_ kind: BandKind, page index: Int) -> TextPageBand? {
        let first = index == 0 && differentFirstPage == true
        let b = switch kind {
        case .header: first ? firstHeader : header
        case .footer: first ? firstFooter : footer
        }
        return b?.isBlank == false ? b : nil
    }

    /// Stores `band` (nil or blank removes it) where page `index` takes it from.
    public mutating func setBand(_ kind: BandKind, page index: Int, _ band: TextPageBand?) {
        let value = band?.isBlank == false ? band : nil
        let first = index == 0 && differentFirstPage == true
        switch (kind, first) {
        case (.header, true): firstHeader = value
        case (.header, false): header = value
        case (.footer, true): firstFooter = value
        case (.footer, false): footer = value
        }
    }

    /// Every header and footer any page can show.
    public var bands: [TextPageBand] {
        let all: [TextPageBand?] = [header, footer] + (differentFirstPage == true ? [firstHeader, firstFooter] : [])
        return all.compactMap { $0 }.filter { !$0.isBlank }
    }

    /// Points a margin may take. The body always keeps at least `minimumBody` points each way.
    public static let marginRange: ClosedRange<Double> = 0...288
    public static let minimumBody = 72.0
    public static let defaultMargin = 72.0

    public var isEmpty: Bool { self == TextPageFormat() }

    /// The paper in points, turned for the orientation.
    public var paperSize: Size {
        let s = (paper ?? .a4).size
        return orientation == .landscape ? Size(w: max(s.w, s.h), h: min(s.w, s.h)) : Size(w: min(s.w, s.h), h: max(s.w, s.h))
    }

    /// The margins in force: the stored ones, shrunk where they would leave the body narrower or shorter than
    /// `minimumBody` (a landscape A5 with 4 inch margins still has a column).
    public var resolvedMargins: TextPageMargins {
        var m = margins ?? TextPageMargins(all: Self.defaultMargin)
        let size = paperSize
        func fit(_ a: inout Double, _ b: inout Double, _ length: Double) {
            let room = max(0, length - Self.minimumBody)
            if a + b > room, a + b > 0 {
                let k = room / (a + b)
                a *= k; b *= k
            }
        }
        fit(&m.left, &m.right, size.w)
        fit(&m.top, &m.bottom, size.h)
        return m
    }

    enum CodingKeys: String, KnownKeys {
        case paper, orientation, margins, header, footer, differentFirstPage, firstHeader, firstFooter, pageless
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        paper = try? c.decodeIfPresent(TextPaper.self, forKey: .paper)
        orientation = try? c.decodeIfPresent(TextPageOrientation.self, forKey: .orientation)
        margins = (try? c.decodeIfPresent(TextPageMargins.self, forKey: .margins)) ?? nil
        header = (try? c.decodeIfPresent(TextPageBand.self, forKey: .header)) ?? nil
        footer = (try? c.decodeIfPresent(TextPageBand.self, forKey: .footer)) ?? nil
        differentFirstPage = (try? c.decodeIfPresent(Bool.self, forKey: .differentFirstPage)) ?? nil
        firstHeader = (try? c.decodeIfPresent(TextPageBand.self, forKey: .firstHeader)) ?? nil
        firstFooter = (try? c.decodeIfPresent(TextPageBand.self, forKey: .firstFooter)) ?? nil
        // `false` and values of the wrong type read as absent (page view), so only `true` ever round-trips.
        pageless = ((try? c.decodeIfPresent(Bool.self, forKey: .pageless)) ?? nil) == true ? true : nil
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(paper, forKey: .paper)
        try c.encodeIfPresent(orientation, forKey: .orientation)
        try c.encodeIfPresent(margins, forKey: .margins)
        try c.encodeIfPresent(header, forKey: .header)
        try c.encodeIfPresent(footer, forKey: .footer)
        try c.encodeIfPresent(differentFirstPage, forKey: .differentFirstPage)
        try c.encodeIfPresent(firstHeader, forKey: .firstHeader)
        try c.encodeIfPresent(firstFooter, forKey: .firstFooter)
        if pageless == true { try c.encode(true, forKey: .pageless) }
        try encoder.encodeUnknownFields(extra)
    }
}

public enum TextPaper: OpenStringEnum, CaseIterable {
    case a4, letter, a5, legal
    case other(String)

    public static let allCases: [TextPaper] = [.a4, .letter, .a5, .legal]

    public init(rawValue: String) {
        switch rawValue {
        case "a4": self = .a4
        case "letter": self = .letter
        case "a5": self = .a5
        case "legal": self = .legal
        default: self = .other(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .a4: "a4"
        case .letter: "letter"
        case .a5: "a5"
        case .legal: "legal"
        case .other(let s): s
        }
    }

    /// Portrait size in points. Unknown papers are A4.
    public var size: Size {
        switch self {
        case .a4, .other: .a4
        case .letter: .letter
        case .a5: Size(w: 419.53, h: 595.28)
        case .legal: Size(w: 612, h: 1008)
        }
    }

    public var name: String {
        switch self {
        case .a4: "A4"
        case .letter: "Letter"
        case .a5: "A5"
        case .legal: "Legal"
        case .other(let s): s
        }
    }
}

public enum TextPageOrientation: OpenStringEnum {
    case portrait, landscape
    case other(String)

    public init(rawValue: String) {
        switch rawValue {
        case "portrait": self = .portrait
        case "landscape": self = .landscape
        default: self = .other(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .portrait: "portrait"
        case .landscape: "landscape"
        case .other(let s): s
        }
    }
}

/// Margins in points. A side that is missing, not a number or out of `TextPageFormat.marginRange` reads as one inch.
/// Unknown fields are kept.
public struct TextPageMargins: Codable, Sendable, Hashable {
    public var top, left, bottom, right: Double
    public var extra: JSONObject = [:]

    public init(top: Double, left: Double, bottom: Double, right: Double) {
        self.top = top; self.left = left; self.bottom = bottom; self.right = right
    }

    public init(all v: Double) { self.init(top: v, left: v, bottom: v, right: v) }

    enum CodingKeys: String, KnownKeys { case top, left, bottom, right }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func side(_ k: CodingKeys) -> Double {
            guard let v = try? c.decodeIfPresent(Double.self, forKey: k), v.isFinite, TextPageFormat.marginRange.contains(v)
            else { return TextPageFormat.defaultMargin }
            return v
        }
        self.init(top: side(.top), left: side(.left), bottom: side(.bottom), right: side(.right))
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(top, forKey: .top)
        try c.encode(left, forKey: .left)
        try c.encode(bottom, forKey: .bottom)
        try c.encode(right, forKey: .right)
        try encoder.encodeUnknownFields(extra)
    }
}

/// A header or footer: one paragraph of text with inline formatting (the `runs` of section 4) and an alignment.
/// `{page}` in the text is the page number and `{pages}` the page count, filled in when drawn.
public struct TextPageBand: Codable, Sendable, Hashable {
    public var text: String
    public var runs: [TextRun]
    /// Nil: left.
    public var align: TextAlign?
    public var extra: JSONObject

    public static let pageField = "{page}"
    public static let pageCountField = "{pages}"

    public init(text: String, runs: [TextRun] = [], align: TextAlign? = nil, extra: JSONObject = [:]) {
        self.text = text
        self.runs = runs
        self.align = align
        self.extra = extra
    }

    /// Nothing to draw: no text, or only spaces and line breaks.
    public var isBlank: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// The text with the fields filled in, and its runs moved to match (a run over a field covers its number).
    public func filled(page: Int, pages: Int) -> (text: String, runs: [TextRun]) {
        let ns = text as NSString
        var out = ""
        // Old UTF-16 offset -> new offset, at every field boundary.
        var shifts: [(at: Int, end: Int, delta: Int)] = []
        var i = 0
        var delta = 0
        while i < ns.length {
            let rest = NSRange(location: i, length: ns.length - i)
            let p = ns.range(of: Self.pageField, options: [], range: rest)
            let c = ns.range(of: Self.pageCountField, options: [], range: rest)
            let next = [p, c].filter { $0.location != NSNotFound }.min { $0.location < $1.location }
            guard let r = next else {
                out += ns.substring(from: i)
                break
            }
            out += ns.substring(with: NSRange(location: i, length: r.location - i))
            let value = String(r.length == (Self.pageField as NSString).length ? page : pages)
            out += value
            let d = (value as NSString).length - r.length
            shifts.append((r.location, NSMaxRange(r), d))
            delta += d
            i = NSMaxRange(r)
        }
        func map(_ x: Int, end: Bool) -> Int {
            var y = x
            for s in shifts {
                if x >= s.end { y += s.delta } else if x > s.at { y = end ? y + s.delta + (s.end - x) : y - (x - s.at) }
            }
            return y
        }
        let runs = self.runs.compactMap { r -> TextRun? in
            var r = r
            let a = map(r.start, end: false), b = map(r.start + r.length, end: true)
            guard b > a else { return nil }
            r.start = a
            r.length = b - a
            return r
        }
        return (out, runs)
    }

    enum CodingKeys: String, KnownKeys { case text, runs, align }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = (try? c.decodeIfPresent(String.self, forKey: .text)) ?? ""
        runs = ((try? c.decodeIfPresent([TextRun].self, forKey: .runs)) ?? nil) ?? []
        align = (try? c.decodeIfPresent(TextAlign.self, forKey: .align)) ?? nil
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(text, forKey: .text)
        if !runs.isEmpty { try c.encode(runs, forKey: .runs) }
        try c.encodeIfPresent(align, forKey: .align)
        try encoder.encodeUnknownFields(extra)
    }
}
