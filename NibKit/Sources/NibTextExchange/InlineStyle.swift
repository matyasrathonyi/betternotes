import Foundation
import NibFormat

/// The character formatting of one stretch of a block's text, flattened from the block's `runs` (FORMAT.md section
/// 11). Exporters walk a block as `InlineSegment`s; importers build segments and turn them back into runs.
public struct InlineStyle: Hashable, Sendable {
    public var bold = false
    public var italic = false
    public var underline = false
    public var strike = false
    /// Inline code (`code: true` in the run's extra fields).
    public var code = false
    /// Inline equation (`equation: true`); the text is the equation source.
    public var equation = false
    /// A web link. Links to pages, notebooks and recordings stay inside Nib and are not exported.
    public var link: String?
    public var font: String?
    public var size: Double?
    public var color: RGBA?
    public var highlight: RGBA?
    /// Comment anchors (run field `comments`) and pending suggestions (`suggestInsert`, `suggestDelete`): Word carries
    /// them as comment ranges and tracked changes; Markdown drops them.
    public var comments: [String] = []
    public var suggestInsert: String?
    public var suggestDelete: String?

    public init(bold: Bool = false, italic: Bool = false, underline: Bool = false, strike: Bool = false,
                code: Bool = false, equation: Bool = false, link: String? = nil, font: String? = nil,
                size: Double? = nil, color: RGBA? = nil, highlight: RGBA? = nil) {
        self.bold = bold
        self.italic = italic
        self.underline = underline
        self.strike = strike
        self.code = code
        self.equation = equation
        self.link = link
        self.font = font
        self.size = size
        self.color = color
        self.highlight = highlight
    }

    public static let plain = InlineStyle()

    /// Only what Markdown can carry (no font, size, colour, comments or suggestions). Any highlight is Obsidian's one
    /// `==` highlight.
    var markdownOnly: InlineStyle {
        InlineStyle(bold: bold, italic: italic, underline: underline, strike: strike, code: code, equation: equation,
                    link: link, highlight: highlight == nil ? nil : ObsidianSyntax.highlight)
    }

    mutating func apply(_ run: TextRun) {
        if let v = run.bold { bold = v }
        if let v = run.italic { italic = v }
        if let v = run.underline { underline = v }
        if let v = run.strike { strike = v }
        if case .bool(let v)? = run.extra["code"] { code = v }
        if case .bool(let v)? = run.extra["equation"] { equation = v }
        if let l = run.link {
            if l.kind == .url, let url = l.url, !url.isEmpty { link = url } else { link = nil }
        }
        if let v = run.font, !v.isEmpty { font = v }
        if let v = run.size, v.isFinite, v > 0 { size = v }
        if let v = run.rgba, v.isValid { color = v }
        if let v = run.highlight, v.isValid { highlight = v }
        let ids = run.commentIDs
        if !ids.isEmpty { comments = Array(Set(comments + ids)).sorted() }
        if let v = run.suggestInsert { suggestInsert = v }
        if let v = run.suggestDelete { suggestDelete = v }
    }

    /// The run for this style over `start ..< start + length`, or nil when the style is plain.
    func run(start: Int, length: Int) -> TextRun? {
        guard self != .plain, length > 0 else { return nil }
        var extra: JSONObject = [:]
        if code { extra["code"] = .bool(true) }
        if equation { extra["equation"] = .bool(true) }
        var r = TextRun(start: start, length: length, bold: bold ? true : nil, italic: italic ? true : nil,
                        underline: underline ? true : nil, strike: strike ? true : nil, rgba: color, size: size,
                        font: font, highlight: highlight, link: link.map { TextLink(kind: .url, url: $0) },
                        extra: extra)
        r.commentIDs = comments
        r.suggestInsert = suggestInsert
        r.suggestDelete = suggestDelete
        return r
    }
}

/// A stretch of text with one style.
public struct InlineSegment: Hashable, Sendable {
    public var text: String
    public var style: InlineStyle
    public init(_ text: String, _ style: InlineStyle = .plain) {
        self.text = text
        self.style = style
    }
}

public enum InlineSegments {
    /// The block's text cut where its formatting changes. Runs are applied in order (a later run wins where two
    /// overlap); ranges outside the text are clamped; a run edge inside a surrogate pair moves after the pair.
    public static func segments(text: String, runs: [TextRun]) -> [InlineSegment] {
        let units = Array(text.utf16)
        guard !units.isEmpty else { return [] }
        var styles = [InlineStyle](repeating: .plain, count: units.count)
        for run in runs {
            let lo = max(0, min(units.count, run.start))
            let hi = max(lo, min(units.count, run.start + max(0, run.length)))
            guard lo < hi else { continue }
            for i in lo..<hi { styles[i].apply(run) }
        }
        for i in 1..<units.count where UTF16.isTrailSurrogate(units[i]) && UTF16.isLeadSurrogate(units[i - 1]) {
            styles[i] = styles[i - 1]
        }
        var out: [InlineSegment] = []
        var start = 0
        for i in 1...units.count where i == units.count || styles[i] != styles[start] {
            out.append(InlineSegment(String(decoding: units[start..<i], as: UTF16.self), styles[start]))
            start = i
        }
        return out
    }

    /// Text and runs from segments: neighbours with the same style merge into one run; plain text gets none.
    public static func textAndRuns(_ segments: [InlineSegment]) -> (text: String, runs: [TextRun]) {
        var text = ""
        var runs: [TextRun] = []
        var offset = 0
        var pending: (style: InlineStyle, start: Int, length: Int)?
        func flush() {
            if let p = pending, let r = p.style.run(start: p.start, length: p.length) { runs.append(r) }
            pending = nil
        }
        for seg in segments where !seg.text.isEmpty {
            let n = seg.text.utf16.count
            text += seg.text
            if let p = pending, p.style == seg.style {
                pending = (p.style, p.start, p.length + n)
            } else {
                flush()
                pending = (seg.style, offset, n)
            }
            offset += n
        }
        flush()
        return (text, runs)
    }
}
