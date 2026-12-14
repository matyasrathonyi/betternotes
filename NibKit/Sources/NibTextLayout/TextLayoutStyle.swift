import CoreGraphics
import CoreText
import NibFormat
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Fonts, spacing and colours per block type. `editor` copies the on-screen editor's numbers
/// (App/TextDocument/TextBlocks.swift `TextStyles`) so pages laid out here match the editor's line breaks as far as
/// Core Text and TextKit agree; colours are the light (print) appearance.
public struct TextLayoutStyle: Sendable, Hashable {
    public var bodySize: Double = 17
    public var titleSize: Double = TextNamedStyles.title.size
    public var subtitleSize: Double = TextNamedStyles.subtitle.size
    public var heading1Size: Double = TextNamedStyles.heading1.size
    public var heading2Size: Double = TextNamedStyles.heading2.size
    public var heading3Size: Double = TextNamedStyles.heading3.size
    public var codeSize: Double = 15
    public var listIndent: Double = 28
    /// Line height multiple for paragraphs, list items and quotes (the editor's 1.15).
    public var bodyLineHeightMultiple: Double = 1.15
    public var columnGap: Double = 24
    /// Lines a split paragraph keeps at the bottom of a page (orphans) and at the top of the next (widows).
    public var orphanLines = 2
    public var widowLines = 2
    /// How the table of contents and columns are sized. Tables take the editor's rule in every style
    /// (`EditorBlockHeights.tableHeights`).
    public var blockSizing: BlockSizing = .wrapped
    /// Text without its own colour is drawn light, for a dark sheet (the page view's headers and footers in dark mode).
    public var onDark = false

    public enum BlockSizing: Sendable, Hashable {
        /// Contents entries wrap (print).
        case wrapped
        /// The editor's heights (`EditorBlockHeights`): one line a contents entry, cut at the column's edge.
        case editor
    }

    public init() {}
    public static let editor = TextLayoutStyle()
    /// The editor's page view: the table of contents, columns and the space around atomic blocks take the editor's
    /// numbers, so page breaks fall where the editor can show them.
    public static let pageView: TextLayoutStyle = {
        var s = TextLayoutStyle()
        s.blockSizing = .editor
        return s
    }()

    // MARK: Per block type

    func size(for type: TextBlockType) -> Double {
        switch type {
        case .title: titleSize
        case .subtitle: subtitleSize
        case .heading1: heading1Size
        case .heading2: heading2Size
        case .heading3: heading3Size
        case .code, .equation: codeSize
        default: bodySize
        }
    }

    func isBold(_ type: TextBlockType) -> Bool { TextNamedStyles.style(for: type)?.bold ?? false }

    /// Drawn in the secondary colour: quotes and the subtitle.
    func isSecondary(_ type: TextBlockType) -> Bool { type == .quote || TextNamedStyles.style(for: type)?.secondary == true }

    func isMono(_ type: TextBlockType) -> Bool { type == .code || type == .equation }

    /// Leading indent of the first and following lines, and the trailing inset, before the block's `indent`.
    func insets(for type: TextBlockType, indent: Int) -> (first: Double, head: Double, tail: Double) {
        let level = Double(indent)
        switch type {
        case .bullet, .number, .check, .toggle: return (listIndent * (level + 1), listIndent * (level + 1), 0)
        case .quote: return (18, 18, 0)
        case .code, .equation: return (14, 14, 14)
        default: return (listIndent * level, listIndent * level, 0)
        }
    }

    func spacing(for type: TextBlockType) -> (before: Double, after: Double) {
        if let named = TextNamedStyles.style(for: type) { return (named.spaceBefore, named.spaceAfter) }
        return switch type {
        case .code, .equation: (8, 8)
        default: (0, 6)
        }
    }

    func lineHeightMultiple(for type: TextBlockType) -> Double {
        type == .paragraph || type.isListItem || type == .quote ? bodyLineHeightMultiple : 1
    }

    /// A block's paragraph as both the editor (App/TextDocument/TextBlocks.swift `TextStyles.paragraph`) and the
    /// paginator lay it out: the type's indents, spacing and line height, with the block's `paragraphFormat` on top.
    /// One rule for both sides, so the page view's breaks fall where the editor shows them.
    public func paragraphMetrics(type: TextBlockType, indent: Int,
                                 format: TextParagraphFormat = TextParagraphFormat()) -> ParagraphMetrics {
        let i = insets(for: type, indent: indent)
        let s = spacing(for: type)
        let defaultAlign: TextAlign = type == .equation ? .center : .left
        return ParagraphMetrics(firstLineHeadIndent: i.first + (format.firstLineIndent ?? 0),
                                headIndent: i.head + (format.hangingIndent ?? 0),
                                tailInset: i.tail,
                                spacingBefore: format.spaceBefore ?? s.before,
                                spacingAfter: format.spaceAfter ?? s.after,
                                lineHeightMultiple: format.lineSpacing ?? lineHeightMultiple(for: type),
                                align: format.align ?? defaultAlign)
    }

    /// Headings stay on the page of the block after them.
    func keepsWithNext(_ type: TextBlockType) -> Bool { type.headingLevel != nil || type == .title || type == .subtitle }

    // MARK: Colours (print)

    static let ink = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
    static let secondary = CGColor(srgbRed: 0.42, green: 0.42, blue: 0.45, alpha: 1)
    static let rule = CGColor(srgbRed: 0.78, green: 0.78, blue: 0.80, alpha: 1)
    static let codeFill = CGColor(srgbRed: 0.94, green: 0.94, blue: 0.95, alpha: 1)
    static let headerFill = CGColor(srgbRed: 0.96, green: 0.96, blue: 0.97, alpha: 1)
    static let link = CGColor(srgbRed: 0, green: 0.48, blue: 1, alpha: 1)
    static let checkFill = CGColor(srgbRed: 0, green: 0.48, blue: 1, alpha: 1)
    static let white = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    static let inkOnDark = CGColor(srgbRed: 0.93, green: 0.93, blue: 0.95, alpha: 1)
}

/// Named paragraph styles (Format > Paragraph styles): Normal text, Title, Subtitle and Headings 1 to 3.
/// Each is a block type (`TextBlock.type`), so applying a style sets the paragraph's type and the look comes from here
/// alone: the editor (App/TextDocument/TextBlocks.swift `TextStyles.font`) and the paginator (`TextLayoutStyle`) read
/// these numbers. A run's own font, size or colour still applies on top.
public struct TextNamedStyle: Sendable, Hashable {
    public let type: TextBlockType
    public let name: String
    /// Points.
    public let size: Double
    /// The system font at weight bold (regular otherwise).
    public let bold: Bool
    /// Drawn in the secondary text colour.
    public let secondary: Bool
    public let spaceBefore: Double
    public let spaceAfter: Double
    /// Command-Option-<key> (Normal text 0, headings 1 to 3).
    public let shortcut: String?
}

public enum TextNamedStyles {
    public static let normal = TextNamedStyle(type: .paragraph, name: "Normal text", size: 17, bold: false, secondary: false,
                                              spaceBefore: 0, spaceAfter: 6, shortcut: "0")
    // The title 37 pt bold, Heading 1 32 pt bold, Heading 2 24 pt bold; Heading 3 follows the step at 20 pt. The
    // subtitle sits between the title and the body, regular and grey.
    public static let title = TextNamedStyle(type: .title, name: "Title", size: 37, bold: true, secondary: false,
                                             spaceBefore: 0, spaceAfter: 11, shortcut: nil)
    public static let subtitle = TextNamedStyle(type: .subtitle, name: "Subtitle", size: 22, bold: false, secondary: true,
                                                spaceBefore: 0, spaceAfter: 11, shortcut: nil)
    public static let heading1 = TextNamedStyle(type: .heading1, name: "Heading 1", size: 32, bold: true, secondary: false,
                                                spaceBefore: 18, spaceAfter: 6, shortcut: "1")
    public static let heading2 = TextNamedStyle(type: .heading2, name: "Heading 2", size: 24, bold: true, secondary: false,
                                                spaceBefore: 12, spaceAfter: 4, shortcut: "2")
    public static let heading3 = TextNamedStyle(type: .heading3, name: "Heading 3", size: 20, bold: true, secondary: false,
                                                spaceBefore: 12, spaceAfter: 4, shortcut: "3")

    /// In menu order.
    public static let all = [normal, title, subtitle, heading1, heading2, heading3]

    public static func style(for type: TextBlockType) -> TextNamedStyle? { all.first { $0.type == type } }

    /// What the style picker shows for a block: its style's name, or the name of a type without one (lists, quotes,
    /// code), which keep their own look.
    public static func name(for type: TextBlockType) -> String {
        if let s = style(for: type) { return s.name }
        return switch type {
        case .bullet: "Bulleted list"
        case .number: "Numbered list"
        case .check: "Checklist"
        case .toggle: "Toggle list"
        case .quote: "Quote"
        case .code: "Code"
        case .equation: "Equation"
        default: normal.name
        }
    }
}

/// Resolved paragraph numbers (points; `tailInset` is from the right edge, positive).
public struct ParagraphMetrics: Sendable, Hashable {
    public var firstLineHeadIndent: Double
    public var headIndent: Double
    public var tailInset: Double
    public var spacingBefore: Double
    public var spacingAfter: Double
    public var lineHeightMultiple: Double
    public var align: TextAlign
}

/// The font families a text document offers (Format > Font): faces that ship with iOS, iPadOS and macOS, so a document
/// looks the same on every device without bundled fonts. A run's `font` holds the family name; nil is the system font.
public enum TextFonts {
    public static let families = ["Arial", "Avenir Next", "Baskerville", "Charter", "Courier New", "Georgia", "Gill Sans",
                                  "Helvetica Neue", "Menlo", "Palatino", "Times New Roman", "Trebuchet MS", "Verdana"]

    /// Sizes the size menu lists (8 to 96, plus the editor's 17 pt body).
    public static let sizes: [Double] = [8, 9, 10, 11, 12, 14, 17, 18, 24, 30, 36, 48, 60, 72, 96]
    public static let sizeRange: ClosedRange<Double> = 1...400

    /// The regular face of `family` at `size`, with bold and italic when the family has them. Both the editor and the
    /// paginator build family fonts here. A family this device does not have gives Core Text's substitute.
    public static func font(family: String, size: Double, bold: Bool, italic: Bool) -> CTFont {
        let attrs: [CFString: Any] = [kCTFontFamilyNameAttribute: family]
        var f = CTFontCreateWithFontDescriptor(CTFontDescriptorCreateWithAttributes(attrs as CFDictionary), size, nil)
        var traits: CTFontSymbolicTraits = []
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        if !traits.isEmpty, let t = CTFontCreateCopyWithSymbolicTraits(f, size, nil, traits, traits) { f = t }
        return f
    }
}

/// Fonts by size and style, cached for one layout pass (Core Text font creation is the slow part of measuring).
final class FontCache {
    private struct Key: Hashable {
        let size: Double; let bold: Bool; let italic: Bool; let mono: Bool; let name: String?; let heading: Bool
    }
    private var fonts: [Key: CTFont] = [:]

    /// `heading`: the editor's heading face, the system font at weight bold (`TextStyles.font`). Otherwise `bold` is
    /// the system's emphasized face, what the editor's inline bold (the bold symbolic trait) gives.
    func font(size: Double, bold: Bool = false, italic: Bool = false, mono: Bool = false, name: String? = nil,
              heading: Bool = false) -> CTFont {
        let key = Key(size: size, bold: bold, italic: italic, mono: mono, name: name, heading: heading && name == nil && !mono)
        if let f = fonts[key] { return f }
        var f: CTFont
        if let name, TextFonts.families.contains(name) {
            f = TextFonts.font(family: name, size: size, bold: bold, italic: italic)
            fonts[key] = f
            return f
        } else if let name {
            f = CTFontCreateWithName(name as CFString, size, nil)
        } else if mono {
            f = Self.systemMonospaced(size: size)
        } else if key.heading {
            f = Self.systemBold(size: size)
        } else {
            f = CTFontCreateUIFontForLanguage(bold ? .emphasizedSystem : .system, size, nil)
                ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        }
        var traits: CTFontSymbolicTraits = []
        if bold && (mono || name != nil) { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        if !traits.isEmpty, let t = CTFontCreateCopyWithSymbolicTraits(f, size, nil, traits, traits) { f = t }
        fonts[key] = f
        return f
    }

    /// The system font at weight bold, the editor's headings (`UIFont.systemFont(ofSize:weight: .bold)`).
    static func systemBold(size: Double) -> CTFont {
        #if canImport(UIKit)
        UIFont.systemFont(ofSize: size, weight: .bold) as CTFont
        #elseif canImport(AppKit)
        NSFont.systemFont(ofSize: size, weight: .bold) as CTFont
        #else
        CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil) ?? CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
        #endif
    }

    /// The system's monospaced face (SF Mono), the editor's `UIFont.monospacedSystemFont`. Core Text has no public
    /// call for it (`.userFixedPitch` is Menlo), so it comes from the platform's font class, which is a `CTFont`.
    static func systemMonospaced(size: Double) -> CTFont {
        #if canImport(UIKit)
        UIFont.monospacedSystemFont(ofSize: size, weight: .regular) as CTFont
        #elseif canImport(AppKit)
        NSFont.monospacedSystemFont(ofSize: size, weight: .regular) as CTFont
        #else
        CTFontCreateUIFontForLanguage(.userFixedPitch, size, nil) ?? CTFontCreateWithName("Menlo" as CFString, size, nil)
        #endif
    }
}

extension RGBA {
    var cgColor: CGColor? {
        guard let c = components else { return nil }
        return CGColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: c.alpha)
    }
}
