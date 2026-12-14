import UIKit
import CoreText
import NibMarkdown
import NibEditing

/// Fonts and colours for a Markdown note's source (`MDStyle` from NibMarkdown). Attributes only: the characters in the
/// text storage are the file's, always. Hidden syntax (Live Preview) is a near-zero font and a clear colour, so it stays
/// in the storage for the caret, IME, undo and the bytes on disk.
@MainActor
final class MarkdownAttributes {
    private var cache: [MDStyle: [NSAttributedString.Key: Any]] = [:]
    /// The Mac has its own metrics: sizes in px, which are Mac points, so one px is 1 / 0.77 UIKit points under
    /// Catalyst's 77 % scale.
    let macLook = InputStyleMode.isPointerFirst
    nonisolated static let px: CGFloat = 1 / 0.77
    /// The text size (`MarkdownZoom`): every size and space below times this. On the Mac the level of View > Zoom In
    /// and Zoom Out; on the iPad and the iPhone the system text size times the level of the note's Text Size button.
    /// Set on the main actor; layout fragments read it.
    nonisolated(unsafe) static var zoom: CGFloat = 1
    /// One px at the current zoom (the Mac).
    private var zpx: CGFloat { Self.px * Self.zoom }
    /// The room above and below a table (the Mac).
    nonisolated static var tableMargin: CGFloat { 16 * px * zoom }
    /// Body size: 16 px on the Mac, 17 pt (Dynamic Type's default body) on the iPad and the iPhone; both
    /// times the zoom.
    var body: CGFloat { InputStyleMode.isPointerFirst ? 16 * zpx : 17 * Self.zoom }

    static let syntaxColor = UIColor.tertiaryLabel
    static let linkColor = UIColor.systemIndigo
    /// The quote bar's accent is the links' indigo.
    nonisolated static let accentColor = UIColor.systemIndigo
    static let codeFill = UIColor.secondarySystemFill
    /// The same, for layout fragments drawing off the main actor.
    nonisolated static let codeFillColor = UIColor.secondarySystemFill
    nonisolated static let quoteIndent: CGFloat = 16

    init() {
        MarkdownLayoutFragment.macMarks = InputStyleMode.isPointerFirst
        Self.zoom = MarkdownZoom.factor
        MarkdownZoom.observeSystemSize()
        MarkdownCallouts.calloutEm = InputStyleMode.isPointerFirst ? body : nil
    }

    /// The font text is shown in (Settings > Editor > Text Size, `MarkdownZoom.font`); code stays monospaced.
    private var face = MarkdownZoom.font

    /// Text (not code) in the chosen font at `size` and `weight`.
    func textFont(_ size: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        let system = UIFont.systemFont(ofSize: size, weight: weight)
        switch face {
        case .system: return system
        case .serif: return system.fontDescriptor.withDesign(.serif).map { UIFont(descriptor: $0, size: size) } ?? system
        case .mono: return .monospacedSystemFont(ofSize: size, weight: weight)
        case .family(let family):
            var d = UIFontDescriptor(fontAttributes: [.family: family])
            if weight.rawValue >= UIFont.Weight.semibold.rawValue, let b = d.withSymbolicTraits(.traitBold) { d = b }
            return UIFont(descriptor: d, size: size)
        }
    }

    /// After a zoom or font change: sizes from the new body; the caller styles the text again.
    func zoomChanged() {
        face = MarkdownZoom.font
        cache.removeAll()
        MarkdownCallouts.calloutEm = macLook ? body : nil
    }
    /// The Mac's inline look: revealed emphasis and code markers in the text's colour, links underlined with an icon
    /// after external ones, inline code on a rounded, padded background.
    let macInline = InputStyleMode.isPointerFirst

    var bodyAttributes: [NSAttributedString.Key: Any] { attributes(MDStyle()) }

    func headingSize(_ level: Int) -> CGFloat {
        let i = max(0, min(5, level - 1))
        // The Mac: heading sizes as ratios of the body, not rounded.
        if macLook { return body * [1.618, 1.462, 1.318, 1.188, 1.076, 1.0][i] }
        let scale: [CGFloat] = [1.75, 1.5, 1.3, 1.15, 1.05, 1.0]
        return (body * scale[i]).rounded()
    }

    /// The Mac's heading weights (700 down to 600), between the system's semibold (600) and bold (700).
    private func headingWeight(_ level: Int) -> UIFont.Weight {
        guard macLook else { return .bold }
        let css: [CGFloat] = [700, 680, 660, 640, 620, 600]
        let w = css[max(0, min(5, level - 1))]
        return UIFont.Weight(UIFont.Weight.semibold.rawValue + (UIFont.Weight.bold.rawValue - UIFont.Weight.semibold.rawValue) * (w - 600) / 100)
    }

    /// The Mac's line heights: 1.5 for body text and code, each heading level its own, 1.3 in a table's cells.
    private func macLineHeight(_ s: MDStyle, fontSize: CGFloat) -> CGFloat {
        if s.tableRow != .none { return fontSize * 1.3 }
        if case .heading(let level) = s.block { return fontSize * [1.2, 1.2, 1.3, 1.4, 1.5, 1.5][max(0, min(5, level - 1))] }
        return fontSize * 1.5
    }

    func attributes(_ s: MDStyle) -> [NSAttributedString.Key: Any] {
        if let hit = cache[s] { return hit }
        var size = body
        var weight = UIFont.Weight.regular
        if case .heading(let level) = s.block {
            size = headingSize(level)
            weight = headingWeight(level)
        }
        // A table's source is monospaced, so its columns line up as typed; the grid uses the body font.
        let grid = s.tableRow != .none
        let mono = s.code || s.math || [.code, .math, .frontmatter].contains(s.block) || (s.block == .table && !grid)
        // The Mac: code at 0.875 em; a table's header cells at 600.
        let codeSize = macLook ? size * 0.875 : (size * 0.9).rounded()
        let strongWeight: UIFont.Weight = macLook && s.tableRow == .header ? .semibold : .bold
        var font: UIFont = mono ? .monospacedSystemFont(ofSize: codeSize, weight: s.strong ? strongWeight : weight)
            : textFont(size, weight: s.strong ? strongWeight : weight)
        if s.emphasis, let d = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.traitItalic)) {
            font = UIFont(descriptor: d, size: font.pointSize)
        }
        if s.superscript || s.subscripted { font = font.withSize((size * 0.72).rounded()) }
        let paragraph = NSMutableParagraphStyle()
        if macLook {
            // A fixed line box as CSS's line-height. TextKit puts the box's extra room above the glyphs where CSS
            // splits it, so text sits up to 2.6 px lower in its line than CSS would put it; the line heights are the
            // same.
            let codeBlock = [.code, .math, .frontmatter].contains(s.block) || (s.block == .table && !grid)
            let h = macLineHeight(s, fontSize: codeBlock ? body * 0.875 : size)
            paragraph.minimumLineHeight = h
            paragraph.maximumLineHeight = h
        } else {
            paragraph.lineHeightMultiple = mono ? 1.1 : 1.2
        }
        if case .heading(let level) = s.block {
            // The Mac (Live Preview): 16 px above h1 to h3, nothing above h4 to h6.
            paragraph.paragraphSpacingBefore = macLook ? (level <= 3 ? 16 * zpx : 0) : body * 0.4
        }
        if macLook, s.block == .listItem {
            // The Mac: 0.075 em above and below each item; the marker 12 px in from the column, each nesting tab
            // 36 px, a wrapped line under the text (top level).
            paragraph.paragraphSpacingBefore = body * 0.075
            paragraph.paragraphSpacing = body * 0.075
            paragraph.firstLineHeadIndent = 12 * zpx
            paragraph.headIndent = 23.4 * zpx
            paragraph.tabStops = (1...12).map { NSTextTab(textAlignment: .left, location: (12 + 36 * CGFloat($0)) * zpx) }
            paragraph.defaultTabInterval = 36 * zpx
        }
        if macLook, s.block == .code {
            // The Mac: the code block's text 16 px in from the column, which its background spans.
            paragraph.firstLineHeadIndent = 16 * zpx
            paragraph.headIndent = 16 * zpx
        }
        if grid {
            // A row of the grid: one line (a wide table is cut at the column's edge; its source wraps), with room
            // above and below the text inside the lines `MarkdownLayoutFragment` draws.
            paragraph.lineBreakMode = .byClipping
            // The Mac: 4 px padding above and below a cell's text and a 1 px border shared with the next row.
            paragraph.paragraphSpacingBefore = macLook ? 4.5 * zpx : 5
            paragraph.paragraphSpacing = macLook ? 4.5 * zpx : 5
            // The Mac: 16 px above the table and below it, outside the grid (`MarkdownLayoutFragment.tableRowPad`).
            if macLook, s.tableRow == .header { paragraph.paragraphSpacingBefore += Self.tableMargin }
            if macLook, s.tableLast { paragraph.paragraphSpacing += Self.tableMargin }
        }
        // Quotes and callouts sit right of the bar `MarkdownLayoutFragment` draws; code blocks get its background.
        if s.block == .quote || s.block == .callout {
            // The Mac: quote text 14 px in from the bar on the column's edge.
            paragraph.firstLineHeadIndent = macLook ? 14 * zpx : Self.quoteIndent
            paragraph.headIndent = macLook ? 14 * zpx : Self.quoteIndent
        }
        // A callout's box: room inside it above the header and below the last line.
        if let c = s.callout {
            paragraph.firstLineHeadIndent = MarkdownCallouts.leftInset
            paragraph.headIndent = MarkdownCallouts.leftInset
            if MarkdownCallouts.rightInset > 0 { paragraph.tailIndent = -MarkdownCallouts.rightInset }
            if c.first {
                paragraph.paragraphSpacingBefore = MarkdownCallouts.padding
                if let em = MarkdownCallouts.calloutEm {
                    // The title row: 1.3 em, the gap to the body below it.
                    paragraph.minimumLineHeight = (em * 1.3).rounded()
                    paragraph.maximumLineHeight = (em * 1.3).rounded()
                    paragraph.lineHeightMultiple = 0
                    paragraph.paragraphSpacing = MarkdownCallouts.titleGap
                } else {
                    // A header that is only `[!type]` (hidden) still has a body line's height for its icon and title.
                    paragraph.minimumLineHeight = (textFont(size).lineHeight * 1.2).rounded()
                }
            }
            if c.last { paragraph.paragraphSpacing = c.first ? MarkdownCallouts.padding : MarkdownCallouts.bottomPadding }
            if c.first, s.syntax == .none, !s.strong, !s.emphasis, !mono {
                font = textFont(size, weight: .semibold)
            }
        }
        var a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.label, .paragraphStyle: paragraph]
        if macLook, s.block == .listItem { a[.mdListItem] = true }
        if s.muted || s.block == .comment || s.block == .frontmatter { a[.foregroundColor] = UIColor.secondaryLabel }
        // Raised and lowered text (`<sup>`, `<sub>`); a footnote reference also in the link colour.
        if s.superscript { a[.baselineOffset] = (size * 0.35).rounded() }
        if s.subscripted { a[.baselineOffset] = -(size * 0.2).rounded() }
        if s.superscript, s.muted { a[.foregroundColor] = Self.linkColor }
        if s.underline { a[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if s.link || s.tag { a[.foregroundColor] = Self.linkColor }
        if s.strike { a[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if s.highlight { a[.backgroundColor] = UIColor.systemYellow.withAlphaComponent(0.35) }
        if s.code, s.block != .code {
            if macInline {
                // Drawn by `MarkdownLayoutFragment` with 4 pt corners; the padding is kern on the token's
                // first and last unit (0.3 em of the code font each side).
                let codeSize = font.pointSize
                a[.mdInlineCode] = codeSize
                if s.codeStart || s.codeEnd { a[.kern] = (codeSize * 0.3).rounded(.toNearestOrEven) }
            } else {
                a[.backgroundColor] = Self.codeFill
            }
        }
        // The markers are never underlined (`.shown` drops it); nor is the icon's room after the last unit.
        if macInline, s.linkLine, !s.linkIcon { a[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        switch s.block {
        case .code: a[.mdBlock] = MarkdownBlockDecoration.code.rawValue
        case .quote, .callout: a[.mdBlock] = MarkdownBlockDecoration.quote.rawValue
        default: break
        }
        if let c = s.callout {
            // The box, not the quote's bar; the header in the callout's colour.
            a[.mdBlock] = nil
            a[.mdCallout] = MarkdownCallouts.value(c)
            if c.first, s.syntax == .none, !s.link, !s.tag { a[.foregroundColor] = MarkdownCallouts.color(c.kind) }
        }
        switch s.tableRow {
        case .header: a[.mdBlock] = MarkdownBlockDecoration.tableHeader.rawValue
        case .body: a[.mdBlock] = MarkdownBlockDecoration.tableRow.rawValue
        case .none: break
        }
        switch s.syntax {
        case .none: break
        case .shown:
            // The Mac: the markers of bold, italic, strikethrough, highlight and code in the text's own colour (and
            // weight); link, heading, list and other markers faint.
            let emphasis = s.strong || s.emphasis || s.strike || s.highlight || s.code
            if !(macInline && emphasis && !s.link) { a[.foregroundColor] = Self.syntaxColor }
            if macInline, s.linkTarget { a[.foregroundColor] = Self.linkColor }
            if macInline, !s.linkTarget { a[.underlineStyle] = nil }
        case .hidden, .hiddenLine:
            a[.font] = UIFont.systemFont(ofSize: 0.01)
            a[.foregroundColor] = UIColor.clear
            a[.backgroundColor] = nil
            if s.syntax == .hiddenLine, macLook, s.block == .code {
                // A code block's fence lines stay as empty lines of the block (21 px, its background).
                let p = NSMutableParagraphStyle()
                p.minimumLineHeight = body * 0.875 * 1.5
                p.maximumLineHeight = body * 0.875 * 1.5
                a[.paragraphStyle] = p
            } else if s.syntax == .hiddenLine {
                a[.mdBlock] = nil
                let p = NSMutableParagraphStyle()
                p.maximumLineHeight = 0.01
                a[.paragraphStyle] = p
            }
        case .bullet:
            // Drawn by `MarkdownLayoutFragment`; the characters keep their width.
            a[.foregroundColor] = UIColor.clear
            a[.mdDecoration] = MarkdownDecoration.bullet.rawValue
        case .task(let checked):
            a[.foregroundColor] = UIColor.clear
            a[.mdDecoration] = (checked ? MarkdownDecoration.boxChecked : .box).rawValue
        case .rule:
            a[.foregroundColor] = UIColor.clear
            a[.mdDecoration] = MarkdownDecoration.rule.rawValue
        case .tableBar:
            // Regular weight in the header too: every row's pipes are as wide, so the lines stand in columns.
            a[.font] = textFont(size)
            a[.foregroundColor] = UIColor.clear
            a[.backgroundColor] = nil
            a[.mdDecoration] = MarkdownDecoration.tableBar.rawValue
        case .calloutIcon:
            // Drawn by `MarkdownLayoutFragment` in the width `layOutCallouts` gives the run's last unit.
            a[.font] = UIFont.systemFont(ofSize: 0.01)
            a[.foregroundColor] = UIColor.clear
            a[.backgroundColor] = nil
            a[.mdDecoration] = MarkdownDecoration.calloutIcon.rawValue
        }
        // An external link's icon (0.825 em, in 0.9 em after the text): room as kern on the hidden last
        // unit, drawn by `MarkdownLayoutFragment`; never characters, so never in the file or a selection.
        if macInline, s.linkIcon {
            a[.kern] = (body * 0.9).rounded()
            a[.mdLinkIcon] = body * 0.825
        }
        // The system font gets the Mac's widths (`macOptical`); another family keeps its own.
        if macLook, !face.isFamily, let f = a[.font] as? UIFont, f.pointSize > 1 { a[.font] = Self.macOptical(f) }
        cache[s] = a
        return a
    }

    /// The Mac's glyph widths. At 20.8 UIKit points (16 px on screen) the system font takes its optical size and
    /// tracking from the UIKit size, about 4.5 % narrower than 16 px text at its own optical size. An optical size of
    /// 0.89 times the point size gives those widths ("Second paragraph, one line." 203.2 px and "End line." 61.6 px;
    /// swept on the Mac build).
    static func macOptical(_ font: UIFont) -> UIFont {
        let key = UIFontDescriptor.AttributeName(rawValue: kCTFontOpticalSizeAttribute as String)
        // Zoomed, the optical size stays the unzoomed one, so the text grows in proportion.
        return UIFont(descriptor: font.fontDescriptor.addingAttributes([key: font.pointSize / zoom * 0.89]), size: font.pointSize)
    }

    func clear() { cache.removeAll() }
}

/// What `MarkdownLayoutFragment` draws over characters whose syntax Live Preview replaces.
nonisolated enum MarkdownBlockDecoration: String, Sendable {
    case code, quote, tableHeader, tableRow
}

nonisolated enum MarkdownDecoration: String, Sendable {
    case bullet, box, boxChecked, rule, tableBar, calloutIcon
}

extension NSAttributedString.Key {
    /// A `MarkdownDecoration` raw value.
    nonisolated static let mdDecoration = NSAttributedString.Key("nib.md.decoration")
    /// A `MarkdownBlockDecoration` raw value: the paragraph's background or bar.
    nonisolated static let mdBlock = NSAttributedString.Key("nib.md.block")
    /// A callout line drawn in a box: `MarkdownCallouts.value`.
    nonisolated static let mdCallout = NSAttributedString.Key("nib.md.callout")
    /// Inline code (the Mac): its font size; `MarkdownLayoutFragment` draws the rounded background behind the run.
    nonisolated static let mdInlineCode = NSAttributedString.Key("nib.md.inlineCode")
    /// An external link's last unit (the Mac): the icon size; drawn in the kern after it.
    nonisolated static let mdLinkIcon = NSAttributedString.Key("nib.md.linkIcon")
    /// A list item's line (the Mac): `MarkdownLayoutFragment` draws its indentation guides.
    nonisolated static let mdListItem = NSAttributedString.Key("nib.md.listItem")
}

private extension TypedTextFont {
    var isFamily: Bool { if case .family = self { true } else { false } }
}
