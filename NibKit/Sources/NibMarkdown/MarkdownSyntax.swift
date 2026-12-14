import Foundation

/// The parsed structure of a Markdown note's source text. Ranges are UTF-16 offsets into the source, the units
/// TextKit and `NSString` use. The source is never rewritten from this model: it only says where each construct
/// and each piece of syntax is, so an editor can style the text it holds.
public enum MDBlockKind: Equatable, Hashable, Sendable {
    case blank
    case paragraph
    /// `#` to `######`.
    case heading(Int)
    /// A paragraph underlined with `===` (1) or `---` (2).
    case setextHeading(Int)
    /// Three or more backticks or tildes, to the closing fence or the end of the note.
    case fence
    /// Lines indented by four columns or a tab, after a blank line or at the start, outside a list (CommonMark: no
    /// Markdown inside).
    case indentedCode
    /// `$$` lines.
    case mathBlock
    /// `%%` lines (an Obsidian comment over several lines).
    case comment
    /// YAML between `---` lines at the very start.
    case frontmatter
    /// `>` lines; `callout` when the first line is `> [!type]`.
    case quote
    case callout
    /// One list item line: `- `, `* `, `+ `, `1. `, `1) `, with an optional task box.
    case listItem
    /// A pipe table: header, delimiter row, rows.
    case table
    /// `---`, `***`, `___`.
    case thematicBreak
    /// `[^id]: text`.
    case footnoteDefinition
}

public struct MDBlock: Equatable, Sendable {
    public var kind: MDBlockKind
    /// From the first line's start to after the last line's terminator.
    public var range: NSRange
    public var lineCount: Int
    /// Tokens with ranges relative to `range.location`, sorted by start.
    public var tokens: [MDToken]

    public init(kind: MDBlockKind, range: NSRange, lineCount: Int, tokens: [MDToken] = []) {
        self.kind = kind
        self.range = range
        self.lineCount = lineCount
        self.tokens = tokens
    }
}

/// The inline HTML elements Live Preview draws (others stay source).
public enum MDHTMLTag: String, Hashable, Sendable {
    case strong, emphasis, underline, strike, highlight, code, superscript, subscripted

    public init?(name: String) {
        switch name.lowercased() {
        case "b", "strong": self = .strong
        case "i", "em": self = .emphasis
        case "u", "ins": self = .underline
        case "s", "del", "strike": self = .strike
        case "mark": self = .highlight
        case "code", "kbd": self = .code
        case "sup": self = .superscript
        case "sub": self = .subscripted
        default: return nil
        }
    }
}

public enum MDTokenKind: Equatable, Hashable, Sendable {
    // Inline
    case strong, emphasis, strike, highlight, code, math, comment
    case link, image, wikilink, embed, url, autolink, tag
    case footnoteRef, inlineFootnote, escape, blockID
    /// An inline HTML element with its closing tag: the tags hide away from the caret and the text inside takes the
    /// element's look.
    case html(MDHTMLTag)
    // Block syntax
    case headingMarker(Int)
    case setextUnderline(Int)
    case quoteMarker
    case calloutHeader
    case bullet
    case ordered
    case task(checked: Bool)
    case fenceLine
    case thematicBreak
    case footnoteLabel
    case tablePipe
    case tableDelimiterRow
    /// A table row other than the delimiter row (Live Preview draws it as a row of the grid).
    case tableRow(header: Bool)
}

/// When a token's syntax shows in Live Preview.
public enum MDReveal: Equatable, Hashable, Sendable {
    /// Inline: the caret touches the token (either end included) or a selection overlaps it.
    case touch
    /// The caret is on one of the lines in `lines` (block-relative), or a selection overlaps them.
    case lines(NSRange)
    /// The caret is inside `marker` (block-relative, end excluded), or a selection overlaps it.
    case marker(NSRange)
    /// The caret is on either of two lines (code fences: both fence lines show together).
    case eitherLine(NSRange, NSRange)
    /// Always shown, dimmed.
    case always
}

public struct MDToken: Equatable, Hashable, Sendable {
    public var kind: MDTokenKind
    /// The whole construct, block-relative.
    public var range: NSRange
    /// The syntax that hides when not revealed, block-relative.
    public var syntax: [NSRange]
    public var reveal: MDReveal

    public init(kind: MDTokenKind, range: NSRange, syntax: [NSRange], reveal: MDReveal) {
        self.kind = kind
        self.range = range
        self.syntax = syntax
        self.reveal = reveal
    }
}

// MARK: Characters

enum C {
    static let tab: UInt16 = 9, lf: UInt16 = 10, cr: UInt16 = 13, space: UInt16 = 32
    static let bang: UInt16 = 33, quote: UInt16 = 34, hash: UInt16 = 35, dollar: UInt16 = 36, percent: UInt16 = 37
    static let lparen: UInt16 = 40, rparen: UInt16 = 41, star: UInt16 = 42, plus: UInt16 = 43, minus: UInt16 = 45
    static let dot: UInt16 = 46, slash: UInt16 = 47, zero: UInt16 = 48, nine: UInt16 = 57, colon: UInt16 = 58
    static let lt: UInt16 = 60, equals: UInt16 = 61, gt: UInt16 = 62, at: UInt16 = 64
    static let lbracket: UInt16 = 91, backslash: UInt16 = 92, rbracket: UInt16 = 93, caret: UInt16 = 94
    static let underscore: UInt16 = 95, backtick: UInt16 = 96, pipe: UInt16 = 124, tilde: UInt16 = 126
    static let x: UInt16 = 120, X: UInt16 = 88

    @inline(__always) static func isSpace(_ c: UInt16) -> Bool { c == space || c == tab }
    @inline(__always) static func isLineEnd(_ c: UInt16) -> Bool { c == lf || c == cr }
    @inline(__always) static func isWhite(_ c: UInt16) -> Bool {
        c == space || c == tab || c == lf || c == cr || c == 0x0B || c == 0x0C || c == 0xA0 || c == 0x2028
            || c == 0x2029 || c == 0x3000 || (c >= 0x2000 && c <= 0x200A)
    }
    @inline(__always) static func isDigit(_ c: UInt16) -> Bool { c >= zero && c <= nine }
    @inline(__always) static func isASCIIPunct(_ c: UInt16) -> Bool {
        (c >= 33 && c <= 47) || (c >= 58 && c <= 64) || (c >= 91 && c <= 96) || (c >= 123 && c <= 126)
    }
    /// ASCII punctuation plus the general punctuation blocks, close enough to CommonMark's rule.
    @inline(__always) static func isPunct(_ c: UInt16) -> Bool {
        isASCIIPunct(c) || (c >= 0x2010 && c <= 0x2027) || (c >= 0x2030 && c <= 0x205E) || (c >= 0x3000 && c <= 0x303F)
            || c == 0xA1 || c == 0xA7 || c == 0xAB || c == 0xB6 || c == 0xB7 || c == 0xBB || c == 0xBF
    }
    @inline(__always) static func isAlnum(_ c: UInt16) -> Bool {
        isDigit(c) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122)
    }
}

extension NSRange {
    @inline(__always) var end: Int { location + length }
    @inline(__always) func shifted(_ d: Int) -> NSRange { NSRange(location: location + d, length: length) }
}
